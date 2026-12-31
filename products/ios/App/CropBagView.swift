import PlanetCore
import PhotosUI
import SwiftUI

struct CropBagView: View {
    @Environment(\.gameNames) private var gameNames
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    var seedGap: Int?
    @State private var plan: PlayGoals?
    @State private var shop: HomeShopReading?
    @ObservedObject private var foregroundMarket = ForegroundMarket.shared
    @State private var editor: CropDraft?
    @State private var reserveGoalIDs: Set<UUID> = []
    @State private var error: String?

    var body: some View {
        GuideRoom {
            if let plan, let current = Binding($plan) {
                if let seedGap {
                    GuideSection("Seed shopping") {
                        Text("You need \(seedGap) more Dough for the full order.")
                        if plan.cropBag.isEmpty && plan.harvestCountsWithoutMarketGrade.isEmpty {
                            Text("Count a crop below to check how much of it you’d need to sell.")
                        } else {
                            NavigationLink("Compare surplus for seeds") {
                                BagSaleView(savedPlan: current, journal: journal, scope: scope, shop: $shop,
                                            sample: sample, reserveGoalIDs: $reserveGoalIDs, target: String(seedGap))
                            }
                        }
                    }
                }
                Section {
                    Button("Record a crop count") { editor = CropDraft() }
                    NavigationLink("Count crops from one screenshot") {
                        ScreenshotReview(sample: sample, target: .crops(plan.cropBag, shop) { changes, takenAt in
                            self.plan = try await journal.recordCrops(changes, in: scope, screenshotTakenAt: takenAt)
                        })
                    }
                    let packingGoals = plan.openPackingGoals
                    ForEach(plan.cropBag) { crop in
                        let uses = packingGoals.filter { $0.canUseCrop(crop.itemID) }
                        Button {
                            editor = CropDraft(existing: crop)
                        } label: {
                            VStack(alignment: .leading) {
                                LabeledContent(gameNames.playerStack(crop), value: String(localized: "\(crop.quantity) units", locale: PlayerLanguage.locale))
                                if !uses.isEmpty {
                                    Text("Can use this grade · \(uses.map(gameNames.goal).formatted(.list(type: .and).locale(PlayerLanguage.locale)))")
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                                if plan.needsRecount(crop) {
                                    Text("Counted before a recipe or gift was finished. Tap to check the quantity.").font(.footnote)
                                }
                                Text("\(crop.sourceLabel(copy: .player)) · \(crop.observedAt.formatted())").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityIdentifier("bag-crop-\(crop.itemID)")
                        .swipeActions(allowsFullSwipe: false) { forgetIconAction(crop) }
                        if scope.role != nil, let first = uses.first {
                            let label = uses.count == 1 ? String(localized: "Check \(gameNames.playerStack(crop)) for \(gameNames.goal(first))", locale: PlayerLanguage.locale)
                                : String(localized: "Check \(gameNames.playerStack(crop)) for \(uses.count) goals", locale: PlayerLanguage.locale)
                            NavigationLink(label) {
                                RecipeBagView(goalID: first.id, journal: journal, scope: scope, sample: sample,
                                              countsChanged: { self.plan = $0 }, include: uses.dropFirst().map(\.id),
                                              expectedTargets: PlayGoal.packingTargets(for: uses))
                            }
                            .accessibilityIdentifier("bag-uses-\(crop.itemID)")
                        }
                    }
                } header: { GuideHeading("Counts you reported") } footer: {
                    if let role = scope.role { Text("Planet \(role.uid) · \(role.serverTitle)") }
                }
                let ingredients = plan.recordedIngredients
                if !ingredients.isEmpty {
                    GuideSection("Ingredients and gifts") {
                        ForEach(ingredients) { stack in
                            if !sample && RecipeGuide.isGatheringItemID(stack.itemID) {
                                NavigationLink {
                                    ItemUsesView(stack: stack, isCrop: false, journal: journal, scope: scope)
                                } label: { ingredientRow(stack, in: plan) }
                                .swipeActions(allowsFullSwipe: false) { forgetIconAction(stack) }
                            } else {
                                ingredientRow(stack, in: plan)
                                    .swipeActions(allowsFullSwipe: false) { forgetIconAction(stack) }
                            }
                        }
                    }
                }
                if !plan.namedStacks.isEmpty {
                    GuideSection("Items you named") {
                        ForEach(plan.namedStacks) { stack in
                            VStack(alignment: .leading) {
                                LabeledContent(gameNames.playerStack(stack), value: "\(stack.quantity)")
                                Text("\(stack.sourceLabel(copy: .player)) · \(stack.observedAt.formatted())").font(.caption)
                            }.swipeActions {
                                Button("Forget", role: .destructive) {
                                    Task {
                                        do { self.plan = try await journal.forgetNamedStack(stack, in: scope) }
                                        catch { self.error = String(localized: "Couldn’t remove this count. Reopen the bag to check it.") }
                                    }
                                }
                                forgetIconAction(stack)
                            }
                        }
                    }
                }
                if seedGap == nil && (!plan.cropBag.isEmpty || !plan.harvestCountsWithoutMarketGrade.isEmpty) {
                    NavigationLink("Compare bag at home shop") {
                        BagSaleView(savedPlan: current, journal: journal, scope: scope, shop: $shop,
                                    sample: sample, reserveGoalIDs: $reserveGoalIDs)
                    }
                }
            } else if error == nil { ProgressView("Opening crop bag…") }
            if let error { Text(error) }
        }
        .navigationTitle("Crop bag")
        .toolbar {
            if !sample {
                ScreenshotButton(scope: scope, changed: {
                    Task {
                        do { plan = try await journal.read(scope) }
                        catch { self.error = String(localized: "Couldn’t reload this bag.") }
                    }
                })
            }
        }
        .task {
            let savedPlan: PlayGoals
            do { savedPlan = try await journal.read(scope) }
            catch { self.error = String(localized: "Couldn’t open this planet’s crop counts."); return }
            plan = savedPlan
            do {
                let display = try await HomeShopReading.forJournal(sample: sample)
                if shop == nil || (display?.observedAt ?? .distantPast) >= (shop?.observedAt ?? .distantPast) { shop = display }
            } catch { self.error = String(localized: "Couldn’t read the home shop. You can still record a crop by item ID.") }
        }
        .onChange(of: foregroundMarket.saved) { display in
            guard !sample, let display, display.observedAt > (shop?.observedAt ?? .distantPast) else { return }
            shop = display
        }
        .sheet(item: $editor) { [shop] draft in
            CropEditor(draft: draft, shop: shop, sample: sample, journal: journal, scope: scope) { value, forget in
                if forget { plan = try await journal.forgetCrop(itemID: value.itemID, in: scope) }
                else {
                    guard let count = Int(value.units) else { throw PlayGoalJournal.InputError.invalidBagCount }
                    plan = try await journal.recordCrop(itemID: value.itemID, name: value.name, quantity: count,
                                                        in: scope, screenshotTakenAt: value.screenshotTakenAt)
                }
            }
        }
    }

    private func ingredientRow(_ stack: BagCrop, in plan: PlayGoals) -> some View {
        VStack(alignment: .leading) {
            LabeledContent(gameNames.playerStack(stack), value: String(localized: "\(stack.quantity) units", locale: PlayerLanguage.locale))
            if plan.needsRecount(stack, ingredientID: stack.itemID) {
                Text("Counted before a recipe or gift was finished. Check how much is left.").font(.footnote)
            }
            Text("\(stack.sourceLabel(copy: .player)) · \(stack.observedAt.formatted())")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func forgetIconAction(_ stack: BagCrop) -> some View {
        if stack.iconSample != nil {
            Button("Forget icon") {
                Task {
                    do { self.plan = try await journal.forgetBackpackIcon(stack, in: scope) }
                    catch { self.error = String(localized: "Couldn’t remove the icon match. Reopen the bag to check the latest count.") }
                }
            }
        }
    }
}

/// Public links for a confirmed bag item. Neither the count nor the selected planet leaves the phone.
private struct ItemUsesView: View {
    @Environment(\.gameNames) private var gameNames
    let stack: BagCrop
    let isCrop: Bool
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    @State private var report: CatalogueReader.ItemUses?
    @State private var failure: String?
    @State private var attempt = 0
    @State private var shown: [Int: Int] = [:]

    var body: some View {
        GuideRoom {
            Section {
                LabeledContent("Last count", value: "\(stack.quantity)")
                    .accessibilityIdentifier("item-uses-last-count")
                Text(stack.observedAt.formatted()).font(.caption).foregroundStyle(.secondary)
            }
            if let report {
                if report.groups.allSatisfy({ $0.entities.isEmpty }) {
                    Text("No uses found in the catalogue. Other uses may exist.")
                }
                ForEach(Array(report.groups.enumerated()), id: \.offset) { index, group in
                    if !group.entities.isEmpty {
                        GuideSection(relationTitle(group.relation)) {
                            let count = shown[index, default: 12]
                            ForEach(Array(group.entities.prefix(count).enumerated()), id: \.offset) { _, entry in
                                destination(entry, labelOnly: group.relation == "cooksInto" && report.cookingLabels.contains(entry.id))
                            }
                            if group.entities.count > count {
                                Button("Show more (\(group.entities.count - count))") { shown[index] = count + 12 }
                            }
                        }
                    }
                }
                if !report.unavailable.isEmpty || failure != nil {
                    Section {
                        ForEach(Array(report.unavailable.enumerated()), id: \.offset) { _, warning in Text(warning) }
                        if let failure { Text(failure) }
                        Button("Try again") { attempt += 1 }
                    }
                }
                Section {
                    Link("Miracle Parade", destination: URL(string: "https://miracleparade.com")!)
                } footer: { Text("These are public catalogue links. Check the game for unlocks, gift availability and exact ingredient grades.") }
            } else if let failure {
                Text(failure)
                Button("Try again") { attempt += 1 }
            } else { ProgressView("Looking up uses…") }
        }
        .navigationTitle(gameNames.playerStack(stack))
        .task(id: attempt) {
            failure = nil
            do {
                let id: String
                if !isCrop { id = stack.itemID }
                else if let linked = stack.catalogueItemID { id = linked }
                else {
                    let matches = try await CatalogueReader.shared.cropGrades(language: gameNames.code).filter { $0.itemID == stack.itemID }
                    guard matches.count == 1, let grade = matches.first else {
                        if !Task.isCancelled { failure = String(localized: "This crop grade has no unique catalogue match. Check the grade in game.") }
                        return
                    }
                    id = grade.id
                }
                let result = try await CatalogueReader.shared.itemUses(id)
                try Task.checkCancellation()
                report = result
            } catch {
                if !Task.isCancelled { failure = PlayerError.message(error, fallback: "Couldn’t read these bag details. Try opening them again.") }
            }
        }
    }

    @ViewBuilder private func destination(_ entry: CatalogueReader.ItemUses.Entry, labelOnly: Bool) -> some View {
        let label = VStack(alignment: .leading, spacing: 4) {
            Text(gameNames.name(entry.id, fallback: entry.title))
            if labelOnly { Text("Ingredient label only · check grade").font(.caption).foregroundStyle(.secondary) }
        }
        if let slug = entry.slug, entry.id.hasPrefix("recipe.") {
            NavigationLink {
                CatalogueRecipeView(recipeID: entry.id, slug: slug, journal: journal, scope: scope)
            } label: { label }
        } else if let slug = entry.slug, entry.id.hasPrefix("neighbor.") {
            NavigationLink {
                ItemUseNeighborView(id: entry.id, slug: slug, journal: journal, scope: scope)
            } label: { label }
        } else { label }
    }

    private func relationTitle(_ relation: String) -> String {
        switch relation {
        case "lovedBy": String(localized: "Loved by")
        case "likedBy": String(localized: "Liked by")
        case "usedIn": String(localized: "Crafting and other uses")
        case "cooksInto": String(localized: "Cooking ideas")
        default: relation
        }
    }
}

private struct ItemUseNeighborView: View {
    @Environment(\.gameNames) private var gameNames
    let id: String
    let slug: String
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    @State private var visit: NeighborGuide.Visit?
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        Group {
            if let visit {
                NeighborGiftView(neighbor: visit.neighbor, journal: journal, scope: scope, sample: false, initialVisit: visit)
            } else if let failure {
                VStack(spacing: 12) {
                    Text(failure)
                    Button("Try again") { attempt += 1 }
                }
            } else { ProgressView("Opening gift guide…") }
        }
        .task(id: [String(attempt), gameNames.code]) {
            failure = nil
            do {
                let result = try await NeighborGuide.shared.visit(slug, language: gameNames.code)
                guard result.neighbor.id == id else { throw CatalogueReader.Failure.missing }
                try Task.checkCancellation()
                visit = result
            } catch {
                if !Task.isCancelled { failure = PlayerError.message(error, fallback: "Couldn’t read these bag details. Try opening them again.") }
            }
        }
    }
}

private struct CropDraft: Identifiable {
    let id = UUID()
    let existing: BagCrop?
    var itemID: String
    var name: String
    var units: String
    var screenshotTakenAt: Date?
    init(existing: BagCrop? = nil) {
        self.existing = existing
        itemID = existing?.itemID ?? ""
        name = existing?.name ?? ""
        units = existing.map { String($0.quantity) } ?? ""
    }
}

private struct CropEditor: View {
    @Environment(\.gameNames) private var gameNames
    @State var draft: CropDraft
    let shop: HomeShopReading?
    let sample: Bool
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let save: (CropDraft, Bool) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var saving = false
    @State private var error: String?
    @State private var forgetting = false
    @State private var choosingShopGrade = false

    private var shopGrades: [HomeShopReading.Bid] {
        guard let shop else { return [] }
        return (shop.bids + shop.boardOnlyCrops).filter { $0.itemID?.isEmpty == false }
    }

    var body: some View {
        NavigationStack {
            Form {
                if draft.existing == nil {
                    NavigationLink("Find a crop by name") {
                        CropGradePicker { grade in
                            draft.itemID = grade.itemID
                            draft.name = grade.name
                        }
                    }
                    if !shopGrades.isEmpty {
                        Button("Choose from shop") { choosingShopGrade = true }
                    }
                    TextField("Market item ID", text: $draft.itemID)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                TextField("Crop name (optional)", text: $draft.name)
                BagCountFields(sample: sample, units: $draft.units, screenshotTakenAt: $draft.screenshotTakenAt, error: $error)
                if let existing = draft.existing {
                    Text("Last counted \(existing.observedAt.formatted())").font(.footnote)
                    if !sample {
                        NavigationLink("What can I use this for?") {
                            ItemUsesView(stack: existing, isCrop: true, journal: journal, scope: scope)
                        }
                    }
                    Button("Forget this count", role: .destructive) { forgetting = true }
                }
                if let error { Text(error) }
            }
            .disabled(saving)
            .navigationDestination(isPresented: $choosingShopGrade) {
                List(Array(shopGrades.enumerated()), id: \.offset) { _, bid in
                    Button(gameNames.playerBid(bid)) {
                        draft.itemID = bid.itemID ?? ""
                        draft.name = bid.name ?? ""
                        choosingShopGrade = false
                    }
                    .accessibilityIdentifier("shop-grade-\(bid.itemID ?? "")")
                }
                .navigationTitle("Shop grades")
            }
            .navigationTitle("Record crop")
            .barStays()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { commit(false) }.disabled(saving || draft.itemID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (Int(draft.units) ?? -1) < 0)
                }
            }
            .confirmationDialog("Forget this crop count?", isPresented: $forgetting) {
                Button("Forget count", role: .destructive) { commit(true) }
            }
        }
    }

    private func commit(_ forget: Bool) {
        saving = true
        Task {
            defer { saving = false }
            do { try await save(draft, forget); dismiss() }
            catch PlayGoalJournal.InputError.supersededCount {
                error = String(localized: "This crop already has a count from that time or later. Check the screenshot time or record a current count.")
            } catch { self.error = String(localized: "Couldn’t save the change. Your previous count is still available.") }
        }
    }
}

/// The editor retains only the proposed quantity and time until the player saves.
struct BagCountFields: View {
    let sample: Bool
    @Binding var units: String
    @Binding var screenshotTakenAt: Date?
    @Binding var error: String?

    var body: some View {
        TextField("Units counted", text: $units).keyboardType(.numberPad)
        NavigationLink("Read a bag screenshot") {
            ScreenshotReview(sample: sample, target: .count { quantity, takenAt in
                units = String(quantity)
                screenshotTakenAt = takenAt
                error = nil
            })
        }
        if let takenAt = screenshotTakenAt {
            Text("From your screenshot taken \(takenAt.formatted())").font(.footnote)
            Button("Use a current manual count") { screenshotTakenAt = nil; units = ""; error = nil }
        }
    }
}

/// Keep the photo and recognized text here. Only reviewed values leave this screen.
struct ScreenshotReview: View {
    @Environment(\.gameNames) private var gameNames
    struct CountRow: Identifiable {
        let id: String
        let name: String
        let record: BagCrop?
    }

    enum Target {
        case count((Int, Date) -> Void)
        case name(Binding<String>)
        case names(([String]) -> Void)
        case packing([CountRow], @MainActor ([String: Int], Date) async throws -> Void)
        case crops([BagCrop], HomeShopReading?, @MainActor ([(String, String?, Int)], Date) async throws -> Void)

        var title: String {
            switch self {
            case .count: String(localized: "Bag screenshot")
            case .name, .names: String(localized: "Collection screenshot")
            case .packing: String(localized: "Packing screenshot")
            case .crops: String(localized: "Crop screenshot")
            }
        }

        var pickerTitle: String {
            switch self {
            case .count: String(localized: "Choose a bag screenshot")
            case .name, .names: String(localized: "Choose a collection screenshot")
            case .packing: String(localized: "Choose a packing screenshot")
            case .crops: String(localized: "Choose a crop screenshot")
            }
        }
    }

    let sample: Bool
    let target: Target
    @Environment(\.dismiss) private var dismiss
    var original: Data? = nil
    var originalTime: Date? = nil
    var backInBook: (() -> Void)? = nil
    private enum Input: Equatable { case photo(PhotosPickerItem), sample, original }
    @State private var input: Input?
    @State private var preview: UIImage?
    @State private var text: ScreenshotText?
    @State private var selectedNames: Set<String> = []
    @State private var reading = false
    @State private var saving = false
    @State private var amounts: [String: String] = [:]
    @State private var grades: [CountRow] = []
    @State private var pickingGrade = false
    @State private var saveError: String?
    @State private var units = ""
    @State private var takenAt = Date.now
    @State private var error: String?

    var body: some View {
        if let backInBook {
            VStack(spacing: 0) {
                ScreenshotBookHeader(title: target.title, identifier: "back-to-screenshot-review",
                                     actionTitle: String(localized: "Back"), closeDisabled: saving, close: backInBook)
                fields.scrollContentBackground(.hidden)
            }
        } else {
            fields.navigationTitle(target.title)
        }
    }

    private var fields: some View {
        GuideRoom(plain: backInBook == nil) {
            if original == nil {
                PhotosPicker(selection: Binding<PhotosPickerItem?>(get: {
                    if case .photo(let item) = input { return item }
                    return nil
                }, set: { item in if let item { input = .photo(item) } }), matching: .images) {
                    Text(preview == nil ? target.pickerTitle : String(localized: "Choose another screenshot"))
                }
            }
            if sample, preview == nil, !reading {
                Button("Try the sample bag screenshot") { input = .sample }
            }
            if reading { ProgressView("Reading text on this device…") }
            if let error { Text(error) }
            if let preview, !reading {
                Image(uiImage: preview).resizable().scaledToFit().accessibilityLabel("Your selected screenshot")
                switch target {
                case .name(let name):
                    let names = text?.names ?? []
                    Section {
                        ForEach(names, id: \.self) { title in
                            Button(title) {
                                name.wrappedValue = title
                                dismiss()
                            }
                        }
                    } header: { GuideHeading("Select a line for the entry name") } footer: {
                        Text("Check the name, category and status on the next screen. Only the entry you save goes into your notes.")
                    }
                case .names(let choose):
                    let names = text?.names ?? []
                    Section {
                        ForEach(names, id: \.self) { name in
                            Toggle(name, isOn: Binding(get: { selectedNames.contains(name) }, set: { selected in
                                if selected { selectedNames.insert(name) } else { selectedNames.remove(name) }
                            }))
                        }
                        Button("Review selected names (\(selectedNames.count))") {
                            choose(names.filter { selectedNames.contains($0) })
                            dismiss()
                        }.disabled(selectedNames.isEmpty)
                    } header: { GuideHeading("Which lines are entry names?") } footer: {
                        Text("Select names from one category. You can correct them before saving.")
                    }
                case .count(let choose):
                    countFields(text?.counts ?? [], choose: choose)
                case .packing(let items, let save):
                    packingFields(items, save: save)
                case .crops(_, _, let save):
                    Section {
                        Button("Add a crop grade") { pickingGrade = true }
                    } footer: {
                        Text("Choose the exact market grade for each visible stack. A name alone can match several grades.")
                    }
                    if !grades.isEmpty {
                        packingFields(grades) { counts, time in
                            let changes: [(String, String?, Int)] = grades.compactMap { grade in
                                guard let units = counts[grade.id] else { return nil }
                                let name = grade.record == nil && grade.name != grade.id ? grade.name : nil
                                return (grade.id, name, units)
                            }
                            try await save(changes, time)
                        }
                    }
                }
            }
        }
        .disabled(saving)
        .scrollDismissesKeyboard(.interactively)
        // The form outlives its visible rows as the image and reviewed stacks change the layout.
        .sheet(isPresented: $pickingGrade) {
            if case .crops(let bag, let shop, _) = target {
                ScreenshotGradePicker(bag: bag, shop: shop, selected: Set(grades.map(\.id))) { row in
                    grades.append(row)
                    pickingGrade = false
                }
            }
        }
        .task(id: input) {
            if let input { await read(input) }
            else if original != nil { await read(.original) }
        }
    }

    @ViewBuilder private func packingFields(_ items: [CountRow],
        save: @escaping @MainActor ([String: Int], Date) async throws -> Void) -> some View {
        let candidates = text?.counts ?? []
        Section {
            DatePicker("Screenshot taken", selection: $takenAt, in: ...Date.now)
        } footer: {
            Text("Check the capture time. Enter only the stacks you see. Leave a field blank to keep its saved count.")
        }
        ForEach(items) { item in
            let name = item.record.map(gameNames.playerStack) ?? gameNames.playerName(item.id, fallback: item.name)
            Section {
                if let record = item.record {
                    Text("Saved \(record.quantity) · \(record.observedAt.formatted())").font(.footnote)
                }
                TextField("Units of \(name)", text: Binding(get: { amounts[item.id] ?? "" },
                                                                set: { amounts[item.id] = $0 }))
                    .keyboardType(.numberPad)
                if !candidates.isEmpty {
                    Menu("Choose a line for \(name)") {
                        ForEach(Array(candidates.enumerated()), id: \.offset) { _, candidate in
                            Button(candidate.line) { amounts[item.id] = String(candidate.quantity) }
                                .accessibilityIdentifier("packing-quantity-\(candidate.quantity)")
                        }
                    }
                }
                if case .crops = target {
                    Button("Remove from review") {
                        amounts[item.id] = nil
                        grades.removeAll { $0.id == item.id }
                        saveError = nil
                    }
                }
            } header: { GuideHeading(name) }
        }
        let filled = amounts.filter { !$0.value.isEmpty }
        let counts = filled.compactMapValues { Int($0) }
        let valid = counts.count == filled.count && counts.values.allSatisfy { $0 >= 0 }
        Section {
            if let saveError { Text(saveError) }
            if !valid { Text("Use whole numbers of zero or more.") }
            Button("Save counts (\(filled.count))") {
                saveError = nil
                saving = true
                Task {
                    defer { saving = false }
                    do {
                        try await save(counts, takenAt)
                        if let backInBook { backInBook() } else { dismiss() }
                    } catch PlayGoalJournal.InputError.supersededCount {
                        saveError = String(localized: "Nothing saved. A saved count is newer or was entered manually at this time. Check the time or clear that row.")
                    } catch PlayGoalJournal.InputError.missingGradeTable {
                        saveError = String(localized: "Nothing saved. Reopen the recipe or gift online and save it again to refresh the market grade.")
                    } catch { saveError = String(localized: "Couldn’t save these counts. Check the items and try again.") }
                }
            }.disabled(!valid || filled.isEmpty)
        } footer: { Text("Only the counts and time go into your bag. The image stays out of the journal.") }
    }

    @ViewBuilder private func countFields(_ candidates: [ScreenshotCount], choose: @escaping (Int, Date) -> Void) -> some View {
        if !candidates.isEmpty {
            GuideSection("Select the count beside your item") {
                ForEach(Array(candidates.enumerated()), id: \.offset) { _, candidate in
                    Button(candidate.line) { units = String(candidate.quantity) }
                        .accessibilityIdentifier("screenshot-quantity-\(candidate.quantity)")
                }
            }
        }
        Section {
            TextField("Units visible in screenshot", text: $units).keyboardType(.numberPad)
            DatePicker("Screenshot taken", selection: $takenAt, in: ...Date.now)
            Button("Use this count") {
                guard let quantity = Int(units), quantity >= 0 else { return }
                choose(quantity, takenAt)
                dismiss()
            }.disabled((Int(units) ?? -1) < 0)
        } header: { GuideHeading("Check the quantity and capture time") } footer: {
            Text("Save the item on the next screen. Only the confirmed count and time enter your bag.")
        }
    }

    @MainActor private func read(_ input: Input) async {
        preview = nil
        selectedNames.removeAll()
        units = ""
        amounts = [:]
        grades = []
        saveError = nil
        takenAt = .now
        text = nil
        error = nil
        reading = true
        defer { if !Task.isCancelled { reading = false } }
        do {
            let bytes: Data?
            switch input {
            case .original:
                bytes = original
                takenAt = originalTime ?? .now
            case .photo(let item): bytes = try await item.loadTransferable(type: Data.self)
            case .sample:
                bytes = try Bundle.main.url(forResource: "sample-crop-bag", withExtension: "png").map { try Data(contentsOf: $0) }
            }
            guard let data = bytes, let image = UIImage(data: data) else { throw CocoaError(.fileReadCorruptFile) }
            try Task.checkCancellation()
            preview = image
            let result = try await ScreenshotText.read(data)
            try Task.checkCancellation()
            text = result
            switch target {
            case .name, .names:
                if result.names.isEmpty { error = String(localized: "No readable names found. Try a closer screenshot or type the names manually.") }
            case .count where result.counts.isEmpty: error = String(localized: "No clear stack count found. You can enter a number you can read in the image.")
            default: break
            }
        } catch {
            guard !Task.isCancelled else { return }
            self.error = preview == nil ? String(localized: "Couldn’t open this image. Choose a screenshot available on this device.")
                : String(localized: "Couldn’t recognize the text. You can still enter what you see manually.")
        }
    }
}

/// The grade comes from the player, never from a number or a name in the image.
private struct ScreenshotGradePicker: View {
    @Environment(\.gameNames) private var gameNames
    let bag: [BagCrop]
    let shop: HomeShopReading?
    let selected: Set<String>
    let choose: (ScreenshotReview.CountRow) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var marketID = ""

    private var rows: [ScreenshotReview.CountRow] {
        var known = bag.map { ScreenshotReview.CountRow(id: $0.itemID, name: $0.label, record: $0) }
        var seen = Set(known.map(\.id))
        if let shop {
            for bid in shop.bids + shop.boardOnlyCrops {
                guard let id = bid.itemID, !id.isEmpty, seen.insert(id).inserted else { continue }
                known.append(.init(id: id, name: bid.label, record: nil))
            }
        }
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return known.filter { term.isEmpty || GameNames.finds(term, in: [$0.name]) || $0.id == term || gameNames.matchesMarket($0.id, query: term) }
    }

    var body: some View {
        NavigationStack {
            List {
                NavigationLink("Find a crop by name") {
                    CropGradePicker(excluding: selected) { grade in
                        choose(.init(id: grade.itemID, name: grade.name, record: bag.first { $0.itemID == grade.itemID }))
                    }
                }
                DisclosureGroup("Enter a market ID") {
                    TextField("Market item ID", text: $marketID)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    let id = marketID.trimmingCharacters(in: .whitespacesAndNewlines)
                    Button("Add this grade") {
                        let record = bag.first { $0.itemID == id }
                        choose(.init(id: id, name: record?.label ?? id, record: record))
                    }.disabled(id.isEmpty || selected.contains(id))
                }
                Section("Your bag and shop") {
                    ForEach(rows) { row in
                        Button(gameNames.playerMarket(row.id, fallback: row.name)) { choose(row) }
                            .accessibilityIdentifier("review-grade-\(row.id)")
                            .disabled(selected.contains(row.id))
                    }
                }
            }
            .searchable(text: $query, prompt: Text("Crop name"))
            .navigationTitle("Add a crop grade")
            .barStays()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

/// Pick individual goals outside the group already included in a bag comparison.
struct ExtraPackingGoals: View {
    @Environment(\.gameNames) private var gameNames
    let goals: [PlayGoal]
    @Binding var selection: Set<UUID>
    let explanation: String

    var body: some View {
        DisclosureGroup("Keep ingredients or gifts for later") {
            ForEach(goals) { goal in
                Toggle(gameNames.goal(goal), isOn: Binding(
                    get: { selection.contains(goal.id) },
                    set: { keep in
                        if keep { selection.insert(goal.id) }
                        else { selection.remove(goal.id) }
                    }))
            }
            Text(explanation).font(.footnote).foregroundStyle(.secondary)
        }
    }
}

struct BagSaleView: View {
    @Environment(\.gameNames) private var gameNames
    @Binding var savedPlan: PlayGoals
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    @Binding var shop: HomeShopReading?
    let sample: Bool
    var estimates: [UUID: Int] = [:]
    var availableMinutes: Int?
    var skipped: Set<UUID> = []
    var firstGoalID: UUID?
    @State private var reserves: [String: String] = [:]
    @State private var reserveVisit = true
    @Binding var reserveGoalIDs: Set<UUID>
    @State var target = ""
    @State private var travel = SaleTravel()
    @FocusState private var editing: HarvestField?
    @State private var recount: BagCrop?
    @State private var quantity = ""
    @State private var saving = false
    @State private var failed = false
    @State private var readingShop = false
    @State private var marketGrades: [CropGrade] = []

    var body: some View {
        let plan = savedPlan.forVisit(estimates: estimates).forSale(using: marketGrades)
        let visit = plan.agenda(availableMinutes: availableMinutes, skipping: skipped, firstGoalID: firstGoalID)
        let packed = reserveVisit ? Set(visit.selected.map(\.id)) : []
        let otherGoals = plan.openPackingGoals.filter { !packed.contains($0.id) }
        GuideRoom {
            if let minutes = availableMinutes ?? plan.minutes {
                LabeledContent("Visit budget", value: String(localized: "\(minutes) min", locale: PlayerLanguage.locale))
            }
            ForEach(visit.skipped.filter { !$0.packingItems.isEmpty }) { goal in
                Text("Skipped this visit · \(gameNames.goal(goal))").font(.footnote)
            }
            if !visit.recipeOrders.isEmpty || !visit.giftGoals.isEmpty {
                Section {
                    Toggle("Pack for this visit", isOn: $reserveVisit)
                } footer: {
                    Text("Set aside each recipe’s saved batch and one item for each gift in Next up. Units to keep are minimum totals, including anything packed.")
                }
            }
            if !otherGoals.isEmpty {
                Section {
                    ExtraPackingGoals(goals: otherGoals, selection: $reserveGoalIDs,
                                      explanation: String(localized: "Pack once for each selected goal before pricing. This won’t change your schedule or counts."))
                }
            }
            Section {
                ForEach(plan.cropBag) { crop in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(gameNames.playerStack(crop))
                            Text("\(crop.quantity) counted").font(.caption)
                            if plan.needsRecount(crop) {
                                Text("Counted before a recipe or gift was finished.").font(.footnote)
                            }
                            Button("Recount") {
                                editing = nil
                                quantity = ""
                                recount = crop
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Recount \(gameNames.playerStack(crop))")
                            .disabled(saving)
                        }
                        TextField("0", text: Binding(get: { reserves[crop.itemID] ?? "" }, set: { reserves[crop.itemID] = $0 }))
                            .multilineTextAlignment(.trailing).keyboardType(.numberPad)
                            .focused($editing, equals: .crop(crop.itemID))
                            .accessibilityLabel("Keep \(gameNames.playerStack(crop))")
                    }
                }
            } header: { GuideHeading("Units to keep") } footer: {
                Text("Use this device’s home shop prices for the selected bag. Starmigo supplies no planet ID for the shop.")
            }
            HarvestTarget(target: $target, editing: $editing)
            GuideSection(sample ? String(localized: "Sample sale at the reading time") : String(localized: "Sale estimate")) {
                if !sample {
                    Button("Read current Starmigo prices") {
                        editing = nil
                        readingShop = true
                    }
                    .accessibilityHint("Updates prices for this estimate after you save the shop display.")
                }
                let keep = reserves.filter { !$0.value.isEmpty }.mapValues { Int($0) ?? -1 }
                let dates = [Date.now] + (shop?.priceChanges() ?? [])
                TimelineView(.explicit(dates.sorted())) { context in
                    let at = sample ? (shop?.board?.observedAt ?? shop?.observedAt ?? context.date) : context.date
                    if !target.isEmpty && (Int(target) ?? 0) <= 0 {
                        Text("Enter a positive whole Dough target.")
                    } else {
                        MarketAdviceView(advice: plan.bagSaleAdvice(using: shop, keep: keep, reserveVisit: reserveVisit,
                                                                    availableMinutes: availableMinutes, skipping: skipped,
                                                                    firstGoalID: firstGoalID, reserveGoalIDs: reserveGoalIDs,
                                                                    at: at, targetDough: Int(target), travel: travel, names: gameNames, language: .player),
                                         travel: $travel)
                    }
                }
            }
        }
        .navigationTitle("Bag surplus")
        .barStays()
        .task(id: gameNames.code) {
            guard !savedPlan.harvestCountsWithoutMarketGrade.isEmpty,
                  let grades = try? await CatalogueReader.shared.cropGrades(language: gameNames.code), !Task.isCancelled else { return }
            marketGrades = grades
        }
        .sheet(isPresented: $readingShop) {
            StarmigoShopSheet(previous: shop) { display in
                shop = try await HomeShopJournal.appDisplay.save(display)
            }
        }
        .alert("Update crop count", isPresented: Binding(get: { recount != nil }, set: {
            if !$0 { recount = nil }
        }), presenting: recount) { crop in
            TextField("Units now", text: $quantity).keyboardType(.numberPad)
            Button("Save count") {
                guard let units = Int(quantity), units >= 0 else { return }
                saving = true
                Task {
                    defer { saving = false }
                    do {
                        savedPlan = try await journal.recordCrop(itemID: crop.itemID, name: nil, quantity: units, in: scope)
                    } catch { failed = true }
                }
            }
            .disabled((Int(quantity) ?? -1) < 0)
            Button("Cancel", role: .cancel) {}
        } message: { crop in
            Text("\(gameNames.playerStack(crop)) · Last count: \(crop.quantity). Enter the total you see now, including any units to keep.")
        }
        .alert("Couldn’t save the count", isPresented: $failed) {
            Button("OK") {}
        } message: { Text("Check the bag and try again. This estimate still uses the previous count.") }
        .toolbar { ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Done") { editing = nil } } }
    }
}
