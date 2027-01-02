import PlanetCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct PlayPlanView: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.gameNames) private var gameNames
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    var sample = false
    var readings: [PlanetReading] = []
    var openedFromAnswer = false
    var requestedGoalID: UUID?
    var offerForRequestedGoal = false
    @State private var handledRequest = false
    @State private var plan: PlayGoals?
    @State private var editing: PlayGoal?
    @State private var search = ""
    @State private var editingBudget = false
    @State private var error: String?
    @State private var goalMoment: GoalMoment?
    @State private var editingMoment: GoalMoment?

    var body: some View {
        GuideRoom(readingColumn: true) {
            if let plan, !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let matches = plan.findGoals(search, names: gameNames)
                if matches.isEmpty { Text("No matching goals in this plan. Try fewer words.") }
                if scope.role != nil, let check = plan.packingForMatches(matches, names: gameNames, copy: .player), let first = check.goals.first {
                    Section {
                        Text(check.goals.map(gameNames.playerGoal).joined(separator: ", "))
                        Text(check.step)
                        NavigationLink("Check these goals together") {
                            RecipeBagView(goalID: first.id, journal: journal, scope: scope, sample: sample,
                                          countsChanged: { self.plan = $0 }, include: check.goals.dropFirst().map(\.id),
                                          expectedTargets: PlayGoal.packingTargets(for: check.goals))
                        }
                        .accessibilityIdentifier("search-matching-bag")
                    } header: {
                        GuideHeading("One bag for \(check.goals.count) matching goals", figures: true)
                    } footer: {
                        Text("Each recipe at its saved batch and one item per gift. Your visit stays the same.")
                    }
                }
                let open = matches.filter { $0.isOpen }
                goalSection(String(localized: "Open"), open)
                if open.count == 1, let goal = open.first { visitLink(for: goal) }
                if matches.count == 1, let goal = matches.first { questionLink(for: goal) }
                if open.count == 1, let goal = open.first, scope.role != nil,
                   let step = plan.packingStep(for: goal.id, names: gameNames, copy: .player) {
                    GuideSection("For this goal alone") {
                        Text(step)
                        GoalBagLink(goal: goal, journal: journal, scope: scope, sample: sample,
                                    countsChanged: { self.plan = $0 })
                            .accessibilityIdentifier("search-goal-bag")
                    }
                }
                goalSection(String(localized: "Put away"), matches.filter(\.isPutAway))
                goalSection(String(localized: "Completed"), matches.filter(\.completed))
            } else if let plan {
                let agenda = plan.agenda()
                NavigationLink {
                    GoalShoppingView(journal: journal, scope: scope, sample: sample) { self.plan = $0 }
                } label: { GuideLinkLabel("Shopping list", symbol: "basket") }
                if let recent = plan.latestOpenBookmark, let bookmark = recent.bookmark {
                    GuideSection("Where I left it") {
                        Button { editing = recent } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(gameNames.playerGoal(recent)).font(.headline)
                                Text(bookmark.text)
                                if let note = recent.note {
                                    Text(note).lineLimit(textSize.isAccessibilitySize ? nil : 2).foregroundStyle(.secondary)
                                }
                                if let detail = recent.savedPlanDetail(names: gameNames, copy: .player) {
                                    Text(detail).font(.footnote).foregroundStyle(.secondary)
                                }
                                if scope.role != nil, let step = plan.packingStep(for: recent.id, names: gameNames, copy: .player) {
                                    Text("For this goal alone: \(step)").font(.callout)
                                }
                                Text(bookmark.savedAt, style: .relative).font(.caption).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityIdentifier("latest-bookmark")
                        if let sighting = recent.sighting {
                            SavedSightingLink(sighting: sighting, scope: scope, sample: sample)
                        }
                        if scope.role != nil, recent.recipe != nil || recent.giftVisit != nil {
                            GoalBagLink(goal: recent, journal: journal, scope: scope, sample: sample,
                                        countsChanged: { self.plan = $0 })
                                .accessibilityIdentifier("bookmark-bag")
                        }
                        visitLink(for: recent)
                        questionLink(for: recent)
                    }
                }
                Section {
                    Button { editingBudget = true } label: {
                        LabeledContent("Time available", value: plan.minutes.map { String(localized: "\($0) min", locale: PlayerLanguage.locale) } ?? String(localized: "No budget"))
                    }.accessibilityIdentifier("play-budget")
                    if scope.role != nil {
                        DoughBalanceRow(journal: journal, scope: scope, count: plan.dough) { self.plan = $0 }
                    }
                    if let remaining = agenda.remainingMinutes, let minutes = plan.minutes {
                        Text("\(minutes - remaining) min planned · \(remaining) min free").foregroundStyle(.secondary)
                    }
                } footer: {
                    if sample { Text("Sample goals last while the sample planet is open.") }
                    else if scope.role == nil { Text("These goals are for this device. Each saved planet also has its own play plan.") }
                }
                if let checklist = plan.checklist {
                    NavigationLink {
                        SavedChecklistView(journal: journal, scope: scope, checklist: checklist, sample: sample) {
                            self.plan = $0
                        }
                    } label: {
                        LabeledContent("Saved checklist", value: checklist.statusSummary(language: .player))
                    }
                } else if plan.goals.isEmpty {
                    Text("Add something you want to do next time you play.").foregroundStyle(.secondary)
                }
                goalSection(String(localized: "Next up"), agenda.selected)
                goalSection(String(localized: "Needs an estimate"), agenda.needsEstimate)
                goalSection(String(localized: "Outside this budget"), agenda.outsideBudget)
                if plan.minutes == nil {
                    let chosen = Set(agenda.selected.map(\.id))
                    goalSection(String(localized: "Other open goals"), plan.goals.filter { $0.isOpen && !chosen.contains($0.id) })
                }
                goalSection(String(localized: "Put away"), plan.goals.filter(\.isPutAway))
                goalSection(String(localized: "Completed"), plan.goals.filter(\.completed))
                if scope.role == nil && !openedFromAnswer {
                    NavigationLink("Chat about this plan") { PlanetChat(scope: scope, cards: [], goals: journal) }
                }
                NavigationLink("Transfer play plan") {
                    PlayPlanFiles(journal: journal, scope: scope, readings: readings, sample: sample) { restored in self.plan = restored }
                }
                if scope.role != nil {
                    NavigationLink("My collection notes") { CollectionNotesView(journal: journal, scope: scope, sample: sample) }
                }
            } else if error == nil { ProgressView("Opening play plan…") }
        }
        .navigationTitle("Play plan")
        .searchable(text: $search, prompt: Text("Goal, ingredient, note or bookmark"))
        .toolbar {
            if !sample {
                ScreenshotButton(scope: scope, changed: {
                    Task {
                        do { plan = try await journal.read(scope) }
                        catch { self.error = String(localized: "Couldn’t reload this plan.") }
                    }
                })
            }
            Button("Add goal") { editing = PlayGoal(title: "") }.disabled(plan == nil)
        }
        .task {
            do {
                let current = try await journal.read(scope)
                guard !Task.isCancelled else { return }
                plan = current
                guard let requestedGoalID, !handledRequest else { return }
                handledRequest = true
                if let goal = current.goals.first(where: { $0.id == requestedGoalID }) {
                    if offerForRequestedGoal && goal.completed && !sample {
                        editingMoment = GoalMoment(goal: goal, journal: journal, scope: scope, names: gameNames)
                    }
                    editing = goal
                } else {
                    error = String(localized: "That goal is no longer in this plan. Search your current goals here.")
                }
            } catch { self.error = String(localized: "Couldn’t open the saved play plan.") }
        }
        .onReceive(NotificationCenter.default.publisher(for: PlayGoalJournal.planRestored).receive(on: RunLoop.main)) { change in
            guard change.object as? PlayGoalScope == scope else { return }
            Task {
                do { plan = try await journal.read(scope) }
                catch { self.error = String(localized: "Couldn’t reload this plan.") }
            }
        }
        .sheet(item: $editing, onDismiss: { editingMoment = nil }) { goal in
            PlayGoalEditor(goal: goal, existing: plan?.goals.contains { $0.id == goal.id } == true, journal: journal, scope: scope, sample: sample,
                           readings: readings, countsChanged: { plan = $0 }, initialMoment: editingMoment,
                           onFinish: { goalMoment = $0 },
                           save: { edited in plan = try await journal.save(edited, in: scope) },
                           delete: { plan = try await journal.delete(goal.id, in: scope) })
        }
        .goalMomentOffer($goalMoment, in: scope, linked: { current, _ in plan = current })
        .sheet(isPresented: $editingBudget) {
            PlayBudgetEditor(minutes: plan?.minutes) { minutes in plan = try await journal.setMinutes(minutes, in: scope) }
        }
        .alert("Play plan", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
    }

    private func questionLink(for goal: PlayGoal) -> some View {
        NavigationLink("Ask about “\(gameNames.playerGoal(goal))”") {
            PlanetChat(scope: scope, cards: readings, goals: journal, sample: sample, savedGoal: goal)
        }
    }

    private func visitLink(for goal: PlayGoal) -> some View {
        NavigationLink("Try “\(gameNames.playerGoal(goal))” first in a new visit") {
            FirstMoveView(goals: journal, scope: scope, cards: readings, sample: sample, firstGoalID: goal.id)
        }
    }

    @ViewBuilder private func goalSection(_ title: String, _ goals: [PlayGoal]) -> some View {
        if !goals.isEmpty {
            GuideSection(title) {
                ForEach(goals) { goal in
                    Button { editing = goal } label: {
                        GoalSummary(goal: goal, search: search)
                    }.buttonStyle(.plain)
                    .swipeActions {
                        if !goal.isPutAway {
                            Button(goal.completed ? String(localized: "Reopen") : String(localized: "Finish")) {
                                Task {
                                    do {
                                        let current = try await journal.setCompleted(!goal.completed, id: goal.id, in: scope)
                                        plan = current
                                        if !sample, !goal.completed,
                                           let finished = current.goals.first(where: { $0.id == goal.id }) {
                                            goalMoment = GoalMoment(goal: finished, journal: journal, scope: scope, names: gameNames)
                                        } else if goalMoment?.id == goal.id {
                                            goalMoment = nil
                                        }
                                    }
                                    catch { self.error = String(localized: "Couldn’t change this goal. Reopen the plan and try again.") }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

struct GoalShoppingView: View {
    @Environment(\.gameNames) private var gameNames
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    let changed: (PlayGoals) -> Void
    @State private var list: GoalShopping?
    @State private var reading = false
    @State private var showError = false
    @State private var attempt = 0
    @State private var preparingSample = false

    private let guide = RecipeGuide.shared
    private var locale: String { gameNames.code }

    var body: some View {
        GuidePage(.shopping, title: String(localized: "Shopping list")) {
            if let list {
                Section {
                    GuideAnswer(list.heading(copy: .player)) {
                        if list.hasOpenGoals { Text(list.note(copy: .player)).font(.footnote) }
                    }
                    if reading { ProgressView("Looking up prices and places…") }
                    if list.partialReference {
                        Text(list.referenceNote(copy: .player)).font(.footnote)
                        Button("Try again") { attempt += 1 }
                    }
                    if sample, !list.hasMaterialGoals {
                        Button("Try sample shopping goals", action: prepareSample)
                            .buttonStyle(GuideMainButtonStyle())
                            .disabled(preparingSample)
                    }
                }
                ForEach(GoalShopping.Section.allCases, id: \.self) { section in
                    let rows = list.rows.filter { $0.section == section }
                    if !rows.isEmpty {
                        GuideSection(section.title(copy: .player)) {
                            ForEach(rows) { row in shoppingRow(row) }
                        }
                    }
                }
                if !list.totals.isEmpty {
                    GuideSection("Totals by currency") {
                        ForEach(list.totals) { total in Text(total.text(names: gameNames, copy: .player)) }
                    }
                }
                if !list.withoutMaterials.isEmpty {
                    GuideSection("Goals without saved materials") {
                        ForEach(list.withoutMaterials) { goal in Text(gameNames.playerGoal(goal)) }
                    }
                }
            } else if !showError {
                ProgressView("Opening shopping list…")
            }
            if showError {
                Section {
                    Text("Couldn’t open the shopping list.")
                    Button("Try again") { attempt += 1 }
                }
            }
        }
        .task(id: "\(locale)-\(attempt)") { await load() }
    }

    private func shoppingRow(_ row: GoalShopping.Row) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(row.title(names: gameNames, copy: .player)).font(.headline)
            ForEach(Array(row.detail(names: gameNames, copy: .player).enumerated()), id: \.offset) { _, line in
                Text(line).font(.footnote).foregroundStyle(.secondary)
            }
            if let goal = row.goals.first(where: { $0.recipe != nil && $0.giftVisit == nil }), scope.role != nil {
                NavigationLink("Open recipe and bag") {
                    RecipeBagView(goalID: goal.id, journal: journal, scope: scope, sample: sample, countsChanged: {
                        changed($0)
                        attempt += 1
                    })
                }
            } else if let goal = row.goals.first {
                NavigationLink("Open goal") {
                    PlayPlanView(journal: journal, scope: scope, sample: sample, requestedGoalID: goal.id)
                }
            }
            if !sample, row.shelfID != nil, let id = row.itemID {
                NavigationLink("See shop offers") {
                    ShopGuideView(journal: journal, scope: scope, initialItem: (id, gameNames.playerName(id, fallback: row.name)))
                }
            }
            if !sample {
                ForEach(row.recipes) { recipe in
                    NavigationLink {
                        CatalogueRecipeView(recipeID: recipe.id, slug: recipe.slug, journal: journal, scope: scope)
                    } label: {
                        Text(gameNames.playerRecipe(slug: recipe.slug, fallback: recipe.title))
                    }
                }
            }
        }
        .buttonStyle(.borderless)
    }

    @MainActor private func load() async {
        showError = false
        reading = true
        defer { if !Task.isCancelled { reading = false } }
        do {
            let plan = try await journal.read(scope)
            try Task.checkCancellation()
            if list == nil { list = guide.recordedGoalShopping(plan, sample: sample) }
            let answer = try await guide.goalShopping(plan, sample: sample, language: locale)
            try Task.checkCancellation()
            list = answer
        } catch {
            if !Task.isCancelled { showError = true }
        }
    }

    private func prepareSample() {
        preparingSample = true
        Task { @MainActor in
            defer { preparingSample = false }
            do {
                let plan = try await journal.read(scope)
                var firstRecipe: PlayGoal?
                for recipe in try SavedRecipe.sampleRecipes() {
                    var goal = try await journal.change(.save, title: recipe.defaultGoalTitle, recipe: recipe, in: scope)
                    if !goal.isOpen {
                        goal = try await journal.change(.reopen, title: goal.title, id: goal.id, in: scope)
                    }
                    if firstRecipe == nil { firstRecipe = goal }
                }
                if let firstRecipe, let wheat = firstRecipe.packingItems.first,
                   plan.count(for: wheat, marketID: "sample-wheat") == nil {
                    _ = try await journal.countIngredient(goalID: firstRecipe.id, itemID: wheat.id, quantity: 5, in: scope)
                }
                if plan.dough == nil { _ = try await journal.recordDough(15, replacing: nil, in: scope) }
                let ribbon = try JSONDecoder().decode(ReferenceTable.ItemReference.self,
                    from: Data(#"{"ref":"item.99001","name":{"eng":"Sample Ribbon","deu":"Übungsband"}}"#.utf8))
                var setup = plan.goals.first { $0.setup?.items.contains(where: { $0.selectedID == ribbon.ref }) == true }
                    ?? PlayGoal(title: "Dress the picnic table")
                setup.completed = false
                setup.isPutAway = false
                setup.setup = SavedSetup(capturedAt: nil, items: [.init(reference: ribbon, quantity: 1)])
                _ = try await journal.save(setup, in: scope)
                _ = try await journal.change(.save, title: "Choose a picnic spot", in: scope)
                let saved = try await journal.read(scope)
                changed(saved)
                attempt += 1
            } catch { showError = true }
        }
    }
}

/// An offer belongs to the screen that just finished a goal and only lives in view state.
struct GoalMoment: Identifiable {
    let id: UUID
    let title: String
    let journal: PlayGoalJournal
    let scope: PlayGoalScope

    init(goal: PlayGoal, journal: PlayGoalJournal, scope: PlayGoalScope, names: GameNames) {
        id = goal.id
        title = names.goal(goal)
        self.journal = journal
        self.scope = scope
    }
}

extension View {
    func goalMomentOffer(_ offer: Binding<GoalMoment?>, in scope: PlayGoalScope?,
                         linked: ((PlayGoals, UUID) -> Void)? = nil) -> some View {
        modifier(GoalMomentOffer(offer: offer, scope: scope, linked: linked))
    }
}

private struct GoalMomentOffer: ViewModifier {
    @Binding var offer: GoalMoment?
    let scope: PlayGoalScope?
    let linked: ((PlayGoals, UUID) -> Void)?
    @State private var writing: GoalMoment?
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Group {
                    if let moment = offer, moment.scope == scope { prompt(for: moment).transition(.opacity) }
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: offer?.id)
            }
            .onChange(of: offer?.id) { id in
                if id != nil && UIAccessibility.isVoiceOverRunning {
                    UIAccessibility.post(notification: .announcement, argument: String(localized: "Goal finished. Keep this moment is available."))
                }
            }
            .onChange(of: scope) { _ in offer = nil }
            .onChange(of: phase) { if $0 == .background { offer = nil } }
            .onDisappear { offer = nil }
            .sheet(item: $writing) { moment in
                WriteMemoryPage(scope: moment.scope, name: moment.scope == .personal ? String(localized: "Personal journal") : String(localized: "This planet’s journal"),
                                recordingOutcome: true, goalMoment: moment, didLinkGoal: linked, onSave: { _ in })
            }
    }

    private func prompt(for moment: GoalMoment) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Finished · \(moment.title)")
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
                .accessibilityAddTraits(.isHeader)
            Button {
                offer = nil
                writing = moment
            } label: {
                Text("Keep this moment")
                    .multilineTextAlignment(.leading)
                    .frame(minHeight: 44)
            }
            .accessibilityHint("Opens a journal page for words or pictures.")
            .accessibilityIdentifier("keep-finished-moment")
        }
        .frame(maxWidth: 560, alignment: .leading)
        .padding(.horizontal)
        .padding(.top, 8)
        .frame(maxWidth: .infinity)
        .background(.regularMaterial)
    }
}

struct GoalSummary: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.gameNames) private var gameNames
    let goal: PlayGoal
    let search: String

    var body: some View {
        VStack(alignment: .leading) {
            Text(gameNames.playerGoal(goal))
            if let detail = goal.savedPlanDetail(names: gameNames, copy: .player) {
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
            if let request = goal.neighborRequest {
                Text(request.objective).lineLimit(textSize.isAccessibilitySize ? nil : 2).foregroundStyle(.secondary)
            }
            if let match = goal.ingredientMatch(search, names: gameNames, copy: .player) {
                Text(match).font(.footnote).foregroundStyle(.secondary)
            }
            if let bookmark = goal.bookmark {
                Text(bookmark.text).lineLimit(textSize.isAccessibilitySize ? nil : 2).foregroundStyle(.secondary)
            }
            if let sighting = goal.sighting, sighting.clues != goal.bookmark?.text {
                Text(sighting.clues(copy: .player)).font(.footnote).foregroundStyle(.secondary)
            }
            if let note = goal.note {
                Text(note).lineLimit(textSize.isAccessibilitySize ? nil : 2).foregroundStyle(.secondary)
            }
            let time = goal.minutes.map { String(localized: "\($0) min", locale: PlayerLanguage.locale) }
                ?? String(localized: "No estimate")
            Text("Priority \(goal.priority)/5 · \(time)")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

struct JournalExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json, .html] + SharedFileFormat.allCases.map(\.contentType) }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

extension View {
    /// Open Files in the player's journal transfer folder when the OS supports a starting directory.
    @ViewBuilder func journalTransferDirectory() -> some View {
        if #available(iOS 17, *) {
            fileDialogDefaultDirectory(.documentsDirectory)
        } else {
            self
        }
    }
}

struct PlayPlanFiles: View {
    @Environment(\.gameNames) private var gameNames
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let readings: [PlanetReading]
    let sample: Bool
    var incomingPlan: Data? = nil
    var destinationTitle: String? = nil
    let didRestore: (PlayGoals) -> Void
    @State private var document: JournalExportDocument?
    @State private var filename = ""
    @State private var exporting = false
    @State private var exportType: UTType = .json
    @State private var busy = false
    @State private var preview: PlayPlanRestore?
    @State private var portablePreview: PortablePlayerPreview?
    @State private var portableExport: PortablePlayerExport?
    @State private var message: String?

    var body: some View {
        GuideRoom(readingColumn: true) {
            if let message { Text(message).accessibilityIdentifier("plan-file-feedback") }
            if incomingPlan != nil, busy, preview == nil { ProgressView("Checking play plan…") }
            if let portablePreview {
                GuideSection("Review player import") {
                    Text("Planet \(scope.role?.uid ?? "") · \(scope.role?.serverTitle ?? "")")
                    LabeledContent("Exported", value: portablePreview.plan.exportedAt.formatted())
                    Text("Existing records are kept. Only the listed new records will be added to this planet.")
                    ForEach(Array(portablePreview.added.enumerated()), id: \.offset) { _, item in Text(item) }
                    if portablePreview.added.isEmpty { Text("No new supported records to import.") }
                    if !portablePreview.skipped.isEmpty {
                        Text("Keep the original file. These records or fields will stay there.").font(.headline)
                        ForEach(Array(portablePreview.skipped.enumerated()), id: \.offset) { _, item in Text(item) }
                    }
                    Button("Import listed records") {
                        busy = true
                        Task {
                            defer { busy = false }
                            do {
                                let restored = try await journal.restore(portablePreview.plan)
                                didRestore(restored)
                                message = String(localized: "Player records imported. Keep the original file for everything left behind.")
                            } catch { message = PlayerError.message(error, fallback: "Couldn’t complete this change to the play plan. Reopen it and check the current plan.") }
                            self.portablePreview = nil
                        }
                    }.disabled(portablePreview.added.isEmpty)
                    Button("Cancel import") { self.portablePreview = nil }
                }
            } else if let portableExport {
                GuideSection("Review partial player export") {
                    Text("Planet \(scope.role?.uid ?? "") · \(scope.role?.serverTitle ?? "")")
                    ForEach(portableExport.included, id: \.self) { Text($0) }
                    Text("The desktop companion can restore this file into an empty player folder. It holds part of your planet’s records. The lines below stay here or need your attention.")
                    ForEach(Array(portableExport.omitted.enumerated()), id: \.offset) { _, item in Text(item) }
                    Button("Export listed player records") {
                        showExporter(portableExport.data, name: String(localized: "Petit Planet player records"), date: .now)
                        self.portableExport = nil
                    }
                    Button("Cancel export") { self.portableExport = nil }
                }
            } else if let preview {
                GuideSection("Review import") {
                    LabeledContent("Exported", value: preview.exportedAt.formatted())
                    Text("In the file: \(summary(preview.incoming))")
                    let current = summary(preview.current)
                    Text(destinationTitle == nil
                         ? String(localized: "On this device: \(current)")
                         : String(localized: "Current plan: \(current)"))
                    quickGiftNoteReview(preview)
                    if !preview.incoming.personalSteps.isEmpty {
                        DisclosureGroup("Your steps in this file") {
                            ForEach(preview.incoming.personalSteps) { step in
                                Text(step.title + " · " + step.repeats.playerLabel)
                            }
                        }
                    }
                    if !preview.current.personalSteps.isEmpty {
                        Text(preview.incoming.personalSteps.isEmpty
                             ? String(localized: "This file has no personal steps. Restoring clears the steps you added.")
                             : String(localized: "Restoring replaces the steps you added, including their checkmarks."))
                    }
                    if !preview.incoming.collectionNotes.isEmpty || !preview.current.collectionNotes.isEmpty {
                        DisclosureGroup("Collection notes in file (\(preview.incoming.collectionNotes.count))") {
                            ForEach(preview.incoming.collectionNotes) { entry in Text(entry.description(names: gameNames, copy: .player)) }
                        }
                        Text("Restoring replaces all \(preview.current.collectionNotes.count) collection notes on this planet.")
                    }
                    if !preview.incoming.museumDonations.isEmpty || !preview.current.museumDonations.isEmpty {
                        DisclosureGroup("Donation marks in file (\(preview.incoming.museumDonations.count))") {
                            ForEach(preview.incoming.museumDonations) { Text($0.report(names: gameNames, copy: .player)).font(.footnote) }
                        }
                        Text("Restoring replaces this planet’s \(preview.current.museumDonations.count) saved donation marks.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if !preview.incoming.giftReports.isEmpty || !preview.current.giftReports.isEmpty {
                        DisclosureGroup("Gift reports in file (\(preview.incoming.giftReports.count))") {
                            ForEach(Array(preview.incoming.giftReports.enumerated()), id: \.offset) { row in
                                Text(row.element.report(copy: .player)).font(.footnote)
                            }
                        }
                        Text("Restoring replaces this planet’s \(preview.current.giftReports.count) saved gift reports.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if !preview.incoming.recipeBookEntries.isEmpty || !preview.current.recipeBookEntries.isEmpty {
                        DisclosureGroup("Recipe book marks in file (\(preview.incoming.recipeBookEntries.count))") {
                            ForEach(preview.incoming.recipeBookEntries, id: \.recipeID) { entry in
                                Text("\(gameNames.name(entry.recipeID, fallback: entry.name)) · \(entry.mark.displayTitle) · \(entry.observedAt)")
                            }
                        }
                        Text("Restoring replaces all \(preview.current.recipeBookEntries.count) saved recipe book marks on this planet.")
                    }
                    if let checklist = preview.incoming.checklist {
                        DisclosureGroup("Checklist saved \(checklist.savedAt.formatted())") {
                            ForEach(checklist.entries) { entry in
                                Text(checklist.completed.contains(entry.id)
                                     ? String(localized: "Done · \(entry.label)")
                                     : String(localized: "Open · \(entry.label)"))
                            }
                        }
                    }
                    if preview.current.checklist != nil {
                        Text(preview.incoming.checklist == nil
                             ? String(localized: "This file has no checklist. Restoring clears your current tasks and checkmarks.")
                             : String(localized: "Restoring replaces your current tasks and checkmarks."))
                    }
                    if !preview.incoming.watches.isEmpty || !preview.current.watches.isEmpty {
                        DisclosureGroup("Price watches in file (\(preview.incoming.watches.count))") {
                            ForEach(preview.incoming.watches) { watch in Text(gameNames.playerWatch(watch)) }
                        }
                        Text("Restoring replaces all \(preview.current.watches.count) device price watches.")
                    }
                    if !preview.incoming.goals.isEmpty {
                        DisclosureGroup("Goals in this file") {
                            ForEach(preview.incoming.goals) { goal in
                                Text(goal.isPutAway ? String(localized: "\(gameNames.playerGoal(goal)) · Put away") : gameNames.playerGoal(goal))
                            }
                        }
                    }
                    LabeledContent("Plan to replace", value: destinationTitle ?? planScopeLabel)
                    Text("Restoring replaces this plan with the saved version, including its time budget and collection focus.")
                    Button("Restore this plan", role: .destructive) {
                        busy = true
                        Task {
                            defer { busy = false }
                            do {
                                let restored = try await journal.restore(preview)
                                didRestore(restored)
                                message = String(localized: "Play plan restored.")
                            } catch { message = PlayerError.message(error, fallback: "Couldn’t complete this change to the play plan. Reopen it and check the current plan.") }
                            self.preview = nil
                        }
                    }
                    if incomingPlan == nil { Button("Cancel import") { self.preview = nil } }
                }
            } else if incomingPlan == nil {
                Section {
                    Text(planScopeLabel)
                    Button("Export this plan to Files") {
                        busy = true
                        Task {
                            defer { busy = false }
                            do {
                                let date = Date()
                                let data = try await journal.exportPlan(in: scope, at: date)
                                showExporter(data, name: String(localized: "Petit Planet play plan"), date: date, type: .plan)
                            } catch { message = String(localized: "Couldn’t open this plan for export.") }
                        }
                    }
                    JournalImportButton(title: String(localized: "Import a plan from Files"), select: readPlan, fileKind: .plan)
                } footer: {
                    Text("The file contains this plan’s goals, personal steps, checklist, recipes, gifts, dated Neighbor notes, bag counts, visits and preferences. Device plans include price watches. Planet plans include the planet ID, server, Neighbor reports, Snowfall progress and saved Crown beds. Choose a private location in Files.")
                }
                if scope.role != nil {
                    Section {
                        Button("Preview portable player export") {
                            busy = true
                            Task {
                                defer { busy = false }
                                do {
                                    let saved = try await journal.read(scope)
                                    let needsGuide = saved.collectionNotes.contains { $0.category == .dishes && $0.catalogueID == nil }
                                    let guide: DishGuide?
                                    if sample { guide = .sample }
                                    else if needsGuide { guide = try? await RecipeGuide.shared.dishGuide() }
                                    else { guide = nil }
                                    try Task.checkCancellation()
                                    portableExport = try await journal.exportPortablePlayer(in: scope, dishGuide: guide)
                                }
                                catch { message = PlayerError.message(error, fallback: "Couldn’t open this plan for export.") }
                            }
                        }
                        JournalImportButton(title: String(localized: "Import player records from Files"), select: readPortablePlayer)
                    } header: {
                        GuideHeading("Desktop companion transfer")
                    } footer: {
                        Text("Transfer goals with their linked pages and pictures, recipe marks, collection notes, ingredient counts and Neighbor reports. Review the import and keep native backups for your full plan and journal.")
                    }
                }
                if let role = scope.role, !readings.isEmpty {
                    Section {
                        Button("Save both files in the journal folder") {
                            message = nil
                            busy = true
                            Task {
                                defer { busy = false }
                                do {
                                    let files = try await journal.saveTransfer(in: scope, readings: readings, to: .documentsDirectory)
                                    message = String(localized: "Saved in the app’s folder in Files\n\(files.readings.lastPathComponent)\n\(files.plan.lastPathComponent)\n\nBefore deleting the app, copy both files to a private location outside the app’s folder.", locale: PlayerLanguage.locale)
                                } catch let error as PlayPlanFileError {
                                    message = error.playerMessage
                                } catch {
                                    message = String(localized: "Couldn’t save the pair. Check free space or export the files separately.")
                                }
                            }
                        }
                        .accessibilityIdentifier("save-both-plan-files")
                        Button("Export this planet’s readings to Files") {
                            do {
                                let data = try PlanetReading.exportProgress(for: role, in: readings)
                                showExporter(data, name: String(localized: "Petit Planet readings"), date: .now, type: .readings)
                            } catch { message = String(localized: "Couldn’t export the saved planet readings.") }
                        }
                    } header: { GuideHeading("Moving to a new device?") } footer: {
                        Text("Both files contain your planet ID. Readings can include planet and galaxy names, resident names and favor levels, progress, registration and login times, and online status when checked. Keep both private. Use Back up or restore pages in the journal to move its pages and pictures too. On the new device, import readings first, then open the planet and restore its plan.")
                    }
                }
            }
        }
        .disabled(busy)
        .navigationTitle("Transfer play plan")
        .task {
            if let incomingPlan {
                busy = true
                defer { busy = false }
                do {
                    let checked = try await journal.previewPlan(incomingPlan, in: scope)
                    try Task.checkCancellation()
                    preview = checked
                } catch is CancellationError {
                    return
                } catch PlayPlanFileError.wrongPlan(let role) {
                    message = role.map { String(localized: "Choose planet \($0.uid) on \($0.serverTitle) to open this plan.", locale: PlayerLanguage.locale) }
                        ?? String(localized: "Choose My device plan to open this file.")
                } catch {
                    message = String(localized: "This play plan couldn’t be read, so try another copy.")
                }
            }
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: exportType, defaultFilename: filename) { result in
            switch result {
            case .success(let url): message = String(localized: "Exported \(url.lastPathComponent)")
            case .failure(let error): if (error as NSError).code != NSUserCancelledError { message = String(localized: "Couldn’t save the file.") }
            }
            document = nil
        }
        .journalTransferDirectory()
    }

    private var planScopeLabel: String {
        scope.role.map { String(localized: "Planet \($0.uid) · \($0.serverTitle)") }
            ?? String(localized: "My device plan")
    }

    @ViewBuilder private func quickGiftNoteReview(_ preview: PlayPlanRestore) -> some View {
        if let incoming = preview.quickGiftNotesInFile {
            if !incoming.isEmpty {
                DisclosureGroup("Dated Neighbor notes in this file (\(incoming.count))") {
                    quickGiftNoteRows(incoming)
                }
                .accessibilityIdentifier("plan-file-neighbor-notes")
            }
            let replaced = preview.quickGiftNotesBeingReplaced
            if !replaced.isEmpty {
                if incoming.isEmpty { Text("This backup has no dated Neighbor notes.") }
                DisclosureGroup("Dated Neighbor notes to replace or remove (\(replaced.count))") {
                    quickGiftNoteRows(replaced)
                }
                Text("Save a private backup of this plan first if you want to keep those notes.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        } else if preview.keepsCurrentQuickGiftNotes {
            Text("Your current dated Neighbor notes stay with this plan.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    private func quickGiftNoteRows(_ notes: [String: EasyGifts.Note]) -> some View {
        ForEach(notes.sorted { $0.key < $1.key }, id: \.key) { slug, note in
            let name = EasyGifts.guide[slug].map { EasyGifts.localized($0.names, language: gameNames.code) } ?? slug
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.headline)
                Text(note.displayDate).font(.footnote).foregroundStyle(.secondary)
                Text(note.text)
            }
        }
    }

    private func readPlan(_ result: Result<URL, Error>) {
        message = nil
        preview = nil
        busy = true
        Task {
            defer { busy = false }
            do { preview = try await journal.previewPlan(from: result.get(), in: scope) }
            catch { if (error as NSError).code != NSUserCancelledError { message = PlayerError.message(error, fallback: "Couldn’t open this play-plan file. Try another copy.") } }
        }
    }

    private func readPortablePlayer(_ result: Result<URL, Error>) {
        message = nil
        portablePreview = nil
        busy = true
        Task {
            defer { busy = false }
            do { portablePreview = try await journal.previewPortablePlayer(from: result.get(), in: scope,
                                                                           catalogue: sample ? nil : .shared) }
            catch { if (error as NSError).code != NSUserCancelledError { message = PlayerError.message(error, fallback: "Couldn’t open this player export. Try another copy.") } }
        }
    }

    private func showExporter(_ data: Data, name: String, date: Date, type: SharedFileFormat? = nil) {
        message = nil
        document = JournalExportDocument(data: data)
        filename = name + " " + date.ISO8601Format().replacingOccurrences(of: ":", with: "-")
        exportType = type?.contentType ?? .json
        exporting = true
    }

    private func summary(_ plan: PlayGoals) -> String {
        let locale = PlayerLanguage.locale
        let tasks = plan.checklist?.entries.count ?? 0
        let stacks = plan.cropBag.count + plan.ingredientBag.count
        var counts = [
            String(localized: "\(plan.goals.count) goals", locale: locale),
            String(localized: "\(plan.personalSteps.count) personal steps", locale: locale),
            String(localized: "\(tasks) tasks", locale: locale),
            String(localized: "\(stacks) counted stacks", locale: locale),
            String(localized: "\(plan.visits.count) visit reports", locale: locale),
        ]
        if let dough = plan.dough {
            let date = dough.observedAt.formatted(.dateTime.locale(locale))
            counts.append(String(localized: "\(dough.quantity) Dough counted \(date)", locale: locale))
        }
        if !plan.snowfallReports.isEmpty {
            counts.append(String(localized: "\(plan.snowfallReports.count) Snowfall reports", locale: locale))
        }
        if !plan.bondReports.isEmpty {
            counts.append(String(localized: "\(plan.bondReports.count) Bond readings", locale: locale))
        }
        if !plan.neighborChats.isEmpty {
            counts.append(String(localized: "\(plan.neighborChats.count) Neighbor chat reports", locale: locale))
        }
        if !plan.cropFields.isEmpty {
            counts.append(String(localized: "\(plan.cropFields.count) Crown beds", locale: locale))
        }
        if plan.goals.contains(where: { $0.neighborRequest != nil }) {
            counts.append(String(localized: "includes Neighbor request reports"))
        }
        return counts.joined(separator: " · ")
    }
}

func validMinutes(_ text: String) -> Bool {
    text.isEmpty || Int(text).map { (1...1440).contains($0) } == true
}

private struct GoalBagLink: View {
    let goal: PlayGoal
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    let countsChanged: ((PlayGoals) -> Void)?

    var body: some View {
        NavigationLink(goal.giftVisit == nil ? String(localized: "Check ingredients in my bag") : String(localized: "Check this gift in my bag")) {
            RecipeBagView(goalID: goal.id, journal: journal, scope: scope, sample: sample, countsChanged: countsChanged)
        }
    }
}

struct PlayGoalEditor: View {
    @Environment(\.gameNames) private var gameNames
    @Environment(\.dynamicTypeSize) private var textSize
    @State var goal: PlayGoal
    @State private var estimate: String
    @State private var note: String
    @State private var bookmark: String
    @State private var choosingRecipe = false
    private let originallyPutAway: Bool
    private let originalRecipe: SavedRecipe?
    private let originallyCompleted: Bool
    private let readings: [PlanetReading]
    private let countsChanged: ((PlayGoals) -> Void)?
    @State private var saving = false
    @State private var failure = false
    @State private var confirmDelete = false
    @State private var linkedPage: MemoryBook.LinkedPage?
    @State private var linkedPageUnavailable = false
    @State private var setupBag: PlayGoals?
    @State private var goalMoment: GoalMoment?
    @Environment(\.dismiss) private var dismiss
    let existing: Bool
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    let save: (PlayGoal) async throws -> Void
    let delete: () async throws -> Void
    private let onFinish: (GoalMoment) -> Void

    init(goal: PlayGoal, existing: Bool, journal: PlayGoalJournal, scope: PlayGoalScope, sample: Bool,
         readings: [PlanetReading] = [], countsChanged: ((PlayGoals) -> Void)? = nil,
         initialMoment: GoalMoment? = nil, onFinish: @escaping (GoalMoment) -> Void,
         save: @escaping (PlayGoal) async throws -> Void, delete: @escaping () async throws -> Void) {
        self.readings = readings
        _goal = State(initialValue: goal)
        originallyPutAway = goal.isPutAway
        originallyCompleted = goal.completed
        originalRecipe = goal.recipe
        _goalMoment = State(initialValue: initialMoment)
        self.onFinish = onFinish
        self.countsChanged = countsChanged
        _note = State(initialValue: goal.note ?? "")
        _bookmark = State(initialValue: goal.bookmark?.text ?? "")
        _estimate = State(initialValue: goal.minutes.map(String.init) ?? "")
        self.save = save
        self.existing = existing
        self.journal = journal
        self.scope = scope
        self.sample = sample
        self.delete = delete
    }

    var body: some View {
        NavigationStack {
            Form {
                details
                setupSection
                statusRows
                putAwaySection
                sightingSection
                sightingReportsSection
                identificationSection
                storySection
                giftSection
                requestSection
                if let wish = goal.moveIn {
                    Section("Move-in wish") {
                        MoveInCheck(journal: journal, scope: scope, readings: readings, wish: wish)
                    }
                }
                recipeSection
                closingRows
            }
            .goalMomentOffer($goalMoment, in: scope, linked: { _, pageID in
                goal.addSupportingJournalPage(pageID)
            })
            .navigationTitle("Play goal").navigationBarTitleDisplayMode(.inline)
            .sheet(item: $linkedPage) { link in
                NavigationStack { ReviewMemoryPage(scope: link.scope, page: link.page, canStartGoal: false, canOpenLinkedGoals: false) }
            }
            .alert("Original page unavailable", isPresented: $linkedPageUnavailable) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("The page may have been deleted or may be missing from this copy of the journal.")
            }
            .sheet(isPresented: $choosingRecipe) {
                NavigationStack {
                    RecipeGuideView(journal: journal, scope: scope, sample: sample, replacing: goal.id, choose: { recipe in
                        goal.recipe = recipe
                        choosingRecipe = false
                    })
                    .barStays()
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { choosingRecipe = false }
                        }
                    }
                }
            }
            .confirmationDialog("Delete this goal?", isPresented: $confirmDelete) {
                Button("Delete", role: .destructive) {
                    saving = true
                    Task { @MainActor in
                        defer { saving = false }
                        do { try await delete(); dismiss() } catch { failure = true }
                    }
                }
            }
            .barStays()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        saving = true
                        Task { @MainActor in
                            defer { saving = false }
                            goal.minutes = Int(estimate)
                            goal.setNote(note)
                            goal.setBookmark(bookmark)
                            do {
                                try await save(goal)
                                if !sample && goal.completed && !originallyCompleted {
                                    onFinish(GoalMoment(goal: goal, journal: journal, scope: scope, names: gameNames))
                                }
                                dismiss()
                            } catch { failure = true }
                        }
                    }.disabled(saving || goal.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !validMinutes(estimate) || goal.setup?.valid == false)
                }
            }
        }
    }

    @ViewBuilder private var details: some View {
        if textSize.isAccessibilitySize {
            // One line shows only the first few letters at these sizes, so the field wraps. A title stays one line of text.
            TextField("Goal title", text: $goal.title, axis: .vertical)
                .accessibilityLabel("Goal title")
                .onChange(of: goal.title) { title in
                    let line = title.split(whereSeparator: \.isNewline).joined(separator: " ")
                    if line != title { goal.title = line }
                }
        } else {
            TextField("Goal title", text: $goal.title)
        }
        TextField("Where I left it (optional)", text: $bookmark, axis: .vertical)
            .accessibilityLabel("Where I left it (optional)")
            .accessibilityIdentifier("goal-bookmark")
        Stepper("Priority: \(goal.priority) of 5", value: $goal.priority, in: 1...5)
        TextField("Estimated minutes (optional)", text: $estimate).keyboardType(.numberPad)
        TextField("Note for this goal", text: $note, axis: .vertical)
            .accessibilityLabel("Note for this goal")
            .accessibilityIdentifier("play-goal-note")
    }

    @ViewBuilder private var setupSection: some View {
        if let setup = goal.setup {
            Section("Saved setup checklist") {
                Text(setup.sourceLabel(copy: .player))
                    .font(.footnote).foregroundStyle(.secondary)
                ForEach(Array(setup.items.enumerated()), id: \.offset) { index, item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.label(copy: .player, names: gameNames))
                        if let setupBag {
                            Text(item.comparison(in: setupBag, copy: .player)).font(.footnote).foregroundStyle(.secondary)
                        }
                        if !goal.completed, !sample {
                            NavigationLink(item.selectedID == nil ? String(localized: "Choose exact item") : String(localized: "Change item choice")) {
                                BackpackItemPicker(initialQuery: item.name) { choice in
                                    goal.setup?.items[index].choose(choice)
                                }
                            }
                            if item.selectedID != nil {
                                Button("Clear item choice") { goal.setup?.items[index].choose(nil) }
                                    .buttonStyle(.borderless)
                            }
                        }
                    }
                }
                if !setup.valid {
                    Text("Choose each exact item only once before saving.")
                        .foregroundStyle(.secondary)
                }
                if !setup.gatheringTargets.isEmpty, !sample {
                    NavigationLink("Find stops for selected items") {
                        SetupGatheringReport(journal: journal, scope: scope, targets: setup.gatheringTargets)
                    }
                }
                Button("Remove setup checklist") { goal.setup = nil }
            }
            .task { setupBag = try? await journal.read(scope) }
        }
    }

    @ViewBuilder private var statusRows: some View {
        if existing, !sample, let pageID = goal.journalPageID {
            Button("Open original journal page") { openLinkedPage(pageID) }
        }
        if !goal.isPutAway {
            Toggle("Completed", isOn: $goal.completed)
        }
    }

    @ViewBuilder private var putAwaySection: some View {
        if existing && !goal.completed {
            Section {
                Button(goal.isPutAway ? String(localized: "Bring back") : String(localized: "Put away")) { goal.isPutAway.toggle() }
            } footer: {
                if goal.isPutAway {
                    if goal.recipe != nil || goal.giftVisit != nil {
                        Text("Save to stop planning and packing for this goal. Its supplies may appear as surplus to sell. Bag counts stay the same.")
                    } else {
                        Text("Save to leave this goal out of visits. You can still find it in your plan and search.")
                    }
                } else if originallyPutAway {
                    Text("Save to include this goal in visits and packing again.")
                } else {
                    Text("Put this goal away until you want it again. To skip just one visit, use First move.")
                }
            }
        }
    }

    @ViewBuilder private var sightingSection: some View {
        if let sighting = goal.sighting {
            Section("Saved sighting") {
                Text(sighting.clues(copy: .player))
                if existing {
                    SavedSightingLink(sighting: sighting, scope: scope, sample: sample)
                }
                Button("Remove clues from goal") {
                    if bookmark == sighting.clues { bookmark = "" }
                    goal.sighting = nil
                }
            }
        }
    }

    @ViewBuilder private var identificationSection: some View {
        if existing, scope.role != nil,
           goal.sighting != nil || !goal.sightingReports.isEmpty || goal.identifiedCreature != nil {
            Section {
                if let name = goal.identifiedCreature {
                    LabeledContent("Your identification", value: name)
                    Button("Clear identification") { goal.clearIdentification() }
                }
                NavigationLink(goal.identifiedCreature == nil ? String(localized: "Link a discovery") : String(localized: "Choose another discovery")) {
                    CollectionNotesView(journal: journal, scope: scope, sample: sample, category: .creatures,
                                        search: .init(state: .discovered),
                                        chooseDiscovery: { goal.linkDiscovery($0) })
                }
            } footer: {
                Text("Link a creature you marked as discovered on this planet. Save to apply the identification.")
            }
        }
    }

    @ViewBuilder private var giftSection: some View {
        if let visit = goal.giftVisit {
            Section("Gift for \(gameNames.neighbor(visit))") {
                LabeledContent("Bring", value: gameNames.name(visit.giftID, fallback: visit.giftName))
                LabeledContent("Catalogue reaction", value: visit.reaction.reviewTitle)
                Text("Saved \(visit.savedAt.formatted())").font(.footnote).foregroundStyle(.secondary)
                if scope.role != nil && goal.isOpen && !originallyPutAway {
                    GoalBagLink(goal: goal, journal: journal, scope: scope, sample: sample, countsChanged: countsChanged)
                }
                if let source = visit.source { Link("View on Miracle Parade", destination: source) }
                else { Text("Sample planet · fictional gift preferences") }
            }
        }
    }

    @ViewBuilder private var requestSection: some View {
        if let request = goal.neighborRequest {
            Section {
                Text(request.goalTitle).font(.headline)
                Text(request.objective)
                Text("\(request.status.label(copy: .player)) · \(request.provenance(copy: .player))").font(.footnote).foregroundStyle(.secondary)
                if request.kind == .bondMemo, let title = request.title {
                    NavigationLink("Look up this Memo") {
                        MemoGuideView(journal: journal, scope: scope, sample: sample,
                                      initialQuery: title, initialNeighbor: request.neighbor)
                    }
                }
            } header: {
                Text(request.kind.label(copy: .player))
            } footer: {
                Text("The Completed switch applies to this play goal. Use Neighbor requests to update the game report.")
            }
        }
    }

    @ViewBuilder private var closingRows: some View {
        if existing { Button("Delete goal", role: .destructive) { confirmDelete = true } }
        if !validMinutes(estimate) { Text("Enter 1 to 1440 minutes, or leave the estimate empty.") }
        if failure { Text("Couldn’t update this goal. Your changes are still here.") }
    }

    @ViewBuilder private var sightingReportsSection: some View {
        if existing {
            Section {
                ForEach(goal.sightingReports.reversed()) { report in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Saved \(report.savedAt.formatted())")
                            .font(.footnote).foregroundStyle(.secondary)
                        Text(report.sighting.clues(copy: .player))
                    }
                    SavedSightingLink(sighting: report.sighting, scope: scope, sample: sample)
                        .accessibilityLabel("Check clues for \(report.sighting.clues(copy: .player))")
                    Button("Remove this sighting", role: .destructive) {
                        goal.removeSightingReport(report.id)
                    }
                    .accessibilityLabel("Remove sighting for \(report.sighting.clues(copy: .player))")
                }
                NavigationLink("Add a separate sighting") {
                    CreatureSightingView(journal: nil, scope: scope, sample: sample,
                                         addToGoal: { goal.recordSighting($0) })
                }
            } header: {
                Text("Other sightings")
            } footer: {
                Text("Each report keeps its own clues. Save the goal to keep these edits.")
            }
        }
    }

    @ViewBuilder private var storySection: some View {
        if existing {
            Section {
                ForEach(goal.storyEntries.reversed()) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        let savedAt = entry.savedAt.formatted(date: .abbreviated, time: .shortened)
                        Text("\(entry.kind.title(copy: .player)) · \(savedAt)")
                            .font(.footnote).foregroundStyle(.secondary)
                        Text(entry.text)
                    }
                    Button(entry.kind == .attempt ? "Remove attempt" : "Remove guess", role: .destructive) {
                        goal.removeStoryEntry(entry.id)
                    }
                    .accessibilityLabel("Remove entry: \(entry.text)")
                }
                NavigationLink("Add an attempt or guess") {
                    AddGoalStoryEntry { kind, text in
                        goal.recordStory(kind, text: text)
                    }
                }
                if !sample {
                    ForEach(goal.supportingJournalPageIDs, id: \.self) { id in
                        GoalEvidenceRow(id: id, scope: scope, open: { openLinkedPage(id) },
                                        remove: { goal.removeSupportingJournalPage(id) })
                    }
                    NavigationLink("Link a journal page") {
                        GoalEvidencePicker(scope: scope,
                                           excluded: Set(goal.supportingJournalPageIDs + [goal.journalPageID].compactMap { $0 }),
                                           add: { goal.addSupportingJournalPage($0) })
                    }
                }
            } header: {
                Text("Story so far")
            } footer: {
                Text("Save the goal to keep story edits.")
            }
        }
    }

    @ViewBuilder private var recipeSection: some View {
        if let recipe = goal.recipe {
            Section(originalRecipe == recipe ? String(localized: "Saved recipe") : String(localized: "Recipe for this goal")) {
                Text(gameNames.recipe(recipe)).font(.headline)
                if !goal.completed {
                    Stepper("Batch · \(goal.batchSize) crafts",
                            value: Binding(get: { goal.batchSize }, set: { goal.setBatchSize($0) }),
                            in: 1...PlayGoal.batchLimit)
                        .accessibilityIdentifier("goal-recipe-batch")
                    Text("Visit packing, sale reservations and bag checks plan this many crafts.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if goal.batchSize > 1 {
                    LabeledContent("Batch", value: String(localized: "\(goal.batchSize) crafts", locale: PlayerLanguage.locale))
                }
                if originalRecipe == recipe, scope.role != nil, !goal.isPutAway, !originallyPutAway {
                    GoalBagLink(goal: goal, journal: journal, scope: scope, sample: sample, countsChanged: countsChanged)
                        .accessibilityIdentifier("editor-recipe-bag")
                }
                if let station = recipe.station {
                    LabeledContent("Cooked in", value: station)
                    Text(SavedRecipe.cookingPlace(copy: .player)).font(.footnote).foregroundStyle(.secondary)
                }
                if let quality = recipe.quality { LabeledContent("Quality", value: quality) }
                if recipe.ingredients.isEmpty { Text("No ingredient list was supplied.") }
                ForEach(Array(SavedRecipe.combining(gameNames.ingredients(recipe)).enumerated()), id: \.offset) { _, line in Text(line) }
                if originalRecipe != recipe {
                    if scope.role != nil {
                        NavigationLink("Check before saving") {
                            RecipeBagPreview(recipe: recipe, journal: journal, scope: scope, replacing: goal.id)
                        }
                    }
                    Text("Save the goal to keep this recipe offline.").font(.footnote)
                }
                if originalRecipe == recipe {
                    Text("Saved \(recipe.savedAt.formatted())").font(.footnote).foregroundStyle(.secondary)
                }
                if let source = recipe.source { Link("View on Miracle Parade", destination: source) }
                if !goal.completed {
                    Button("Remove recipe from goal") { goal.recipe = nil }
                }
            }
        } else if goal.giftVisit == nil && goal.setup == nil && !goal.completed {
            Section {
                Button("Choose a recipe") { choosingRecipe = true }
                if let originalRecipe {
                    Button("Restore \(gameNames.recipe(originalRecipe))") { goal.recipe = originalRecipe }
                }
            } footer: {
                if originalRecipe != nil {
                    Text("Saving removes the recipe and its ingredient needs from this goal. Your bag counts stay the same.")
                }
            }
        }
    }

    private func openLinkedPage(_ id: UUID) {
        Task {
            linkedPage = try? await MemoryBook.device.linkedPage(id, from: scope, forAssistant: false)
            linkedPageUnavailable = linkedPage == nil
        }
    }
}

