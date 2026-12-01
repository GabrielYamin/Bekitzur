import ArgumentParser
import BekitzurDomain
import BekitzurNotes
import BekitzurPipeline
import Foundation

struct CategorizeCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "categorize",
        abstract: "Suggest a category for each Conversation from its title and Notes, as Categorize in the app does. Nothing is saved."
    )

    @Argument(help: "Conversations' folders.")
    var conversations: [String]

    @Option(parsing: .upToNextOption, help: "Categories to pick from, like \"Customer calls\" \"Team meetings\".")
    var categories: [String] = []

    @Flag(help: "Also print the language model's reply, with what kind of conversation it took each one for.")
    var raw = false

    func validate() throws {
        guard !categories.isEmpty else { throw ValidationError("Give the categories to pick from with --categories.") }
    }

    func run() async throws {
        let picker = CategoryPicker(model: try LanguageModel(modelURL: BekitzurPaths.languageModel, contextSize: 4_096))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        for folder in conversations {
            let url = URL(filePath: folder, directoryHint: .isDirectory)
            let info = try decoder.decode(ConversationInfo.self, from: Data(contentsOf: url.appending(path: "info.json")))
            guard info.status == .unreviewed || info.status == .reviewed else {
                log("\(info.title ?? info.id): no Notes yet")
                continue
            }
            let result = try decoder.decode(ProcessedConversation.self, from: Data(contentsOf: url.appending(path: "result.json")))
            let title = info.title ?? result.notes.title
            let started = Date()
            let reply = picker.reply(title: title, notes: result.notes, turns: result.turns, among: categories)
            let category = reply.flatMap { CategoryPicker.category(in: $0, among: categories) }
            print("\(category ?? "none"): \(title)")
            if raw { print("   reply: \(reply ?? "")") }
            log(String(format: "%.1f s", Date().timeIntervalSince(started)))
        }
    }
}
