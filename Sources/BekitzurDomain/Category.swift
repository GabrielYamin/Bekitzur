import Foundation

/// A kind of Conversation the user sorts them by, like customer calls or one-on-ones. A Conversation has one or none,
/// kept by its `id`, so renaming a category renames it everywhere.
public struct ConversationCategory: Codable, Identifiable, Hashable, Sendable {
    public let id: UUID
    public var name: String
    public var color: CategoryColor

    public init(id: UUID = UUID(), name: String, color: CategoryColor) {
        self.id = id
        self.name = name
        self.color = color
    }
}

/// A category's color, in the order new categories get them.
public enum CategoryColor: String, Codable, CaseIterable, Sendable {
    case blue, yellow, green, purple, red, orange, pink, teal, gray
}

extension [ConversationCategory] {
    /// The category a name is, as the language model gives it back: ignoring case and spaces at either end.
    public func named(_ name: String) -> ConversationCategory? {
        let wanted = Self.key(name)
        return first { Self.key($0.name) == wanted }
    }

    /// The name, trimmed, if it can be a category's: not empty, and no other category has it, whatever the case.
    /// - Parameter renaming: The category being renamed, which may keep its own name.
    public func usableName(_ name: String, renaming: UUID? = nil) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !contains(where: { $0.id != renaming && Self.key($0.name) == Self.key(trimmed) }) else { return nil }
        return trimmed
    }

    /// A name for a new category that no category has: the name, or the name with 2, 3, and so on after it.
    public func freeName(_ name: String) -> String {
        if usableName(name) != nil { return name }
        var number = 2
        while usableName("\(name) \(number)") == nil { number += 1 }
        return "\(name) \(number)"
    }

    /// The first color no category has, or once every color is taken, the one after the last category's.
    public var nextColor: CategoryColor {
        let taken = Set(map(\.color))
        if let free = CategoryColor.allCases.first(where: { !taken.contains($0) }) { return free }
        let all = CategoryColor.allCases
        return all[((last.flatMap { all.firstIndex(of: $0.color) } ?? -1) + 1) % all.count]
    }

    /// The category of a Conversation; nil without one, or when its category isn't among these anymore.
    public func of(_ info: ConversationInfo) -> ConversationCategory? {
        guard let id = info.category else { return nil }
        return first { $0.id == id }
    }

    private static func key(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

/// What the list shows, picked in the categories column.
public enum CategoryFilter: Hashable, Sendable {
    case all
    case uncategorized
    case category(UUID)

    public func matches(_ info: ConversationInfo, among categories: [ConversationCategory]) -> Bool {
        switch self {
        case .all: true
        case .uncategorized: categories.of(info) == nil
        case .category(let id): info.category == id
        }
    }
}
