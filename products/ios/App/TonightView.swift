import PlanetCore
import SwiftUI

/// The Almanac starts with public tables. A planet passes only its own journal and readings.
struct TonightLinks: View {
    let context: TonightContext

    var body: some View {
        GuideSection("Tonight") {
            NavigationLink("Plan a Starsea voyage") { VoyagePlanView(context: context) }
            NavigationLink("Earn Dough tonight") { TonightView(context: context, topic: .dough) }
            NavigationLink("Whose friendship first?") { TonightView(context: context, topic: .bonds) }
            NavigationLink("Close achievements") { TonightView(context: context, topic: .achievements) }
            NavigationLink("Visit a friend") { FriendVisitView(context: context) }
        }
    }
}

struct TonightContext {
    var journal: PlayGoalJournal = .device
    var scope: PlayGoalScope = .personal
    var sample = false
    var readings: [PlanetReading] = []

    var roster: [String] {
        PlanetReading.rosterForPlanning(in: readings, at: .now).card?.roster?.names ?? []
    }

    func open() async throws -> TonightVisit {
        let reader = sample ? try sampleReader() : CatalogueReader.shared
        guard scope.role != nil else { return TonightVisit(reader: reader) }
        do {
            return TonightVisit(reader: reader, plan: try await journal.read(scope))
        } catch {
            try Task.checkCancellation()
            return TonightVisit(reader: reader, notice: String(localized: "Couldn’t open this planet’s plan. Check your saved counts and goals before acting."))
        }
    }

    private func sampleReader() throws -> CatalogueReader {
        func data(_ name: String) throws -> Data {
            guard let url = Bundle.main.url(forResource: name, withExtension: "json") else {
                throw CocoaError(.fileNoSuchFile)
            }
            return try Data(contentsOf: url)
        }
        let sample = try JSONSerialization.jsonObject(with: data("sample-tonight"))
        guard let tables = sample as? [String: Any] else { throw CocoaError(.fileReadCorruptFile) }
        var rows = try tables.mapValues { try JSONSerialization.data(withJSONObject: $0) }
        rows["datasets/islets"] = try data("sample-voyage-islets")
        rows["datasets/voyage-companions"] = try data("sample-voyage-companions")
        return CatalogueReader(sampleTables: rows)
    }
}

struct TonightVisit {
    let reader: CatalogueReader
    var plan: PlayGoals?
    var notice: String?
}

/// A submitted question is a snapshot. Editing the form clears its old answer, and a late
/// response can only fill the question that is still open.
struct TonightView: View {
    enum Topic {
        case dough, bonds, achievements

        var title: LocalizedStringKey {
            switch self {
            case .dough: return "Earn Dough tonight"
            case .bonds: return "Whose friendship first?"
            case .achievements: return "Close achievements"
            }
        }
    }

    private struct Question: Equatable {
        var conditions = CatchGuide.Question(hour: 22)
        var name = ""
        var count = ""
        var visits = false
        var levels: [String: String] = [:]

        var label: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
        var number: Int? { Int(count) }
        var valid: Bool {
            let validCount = count.isEmpty || (!label.isEmpty && (number ?? -1) >= 0)
            return validCount && (!label.isEmpty || levels.values.allSatisfy { $0.isEmpty || (Int($0) ?? -1) >= 0 })
        }
    }

    private enum Answer {
        case dough(DoughPlan, shopNotice: String?)
        case bonds(NeighborBonds.Answer)
        case achievements(AchievementGuide.Answer)
    }

    let context: TonightContext
    let topic: Topic
    @Environment(\.gameNames) private var gameNames
    @State private var draft = Question()
    @State private var request = Question()
    @State private var answer: Answer?
    @State private var notice: String?
    @State private var failure: String?
    @State private var attempt = 0
    @State private var editing = false
    @FocusState private var typing: Bool

