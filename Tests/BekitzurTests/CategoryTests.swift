import Foundation
import Testing
@testable import BekitzurDomain
@testable import BekitzurLibrary

struct CategoryTests {
    private let calls = ConversationCategory(name: "Customer calls", color: .blue)
    private let team = ConversationCategory(name: "Team meetings", color: .yellow)

    @Test func aNameIsTrimmedAndMustBeNewWhateverTheCase() {
        let categories = [calls, team]
        let trimmed = categories.usableName("  Interviews ")
        let taken = categories.usableName("customer CALLS")
        let empty = categories.usableName("   ")
        #expect(trimmed == "Interviews")
        #expect(taken == nil)
        #expect(empty == nil)
    }

    @Test func aRenamedCategoryCanKeepItsNameButNotTakeAnothers() {
        let categories = [calls, team]
        let own = categories.usableName("Customer Calls", renaming: calls.id)
        let other = categories.usableName("Team meetings", renaming: calls.id)
        #expect(own == "Customer Calls")
        #expect(other == nil)
    }

    @Test func aNewCategoryGetsANameNoneHas() {
        let first = [calls].freeName("New Category")
        let second = [calls, ConversationCategory(name: "New Category", color: .green)].freeName("New Category")
        #expect(first == "New Category")
        #expect(second == "New Category 2")
    }

    @Test func colorsGoInTurnThenStartOver() {
        let few = [calls, team].nextColor
        var every: [ConversationCategory] = []
        for color in CategoryColor.allCases { every.append(ConversationCategory(name: color.rawValue, color: color)) }
        let afterEvery = every.nextColor
        #expect(few == .green)
        #expect(afterEvery == CategoryColor.allCases[0])
    }

    @Test func theModelsAnswerIsTheCategoryWhateverTheCase() {
        let categories = [calls, team]
        let found = categories.named(" team MEETINGS")
        let unknown = categories.named("Interviews")
        #expect(found == team)
        #expect(unknown == nil)
    }

    /// A Conversation keeps the ID of a category that's gone, as one imported from another Mac can, and shows as
    /// without one.
    @Test func theColumnShowsWhatIsPicked() {
        let categories = [calls, team]
        var inCalls = ConversationInfo(id: "2026-12-01-150000", startedAt: Date(), status: .reviewed)
        inCalls.category = calls.id
        var gone = ConversationInfo(id: "2026-12-01-160000", startedAt: Date(), status: .reviewed)
        gone.category = UUID()
        let without = ConversationInfo(id: "2026-12-01-170000", startedAt: Date(), status: .reviewed)
        let infos = [inCalls, gone, without]

        let all = infos.filter { CategoryFilter.all.matches($0, among: categories) }.map(\.id)
        let uncategorized = infos.filter { CategoryFilter.uncategorized.matches($0, among: categories) }.map(\.id)
        let onlyCalls = infos.filter { CategoryFilter.category(calls.id).matches($0, among: categories) }.map(\.id)
        #expect(all == infos.map(\.id))
        #expect(uncategorized == [gone.id, without.id])
        #expect(onlyCalls == [inCalls.id])
    }

    @Test func aConversationSavedBeforeCategoriesHasNone() throws {
        let json = #"{"id": "2026-11-01-100000", "startedAt": "2026-11-01T08:00:00Z", "status": "reviewed"}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let info = try decoder.decode(ConversationInfo.self, from: Data(json.utf8))
        #expect(info.category == nil)
        #expect(info.categorySuggested == nil)
    }

    @Test func categoriesAreKeptInOrderForTheUserAlone() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "bekitzur-categories-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = CategoryStore(url: folder.appending(path: "categories.json"))
        let before = store.load()

        try store.save([team, calls])
        let after = store.load()
        let permissions = try FileManager.default.attributesOfItem(atPath: store.url.path)[.posixPermissions] as? Int
        #expect(before.isEmpty)
        #expect(after == [team, calls])
        #expect(permissions == 0o600)
    }
}
