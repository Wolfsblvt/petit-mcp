import PlanetCore
import SwiftUI

struct RecipeIngredientLink: View {
    @Environment(\.gameNames) private var gameNames
    let agenda: PlayAgenda
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    let countsChanged: (PlayGoals) -> Void

    var body: some View {
        let packing = agenda.packingGoals
        if scope.role != nil, let goal = packing.first(where: { !$0.packingItems.isEmpty }) {
            let others = packing.filter { $0.id != goal.id }.map(\.id)
            let label = goal.recipe.map { String(localized: "Check ingredients for \(gameNames.recipe($0))") } ?? String(localized: "Check this gift in my bag")
            let combined = agenda.giftGoals.isEmpty ? String(localized: "Check ingredients for this visit") : String(localized: "Check my bag for this visit")
            NavigationLink(others.isEmpty ? label : combined) {
                RecipeBagView(goalID: goal.id, journal: journal, scope: scope,
                              sample: sample, countsChanged: countsChanged, include: others)
            }
        }
    }
}

/// Read-only check of a catalogue recipe or an unsaved change to a goal.
struct RecipeBagPreview: View {
    @Environment(\.gameNames) private var gameNames
    let recipe: SavedRecipe
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    var replacing: UUID?
    @State private var plan: PlayGoals?
    @State private var failed = false
    @State private var crafts = 1
    @State private var includeVisit = false
    @State private var extraIDs: Set<UUID> = []

    var body: some View {
        GuidePage(.cooking, title: "Check before saving") {
            if let plan {
                let preview = plan.previewRecipe(recipe, crafts: crafts, replacing: replacing,
                                                 includeVisit: includeVisit, extraIDs: extraIDs, names: gameNames, copy: .player)
                let packing = preview.packing
                Section {
                    Stepper("Crafts · \(crafts)", value: $crafts, in: 1...Int.max)
                    if preview.hasVisit {
                        Toggle("Also pack for my usual visit", isOn: $includeVisit)
                    }
                    if !preview.choices.isEmpty {
                        ExtraPackingGoals(goals: preview.choices, selection: $extraIDs,
                                          explanation: String(localized: "Choose goals for this check. Temporary choices on other screens stay there."))
                    }
                    if !preview.included.isEmpty {
                        Text("One each · \(preview.included.map(gameNames.playerGoal).formatted(.list(type: .and).locale(PlayerLanguage.locale)))").font(.footnote)
                    }
                } header: {
                    GuideHeading(gameNames.recipe(recipe))
                } footer: {
                    Text("This preview uses your recorded counts. It leaves your goals, visit and bag unchanged.")
                }
                GuideSection("Your bag") {
                    Text(packing.report).textSelection(.enabled)
                    if let batch = packing.smallerPreview {
                        Button("Try \(batch) and keep the other goals") { crafts = batch }
                    } else if preview.included.isEmpty, let batch = recipe.largestCountedBatch(in: plan), batch > 0, batch != crafts {
                        Button("Try largest counted batch (\(batch))") { crafts = batch }
                    }
                    if packing.canLookUpStops {
                        NavigationLink("Find gathering stops") {
                            GatheringStopsView(packing: packing, sample: recipe.source == nil)
                        }
                        if recipe.source != nil {
                            Text("Looks up public item IDs on Miracle Parade. Your counts stay here.").font(.footnote)
                        }
                    }
                }
            } else if failed {
                Text("Couldn’t read this planet’s bag. Go back and open the preview again.")
            } else {
                ProgressView("Checking your bag…")
            }
        }
        .task {
            do { plan = try await journal.read(scope) }
            catch { if !Task.isCancelled { failed = true } }
        }
    }
}

