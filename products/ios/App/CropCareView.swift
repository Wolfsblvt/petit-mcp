import PlanetCore
import SwiftUI

struct CropCareView: View {
    @Environment(\.gameNames) private var gameNames
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    let sample: Bool
    @State private var guide: FarmingGuide?
    @State private var table: CropTable?
    @State private var grade = FarmingGuide.Grade.regular
    @State private var crop = ""
    @State private var skill = ""
    @State private var watered: Bool?
    @State private var pests: Bool?
    @State private var draft: PlayGoal?
    @State private var goalMoment: GoalMoment?
    @State private var saved: String?
    @State private var attempt = 0
    @State private var failure: String?

    private var level: Int? {
        guard let n = Int(skill), n > 0 else { return nil }
        return n
    }

    var body: some View {
        GuidePage(.growing, title: "Crop care") {
            NavigationLink("What should I plant?") {
                PlantingView(journal: journal, scope: scope, sample: sample)
            }
            NavigationLink("Plan a Crown bed") {
                CropFieldPlanView(crop: crop, grade: grade, skill: level, watered: watered, pests: pests,
                                  journal: journal, scope: scope, sample: sample, sampleGuide: sample ? guide : nil)
                    .id(scope)
            }
            if !sample {
                NavigationLink("Upcoming crop rotations") { GameCalendarView() }
            }
            if let guide {
                let plan = guide.plan(grade: grade, skill: level, watered: watered, pests: pests, crop: crop, prose: .player)
                Section {
                    if let table {
                        Picker("Crop", selection: $crop) {
                            Text("Any crop").tag("")
                            ForEach(table.namesAsShown, id: \.self) { Text(table.cropName($0)).tag($0) }
                        }
                        if grade != .stunted, !crop.isEmpty, let stages = table.growthStages(of: crop) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(table.cropName(crop)) · growth stages: \(stages)").bold()
                                Text("Water it in every growth stage.")
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("crop-watering")
                        }
                    }
                    Picker("Target grade", selection: $grade) {
                        ForEach(FarmingGuide.Grade.allCases, id: \.self) { item in
                            Text(item.title(.player)).tag(item)
                        }
                    }
                    TextField("Farming Skill (optional)", text: $skill).keyboardType(.numberPad)
                    if !skill.isEmpty && level == nil { Text("Use a whole level starting at 1.") }
                    if grade != .stunted {
                        condition(String(localized: "Watered this stage?"), value: $watered)
                        condition(String(localized: "Pests present?"), value: $pests)
                    }
                } header: {
                    GuideHeading(sample ? String(localized: "Sample plot") : String(localized: "Your plot"))
                }
                lines(String(localized: "Care now"), plan.care)
                Section {
                    Text(plan.target.joined(separator: "\n"))
                    if let table, !crop.isEmpty {
                        Text(table.details(for: crop, grade: grade, currency: GameMoney.name("Dough", language: gameNames.code),
                                           prose: .player).joined(separator: "\n"))
                    }
                    Button("Plan a plot check") {
                        let growth = grade.title(.player)
                        var goal = PlayGoal(title: crop.isEmpty ? String(localized: "Check the plot for \(growth) growth")
                                                : String(localized: "Check the \(crop) plot for \(growth) growth"))
                        // Water and pest reports can be obsolete by the time the player starts the visit.
                        let source = sample ? String(localized: "Sample plot") : String(localized: "Miracle Parade · Check the current growth stage in game.")
                        let savedTarget = guide.plan(grade: grade, skill: level, watered: watered, pests: pests, crop: crop).target
                        goal.setNote((savedTarget + [source]).joined(separator: "\n"))
                        draft = goal
                    }
                    if let saved { Text("In your plan · \(saved)").foregroundStyle(.secondary) }
                } header: { GuideHeading("Growing conditions") }
                if let table, !table.names.isEmpty {
                    NavigationLink("Plan seed shopping") {
                        SeedShoppingView(table: table, sample: sample, journal: journal, scope: scope,
                                         counts: crop.isEmpty ? [:] : [crop: "1"])
                    }
                }
                lines(String(localized: "Next skill level"), plan.nextLevel)
                lines(String(localized: "Fertilizers at your level"), plan.fertilizers)
                lines(String(localized: "Yield thresholds"), plan.yieldSteps)
                lines(String(localized: "Pest risk thresholds"), plan.pestRiskSteps)
                Section {
                    Text(FarmingGuide.coverage(.player))
                    if !plan.yieldSteps.isEmpty || !plan.pestRiskSteps.isEmpty { Text(FarmingGuide.thresholdCoverage(.player)) }
                    if !sample {
                        Link("Miracle Parade · Farming", destination: FarmingGuide.source)
                        if table != nil { Link("Crops and seeds", destination: CropTable.source) }
                    }
                }
            }
            if let failure {
                Text(failure)
                Button("Try again") { attempt += 1 }
            } else if guide == nil || table == nil {
                ProgressView(guide == nil ? String(localized: "Reading farming conditions…") : String(localized: "Reading seed details…"))
            }
        }
        .scrollDismissesKeyboard(.immediately)
        .task(id: [String(attempt), gameNames.code]) {
            failure = nil
            do {
                if sample { guide = try Self.example("sample-farming") }
                else {
                    let result = try await FarmingGuide.load(language: gameNames.code)
                    try Task.checkCancellation()
                    guide = result
                }
                if sample { table = try Self.sampleSeeds() }
                else { table = try await CropTable.load(language: gameNames.code) }
            } catch {
                if !Task.isCancelled {
                    failure = PlayerError.message(error, fallback: "Couldn’t load seed and grade details. Try again when you’re online.")
                }
            }
        }
        .goalMomentOffer($goalMoment, in: scope)
        .sheet(item: $draft) { item in
            PlayGoalEditor(goal: item, existing: false, journal: journal, scope: scope, sample: sample,
                           onFinish: { goalMoment = $0 },
                           save: { edited in
                               _ = try await journal.save(edited, in: scope)
                               saved = edited.title
                           }, delete: {})
        }
    }

    static func sampleSeeds() throws -> CropTable { try example("sample-seeds") }

    private static func example<T: Decodable>(_ name: String) throws -> T {
        guard let file = Bundle.main.url(forResource: name, withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        return try JSONDecoder().decode(T.self, from: Data(contentsOf: file))
    }

    private func condition(_ title: String, value: Binding<Bool?>) -> some View {
        VStack(alignment: .leading) {
            Text(title)
            Picker(title, selection: value) {
                Text("Unsure").tag(Bool?.none)
                Text("Yes").tag(Optional(true))
                Text("No").tag(Optional(false))
            }
            .pickerStyle(.segmented)
        }
    }

    @ViewBuilder private func lines(_ heading: String, _ details: [String]) -> some View {
        if !details.isEmpty {
            GuideSection(heading) {
                ForEach(details.indices, id: \.self) { index in Text(details[index]) }
            }
        }
    }
}