private struct GoalEvidenceRow: View {
    let id: UUID
    let scope: PlayGoalScope
    let open: () -> Void
    let remove: () -> Void
    @State private var page: MemoryBook.LinkedPage?
    @State private var loaded = false

    var body: some View {
        if let page {
            Button(action: open) { GoalEvidenceLabel(page: page.page) }
        } else {
            Text(loaded ? String(localized: "Journal page unavailable") : String(localized: "Opening journal reference…"))
                .foregroundStyle(.secondary)
                .task(id: id) {
                    page = try? await MemoryBook.device.linkedPage(id, from: scope, forAssistant: false)
                    loaded = true
                }
        }
        Button("Remove page link", role: .destructive, action: remove)
    }
}

private struct GoalEvidencePicker: View {
    let scope: PlayGoalScope
    let excluded: Set<UUID>
    let add: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var pages: [MemoryPage]?
    @State private var failed = false
    @State private var search = ""

    var body: some View {
        List {
            if let pages {
                let matches = pages.filter { search.isEmpty || $0.matches(search, voice: .all) }
                if matches.isEmpty {
                    Text(search.isEmpty ? String(localized: "No other pages to link in this journal.") : String(localized: "No matching pages."))
                }
                ForEach(matches) { page in
                    Button {
                        add(page.id)
                        dismiss()
                    } label: { GoalEvidenceLabel(page: page) }
                }
            } else if failed {
                Text("Couldn’t open this journal. Go back and try again.")
            } else {
                ProgressView("Opening journal…")
            }
        }
        .navigationTitle("Link a journal page")
        .searchable(text: $search)
        .task {
            do {
                pages = try await MemoryBook.device.recall("", in: scope)
                    .filter { !excluded.contains($0.id) }
            } catch {
                failed = true
            }
        }
    }
}

