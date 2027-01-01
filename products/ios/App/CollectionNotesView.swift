import PlanetCore
import SwiftUI

extension CollectionSearch {
    var summary: String {
        var parts: [String] = []
        if !query.isEmpty { parts.append("“\(query)”") }
        if let state { parts.append(state.displayTitle) }
        if let category { parts.append(category.displayTitle) }
        if let after {
            let date = after.formatted(.dateTime.locale(PlayerLanguage.locale))
            parts.append(String(localized: "After \(date)"))
        }
        return parts.joined(separator: " · ")
    }
}

extension CollectionNote.Category {
    var displayTitle: String {
        switch self {
        case .creatures: String(localized: "Creatures")
        case .plants: String(localized: "Plants")
        case .dishes: String(localized: "Dishes")
        case .furniture: String(localized: "Furniture")
        case .clothing: String(localized: "Clothing")
        case .miscellaneous: String(localized: "Miscellaneous")
        }
    }
}

extension CollectionNote.State {
    var displayTitle: String {
        switch self {
        case .wanted: String(localized: "Wanted")
        case .discovered: String(localized: "Discovered")
        }
    }
}

struct CollectionReportFilter: View {
    @Binding var after: Date?

    var body: some View {
        if let date = after {
            DatePicker("Reported after", selection: Binding(get: { date }, set: { after = $0 }))
            Text("Each entry shows its latest report. Editing a clue updates that date.")
                .font(.footnote).foregroundStyle(.secondary)
            Button("Show all dates") { after = nil }
        } else {
            Button("Filter by report date") { after = Calendar.current.startOfDay(for: .now) }
        }
    }
}

/// A report updates a named journal entry. The observed category count stays independent.
struct WantedMove: View {
    @Environment(\.gameNames) private var gameNames
    let focus: CollectionVisit?
    let plan: PlayGoals
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    let leading: Bool
    let changed: (PlayGoals) -> Void
    @State private var found: CollectionNote?
    @State private var saving = false
    @State private var failed = false

    var body: some View {
        if let entry = plan.nextWanted(for: focus) {
            Text(entry.wantedAdvice(names: gameNames)).font(leading ? .headline : .body).textSelection(.enabled)
            if entry.category.rawValue != focus?.category {
                CollectionVisitLink(categoryName: entry.category.rawValue, journal: journal, scope: scope, sample: sample)
            }
            Button("Mark \(gameNames.note(entry)) discovered") { report(entry, as: .discovered) }
                .disabled(saving)
        }
        if let found, plan.collectionNotes.contains(found) {
            Button("Return \(gameNames.note(found)) to wanted") { report(found, as: .wanted) }
                .disabled(saving)
        }
        if failed { Text("Couldn’t update this entry. Check My collection notes for the latest report.") }
    }

    private func report(_ entry: CollectionNote, as state: CollectionNote.State) {
        guard !saving else { return }
        saving = true
        failed = false
        Task { @MainActor in
            defer { saving = false }
            do {
                let updated = try await journal.recordCollection(entry.name, category: entry.category, state: state,
                                                                 replacing: entry, in: scope)
                found = state == .discovered ? updated : nil
                changed(try await journal.read(scope))
            } catch {
                failed = true
                if let latest = try? await journal.read(scope) { changed(latest) }
            }
        }
    }
}

