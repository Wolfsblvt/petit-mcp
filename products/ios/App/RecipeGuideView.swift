import PlanetCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct RecipeGuideView: View {
    @Environment(\.gameNames) private var gameNames
    var journal: PlayGoalJournal = .device
    var scope: PlayGoalScope = .personal
    var sample = false
    var replacing: UUID?
    /// A dish to look up at once, when the player comes from an answer about it.
    var openingOn: String?
    var choose: ((SavedRecipe) -> Void)?
    @State private var examples: [SavedRecipe] = []
    @FocusState private var typing: Bool
    @State private var draft = ""
    @State private var searchID: UUID?
    @State private var query = ""
    @State private var recipes: [RecipeGuide.Recipe] = []
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        let title: LocalizedStringKey = choose == nil ? "Recipe guide" : "Choose a recipe"
        GuidePage(.cooking, title: title) {
            if sample, let choose {
                Section {
                    ForEach(examples, id: \.slug) { recipe in
                        Button(recipe.title) { choose(recipe) }
                    }
                } header: {
                    GuideHeading("Sample recipes")
                }
                .task {
                    do { examples = try SavedRecipe.sampleRecipes() }
                    catch { message = String(localized: "Couldn’t open the sample recipes.") }
                }
            } else if sample {
                Section {
                    NavigationLink("Try a sample cooking goal") { SampleCookingView(journal: journal, scope: scope) }
                    NavigationLink("Try two recipes together") {
                        SampleCookingView(journal: journal, scope: scope, includeCrackers: true)
                    }
                } footer: { Text("Use the sample planet’s bag offline. The second example adds goals for a loaf and crackers that share the same Wheat.") }
            }
            // The search answers the page's question, so it leads. The other cooking pages follow the results.
            Section {
                TextField("Recipe name", text: $draft).focused($typing).submitLabel(.search).onSubmit(search)
                Button("Search recipes", action: search)
                    .buttonStyle(GuideMainButtonStyle())
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } footer: {
                // At large text sizes the hint would push the answer off the screen.
                if recipes.isEmpty && message == nil && !busy { Text("Search by game name or English name in the Miracle Parade catalogue.") }
            }
            if busy { ProgressView("Looking up recipes…") }
            if let message { Text(message).foregroundStyle(.secondary) }
            if !recipes.isEmpty {
                Section {
                    ForEach(recipes) { recipe in
                        NavigationLink {
                            RecipeDetailView(summary: recipe, journal: journal, scope: scope, sample: sample,
                                             replacing: replacing, choose: choose)
                        } label: {
                            VStack(alignment: .leading) {
                                Text(gameNames.playerName(recipe.id, fallback: recipe.title))
                                if let ingredients = recipe.ingredients { Text(ingredients).font(.footnote).foregroundStyle(.secondary) }
                            }
                            .accessibilityElement(children: .combine)
                        }
                        .accessibilityIdentifier("recipe-search-result-\(recipe.id)")
                    }
                } header: {
                    GuideHeading("Recipes matching “\(query)”")
                }
            }
            if choose == nil {
                Section {
                    NavigationLink {
                        TravelingRecipeView(scope: sample ? nil : scope)
                    } label: { GuideLinkLabel("Pass the Bowl", symbol: "paperplane") }
                    if scope.role != nil {
                        NavigationLink {
                            DishDiscoveryView(journal: journal, scope: scope, sample: sample)
                        } label: { GuideLinkLabel("Discover a dish", symbol: "sparkles") }
                        NavigationLink {
                            PantryView(journal: journal, scope: scope, sample: sample)
                        } label: { GuideLinkLabel("What can I make?", symbol: "basket") }
                        if !sample {
                            NavigationLink {
                                CraftSaleView(journal: journal, scope: scope)
                            } label: { GuideLinkLabel("Crafts worth selling", symbol: "tag") }
                            NavigationLink {
                                CookingPlanView(journal: journal, scope: scope, mode: .progress)
                            } label: { GuideLinkLabel("Plan Chef progress", symbol: "chart.line.uptrend.xyaxis") }
                            NavigationLink {
                                CookingPlanView(journal: journal, scope: scope, mode: .quest)
                            } label: { GuideLinkLabel("Identify a quest dish", symbol: "questionmark.circle") }
                        }
                    }
                }
            }
        }
        .onAppear {
            guard let openingOn, searchID == nil else { return }
            draft = openingOn
            search()
        }
        .task(id: searchID) {
            guard searchID != nil else { return }
            do {
                let result = try await RecipeGuide.shared.search(query, language: gameNames.code)
                try Task.checkCancellation()
                recipes = result
                if result.isEmpty { message = String(localized: "No matching recipes. Try another name.") }
            } catch {
                guard !Task.isCancelled else { return }
                message = PlayerError.message(error, fallback: "Couldn’t search for recipes. Try again when you’re online.")
            }
            busy = false
        }
    }

    private func search() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        typing = false
        query = text
        recipes = []
        message = nil
        busy = true
        searchID = UUID()
    }
}

/// Browse the listed sale comparison for the selected planet without opening Sprout.
private struct CraftSaleView: View {
    @Environment(\.gameNames) private var gameNames
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    @State private var page: CraftGuide.SalePage?
    @State private var noCounts = false
    @State private var problem: String?
    @State private var request = Request()

    private struct Request: Equatable {
        let id = UUID()
        var offset = 0
    }

