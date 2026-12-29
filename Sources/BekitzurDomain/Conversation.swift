import Foundation

public enum ConversationStatus: String, Codable, Sendable {
    case recording, processing, unreviewed, reviewed, failed
}

/// A Conversation as listed in the library.
public struct ConversationInfo: Codable, Identifiable, Sendable, Hashable {
    /// The folder name, from the start time: "2026-10-19-143012".
    public var id: String
    public var startedAt: Date
    public var endedAt: Date?
    /// The language it's transcribed in; nil until it's detected from the first speech.
    public var language: ConversationLanguage?
    /// How many people spoke, when the user said; otherwise speaker separation decides.
    public var people: Int?
    public var status: ConversationStatus
    /// What processing is doing right now, while status is processing.
    public var step: String?
    public var title: String?
    /// The user gave it its title, which writing the Notes again keeps.
    public var renamed: Bool?
    /// With every Action Item done, the user said not now to deleting it; asked again from then.
    public var suggestDeletingAfter: Date?
    public var error: String?
    /// Something the user should check, like a track that recorded only silence.
    public var warning: String?
    /// Seconds the microphone track plays later than the system audio track so a call's two tracks line up: 0 for
    /// recordings lined up while recording, measured once for the others, nil until then.
    public var microphoneDelay: Double?
    /// How much later the system audio track plays, along the call, so the other side lines up with the copy the
    /// microphone heard: measured after recording, on the microphone as `microphoneDelay` places it. Empty when the
    /// microphone didn't hear the call, as with headphones; nil until measured.
    public var systemAudioDelays: [TrackDelay]?
    /// People who talked at once are still to be separated, which happens after the Notes are written.
    public var separating: Bool?
    /// Its `ConversationCategory`, by ID; nil without one.
    public var category: UUID?
    /// The category is Bekitzur's suggestion, which the user hasn't kept or changed yet.
    public var categorySuggested: Bool?
    /// A category Bekitzur suggests making for it, by subject, since none of the user's fits; it's only made if the user
    /// adds it.
    public var newCategory: String?

    public init(id: String, startedAt: Date, language: ConversationLanguage? = nil, status: ConversationStatus) {
        self.id = id
        self.startedAt = startedAt
        self.language = language
        self.status = status
    }
}

/// A Speaker found in one Conversation, kept with its embedding so the user can name it later.
public struct ConversationSpeaker: Codable, Sendable, Equatable {
    public var label: String
    public var speechSeconds: Double
    public var embedding: [Float]
    public var naming: SpeakerNaming
    /// The track to play them from in a call with someone heard by both, first in the room and then through the call
    /// (`PlaybackPlan`); nil otherwise, and for someone who said too little to tell.
    public var playsFrom: RecordingInput?

    public init(label: String, speechSeconds: Double, embedding: [Float], naming: SpeakerNaming) {
        self.label = label
        self.speechSeconds = speechSeconds
        self.embedding = embedding
        self.naming = naming
    }

    public var displayName: String {
        if case .named(let name, _) = naming { return name }
        return label
    }

    /// It's shown under a name, one the user gave it or a Participant's it was recognized as, not only suggested one.
    public var isNamed: Bool {
        if case .named = naming { return true }
        return false
    }
}

/// A stretch where two Speakers or more talked at once, by their labels, which naming them doesn't change.
public struct TalkingAtOnce: Codable, Sendable, Equatable {
    public var start: Double
    public var end: Double
    public var speakers: [String]

    public init(start: Double, end: Double, speakers: [String]) {
        self.start = start
        self.end = end
        self.speakers = speakers
    }
}

/// Everything processing produces for a Conversation.
public struct ProcessedConversation: Codable, Sendable, Equatable {
    public var transcript: Transcript
    public var speakers: [ConversationSpeaker]
    /// The numbered turns the Notes' Sources point to, from the Transcript with the user's fixes applied.
    public var turns: [Turn]
    public var notes: Notes
    /// The user's fixes to the Transcript when the Notes were written; the Notes are behind when these differ.
    public var notesFixes: Set<TranscriptFlags.Word>?
    /// The user's notes when the Notes were written; the Notes are behind when the notes have changed since.
    public var notesYourNotes: [UserNote]?
    /// The user changed the Notes, which writing them again replaces.
    public var notesEdited: Bool?
    /// Separating people who talked at once, after the Notes were written, changed lines they cite.
    public var separationChangedNotes: Bool?
    /// Where the Speakers' timeline heard two of them or more talk at once. Speech recognition, writing one stream of
    /// words, times the words of people who talk at once one after the other, so the Transcript groups their lines by
    /// these too.
    public var together: [TalkingAtOnce]?
    /// Seconds from when the microphone hears the people in the room who are also on the call to when the call has them,
    /// which is when the Transcript does; nil without anyone like that.
    public var roomLead: Double?