/// Also opened from the shop page, which reads the seed table itself.
struct SeedShoppingView: View {
    @Environment(\.gameNames) private var gameNames
    let table: CropTable
    let sample: Bool
    let journal: PlayGoalJournal
    let scope: PlayGoalScope
    @State private var plan: PlayGoals?
    @State private var balanceUnavailable = false
    @State var counts: [String: String]
    @State private var budget = ""
    @FocusState private var typing: Bool

    private var estimate: SeedEstimate {
        let funds = Int(budget)
        if !budget.isEmpty && (funds ?? -1) < 0 { return .init(lines: [String(localized: "Enter a whole Dough budget of zero or more.")]) }
        var order: [String: Int] = [:]
        for (crop, text) in counts where !text.isEmpty {
            guard let count = Int(text), count > 0 else { return .init(lines: [String(localized: "Use a positive whole number for \(crop) or clear the field.")]) }
            order[crop] = count
        }
        if order.isEmpty { return .init(lines: [String(localized: "Enter seed quantities below. Leave other crops blank.")]) }
        let saved = plan?.dough.flatMap { $0.observedAt <= Date.now ? $0 : nil }
        return table.seedEstimate(order, availableDough: funds ?? saved?.quantity,
                                  currency: GameMoney.name("Dough", language: gameNames.code),
                                  doughCounts: budget.isEmpty ? plan?.doughCounts ?? [] : [],
                                  dateLabel: { $0.formatted() }, copy: .player)
    }

    var body: some View {
        let result = estimate
        GuidePage(.growing, title: "Seed shopping") {
            GuideSection(sample ? String(localized: "Sample shopping list") : String(localized: "Your shopping list")) {
                TextField("Dough available (optional)", text: $budget)
                    .keyboardType(.numberPad).focused($typing)
                if let plan {
                    DoughBalanceRow(journal: journal, scope: scope, count: plan.dough) { self.plan = $0 }
                    if !budget.isEmpty && plan.dough != nil {
                        Text("Using the trip budget. Clear it to use your saved balance.").font(.footnote)
                    } else if plan.dough != nil {
                        Text("Using your last count. Check it in game before buying.").font(.footnote)
                    }
                } else if balanceUnavailable {
                    Text("Couldn’t open your saved balance. Enter a trip budget to compare prices.")
                }
                let lines = result.lines
                ForEach(lines.indices, id: \.self) { i in
                    Text(lines[i]).font(i == 0 ? .headline : .body).textSelection(.enabled)
                }
                if let gap = result.fundingGap, plan != nil {
                    NavigationLink("Find \(gap) Dough in my crop bag") {
                        CropBagView(journal: journal, scope: scope, sample: sample, seedGap: gap)
                    }
                }
            }
            if !result.options.isEmpty {
                GuideSection("Change one quantity to fit") {
                    ForEach(result.options, id: \.crop) { option in
                        Button(result.label(for: option, copy: .player)) {
                            typing = false
                            counts[option.crop] = option.quantity == 0 ? nil : String(option.quantity)
                        }
                    }
                }
            }
            if let mix = result.mix {
                GuideSection("Keep the most crop types") {
                    Text(result.summary(of: mix, copy: .player))
                    Button("Try this smaller list") {
                        typing = false
                        counts = mix.crops.mapValues { String($0) }
                    }
                }
            }
            GuideSection("Seeds to buy") {
                ForEach(table.namesAsShown, id: \.self) { name in
                    HStack {
                        Text(table.cropName(name))
                        Spacer()
                        TextField("Quantity", text: Binding(get: { counts[name] ?? "" }, set: { counts[name] = $0 }))
                            .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                            .accessibilityLabel("Seeds for \(table.cropName(name))").focused($typing)
                    }
                }
            }
            Section {
                Text("Quantities and the trip budget clear when you leave. Shopping estimates never spend Dough.")
                if !sample { Link("Miracle Parade · Crops and seeds", destination: CropTable.source) }
            }
        }
        .task(id: scope.role) {
            guard scope.role != nil else { return }
            do { plan = try await journal.read(scope) }
            catch { balanceUnavailable = true }
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) { Spacer(); Button("Done") { typing = false } }
        }
    }
}
