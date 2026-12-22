import Combine
import PlanetCore
import PlanetTools
import SwiftUI

/// Freeze the visit the player opened, excluding estimates for goals already finished or removed.
struct VisitQuestion {
    let lowestFavorFirst: Bool
    let minutes: Int?
    let collectionFocus: CollectionFocus?
    let skipped: [String]
    let reserveGoalIDs: [String]?
    let firstGoalID: String?
    let estimates: [String: Int]
    let summary: String

    init(plan: PlayGoals, minutes: Int?, skipping ids: Set<UUID>, estimates: [UUID: Int],
         firstGoalID: UUID?, collectionFocus: CollectionFocus?, reserving reserved: Set<UUID>, lowestFavorFirst: Bool) {
        self.lowestFavorFirst = lowestFavorFirst
        self.minutes = minutes ?? plan.minutes
        self.collectionFocus = collectionFocus
        let open = plan.goals.filter { $0.isOpen }
        let deferred = open.filter { ids.contains($0.id) }
        skipped = deferred.map { $0.id.uuidString }
        let held = plan.openPackingGoals.filter { reserved.contains($0.id) }
        reserveGoalIDs = held.isEmpty ? nil : held.map { $0.id.uuidString }
        var times: [String: Int] = [:]
        var lines: [String] = []
        let preferred = open.first { $0.id == firstGoalID && !ids.contains($0.id) }
        self.firstGoalID = preferred?.id.uuidString
        if let preferred { lines.append("Try “\(preferred.title)” first if it fits.") }
        if lowestFavorFirst { lines.append("For an extra Neighbor visit, suggest the lowest recorded favor first.") }
        if let collectionFocus {
            lines.append(collectionFocus == .leastComplete
                         ? "Try my least explored Omnidex category this visit."
                         : "Try the Omnidex category closest to finishing this visit.")
        }
        if !deferred.isEmpty { lines.append("Skip for this visit: " + deferred.map(\.title).joined(separator: ", ")) }
        if !held.isEmpty { lines.append("Keep supplies even if skipped: " + held.map(\.title).joined(separator: ", ")) }
        for goal in open where !ids.contains(goal.id) {
            if let time = estimates[goal.id] {
                times[goal.id.uuidString] = time
                lines.append("Allow \(time) min for “\(goal.title)” this visit.")
            }
        }
        self.estimates = times
        summary = lines.joined(separator: "\n")
    }

    var draft: String {
        let time = minutes.map { " I have \($0) minutes." } ?? ""
        return "What should I do first?\(time)" + (summary.isEmpty ? "" : "\n" + summary)
    }
}

struct FirstMoveView: View {
    struct Planet: Hashable {
        let origin: DeviceJournal.Origin
        let role: PlanetReading.Role

        var title: String {
            let source = origin == .planetCard ? "Planet Card" : "Files"
            return "Planet \(role.uid) · \(role.server) · \(source)"
        }

        func displayTitle(named name: String?) -> String {
            guard let name else { return title }
            return "\(name) · \(title)"
        }

        /// Read private labels from each choice's own journal, independently of opening a plan.
        static func savedNames(for planets: [Self], files: DeviceJournal, cards: DeviceJournal) async -> [Self: String] {
            var names: [Self: String] = [:]
            for planet in planets {
                if Task.isCancelled { break }
                let journal = planet.origin == .planetCard ? cards : files
                names[planet] = try? await journal.latest(for: planet.role)?.planetName
            }
            return names
        }
    }

    private let goals: PlayGoalJournal
    private let sample: Bool
    private let readings: @MainActor (Planet?) async throws -> (PlayGoalScope, [PlanetReading])
    private let planets: [Planet]
    private let initialGoalID: UUID?
    private let cardJournal: DeviceJournal?
    private let cardsChanged: (([PlanetReading]) -> Void)?
    private let inBook: Bool
    private let planChanged: (() -> Void)?
    private let openReadingStatus: (() -> Void)?
    private let loadPlanetNames: @MainActor () async -> [Planet: String]
    @State private var planetNames: [Planet: String] = [:]
    @State private var planet: Planet?
    @State private var visitMinutes = ""
    @FocusState private var editingMinutes: Bool
    @Environment(\.dynamicTypeSize) private var timeTextSize
    @ScaledMetric(relativeTo: .body) private var minutesFieldWidth: CGFloat = 48

    init(files: DeviceJournal, cards: DeviceJournal, planets: [Planet], initial: Planet?, minutes: String = "",
         inBook: Bool = false, planChanged: (() -> Void)? = nil, openReadingStatus: (() -> Void)? = nil) {
        goals = .device
        sample = false
        initialGoalID = nil
        cardJournal = cards
        cardsChanged = nil
        self.inBook = inBook
        self.planChanged = planChanged
        self.openReadingStatus = openReadingStatus
        loadPlanetNames = { await Planet.savedNames(for: planets, files: files, cards: cards) }
        readings = { choice in
            guard let choice else { return (.personal, []) }
            let journal = choice.origin == .planetCard ? cards : files
            let scope = PlayGoalScope(journalID: try await journal.journalID(), role: choice.role)
            return (scope, try await journal.readings(for: choice.role))
        }
        self.planets = planets
        _planet = State(initialValue: initial)
        _visitMinutes = State(initialValue: minutes)
    }

    /// Stay in the open timeline, including its in-memory sample journal.
    init(goals: PlayGoalJournal, scope: PlayGoalScope, cards: [PlanetReading], sample: Bool, firstGoalID: UUID? = nil,
         cardJournal: DeviceJournal? = nil, cardsChanged: (([PlanetReading]) -> Void)? = nil) {
        self.goals = goals
        self.sample = sample
        initialGoalID = firstGoalID
        planets = []
        self.cardJournal = cardJournal
        self.cardsChanged = cardsChanged
        inBook = false
        planChanged = nil
        openReadingStatus = nil
        loadPlanetNames = { [:] }
        readings = { _ in
            guard let cardJournal, let role = scope.role else { return (scope, cards) }
            return (scope, try await cardJournal.readings(for: role))
        }
        _visitMinutes = State(initialValue: sample ? "15" : "")
    }