    var body: some View {
        GuidePage(.cooking, title: "Crafts worth selling") {
            if let page {
                Section {
                    ForEach(Array(page.notes.enumerated()), id: \.offset) { _, note in Text(note) }
                }
                ForEach(page.groups.filter { !$0.choices.isEmpty }, id: \.title) { group in
                    Section {
                        ForEach(Array(group.choices.enumerated()), id: \.offset) { _, choice in
                            DisclosureGroup {
                                ForEach(Array(choice.details.enumerated()), id: \.offset) { _, line in
                                    Text(line)
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(choice.name).font(.headline)
                                    Text(choice.summary).foregroundStyle(.secondary)
                                }
                                .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    } header: {
                        GuideHeading(group.title)
                    }
                }
                if let offset = page.nextOffset {
                    Button("More crafts") { request = .init(offset: offset) }
                }
                if request.offset > 0 {
                    Button("Previous crafts") { request = .init(offset: max(0, request.offset - 5)) }
                }
            } else if noCounts {
                Text("Count some materials in this planet’s backpack to compare what you can craft.")
            } else if let problem {
                Text(problem)
                Button("Try again") { request = .init(offset: request.offset) }
            } else {
                ProgressView("Comparing listed prices…")
            }
        }
        .onChange(of: gameNames.code) { _ in request = .init(offset: request.offset) }
        .task(id: request) {
            page = nil
            problem = nil
            noCounts = false
            do {
                let plan = try await journal.read(scope)
                try Task.checkCancellation()
                guard plan.recordedIngredients.contains(where: { !$0.itemID.hasPrefix("currency.") }) || !plan.cropBag.isEmpty else {
                    noCounts = true
                    return
                }
                var question = CraftGuide.Question()
                question.language = gameNames.code
                question.offset = request.offset
                let result = try await CraftGuide.sales(question, using: .shared, plan: plan)
                try Task.checkCancellation()
                page = result
            } catch {
                if !Task.isCancelled {
                    problem = String(localized: "Couldn’t compare craft prices. Check your connection and try again.")
                }
            }
        }
    }
}

/// Run either cooking comparison against the open planet without a model session.
struct CookingPlanView: View {
    @Environment(\.gameNames) private var gameNames
    enum Mode {
        case progress, quest

        var title: String {
            switch self {
            case .progress: String(localized: "Plan Chef progress")
            case .quest: String(localized: "Identify a quest dish")
            }
        }
    }

    private enum CookingDay: Equatable {
        case savedLabel(String?)
        case server(BeforeResetGuide.Server)
        case reportedReset(Date)
    }

    private struct ReportedResetExpired: Error {}

    private enum Query: Equatable {
        case progress(target: Int, day: CookingDay, reserve: [String: Int])
        case quest(clue: String, memo: String?, ingredient: String?, grade: String?, reward: Int?, reserve: [String: Int])

        func run(in plan: PlayGoals, using guide: RecipeGuide, offset: Int,
                 previousGameDayStart: Date?, language: String) async throws -> (text: String, nextOffset: Int?, gameDayStart: Date?) {
            // Name stacks the plan holds only by ID. The named copy is for this answer and is never saved.
            let (plan, nameNote) = await guide.naming(plan, language: language, copy: .player)
            let noted = { (text: String) in [nameNote, text].compactMap { $0 }.joined(separator: "\n") }
            switch self {
            case .progress(let target, let day, let reserve):
                let label: String?
                let clock: BeforeResetGuide?
                switch day {
                case .savedLabel(let saved):
                    label = saved
                    clock = nil
                case .server(let server):
                    label = nil
                    clock = BeforeResetGuide(now: .now, server: server, localZone: .current, reportedReset: nil, language: .player)
                case .reportedReset(let reset):
                    let reported = BeforeResetGuide(now: .now, server: nil, localZone: .current, reportedReset: reset, language: .player)
                    guard reported.usedReportedReset else { throw ReportedResetExpired() }
                    label = nil
                    clock = reported
                }
                let page = try await guide.cookingProgressPage(in: plan, gameDay: label, target: target,
                                                               reserving: reserve, offset: offset, clock: clock,
                                                               previousGameDayStart: previousGameDayStart, language: language, copy: .player)
                return (noted(page.text), page.nextOffset, page.gameDayStart)
            case .quest(let clue, let memo, let ingredient, let grade, let reward, let reserve):
                let text = try await guide.questDish(clue, memoQuery: memo, ingredientClue: ingredient,
                                                     ingredientGrade: grade, reward: reward,
                                                     in: plan, reserving: reserve, language: language, copy: .player)
                return (noted(text), nil, nil)
            }
        }
    }

    private struct Check {
        let id = UUID()
        let query: Query
        let offset: Int
        let previousGameDayStart: Date?
    }

    private struct Result {
        let check: Check
        let sections: [String]
        let nextOffset: Int?
        let gameDayStart: Date?
    }

    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let mode: Mode
    @State private var target = 8
    @State private var gameDay = ""
    @State private var gameServer: BeforeResetGuide.Server?
    @State private var useReportedReset = false
    @State private var nextReset = Date.now.addingTimeInterval(3600)
    @State private var savedDays: [String] = []
    @State private var clue = ""
    @State private var memo = ""
    @State private var ingredient = ""
    @State private var grade = ""
    @State private var reward = ""
    @State private var reserves: [PantryReserve] = []
    @State private var request: Check?
    @State private var result: Result?
    @State private var problem: String?

    init(journal: PlayGoalJournal, scope: PlayGoalScope, mode: Mode) {
        self.journal = journal
        self.scope = scope
        self.mode = mode
    }

    private var query: Query? {
        guard let counts = PantryReserve.quantities(reserves) else { return nil }
        switch mode {
        case .progress:
            if useReportedReset {
                guard reportedResetUsable else { return nil }
                return .progress(target: target, day: .reportedReset(nextReset), reserve: counts)
            }
            if let gameServer {
                return .progress(target: target, day: .server(gameServer), reserve: counts)
            }
            let label = Self.label(gameDay)
            guard label.map(CookingReport.validLabel) != false else { return nil }
            return .progress(target: target, day: .savedLabel(label), reserve: counts)
        case .quest:
            let labels = [clue, memo, ingredient, grade].map(Self.label)
            guard let name = labels[0], labels.compactMap({ $0 }).allSatisfy(CookingReport.validLabel) else { return nil }
            let prize = Self.label(reward)
            guard let amount = Int(prize ?? "0"), amount >= 0 else { return nil }
            return .quest(clue: name, memo: labels[1], ingredient: labels[2], grade: labels[3],
                          reward: prize == nil ? nil : amount, reserve: counts)
        }
    }

    var body: some View {
        let resultHeading: LocalizedStringKey = mode == .progress ? "Your cooking plan" : "Possible matches"
        GuidePage(.cooking, title: mode.title) {
            Group {
                switch mode {
                case .progress: chefOptions
                case .quest: questOptions
                }
                PantryReserveOptions(journal: journal, scope: scope, reserves: $reserves)
            }
            .disabled(request != nil)
            if request != nil {
                ProgressView("Checking the recipe guide and your bag…")
                Button("Stop check") { request = nil }
            } else {
                Button(mode.title) {
                    guard let query else { return }
                    result = nil
                    start(query)
                }
                .buttonStyle(GuideMainButtonStyle())
                .disabled(query == nil)
            }
            if let problem { Text(problem) }
            if let result, result.check.query == query {
                Section {
                    ForEach(Array(result.sections.enumerated()), id: \.offset) { _, section in
                        Text(section).textSelection(.enabled)
                    }
                    if let nextOffset = result.nextOffset {
                        Button("More recipes") {
                            start(result.check.query, offset: nextOffset, previousGameDayStart: result.gameDayStart)
                        }.disabled(request != nil)
                    }
                } header: {
                    GuideHeading(resultHeading)
                }
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .onChange(of: gameNames.code) { _ in
            if let result, request == nil, result.check.query == query {
                start(result.check.query, offset: result.check.offset, previousGameDayStart: result.check.previousGameDayStart)
            }
        }
        .task(id: [request?.id.uuidString ?? "", gameNames.code]) { await runCheck() }
        .task { await loadSavedDays() }
    }

    private var chefOptions: some View {
        Section {
            Picker("Target Chef Level", selection: $target) {
                ForEach(1...10, id: \.self) { level in
                    Text(level == 8 ? String(localized: "8 · Banquets") : String(level)).tag(level)
                }
            }
            Toggle("Use the reset time shown in game", isOn: $useReportedReset)
            if useReportedReset {
                DatePicker("Next reset (local time)", selection: $nextReset)
                if !reportedResetUsable {
                    Text("Choose a reset in the next 24 hours.").font(.footnote).foregroundStyle(.secondary)
                }
            } else {
                Picker("Game server", selection: $gameServer) {
                    Text("Unknown").tag(nil as BeforeResetGuide.Server?)
                    ForEach(BeforeResetGuide.Server.allCases, id: \.self) { server in
                        Text(server.title()).tag(Optional(server))
                    }
                }
                if gameServer == nil {
                    TextField("Game day label (optional)", text: $gameDay).textInputAutocapitalization(.never)
                    if !savedDays.isEmpty {
                        Menu("Use a saved game day") {
                            ForEach(savedDays, id: \.self) { day in Button(day) { gameDay = day } }
                        }
                    }
                }
            }
        } footer: {
            Text("Choose a server or enter the next reset to use the Cookbook’s capture times. With an unknown server, you can still use a confirmed game day label.")
        }
    }

    private var reportedResetUsable: Bool {
        let clock = BeforeResetGuide(now: .now, server: nil, localZone: .current, reportedReset: nextReset)
        return clock.usedReportedReset
    }

    private var questOptions: some View {
        Section {
            TextField("Dish name or clue", text: $clue)
            TextField("Memo or feature title (optional)", text: $memo)
            TextField("Ingredient clue (optional)", text: $ingredient)
            TextField("Ingredient grade (optional)", text: $grade)
            TextField("Order reward in Dough (optional)", text: $reward).keyboardType(.numberPad)
            if let prize = Self.label(reward), (Int(prize) ?? -1) < 0 {
                Text("Use a whole Dough amount of zero or more.").foregroundStyle(.secondary)
            }
        } footer: {
            Text("Compare names, the recipe card and your pantry against the actual order before spending ingredients.")
        }
    }

    private func loadSavedDays() async {
        guard mode == .progress, let plan = try? await journal.read(scope), !Task.isCancelled else { return }
        var seen = Set<String>()
        savedDays = plan.cookingReports.sorted { ($0.instant ?? .distantPast) > ($1.instant ?? .distantPast) }
            .compactMap(\.gameDay).filter { seen.insert($0).inserted }
    }

    private func start(_ query: Query, offset: Int = 0, previousGameDayStart: Date? = nil) {
        problem = nil
        request = Check(query: query, offset: offset, previousGameDayStart: previousGameDayStart)
    }

    private func runCheck() async {
        guard let check = request else { return }
        defer { if !Task.isCancelled && request?.id == check.id { request = nil } }
        do {
            let plan = try await journal.read(scope)
            let report = try await check.query.run(in: plan, using: .shared, offset: check.offset,
                                                   previousGameDayStart: check.previousGameDayStart, language: gameNames.code)
            guard !Task.isCancelled, request?.id == check.id else { return }
            result = Result(check: check, sections: report.text.components(separatedBy: "\n\n"),
                            nextOffset: report.nextOffset, gameDayStart: report.gameDayStart)
        } catch {
            guard !Task.isCancelled, request?.id == check.id else { return }
            if error is ReportedResetExpired {
                problem = String(localized: "That reset time has passed. Enter the next reset shown in game, or choose your game server.")
            } else {
                problem = PlayerError.message(error, fallback: "Couldn’t check this recipe. Check the details and try again.")
            }
        }
    }

    private static func label(_ text: String) -> String? {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? nil : clean
    }
}

/// A temporary keep quantity for one exact catalogue item.
struct PantryReserve: Identifiable {
    let id: String
    let name: String
    var amount = "1"

    static func quantities(_ reserves: [Self]) -> [String: Int]? {
        var counts: [String: Int] = [:]
        for reserve in reserves {
            guard let amount = Int(reserve.amount), amount > 0 else { return nil }
            counts[reserve.id] = amount
        }
        return counts
    }
}

/// Pick reserved items from the saved bag or the public catalogue without changing either.
struct PantryReserveOptions: View {
    @Environment(\.gameNames) private var gameNames
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    @Binding var reserves: [PantryReserve]
    @State private var countedItems: [PantryReserve] = []

    var body: some View {
        Section {
            ForEach($reserves) { $reserve in
                LabeledContent(gameNames.name(reserve.id, fallback: reserve.name)) {
                    TextField("Quantity to keep", text: $reserve.amount)
                        .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                        .accessibilityLabel("Quantity of \(gameNames.name(reserve.id, fallback: reserve.name)) to keep")
                }
            }.onDelete { reserves.remove(atOffsets: $0) }
            if !countedItems.isEmpty {
                Menu("Choose from counted items") {
                    ForEach(countedItems) { item in
                        Button(gameNames.playerName(item.id, fallback: item.name)) { add(id: item.id, name: item.name) }
                            .disabled(reserves.contains { $0.id == item.id })
                    }
                }
            }
            NavigationLink("Find an item in the catalogue") {
                BackpackItemPicker { item in add(id: item.id, name: item.name) }
            }
            if PantryReserve.quantities(reserves) == nil {
                Text("Use a positive whole number for each item you’re keeping.").foregroundStyle(.secondary)
            }
        } header: {
            GuideHeading("Set items aside")
        }
        .task { await load() }
    }

    private func add(id: String, name: String) {
        guard RecipeGuide.isGatheringItemID(id), !reserves.contains(where: { $0.id == id }) else { return }
        reserves.append(PantryReserve(id: id, name: name))
    }

    private func load() async {
        guard let plan = try? await journal.read(scope), !Task.isCancelled else { return }
        var known = Set<String>()
        let ingredients = plan.recordedIngredients.map { PantryReserve(id: $0.itemID, name: $0.label) }
        let crops = plan.cropBag.compactMap { stack in stack.catalogueItemID.map { PantryReserve(id: $0, name: stack.label) } }
        countedItems = (ingredients + crops).filter { RecipeGuide.isGatheringItemID($0.id) && known.insert($0.id).inserted }
            .sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }
}

private struct RecipeDetailView: View {
    @Environment(\.gameNames) private var gameNames
    let summary: RecipeGuide.Recipe
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    var loaded = false
    var replacing: UUID?
    var choose: ((SavedRecipe) -> Void)?
    @State private var full: RecipeGuide.Recipe?
    @State private var message: String?
    @State private var attempt = 0
    @State private var addingGoal = false
    @State private var goalNotice: String?

    var body: some View {
        let recipe = full ?? summary
        let planName = scope.role == nil ? String(localized: "My play plan") : String(localized: "This planet’s plan")
        GuidePage(.cooking, title: gameNames.playerName(recipe.id, fallback: recipe.title)) {
            Section {
                if let station = recipe.station {
                    LabeledContent("Cooked in", value: station)
                    Text(SavedRecipe.cookingPlace(copy: .player)).font(.footnote).foregroundStyle(.secondary)
                }
                if let quality = recipe.quality { LabeledContent("Quality", value: quality) }
                if let teacher = recipe.neighborTeacher {
                    LabeledContent("Recipe teacher", value: teacher)
                }
                if !sample, let memo = recipe.cookwareMemo {
                    NavigationLink {
                        MemoGuideView(journal: journal, scope: scope, sample: false, initialQuery: memo)
                    } label: {
                        VStack(alignment: .leading) {
                            Text("Getting this cookware")
                            Text(memo).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if !recipe.isMaterialCraft {
                Section {
                    if let rows = recipe.dish?.ingredientRows, !rows.isEmpty {
                        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                            VStack(alignment: .leading) {
                                Text((row.quantity.map { "\($0) × " } ?? "") + row.title)
                                if !row.examples.isEmpty { Text("Options: \(row.examples.formatted(.list(type: .and).locale(PlayerLanguage.locale)))").font(.footnote).foregroundStyle(.secondary) }
                            }
                        }
                    } else if let ingredients = recipe.ingredients { Text(ingredients) }
                    else if full != nil { Text("The catalogue gives no ingredients for this entry.") }
                } header: {
                    GuideHeading("Ingredients")
                }
            }
            if !recipe.materialRequirements.isEmpty {
                Section {
                    ForEach(Array(recipe.materialRequirements.enumerated()), id: \.offset) { _, row in
                        LabeledContent(row.label, value: row.quantity.map { String(localized: "\($0) required", locale: PlayerLanguage.locale) } ?? String(localized: "Check quantity in game"))
                    }
                } header: {
                    GuideHeading("Crafting materials")
                }
            }
            if let message {
                Text(message)
                Button("Try again") { attempt += 1 }
            } else if full == nil { ProgressView("Loading ingredient options…") }
            if scope.role != nil, let full {
                NavigationLink("Check before saving") {
                    RecipeBagPreview(recipe: SavedRecipe(full), journal: journal, scope: scope, replacing: replacing)
                }
            }
            if let choose {
                Button("Use this recipe") { choose(SavedRecipe(recipe)) }
                    .buttonStyle(GuideMainButtonStyle())
                    .disabled(full == nil && message == nil)
            } else {
                if !recipe.isMaterialCraft {
                    NavigationLink("Make a traveling recipe") { TravelingRecipeView(scope: sample ? nil : scope, seedTitle: recipe.title) }
                }
                Section {
                    Button(recipe.isMaterialCraft ? String(localized: "Add crafting goal") : String(localized: "Add cooking goal")) {
                        addingGoal = true
                        Task { @MainActor in
                            defer { addingGoal = false }
                            do {
                                let saved = SavedRecipe(recipe)
                                let goal = try await journal.change(.save, title: saved.defaultGoalTitle, recipe: saved, in: scope)
                                if goal.completed { goalNotice = String(localized: "Already completed in this plan.") }
                                else if goal.isPutAway { goalNotice = String(localized: "Recipe saved. Bring the goal back in your play plan to pack for it.") }
                                else if full == nil { goalNotice = String(localized: "Saved the available recipe details in this plan.") }
                                else { goalNotice = String(localized: "Recipe saved in this plan for offline use.") }
                            } catch PlayGoalJournal.InputError.ambiguousGoal {
                            goalNotice = String(localized: "Several goals match this recipe. Open the plan to choose one.")
                            } catch { goalNotice = String(localized: "Couldn’t save the recipe goal. Try again.") }
                        }
                    }
                    .buttonStyle(GuideMainButtonStyle())
                    .disabled(addingGoal || (full == nil && message == nil))
                    if let goalNotice { Text(goalNotice).font(.footnote).foregroundStyle(.secondary) }
                    NavigationLink(scope.role == nil ? String(localized: "Open My play plan") : String(localized: "Open this planet’s plan")) {
                        PlayPlanView(journal: journal, scope: scope, sample: sample)
                    }
                    if sample { Text("Goals in the sample last while the sample planet is open.").font(.footnote) }
                } header: {
                    GuideHeading(planName)
                }
            }
            Link("View on Miracle Parade", destination: recipe.source)
        }
        .task(id: [String(attempt), gameNames.code]) {
            if loaded && full == nil { full = summary; return }
            message = nil
            do {
                let detail = try await RecipeGuide.shared.recipe(summary.slug, language: gameNames.code)
                try Task.checkCancellation()
                full = detail
            }
            catch { if !Task.isCancelled { message = PlayerError.message(error, fallback: "Couldn’t check this recipe. Check the details and try again.") } }
        }
    }
}

struct TravelingRecipeView: View {
    let scope: PlayGoalScope?
    var seedTitle = ""
    var startingRecipe: TravelingRecipe?
    @State private var received: TravelingRecipe?
    @State private var title = ""
    @State private var note = ""
    @State private var ingredientLines = ""
    @State private var swapIndex = 0
    @State private var replacement = ""
    @State private var preview: TravelingRecipe?
    @State private var problem: String?

    var body: some View {
        GuidePage(.cooking, title: "Pass the Bowl") {
            JournalImportButton(title: String(localized: "Open a traveling recipe from Files"), select: open, fileKind: .recipe)
            if let received {
                Section {
                    Text(received.readableCard).textSelection(.enabled)
                    Button("Review this version") { preview = received }
                } header: {
                    GuideHeading("The bowl that reached you")
                }
                Section {
                    Picker("Ingredient", selection: $swapIndex) {
                        ForEach(received.current.ingredients.indices, id: \.self) { index in
                            Text("\(index + 1). \(received.current.ingredients[index])").tag(index)
                        }
                    }
                    TextField("Replacement and quantity", text: $replacement)
                        .accessibilityIdentifier("traveling-recipe-replacement")
                } header: {
                    GuideHeading("Change one ingredient")
                }
            } else {
                Section {
                    TextField("Ingredients, one per line", text: $ingredientLines, axis: .vertical)
                        .accessibilityLabel("Ingredients, one per line")
                        .lineLimit(4...9)
                        .accessibilityIdentifier("traveling-recipe-ingredients")
                } header: {
                    GuideHeading("What went in your bowl?")
                } footer: {
                    Text("Write the ingredients and quantities you used in the game.")
                }
            }
            Section {
                TextField("Name this version", text: $title)
                    .accessibilityIdentifier("traveling-recipe-title")
                TextField("What made it yours?", text: $note, axis: .vertical)
                    .accessibilityLabel("What made it yours?").lineLimit(2...5)
                    .accessibilityIdentifier("traveling-recipe-note")
            } header: {
                GuideHeading("On the card")
            }
            if let problem { Text(problem) }
        }
        .barStays()
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Review", action: review).accessibilityLabel("Review traveling recipe")
            }
        }
        .onAppear {
            guard received == nil else { return }
            if let startingRecipe { load(startingRecipe) }
            else if title.isEmpty { title = seedTitle }
        }
        .sheet(item: $preview) { card in
            TravelingRecipeShare(scope: scope, card: card)
        }
    }

    private func open(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let card = try TravelingRecipe(file: Data(contentsOf: url))
            load(card)
        } catch { problem = String(localized: "Couldn’t open this card. Choose a traveling recipe file from Dear Little Planet.") }
    }

    private func load(_ card: TravelingRecipe) {
        received = card
        title = card.current.title
        note = ""
        replacement = ""
        swapIndex = 0
        problem = nil
    }

    private func review() {
        do {
            if let received {
                preview = try received.replacing(swapIndex, with: replacement, title: title, note: note)
            } else {
                let ingredients = ingredientLines.split(whereSeparator: \.isNewline).map(String.init)
                preview = try TravelingRecipe(title: title, ingredients: ingredients, note: note)
            }
            problem = nil
        } catch {
            problem = received == nil ? String(localized: "Enter a version name and the ingredients you used.")
                                      : String(localized: "Enter a version name and one ingredient that’s different.")
        }
    }
}

private struct TravelingRecipeShare: View {
    private enum FileState {
        case ready(Data)
        case tooLarge
        case unavailable
    }

    let scope: PlayGoalScope?
    let card: TravelingRecipe
    @Environment(\.dismiss) private var dismiss
    @State private var earlier = false
    @State private var exporting = false
    @State private var document: JournalExportDocument?
    @State private var feedback: String?
    @State private var picture: JournalShareImage?
    @State private var pageID = UUID()
    @State private var fullHistoryPageID = UUID()
    @State private var savingPage = false
    @State private var kept = false
    @State private var keptFullHistory = false

    private var selection: TravelingRecipe { card.shared(includeEarlierVersions: earlier) }

    private var fileState: FileState {
        do { return .ready(try selection.fileForSharing()) }
        catch TravelingRecipe.Problem.tooLargeToShare { return .tooLarge }
        catch { return .unavailable }
    }

    var body: some View {
        NavigationStack {
            Form {
                if card.versions.count > 1 {
                    Toggle("Include earlier versions", isOn: $earlier)
                }
                Section("Preview") {
                    Text(selection.readableCard).textSelection(.enabled)
                        .accessibilityIdentifier("traveling-recipe-preview")
                }
                if let scope {
                    Section {
                        Button("Keep in this journal") { keep(selection, in: scope, pageID: pageID) { kept = true } }
                            .disabled(savingPage || kept)
                        if kept { Text("Saved as a private journal page.").font(.footnote) }
                        if card.versions.count > 1 && !earlier {
                            Button("Keep full history in this journal") {
                                keep(card, in: scope, pageID: fullHistoryPageID) { keptFullHistory = true }
                            }
                            .disabled(savingPage || keptFullHistory)
                            if keptFullHistory { Text("Saved the full history as a private journal page.").font(.footnote) }
                        }
                    } footer: {
                        Text("Keeps the versions shown above so you can open this card again from the page.")
                    }
                }
                Section {
                    ShareLink(item: selection.readableCard) { Label("Share as text", systemImage: "square.and.arrow.up") }
                    switch fileState {
                    case .ready(let shareFile):
                        ShareLink(item: TravelingRecipeAttachment(data: shareFile), preview: SharePreview(selection.current.title)) {
                            Label("Share recipe file", systemImage: "square.and.arrow.up")
                        }
                        Button("Save card to Files") {
                            document = try? JournalExportDocument(data: shareFile)
                            guard document != nil else {
                                feedback = String(localized: "Couldn’t prepare this card.")
                                return
                            }
                            exporting = true
                        }
                    case .tooLarge:
                        if earlier {
                            Text("The full history is too large to share as a file. Turn off Include earlier versions to share the current version.")
                                .font(.footnote)
                        } else {
                            Text("This version is too large to share as a file. Shorten it before sharing.")
                                .font(.footnote)
                        }
                    case .unavailable:
                        Text("Couldn’t prepare this card.").font(.footnote)
                    }
                    if let picture, let image = UIImage(data: picture.png) {
                        DisclosureGroup("Picture of the latest version") {
                            Image(uiImage: image).resizable().scaledToFit()
                                .accessibilityLabel("Recipe card for \(card.current.title)")
                            ShareLink(item: picture, preview: SharePreview(card.current.title, image: Image(uiImage: image))) {
                                Label("Share recipe picture", systemImage: "square.and.arrow.up")
                            }
                        }
                    }
                    if let feedback { Text(feedback).font(.footnote) }
                } footer: {
                    Text("A friend can read the text without the app. Tapping the card file opens Pass the Bowl.")
                }
            }
            .navigationTitle("Share this recipe")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
            .journalTransferDirectory()
            .task {
                let renderer = ImageRenderer(content: paper)
                renderer.scale = 2
                if let png = renderer.uiImage?.pngData() { picture = JournalShareImage(png: png) }
            }
            .fileExporter(isPresented: $exporting, document: document, contentType: SharedFileFormat.recipe.contentType,
                          defaultFilename: String(localized: "Traveling recipe")) { result in
                switch result {
                case .success(let url): feedback = String(localized: "Saved as \(url.lastPathComponent)")
                case .failure: feedback = String(localized: "Couldn’t save this card. Try another location.")
                }
            }
        }
    }

    private func keep(_ selection: TravelingRecipe, in scope: PlayGoalScope, pageID: UUID, onSaved: @escaping () -> Void) {
        savingPage = true
        Task {
            defer { savingPage = false }
            do {
                _ = try await MemoryBook.device.save(id: pageID, in: scope, title: String(localized: "Traveling recipe"),
                    allowsRecall: false, travelingRecipe: selection)
                onSaved()
            } catch { feedback = String(localized: "Couldn’t keep this recipe. Try saving again.") }
        }
    }

    private var paper: some View {
        let version = card.current
        let ink = Color(red: 0.18, green: 0.25, blue: 0.18)
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "fork.knife").font(.system(size: 17, weight: .semibold))
                Text("Pass the Bowl").font(.system(size: 17, weight: .semibold, design: .rounded))
            }
            .foregroundStyle(ink)
            Text(version.title).font(.system(size: 35, weight: .semibold, design: .serif))
            Divider().overlay(ink.opacity(0.25))
            ForEach(Array(version.ingredients.enumerated()), id: \.offset) { _, ingredient in
                Text("•  " + ingredient).font(.system(size: 22))
            }
            if let note = version.note {
                Text(note).font(.system(size: 19, design: .serif)).italic()
            }
            Divider().overlay(ink.opacity(0.25))
            Text("Change one ingredient and pass it on.").font(.system(size: 17, weight: .semibold))
        }
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(ink)
        .padding(32)
        .frame(width: 520, alignment: .leading)
        .background(Color(red: 0.98, green: 0.96, blue: 0.91))
    }
}

private struct TravelingRecipeAttachment: Transferable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: SharedFileFormat.recipe.contentType) { $0.data }
            .suggestedFileName(SharedFileFormat.recipe.filename(String(localized: "Traveling recipe")))
        DataRepresentation(exportedContentType: .json) { $0.data }
            .suggestedFileName(String(localized: "Traveling recipe") + ".json")
    }
}