private struct GoalEvidenceLabel: View {
    let page: MemoryPage

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            let words = (page.correction ?? page.playerText).split(whereSeparator: \.isNewline).first
            Text(page.title.isEmpty ? words.map { String($0) } ?? page.place ?? String(localized: "Journal page") : page.playerTitle)
                .lineLimit(2)
            Text(page.date.formatted(date: .abbreviated, time: .shortened))
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

private struct AddGoalStoryEntry: View {
    @Environment(\.dismiss) private var dismiss
    @State private var kind = PlayGoal.StoryEntry.Kind.attempt
    @State private var text = ""
    let add: (PlayGoal.StoryEntry.Kind, String) -> Void

    var body: some View {
        Form {
            Picker("Entry", selection: $kind) {
                ForEach(PlayGoal.StoryEntry.Kind.allCases) { kind in
                    Text(kind.title(copy: .player)).tag(kind)
                }
            }
            TextField(kind == .attempt ? String(localized: "What did you try?") : String(localized: "What did you think it was?"), text: $text, axis: .vertical)
                .accessibilityLabel(kind == .attempt ? String(localized: "What did you try?") : String(localized: "What did you think it was?"))
                .accessibilityIdentifier("goal-story-entry")
            Button("Add to story") {
                add(kind, text)
                dismiss()
            }
            .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .navigationTitle("Add to story")
    }
}

/// One planet's last in-game count. A shopping budget never writes to the journal.
struct DoughBalanceRow: View {
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let count: BagCrop?
    var screenshotAmount: Int? = nil
    var screenshotTime: Date? = nil
    let updated: (PlayGoals) -> Void
    @State private var editing = false

