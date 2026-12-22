import BekitzurDomain
import SwiftUI

/// The column that picks what the list shows: All Conversations, each category, and the ones without a category.
/// Categories are added, renamed, and deleted right here, as mailboxes are in Mail.
struct CategoriesColumn: View {
    let model: AppModel
    @ViewState private var renaming: UUID?
    @ViewState private var deleting: ConversationCategory?

    var body: some View {
        let picked = Binding<CategoryFilter?>(get: { model.categoryFilter }, set: { if let filter = $0 { model.categoryFilter = filter } })
        List(selection: picked) {
            Label("All Conversations", systemImage: "tray.full")
                .badge(model.conversations.count)
                .tag(CategoryFilter.all)
            if model.categories.isEmpty {
                Section { SuggestCategoriesHint(model: model) }
            } else {
                Section("Categories") {
                    ForEach(model.categories) { category in
                        CategoryRow(model: model, category: category, renaming: $renaming)
                            .badge(count(.category(category.id)))
                            .tag(CategoryFilter.category(category.id))
                            .contextMenu { menu(for: category) }
                    }
                }
                Label {
                    Text("Uncategorized")
                } icon: {
                    CategoryMark(color: nil)
                }
                .badge(count(.uncategorized))
                .tag(CategoryFilter.uncategorized)
            }
        }
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 12) {
                Button {
                    renaming = model.addCategory().id
                } label: {
                    Label("New Category", systemImage: "plus")
                }
                Spacer(minLength: 0)
                Button {
                    model.suggestCategories()
                } label: {
                    Label("Suggest Categories…", systemImage: "sparkles").labelStyle(.iconOnly)
                }
                .disabled(!model.canSuggestCategories || model.categorizing != nil)
                .help(model.canSuggestCategories
                      ? "Suggest categories from what your Conversations are about"
                      : "Suggesting categories takes Bekitzur's language model and Conversations with Notes")
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .sheet(isPresented: Binding(get: { model.categorySuggestions != nil }, set: { if !$0 { model.stopSuggesting() } })) {
            SuggestedCategoriesSheet(model: model)
        }
        .confirmationDialog(
            String(localized: "Delete \u{201C}\(deleting?.name ?? "")\u{201D}?"),
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
        ) {
            Button("Delete Category", role: .destructive) {
                if let deleting { model.deleteCategory(deleting.id) }
            }
        } message: {
            Text("Its Conversations stay, without a category.")
        }
    }

    private func count(_ filter: CategoryFilter) -> Int {
        model.conversations.filter { filter.matches($0, among: model.categories) }.count
    }

    @ViewBuilder
    private func menu(for category: ConversationCategory) -> some View {
        Button("Rename") { renaming = category.id }
        Picker("Color", selection: Binding(get: { category.color }, set: { model.setColor($0, of: category.id) })) {
            ForEach(CategoryColor.allCases, id: \.self) { color in
                Text(color.name).tag(color)
            }
        }
        Divider()
        Button("Delete Category…", role: .destructive) { deleting = category }
    }
}

/// In the column while there are no categories, to find some from what the Conversations are about.
private struct SuggestCategoriesHint: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Bekitzur can suggest categories from what your Conversations are about.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                model.suggestCategories()
            } label: {
                Label("Suggest Categories…", systemImage: "sparkles")
            }
            .disabled(!model.canSuggestCategories)
        }
        .padding(.vertical, 4)
        .selectionDisabled()
    }
}

/// What Suggest Categories found, to keep or not and rename before adding them.
struct SuggestedCategoriesSheet: View {
    let model: AppModel
    @ViewState private var suggestions: [SuggestedCategory] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Suggested Categories").font(.headline)
            content
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { model.stopSuggesting() }
                    .keyboardShortcut(.cancelAction)
                Button("Add Categories") {
                    model.addSuggestedCategories(suggestions.filter(\.picked).map(\.name))
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!suggestions.contains { $0.picked && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear(perform: take)
        .onChange(of: model.categorySuggestions) { take() }
    }

    @ViewBuilder
    private var content: some View {
        switch model.categorySuggestions {
        case .ready(let found) where found.isEmpty:
            Text("No subject comes up often enough yet to suggest a category for it.")
                .foregroundStyle(.secondary)
        case .ready:
            Text("From what your Conversations are mostly about. Once they're added, Bekitzur suggests one for each Conversation without a category.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 6) {
                ForEach($suggestions) { $suggestion in
                    SuggestedCategoryRow(suggestion: $suggestion)
                }
            }
        case .failed(let message):
            Text(message).foregroundStyle(.secondary)
        case .reading, nil:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Reading what your Conversations are about…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 80)
        }
    }

    private func take() {
        if case .ready(let found)? = model.categorySuggestions { suggestions = found }
    }
}

/// A suggestion to keep or not, its name to change, and how many Conversations it would take, with a few of their titles
/// on hover.
private struct SuggestedCategoryRow: View {
    @Binding var suggestion: SuggestedCategory