struct RecipeBagView: View {
    @Environment(\.gameNames) private var gameNames
    let goalID: UUID
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    var countsChanged: ((PlayGoals) -> Void)? = nil
    var include: [UUID] = []
    var expectedTargets: [UUID: PlayGoal.PackingTarget] = [:]
    /// Set for the sample planet's own dish, which leads on to the guide for every dish.
    var leaveSample: ((SampleLeave) -> Void)? = nil
    @State private var plan: PlayGoals?
    @State private var crafts = "1"
    @State private var error: String?
    @State private var extras: [UUID: String] = [:]
    @State private var edit: IngredientRow?
    @State private var showSale = false
    @State private var shop: HomeShopReading?

    private func craftCount(_ label: String, text: Binding<String>, prompt: String) -> some View {
        VStack(alignment: .leading) {
            Text(label).accessibilityHidden(true)
            TextField("", text: text, prompt: Text(prompt))
                .textFieldStyle(.roundedBorder)
                .keyboardType(.numberPad)
                .frame(minHeight: 44)
                .accessibilityLabel(label)
        }
    }

    // Allocate shared stacks in the original order, then include any manually added goals.
    private func packingOrder(_ lhs: PlayGoal, _ rhs: PlayGoal) -> Bool {
        (include.firstIndex(of: lhs.id) ?? include.count) < (include.firstIndex(of: rhs.id) ?? include.count)
    }

    private var primary: PlayGoal? {
        guard let plan, plan.matchesPackingTargets(expectedTargets) else { return nil }
        return plan.goals.first { $0.id == goalID }
    }