    var body: some View {
        let connected = planets.isEmpty || planet?.origin == .planetCard ? cardJournal : nil
        FirstMoveDetails(goals: goals, sample: sample, readings: { try await readings(planet) },
                         initialGoalID: initialGoalID, cardJournal: connected, cardsChanged: cardsChanged,
                         inBook: inBook, planChanged: planChanged, openReadingStatus: openReadingStatus,
                         visitMinutes: $visitMinutes) { savedMinutes in
            Section {
                if !planets.isEmpty {
                    Picker("Plan", selection: $planet) {
                        Text("My device plan").tag(nil as Planet?)
                        ForEach(planets, id: \.self) { choice in
                            Text(choice.displayTitle(named: planetNames[choice])).tag(Optional(choice))
                        }
                    }
                    .accessibilityIdentifier("first-move-plan-picker")
                }
                if inBook {
                    bookTime(savedMinutes: savedMinutes)
                        .listRowBackground(Color.clear)
                } else {
                    LabeledContent("Minutes for this visit") {
                        TextField("Minutes for this visit", text: $visitMinutes, prompt: Text("Optional"))
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.numberPad).focused($editingMinutes)
                    }
                }
            } footer: {
                Text(sample ? "Practice on the sample planet. Leaving the planet discards these changes."
                            : "Leave the time empty to use this plan’s saved budget.")
            }
        }
        .id(planet)
        .task(id: planets) {
            let names = await loadPlanetNames()
            if !Task.isCancelled { planetNames = names }
        }
        .navigationTitle(inBook ? "Today" : (sample ? "Sample visit" : "First move"))
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Button("Clear minutes") { visitMinutes = "" }
                    .disabled(visitMinutes.isEmpty)
                Spacer()
                Button("Done") { editingMinutes = false }
            }
        }
    }

    private func bookTime(savedMinutes: Int?) -> some View {
        let layout = timeTextSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            Text("I have").font(.system(.title3, design: .rounded).weight(.semibold))
            HStack(spacing: 5) {
                TextField("Minutes for this visit", text: $visitMinutes,
                          prompt: Text(savedMinutes.map(String.init) ?? "—").foregroundColor(OrbitPalette.honeyInk))
                    .accessibilityLabel("Minutes for this visit")
                    .accessibilityIdentifier("Minutes for this visit")
                    .monospacedDigit()
                    .multilineTextAlignment(.trailing)
                    .frame(width: minutesFieldWidth)
                    .keyboardType(.numberPad)
                    .focused($editingMinutes)
                Text("min").accessibilityHidden(true)
                Menu {
                    ForEach([5, 15, 30], id: \.self) { minutes in
                        Button("\(minutes) minutes") {
                            editingMinutes = false
                            visitMinutes = String(minutes)
                        }
                    }
                    Button("Use the saved time") {
                        editingMinutes = false
                        visitMinutes = ""
                    }
                    .disabled(visitMinutes.isEmpty)
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(OrbitPalette.honeyInk)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Quick visit times")
            }
            .foregroundStyle(OrbitPalette.honeyInk)
            .padding(.leading, 7)
            .background(OrbitPalette.honey, in: RoundedRectangle(cornerRadius: 12))
        }
    }
}

private struct FirstMoveDetails<Controls: View>: View {
    let goals: PlayGoalJournal
    let sample: Bool
    let readings: @MainActor () async throws -> (PlayGoalScope, [PlanetReading])
    let initialGoalID: UUID?
    let cardJournal: DeviceJournal?
    let cardsChanged: (([PlanetReading]) -> Void)?
    let inBook: Bool
    let planChanged: (() -> Void)?
    let openReadingStatus: (() -> Void)?
    @Binding var visitMinutes: String
    @ViewBuilder let controls: (Int?) -> Controls
    private struct Visit {
        let scope: PlayGoalScope
        let readings: [PlanetReading]
        let progress: OmnidexProgress?
        var plan: PlayGoals
        var rosterCard: PlanetReading? { readings.first { $0.roster != nil } }
        var usesShop: Bool { scope == .personal ? !plan.watches.isEmpty : !plan.cropBag.isEmpty }
    }

    @State private var saved: Visit?
    @State private var visitFocus: CollectionFocus?
    @State private var lowestFavorFirst = false
    @State private var skipped: Set<UUID> = []
    @State private var reserveGoalIDs: Set<UUID> = []
    @State private var firstGoalID: UUID?
    @State private var unavailableChoice = false
    @State private var choosingFirst = false
    @State private var estimates: [UUID: Int] = [:]
    @State private var estimating: (goal: PlayGoal, resume: Bool)?
    @State private var duration = ""
    @State private var editing: PlayGoal?
    @State private var finished: (goal: PlayGoal, before: String, after: String)?
    @State private var updating = false
    @State private var changeFailed = false
    @State private var shop: HomeShopReading?
    @ObservedObject private var foregroundMarket = ForegroundMarket.shared
    @State private var shopFailed = false
    @State private var readingShop = false
    @State private var failed = false
    @State private var attempt = 0
    @Environment(\.scenePhase) private var phase
    @AppStorage(BackgroundReadings.foregroundCardRevisionKey) private var foregroundCardRevision: String?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var checkingCard = false
    @State private var cardCheckMessage: String?
    @State private var changingSteps = false
    @State private var inlineStep: PersonalVisitStep?
    @State private var sheetStep: PersonalVisitStep?
    @State private var stepFailed = false
    @State private var visitClock = Date.now