private struct CookingIngredientPicker: View {
    @Environment(\.gameNames) private var gameNames
    let sample: Bool
    @Binding var selection: CookingIngredient?
    @Environment(\.dismiss) private var dismiss
    @State private var choices: [CookingIngredient] = []
    @State private var search = ""
    @State private var failure: String?
    @State private var attempt = 0

    var body: some View {
        GuidePage(.cooking, title: "Choose an ingredient") {
            if selection != nil {
                Button("Any ingredient") { selection = nil; dismiss() }
            }
            if let failure {
                Text(failure)
                Button("Try again") { attempt += 1 }
            } else if choices.isEmpty {
                ProgressView("Opening ingredients…")
            } else {
                let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
                let matches = choices.filter { query.isEmpty || $0.containsName(query) || $0.id == query }
                if matches.isEmpty { Text("No matching ingredient. Try a game name or an English name.") }
                ForEach(matches) { item in
                    Button {
                        selection = item
                        dismiss()
                    } label: {
                        VStack(alignment: .leading) {
                            Text(gameNames.playerName(item.id, fallback: item.name))
                        }
                    }
                    .accessibilityIdentifier("cooking-ingredient-" + item.id)
                }
            }
        }
        .searchable(text: $search, prompt: Text("Ingredient name"))
        .task(id: [String(attempt), gameNames.code]) {
            failure = nil
            do {
                if sample { choices = CookingIngredient.sample }
                else {
                    let items = try await RecipeGuide.shared.cookingIngredients(language: gameNames.code)
                    try Task.checkCancellation()
                    choices = items
                }
            } catch {
                if !Task.isCancelled { failure = PlayerError.message(error, fallback: "Couldn’t check this recipe. Check the details and try again.") }
            }
        }
    }
}