    var body: some View {
        HStack(spacing: 8) {
            Toggle(suggestion.name, isOn: $suggestion.picked).labelsHidden()
            TextField("Name", text: $suggestion.name)
            Text("\(suggestion.count) Conversations")
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .help(suggestion.examples.joined(separator: "\n"))
    }
}

/// A category in the column, which turns into a field to rename it.
private struct CategoryRow: View {
    let model: AppModel
    let category: ConversationCategory
    @Binding var renaming: UUID?
    @ViewState private var name = ""
    @FocusState private var typing: Bool

    var body: some View {
        Label {
            if renaming == category.id {
                TextField("Name", text: $name)
                    .focused($typing)
                    .onAppear {
                        name = category.name
                        // On the next turn of the run loop, once the field is there to focus.
                        Task { @MainActor in typing = true }
                    }
                    .onSubmit(rename)
                    .onExitCommand { renaming = nil }
                    .onChange(of: typing) { _, now in if !now { rename() } }
            } else {
                Text(category.name).lineLimit(1)
            }
        } icon: {
            CategoryMark(color: category.color)
        }
    }

    /// An empty name, or one another category has, leaves it as it was.
    private func rename() {
        guard renaming == category.id else { return }
        model.renameCategory(category.id, to: name)
        renaming = nil
    }
}

/// A category's color as a small rounded square, so it isn't taken for a person's round avatar; dashed for none.
struct CategoryMark: View {
    let color: CategoryColor?
    var size: CGFloat = 10

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.3)
        Group {
            if let color {
                shape.fill(color.color)
            } else {
                shape.strokeBorder(.secondary, style: StrokeStyle(lineWidth: 1, dash: [2, 1.5]))
            }
        }
        .frame(width: size, height: size)
    }
}

/// Above the list: how far Categorize has got, with Stop; or, among the ones without a category, Categorize.
struct CategorizeNote: View {
    let model: AppModel

    var body: some View {
        if let progress = model.categorizing {
            let current = min(progress.done + 1, progress.total)
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Categorizing \(current) of \(progress.total)…")
                Spacer()
                Button("Stop") { model.stopCategorizing() }.buttonStyle(.borderless)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .modifier(NoteBox())
        } else if model.categoryFilter == .uncategorized, !model.toCategorize.isEmpty {
            let count = model.toCategorize.count
            HStack(spacing: 8) {
                Text(count == 1 ? String(localized: "1 Conversation without a category") : String(localized: "\(count) Conversations without a category"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    model.categorize()
                } label: {
                    Label("Categorize", systemImage: "sparkles")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!model.canCategorize)
                .help(model.canCategorize
                      ? "Bekitzur suggests a category for each, from its title and Notes"
                      : "Categorizing takes Bekitzur's language model, which isn't downloaded yet")
            }
            .modifier(NoteBox())
        }
    }
}

private struct NoteBox: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(.fill.quaternary, in: RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
    }
}

/// A row's category after its time; slanted, with a sparkle, while it's Bekitzur's suggestion.
struct CategoryTag: View {
    let category: ConversationCategory
    let suggested: Bool

    var body: some View {
        HStack(spacing: 3) {
            Text(verbatim: "·")
            if suggested {
                Image(systemName: "sparkles").foregroundStyle(.tint)
            } else {
                CategoryMark(color: category.color, size: 7)
            }
            Text(category.name).italic(suggested).lineLimit(1)
        }
        .help(suggested ? String(localized: "Suggested by Bekitzur") : category.name)
    }
}

/// A row's category to make, after its time: what Bekitzur suggests making for it, since none of the user's fits.
struct NewCategoryTag: View {
    let name: String

    var body: some View {
        HStack(spacing: 3) {
            Text(verbatim: "·")
            Image(systemName: "sparkles").foregroundStyle(.tint)
            Text(name).italic().lineLimit(1)
        }
        .help(String(localized: "None of your categories fits; Bekitzur suggests making this one"))
    }
}

/// Category in a Conversation's menu in the list: each category and none. What's picked is the user's, not a suggestion.
struct CategoryMenu: View {
    let model: AppModel
    let info: ConversationInfo

    var body: some View {
        Menu("Category") {
            if model.category(of: info) == nil, let proposed = info.newCategory {
                Button("Add \u{201C}\(proposed)\u{201D}") { model.addNewCategory(of: info.id) }
                Divider()
            }
            Picker("Category", selection: Binding(get: { info.category }, set: { model.setCategory($0, of: info.id) })) {
                ForEach(model.categories) { category in
                    Text(category.name).tag(Optional(category.id))
                }
                Text("No Category").tag(UUID?.none)
            }
            .pickerStyle(.inline)
        }
        .disabled(model.categories.isEmpty)
    }
}

/// A Conversation's category under its title: a menu to change it; while it's Bekitzur's suggestion, Keep, and while it's
/// a category Bekitzur suggests making, Add.
struct CategoryChip: View {
    let model: AppModel
    let info: ConversationInfo
    @ViewState private var naming = false
    @ViewState private var newName = ""

