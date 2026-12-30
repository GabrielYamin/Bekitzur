import Foundation

/// Which of a call's two tracks plays when, for a call with someone in the room who's also on it: the microphone hears
/// them directly and the call has them again half a second later, so both tracks together say everything twice. Each
/// person plays from the track they're clearest in (`ConversationSpeaker.playsFrom`) while they talk, and until someone
/// who plays from the other one does.
///
/// Times are the Transcript's, which are the call's. What the microphone heard of someone in the room plays later by
/// `ProcessedConversation.roomLead`, so their line starts when it says.
public struct PlaybackPlan: Equatable, Sendable {
    /// What plays of the microphone and when, before the microphone track's own delay.
    public var microphone: [TrackDelay.Piece] = []
    /// When the call is silent.
    public var callSilent: [ClosedRange<Double>] = []

    /// Before a line starts and after it ends: speech recognition times words a little inside them.
    private static let before = 0.1, after = 0.2
    /// Shorter stretches aren't worth switching for.
    private static let shortest = 0.2

    /// Nil when both tracks play throughout, as in every call without someone like that.
    public init?(_ result: ProcessedConversation) {
        guard let lead = result.roomLead, result.speakers.contains(where: { $0.playsFrom != nil }) else { return nil }
        // Two Speakers with one name are one person, who plays from a track only if both do.
        let tracks = Dictionary(result.speakers.map { ($0.displayName, $0.playsFrom) }, uniquingKeysWith: { $0 == $1 ? $0 : nil })
        let segments = result.transcript.segments.sorted { $0.start < $1.start }
        let lines = segments.filter { $0.input == .systemAudio }.map { line in
            (start: max(0, line.start - Self.before), end: line.end + Self.after, track: line.speaker.flatMap { tracks[$0] ?? nil })
        }
        guard let last = segments.map(\.end).max(), !lines.isEmpty else { return nil }
        let end = max(last, lines.map(\.end).max() ?? 0) + 3_600

        // While each kind of line is said, and after it until the next.
        func playing(_ track: RecordingInput?) -> [ClosedRange<Double>] {
            let stretches = lines.indices.filter { lines[$0].track == track }.map { i in
                let next = i + 1 < lines.count ? lines[i + 1].start : end
                return lines[i].start...max(lines[i].end, next)
            }
            return Self.joined(stretches)
        }
        let room = playing(.microphone)
        let callOnly = playing(.systemAudio)
        let both = Self.joined(playing(nil) + (lines[0].start > 0 ? [0...lines[0].start] : []))
        // Words only the microphone has, as when someone is muted on the call.
        let ownWords = segments.filter { $0.input == .microphone }.map { max(0, $0.start - Self.before)...($0.end + Self.after) }

        callSilent = Self.removing(callOnly + both, from: room).filter { $0.upperBound - $0.lowerBound >= Self.shortest }
        let asHeard = Self.removing(room, from: Self.joined(both.flatMap { Self.removing(callOnly, from: [$0]) } + ownWords))
        let pieces = room.map { TrackDelay.Piece(source: ($0.lowerBound - lead)..<($0.upperBound - lead), at: $0.lowerBound) }
            + asHeard.map { TrackDelay.Piece(source: $0.lowerBound..<$0.upperBound, at: $0.lowerBound) }
        microphone = pieces.sorted { $0.at < $1.at }
    }

    /// The microphone's pieces for its track of `duration` seconds, which starts `delay` seconds into the call.
    public func microphonePieces(delay: Double, duration: Double) -> [TrackDelay.Piece] {
        microphone.compactMap { piece in
            let from = max(0, piece.source.lowerBound - delay), to = min(duration, piece.source.upperBound - delay)
            guard to - from >= Self.shortest else { return nil }
            return TrackDelay.Piece(source: from..<to, at: piece.at + from - (piece.source.lowerBound - delay))
        }
    }

    /// The stretches in order, those that meet as one.
    static func joined(_ stretches: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        stretches.sorted { $0.lowerBound < $1.lowerBound }.reduce(into: []) { joined, stretch in
            if let last = joined.last, stretch.lowerBound <= last.upperBound {
                joined[joined.count - 1] = last.lowerBound...max(last.upperBound, stretch.upperBound)
            } else {
                joined.append(stretch)
            }
        }
    }

    /// `stretches`, in order and apart, without the parts in `holes`.
    static func removing(_ holes: [ClosedRange<Double>], from stretches: [ClosedRange<Double>]) -> [ClosedRange<Double>] {
        let holes = joined(holes)
        return stretches.flatMap { stretch in
            var left: [ClosedRange<Double>] = []
            var from = stretch.lowerBound
            for hole in holes where hole.upperBound > from && hole.lowerBound < stretch.upperBound {
                if hole.lowerBound > from { left.append(from...hole.lowerBound) }
                from = hole.upperBound
            }
            if from < stretch.upperBound { left.append(from...stretch.upperBound) }
            return left
        }
    }
}
