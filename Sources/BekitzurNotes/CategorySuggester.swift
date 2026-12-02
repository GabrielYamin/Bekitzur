import BekitzurDomain
import Foundation

/// Suggests categories by subject from the Conversations themselves: what they're mostly about that comes up again and
/// again, besides what the user's categories cover already.
public struct CategorySuggester {
    /// A Conversation as the suggestions see it.
    public struct Entry: Sendable {
        public let title: String
        public let notes: Notes
        public let turns: [Turn]

        public init(title: String, notes: Notes, turns: [Turn]) {
            self.title = title
            self.notes = notes
            self.turns = turns
        }
    }

    /// A category to add, with the Conversations it would take, by their place in the entries.
    public struct Suggestion: Sendable, Equatable {
        public var name: String
        public var conversations: [Int]
    }

    private let model: LanguageModel

    public init(model: LanguageModel) {
        self.model = model
    }

    /// - Parameters:
    ///   - categories: The user's categories so far, which the suggestions leave out.
    ///   - language: The language to name them in.
    /// - Returns: Up to six, the ones taking the most Conversations first, each taking two or more and a Conversation in
    ///   one of them at most.
    public func suggestions(for entries: [Entry], besides categories: [String], in language: ConversationLanguage) throws -> [Suggestion] {
        guard entries.count >= 2 else { return [] }
        let reply = try model.complete(
            system: Self.instructions,
            user: Self.request(entries, besides: categories, in: language),
            grammar: Self.grammar,
            maxTokens: Self.replyTokens(entries.count)
        )
        return Self.suggestions(in: reply.text, count: entries.count, besides: categories)
    }

    static let instructions = "You help the user sort their recorded conversations, their meetings and calls, into categories."

    /// A line for each Conversation: its title, how many people talked, and its summary's first sentence.
    static func request(_ entries: [Entry], besides categories: [String], in language: ConversationLanguage) -> String {
        let lines = entries.enumerated().map { index, entry in
            "\(index + 1). \(entry.title) (\(CategoryPicker.people(in: entry.turns)) people talked): \(firstSentence(of: entry.notes.summary))"
        }
        return """
        The user's conversations, one a line: the title, how many people talked, and what it was about.
        \(lines.joined(separator: "\n"))

        The user's categories so far: \(categories.isEmpty ? "none yet" : categories.joined(separator: ", "))

        Suggest up to 6 new categories by subject: what these conversations are mostly about that comes up again and again, and that none of the user's categories covers already. Name each in one to three \(language == .hebrew ? "Hebrew" : "English") words, broad enough for several conversations, like an area of work, not one project or product. Put a conversation in one of them at most, by its number, only where it's mostly about that subject, and leave out the ones the user's categories cover. Each needs at least 2 conversations; suggest none if no subject comes up more than once.
        """
    }

    static let grammar = #"""
    root ::= "{" ws "\"categories\":" ws "[" ws (item (ws "," ws item){0,5})? ws "]" ws "}"
    item ::= "{" ws "\"name\":" ws name ws "," ws "\"conversations\":" ws "[" ws number (ws "," ws number)+ ws "]" ws "}"
    name ::= "\"" [^"\\\n]{2,40} "\""
    number ::= [1-9] [0-9]{0,3}
    ws ::= [ \t\n]{0,20}
    """#

    /// The model sometimes put a conversation under two suggestions, and suggested a subject the user has: each keeps
    /// only the conversations no suggestion before it took, and one the user has, or left with fewer than two, goes.
    static func suggestions(in reply: String, count: Int, besides categories: [String]) -> [Suggestion] {
        struct Reply: Decodable {
            struct Item: Decodable {
                let name: String
                let conversations: [Int]
            }
            let categories: [Item]
        }
        guard let items = try? JSONDecoder().decode(Reply.self, from: Data(reply.utf8)).categories else { return [] }
        var names = categories
        var taken = Set<Int>()
        var suggestions: [Suggestion] = []
        for item in items {
            let name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !names.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) else { continue }
            let conversations = Set(item.conversations.map { $0 - 1 }).filter { (0..<count).contains($0) && !taken.contains($0) }.sorted()
            guard conversations.count >= 2 else { continue }
            names.append(name)
            taken.formUnion(conversations)
            suggestions.append(Suggestion(name: name, conversations: conversations))
        }
        return suggestions.sorted { $0.conversations.count > $1.conversations.count }
    }

    /// The names and a number for each Conversation they take.
    static func replyTokens(_ count: Int) -> Int {
        200 + 4 * count
    }

    private static func firstSentence(of summary: String) -> String {
        let sentence = summary.range(of: ". ").map { String(summary[..<$0.lowerBound]) + "." } ?? summary
        return String(sentence.prefix(200))
    }
}
