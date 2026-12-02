import ArgumentParser
import BekitzurDomain
import BekitzurNotes
import BekitzurPipeline
import Foundation

struct CategorizeCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "categorize",
        abstract: "Suggest a category for each Conversation from its title and Notes, as Categorize in the app does, or suggest new categories. Nothing is saved."
    )

    @Argument(help: "Conversations' folders.")
    var conversations: [String]

    @Option(parsing: .upToNextOption, help: "Categories to pick from, like \"Customer calls\" \"Team meetings\".")
    var categories: [String] = []

    @Flag(help: "Also print the language model's reply, with what it took each Conversation for.")
    var raw = false

    @Flag(help: "Suggest new categories instead, by what the Conversations are mostly about, besides --categories, as Suggest Categories in the app does.")
    var suggest = false

    @Option(help: "The language to name categories to make in: he or en.")
    var language: ConversationLanguage = .english

    func validate() throws {
        guard suggest || !categories.isEmpty else { throw ValidationError("Give the categories to pick from with --categories.") }
    }

    func run() async throws {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var entries: [CategorySuggester.Entry] = []
        for folder in conversations {
            let url = URL(filePath: folder, directoryHint: .isDirectory)
            let info = try decoder.decode(ConversationInfo.self, from: Data(contentsOf: url.appending(path: "info.json")))
            guard info.status == .unreviewed || info.status == .reviewed else {
                log("\(info.title ?? info.id): no Notes yet")
                continue
            }
            let result = try decoder.decode(ProcessedConversation.self, from: Data(contentsOf: url.appending(path: "result.json")))
            entries.append(CategorySuggester.Entry(title: info.title ?? result.notes.title, notes: result.notes, turns: result.turns))
        }
        let model = try LanguageModel(modelURL: BekitzurPaths.languageModel, contextSize: 4_096)
        if suggest {
            let started = Date()
            for suggestion in try CategorySuggester(model: model).suggestions(for: entries, besides: categories, in: language) {
                print("\(suggestion.name) (\(suggestion.conversations.count))")
                for index in suggestion.conversations { print("   \(entries[index].title)") }
            }
            log(String(format: "%.1f s", Date().timeIntervalSince(started)))
            return
        }
        let picker = CategoryPicker(model: model)
        var suggested: [String] = []
        for entry in entries {
            let started = Date()
            let reply = picker.reply(title: entry.title, notes: entry.notes, turns: entry.turns, among: categories, suggested: suggested, in: language)
            let pick = reply?.pick ?? CategoryPick()
            if let name = pick.newCategory, !suggested.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
                suggested.append(name)
            }
            print("\(pick.category ?? pick.newCategory.map { "none, make \"\($0)\"?" } ?? "none"): \(entry.title)")
            if raw { print("   reply: \(reply?.text ?? "")") }
            log(String(format: "%.1f s", Date().timeIntervalSince(started)))
        }
    }
}
