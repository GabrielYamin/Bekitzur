import BekitzurDomain
import Testing
@testable import BekitzurPipeline
@testable import BekitzurSpeakers

/// A call's tracks transcribed each on its own, then put together.
struct EachTrackTests {
    private func segment(_ words: [(Double, String)], input: RecordingInput? = nil) -> TranscriptSegment {
        let timed = words.map { TranscriptWord(start: $0.0, end: $0.0 + 0.3, text: $0.1) }
        return TranscriptSegment(start: timed[0].start, end: timed.last!.end, text: timed.map(\.text).joined(separator: " "), words: timed, input: input)
    }

    /// The user says "בא לי לישון" over the other person; from both tracks summed, only one of them is transcribed.
    @Test func bothTracksWordsAreKeptEachTaggedWithItsTrack() {
        let system = Transcript(language: .hebrew, segments: [segment([(5.6, "גם"), (5.8, "לי,")]), segment([(7.2, "אבל"), (7.5, "יש"), (7.8, "קפה")])])
        let microphone = Transcript(language: .hebrew, segments: [segment([(5.66, "בא"), (5.8, "לי"), (6.0, "לישון")])])

        let merged = ConversationProcessor.merging(microphone: microphone, system: system, microphoneSpeech: [5.6...6.4])

        #expect(merged.segments.map(\.text) == ["גם לי,", "בא לי לישון", "אבל יש קפה"])
        #expect(merged.segments.map(\.input) == [.systemAudio, .microphone, .systemAudio])
    }

    @Test func whatsLeftOfTheOtherSideInTheMicrophoneGoes() {
        let system = Transcript(language: .hebrew, segments: [segment([(10.0, "סוג"), (10.3, "של"), (10.6, "ראש"), (10.9, "הממשלה")])])
        let microphone = Transcript(language: .hebrew, segments: [segment([(9.0, "כן"), (10.05, "סוג"), (10.32, "של"), (10.7, "ראש"), (12.0, "הבנתי")])])

        let merged = ConversationProcessor.merging(microphone: microphone, system: system, microphoneSpeech: [8.9...12.4])

        #expect(merged.segments.filter { $0.input == .microphone }.flatMap { $0.words ?? [] }.map(\.text) == ["כן", "הבנתי"])
    }

    /// The microphone hears someone in the room 0.65 seconds before the call brings them back.
    @Test func whatTheCallRepeatsOfSomeoneInTheRoomIsWrittenOnce() {
        let system = Transcript(language: .hebrew, segments: [segment([(10.65, "סוג"), (10.95, "של"), (11.25, "בדיקה")])])
        let microphone = Transcript(language: .hebrew, segments: [segment([(10.0, "סוג"), (10.3, "של"), (10.6, "בדיקה"), (12.0, "הבנתי")])])

        let merged = ConversationProcessor.merging(microphone: microphone, system: system, microphoneSpeech: [9.9...12.4], roomLead: 0.65)

        #expect(merged.segments.filter { $0.input == .microphone }.flatMap { $0.words ?? [] }.map(\.text) == ["הבנתי"])
    }

    /// Speech recognition can write "תודה רבה לך, אדוני היושב-ראש" where the microphone is silent.
    @Test func microphoneWordsAwayFromItsSpeechGo() {
        let system = Transcript(language: .hebrew, segments: [segment([(55.6, "וקצת"), (56.0, "אג'נדה,"), (57.7, "וכל")])])
        let microphone = Transcript(language: .hebrew, segments: [
            segment([(57.42, "תודה"), (57.68, "רבה"), (57.68, "לך,")]),
            segment([(64.17, "מה"), (64.5, "הבעיה?")]),
        ])

        let merged = ConversationProcessor.merging(microphone: microphone, system: system, microphoneSpeech: [64.1...65.0])

        #expect(merged.segments.filter { $0.input == .microphone }.map(\.text) == ["מה הבעיה?"])
    }

    /// Keystrokes are as loud as speech to the echo check, and speech recognition wrote "Hvað er það?" over them; the
    /// speech detector hears no speech there.
    @Test func microphoneWordsTheSpeechDetectorDoesntHearGo() {
        let microphone = Transcript(language: .english, segments: [segment([(17.26, "Hey"), (17.5, "guys.")]), segment([(68.41, "Hvað"), (68.55, "er"), (68.65, "það?")])])
        let system = Transcript(language: .english, segments: [segment([(67.65, "with"), (68.73, "the"), (68.99, "savvy")])])
        let speech = ConversationProcessor.overlaps([14.0...18.7, 68.2...68.9], [14.04...14.89, 16.85...18.73])

        let merged = ConversationProcessor.merging(microphone: microphone, system: system, microphoneSpeech: speech)

        #expect(speech == [14.04...14.89, 16.85...18.7])
        #expect(merged.segments.filter { $0.input == .microphone }.map(\.text) == ["Hey guys."])
    }