    private var packingList: some View {
        GuidePage(.cooking, title: primary?.recipe.map(gameNames.recipe)
                  ?? primary?.giftVisit.map { gameNames.playerName($0.giftID, fallback: $0.giftName) } ?? String(localized: "Packing")) {
            if let plan, let primary {
                let recipe = primary.recipe
                let others = plan.goals.filter { $0.id != goalID && $0.recipe != nil && $0.isOpen }
                let selected = others.filter { extras[$0.id]?.isEmpty == false }.sorted(by: packingOrder)
                let gifts = plan.goals.filter { $0.id != goalID && $0.giftVisit != nil && $0.isOpen }
                let bringing = gifts.filter { extras[$0.id] != nil }.sorted(by: packingOrder)
                let orders: [(UUID, Int)] = (recipe == nil ? [] : [(goalID, Int(crafts) ?? 0)])
                    + selected.map { ($0.id, Int(extras[$0.id] ?? "") ?? 0) }
                let visits = (primary.giftVisit == nil ? [] : [goalID]) + bringing.map(\.id)
                let packing = plan.packRecipes(orders, giftGoals: visits, names: gameNames, copy: .player)
                GuideSection(recipe.map { $0.isMaterialCraft ? String(localized: "Crafting plan") : String(localized: "Cooking plan") } ?? String(localized: "Gift plan")) {
                    if let gift = primary.giftVisit {
                        let item = gameNames.playerName(gift.giftID, fallback: gift.giftName)
                        Text("Bring \(item) to \(gameNames.neighbor(gift)). Catalogue reaction: \(gift.reaction.reviewTitle).")
                    }
                    if recipe != nil { craftCount(String(localized: "Crafts"), text: $crafts, prompt: String(localized: "Quantity")) }
                    if !gifts.isEmpty {
                        DisclosureGroup(bringing.isEmpty ? String(localized: "Pack gifts too") : String(localized: "Also bringing · \(bringing.count)", locale: PlayerLanguage.locale)) {
                            ForEach(gifts) { goal in
                                if let gift = goal.giftVisit {
                                    Toggle(String(localized: "\(gameNames.playerName(gift.giftID, fallback: gift.giftName)) for \(gameNames.neighbor(gift))"),
                                           isOn: Binding(get: { extras[goal.id] != nil },
                                                         set: { extras[goal.id] = $0 ? "1" : nil }))
                                }
                            }
                            Text("Set aside one per visit. Your bag counts stay unchanged.").font(.footnote)
                        }
                    }
                    if !others.isEmpty {
                        DisclosureGroup(selected.isEmpty ? String(localized: "Make other recipes too") : String(localized: "Also making · \(selected.count)", locale: PlayerLanguage.locale)) {
                            ForEach(others) { goal in
                                craftCount(gameNames.playerGoal(goal), text: Binding(get: { extras[goal.id] ?? "" },
                                                                     set: { extras[goal.id] = $0 }), prompt: String(localized: "Skip"))
                            }
                            Text("Enter how many crafts to make for each open goal. Clear a field to leave it out. These choices last for this visit.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    if selected.isEmpty, visits.isEmpty, let batch = recipe?.largestCountedBatch(in: plan) {
                        if batch > 0 {
                            Button("Use largest counted batch (\(batch))") { crafts = String(batch) }
                        } else {
                            Text("Your recorded counts don’t cover one craft yet.").foregroundStyle(.secondary)
                        }
                    }
                    if !packing.smallerBatches.isEmpty {
                        Text("Change one quantity for this visit. Keep the other recipes and gifts.")
                            .font(.footnote).foregroundStyle(.secondary)
                        ForEach(packing.smallerBatches, id: \.goalID) { option in
                            Button("Try \(option.crafts) for \(option.title)") {
                                if option.goalID == goalID { crafts = String(option.crafts) }
                                else { extras[option.goalID] = String(option.crafts) }
                            }
                        }
                    }
                    if showSale {
                        let dates = [Date.now] + (shop?.priceChanges() ?? [])
                        TimelineView(.explicit(dates.sorted())) { context in
                            let at = sample ? (shop?.board?.observedAt ?? shop?.observedAt ?? context.date) : context.date
                            MarketAdviceView(advice: packing.saleAdvice(in: plan, using: shop, at: at, language: .player))
                        }
                    } else { Text(packing.report).textSelection(.enabled) }
                    if packing.canLookUpStops {
                        NavigationLink("Find gathering stops") {
                            GatheringStopsView(packing: packing, sample: sample)
                        }
                        if !sample {
                            Text("Looks up public item IDs on Miracle Parade. Your counts stay here.")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    if packing.covered {
                        Button("Price the remaining harvest") {
                            Task {
                                do {
                                    shop = try await HomeShopReading.forJournal(sample: sample)
                                    showSale = true
                                } catch { self.error = String(localized: "Couldn’t open the shop reading.") }
                            }
                        }
                    }
                }
                let items = ingredients(in: plan, including: [primary] + selected + bringing)
                GuideSection("Count ingredients for this planet") {
                    if !items.isEmpty { reviewScreenshot(items) }
                    ForEach(items) { item in
                        let record = item.record
                        Button {
                            error = nil
                            edit = item
                        } label: {
                            VStack(alignment: .leading) {
                                LabeledContent(gameNames.playerName(item.id, fallback: item.name), value: record.map { String($0.quantity) } ?? String(localized: "Uncounted"))
                                if let record {
                                    if plan.needsRecount(record, ingredientID: item.id, ingredientName: item.name) {
                                        Text("You may have used some for a recipe or gift. Tap to check the count.").font(.footnote)
                                    }
                                    Text("\(record.sourceLabel(copy: .player)) · \(record.observedAt.formatted())")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .accessibilityIdentifier("ingredient-" + item.id)
                    }
                }
                if let leaveSample { SampleLeadsOn(journal: journal, scope: scope, leave: leaveSample) }
            } else if plan != nil {
                Text(expectedTargets.isEmpty ? String(localized: "Reopen the plan to choose a current goal.")
                     : String(localized: "A goal or its packing list changed. Go back and open the current plan to check what to bring."))
            } else if error == nil { ProgressView("Opening bag…") }
            if let error { Text(error) }
        }
    }

    var body: some View {
        packingList
        .toolbar {
            if !sample {
                ScreenshotButton(scope: scope, changed: {
                    Task {
                        do { applyCounts(try await journal.read(scope)) }
                        catch { self.error = String(localized: "Couldn’t reload this bag.") }
                    }
                })
            }
        }
        .onChange(of: crafts) { _ in showSale = false }
        .onChange(of: extras) { _ in showSale = false }
        .scrollDismissesKeyboard(.immediately)
        .task {
            let firstOpen = plan == nil
            do {
                let loaded = try await journal.read(scope)
                if firstOpen {
                    // Start from each goal's saved batch. Edits here last for this visit only.
                    func batch(_ id: UUID) -> String { String(loaded.goals.first { $0.id == id }?.batchSize ?? 1) }
                    crafts = batch(goalID)
                    extras = Dictionary(uniqueKeysWithValues: include.map { ($0, batch($0)) })
                }
                plan = loaded
            } catch { self.error = String(localized: "Couldn’t open the bag for this planet.") }
        }
        .sheet(item: $edit) { item in
            IngredientCountSheet(name: gameNames.playerName(item.id, fallback: item.name), record: item.record, sample: sample) { quantity, takenAt in
                let updated = try await journal.countIngredient(goalID: item.goalID, itemID: item.id, quantity: quantity,
                                                                in: scope, screenshotTakenAt: takenAt)
                applyCounts(updated)
            }
        }
    }

    struct IngredientRow: Identifiable {
        let id: String
        let name: String
        let goalID: UUID
        let record: BagCrop?
    }

    /// Edit a shared item once, preferring a saved goal that knows its market grade.
    private func ingredients(in plan: PlayGoals, including selected: [PlayGoal]) -> [IngredientRow] {
        var rows: [IngredientRow] = []
        for goal in selected {
            for item in goal.packingItems {
                let market = goal.marketIDs?[item.id]
                let row = IngredientRow(id: item.id, name: item.name, goalID: goal.id,
                                        record: plan.count(for: item, marketID: market))
                if let index = rows.firstIndex(where: { $0.id == item.id }) {
                    if market != nil { rows[index] = row }
                } else { rows.append(row) }
            }
        }
        return rows
    }

    private func reviewScreenshot(_ items: [IngredientRow]) -> some View {
        NavigationLink("Review counts from one screenshot") {
            let rows = items.map { ScreenshotReview.CountRow(id: $0.id, name: $0.name, record: $0.record) }
            ScreenshotReview(sample: sample, target: .packing(rows) { counts, takenAt in
                let changes: [(UUID, String, Int?)] = items.compactMap { item in
                    guard let units = counts[item.id] else { return nil }
                    return (item.goalID, item.id, units)
                }
                let updated = try await journal.countIngredients(changes, in: scope, screenshotTakenAt: takenAt)
                applyCounts(updated)
            })
        }
    }

    private func applyCounts(_ updated: PlayGoals) {
        plan = updated
        countsChanged?(updated)
        showSale = false
        error = nil
    }
}

/// A single bag edit from a packing list or a Neighbor's gift guide.
struct IngredientCountSheet: View {
    let name: String
    let record: BagCrop?
    let sample: Bool
    let save: @MainActor (Int?, Date?) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var quantity: String
    @State private var screenshotTakenAt: Date?
    @State private var saving = false
    @State private var error: String?

    init(name: String, record: BagCrop?, sample: Bool, save: @escaping @MainActor (Int?, Date?) async throws -> Void) {
        self.name = name
        self.record = record
        self.sample = sample
        self.save = save
        _quantity = State(initialValue: record.map { String($0.quantity) } ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                BagCountFields(sample: sample, units: $quantity, screenshotTakenAt: $screenshotTakenAt, error: $error)
                if record != nil {
                    Button("Forget this count", role: .destructive) { change(nil) }
                }
                if let error { Text(error) }
            }
            .disabled(saving)
            .navigationTitle(name)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { if let count = Int(quantity) { change(count) } }
                        .disabled(saving || (Int(quantity) ?? -1) < 0)
                }
            }
        }
        .interactiveDismissDisabled(saving)
    }

    private func change(_ count: Int?) {
        saving = true
        Task { @MainActor in
            defer { saving = false }
            do {
                try await save(count, count == nil ? nil : screenshotTakenAt)
                dismiss()
            } catch PlayGoalJournal.InputError.changedPlan {
                error = String(localized: "This count changed elsewhere. Cancel and check the new count.")
            } catch PlayGoalJournal.InputError.supersededCount {
                error = String(localized: "There’s a newer count or a manual count at this time. Check the image time or use a current manual count.")
            } catch PlayGoalJournal.InputError.missingGradeTable {
                error = String(localized: "Open the recipe or gift online and save it again to refresh its market grade.")
            } catch { self.error = String(localized: "Couldn’t update the count.") }
        }
    }
}

private struct GatheringStopsView: View {
    @Environment(\.gameNames) private var gameNames
    let packing: RecipePacking
    let sample: Bool
    @State private var guide: GatheringGuide?
    @State private var error: String?
    @State private var attempt = 0

    var body: some View {
        GuidePage(.cooking, title: "Gathering stops") {
            if let guide {
                GuideSection(guide.source) {
                    Text(guide.reminder).font(.footnote)
                }
                if let shopping = guide.shopping {
                    Section {
                        ForEach(shopping.lines.indices, id: \.self) { Text(shopping.lines[$0]) }
                    } header: {
                        GuideHeading(shopping.title)
                    } footer: {
                        Text(shopping.reminder)
                    }
                }
                ForEach(guide.stops) { stop in
                    GuideSection(stop.name) {
                        ForEach(stop.options.indices, id: \.self) { Text(stop.options[$0]) }
                    }
                }
                if !guide.otherClues.isEmpty {
                    GuideSection("Other sources and items to check") {
                        ForEach(guide.otherClues.indices, id: \.self) { Text(guide.otherClues[$0]) }
                    }
                }
            } else if let error {
                Text(error)
                Button("Try again") { attempt += 1 }
            } else {
                ProgressView("Looking up ingredients…")
            }
        }
        .task(id: attempt) {
            error = nil
            do { guide = try await RecipeGuide.shared.gathering(for: packing, sample: sample, copy: .player, names: gameNames) }
            catch let failure as CatalogueReader.Failure { error = failure.playerMessage }
            catch { self.error = String(localized: "Couldn’t load gathering stops. Your packing list is still available.") }
        }
    }
}

extension SavedRecipe {
    static func sampleRecipes() throws -> [SavedRecipe] {
        guard let url = Bundle.main.url(forResource: "sample-recipe", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let recipes = try decoder.decode([SavedRecipe].self, from: Data(contentsOf: url))
        guard !recipes.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        return recipes
    }
}

/// Open the sample through the same saved goal and bag that the live recipe screens use.
struct SampleCookingView: View {
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    var includeCrackers = false
    /// Set where the dish is opened from the sample planet's own page. The page then leads on to every other dish.
    var leaveSample: ((SampleLeave) -> Void)?
    @State private var goal: PlayGoal?
    @State private var failed = false

    var body: some View {
        Group {
            if let goal, goal.recipe != nil {
                RecipeBagView(goalID: goal.id, journal: journal, scope: scope, sample: true, leaveSample: leaveSample)
            } else if failed { Text("Couldn’t open the sample recipe.") }
            else { ProgressView("Opening sample recipe…") }
        }
        .task {
            guard goal == nil else { return }
            do {
                let recipes = try SavedRecipe.sampleRecipes()
                guard let loaf = recipes.first else { throw CocoaError(.fileReadCorruptFile) }
                if includeCrackers {
                    for side in recipes.dropFirst() {
                        _ = try await journal.change(.save, title: side.defaultGoalTitle, recipe: side, in: scope)
                    }
                }
                goal = try await journal.change(.save, title: loaf.defaultGoalTitle, recipe: loaf, in: scope)
            } catch { failed = true }
        }
    }
}
