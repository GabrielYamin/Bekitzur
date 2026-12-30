import ArgumentParser
import BekitzurAudio
import Foundation

struct AlignCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "align",
        abstract: "Measure when a call's microphone hears the system audio, which tells how far apart its two tracks start."
    )

    @Argument(help: "The microphone track.")
    var microphone: String

    @Argument(help: "The system audio track.")
    var system: String

    @Option(help: "How much later the microphone plays in a call recorded before both tracks started together, in seconds.")
    var microphoneDelay: Double = 0

    func run() throws {
        let started = Date()
        var mic = try AudioLoader.loadMono16k(URL(filePath: microphone))
        let sys = try AudioLoader.loadMono16k(URL(filePath: system))
        if let lag = TrackAlignment.copyLag(of: sys, in: mic) {
            let delay = TrackAlignment.microphoneDelay(microphone: mic, system: sys) ?? 0
            print(String(format: "The microphone hears the system audio %.1f ms %@; play it %.1f ms later to line up.",
                         abs(lag * 1000), lag < 0 ? "before the system audio track has it" : "after it", delay * 1000))
        } else {
            print("No one copy of the system audio in the microphone, as with headphones, or with someone in the room who's also on the call.")
        }
        mic = [Float](repeating: 0, count: Int(microphoneDelay * 16_000)) + mic
        let delays = TrackAlignment.systemAudioDelays(microphone: mic, system: sys)
        print(delays.isEmpty ? "Along the call, the system audio plays as it is." : "Along the call, the system audio plays:")
        for delay in delays {
            print(String(format: "  from %@: %.1f ms later", minutes(delay.from), delay.delay * 1000))
        }
        let aligned = Date()
        if let lead = TrackAlignment.roomLead(microphone: mic, system: TrackAlignment.placing(sys, by: delays)) {
            print(String(format: "Someone in the room is also on the call, heard %.1f ms before it has them.", lead * 1000))
        }
        log(String(format: "%.1f s, %.1f s of it looking for someone in the room", Date().timeIntervalSince(started), Date().timeIntervalSince(aligned)))
    }

    private func minutes(_ seconds: Double) -> String {
        String(format: "%d:%04.1f", Int(seconds) / 60, seconds.truncatingRemainder(dividingBy: 60))
    }
}