private enum CookingField: Hashable {
    case level, effect
}

private struct CookingFilters: View {
    @Environment(\.gameNames) private var gameNames
    @Binding var level: String
    @Binding var station: String
    @Binding var ingredient: CookingIngredient?
    @Binding var mealEffect: String
    let sample: Bool
    let editing: FocusState<CookingField?>.Binding

    var body: some View {
        TextField("Chef Level (optional)", text: $level).keyboardType(.numberPad).focused(editing, equals: .level)
        Picker("Cookware", selection: $station) {
            Text("Any").tag("")
            ForEach(MemoGuide.Appliance.allCases, id: \.self) { Text($0.name(in: gameNames.language)).tag($0.rawValue) }
        }
        NavigationLink {
            CookingIngredientPicker(sample: sample, selection: $ingredient)
        } label: {
            LabeledContent("Ingredient", value: ingredient.map { gameNames.name($0.id, fallback: $0.name) } ?? String(localized: "Any"))
        }
        .accessibilityIdentifier("choose-cooking-ingredient")
        if !sample {
            TextField("Meal effect (optional)", text: $mealEffect).focused(editing, equals: .effect)
        }
        if !level.isEmpty && (Int(level) ?? 0) <= 0 {
            Text("Enter a positive whole number or leave the level empty.")
        }
    }
}

