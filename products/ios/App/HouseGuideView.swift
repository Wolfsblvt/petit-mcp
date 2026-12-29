import PlanetCore
import SwiftUI

/// A public house ladder with an optional, device-local comparison from one play plan.
struct HouseGuideView: View {
    let planets: [FirstMoveView.Planet]
    let initial: FirstMoveView.Planet?
    let files: DeviceJournal
    let cards: DeviceJournal

    @Environment(\.gameNames) private var gameNames
    @State private var choices: [PlanetChoice] = []
    @State private var selectedScope = PlayGoalScope.personal
    @State private var picked: [PlayGoalScope: String] = [:]
    @State private var local: LocalContext?
    @State private var scopesUnavailable = false
    @State private var guide: GuideReading?
    @State private var loadFailed = false
    @State private var attempt = 0
    @State private var draft: GoalDraft?
    @State private var saved: GoalDraft?

    private struct PlanetChoice: Identifiable {
        let id: PlayGoalScope
        let title: String
    }

    private struct LocalContext {
        let scope: PlayGoalScope
        let plan: PlayGoals?
        let notes: [MemoryPage]
    }

    private struct GuideReading {
        let language: String
        let houses: [BiggerProject.House]
        let savedAt: Date?
    }

    private struct GoalDraft: Identifiable {
        let goal: PlayGoal
        let scope: PlayGoalScope
        var id: UUID { goal.id }
    }

    private var plan: PlayGoals? { local?.scope == selectedScope ? local?.plan : nil }

    var body: some View {
        GuidePage(.reference, title: "What does the next house cost?") {
            if let guide, guide.language == gameNames.code {
                if guide.houses.isEmpty {
                    Text("The public guide doesn’t list any houses.")
                } else {
                    ladder(guide)
                }
            } else if loadFailed {
                Section {
                    Text("Couldn’t open the public house guide. Try again when you’re online.")
                    Button("Try again") { attempt += 1 }
                }
            } else {
                ProgressView("Opening the public house guide…")
            }
        }
        .task(id: [gameNames.code, String(attempt)]) { await loadGuide(language: gameNames.code) }
        .task(id: planets) { await loadChoices() }
        .task(id: selectedScope) { await loadLocal(selectedScope) }
        .sheet(item: $draft) { item in
            PlayGoalEditor(goal: item.goal, existing: false, journal: .device, scope: item.scope, sample: false,
                           onFinish: { _ in }, save: { edited in
                               let plan = try await PlayGoalJournal.device.save(edited, in: item.scope)
                               if selectedScope == item.scope, let local, local.scope == item.scope {
                                   self.local = LocalContext(scope: item.scope, plan: plan, notes: local.notes)
                               }
                               saved = GoalDraft(goal: edited, scope: item.scope)
                           }, delete: {})
        }
    }

