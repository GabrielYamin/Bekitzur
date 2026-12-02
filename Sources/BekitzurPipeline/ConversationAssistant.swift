import BekitzurDomain
import BekitzurNotes
import Foundation

/// Chats about Conversations, one Conversation at a time. The language model and the last Conversation's transcript
/// stay loaded for follow-up messages until nobody has sent anything for a while.
public actor ConversationAssistant {
    private var chat: ConversationChat?
    private var conversation: String?
    /// The model categorizing Conversations and suggesting categories uses, kept for the next one; never loaded alongside
    /// the chat's, since two copies don't fit a 32 GB Mac.
    private var picker: LanguageModel?
    private var lastUse = Date.distantPast

    public init() {}

    /// - Parameters:
    ///   - transcript: The Transcript with the user's fixes; when it changes, the chat starts over.
    ///   - notes: The Notes as they are now, which the reply can change.
    ///   - earlier: The messages already sent about this Conversation, with the changes and answers the user was shown,
    ///     for a chat that starts over.
    ///   - attached: Another Conversation the user picked to bring in with the message.
    ///   - others: The other Conversations a message can name, for the chat to find the one it means.
    public func send(
        _ message: String,
        about id: String,
        transcript: Transcript,
        notes: Notes,
        date: Date,
        language: ConversationLanguage,
        after earlier: [ChatExchange] = [],
        bringing attached: ChatReference? = nil,
        from others: OtherConversations? = nil
    ) throws -> ChatReply {
        defer { lastUse = Date() }
        let turns = NotesWriter.turns(from: transcript)
        if conversation != id || chat?.turns != turns {
            chat = nil
            picker = nil
            chat = ConversationChat(model: try LanguageModel(modelURL: BekitzurPaths.languageModel), turns: turns, date: date, language: language)
            conversation = id
        }
        return try chat!.send(message, notes: notes, after: earlier, bringing: attached, from: others)
    }

    /// The category a Conversation broadly belongs to, from its title, Notes, and how many people talked in its turns: one
    /// of `categories`, or when none fits, maybe one to make, preferring one of those `suggested` for others.
    public func category(
        for title: String,
        notes: Notes,
        turns: [Turn],
        among categories: [String],
        suggested: [String],
        in language: ConversationLanguage
    ) throws -> CategoryPick {
        defer { lastUse = Date() }
        try loadPicker()
        return CategoryPicker(model: picker!).pick(title: title, notes: notes, turns: turns, among: categories, suggested: suggested, in: language)
    }

    /// Categories by what the Conversations are mostly about, besides the user's own.
    public func suggestCategories(
        for entries: [CategorySuggester.Entry],
        besides categories: [String],
        in language: ConversationLanguage
    ) throws -> [CategorySuggester.Suggestion] {
        defer { lastUse = Date() }
        try loadPicker()
        return try CategorySuggester(model: picker!).suggestions(for: entries, besides: categories, in: language)
    }

    private func loadPicker() throws {
        guard picker == nil else { return }
        chat = nil
        conversation = nil
        picker = try LanguageModel(modelURL: BekitzurPaths.languageModel, contextSize: 4_096)
    }

    /// Frees the memory of the model categorizing uses, for processing to load its own.
    public func unloadPicker() {
        picker = nil
    }

    /// The language model's last reply, before its quotes were checked.
    public var lastReply: String { chat?.lastReply ?? "" }

    /// Frees the model's memory if nobody has sent anything for `seconds`.
    public func unload(ifIdleFor seconds: TimeInterval) {
        guard Date().timeIntervalSince(lastUse) >= seconds else { return }
        chat = nil
        conversation = nil
        picker = nil
    }
}