/// Pick something new even when no bag counts are available.
struct DishDiscoveryView: View {
    @Environment(\.gameNames) private var gameNames
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    @State private var plan: PlayGoals?
    @State private var table: DishGuide?
    @State private var ingredient: CookingIngredient?
    @State private var level = ""
    @State private var station = ""
    @State private var mealEffect = ""
    @State private var failure: String?
    @State private var attempt = 0
    @State private var saving = false
    @State private var found: CollectionNote?
    @FocusState private var editing: CookingField?

    var body: some View {
        GuidePage(.cooking, title: "Discover a dish") {
            Section {
                CookingFilters(level: $level, station: $station, ingredient: $ingredient, mealEffect: $mealEffect,
                               sample: sample, editing: $editing)
            } footer: {
                Text(sample ? String(localized: "Try the sample dishes offline. Changes stay with the sample planet.")
                            : String(localized: "Miracle Parade recipes matched by name to this planet’s Dishes notes. Unrecorded dishes may already be known in game."))
            }
            if let failure {
                Text(failure)
                Button("Try again") { attempt += 1 }
            }
            if let table, let plan {
                if let found, plan.collectionNotes.contains(found) {
                    Button("Return \(gameNames.note(found)) to wanted") {
                        record(found.name, replacing: found, as: .wanted)
                    }
                    .disabled(saving)
                }
                if level.isEmpty || (Int(level) ?? 0) > 0 {
                    let ideas = table.ideas(in: plan, chefLevel: Int(level), cookware: station.isEmpty ? nil : station,
                                            ingredient: ingredient, mealEffect: mealEffect)
                    Section {
                        if ideas.isEmpty { Text("No more dishes to suggest with these filters.") }
                        ForEach(ideas) { idea in row(idea) }
                    } header: {
                        GuideHeading("Dishes to try · \(ideas.count)", figures: true)
                    }
                }
            } else if failure == nil { ProgressView("Looking for dishes…") }
        }
        .scrollDismissesKeyboard(.immediately)
        .task(id: [String(attempt), gameNames.code]) {
            failure = nil
            do {
                plan = try await journal.read(scope)
                if sample { table = .sample }
                else {
                    let result = try await RecipeGuide.shared.dishGuide(language: gameNames.code)
                    try Task.checkCancellation()
                    table = result
                }
            } catch {
                if !Task.isCancelled { failure = String(localized: "Couldn’t open the menu and your notes. Try again.") }
            }
        }
    }