    var body: some View {
        GuidePage(.tonight, title: topic.title) {
            if context.sample { Text("Sample planet · fictional tables for practice").font(.footnote) }
            if let notice { Text(notice).font(.footnote) }
            Section {
                DisclosureGroup(inputTitle, isExpanded: $editing) {
                    inputs
                    Button("Compare") {
                        typing = false
                        request = draft
                        editing = false
                        attempt += 1
                    }
                    .disabled(!draft.valid || (topic == .dough && !draft.label.isEmpty && draft.count.isEmpty))
                    if draft != Question() {
                        Button("Start again") {
                            typing = false
                            draft = Question()
                            request = draft
                            editing = false
                            attempt += 1
                        }
                    }
                }
            } footer: {
                Text("Your entries stay on this device and clear when you leave.")
            }
            if draft != request {
                Text("Tap Compare to check these entries.").font(.footnote)
            } else if let answer {
                results(answer)
            } else if let failure {
                Text(failure)
                Button("Try again") { attempt += 1 }
            } else {
                ProgressView("Checking the public tables…")
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Done") { typing = false } }
        }
        .onChange(of: editing) { open in
            if !open { draft = request }
        }
        .task(id: [gameNames.code, String(attempt)]) {
            await load(request)
        }
        .refreshable { await load(request) }
    }

    private var inputTitle: String {
        switch topic {
        case .dough: String(localized: "Conditions and counts")
        case .bonds: String(localized: "Check Bond Levels or a Neighbor")
        case .achievements: String(localized: "Check an achievement or count")
        }
    }

    @ViewBuilder private var inputs: some View {
        switch topic {
        case .dough:
            Picker("Region", selection: $draft.conditions.region) {
                Text("Any").tag(CatchGuide.Region?.none)
                ForEach(CatchGuide.Region.allCases, id: \.self) { Text($0.title(copy: .player)).tag(Optional($0)) }
            }
            Picker("Season", selection: $draft.conditions.season) {
                Text("Unsure").tag(CreatureGuide.Season?.none)
                ForEach(CreatureGuide.Season.allCases, id: \.self) { Text($0.displayTitle).tag(Optional($0)) }
            }
            Picker("Weather", selection: $draft.conditions.weather) {
                Text("Unsure").tag(CreatureGuide.Weather?.none)
                ForEach(CreatureGuide.Weather.allCases, id: \.self) { Text($0.displayTitle).tag(Optional($0)) }
            }
            Picker("In-game hour", selection: $draft.conditions.hour) {
                Text("Unsure").tag(Int?.none)
                ForEach(0..<24, id: \.self) { Text("\($0):00").tag(Optional($0)) }
            }
            TextField("Item name", text: $draft.name).focused($typing)
            countField(String(localized: "Units counted"))
            if !draft.label.isEmpty && draft.count.isEmpty { Text("Enter a count for this item or clear the name.") }
            Text("Enter a name and count to check one stack. Leave both blank to use saved counts.")
                .font(.footnote)
        case .bonds:
            TextField("Neighbor name", text: $draft.name).focused($typing)
                .onChange(of: draft.name) { _ in draft.count = "" }
            Text("Leave the name blank to compare your roster or browse listed rewards. Only enter a Bond Level you checked in Starcove.")
                .font(.footnote)
            if draft.label.isEmpty {
                Toggle("Start with the oldest saved visit", isOn: $draft.visits)
                ForEach(context.roster, id: \.self) { name in
                    NumberField(title: String(localized: "Bond Level · \(name)"), text: Binding(get: { draft.levels[name] ?? "" },
                        set: { draft.levels[name] = $0 }), typing: $typing)
                }
                if !draft.valid { Text("Use whole numbers of zero or more. Leave unchecked levels blank.") }
            } else {
                countField(String(localized: "Bond Level in Starcove"))
            }
        case .achievements:
            TextField("Achievement or goal", text: $draft.name).focused($typing)
                .onChange(of: draft.name) { _ in draft.count = "" }
            countField(String(localized: "Count in game"))
            Text("Leave the count blank to use saved evidence. Enter a count for one goal to check its next tier.")
                .font(.footnote)
        }
    }

    @ViewBuilder private func countField(_ label: String) -> some View {
        NumberField(title: label, text: $draft.count, typing: $typing)
        if !draft.valid { Text("Enter a name and a whole number of zero or more, or clear the count.") }
    }

    @ViewBuilder private func results(_ answer: Answer) -> some View {
        switch answer {
        case .dough(let plan, let shopNotice):
            Section {
                GuideAnswer("Prices per item · Keep needed catches and check unknown marks.") {
                    Text("Catch rates and the evening’s total are unknown.").font(.footnote)
                    if let shopNotice { Text(shopNotice).font(.footnote) }
                    lines(plan.notices)
                    lines(plan.conditions)
                }
            }
            // A row that names an item sets its name, its price and its place apart. A notice stays a sentence.
            section(String(localized: "Keep for your plans"), items: plan.holds)
            section(String(localized: "Check before selling"), items: plan.recounts, plan.checks)
            section(String(localized: "Sell spare stock"), items: plan.sales, plan.market)
            section(String(localized: "Dough from codes"), [plan.codes].compactMap { $0 })
            if plan.unavailable.contains("critter") {
                section(String(localized: "Catch"), [String(localized: "Catch prices unavailable. Check creatures in game.")])
            } else {
                section(String(localized: "Catch"), items: plan.catches)
            }
            if plan.unavailable.contains("forage") {
                section(String(localized: "Gather"), [String(localized: "Gathering prices unavailable. Check the game.")])
            } else {
                section(String(localized: "Gather"), items: plan.gathering)
            }
            if !plan.cooking.isEmpty {
                GuideSection("Cook instead") {
                    Text("Each dish uses the same spare stock. Choose between cooking and selling those ingredients.")
                    if plan.unavailable.contains("recipe") {
                        Text("Recipes unavailable. Check the recipe card before selling.")
                    } else {
                        if plan.unavailable.contains("cooking") { Text("Some dish prices are unavailable.") }
                        lines(plan.cooking)
                    }
                }
            }
        case .bonds(let comparison):
            Section {
                GuideAnswer(comparison.recommendation) {
                    lines(Array(comparison.context.dropFirst()))
                    lines(comparison.sources)
                }
            }
            let residents = comparison.visitOrder
            ForEach(residents.indices, id: \.self) { index in
                let resident = residents[index]
                Section {
                    Text(resident.name).font(.headline)
                    lines(resident.details)
                }
            }
            section(String(localized: "Check these names"), comparison.unmatched)
        case .achievements(let shortlist):
            Section {
                Text("Check earned tiers in game. An unknown gap means there’s no count to compare.")
                    .font(.footnote)
                lines(shortlist.notices)
                lines(shortlist.notes)
            }
            ForEach(shortlist.rows.indices, id: \.self) { index in
                let row = shortlist.rows[index]
                Section {
                    Text(row.title).font(.headline)
                    Text(row.details.withPlainDates)
                }
            }
        }
        if !context.sample {
            Section {
                switch topic {
                case .dough:
                    Link("Miracle Parade · Creatures", destination: CreatureGuide.creatureSource)
                case .bonds:
                    Link("Miracle Parade · Bond Levels", destination: URL(string: "https://miracleparade.com/data/bond-levels")!)
                case .achievements:
                    Link("Miracle Parade · Achievements", destination: AchievementGuide.source)
                }
            }
        }
    }

    @ViewBuilder private func section(_ title: String, items: [String] = [], _ rows: [String] = []) -> some View {
        if !items.isEmpty || !rows.isEmpty {
            GuideSection(title) {
                let money = GameMoney.name("Dough", language: gameNames.code)
                ForEach(items.indices, id: \.self) { index in GuideFactLine(items[index].withPlainDates, money: money) }
                lines(rows)
            }
        }
    }

    private func lines(_ rows: [String]) -> some View {
        ForEach(rows.indices, id: \.self) { index in Text(rows[index].withPlainDates) }
    }

    private func load(_ question: Question) async {
        answer = nil
        failure = nil
        notice = nil
        let language = gameNames.code
        do {
            let visit = try await context.open()
            let result = try await compare(question, visit: visit, language: language)
            try Task.checkCancellation()
            guard question == request else { return }
            notice = visit.notice
            answer = result
        } catch {
            if !Task.isCancelled, question == request { failure = PlayerError.message(error, fallback: "Couldn’t check this plan for tonight. Check the details and try again.") }
        }
    }

    private func compare(_ question: Question, visit: TonightVisit, language: String) async throws -> Answer {
        let now = Date.now
        switch topic {
        case .dough:
            var conditions = question.conditions
            conditions.language = language
            conditions.useHome(HomeGalaxy(plan: visit.plan, readings: context.readings))
            let counts = SaidStacks(counted: question.number.map { [HarvestStack(crop: question.label, quantity: $0)] } ?? [])
            var shop: HomeShopReading?
            var shopNotice: String?
            if context.scope.role != nil {
                do { shop = try await HomeShopReading.forJournal(sample: context.sample) }
                catch { shopNotice = String(localized: "Couldn’t read the home shop. Check current bids in game.") }
            }
            let priceTime = context.sample ? shop.map { max($0.observedAt, $0.board?.observedAt ?? $0.observedAt) } : nil
            let plan = try await visit.reader.doughPlan(plan: visit.plan, said: counts, question: conditions,
                                                        shop: shop, priceTime: priceTime ?? now, at: now, presentation: .player)
            return .dough(plan, shopNotice: shopNotice)
        case .bonds:
            let reports: [MoveInProgress]
            if question.label.isEmpty {
                reports = question.levels.compactMap { name, text in
                    Int(text).map { MoveInProgress(neighbor: name, bond: $0, observedAt: now) }
                }
            } else {
                reports = question.number.map { [MoveInProgress(neighbor: question.label, bond: $0, observedAt: now)] } ?? []
            }
            let comparison = try await NeighborBonds.compare(neighbor: question.label.isEmpty ? nil : question.label,
                neglected: question.visits && question.label.isEmpty, progress: reports, language: language,
                readings: context.readings, plan: visit.plan, reader: visit.reader, now: now, copy: .player)
            return .bonds(comparison)
        case .achievements:
            let shortlist = try await AchievementGuide.shortlist(query: question.label, count: question.number,
                language: language, readings: context.readings, plan: visit.plan, reader: visit.reader, at: now)
            return .achievements(shortlist)
        }
    }
}