    @Test func aStretchFromOneTrackGoesToAVoiceHeardThere() {
        let turns = [
            SpeakerTurn(voice: "system S1", start: 0, end: 10, embedding: [1, 0], input: .systemAudio),
            SpeakerTurn(voice: "microphone S1", start: 4, end: 6, embedding: [0, 1], input: .microphone),
        ]
        let speakers = Speakers.speakers(from: turns)

        let attributed = Speakers.attribute([segment([(4.5, "אני"), (5.0, "לא")], input: .systemAudio), segment([(4.5, "בא"), (5.0, "לי")], input: .microphone)], turns: turns, speakers: speakers)

        #expect(attributed.map(\.speaker) == ["Speaker 1", "Speaker 2"])
    }

    /// What the microphone makes of the other side's voice comes out as words of theirs, misheard.
    @Test func microphoneWordsOfAVoiceInTheSystemAudioAreLeftOut() {
        let turns = [
            SpeakerTurn(voice: "system S1", start: 0, end: 10, embedding: [1, 0], input: .systemAudio),
            SpeakerTurn(voice: "system S1", start: 2, end: 3, embedding: [1, 0], input: .microphone),
            SpeakerTurn(voice: "microphone S1", start: 6, end: 7, embedding: [0, 1], input: .microphone),
        ]
        let segments = [segment([(2.2, "שתי"), (2.5, "האוות")], input: .microphone), segment([(2.2, "שתי"), (2.5, "הערות")], input: .systemAudio), segment([(6.2, "בדיוק")], input: .microphone)]

        let attributed = Speakers.attribute(segments, turns: turns, speakers: Speakers.speakers(from: turns))

        #expect(attributed.map(\.text) == ["שתי הערות", "בדיוק"])
        #expect(attributed.map(\.speaker) == ["Speaker 1", "Speaker 2"])
    }

    /// Someone beside the recording Mac who's on the call too: their words are left out of the microphone while anyone
    /// talks in the call, also when they're a copy of someone else's (at 13 seconds). Someone else in the room talking
    /// over them keeps theirs, and so do they while the call is quiet, as when they're muted there.
    @Test func onlyCopiesOfTheCallAreLeftOutOfTheMicrophone() {
        let turns = [
            SpeakerTurn(voice: "system S1", start: 0, end: 10, embedding: [1, 0, 0], input: .systemAudio),
            SpeakerTurn(voice: "system S1", start: 0, end: 4, embedding: [1, 0, 0], input: .microphone),
            SpeakerTurn(voice: "microphone S2", start: 5, end: 6, embedding: [0, 1, 0], input: .microphone),
            SpeakerTurn(voice: "system S3", start: 12, end: 15, embedding: [0, 0, 1], input: .systemAudio),
            SpeakerTurn(voice: "system S1", start: 12.8, end: 14, embedding: [1, 0, 0], input: .microphone),
            SpeakerTurn(voice: "system S1", start: 20, end: 22, embedding: [1, 0, 0], input: .microphone),
        ]
        let segments = [
            segment([(2.0, "נתחיל"), (2.4, "עכשיו")], input: .systemAudio),
            segment([(2.0, "נתחיל"), (2.4, "עכשו"), (5.2, "רגע"), (5.5, "אחד")], input: .microphone),
            segment([(13.0, "קודם"), (13.4, "כול")], input: .systemAudio),
            segment([(13.1, "קוד"), (13.4, "כל")], input: .microphone),
            segment([(20.5, "אני"), (20.9, "מושתק")], input: .microphone),
        ]

        let attributed = Speakers.attribute(segments, turns: turns, speakers: Speakers.speakers(from: turns))

        #expect(attributed.map(\.text) == ["נתחיל עכשיו", "רגע אחד", "קודם כול", "אני מושתק"])
        #expect(attributed.map(\.speaker) == ["Speaker 1", "Speaker 2", "Speaker 3", "Speaker 1"])
    }
}
