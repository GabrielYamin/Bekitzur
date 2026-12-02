import BekitzurDomain
import Testing
@testable import BekitzurNotes

/// The question that picks a Conversation's category: the model sees the Conversation, then the user's categories, and
/// its reply says what the conversation was, names the closest of them, and says whether it fits.
struct CategoryPromptTests {
    private let categories = ["Customer calls", "Team meetings", "פגישות אחד על אחד"]

    private func notes() -> Notes {
        var notes = Notes()
        notes.title = "Customer call: Northwind"
        notes.summary = "Northwind moves to the annual plan once single sign-on is ready."
        notes.decisions = [Decision(text: "Offer Northwind the annual plan with SSO included.", sourceTurns: ["T004"])]
        notes.actionItems = [ActionItem(text: "Send Northwind the updated pricing sheet", owner: "Maya", sourceTurns: ["T009"])]
        return notes
    }

    @Test func theConversationComesFirstThenTheCategories() {
        let request = CategoryPicker.request(categories, title: "Northwind call", notes: notes(), people: 2)
        let summary = request.range(of: "Northwind moves to the annual plan")
        let list = request.range(of: "- Customer calls")
        #expect(request.contains("Title: Northwind call"))
        #expect(request.contains("People who talked: 2"))
        #expect(request.contains("- Offer Northwind the annual plan with SSO included."))
        #expect(request.contains("- Send Northwind the updated pricing sheet"))
        #expect(request.contains("- פגישות אחד על אחד"))
        #expect(summary != nil)
        #expect(list != nil)
        if let summary, let list { #expect(summary.upperBound < list.lowerBound) }
    }

    @Test func theReplyCanOnlyNameACategory() {
        let grammar = CategoryPicker.grammar(categories)
        #expect(grammar.contains(#""\"conversation\":" ws text "," ws "\"closest\":" ws name "," ws "\"fits\":" ws ("true" | "false")"#))
        #expect(grammar.contains(#""\"Customer calls\"""#))
        #expect(grammar.contains(#""\"Team meetings\"""#))
        #expect(grammar.contains(#""\"פגישות אחד על אחד\"""#))
    }

    /// A name with quotes is a JSON string with escapes, which the grammar has to match as written.
    @Test func aNameWithQuotesIsEscapedTwice() {
        let grammar = CategoryPicker.grammar([#"Q&A "live""#])
        #expect(grammar.contains(#"name ::= "\"Q&A \\\"live\\\"\"""#))
    }

    @Test func theClosestCategoryCountsOnlyWhenItFits() {
        let fits = CategoryPicker.choice(in: #"{"conversation": "Teammates syncing on a release", "closest": "Team meetings", "fits": true}"#)
        let closestOnly = CategoryPicker.choice(in: #"{"conversation": "A candidate's interview", "closest": "Team meetings", "fits": false}"#)
        let unknown = CategoryPicker.choice(in: #"{"conversation": "A candidate's interview", "closest": "Interviews", "fits": true}"#)
        let unreadable = CategoryPicker.choice(in: "Team meetings")
        let picked = fits.flatMap { CategoryPicker.fitting($0, among: categories) }
        let notPicked = closestOnly.flatMap { CategoryPicker.fitting($0, among: categories) }
        let notTheirs = unknown.flatMap { CategoryPicker.fitting($0, among: categories) }
        #expect(picked == "Team meetings")
        #expect(closestOnly?.fits == false)
        #expect(notPicked == nil)
        #expect(notTheirs == nil)
        #expect(unreadable == nil)
    }

    /// Asked once none fits, after the decision rather than with it: offered in the same request, a category to make turned
    /// code reviews away from Team meetings.
    @Test func aCategoryToMakeIsAskedForOnceNoneFits() {
        let request = CategoryPicker.request(categories, title: "Northwind call", notes: notes(), people: 2)
        let fresh = CategoryPicker.newCategoryRequest(suggested: [], in: .english)
        let again = CategoryPicker.newCategoryRequest(suggested: ["Infrastructure", "Hiring"], in: .hebrew)
        #expect(!request.contains("category to make"))
        #expect(fresh.contains("one to three English words"))
        #expect(!fresh.contains("suggested for another conversation"))
        #expect(again.contains("one to three Hebrew words"))
        #expect(again.contains("as written: Infrastructure, Hiring."))
    }

    @Test func theCategoryToMakeIsTheNameTheReplyGives() {
        let named = CategoryPicker.newCategory(in: #"{"category": " Audio tests "}"#)
        let blank = CategoryPicker.newCategory(in: #"{"category": "  "}"#)
        let unreadable = CategoryPicker.newCategory(in: "Audio tests")
        #expect(named == "Audio tests")
        #expect(blank == nil)
        #expect(unreadable == nil)
    }

    /// A voice separated out of a moment of crosstalk said a few words; it doesn't make a one-on-one a meeting of three.
    @Test func onlyPeopleWhoSaidMoreThanAFewWordsCount() {
        let long = Array(repeating: "word", count: 60).joined(separator: " ")
        let turns = [
            Turn(id: "T001", speaker: "Dana", text: long),
            Turn(id: "T002", speaker: "Speaker 2", text: long),
            Turn(id: "T003", speaker: "Speaker 3", text: "yes, right"),
            Turn(id: "T004", speaker: "Dana", text: long),
        ]
        let people = CategoryPicker.people(in: turns)
        let nobody = CategoryPicker.people(in: [])
        #expect(people == 2)
        #expect(nobody == 0)
    }

    @Test func withoutTurnsTheRequestDoesNotSayHowManyTalked() {
        let request = CategoryPicker.request(categories, title: "Northwind call", notes: notes(), people: 0)
        #expect(!request.contains("People who talked"))
    }
}
