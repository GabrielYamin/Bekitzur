import BekitzurDomain
import Testing
@testable import BekitzurPipeline

/// Playing each person of a call once, when someone in the room is also on it.
struct PlaybackPlanTests {
    /// Dana is in the room beside the recording Mac, Ron is on the other side, and Maya is in the room but far from the
    /// Mac, so the call has her clearer.
    private func conversation(_ lines: [(Double, Double, String, RecordingInput)], lead: Double? = 0.6) -> ProcessedConversation {
        func speaker(_ label: String, _ name: String, _ track: RecordingInput?) -> ConversationSpeaker {
            var speaker = ConversationSpeaker(label: label, speechSeconds: 10, embedding: [], naming: .named(name, similarity: 0.9))
            speaker.playsFrom = lead == nil ? nil : track
            return speaker
        }
        let segments = lines.map { TranscriptSegment(start: $0.0, end: $0.1, text: "כן", speaker: $0.2, input: $0.3) }
        var result = ProcessedConversation(
            transcript: Transcript(language: .hebrew, segments: segments),
            speakers: [speaker("Speaker 1", "Dana", .microphone), speaker("Speaker 2", "Ron", .systemAudio), speaker("Speaker 3", "Maya", .systemAudio), speaker("Speaker 4", "Avi", nil)],
            turns: [],
            notes: Notes()
        )
        result.roomLead = lead
        return result
    }

    /// Whether the microphone plays at `time`, and from where in its track.
    private func microphone(_ plan: PlaybackPlan, at time: Double) -> Double? {
        plan.microphone.first { $0.at <= time && time < $0.at + $0.source.upperBound - $0.source.lowerBound }.map { $0.source.lowerBound + time - $0.at }
    }

    private func callPlays(_ plan: PlaybackPlan, at time: Double) -> Bool {
        !plan.callSilent.contains { $0.contains(time) }
    }

    @Test func eachPersonPlaysFromTheTrackTheyreClearestIn() throws {
        let plan = try #require(PlaybackPlan(conversation([(10, 20, "Dana", .systemAudio), (22, 30, "Ron", .systemAudio), (32, 40, "Maya", .systemAudio)])))

        // Dana's line starts when the Transcript says, though the microphone heard her 0.6 seconds before.
        let dana = try #require(microphone(plan, at: 15))
        #expect(abs(dana - 14.4) < 1e-9)
        #expect(!callPlays(plan, at: 15))
        for time in [25.0, 35] {
            #expect(microphone(plan, at: time) == nil)
            #expect(callPlays(plan, at: time))
        }
        // The pause after her line stays hers.
        #expect(!callPlays(plan, at: 21))
    }

    @Test func bothTracksPlayWhilePeopleInEachTalkAtOnce() throws {
        let plan = try #require(PlaybackPlan(conversation([(10, 20, "Dana", .systemAudio), (15, 16, "Ron", .systemAudio), (24, 25, "Ron", .systemAudio)])))

        #expect(microphone(plan, at: 15.5) != nil)
        #expect(callPlays(plan, at: 15.5))
        #expect(!callPlays(plan, at: 12))
    }

    /// As someone muted on the call says to the people in the room.
    @Test func whatOnlyTheMicrophoneHasStillPlays() throws {
        let plan = try #require(PlaybackPlan(conversation([(10, 20, "Ron", .systemAudio), (14, 15, "Dana", .microphone)])))

        let own = try #require(microphone(plan, at: 14.5))
        #expect(abs(own - 14.5) < 1e-9)
        #expect(callPlays(plan, at: 14.5))
        #expect(microphone(plan, at: 12) == nil)
    }

    @Test func someoneWhoSaidTooLittleToTellPlaysFromBoth() throws {
        let plan = try #require(PlaybackPlan(conversation([(10, 20, "Avi", .systemAudio), (22, 30, "Ron", .systemAudio)])))

        let avi = try #require(microphone(plan, at: 15))
        #expect(abs(avi - 15) < 1e-9)
        #expect(callPlays(plan, at: 15))
    }

    @Test func aCallWithoutAnyoneInBothTracksPlaysAsItIs() {
        #expect(PlaybackPlan(conversation([(10, 20, "Dana", .microphone), (22, 30, "Ron", .systemAudio)], lead: nil)) == nil)
    }

    @Test func theMicrophonesOwnDelayCountsInItsPieces() throws {
        let plan = try #require(PlaybackPlan(conversation([(0.2, 20, "Dana", .systemAudio), (22, 30, "Ron", .systemAudio)])))

        let first = try #require(plan.microphonePieces(delay: 0.1, duration: 25).first { $0.source.upperBound > 5 })

        // From the track's start, which is 0.7 seconds into the call as it plays her.
        #expect(first.source.lowerBound == 0)
        #expect(abs(first.at - 0.7) < 1e-9)
    }
}