    private func row(_ idea: DishGuide.Idea) -> some View {
        DisclosureGroup {
            if let note = idea.entry?.note, !note.isEmpty { Text(note) }
            ForEach(idea.dish.mealEffects.indices, id: \.self) { index in
                Text(idea.dish.mealEffects[index].report(copy: .player)).font(.footnote)
            }
            if idea.conditionsUnknown { Text("Check the missing conditions in game.") }
            if idea.ingredientLead != nil { Text("Check the ingredient options before cooking. A match can refer to a group of items.") }
            if let slug = idea.dish.slug {
                NavigationLink("Ingredients and cooking goal") {
                    CatalogueRecipeView(recipeID: idea.id, slug: slug, journal: journal, scope: scope, requiresDish: true)
                }
            }
            if !idea.ambiguous {
                if idea.entry == nil {
                    Button("Add to wanted") { record(idea.title, replacing: nil, as: .wanted, catalogueID: idea.id) }
                }
                Button("Mark as discovered") { record(idea.entry?.name ?? idea.title, replacing: idea.entry, as: .discovered, catalogueID: idea.id) }
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(idea.title).font(.headline)
                Text(idea.status(copy: .player) + " · " + idea.dish.conditions(copy: .player)).font(.subheadline).foregroundStyle(.secondary)
                if let lead = idea.ingredientLead { Text(lead).font(.footnote) }
                if idea.ambiguous { Text("Several recipes share this name. Check the conditions in game.").font(.footnote) }
            }
        }
        .disabled(saving)
    }