    public init(transcript: Transcript, speakers: [ConversationSpeaker], turns: [Turn], notes: Notes, notesFixes: Set<TranscriptFlags.Word>? = nil, notesEdited: Bool? = nil) {
        self.transcript = transcript
        self.speakers = speakers
        self.turns = turns
        self.notes = notes
        self.notesFixes = notesFixes
        self.notesEdited = notesEdited
    }

    /// Everyone who talked, as the Conversation shows them: a name once however many Speakers have it, and a Speaker
    /// without one by its label.
    public var everyone: [String] {
        var seen = Set<String>()
        return speakers.map(\.displayName).filter { seen.insert($0).inserted }
    }

    /// Who an Action Item can be for, to pick an Owner from: the Speakers, the named ones first, and those without a name
    /// by their label ("Speaker 2"), which naming them later changes in the Owners too; then anyone else the Notes have as
    /// an Owner, like someone named who wasn't there.
    public var ownerChoices: [String] {
        var choices: [String] = []
        func choose(_ name: String) {
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty, !choices.contains(name) { choices.append(name) }
        }
        for speaker in speakers where speaker.isNamed { choose(speaker.displayName) }
        for speaker in speakers where !speaker.isNamed { choose(speaker.label) }
        for owner in notes.actionItems.compactMap(\.owner) { choose(owner) }
        return choices
    }

    /// Shows a person under a new name everywhere in the Conversation, as `renamingSpeaker` does for each Speaker named
    /// as them; a Speaker only suggested as them keeps the suggestion, under the new name.
    public func renamingPerson(_ name: String, to newName: String) -> ProcessedConversation {
        var result = self
        for speaker in speakers {
            switch speaker.naming {
            case .named(let named, _) where named == name:
                result = result.renamingSpeaker(speaker.label, to: newName)
            case .suggested(let suggested, let similarity) where suggested == name:
                if let i = result.speakers.firstIndex(where: { $0.label == speaker.label }) {
                    result.speakers[i].naming = .suggested(newName, similarity: similarity)
                }
            default:
                break
            }
        }
        return result
    }

    /// Shows a Speaker under a new name everywhere: Transcript, turns, Owners, and the Notes' text.
    public func renamingSpeaker(_ label: String, to name: String) -> ProcessedConversation {
        guard let index = speakers.firstIndex(where: { $0.label == label }) else { return self }
        let old = speakers[index].displayName
        var result = self
        result.speakers[index].naming = .named(name, similarity: 1)
        guard old != name else { return result }

        let pattern = "(?<![\\p{L}\\p{N}])\(NSRegularExpression.escapedPattern(for: old))(?![\\p{L}\\p{N}])"
        guard let mention = try? NSRegularExpression(pattern: pattern) else { return result }
        func replace(_ text: String) -> String {
            mention.stringByReplacingMatches(
                in: text,
                range: NSRange(text.startIndex..., in: text),
                withTemplate: NSRegularExpression.escapedTemplate(for: name)
            )
        }

        for i in result.transcript.segments.indices where result.transcript.segments[i].speaker == old {
            result.transcript.segments[i].speaker = name
        }
        for i in result.turns.indices where result.turns[i].speaker == old {
            result.turns[i].speaker = name
        }
        result.notes.title = replace(result.notes.title)
        result.notes.summary = replace(result.notes.summary)
        for i in result.notes.decisions.indices {
            result.notes.decisions[i].text = replace(result.notes.decisions[i].text)
        }
        for i in result.notes.actionItems.indices {
            if result.notes.actionItems[i].owner == old { result.notes.actionItems[i].owner = name }
            result.notes.actionItems[i].text = replace(result.notes.actionItems[i].text)
        }
        for i in result.notes.openQuestions.indices {
            result.notes.openQuestions[i].text = replace(result.notes.openQuestions[i].text)
        }
        result.notesFixes = result.notesFixes.map { fixes in
            Set(fixes.map { fix in
                var fix = fix
                if fix.saidBy == old { fix.saidBy = name }
                return fix
            })
        }
        return result
    }
}
