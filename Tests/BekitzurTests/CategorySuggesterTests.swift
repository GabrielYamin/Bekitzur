import BekitzurDomain
import Testing
@testable import BekitzurNotes

/// Suggesting categories by subject: the model reads a line for each Conversation, and what it suggests is cleaned up so
/// a Conversation counts under one suggestion and the user's own categories aren't suggested again.
struct CategorySuggesterTests {
    private func entry(_ title: String, summary: String, speakers: [String]) -> CategorySuggester.Entry {
        let words = Array(repeating: "word", count: 40).joined(separator: " ")
        var notes = Notes()
        notes.summary = summary
        let turns = speakers.enumerated().map { Turn(id: String(format: "T%03d", $0.offset + 1), speaker: $0.element, text: words) }
        return CategorySuggester.Entry(title: title, notes: notes, turns: turns)
    }

    @Test func eachConversationIsALineWithWhoTalkedAndItsFirstSentence() {
        let entries = [
            entry("Release sync", summary: "The team moved the release to Thursday. QA signs off first.", speakers: ["Dana", "Ron", "Maya"]),
            entry("Customer call: Northwind", summary: "Northwind wants single sign-on", speakers: ["Dana", "Speaker 2"]),
        ]
        let fresh = CategorySuggester.request(entries, besides: [], in: .english)
        let more = CategorySuggester.request(entries, besides: ["Hiring", "Budget"], in: .hebrew)
        #expect(fresh.contains("1. Release sync (3 people talked): The team moved the release to Thursday."))
        #expect(!fresh.contains("QA signs off first"))
        #expect(fresh.contains("2. Customer call: Northwind (2 people talked): Northwind wants single sign-on"))
        #expect(fresh.contains("The user's categories so far: none yet"))
        #expect(fresh.contains("English words"))
        #expect(more.contains("The user's categories so far: Hiring, Budget"))
        #expect(more.contains("Hebrew words"))
    }

    @Test func aConversationCountsUnderOneSuggestionAtMost() {
        let reply = #"{"categories": [{"name": "Infrastructure", "conversations": [1, 2, 3]}, {"name": "Security", "conversations": [3, 4, 5, 5]}, {"name": "Hiring", "conversations": [2, 3]}]}"#
        let suggestions = CategorySuggester.suggestions(in: reply, count: 5, besides: [])
        let names = suggestions.map(\.name)
        let taken = suggestions.map(\.conversations)
        #expect(names == ["Infrastructure", "Security"])
        #expect(taken == [[0, 1, 2], [3, 4]])
    }

    @Test func theUsersOwnCategoriesRepeatsAndStrayNumbersGo() {
        let reply = #"{"categories": [{"name": " hiring ", "conversations": [1, 2]}, {"name": "Planning", "conversations": [3, 9, 4, 0]}, {"name": "planning", "conversations": [5, 6]}, {"name": "Design", "conversations": [5, 6, 7]}]}"#
        let suggestions = CategorySuggester.suggestions(in: reply, count: 7, besides: ["Hiring"])
        let names = suggestions.map(\.name)
        let taken = suggestions.map(\.conversations)
        #expect(names == ["Design", "Planning"])
        #expect(taken == [[4, 5, 6], [2, 3]])
    }

    @Test func anUnreadableReplySuggestsNothing() {
        let suggestions = CategorySuggester.suggestions(in: "Infrastructure, Security", count: 5, besides: [])
        #expect(suggestions.isEmpty)
    }

    @Test func theReplyHasAtMostSixEachTakingTwoOrMore() {
        let grammar = CategorySuggester.grammar
        #expect(grammar.contains(#"(item (ws "," ws item){0,5})?"#))
        #expect(grammar.contains(#"number (ws "," ws number)+"#))
    }
}