    private func record(_ title: String, replacing previous: CollectionNote?, as state: CollectionNote.State, catalogueID: String? = nil) {
        editing = nil
        saving = true
        failure = nil
        Task { @MainActor in
            defer { saving = false }
            do {
                let report = try await journal.recordCollection(title, category: .dishes, state: state,
                                                                 replacing: previous, in: scope, catalogueID: catalogueID)
                found = state == .discovered ? report : nil
                plan = try await journal.read(scope)
            } catch {
                plan = try? await journal.read(scope)
                failure = String(localized: "Couldn’t confirm the change. Check your latest Dishes notes.")
            }
        }
    }
}

struct CatalogueRecipeView: View {
    @Environment(\.gameNames) private var gameNames
    let recipeID: String
    let slug: String
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    var requiresDish = false
    var menuDish: DishGuide.Dish?
    @State private var recipe: RecipeGuide.Recipe?
    @State private var message: String?
    @State private var attempt = 0

    var body: some View {
        Group {
            if let recipe {
                RecipeDetailView(summary: recipe, journal: journal, scope: scope, sample: false, loaded: true)
            } else if let menuDish {
                GuidePage(.cooking, title: menuDish.name ?? slug) {
                    Section {
                        if let ingredients = menuDish.displayIngredients { Text(ingredients) }
                        if !menuDish.conditions.isEmpty { Text(menuDish.conditions(copy: .player)) }
                    } header: {
                        GuideHeading("From the public menu")
                    }
                    if let message {
                        Text("Full recipe unavailable. \(message)")
                        Button("Try again") { attempt += 1 }
                    } else { ProgressView("Opening full recipe…") }
                }
            } else if let message {
                VStack {
                    Text(message)
                    Button("Try again") { attempt += 1 }
                }
            } else { ProgressView("Opening recipe…") }
        }
        .task(id: [String(attempt), gameNames.code]) {
            message = nil
            do {
                let detail = try await RecipeGuide.shared.recipe(slug, language: gameNames.code)
                try Task.checkCancellation()
                guard detail.id == recipeID, !requiresDish || !detail.isMaterialCraft else { throw RecipeGuide.Failure.missing }
                recipe = detail
            } catch {
                if !Task.isCancelled { message = PlayerError.message(error, fallback: "Couldn’t check this recipe. Check the details and try again.") }
            }
        }
    }
}

/// Saved comparisons remain usable when the public menu is unavailable.
struct PantryView: View {
    @Environment(\.gameNames) private var gameNames
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    @State private var plan: PlayGoals?
    @State private var failed = false
    @State private var level = ""
    @State private var station = ""
    @State private var mealEffect = ""
    @State private var page: PantryMenu?
    @State private var bestPaidFirst = false
    @State private var ingredient: CookingIngredient?
    @State private var offset = 0
    @State private var requested: Int?
    @State private var failure: String?
    @State private var oneAway: OneIngredientAway?
    @State private var oneAwayFailure: String?
    @State private var oneAwayAttempt = 0
    @FocusState private var editing: CookingField?

    var body: some View {
        GuidePage(.cooking, title: "What can I make?") {
            if let plan {
                Section {
                    let saved = PantryMenu.saved(in: plan)
                    if saved.dishes.isEmpty {
                        Text("Save a cooking goal to compare it offline.")
                    }
                    ForEach(saved.choices(in: plan, names: gameNames, copy: .player)) { choice in
                        if let id = choice.dish.goalID {
                            NavigationLink {
                                RecipeBagView(goalID: id, journal: journal,
                                              scope: scope, sample: sample)
                            } label: { row(choice) }
                        }
                    }
                } header: { GuideHeading("Saved dishes") } footer: {
                    Text("Each dish gets the whole bag for this comparison. To share ingredients, open a dish and choose Make other recipes too. Completed goals are included.")
                }
                if !sample {
                    publicMenu(plan)
                    OneIngredientAwaySection(answer: oneAway, failure: oneAwayFailure, journal: journal, scope: scope) {
                        oneAwayAttempt += 1
                    }
                }
            } else if failed {
                Text("Couldn’t open this planet’s bag. Return to the guide and try again.")
            } else { ProgressView("Opening bag…") }
        }
        .scrollDismissesKeyboard(.immediately)
        .task {
            do {
                let saved = try await journal.read(scope)
                plan = await RecipeGuide.shared.naming(saved).plan
                failed = false
            } catch {
                if !Task.isCancelled { plan = nil; failed = true }
            }
        }
        .onChange(of: gameNames.code) { _ in
            if page != nil && requested == nil { requested = offset }
        }
        // On the list, not its section: a list hands a section's task to every row, and each new row would start it again.
        .task(id: [gameNames.code, String(oneAwayAttempt)]) {
            guard !sample else { return }
            oneAwayFailure = nil
            do {
                let saved = try await journal.read(scope)
                let result = try await RecipeGuide.shared.oneIngredientAway(in: saved, language: gameNames.code, copy: .player)
                try Task.checkCancellation()
                oneAway = result
            } catch {
                if !Task.isCancelled { oneAway = nil; oneAwayFailure = PlayerError.message(error, fallback: "Couldn’t check this recipe. Check the details and try again.") }
            }
        }
        .task(id: [String(requested ?? -1), gameNames.code]) {
            guard let start = requested else { return }
            failure = nil
            defer { if !Task.isCancelled { requested = nil } }
            do {
                let menu = try await RecipeGuide.shared.menu(chefLevel: Int(level),
                    cookware: station.isEmpty ? nil : station, offset: start, ingredient: ingredient, mealEffect: mealEffect,
                    bestPaidFirst: bestPaidFirst, plan: plan, language: gameNames.code, copy: .player)
                try Task.checkCancellation()
                page = menu
                offset = start
            } catch {
                if !Task.isCancelled { failure = PlayerError.message(error, fallback: "Couldn’t check this recipe. Check the details and try again.") }
            }
        }
    }

