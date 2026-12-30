import AVFoundation
import BekitzurCapture
import BekitzurDomain
import Observation

/// Plays a Conversation's Recording, with both tracks of a call together, and reports where it is so the Transcript
/// can follow along.
@Observable
@MainActor
final class PlaybackModel {
    private(set) var time: Double = 0
    private(set) var duration: Double = 0
    private(set) var isPlaying = false
    private(set) var isLoaded = false
    /// The part playing on its own, like a line a Speaker said, which stops at its end.
    private(set) var clip: ClosedRange<Double>?
    var rate: Float = 1 {
        didSet {
            player?.defaultRate = rate
            if isPlaying { player?.rate = rate }
        }
    }

    @ObservationIgnored private var player: AVPlayer?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: NSObjectProtocol?
    @ObservationIgnored private var clipEndObserver: Any?

    isolated deinit {
        stop()
    }

    /// - Parameters:
    ///   - microphoneDelay: Seconds the microphone track starts later than the others, to line up a call.
    ///   - systemAudioDelays: How much later the system audio track plays along a call, to line it up.
    ///   - plan: For a call with someone heard by both tracks, which one plays when.
    func load(_ tracks: [URL], microphoneDelay: Double = 0, systemAudioDelays: [TrackDelay] = [], plan: PlaybackPlan? = nil) async {
        stop()
        guard let (composition, audioMix) = await Self.composition(of: tracks, microphoneDelay: microphoneDelay, systemAudioDelays: systemAudioDelays, plan: plan) else { return }
        let item = AVPlayerItem(asset: composition)
        item.audioTimePitchAlgorithm = .spectral
        item.audioMix = audioMix
        let player = AVPlayer(playerItem: item)
        player.defaultRate = rate
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.time = time.seconds }
        }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.isPlaying = false
                self?.endClip()
            }
        }
        self.player = player
        duration = composition.duration.seconds
        isLoaded = true
    }

    /// The tracks as they play together, and how loud each is along the way when a plan says; nil when none can be read.
    static func composition(
        of tracks: [URL],
        microphoneDelay: Double,
        systemAudioDelays: [TrackDelay],
        plan: PlaybackPlan?
    ) async -> (AVMutableComposition, AVAudioMix?)? {
        let composition = AVMutableComposition()
        var mix: [AVMutableAudioMixInputParameters] = []
        // A track that can't be read, as one left damaged when its device stopped, leaves the others to play.
        for url in tracks {
            var lane: AVMutableCompositionTrack?
            do {
                let asset = AVURLAsset(url: url)
                guard let track = try await asset.loadTracks(withMediaType: .audio).first else { continue }
                let length = try await asset.load(.duration)
                lane = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
                guard let lane else { continue }
                let name = url.deletingPathExtension().lastPathComponent
                if name == ConversationRecorder.Track.systemAudio.name {
                    let delays = systemAudioDelays.isEmpty ? [TrackDelay(from: 0, delay: 0)] : systemAudioDelays
                    try insert(track, into: lane, pieces: TrackDelay.pieces(delays, duration: length.seconds))
                    if let plan { mix.append(fading(lane, out: plan.callSilent)) }
                } else if name == ConversationRecorder.Track.microphone.name, let plan {
                    let pieces = plan.microphonePieces(delay: microphoneDelay, duration: length.seconds)
                    try insert(track, into: lane, pieces: pieces)
                    mix.append(fading(lane, in: pieces))
                } else {
                    let start = name == ConversationRecorder.Track.microphone.name ? CMTime(seconds: microphoneDelay, preferredTimescale: 48_000) : .zero
                    try lane.insertTimeRange(CMTimeRange(start: .zero, duration: length), of: track, at: start)
                }
            } catch {
                if let lane { composition.removeTrack(lane) }
                AppLog.write("Playback left out \(url.lastPathComponent): \(error)")
            }
        }
        guard !composition.tracks.isEmpty else { return nil }
        guard plan != nil else { return (composition, nil) }
        // One track can only stand in for the other if both are there.
        guard mix.count == 2 else {
            return await Self.composition(of: tracks, microphoneDelay: microphoneDelay, systemAudioDelays: systemAudioDelays, plan: nil)
        }
        let audioMix = AVMutableAudioMix()
        audioMix.inputParameters = mix
        return (composition, audioMix)
    }

    /// How long a track takes to come in or go out, so it doesn't click.
    private static let fade = 0.03

    /// The lane silent during `stretches`.
    private static func fading(_ lane: AVMutableCompositionTrack, out stretches: [ClosedRange<Double>]) -> AVMutableAudioMixInputParameters {
        let volume = AVMutableAudioMixInputParameters(track: lane)
        for stretch in stretches {
            volume.setVolumeRamp(fromStartVolume: 1, toEndVolume: 0, timeRange: range(stretch.lowerBound, fade))
            volume.setVolumeRamp(fromStartVolume: 0, toEndVolume: 1, timeRange: range(stretch.upperBound - fade, fade))
        }
        return volume
    }

    /// The lane coming in and going out at the ends of each piece.
    private static func fading(_ lane: AVMutableCompositionTrack, in pieces: [TrackDelay.Piece]) -> AVMutableAudioMixInputParameters {
        let volume = AVMutableAudioMixInputParameters(track: lane)
        for piece in pieces {
            volume.setVolumeRamp(fromStartVolume: 0, toEndVolume: 1, timeRange: range(piece.at, fade))
            let end = piece.at + piece.source.upperBound - piece.source.lowerBound
            volume.setVolumeRamp(fromStartVolume: 1, toEndVolume: 0, timeRange: range(end - fade, fade))
        }
        return volume
    }

    private static func range(_ start: Double, _ duration: Double) -> CMTimeRange {
        CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 48_000), duration: CMTime(seconds: duration, preferredTimescale: 48_000))
    }

    /// Each stretch of the track where it plays, with silence where one starts after the last ends.
    private static func insert(_ track: AVAssetTrack, into lane: AVMutableCompositionTrack, pieces: [TrackDelay.Piece]) throws {
        let time = { (seconds: Double) in CMTime(seconds: seconds, preferredTimescale: 48_000) }
        var end = CMTime.zero
        for piece in pieces {
            // Rounded to the timescale, a piece can come a tick before the last one ends, and inserting it there would
            // split that one.
            let at = max(time(piece.at), end)
            if at > end { lane.insertEmptyTimeRange(CMTimeRange(start: end, end: at)) }
            let source = CMTimeRange(start: time(piece.source.lowerBound), end: time(piece.source.upperBound))
            try lane.insertTimeRange(source, of: track, at: at)
            end = at + source.duration
        }
    }

    func toggle() {
        isPlaying ? pause() : play()
    }

    func play() {
        guard let player else { return }
        endClip()
        if time >= duration - 0.1 { seek(to: 0) }
        player.playImmediately(atRate: rate)
        isPlaying = true
    }

    /// Plays just `clip`, and stops at its end. A boundary observer rather than the time updates, since an update
    /// queued before the seek would report the old time and stop the clip as it starts.
    func play(_ clip: ClosedRange<Double>) {
        seek(to: clip.lowerBound)
        play()
        guard let player else { return }
        self.clip = clip
        let end = NSValue(time: CMTime(seconds: clip.upperBound, preferredTimescale: 600))
        clipEndObserver = player.addBoundaryTimeObserver(forTimes: [end], queue: .main) { [weak self] in
            MainActor.assumeIsolated { self?.pause() }
        }
    }

    func pause() {
        player?.pause()
        isPlaying = false
        endClip()
    }

    func seek(to seconds: Double) {
        endClip()
        time = min(max(0, seconds), duration)
        player?.seek(to: CMTime(seconds: time, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func stop() {
        player?.pause()
        endClip()
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        timeObserver = nil
        endObserver = nil
        player = nil
        isPlaying = false
        isLoaded = false
        time = 0
        duration = 0
    }

    private func endClip() {
        if let clipEndObserver { player?.removeTimeObserver(clipEndObserver) }
        clipEndObserver = nil
        clip = nil
    }
}
