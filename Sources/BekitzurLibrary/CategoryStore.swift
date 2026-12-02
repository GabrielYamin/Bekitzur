import BekitzurDomain
import Foundation

/// The user's categories on disk, in their order, readable only by the user.
public struct CategoryStore: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    /// None while there's no file, or one that can't be read.
    public func load() -> [ConversationCategory] {
        (try? JSONDecoder().decode([ConversationCategory].self, from: Data(contentsOf: url))) ?? []
    }

    public func save(_ categories: [ConversationCategory]) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(categories).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