    private func row(_ choice: PantryMenu.Choice, evidence: ChefLevelEvidence? = nil) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(gameNames.playerRecipe(choice.dish.recipe)).font(.headline)
            if !choice.dish.conditions.isEmpty { Text(choice.dish.conditions(copy: .player)).font(.subheadline) }
            if let mark = evidence?.mark(required: choice.dish.level, copy: .player) { Text(mark).font(.footnote) }
            if let evidence = choice.dish.ingredientEvidence(copy: .player) { Text(evidence).font(.footnote) }
            ForEach(choice.dish.mealEffects.indices, id: \.self) { index in
                Text(choice.dish.mealEffects[index].report(copy: .player)).font(.footnote)
            }
            Text(choice.packing.playerNextAction).font(.footnote).foregroundStyle(.secondary)
            if choice.showsSaleComparison {
                Text(choice.saleComparison(language: gameNames.code, copy: .player)).font(.footnote)
            }
        }
    }

    /// The level the menu compares with: the one typed here, else the latest saved cooking report's.
    private var levelEvidence: ChefLevelEvidence? {
        plan?.chefLevelEvidence(stated: Int(level).flatMap { $0 > 0 ? $0 : nil })
    }

    @ViewBuilder private func publicMenu(_ plan: PlayGoals) -> some View {
        Section {
            CookingFilters(level: $level, station: $station, ingredient: $ingredient, mealEffect: $mealEffect,
                           sample: false, editing: $editing)
            Toggle("Best estimated sale first", isOn: $bestPaidFirst)
            if level.isEmpty || (Int(level) ?? 0) > 0 {
                Button("Check the menu") { editing = nil; requested = 0 }
                    .buttonStyle(GuideMainButtonStyle())
            }
        } header: { GuideHeading("More dishes") } footer: {
            Text("Check five recipes at a time from Miracle Parade. Your counts stay here. Check your unlocks and any missing level or cookware in game.")
        }
        .disabled(requested != nil)
        .onChange(of: level) { _ in page = nil; failure = nil }
        .onChange(of: station) { _ in page = nil; failure = nil }
        .onChange(of: ingredient?.id) { _ in page = nil; failure = nil }
        .onChange(of: mealEffect) { _ in page = nil; failure = nil }
        .onChange(of: bestPaidFirst) { _ in page = nil; failure = nil }
        if requested != nil { ProgressView("Checking ingredients…") }
        if let failure { Text(failure) }
        if let page {
            Section {
                if page.total == 0 { Text("No dishes listed for these filters.") }
                ForEach(page.choices(in: plan, bestPaidFirst: bestPaidFirst, names: gameNames, chefLevel: Int(level), copy: .player)) { choice in
                    if let detail = choice.dish.detail {
                        NavigationLink {
                            RecipeDetailView(summary: detail, journal: journal, scope: scope, sample: false, loaded: true)
                        } label: { row(choice, evidence: levelEvidence) }
                    }
                }
                if !page.unavailable.isEmpty {
                    Text("No details available for \(page.unavailable.formatted(.list(type: .and).locale(PlayerLanguage.locale)))")
                }
                if offset > 0 { Button("Previous dishes") { requested = max(0, offset - 5) } }
                if let next = page.nextOffset { Button("Next dishes") { requested = next } }
            } header: {
                if page.total > 0 {
                    GuideHeading("Dishes \(offset + 1)–\(page.nextOffset ?? page.total) of \(page.total)", figures: true)
                }
            } footer: {
                if let levelEvidence { Text(levelEvidence.line(copy: .player)) }
            }
            .disabled(requested != nil)
        }
    }
}

/// A quick look at what one more ingredient would make possible, below the regular menu.
private struct OneIngredientAwaySection: View {
    @Environment(\.gameNames) private var gameNames
    let answer: OneIngredientAway?
    let failure: String?
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let retry: () -> Void

    var body: some View {
        Section {
            switch answer {
            case .guidance(let message): Text(message)
            case .matches(let groups, _):
                if groups.isEmpty { Text("No dishes are exactly one ingredient away with these counts.") }
                ForEach(groups) { group in
                    DisclosureGroup {
                        ForEach(group.dishes) { dish in dishRow(dish, aboveLevel: false) }
                        ForEach(group.aboveChefLevel) { dish in dishRow(dish, aboveLevel: true) }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(group.ingredient).font(.headline)
                            Text("Opens \(group.dishes.count) dishes")
                            if !group.aboveChefLevel.isEmpty {
                                Text("\(group.aboveChefLevel.count) above your saved Chef Level")
                            }
                        }
                    }
                }
            case nil:
                if let failure {
                    Text(failure)
                    Button("Try again", action: retry)
                } else { ProgressView("Checking the menu against your bag…") }
            }
        } header: {
            GuideHeading("One ingredient away")
        } footer: {
            if case .matches(_, let evidence) = answer {
                Text("Compares the whole public menu with your saved Bag. \(OneIngredientAway.coverage(copy: .player))")
                if let evidence { Text(evidence.line(copy: .player)) }
            }
        }
    }

    @ViewBuilder private func dishRow(_ dish: DishGuide.Dish, aboveLevel: Bool) -> some View {
        let label = VStack(alignment: .leading, spacing: 4) {
            Text(gameNames.playerName(dish.id, fallback: dish.name ?? dish.slug ?? dish.id))
            if !dish.conditions.isEmpty { Text(dish.conditions(copy: .player)).font(.footnote) }
            if aboveLevel { Text("Above your saved Chef Level").font(.footnote).foregroundStyle(.secondary) }
        }
        if let slug = dish.slug {
            NavigationLink {
                CatalogueRecipeView(recipeID: dish.id, slug: slug, journal: journal, scope: scope,
                                    requiresDish: true, menuDish: dish)
            } label: { label }
        } else { label }
    }
}