    @ViewBuilder private func priceTargets(_ saved: Visit, at now: Date, lead: String?) -> some View {
        if saved.scope == .personal, let shop, let end = shop.endsAt {
            let hits = saved.plan.watches.compactMap { watch -> (PriceWatch, MarketAdvice)? in
                let result = watch.evaluate(shop, at: now)
                return result.reached ? (watch, result.advice) : nil
            }
            if !hits.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    if let lead { Text(lead).font(.headline) }
                    ForEach(hits, id: \.0.id) { watch, advice in
                        Text(watch.label).font(.headline)
                        MarketAdviceView(advice: advice)
                    }
                    let travel = hits.contains { $0.1.visitCode != nil }
                    Text("Period ends " + (travel ? shop.comparisonEnd ?? end : end).formatted()).font(.subheadline)
                    Text("Shop observed " + shop.observedAt.formatted()).font(.footnote)
                    Text("Check the bid in game. This shop has no planet ID.").font(.footnote)
                }
            }
        }
    }

    @ViewBuilder private func marketReading(at now: Date) -> some View {
        if let saved, showsMarket(for: saved) {
            Section("Market for this visit") {
                if let shop {
                    LabeledContent("Observed", value: shop.observedAt.formatted())
                    Text(shop.period(at: now)).font(.footnote).foregroundStyle(.secondary)
                    ForEach(shop.unavailableBoards ?? [], id: \.self) { board in
                        Text(board.title + " was unavailable during this read.").font(.footnote).foregroundStyle(.secondary)
                    }
                    if shop.board != nil, let end = shop.comparisonEnd, now >= end {
                        Text("The saved buyer comparison has ended. Read the crop board with the home bids before traveling.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } else {
                    Text(shopFailed ? "Couldn’t open the saved shop display." : "No home bids saved on this device.")
                        .font(.footnote).foregroundStyle(.secondary)
                    if inBook {
                        Text("Open Starmigo to read home prices and the current buyer board.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Button("Read current Starmigo prices") { readingShop = true }
            }
        }
    }

    private func showsMarket(for visit: Visit) -> Bool {
        !sample && (visit.usesShop || (inBook && visit.scope.role != nil))
    }

    @ViewBuilder private var planetReading: some View {
        if let cardJournal, let saved, let role = saved.scope.role, let latest = saved.readings.first {
            Section("Planet Card for this visit") {
                LabeledContent("Observed", value: latest.observedAt.formatted())
                if checkingCard {
                    ProgressView("Checking Planet Card…")
                } else if let cardCheckMessage {
                    Text(cardCheckMessage).font(.footnote).foregroundStyle(.secondary)
                }
                RefreshPlanetCardButton(journal: cardJournal, role: role) { cards in
                    applyCardReadings(cards, scope: saved.scope, role: role)
                }
            }
        }
    }

    private func applyCardReadings(_ cards: [PlanetReading], scope: PlayGoalScope, role: PlanetReading.Role) {
        guard let current = saved, current.scope == scope else { return }
        guard current.readings != cards,
              (cards.first?.observedAt ?? .distantPast) >= (current.readings.first?.observedAt ?? .distantPast) else { return }
        saved = Visit(scope: scope, readings: cards,
                      progress: OmnidexProgress(for: role, in: cards), plan: current.plan)
        cardCheckMessage = "Planet Card updated for this visit."
        cardsChanged?(cards)
    }

    @MainActor private func keepCardCurrent(in scope: PlayGoalScope) async {
        guard let role = scope.role, let cardJournal else { return }
        await PlanetCardBrowser.keepCurrent(in: scope, journal: cardJournal, allowed: BackgroundReadings.currentVisitPermission()) { event in
            guard saved?.scope == scope else { return }
            switch event {
            case .readings(let cards): applyCardReadings(cards, scope: scope, role: role)
            case .checking: checkingCard = true
            case .finished: checkingCard = false
            case .failed:
                cardCheckMessage = "Couldn’t update this planet. You can reopen its card to check the sign-in."
            }
        }
    }

    private func tryEstimate(_ goal: PlayGoal) -> some View {
        Button {
            duration = ""
            estimating = (goal, false)
        } label: {
            if let minutes = estimates[goal.id] {
                Text("This visit only · \(minutes) min")
            } else {
                Text("Try a different time")
            }
        }
        .accessibilityValue(goal.title)
        .tint(inBook ? OrbitPalette.paper : nil)
        .disabled(updating)
    }

    @ViewBuilder private func firstChoice(in visit: PlayGoals, agenda: PlayAgenda, scope: PlayGoalScope) -> some View {
        let open = visit.goals.filter { $0.isOpen }
        let preferred = open.first { $0.id == firstGoalID }
        if unavailableChoice && firstGoalID == nil {
            Text("That goal wasn’t open when this visit started.").font(.footnote)
        }
        if open.count > 1 || preferred != nil {
            DisclosureGroup(isExpanded: $choosingFirst) {
                if preferred != nil {
                    Button("Use usual goal order") {
                        firstGoalID = nil
                        choosingFirst = false
                    }
                }
                ForEach(open) { goal in
                    let label = goal.title + (goal.minutes.map { " · \($0) min" } ?? "")
                    let preview = visit.firstChoicePreview(goal.id, in: agenda)
                    Button {
                        firstGoalID = goal.id
                        unavailableChoice = false
                        choosingFirst = false
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(label)
                            if let preview { Text(preview).font(.footnote).foregroundStyle(.secondary) }
                        }
                        .multilineTextAlignment(.leading)
                    }
                    .accessibilityLabel(label)
                    .accessibilityValue(preview ?? "")
                    .disabled(skipped.contains(goal.id))
                }
            } label: {
                Text(preferred.map { "First choice · " + $0.title } ?? "Choose a first goal")
                    .accessibilityHint("Reorders goals for this visit only. Your saved priorities stay the same.")
            }
            .disabled(updating)
            if let choice = LocalPlanetSession.firstChoiceAdvice(firstGoalID, in: agenda, interactive: true) {
                Text(choice.text).font(.footnote).textSelection(.enabled)
                if let goal = choice.deferred {
                    savedClue(for: goal, scope: scope)
                    tryEstimate(goal)
                }
            }
        }
    }

    @ViewBuilder private func savedClue(for goal: PlayGoal, scope: PlayGoalScope) -> some View {
        if let sighting = goal.sighting {
            SavedSightingLink(sighting: sighting, scope: scope, sample: sample)
                .accessibilityHint("Checks the clues for “\(goal.title)” without changing this visit.")
                .disabled(updating)
        }
    }

    @ViewBuilder private func resumeBookmark(in visit: PlayGoals, agenda: PlayAgenda, scope: PlayGoalScope) -> some View {
        if let offer = visit.bookmarkOffer(in: agenda, preferring: firstGoalID) {
            Button {
                if offer.needsTime {
                    duration = ""
                    estimating = (offer.goal, true)
                } else {
                    firstGoalID = offer.goal.id
                    choosingFirst = false
                }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text((offer.needsTime ? "Try a time for “" : "Resume “") + offer.goal.title + "”")
                    Text(offer.bookmark.text).foregroundStyle(.primary).lineLimit(3)
                    if let note = offer.goal.note {
                        Text(note).lineLimit(2).foregroundStyle(.secondary)
                    }
                    Text("Bookmarked \(offer.bookmark.savedAt.formatted(date: .abbreviated, time: .omitted))")
                        .font(.caption).foregroundStyle(.secondary)
                    Text(offer.preview).font(.footnote).foregroundStyle(.secondary)
                }.multilineTextAlignment(.leading)
            }
            .accessibilityIdentifier("resume-bookmark")
            .accessibilityHint("Tries this goal first for this visit only.")
            .disabled(updating)
            if !agenda.selected.contains(where: { $0.id == offer.goal.id }) {
                savedClue(for: offer.goal, scope: scope)
            }
        }
    }

    @ViewBuilder private func collectionChoice(in saved: Visit) -> some View {
        let usual = saved.plan.collectionFocus ?? .nearestFinish
        if visitFocus != nil {
            Button("Use usual focus · " + usual.title) { visitFocus = nil }
                .disabled(updating)
        } else if let other = saved.progress?.alternative(to: usual) {
            Button("Try \(other.focus.title.lowercased()) · \(other.visit.category.capitalized)") {
                visitFocus = other.focus
            }
            .disabled(updating)
            Text("Changes this visit only.").font(.footnote).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func skipOptions(for goal: PlayGoal, onPlanet: Bool) -> some View {
        let held = reserveGoalIDs.contains(goal.id)
        Button("Skip goal for now") { skipped.insert(goal.id) }
            .accessibilityValue(goal.title)
            .accessibilityHint(held ? "Keeps the supplies you set aside." : "Frees its time and automatic packing for this visit.")
            .tint(inBook ? OrbitPalette.paper : nil)
            .disabled(updating)
        if onPlanet, !held, goal.recipe != nil || goal.giftVisit != nil {
            Button(goal.giftVisit == nil ? "Skip and keep ingredients" : "Skip and keep gift") {
                reserveGoalIDs.insert(goal.id)
                skipped.insert(goal.id)
            }
            .accessibilityValue(goal.title)
            .accessibilityHint("Leaves this goal open and sets aside one craft or gift before pricing the surplus.")
            .tint(inBook ? OrbitPalette.paper : nil)
            .disabled(updating)
        }
    }

    private func suggestions(at now: Date, visit: PlayGoals?, agenda: PlayAgenda?) -> some View {
        Section("This visit") {
            if let saved {
                if let finished, saved.plan.goals.contains(where: { $0.id == finished.goal.id && $0.completed }) {
                    Button("Undo finish · \(finished.goal.title)") {
                        let restored = visitMinutes == finished.after ? finished.before : visitMinutes
                        change(finished.goal, completed: false, minutes: restored)
                    }
                    .accessibilityIdentifier("undo-first-goal")
                    .tint(inBook ? OrbitPalette.honey : nil)
                    .disabled(updating)
                }
                if visitMinutes == "0" {
                    Text("That’s all the time planned. Enter more minutes to keep playing.")
                } else if let visit, let agenda {
                    if sample && saved.plan.goals.isEmpty {
                        Button("Try two sample goals") { addSampleGoals() }
                            .disabled(updating)
                        Text("Water the pear trees in 5 minutes, then pick fruit in 10. Try changing the order or the time.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if agenda.selected.isEmpty {
                        firstChoice(in: visit, agenda: agenda, scope: saved.scope)
                    }
                    if !choosingFirst { resumeBookmark(in: visit, agenda: agenda, scope: saved.scope) }
                    let lead = shop?.watchLead(at: now, minutes: Int(visitMinutes) ?? saved.plan.minutes,
                                               agenda: agenda, watches: saved.plan.watches)
                    if let lead { priceTargets(saved, at: now, lead: lead) }
                    let focus = visitFocus ?? saved.plan.collectionFocus ?? .nearestFinish
                    let suggestion = saved.progress?.unfinished(focus).first
                    let advice = LocalPlanetSession.firstMoveAdvice(plan: saved.plan, agenda: agenda,
                                                                    visit: suggestion, focus: focus,
                                                                    rosterCard: saved.rosterCard,
                                                                    interactiveRows: true, lowestFavorFirst: lowestFavorFirst,
                                                                    includeCollectionLine: !inBook)
                    let firstPackingID = agenda.packingGoals.first?.id
                    ForEach(Array(advice.scheduled.enumerated()), id: \.element.goal.id) { index, step in
                        let goal = step.goal
                        scheduledGoal(step, position: index + 1)
                        savedClue(for: goal, scope: saved.scope)
                        if goal.setup != nil {
                            Button("Check setup and backpack") {
                                editing = saved.plan.goals.first { $0.id == goal.id }
                            }
                            .disabled(updating)
                        }
                        if goal.id == firstPackingID {
                            RecipeIngredientLink(agenda: agenda, journal: goals, scope: saved.scope, sample: sample) { updated in
                                self.saved?.plan = updated
                            }
                        }
                        if index == 0 {
                            let remaining = (Int(visitMinutes) ?? saved.plan.minutes).map { $0 - (goal.minutes ?? 0) }
                            Button(finishLabel(remaining)) {
                                change(goal, completed: true, minutes: remaining.map(String.init) ?? visitMinutes)
                            }
                            .accessibilityIdentifier("finish-first-goal")
                            .tint(inBook ? OrbitPalette.honey : nil)
                            .disabled(updating)
                            firstChoice(in: visit, agenda: agenda, scope: saved.scope)
                            Button(goal.bookmark == nil ? "Leave a bookmark" : "Update bookmark") {
                                editing = saved.plan.goals.first { $0.id == goal.id }
                            }
                            .tint(inBook ? OrbitPalette.paper : nil)
                            .disabled(updating)
                        }
                        tryEstimate(goal)
                        skipOptions(for: goal, onPlanet: saved.scope.role != nil)
                    }
                    ForEach(agenda.skipped) { goal in
                        Button("Bring back · \(goal.title)") { skipped.remove(goal.id) }.disabled(updating)
                    }
                    if agenda.skipped.count > 1 {
                        Button("Bring back what I left out") {
                            skipped.subtract(agenda.skipped.map(\.id))
                        }
                        .disabled(updating)
                    }
                    if let checklist = saved.plan.checklist {
                        ChecklistMove(journal: goals, scope: saved.scope, checklist: checklist, sample: sample) {
                            self.saved?.plan = $0
                        }
                        .id(checklist.savedAt)
                        .disabled(updating)
                    }
                    let wanted = saved.plan.nextWanted(for: suggestion)
                    let leading = agenda.selected.isEmpty && saved.plan.checklist?.currentOpen().first == nil
                    if saved.scope.role != nil {
                        WantedMove(focus: suggestion, plan: saved.plan, journal: goals, scope: saved.scope,
                                   sample: sample, leading: leading) {
                            self.saved?.plan = $0
                        }
                        .disabled(updating)
                    }
                    if inBook, let suggestion {
                        collectionReading(suggestion, focus: focus, leading: leading && wanted == nil)
                    }
                    ForEach(Array(advice.followUps.enumerated()), id: \.offset) { index, line in
                        let leads = index == 0 && leading && wanted == nil && (!inBook || suggestion == nil)
                        Text(line).font(leads ? .headline : .body)
                            .textSelection(.enabled)
                    }
                    if let suggestion {
                        CollectionVisitLink(categoryName: suggestion.category, journal: goals, scope: saved.scope, sample: sample)
                    }
                    if let card = saved.rosterCard, card.roster?.names.isEmpty == false {
                        if let roster = card.roster, roster.names.contains(where: { roster.favorLevel(for: $0) != nil }) {
                            Toggle("Lowest favor first", isOn: $lowestFavorFirst)
                                .accessibilityHint("Changes extra visits and the Neighbor round. Your scheduled goals stay in order.")
                        }
                        NeighborVisitMove(card: card, plan: saved.plan, journal: goals, scope: saved.scope,
                                          lowestFavorFirst: lowestFavorFirst) {
                            self.saved?.plan = $0
                        }
                        .disabled(updating)
                    }
                    collectionChoice(in: saved)
                    if saved.plan.checklist == nil && !saved.plan.goals.contains(where: \.isOpen) {
                        NavigationLink("Match daily tasks") {
                            DailyGuideView(journal: goals, scope: saved.scope, sample: sample, sharedOnly: true)
                        }
                    }
                    NavigationLink("Check event deadlines") { GameEventCalendarView() }
                    if let longer = agenda.longerVisit {
                        Button("Try \(longer.minutes) minutes") { visitMinutes = String(longer.minutes) }
                            .accessibilityHint("Replan this visit. Your usual budget stays the same.")
                            .disabled(updating)
                    }
                    if let addition = agenda.addingGoal {
                        Button("Keep all goals · Try \(addition.minutes) minutes") { visitMinutes = String(addition.minutes) }
                            .accessibilityHint("Add \(addition.goal.title) to this visit. Your usual budget stays the same.")
                            .disabled(updating)
                    }
                    if !agenda.otherVisits.isEmpty {
                        DisclosureGroup("Fit another goal") {
                            Text("These totals keep your scheduled goals. Higher-priority goals that fit go first.")
                                .font(.footnote).foregroundStyle(.secondary)
                            ForEach(agenda.otherVisits.indices, id: \.self) { index in
                                let option = agenda.otherVisits[index]
                                Button("\(option.goal.title) · Try \(option.minutes) minutes") {
                                    visitMinutes = String(option.minutes)
                                }
                                .disabled(updating)
                            }
                        }
                    }
                    if lead == nil { priceTargets(saved, at: now, lead: nil) }
                    if let firstPackingID, agenda.keptForLater.first?.id == firstPackingID {
                        RecipeIngredientLink(agenda: agenda, journal: goals, scope: saved.scope, sample: sample) {
                            self.saved?.plan = $0
                        }
                    }
                    ForEach(visit.openPackingGoals.filter { reserveGoalIDs.contains($0.id) }) { goal in
                        Button("Keep only when scheduled · \(goal.title)") { reserveGoalIDs.remove(goal.id) }
                            .accessibilityHint("Removes the extra reservation without changing your schedule.")
                            .disabled(updating)
                    }
                    NavigationLink("Ask about this visit") {
                        PlanetChat(scope: saved.scope, cards: saved.readings, goals: goals, sample: sample,
                                   visit: VisitQuestion(plan: saved.plan, minutes: Int(visitMinutes),
                                                        skipping: skipped, estimates: estimates,
                                                        firstGoalID: firstGoalID, collectionFocus: visitFocus,
                                                        reserving: reserveGoalIDs, lowestFavorFirst: lowestFavorFirst))
                    }
                    .disabled(updating)
                    if saved.scope.role != nil, !saved.plan.cropBag.isEmpty, let current = Binding($saved) {
                        NavigationLink("Compare this visit’s surplus") {
                            BagSaleView(savedPlan: current.plan, journal: goals, scope: saved.scope, shop: $shop,
                                        sample: sample, estimates: estimates, availableMinutes: Int(visitMinutes),
                                        skipped: skipped, firstGoalID: firstGoalID, reserveGoalIDs: $reserveGoalIDs)
                        }
                    }
                    ForEach(agenda.needsEstimate) { goal in
                        Button("Estimate · \(goal.title)") { editing = goal }.disabled(updating)
                        if goal.id != firstGoalID { tryEstimate(goal) }
                    }
                    ForEach(agenda.outsideBudget) { goal in
                        Button { editing = saved.plan.goals.first { $0.id == goal.id } } label: {
                            VStack(alignment: .leading) {
                                Text("Edit · \(goal.title)")
                                if let minutes = goal.minutes {
                                    Text("Outside this budget · \(minutes) min").font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                        }.disabled(updating)
                        if goal.id != firstGoalID { tryEstimate(goal) }
                    }
                } else {
                    Text("Enter a whole number from 1 to 1440 minutes.")
                }
                NavigationLink("Edit this plan") {
                    PlayPlanView(journal: goals, scope: saved.scope, sample: sample, readings: saved.readings)
                }
                if saved.scope.role != nil, !saved.plan.collectionNotes.isEmpty {
                    NavigationLink("My collection notes") { CollectionNotesView(journal: goals, scope: saved.scope, sample: sample) }
                }
                if let checklist = saved.plan.checklist, !validMinutes(visitMinutes) {
                    NavigationLink("Saved checklist") {
                        SavedChecklistView(journal: goals, scope: saved.scope, checklist: checklist, sample: sample) {
                            self.saved?.plan = $0
                        }
                    }
                }
                if saved.scope == .personal, !saved.plan.watches.isEmpty {
                    NavigationLink("Check price watches") { HomeShopView() }
                }
                if let card = saved.rosterCard {
                    NavigationLink("Resident birthdays") {
                        ResidentBirthdayView(card: card, journal: goals, scope: saved.scope, sample: sample) { updated in
                            self.saved?.plan = updated
                        }
                    }
                    NavigationLink("Plan Neighbor visits") {
                        NeighborRoundView(card: card, journal: goals, scope: saved.scope, sample: sample,
                                          visitOrder: $lowestFavorFirst) { updated in
                            self.saved?.plan = updated
                        }
                    }
                }
            } else if failed {
                Text("Couldn’t open this plan.")
                Button("Try again") { attempt += 1 }
            } else {
                ProgressView("Opening plan…")
            }
        }
        .listRowBackground(inBook ? Color.white.opacity(0.06) : nil)
    }

    @ViewBuilder private func scheduledGoal(_ step: LocalPlanetSession.ScheduledVisitMove, position: Int) -> some View {
        if inBook {
            HStack(alignment: .top, spacing: 12) {
                Text(position, format: .number)
                    .font(.system(.headline, design: .rounded))
                    .padding(8)
                    .frame(minWidth: 34, minHeight: 34)
                    .foregroundStyle(position == 1 ? OrbitPalette.honeyInk : .white)
                    .background(position == 1 ? OrbitPalette.honey : Color.white.opacity(0.14), in: Circle())
                VStack(alignment: .leading, spacing: 5) {
                    Text(step.goal.title).font(.system(.headline, design: .rounded))
                    let time = step.goal.minutes.map { "\($0) min" } ?? "Time unknown"
                    Text("You said · Priority \(step.goal.priority)/5 · \(time)")
                        .font(.footnote).foregroundStyle(.secondary)
                    let details = step.details.trimmingCharacters(in: .newlines)
                    if !details.isEmpty {
                        Text(details).font(.subheadline).textSelection(.enabled)
                    }
                }
            }
            .padding(.vertical, 7)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(step.text(position: position))
            .accessibilityAddTraits(.isStaticText)
        } else {
            Text(step.text(position: position))
                .font(position == 1 ? .headline : .body)
                .textSelection(.enabled)
        }
    }

    var body: some View {
        let minutes = Int(visitMinutes) ?? saved?.plan.minutes
        let visit = saved?.plan.forVisit(estimates: estimates)
        let now = max(Date.now, visitClock)
        let currentAgenda = agenda(for: visit, at: now)
        let priceUpdates = shop?.priceChanges(minutes: minutes, agenda: saved?.scope == .personal ? currentAgenda : nil) ?? []
        let dayChange = saved != nil ? Calendar.current.dateInterval(of: .day, for: now)?.end : nil
        let nextUpdate = (priceUpdates + [dayChange].compactMap { $0 }).filter { $0 > now }.min()
        Group {
            if inBook {
                GeometryReader { book in
                    if book.size.width >= 490 && !dynamicTypeSize.isAccessibilitySize {
                        HStack(alignment: .top, spacing: 6) {
                            List {
                                controls(saved?.plan.minutes)
                                suggestions(at: now, visit: visit, agenda: currentAgenda)
                                personalSteps(at: now, agenda: currentAgenda, inline: true)
                            }
                            .scrollContentBackground(.hidden)
                            .frame(width: book.size.width * 0.55)
                            List {
                                if let openReadingStatus {
                                    readingStatusButton(openReadingStatus)
                                }
                                bookReadings(at: now)
                            }
                            .scrollContentBackground(.hidden)
                        }
                    } else {
                        visitList(at: now, visit: visit, agenda: currentAgenda)
                    }
                }
            } else {
                visitList(at: now, visit: visit, agenda: currentAgenda)
            }
        }
        // Keep the interactive list mounted. An expiring market lead or a new day
        // updates the visit's inputs without rebuilding the accessibility tree in a timeline.
        .task(id: nextUpdate) {
            guard let nextUpdate else { return }
            try? await Task.sleep(for: .seconds(max(0, nextUpdate.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            visitClock = Date.now
        }
        .toolbar {
            if let saved {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("Add goal") { editing = PlayGoal(title: "") }
                        .accessibilityIdentifier("first-move-add-goal")
                        .disabled(updating)
                    if !sample && !inBook {
                        ScreenshotButton(scope: saved.scope, name: saved.readings.first?.planetName, changed: {
                            attempt += 1
                        })
                    }
                }
            }
        }
        .onChange(of: saved?.plan) { plan in
            if plan != nil { planChanged?() }
        }
        .onChange(of: saved?.plan.goals.filter(\.isPutAway).map(\.id)) { paused in
            guard let paused else { return }
            skipped.subtract(paused)
            for id in paused {
                estimates[id] = nil
                if firstGoalID == id { firstGoalID = nil }
            }
        }
        .onChange(of: saved?.plan.openPackingGoals.map(\.id)) { open in
            if let open { reserveGoalIDs.formIntersection(open) }
        }
        .sheet(item: $editing) { goal in
            if let saved {
                PlayGoalEditor(goal: goal, existing: saved.plan.goals.contains { $0.id == goal.id },
                               journal: goals, scope: saved.scope, sample: sample,
                               countsChanged: { self.saved?.plan = $0 },
                               save: { edited in
                                   let plan = try await goals.save(edited, in: saved.scope)
                                   if goal.minutes != edited.minutes || edited.completed {
                                       estimates[edited.id] = nil
                                   }
                                   self.saved?.plan = plan
                               }, delete: {
                                   let plan = try await goals.delete(goal.id, in: saved.scope)
                                   estimates[goal.id] = nil
                                   self.saved?.plan = plan
                               })
            }
        }
        .sheet(item: $sheetStep) { step in
            NavigationStack {
                Form {
                    personalEditor(step) { sheetStep = nil }
                }
                .navigationTitle("A step of your own")
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .sheet(isPresented: $readingShop) {
            StarmigoShopSheet(previous: shop) { display in
                shop = try await HomeShopJournal.appDisplay.save(display)
                shopFailed = false
            }
        }
        .alert("Time for this visit", isPresented: Binding(get: { estimating != nil }, set: {
            if !$0 { estimating = nil }
        }), presenting: estimating) { choice in
            let limit = choice.resume ? (minutes ?? 1440) : 1440
            let entered = Int(duration) ?? 0
            TextField("Minutes for this goal", text: $duration).keyboardType(.numberPad)
            Button(choice.resume ? "Try first" : "Try estimate") {
                estimates[choice.goal.id] = Int(duration)
                if choice.resume { firstGoalID = choice.goal.id }
            }
            .disabled(entered < 1 || entered > limit)
            if !choice.resume, estimates[choice.goal.id] != nil {
                Button("Use saved time") { estimates[choice.goal.id] = nil }
            }
            Button("Cancel", role: .cancel) {}
        } message: { choice in
            if choice.resume, let minutes {
                Text("How many of your \(minutes) minutes can you spend on “\(choice.goal.title)”? This tries it first without changing the saved plan.")
            } else {
                Text("Enter 1 to 1440 minutes for “\(choice.goal.title)”. Your saved plan stays the same.")
            }
        }
        .alert("Couldn’t update this goal", isPresented: $changeFailed) {
            Button("Reload plan") { attempt += 1 }
        } message: { Text("Your visit time is unchanged. Check the saved plan and try again.") }
        .alert("Couldn’t update your step", isPresented: $stepFailed) {
            Button("OK", role: .cancel) {}
        } message: { Text("Your saved steps are unchanged. Try again.") }
        .onChange(of: foregroundMarket.saved) { display in
            guard let saved, showsMarket(for: saved), !readingShop, let display,
                  display.observedAt > (shop?.observedAt ?? .distantPast) else { return }
            shop = display
            shopFailed = false
        }
        .onReceive(NotificationCenter.default.publisher(for: DeviceJournal.cardDidChange).receive(on: RunLoop.main)) { change in
            guard let update = change.object as? DeviceJournal.CardUpdate, update.scope == saved?.scope,
                  let role = update.scope.role, cardJournal != nil else { return }
            applyCardReadings(update.readings, scope: update.scope, role: role)
        }
        .task(id: phase == .active ? saved.map { BackgroundReadings.ForegroundCheckKey(scope: $0.scope, revision: foregroundCardRevision) } : nil) {
            guard phase == .active, let scope = saved?.scope else { return }
            await keepCardCurrent(in: scope)
        }
        .task(id: attempt) {
            failed = false
            do {
                let (scope, cards) = try await readings()
                let progress = scope.role.flatMap { OmnidexProgress(for: $0, in: cards) }
                let plan = try await goals.read(scope)
                let loadedVisit = Visit(scope: scope, readings: cards, progress: progress, plan: plan)
                if showsMarket(for: loadedVisit) {
                    do {
                        let display = try await HomeShopReading.forJournal(sample: sample)
                        if shop == nil || (display?.observedAt ?? .distantPast) >= (shop?.observedAt ?? .distantPast) { shop = display }
                        shopFailed = false
                    } catch { shop = nil; shopFailed = true }
                } else {
                    shop = nil
                    shopFailed = false
                }
                try Task.checkCancellation()
                if let previous = saved?.plan {
                    estimates = estimates.filter { id, _ in
                        let current = plan.goals.first { $0.id == id }
                        return current != nil && current?.minutes == previous.goals.first { $0.id == id }?.minutes
                    }
                } else if let initialGoalID {
                    // A search result or chat link may have outlived the goal. Never match by title.
                    firstGoalID = plan.goals.first { $0.id == initialGoalID && $0.isOpen }?.id
                    unavailableChoice = firstGoalID == nil
                }
                saved = loadedVisit
            } catch {
                if !Task.isCancelled { saved = nil; failed = true }
            }
        }
    }

    private func visitList(at now: Date, visit: PlayGoals?, agenda: PlayAgenda?) -> some View {
        List {
            controls(saved?.plan.minutes)
            if inBook {
                compactVisitSources(at: now)
            } else {
                planetReading
                marketReading(at: now)
            }
            suggestions(at: now, visit: visit, agenda: agenda)
            personalSteps(at: now, agenda: agenda, inline: false)
            if inBook, let saved {
                ScreenshotButton(scope: saved.scope, name: saved.readings.first?.planetName,
                                 title: "Add screenshots to this visit", changed: { attempt += 1 })
                bookReadings(at: now)
            }
        }
        .scrollContentBackground(inBook ? .hidden : .automatic)
        .accessibilityIdentifier("visit-plan")
    }

    @ViewBuilder private func compactVisitSources(at now: Date) -> some View {
        if let saved {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 4) {
                    if let latest = saved.readings.first {
                        Text("\(latest.source) · Read \(latest.observedAt.formatted(date: .abbreviated, time: .shortened))")
                    } else {
                        Text("No planet reading for this visit")
                    }
                    if showsMarket(for: saved) {
                        if let shop {
                            Text("Starmigo · Read \(shop.observedAt.formatted(date: .abbreviated, time: .shortened))")
                            Text(shop.period(at: now))
                        } else {
                            Text(shopFailed ? "Couldn’t open the saved market display" : "No home bids saved")
                        }
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("compact-visit-sources")
                if let openReadingStatus {
                    readingStatusButton(openReadingStatus)
                }
            }
            .listRowBackground(Color.white.opacity(0.10))
        }
    }

    private func readingStatusButton(_ open: @escaping () -> Void) -> some View {
        Button(action: open) {
            Text("Reading status")
                .font(.subheadline.weight(.semibold))
                .underline()
                .foregroundStyle(.white)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("today-reading-status")
    }

    private func agenda(for visit: PlayGoals?, at date: Date) -> PlayAgenda? {
        guard validMinutes(visitMinutes) else { return nil }
        return visit?.agenda(availableMinutes: Int(visitMinutes), skipping: skipped, firstGoalID: firstGoalID,
                             reserveGoalIDs: reserveGoalIDs, on: date)
    }

    @ViewBuilder private func personalSteps(at date: Date, agenda: PlayAgenda?, inline: Bool) -> some View {
        if let saved {
            Section("A step of your own") {
                let steps = changingSteps ? saved.plan.personalSteps : saved.plan.personalSteps(on: date)
                ForEach(steps) { step in
                    let due = step.occurs(on: date)
                    let done = step.isCompleted(on: date)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            if due {
                                Button {
                                    updatePersonalSteps { journal, scope in
                                        try await journal.setPersonalStepCompleted(!done, id: step.id, in: scope)
                                    }
                                } label: {
                                    Image(systemName: done ? "checkmark.circle.fill" : "circle")
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel(done ? "Undo completion of \(step.title)" : "Complete \(step.title)")
                            }
                            Text(step.title).strikethrough(done)
                        }
                        let time = step.minutes == 0 ? "No time" : "\(step.minutes) min"
                        Text(["You said", step.repeats.label, done ? "Done" : time].joined(separator: " · "))
                            .font(.footnote).foregroundStyle(.secondary)
                        if changingSteps {
                            HStack {
                                Button("Change") { openPersonalEditor(step, inline: inline) }
                                Button("Remove", role: .destructive) {
                                    updatePersonalSteps { journal, scope in
                                        try await journal.removePersonalStep(step.id, in: scope)
                                    }
                                }
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
                if let agenda, agenda.personalOverage > 0 {
                    Text("Your own steps stay in today’s plan. They need \(agenda.personalOverage) more minutes than you have.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if let agenda, agenda.personalMinutes > 0 {
                    Text("\(agenda.personalMinutes) min set aside for your own steps.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if inline, let inlineStep {
                    personalEditor(inlineStep) { self.inlineStep = nil }
                        .id(inlineStep.id)
                } else {
                    Button("Add your own") { openPersonalEditor(PersonalVisitStep(), inline: inline) }
                    if !saved.plan.personalSteps.isEmpty {
                        Button(changingSteps ? "Done changing" : "Change the plan") { changingSteps.toggle() }
                    }
                }
            }
            .disabled(updating)
        }
    }

    private func openPersonalEditor(_ step: PersonalVisitStep, inline: Bool) {
        if inline { inlineStep = step }
        else { sheetStep = step }
    }

    private func personalEditor(_ step: PersonalVisitStep, close: @escaping () -> Void) -> some View {
        let existing = saved?.plan.personalSteps.contains { $0.id == step.id } == true
        return PersonalStepEditor(step: step, existing: existing, cancel: close) { edited in
            // A draft left open overnight still means the day the player presses Add.
            let entry = existing ? edited : PersonalVisitStep(title: edited.title, minutes: edited.minutes,
                                                              repeats: edited.repeats)
            updatePersonalSteps({ journal, scope in
                try await journal.savePersonalStep(entry, in: scope, editing: existing)
            }, after: close)
        }
        .disabled(updating)
    }

    private func updatePersonalSteps(_ change: @escaping @MainActor (PlayGoalJournal, PlayGoalScope) async throws -> PlayGoals,
                                     after: @escaping () -> Void = {}) {
        guard let scope = saved?.scope, !updating else { return }
        updating = true
        Task { [after] in
            defer { updating = false }
            do {
                let plan = try await change(goals, scope)
                guard saved?.scope == scope else { return }
                saved?.plan = plan
                after()
            } catch { stepFailed = true }
        }
    }

    private func collectionReading(_ reading: CollectionVisit, focus: CollectionFocus, leading: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Open \(reading.category.capitalized) in your Omnidex")
                .font(leading ? .title3.weight(.semibold) : .headline)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("today-collection-action")
            Text("\(reading.collected) of \(reading.total) discoveries")
                .font(.subheadline)
                .accessibilityIdentifier("today-collection-count")
            if reading.total > 0 {
                ProgressView(value: Double(reading.collected), total: Double(reading.total))
                    .tint(OrbitPalette.honey)
                    .accessibilityHidden(true)
            }
            Text("\(reading.source) · Read \(reading.observedAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.footnote).foregroundStyle(.secondary)
                .accessibilityIdentifier("today-collection-source")
            Text("\(focus.title) · Time needed is unknown")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .padding(.vertical, 7)
        .textSelection(.enabled)
        .listRowBackground(Color.white.opacity(0.10))
    }

    @ViewBuilder private func bookReadings(at now: Date) -> some View {
        if let saved {
            if cardJournal == nil || saved.readings.isEmpty {
                Section("Planet readings") {
                    if let date = saved.readings.first?.observedAt {
                        LabeledContent("Imported", value: date.formatted())
                    } else {
                        Text("No Planet Card for this visit.").foregroundStyle(.secondary)
                    }
                }
            } else {
                planetReading
            }
            marketReading(at: now)
            bagGap(for: saved)
            if let checklist = saved.plan.checklist {
                taskReadings(checklist, at: now)
            }
        }
    }

    @ViewBuilder private func bagGap(for visit: Visit) -> some View {
        let doughID = visit.plan.dough?.itemID
        if visit.scope.role != nil, visit.plan.cropBag.isEmpty,
           !visit.plan.ingredientBag.contains(where: { $0.itemID != doughID }) {
            Section("Backpack") {
                Text("No backpack counts saved for this planet.")
                Text("A Planet Card does not list what you own. A backpack screenshot can give this visit a starting count.")
                    .font(.footnote).foregroundStyle(.secondary)
                ScreenshotButton(scope: visit.scope, name: visit.readings.first?.planetName,
                                 title: "Add a backpack screenshot", changed: { attempt += 1 })
            }
        }
    }

    private func taskReadings(_ checklist: DailyGuide.Checklist, at now: Date) -> some View {
        let progress = checklist.boardProgress(at: now)
        let hasOpenTasks = progress.contains { $0.recordedToday > $0.checkedToday }
        return Section {
            ForEach(progress) { board in
                HStack(spacing: 12) {
                    if board.recordedToday > 0 {
                        ZStack {
                            Circle().strokeBorder(.white.opacity(0.20), lineWidth: 3)
                            Circle()
                                .trim(from: 0, to: CGFloat(board.checkedToday) / CGFloat(board.recordedToday))
                                .stroke(OrbitPalette.honey, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        }
                        .frame(width: 26, height: 26)
                        .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(board.board.label).font(.subheadline.weight(.semibold))
                        if board.recordedToday > 0 {
                            Text("\(board.checkedToday) of \(board.recordedToday) checked off")
                                .font(.footnote)
                        }
                        if board.toRecheck > 0 {
                            Text("\(board.toRecheck) to recheck in game")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
                .listRowBackground(Color.white.opacity(0.10))
            }
        } header: {
            Text(hasOpenTasks ? "Still open today" : "Your checklist")
        } footer: {
            Text("From your saved checklist. Check the game for tasks you haven’t recorded.")
        }
    }

    private func addSampleGoals() {
        guard sample, let saved, saved.plan.goals.isEmpty, !updating else { return }
        updating = true
        Task {
            defer { updating = false }
            do {
                try await goals.save(PlayGoal(title: "Water the pear trees", priority: 4, minutes: 5), in: saved.scope)
                self.saved?.plan = try await goals.save(PlayGoal(title: "Pick orchard fruit", minutes: 10), in: saved.scope)
            } catch { changeFailed = true }
        }
    }

    private func finishLabel(_ remaining: Int?) -> String {
        guard let remaining else { return "Finish this goal" }
        if remaining == 0 { return "Finish this goal and end the visit" }
        return "Finish and plan for \(remaining) min"
    }

    private func change(_ goal: PlayGoal, completed: Bool, minutes: String) {
        guard let saved, !updating else { return }
        let before = visitMinutes
        updating = true
        Task {
            defer { updating = false }
            do {
                let plan = try await goals.setCompleted(completed, id: goal.id, in: saved.scope)
                self.saved?.plan = plan
                finished = completed ? (goal, before, minutes) : nil
                if visitMinutes == before { visitMinutes = minutes }
            } catch { changeFailed = true }
        }
    }
}

private struct PersonalStepEditor: View {
    @State var step: PersonalVisitStep
    @FocusState private var editingTitle: Bool
    let existing: Bool
    let cancel: () -> Void
    let save: (PersonalVisitStep) -> Void

    private var timeChoices: [Int] {
        Set([0, 3, 5, 10, step.minutes]).sorted()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(existing ? "Change your step" : "Something of your own")
                .font(.headline)
            TextField("What", text: $step.title, prompt: Text("Rearrange the porch"))
                .textFieldStyle(.roundedBorder)
                .focused($editingTitle)
                .submitLabel(.done)
                .onSubmit { editingTitle = false }
                .accessibilityIdentifier("personal-step-title")
            Picker("How long", selection: $step.minutes) {
                ForEach(timeChoices, id: \.self) { time in
                    Text(time == 0 ? "No time" : "\(time) min").tag(time)
                }
            }
            Picker("How often", selection: $step.repeats) {
                ForEach(PersonalVisitStep.Repeat.allCases) { choice in
                    Text(choice.label).tag(choice)
                }
            }
            HStack {
                Button("Not now", action: cancel)
                    .buttonStyle(.borderless)
                Spacer()
                let label = existing ? "Save" : "Add to today"
                Button(label) { save(step) }
                    .buttonStyle(.borderedProminent)
                    .tint(OrbitPalette.honey)
                    .foregroundStyle(OrbitPalette.honeyInk)
                    .disabled(step.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }
}
