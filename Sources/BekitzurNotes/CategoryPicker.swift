import BekitzurDomain
import Foundation

/// Picks the category a Conversation broadly belongs to, from the user's own, the one they'd sort it into; none when
/// none fits. The model never makes one up: its reply is held to their names.
public struct CategoryPicker {
    private let model: LanguageModel

    public init(model: LanguageModel) {
        self.model = model
    }

    /// For a Conversation whose Notes are written: what kind of Conversation it was shows in its title and Notes, and how
    /// many people talked in its turns, without its transcript.
    /// - Returns: One of `categories`, or nil when none fits or the reply doesn't decode.
    public func category(title: String, notes: Notes, turns: [Turn], among categories: [String]) -> String? {
        reply(title: title, notes: notes, turns: turns, among: categories).flatMap { Self.category(in: $0, among: categories) }
    }

    /// The model's reply as it gave it, with what it took the conversation for.
    public func reply(title: String, notes: Notes, turns: [Turn], among categories: [String]) -> String? {
        guard !categories.isEmpty else { return nil }
        return try? model.complete(
            system: Self.instructions,
            user: Self.request(categories, title: title, notes: notes, people: Self.people(in: turns)),
            grammar: Self.grammar(categories),
            maxTokens: Self.replyTokens(categories)
        ).text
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

    /// The category the reply names, if it's one of them and it fits.
    public static func category(in reply: String, among categories: [String]) -> String? {
        struct Reply: Decodable {
            let closest: String
            let fits: Bool
        }
        guard let reply = try? JSONDecoder().decode(Reply.self, from: Data(reply.utf8)), reply.fits else { return nil }
        return categories.first { $0 == reply.closest }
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