    var body: some View {
        Button {
            editing = true
        } label: {
            VStack(alignment: .leading) {
                if let screenshotAmount { Text("Review screenshot balance · \(screenshotAmount)").font(.headline) }
                LabeledContent("Dough balance", value: count.map { String($0.quantity) } ?? String(localized: "Unknown"))
                if let count {
                    Text("Counted \(count.observedAt.formatted())").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityIdentifier("planet-dough")
        .sheet(isPresented: $editing) {
            DoughBalanceEditor(journal: journal, scope: scope, count: count, screenshotAmount: screenshotAmount,
                               screenshotTime: screenshotTime, updated: updated)
        }
    }
}

private struct DoughBalanceEditor: View {
    @Environment(\.dismiss) private var dismiss
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let updated: (PlayGoals) -> Void
    let isScreenshot: Bool
    @State private var count: BagCrop?
    @State private var amount: String
    @State private var capturedAt: Date
    @State private var saving = false
    @State private var failure: String?

    init(journal: PlayGoalJournal, scope: PlayGoalScope, count: BagCrop?, screenshotAmount: Int?,
         screenshotTime: Date?, updated: @escaping (PlayGoals) -> Void) {
        self.journal = journal
        self.scope = scope
        self.updated = updated
        isScreenshot = screenshotTime != nil
        _count = State(initialValue: count)
        _amount = State(initialValue: screenshotAmount.map(String.init) ?? "")
        _capturedAt = State(initialValue: screenshotTime ?? .now)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let count {
                        Text("\(count.quantity) Dough · \(count.observedAt.formatted())")
                    }
                    TextField("Dough counted in game", text: $amount).keyboardType(.numberPad)
                    if isScreenshot {
                        DatePicker("Screenshot taken", selection: $capturedAt, in: ...Date.now)
                    }
                } footer: {
                    Text(!isScreenshot ? String(localized: "Enter the amount you see in game, including zero. Earlier counts stay in your history.") :
                         String(localized: "Check that the screenshot shows Dough, confirm the amount and capture time, then save the count for this planet."))
                }
                if !isScreenshot {
                    NavigationLink("Dough history") {
                        DoughHistoryView(journal: journal, scope: scope) { plan in
                            count = plan.dough
                            updated(plan)
                        }
                    }
                }
                if let failure { Text(failure) }
            }
            .navigationTitle("Dough balance").navigationBarTitleDisplayMode(.inline)
            .barStays()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save count") { if let value = Int(amount) { save(value) } }
                        .disabled(saving || (Int(amount) ?? -1) < 0)
                }
            }
            .disabled(saving)
            .interactiveDismissDisabled(saving)
        }
    }

