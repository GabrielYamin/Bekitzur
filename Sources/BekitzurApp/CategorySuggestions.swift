import Foundation

/// Suggest Categories: reading the Conversations, then what it suggests, or why it couldn't.
enum CategorySuggestions: Equatable {
    case reading
    case ready([SuggestedCategory])
    case failed(String)
}

/// A category Bekitzur suggests, with how many Conversations it would take and a few of their titles, for the user to
/// keep or not, and rename.
struct SuggestedCategory: Identifiable, Equatable {
    let id = UUID()
    var name: String
    let count: Int
    let examples: [String]
    var picked = true
}
