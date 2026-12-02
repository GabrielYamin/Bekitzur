import BekitzurDomain
import Foundation

/// What the picker found for a Conversation: one of the user's categories, or, when none fits, maybe a category to make.
public struct CategoryPick: Sendable, Equatable {
    public var category: String?
    /// By subject, for the user to add or not; Bekitzur never makes it on its own.
    public var newCategory: String?

    public init(category: String? = nil, newCategory: String? = nil) {
        self.category = category
        self.newCategory = newCategory
    }
}

/// Picks the category a Conversation broadly belongs to, from the user's own, the one they'd sort it into; when none
/// fits, it suggests one to make. The model never puts a Conversation in a category the user doesn't have: the one it
/// picks is held to their names.
public struct CategoryPicker {
    private let model: LanguageModel

    public init(model: LanguageModel) {
        self.model = model
    }

    /// For a Conversation whose Notes are written: what kind of Conversation it was shows in its title and Notes, and how
    /// many people talked in its turns, without its transcript.
    /// - Parameters:
    ///   - suggested: Categories suggested to make for other Conversations, to suggest again where one fits, so
    ///     Conversations about one subject get one name.
    ///   - language: The language to name a category to make in.
    public func pick(
        title: String,
        notes: Notes,
        turns: [Turn],
        among categories: [String],
        suggested: [String] = [],
        in language: ConversationLanguage = .english
    ) -> CategoryPick {
        reply(title: title, notes: notes, turns: turns, among: categories, suggested: suggested, in: language)?.pick ?? CategoryPick()
    }

    /// The model's replies as it gave them, with what it took the conversation for, and what they come to.
    public func reply(
        title: String,
        notes: Notes,
        turns: [Turn],
        among categories: [String],
        suggested: [String] = [],
        in language: ConversationLanguage = .english
    ) -> (text: String, pick: CategoryPick)? {
        guard !categories.isEmpty, let first = try? model.complete(
            system: Self.instructions,
            user: Self.request(categories, title: title, notes: notes, people: Self.people(in: turns)),
            grammar: Self.grammar(categories),
            maxTokens: Self.replyTokens(categories)
        ) else { return nil }
        guard let choice = Self.choice(in: first.text) else { return (first.text, CategoryPick()) }
        if choice.fits { return (first.text, CategoryPick(category: Self.fitting(choice, among: categories))) }
        guard let second = try? model.continueChat(
            user: Self.newCategoryRequest(suggested: suggested, in: language),
            grammar: Self.newCategoryGrammar,
            maxTokens: 40
        ) else { return (first.text, CategoryPick()) }
        return (first.text + "\n" + second.text, CategoryPick(newCategory: Self.newCategory(in: second.text)))
    }

    static let instructions = "You sort the user's recorded conversations, their meetings and calls, into the categories they made."

    /// How many people talked tells a one-on-one from a meeting, which the Notes rarely say.
    static func request(_ categories: [String], title: String, notes: Notes, people: Int) -> String {
        var conversation = ["Title: \(title)"]
        if people > 0 { conversation.append("People who talked: \(people)") }
        conversation.append("Summary: \(notes.summary)")
        let decisions = notes.decisions.prefix(8).map { "- \($0.text)" }
        if !decisions.isEmpty { conversation.append("Decisions:\n" + decisions.joined(separator: "\n")) }
        let actions = notes.actionItems.prefix(8).map { "- \($0.text)" }
        if !actions.isEmpty { conversation.append("Action items:\n" + actions.joined(separator: "\n")) }
        return """
        The conversation:
        \(conversation.joined(separator: "\n"))

        The user's categories:
        \(categories.map { "- \($0)" }.joined(separator: "\n"))

        First say in a few English words what this conversation was: who it was between, like teammates, a manager and their report, a customer, a vendor, or a candidate, and what it was mostly about. Then give the category closest to it, its name exactly as written. A category can be a kind of conversation, judged by who it was between and what for, or a subject, judged by what the conversation was mostly about; either way, not by a word it shares with the category's name. Then say whether it fits: true if the user would sort this conversation into it, false if it's only the closest of categories that don't fit.
        """
    }

    /// What the conversation was comes first, and whether the closest category fits after it: asked for a name or null
    /// straight away, the model never gave null, and after saying what the conversation was, it still put a sync between
    /// teammates in Vendors.
    static func grammar(_ categories: [String]) -> String {
        let names = categories.map { literal(json($0)) }.joined(separator: " | ")
        return #"""
        root ::= "{" ws "\"conversation\":" ws text "," ws "\"closest\":" ws name "," ws "\"fits\":" ws ("true" | "false") ws "}"
        text ::= "\"" [^"\\\n]{1,120} "\""
        name ::= \#(names)
        ws ::= [ \t\n]{0,20}
        """#
    }

    /// Asked in the same chat once none fits, after the decision rather than with it: offered in the same request, a
    /// category to make turned code reviews away from Team meetings.
    static func newCategoryRequest(suggested: [String], in language: ConversationLanguage) -> String {
        let again = suggested.isEmpty
            ? ""
            : " If it's about the same subject as one suggested for another conversation, give that one, as written: \(suggested.joined(separator: ", "))."
        return "Then suggest a category to make for it: the subject it was mostly about, in one to three \(language == .hebrew ? "Hebrew" : "English") words, like an area of work, broad enough for other conversations about it, but not a kind of meeting, like a sync or a review, and not one project or product.\(again)"
    }

    static let newCategoryGrammar = #"""
    root ::= "{" ws "\"category\":" ws name ws "}"
    name ::= "\"" [^"\\\n]{2,40} "\""
    ws ::= [ \t\n]{0,20}
    """#

    /// The closest category and whether it fits, as the reply gives them.
    static func choice(in reply: String) -> (closest: String, fits: Bool)? {
        struct Reply: Decodable {
            let closest: String
            let fits: Bool
        }
        return (try? JSONDecoder().decode(Reply.self, from: Data(reply.utf8))).map { ($0.closest, $0.fits) }
    }

    /// The closest category, when it fits and it's one of them.
    static func fitting(_ choice: (closest: String, fits: Bool), among categories: [String]) -> String? {
        choice.fits ? categories.first { $0 == choice.closest } : nil
    }

    static func newCategory(in reply: String) -> String? {
        struct Reply: Decodable {
            let category: String
        }
        let name = (try? JSONDecoder().decode(Reply.self, from: Data(reply.utf8)))?.category.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return name.isEmpty ? nil : name
    }

    /// The Speakers who said more than a few words: one separated out of a few seconds of crosstalk wasn't someone in the
    /// conversation.
    public static func people(in turns: [Turn]) -> Int {
        var words: [String: Int] = [:]
        for turn in turns {
            words[turn.speaker, default: 0] += turn.text.split(whereSeparator: \.isWhitespace).count
        }
        let total = words.values.reduce(0, +)
        return words.values.filter { $0 >= 20 && $0 * 100 >= total * 3 }.count
    }

    /// The reply is a few words on what the conversation was, a name, and whether it fits.
    static func replyTokens(_ categories: [String]) -> Int {
        150 + 2 * (categories.map(\.count).max() ?? 0)
    }

    /// The name as a JSON string, quotes and all, as the reply gives it.
    private static func json(_ name: String) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        return (try? encoder.encode(name)).flatMap { String(data: $0, encoding: .utf8) } ?? #""""#
    }

    /// Text the grammar matches as it is.
    private static func literal(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