/// The player identifies each entry. A category's remaining count is never a list of names.
struct CollectionNotesView: View {
    @Environment(\.gameNames) private var gameNames
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    let category: CollectionNote.Category?
    let chooseDiscovery: ((CollectionNote) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [CollectionNote] = []
    @State private var search: CollectionSearch
    @State private var editor: Draft?
    @State private var addingPage = false
    @State private var failed = false

    init(journal: PlayGoalJournal, scope: PlayGoalScope, sample: Bool = false,
         category: CollectionNote.Category? = nil, search: CollectionSearch = .init(),
         chooseDiscovery: ((CollectionNote) -> Void)? = nil) {
        self.journal = journal
        self.scope = scope
        self.sample = sample
        self.category = category
        self.chooseDiscovery = chooseDiscovery
        _search = State(initialValue: search)
    }

    private struct Draft: Identifiable {
        let id = UUID()
        let existing: CollectionNote?
    }

    var body: some View {
        GuideRoom(plain: chooseDiscovery != nil) {
            Section {
                Button("Add entry") { editor = Draft(existing: nil) }
                Button("Add several names") { addingPage = true }
                let group = category ?? search.category
                if group == nil || group == .creatures {
                    let clue = search.query.trimmingCharacters(in: .whitespacesAndNewlines)
                    NavigationLink(clue.isEmpty ? String(localized: "Plan a creature outing") : String(localized: "Plan an outing with this clue")) {
                        CreatureOutingView(journal: journal, scope: scope, sample: sample, clue: clue)
                    }
                }
            } footer: {
                Text("Keep clues for this planet and mark discoveries as you play. Your notes leave the Planet Card totals alone.")
            }
            if failed {
                Text("Couldn’t read this planet’s notes.")
                Button("Try again") { Task { await reload() } }
            } else if entries.isEmpty && search == CollectionSearch() {
                Text("What do you want to find? Start with a name from your Omnidex.")
            } else {
                Section {
                    if !search.query.isEmpty || search.state != nil || search.category != nil {
                        Text(search.summary).font(.subheadline)
                        Button("Clear filters") { search = .init() }
                    }
                    CollectionReportFilter(after: $search.after)
                }
                let shown = search.matches(in: entries, names: gameNames)
                if shown.isEmpty { Text("No matching notes.") }
                ForEach(CollectionNote.State.allCases, id: \.self) { state in
                    let group = shown.filter { $0.state == state }
                    if !group.isEmpty {
                        GuideSection("\(state.displayTitle) · \(group.count)", figures: true) {
                            ForEach(group) { entry in
                                Button {
                                    if let chooseDiscovery, entry.state == .discovered {
                                        chooseDiscovery(entry)
                                        dismiss()
                                    } else {
                                        editor = Draft(existing: entry)
                                    }
                                } label: {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(gameNames.note(entry)).font(.headline)
                                        if !entry.note.isEmpty { Text(entry.note).foregroundStyle(.primary) }
                                        Text("\(entry.category.displayTitle) · \(entry.reportedAt.formatted(.dateTime.locale(PlayerLanguage.locale)))")
                                            .font(.footnote).foregroundStyle(.secondary)
                                    }
                                }
                                .accessibilityIdentifier("collection-\(state.rawValue)-\(entry.id)")
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(chooseDiscovery != nil ? String(localized: "Choose a discovery")
                         : category.map { String(localized: "My notes · \($0.displayTitle)") }
                         ?? String(localized: "Collection notes"))
        .toolbar { if !sample { ScreenshotButton(scope: scope) } }
        .searchable(text: $search.query, prompt: Text("Name, category or clue"))
        .task { await reload() }
        .sheet(item: $editor, onDismiss: { Task { await reload() } }) { draft in
            CollectionNoteEditor(journal: journal, scope: scope, existing: draft.existing, sample: sample,
                                 fixedCategory: category)
        }
        .sheet(isPresented: $addingPage, onDismiss: { Task { await reload() } }) {
            CollectionPageEditor(journal: journal, scope: scope, sample: sample, fixedCategory: category)
        }
    }

    @MainActor private func reload() async {
        do {
            let notes = try await journal.read(scope).collectionNotes
            entries = notes.filter { category == nil || $0.category == category }
            failed = false
        } catch { failed = true }
    }
}

private struct CollectionChoices: View {
    @Binding var category: CollectionNote.Category
    @Binding var state: CollectionNote.State
    let fixedCategory: Bool

    var body: some View {
        Picker("Category", selection: $category) {
            ForEach(CollectionNote.Category.allCases, id: \.self) { choice in
                Text(choice.displayTitle).tag(choice)
            }
        }.disabled(fixedCategory)
            .accessibilityIdentifier("page-category")
        Picker("Status", selection: $state) {
            Text("Wanted").tag(CollectionNote.State.wanted)
            Text("Discovered").tag(CollectionNote.State.discovered)
        }.pickerStyle(.segmented)
    }
}

private struct CollectionPageEditor: View {
    @Environment(\.gameNames) private var gameNames
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    let fixedCategory: CollectionNote.Category?
    @State private var entries: [CollectionNote]?
    @State private var category = CollectionNote.Category.creatures
    @State private var state = CollectionNote.State.wanted
    @State private var text = ""
    @State private var busy = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    CollectionChoices(category: $category, state: $state, fixedCategory: fixedCategory != nil)
                    NavigationLink("Choose names from a screenshot") {
                        ScreenshotReview(sample: sample, target: .names { lines in
                            if !text.isEmpty && !text.hasSuffix("\n") { text.append("\n") }
                            text.append(lines.joined(separator: "\n"))
                        })
                    }
                    TextEditor(text: $text)
                        .accessibilityLabel("One name per line")
                        .frame(minHeight: 100)
                        .autocorrectionDisabled()
                } header: { Text("One name per line") } footer: {
                    Text("Type, paste or select names. Check the spelling and status for the whole group. Only mark discoveries you’ve made.")
                }
                if let error { Text(error) }
                if let entries {
                    let page = CollectionPage(text: text, category: category, entries: entries)
                    if !page.existing.isEmpty {
                        Section("Already saved · unchanged") {
                            ForEach(page.existing) { entry in Text(gameNames.note(entry) + " · " + entry.state.displayTitle) }
                        }
                    }
                    if !page.names.isEmpty {
                        Section {
                            ForEach(page.names, id: \.self) { name in Text(name) }
                            Button(state == .wanted ? String(localized: "Save \(page.names.count) as wanted", locale: PlayerLanguage.locale)
                                   : String(localized: "Save \(page.names.count) as discovered", locale: PlayerLanguage.locale)) { save(page) }
                        } header: { Text("New \(category.displayTitle)") } footer: {
                            Text("Repeated names count once. Your Planet Card totals stay the same.")
                        }
                    }
                } else if error != nil {
                    Button("Check saved names again") { Task { await reload() } }
                } else { ProgressView("Checking saved names…") }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Add several names")
            .barStays()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .disabled(busy)
            .interactiveDismissDisabled(busy)
        }
        .task {
            if let fixedCategory { category = fixedCategory }
            await reload()
        }
    }

    @MainActor private func reload() async {
        do {
            entries = try await journal.read(scope).collectionNotes
            error = nil
        } catch {
            entries = nil
            self.error = String(localized: "Couldn’t check your saved notes. Your draft is still here.")
        }
    }

    private func save(_ page: CollectionPage) {
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                try await journal.addCollectionPage(page, state: state, in: scope)
                dismiss()
            } catch PlayGoalJournal.InputError.invalidCollectionNote {
                await reload()
                if entries != nil { error = String(localized: "Nothing saved. A name was added elsewhere. Review the updated list.") }
            } catch { self.error = String(localized: "Couldn’t save these names. Check your draft and try again.") }
        }
    }
}

private struct CollectionNoteEditor: View {
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let existing: CollectionNote?
    let sample: Bool
    let fixedCategory: CollectionNote.Category?
    @State private var name = ""
    @State private var category = CollectionNote.Category.creatures
    @State private var state = CollectionNote.State.wanted
    @State private var note = ""
    @State private var busy = false
    @State private var confirmRemoval = false
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Entry name", text: $name).disabled(existing != nil)
                    if existing == nil {
                        NavigationLink("Read a name from a screenshot") {
                            ScreenshotReview(sample: sample, target: .name($name))
                        }
                    }
                    CollectionChoices(category: $category, state: $state, fixedCategory: existing != nil || fixedCategory != nil)
                    TextField("Clue or location", text: $note, axis: .vertical)
                        .accessibilityLabel("Clue or location")
                }
                if let error { Text(error) }
                if let existing {
                    Button("Remove entry", role: .destructive) { confirmRemoval = true }
                        .confirmationDialog("Remove \(existing.name) from this planet’s notes?", isPresented: $confirmRemoval,
                                            titleVisibility: .visible) {
                            Button("Remove entry", role: .destructive) { save(removing: existing) }
                        }
                }
            }
            .navigationTitle(existing == nil ? String(localized: "New entry") : String(localized: "Collection entry"))
            .navigationBarTitleDisplayMode(.inline)
            .barStays()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .disabled(busy)
            .onAppear {
                if let existing {
                    name = existing.name
                    category = existing.category
                    state = existing.state
                    note = existing.note
                } else if let fixedCategory {
                    category = fixedCategory
                }
            }
        }
    }

    private func save(removing: CollectionNote? = nil) {
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                if let removing {
                    try await journal.removeCollectionNote(removing, in: scope)
                } else {
                    try await journal.recordCollection(name, category: category, state: state, note: note,
                                                       replacing: existing, in: scope)
                }
                dismiss()
            } catch PlayGoalJournal.InputError.invalidCollectionNote {
                error = String(localized: "An entry with this name already exists or changed. Reopen it from the list to edit it.")
            } catch { self.error = String(localized: "Couldn’t save this change. Try again.") }
        }
    }
}