    var body: some View {
        let category = model.category(of: info)
        let suggested = category != nil && info.categorySuggested == true
        let proposed = category == nil ? info.newCategory : nil
        let note: LocalizedStringKey? = suggested ? "Suggested" : (proposed == nil ? nil : "New Category")
        HStack(spacing: 8) {
            Menu {
                if suggested, let category {
                    Button("Keep \(category.name)") { model.keepCategory(of: info.id) }
                    Divider()
                }
                if let proposed {
                    Button("Add \u{201C}\(proposed)\u{201D}") { model.addNewCategory(of: info.id) }
                    Divider()
                }
                Picker("Category", selection: Binding(get: { info.category }, set: { model.setCategory($0, of: info.id) })) {
                    ForEach(model.categories) { choice in
                        Text(choice.name).tag(Optional(choice.id))
                    }
                    Text("No Category").tag(UUID?.none)
                }
                .pickerStyle(.inline)
                Divider()
                Button("New Category…") {
                    newName = ""
                    naming = true
                }
            } label: {
                CategoryChipLabel(name: category?.name ?? proposed ?? String(localized: "Add a Category"), color: category?.color, note: note)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(help(suggested: suggested, proposed: proposed != nil))
            if suggested {
                PageButton(title: "Keep", systemImage: "checkmark") { model.keepCategory(of: info.id) }
                    .help("Keep the suggested category")
            } else if proposed != nil {
                PageButton(title: "Add", systemImage: "plus") { model.addNewCategory(of: info.id) }
                    .help("Make this category, for this Conversation")
            }
        }
        .alert("New Category", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Add") { add() }
            Button("Cancel", role: .cancel) {}
        }
    }

    /// A name that's already a category's picks that one.
    private func add() {
        guard let name = model.categories.usableName(newName) ?? model.categories.named(newName)?.name else { return }
        let category = model.categories.named(name) ?? model.addCategory(named: name)
        model.setCategory(category.id, of: info.id)
    }

    private func help(suggested: Bool, proposed: Bool) -> LocalizedStringKey {
        if suggested { return "Bekitzur suggested this category; keep it, or pick another" }
        if proposed { return "None of your categories fits; Bekitzur suggests making this one" }
        return "What kind of Conversation this is"
    }
}

/// The chip's capsule: the category's color and name, and a note on what Bekitzur suggests, outlined dashed while it's only
/// a suggestion; slanted for a category it suggests making, which doesn't exist yet.
private struct CategoryChipLabel: View {
    let name: String
    let color: CategoryColor?
    let note: LocalizedStringKey?

    var body: some View {
        HStack(spacing: 5) {
            CategoryMark(color: color, size: 9)
            Text(name).italic(note != nil && color == nil)
            if let note {
                Label(note, systemImage: "sparkles")
                    .labelStyle(.titleAndIcon)
                    .foregroundStyle(.tint)
            }
            Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.tertiary)
        }
        .font(.callout)
        .foregroundStyle(color == nil ? .secondary : .primary)
        .modifier(PageCapsuleInsets())
        .overlay(Capsule().strokeBorder(.separator, style: StrokeStyle(lineWidth: 1, dash: note == nil ? [] : [3, 2])))
        .contentShape(Capsule())
    }
}

/// A button on the Conversation's page, beside the category chip.
struct PageButton: View {
    let title: LocalizedStringKey
    let systemImage: String
    var showsTitle = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            PageButtonLabel(title: title, systemImage: systemImage, showsTitle: showsTitle)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
    }
}

/// A button's label on the Conversation's page, beside the category chip: drawn like it and as tall, and filled, since it
/// does something.
struct PageButtonLabel: View {
    let title: LocalizedStringKey
    let systemImage: String
    var opensMenu = false
    var showsTitle = true

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage)
            if showsTitle { Text(title) }
            if opensMenu { Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.tertiary) }
        }
        .font(.callout.weight(.medium))
        .modifier(PageCapsuleInsets())
        .background(.quaternary, in: Capsule())
        .overlay(Capsule().strokeBorder(.separator))
        .contentShape(Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title))
    }
}

/// The room inside the capsules of the category chip and the buttons beside it, which makes them all as tall: a line of
/// their text, which some icons, like Share's, are taller than.
private struct PageCapsuleInsets: ViewModifier {
    @ScaledMetric(relativeTo: .callout) private var lineHeight: CGFloat = 15

    func body(content: Content) -> some View {
        content
            .frame(height: lineHeight)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
    }
}

extension CategoryColor {
    var color: Color {
        switch self {
        case .blue: .blue
        case .yellow: .yellow
        case .green: .green
        case .purple: .purple
        case .red: .red
        case .orange: .orange
        case .pink: .pink
        case .teal: .teal
        case .gray: .gray
        }
    }

    var name: String {
        switch self {
        case .blue: String(localized: "Blue")
        case .yellow: String(localized: "Yellow")
        case .green: String(localized: "Green")
        case .purple: String(localized: "Purple")
        case .red: String(localized: "Red")
        case .orange: String(localized: "Orange")
        case .pink: String(localized: "Pink")
        case .teal: String(localized: "Teal")
        case .gray: String(localized: "Gray")
        }
    }
}