    @ViewBuilder private func ladder(_ guide: GuideReading) -> some View {
        let houses = guide.houses
        let recorded = recordedHouse(in: houses)
        let currentID = picked[selectedScope] ?? recorded?.id
        let current = houses.firstIndex { $0.id == currentID }
        let next = current.map { houses.index(after: $0) }
        let upgrade = next.flatMap { houses.indices.contains($0) ? houses[$0] : nil }

        Section {
            if let upgrade {
                GuideAnswer(String(localized: "Up next: \(upgrade.name)")) {
                    houseDetails(upgrade, compare: true)
                }
                .accessibilityIdentifier("house-next")
            } else if current != nil {
                GuideAnswer("You’re at the largest house in the guide.")
                    .accessibilityIdentifier("house-last")
            }
            if !choices.isEmpty {
                Picker("Play plan", selection: $selectedScope) {
                    Text("Personal play plan").tag(PlayGoalScope.personal)
                    ForEach(choices) { choice in Text(choice.title).tag(choice.id) }
                }
            }
            Menu {
                Button("I’m not sure") { picked[selectedScope] = "" }
                ForEach(houses) { house in
                    Button(house.name) { picked[selectedScope] = house.id }
                }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Your current house")
                    if let current { Text(houses[current].name).font(.headline) }
                    else { Text("Choose a house").font(.headline) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityIdentifier("house-current-picker")
            if picked[selectedScope] == nil, recorded != nil {
                Text("From your journal. Change it if you’ve moved.").font(.footnote)
            }
            if scopesUnavailable || (local?.scope == selectedScope && plan == nil) {
                Text("Some saved play plan details couldn’t be opened.").font(.footnote)
            }
            if let upgrade, upgrade.costs.contains(where: { $0.checklistItem != nil }) {
                Button("Make this a goal") { makeGoal(upgrade, guide: guide) }
                    .buttonStyle(GuideMainButtonStyle())
                    .accessibilityIdentifier("house-make-goal")
            }
            if let saved, saved.scope == selectedScope {
                Text("Saved to your play plan: \(saved.goal.title)").font(.footnote)
                NavigationLink {
                    GoalShoppingView(journal: .device, scope: saved.scope, sample: false) { _ in }
                } label: {
                    GuideLinkLabel("Shopping list", symbol: "basket")
                }
                .accessibilityIdentifier("house-shopping-list")
            }
        }

        GuideSection("All houses") {
            ForEach(houses) { house in
                VStack(alignment: .leading, spacing: 5) {
                    Text(house.name).font(.headline).accessibilityAddTraits(.isHeader)
                    houseDetails(house, compare: false)
                }
            }
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("Details the public guide leaves out are unknown.")
                if let date = guide.savedAt {
                    let stamp = date.formatted(.dateTime.locale(PlayerLanguage.locale))
                    Text("Saved reference from \(stamp).")
                }
                Link("Source: Miracle Parade", destination: ReferenceTable.source("upgrades"))
            }
        }
    }

    @ViewBuilder private func houseDetails(_ house: BiggerProject.House, compare: Bool) -> some View {
        if house.costs.isEmpty {
            Text("Price not listed").foregroundStyle(.secondary)
        }
        ForEach(Array(house.costs.enumerated()), id: \.offset) { _, cost in
            VStack(alignment: .leading, spacing: 3) {
                let amount = cost.quantity.formatted(.number.locale(PlayerLanguage.locale))
                Text("\(amount) \(cost.name)").font(.headline).monospacedDigit()
                if compare, let plan {
                    if cost.isDough, let wallet = plan.dough {
                        walletComparison(wallet, cost: cost, plan: plan)
                    } else if !cost.isDough, let item = cost.checklistItem,
                              !plan.ingredientBag.isEmpty || !plan.cropBag.isEmpty {
                        Text(item.comparison(in: plan, copy: .player)).font(.footnote)
                    }
                }
            }
        }
        if house.hasUnlistedCost, !house.costs.isEmpty {
            Text("Some costs are unlisted.").font(.footnote)
        }
        if let unlock = house.unlock { Text(unlock) }
        if let days = house.days {
            if days == 1 { Text("Build time: 1 day") }
            else {
                let amount = days.formatted(.number.locale(PlayerLanguage.locale))
                Text("Build time: \(amount) days")
            }
        }
        if let interior = house.interior { Text(interior).foregroundStyle(.secondary) }
        if let storage = house.storage {
            let amount = storage.formatted(.number.locale(PlayerLanguage.locale))
            Text("Storage: \(amount)").foregroundStyle(.secondary)
        }
    }

    private func walletComparison(_ wallet: BagCrop, cost: BiggerProject.House.Cost, plan: PlayGoals) -> some View {
        let amount = wallet.quantity.formatted(.number.locale(PlayerLanguage.locale))
        let date = wallet.observedAt.formatted(.dateTime.locale(PlayerLanguage.locale))
        return VStack(alignment: .leading, spacing: 3) {
            Text("Wallet: \(amount) \(cost.name) counted on \(date)")
            if let warning = plan.countWarning(wallet, ingredientID: wallet.itemID, ingredientName: wallet.name, copy: .player) {
                Text(warning)
            } else if wallet.quantity < cost.quantity {
                let gap = (cost.quantity - wallet.quantity).formatted(.number.locale(PlayerLanguage.locale))
                Text("Your saved count is \(gap) short.")
            } else {
                Text("Your saved count covers this price.")
            }
        }
        .font(.footnote)
    }

    private func recordedHouse(in houses: [BiggerProject.House]) -> BiggerProject.House? {
        guard let local, local.scope == selectedScope else { return nil }
        for page in local.notes {
            let words = page.correction ?? [page.title, page.playerText].joined(separator: "\n")
            if let house = BiggerProject.House.owned(in: words, among: houses) { return house }
        }
        return nil
    }

    private func loadGuide(language: String) async {
        loadFailed = false
        do {
            let reading = try await CatalogueReader.shared.houseGuide(language: language)
            try Task.checkCancellation()
            guide = GuideReading(language: language, houses: reading.houses, savedAt: reading.savedAt)
        } catch {
            guard !Task.isCancelled else { return }
            loadFailed = true
        }
    }

    private func loadChoices() async {
        let names = await FirstMoveView.Planet.savedNames(for: planets, files: files, cards: cards)
        var available: [PlanetChoice] = []
        var preferred: PlayGoalScope?
        var unavailable = false
        for planet in planets {
            guard !Task.isCancelled else { return }
            do {
                let journal = planet.origin == .planetCard ? cards : files
                let scope = PlayGoalScope(journalID: try await journal.journalID(), role: planet.role)
                available.append(PlanetChoice(id: scope, title: planet.displayTitle(named: names[planet])))
                if planet == initial { preferred = scope }
            } catch {
                unavailable = true
            }
        }
        guard !Task.isCancelled else { return }
        if choices.isEmpty, let first = preferred ?? (available.count == 1 ? available.first?.id : nil),
           picked[selectedScope] == nil, draft == nil, saved == nil {
            selectedScope = first
        }
        choices = available
        scopesUnavailable = unavailable
    }

    private func loadLocal(_ scope: PlayGoalScope) async {
        async let plan = try? PlayGoalJournal.device.read(scope)
        async let notes = try? MemoryBook.device.pages(in: scope)
        let (savedPlan, savedNotes) = await (plan, notes)
        let pages = (savedNotes ?? []).filter { !$0.isIdea }.sorted { $0.date > $1.date }
        guard !Task.isCancelled else { return }
        local = LocalContext(scope: scope, plan: savedPlan, notes: pages)
    }

    private func makeGoal(_ house: BiggerProject.House, guide: GuideReading) {
        let source = ReferenceTable.source("upgrades")
        var goal = PlayGoal(title: String(localized: "Move into \(house.name)"))
        var detail = [house.unlock].compactMap { $0 }
        if house.hasUnlistedCost { detail.append(String(localized: "Some costs are unlisted.")) }
        goal.setNote(detail.joined(separator: "\n"))
        goal.setup = SavedSetup(capturedAt: nil, items: house.costs.compactMap(\.checklistItem),
                               referenceURL: source, referenceReadAt: guide.savedAt ?? .now, referenceName: house.id)
        draft = GoalDraft(goal: goal, scope: selectedScope)
    }
}
