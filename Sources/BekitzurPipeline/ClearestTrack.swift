import BekitzurAudio
import BekitzurDomain
import Foundation

/// Which track each Speaker of a call is clearest in, when someone in the room is also on the call: someone in the room
/// in the microphone, which hears them before the call does, unless they're far from it, and everyone else in the call.
public enum ClearestTrack {
    /// Lines long enough to tell by, and how many of them it takes.
    static let shortest = 2.5, fewest = 3
    /// How much quieter than the call the microphone can have someone in the room, in dB, before the call has them
    /// clearer.
    static let quieter = 6.0

    /// Sets the Conversation's `roomLead` and each Speaker's `playsFrom`; neither without someone in both tracks.
    public static func find(for result: inout ProcessedConversation, in call: CallTracks) {
        guard let lead = call.roomLead else { return }
        var speakers = result.speakers
        var foundSomeone = false
        for i in speakers.indices {
            let name = speakers[i].displayName
            let lines = result.transcript.segments.filter { $0.input == .systemAudio && $0.speaker == name && $0.end - $0.start >= shortest }
            guard lines.count >= fewest else { continue }
            let early = lines.filter {
                TrackAlignment.isHeardBefore($0.start...$0.end, by: lead, microphone: call.microphone, system: call.system)
            }
            guard early.count * 3 >= lines.count * 2 else {
                speakers[i].playsFrom = .systemAudio
                continue
            }
            foundSomeone = true
            let louder = early.map { line in
                level(of: call.microphone, from: line.start - lead, to: line.end - lead) - level(of: call.system, from: line.start, to: line.end)
            }.sorted()
            speakers[i].playsFrom = louder[louder.count / 2] >= -quieter ? .microphone : .systemAudio
        }
        // Without someone in the room among them, there's nothing to play once instead of twice.
        guard foundSomeone else { return }
        result.speakers = speakers
        result.roomLead = lead
    }

    /// For the log: what was found, by label, since the log goes along when asking for help.
    public static func description(of result: ProcessedConversation) -> String? {
        guard let lead = result.roomLead else { return nil }
        let tracks = result.speakers.map { speaker in
            let track = speaker.playsFrom.map { $0 == .microphone ? "the microphone" : "the call" } ?? "both tracks"
            return "\(speaker.label) from \(track)"
        }
        return String(format: "people in the room heard %.0f ms before the call has them; playing ", lead * 1000) + tracks.joined(separator: ", ")
    }

    private static func level(of samples: [Float], from: Double, to: Double) -> Double {
        let start = min(samples.count, max(0, Int(from * 16_000))), end = min(samples.count, max(start, Int(to * 16_000)))
        guard end > start else { return -200 }
        let power = samples[start..<end].reduce(0.0) { $0 + Double($1 * $1) } / Double(end - start)
        return 10 * log10(power + 1e-20)
    }
}
