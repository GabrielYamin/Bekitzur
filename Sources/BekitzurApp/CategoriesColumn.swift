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
            if !model.categories.isEmpty {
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
            Button {
                renaming = model.addCategory().id
            } label: {
                Label("New Category", systemImage: "plus")
            }
            .buttonStyle(.borderless)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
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

/// Category in a Conversation's menu in the list: each category and none. What's picked is the user's, not a suggestion.
struct CategoryMenu: View {
    let model: AppModel
    let info: ConversationInfo

    var body: some View {
        Menu("Category") {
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

/// A Conversation's category under its title: a menu to change it, and while it's Bekitzur's suggestion, Keep.
struct CategoryChip: View {
    let model: AppModel
    let info: ConversationInfo
    @ViewState private var naming = false
    @ViewState private var newName = ""

    var body: some View {
        let category = model.category(of: info)
        let suggested = category != nil && info.categorySuggested == true
        HStack(spacing: 8) {
            Menu {
                if suggested, let category {
                    Button("Keep \(category.name)") { model.keepCategory(of: info.id) }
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
                HStack(spacing: 5) {
                    CategoryMark(color: category?.color, size: 9)
                    Text(category?.name ?? String(localized: "Add a Category"))
                    if suggested {
                        Label("Suggested", systemImage: "sparkles")
                            .labelStyle(.titleAndIcon)
                            .foregroundStyle(.tint)
                    }
                    Image(systemName: "chevron.down").font(.caption2).foregroundStyle(.tertiary)
                }
                .font(.callout)
                .foregroundStyle(category == nil ? .secondary : .primary)
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .overlay(Capsule().strokeBorder(.separator, style: StrokeStyle(lineWidth: 1, dash: suggested ? [3, 2] : [])))
                .contentShape(Capsule())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(suggested ? "Bekitzur suggested this category; keep it, or pick another" : "What kind of Conversation this is")
            if suggested {
                Button {
                    model.keepCategory(of: info.id)
                } label: {
                    Label("Keep", systemImage: "checkmark")
                }
                .controlSize(.small)
                .help("Keep the suggested category")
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