    private func save(_ value: Int) {
        saving = true
        Task { @MainActor in
            defer { saving = false }
            do {
                updated(try await journal.recordDough(value, replacing: count, in: scope,
                                                     screenshotTakenAt: isScreenshot ? capturedAt : nil))
                dismiss()
            } catch PlayGoalJournal.InputError.supersededCount {
                do {
                    let latest = try await journal.read(scope)
                    updated(latest)
                    if latest.dough == count, isScreenshot {
                        failure = String(localized: "A newer balance is already saved. Check the screenshot's capture time.")
                    } else {
                        failure = String(localized: "The saved count changed. Check the latest balance before trying again.")
                    }
                    count = latest.dough
                } catch { failure = String(localized: "Couldn’t reload your balance. Reopen this plan and try again.") }
            } catch { failure = String(localized: "Couldn’t save your balance. Try again.") }
        }
    }
}

private struct DoughHistoryView: View {
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let updated: (PlayGoals) -> Void
    @State private var counts: [BagCrop]?
    @State private var target = ""
    @State private var failure: String?
    @State private var houses: HouseAffordability?
    @Environment(\.gameNames) private var gameNames

    var body: some View {
        List {
            if let counts {
                Section("Across saved counts") {
                    TextField("Dough needed in total (optional)", text: $target).keyboardType(.numberPad)
                    if !target.isEmpty && (Int(target) ?? -1) < 0 {
                        Text("Enter a whole Dough amount of zero or more.")
                    }
                    Text(DoughOutlook(counts: counts, target: Int(target).flatMap { $0 >= 0 ? $0 : nil },
                                     currency: GameMoney.name("Dough", language: gameNames.code),
                                     dateLabel: AdviceLanguage.player.stamp, copy: .player).report)
                }
                Section("Larger houses") {
                    if let houses {
                        let lines = houses.lines(counts: counts, language: gameNames.code, at: .now, copy: .player)
                        ForEach(lines.indices, id: \.self) { index in Text(lines[index]) }
                    } else {
                        ProgressView("Looking up house prices…")
                    }
                }
                Section("Newest first") {
                    ForEach(counts, id: \.observedAt) { count in
                        NavigationLink {
                            DoughCountCorrection(journal: journal, scope: scope, count: count) { plan in
                                countsChanged(plan)
                                updated(plan)
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(count.quantity.formatted()) Dough").font(.headline)
                                Text(count.observedAt.formatted()).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if counts.isEmpty { Text("Save a balance from the game to begin.") }
                }
            } else if let failure {
                Text(failure)
                Button("Try again") { Task { await load() } }
            } else {
                ProgressView("Opening Dough history")
            }
        }
        .navigationTitle("Dough history")
        .task { await load() }
        .task(id: gameNames.code) {
            houses = nil
            if let result = try? await HouseAffordability.load(using: .shared, language: gameNames.code), !Task.isCancelled {
                houses = result
            }
        }
    }

    private func countsChanged(_ plan: PlayGoals) {
        counts = plan.doughCounts
        failure = nil
    }

    @MainActor private func load() async {
        do { countsChanged(try await journal.read(scope)) }
        catch { failure = String(localized: "Couldn’t open your saved Dough counts.") }
    }
}

private struct DoughCountCorrection: View {
    @Environment(\.dismiss) private var dismiss
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let count: BagCrop
    let updated: (PlayGoals) -> Void
    @State private var amount: String
    @State private var saving = false
    @State private var forgetting = false
    @State private var failure: String?

    init(journal: PlayGoalJournal, scope: PlayGoalScope, count: BagCrop, updated: @escaping (PlayGoals) -> Void) {
        self.journal = journal
        self.scope = scope
        self.count = count
        self.updated = updated
        _amount = State(initialValue: String(count.quantity))
    }

    var body: some View {
        Form {
            Section {
                Text(count.observedAt.formatted())
                TextField("Dough counted in game", text: $amount).keyboardType(.numberPad)
                Button("Save correction") { if let value = Int(amount) { save(value) } }
                    .disabled((Int(amount) ?? -1) < 0)
            }
            Button("Forget this count", role: .destructive) { forgetting = true }
                .alert("Forget this Dough count?", isPresented: $forgetting) {
                    Button("Forget", role: .destructive) { save(nil) }
                    Button("Cancel", role: .cancel) {}
                }
            if let failure { Text(failure) }
        }
        .disabled(saving)
        .navigationTitle("Correct a count")
    }

    private func save(_ value: Int?) {
        saving = true
        Task { @MainActor in
            defer { saving = false }
            do {
                updated(try await journal.editDough(count, amount: value, in: scope))
                dismiss()
            } catch PlayGoalJournal.InputError.supersededCount {
                if let latest = try? await journal.read(scope) { updated(latest) }
                failure = String(localized: "This count changed. Open the latest copy from your history.")
            } catch {
                failure = String(localized: "Couldn’t save your change. Try again.")
            }
        }
    }
}

private struct PlayBudgetEditor: View {
    @State private var text: String
    @State private var saving = false
    @State private var failure = false
    @Environment(\.dismiss) private var dismiss
    let save: (Int?) async throws -> Void

    init(minutes: Int?, save: @escaping (Int?) async throws -> Void) {
        _text = State(initialValue: minutes.map(String.init) ?? "")
        self.save = save
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Minutes available", text: $text).keyboardType(.numberPad)
                } footer: { Text("Enter 1 to 1440 minutes, or leave empty to see your three highest-priority goals.") }
                if failure { Text("Couldn’t save the time budget. Try again.") }
            }
            .navigationTitle("Session time").navigationBarTitleDisplayMode(.inline)
            .barStays()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        saving = true
                        Task { @MainActor in
                            defer { saving = false }
                            do { try await save(Int(text)); dismiss() } catch { failure = true }
                        }
                    }.disabled(saving || !validMinutes(text))
                }
            }
        }
    }
}

extension RecipeBookEntry.Mark {
    var displayTitle: String {
        switch self {
        case .learned: String(localized: "learned")
        case .locked: String(localized: "locked")
        }
    }
}
