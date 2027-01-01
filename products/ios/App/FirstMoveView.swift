import Combine
import Network
import PlanetCore
import PlanetTools
import SwiftUI
import UIKit

/// Keep a slow reward lookup from delaying the rest of the visit.
private struct RewardFirstMove: View {
    let scope: PlayGoalScope
    let readings: [PlanetReading]
    let plan: PlayGoals
    let sample: Bool
    let packing: [PlayGoal]
    @State private var advice: String?

    var body: some View {
        // One container owns the task. A Group in a list hands it to each branch, so the answer would restart it.
        VStack(alignment: .leading) {
            if let advice {
                Text(advice).textSelection(.enabled)
            } else {
                ProgressView("Checking Omnidex rewards…")
            }
        }
        .task(id: plan) {
            advice = nil
            let result = await LocalPlanetSession.rewardAdvice(scope: scope, readings: readings, plan: plan,
                                                               sample: sample, packing: packing, playerFacing: true)
            if !Task.isCancelled { advice = result }
        }
        .id(packing.map(\.id))
        .id(readings)
    }
}

/// Freeze the visit the player opened, excluding estimates for goals already finished or removed.
struct VisitQuestion {
    let lowestFavorFirst: Bool
    let prioritizeReward: Bool?
    let minutes: Int?
    let collectionFocus: CollectionFocus?
    let skipped: [String]
    let reserveGoalIDs: [String]?
    let firstGoalID: String?
    let estimates: [String: Int]
    let summary: String

    init(plan: PlayGoals, minutes: Int?, skipping ids: Set<UUID>, estimates: [UUID: Int],
         firstGoalID: UUID?, collectionFocus: CollectionFocus?, reserving reserved: Set<UUID>, lowestFavorFirst: Bool,
         notFarming: Bool = false, prioritizeReward: Bool? = nil, names: GameNames = .init()) {
        self.lowestFavorFirst = lowestFavorFirst
        self.prioritizeReward = prioritizeReward
        self.minutes = minutes ?? plan.minutes
        self.collectionFocus = collectionFocus
        let open = plan.goals.filter { $0.isOpen }
        let deferred = open.filter { ids.contains($0.id) }
        skipped = deferred.map { $0.id.uuidString }
        let held = plan.openPackingGoals.filter { reserved.contains($0.id) }
        reserveGoalIDs = held.isEmpty ? nil : held.map { $0.id.uuidString }
        var times: [String: Int] = [:]
        var lines: [String] = []
        if notFarming { lines.append(String(localized: "I am not farming during this visit.")) }
        if let prioritizeReward {
            lines.append(prioritizeReward ? String(localized: "Put the closest Omnidex reward first this visit.")
                         : String(localized: "Skip reward priority this visit."))
        }
        let preferred = open.first { $0.id == firstGoalID && !ids.contains($0.id) }
        self.firstGoalID = preferred?.id.uuidString
        if let preferred { lines.append(String(localized: "Try “\(names.playerGoal(preferred))” first if it fits.")) }
        if lowestFavorFirst { lines.append(String(localized: "For an extra Neighbor visit, suggest the lowest recorded favor first.")) }
        if let collectionFocus {
            lines.append(collectionFocus == .leastComplete
                         ? String(localized: "Try my least explored Omnidex category this visit.")
                         : String(localized: "Try the Omnidex category closest to finishing this visit."))
        }
        if !deferred.isEmpty {
            let goals = Self.visitList(deferred.map(names.playerGoal))
            lines.append(String(localized: "Skip for this visit: \(goals)"))
        }
        if !held.isEmpty {
            let goals = Self.visitList(held.map(names.playerGoal))
            lines.append(String(localized: "Keep supplies even if skipped: \(goals)"))
        }
        for goal in open where !ids.contains(goal.id) {
            if let time = estimates[goal.id] {
                times[goal.id.uuidString] = time
                lines.append(String(localized: "Allow \(time) min for “\(names.playerGoal(goal))” this visit."))
            }
        }
        self.estimates = times
        summary = lines.joined(separator: "\n")
    }

    var draft: String {
        let question = minutes.map { String(localized: "What should I do first? I have \($0) minutes.") }
            ?? String(localized: "What should I do first?")
        return summary.isEmpty ? question : question + "\n" + summary
    }

    private static func visitList(_ items: [String]) -> String {
        // Keep the existing English draft punctuation. Other languages use their own list grammar.
        PlayerLanguage.locale.language.languageCode?.identifier == "en" ? items.joined(separator: ", ")
            : items.formatted(.list(type: .and).locale(PlayerLanguage.locale))
    }
}

/// Keep the same editor value alive while SwiftUI removes or recreates its presentation.
/// Clearing an edit must not invalidate bindings still held by the outgoing editor.
final class PersonalStepDraft: ObservableObject, Identifiable {
    let id: UUID
    @Published var step: PersonalVisitStep

    init(_ step: PersonalVisitStep) {
        id = step.id
        self.step = step
    }
}

/// A visit's temporary choices follow Today between the compact dock and the wide book.
/// Saved goals and readings still belong to their existing journals.
final class TodayVisitDraft: ObservableObject {
    @Published var minutes: String
    @Published var focus: CollectionFocus?
    @Published var lowestFavorFirst = false
    @Published var skipped: Set<UUID> = []
    @Published var reserveGoalIDs: Set<UUID> = []
    @Published var firstGoalID: UUID?
    @Published var estimates: [UUID: Int] = [:]
    @Published var finished: (goal: PlayGoal, before: String, after: String)?
    @Published var outingMood: JournalOuting.Mood?
    @Published var notFarming = false
    @Published var farmingSkipped: Set<UUID> = []
    @Published var inlineStep: PersonalStepDraft?
    @Published var changingSteps = false
    @Published var showRouteChoices = false
    @Published var revealRouteRevision = 0
    var allSkipped: Set<UUID> { skipped.union(farmingSkipped) }
    var scope: PlayGoalScope?
    var selectedPlanet: FirstMoveView.Planet?
    var selectionPlanets: [FirstMoveView.Planet]?
    var lastPlan: PlayGoals?

    init(minutes: String = "") { self.minutes = minutes }

    func agenda(for plan: PlayGoals, at date: Date) -> PlayAgenda? {
        guard validMinutes(minutes) else { return nil }
        return plan.forVisit(estimates: estimates).agenda(availableMinutes: Int(minutes), skipping: allSkipped,
                                                         firstGoalID: firstGoalID, reserveGoalIDs: reserveGoalIDs, on: date)
    }

    func enter(_ scope: PlayGoalScope, plan: PlayGoals) {
        if self.scope == scope {
            if let lastPlan {
                estimates = estimates.filter { id, _ in
                    let current = plan.goals.first { $0.id == id }
                    return current?.isOpen == true && current?.minutes == lastPlan.goals.first { $0.id == id }?.minutes
                }
            }
            self.lastPlan = plan
            return
        }
        self.scope = scope
        lastPlan = plan
        focus = nil
        lowestFavorFirst = false
        skipped = []
        reserveGoalIDs = []
        firstGoalID = nil
        estimates = [:]
        finished = nil
        outingMood = nil
        notFarming = false
        farmingSkipped = []
        inlineStep = nil
        changingSteps = false
        showRouteChoices = false
    }
}

struct FirstMoveView: View {
    enum SampleExit: String, CaseIterable {
        case journal = "Journal", market = "Market", almanac = "Almanac"

        var title: String {
            switch self {
            case .journal: String(localized: "Journal")
            case .market: String(localized: "Market")
            case .almanac: String(localized: "Almanac")
            }
        }

        var symbol: String {
            switch self {
            case .journal: "book.closed"
            case .market: "tag"
            case .almanac: "sparkle"
            }
        }
    }
    struct Planet: Hashable {
        let origin: DeviceJournal.Origin
        let role: PlanetReading.Role

        var title: String {
            let source = origin == .planetCard ? String(localized: "Planet Card") : String(localized: "Files")
            return String(localized: "Planet \(role.uid) · \(role.serverTitle) · \(source)")
        }

        /// Older Shortcuts can still pass a label copied before the planet picker was localized.
        func legacyShortcutLabel(named name: String?) -> String {
            let source = origin == .planetCard ? "Planet Card" : "Files"
            let label = "Planet \(role.uid) · \(role.server) · \(source)"
            return name.map { "\($0) · \(label)" } ?? label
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
    private let exitSample: ((SampleExit) -> Void)?
    private let adjacentOrbitPlanet: Planet?
    private let showRoomChrome: Bool
    private let loadPlanetNames: @MainActor () async -> [Planet: String]
    @State private var planetNames: [Planet: String] = [:]
    @State private var planet: Planet?
    @StateObject private var visitDraft: TodayVisitDraft
    @FocusState private var editingMinutes: Bool
    @Environment(\.dynamicTypeSize) private var timeTextSize
    @ScaledMetric(relativeTo: .body) private var minutesFieldWidth: CGFloat = 48

    init(files: DeviceJournal, cards: DeviceJournal, planets: [Planet], initial: Planet?, minutes: String = "",
         inBook: Bool = false, planChanged: (() -> Void)? = nil, openReadingStatus: (() -> Void)? = nil,
         sharedDraft: TodayVisitDraft? = nil, adjacentOrbitPlanet: Planet? = nil, showRoomChrome: Bool = true) {
        goals = .device
        sample = false
        initialGoalID = nil
        cardJournal = cards
        cardsChanged = nil
        self.inBook = inBook
        self.planChanged = planChanged
        self.openReadingStatus = openReadingStatus
        exitSample = nil
        self.adjacentOrbitPlanet = adjacentOrbitPlanet
        self.showRoomChrome = showRoomChrome
        loadPlanetNames = { await Planet.savedNames(for: planets, files: files, cards: cards) }
        readings = { choice in
            guard let choice else { return (.personal, []) }
            let journal = choice.origin == .planetCard ? cards : files
            let scope = PlayGoalScope(journalID: try await journal.journalID(), role: choice.role)
            return (scope, try await journal.readings(for: choice.role))
        }
        self.planets = planets
        _planet = State(initialValue: sharedDraft?.selectionPlanets == planets ? sharedDraft?.selectedPlanet : initial)
        _visitDraft = StateObject(wrappedValue: sharedDraft ?? TodayVisitDraft(minutes: minutes))
    }

    /// Stay in the open timeline, including its in-memory sample journal.
    init(goals: PlayGoalJournal, scope: PlayGoalScope, cards: [PlanetReading], sample: Bool, firstGoalID: UUID? = nil,
         cardJournal: DeviceJournal? = nil, cardsChanged: (([PlanetReading]) -> Void)? = nil,
         exitSample: ((SampleExit) -> Void)? = nil) {
        self.goals = goals
        self.sample = sample
        initialGoalID = firstGoalID
        planets = []
        self.cardJournal = cardJournal
        self.cardsChanged = cardsChanged
        inBook = false
        planChanged = nil
        openReadingStatus = nil
        self.exitSample = exitSample
        adjacentOrbitPlanet = nil
        showRoomChrome = true
        loadPlanetNames = { [:] }
        readings = { _ in
            guard let cardJournal, let role = scope.role else { return (scope, cards) }
            return (scope, try await cardJournal.readings(for: role))
        }
        _visitDraft = StateObject(wrappedValue: TodayVisitDraft(minutes: sample ? "15" : ""))
    }

    var body: some View {
        let connected = planets.isEmpty || planet?.origin == .planetCard ? cardJournal : nil
        FirstMoveDetails(goals: goals, sample: sample, readings: { try await readings(planet) },
                         initialGoalID: initialGoalID, cardJournal: connected, cardsChanged: cardsChanged,
                         inBook: inBook, planChanged: planChanged, openReadingStatus: openReadingStatus,
                         exitSample: exitSample, showVisitLead: adjacentOrbitPlanet == nil,
                         showRoomChrome: showRoomChrome, draft: visitDraft, planControl: {
                if !planets.isEmpty {
                    Menu {
                        Button { selectPlan(nil) } label: {
                            if planet == nil { Label(String(localized: "My device plan"), systemImage: "checkmark") }
                            else { Text(String(localized: "My device plan")) }
                        }
                        ForEach(planets, id: \.self) { choice in
                            Button { selectPlan(choice) } label: {
                                let title = choice.displayTitle(named: planetNames[choice])
                                if planet == choice { Label(title, systemImage: "checkmark") }
                                else { Text(title) }
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text("Plan").foregroundStyle(.secondary)
                            Text(planet.map { planetNames[$0] ?? String(localized: "Planet \($0.role.uid)") } ?? String(localized: "My device plan"))
                                .fontWeight(.semibold)
                                .lineLimit(timeTextSize.isAccessibilitySize ? nil : 1)
                            Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).accessibilityHidden(true)
                        }
                        .font(.caption)
                        .frame(minHeight: 44)
                    }
                    .accessibilityLabel("Plan")
                    .accessibilityValue(planet.map { $0.displayTitle(named: planetNames[$0]) } ?? String(localized: "My device plan"))
                    .accessibilityIdentifier("first-move-plan-picker")
                }
            }, timeControl: { savedMinutes in
                bookTime(savedMinutes: savedMinutes)
            })
        .id(planet)
        .task(id: planets) {
            visitDraft.selectionPlanets = planets
            visitDraft.selectedPlanet = planet
            let names = await loadPlanetNames()
            if !Task.isCancelled { planetNames = names }
        }
        .navigationTitle(inBook ? String(localized: "Today") : (sample ? String(localized: "Sample visit") : String(localized: "First move")))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(OrbitPalette.night, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar {
            if showRoomChrome {
                ToolbarItemGroup(placement: .keyboard) {
                    Button("Clear minutes") { visitDraft.minutes = "" }
                        .disabled(visitDraft.minutes.isEmpty)
                    Spacer()
                    Button("Done") { editingMinutes = false }
                }
            }
        }
    }

    private func selectPlan(_ choice: Planet?) {
        visitDraft.selectionPlanets = planets
        visitDraft.selectedPlanet = choice
        planet = choice
    }

    private func bookTime(savedMinutes: Int?) -> some View {
        let layout = timeTextSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 8))
        return layout {
            Text("I have").font(.system(.headline, design: .rounded).weight(.semibold))
            HStack(spacing: 5) {
                TextField("Minutes for this visit", text: $visitDraft.minutes,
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
                            visitDraft.minutes = String(minutes)
                        }
                    }
                    Button("Use the saved time") {
                        editingMinutes = false
                        visitDraft.minutes = ""
                    }
                    .disabled(visitDraft.minutes.isEmpty)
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

private struct FirstMoveDetails<PlanControl: View, TimeControl: View>: View {
    @Environment(\.gameNames) private var gameNames
    let goals: PlayGoalJournal
    let sample: Bool
    let readings: @MainActor () async throws -> (PlayGoalScope, [PlanetReading])
    let initialGoalID: UUID?
    let cardJournal: DeviceJournal?
    let cardsChanged: (([PlanetReading]) -> Void)?
    let inBook: Bool
    let planChanged: (() -> Void)?
    let openReadingStatus: (() -> Void)?
    let exitSample: ((FirstMoveView.SampleExit) -> Void)?
    let showVisitLead: Bool
    let showRoomChrome: Bool
    @ObservedObject var draft: TodayVisitDraft
    @ViewBuilder let planControl: () -> PlanControl
    @ViewBuilder let timeControl: (Int?) -> TimeControl
    private struct Visit {
        let scope: PlayGoalScope
        let readings: [PlanetReading]
        let progress: OmnidexProgress?
        var plan: PlayGoals
        var rosterCard: PlanetReading? { readings.first { $0.roster != nil } }
        var usesShop: Bool { scope == .personal ? !plan.watches.isEmpty : !plan.cropBag.isEmpty }
    }

    @State private var saved: Visit?
    @State private var unavailableChoice = false
    @State private var choosingFirst = false
    @State private var rewardOverride: Bool?
    @State private var estimating: (goal: PlayGoal, resume: Bool)?
    @State private var duration = ""
    @State private var editing: PlayGoal?
    @State private var goalMoment: GoalMoment?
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
    @State private var sheetStep: PersonalStepDraft?
    @State private var revealedStepID: UUID?
    @State private var stepFailed = false
    @State private var visitClock = Date.now
    @State private var publicBrief: TodayBrief?
    @State private var openedBrief: TodayBrief.Row?
    @State private var showingCatchUp = false
    @State private var noConnection = false
    @State private var leavingSample: FirstMoveView.SampleExit?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The visit is a working surface in both the room and a standalone goal link.
    private var glassFill: Color {
        reduceTransparency ? OrbitPalette.night : OrbitPalette.panel
    }

    private var compactVisit: Bool { inBook || sample }

    private func leadsWithPublicBrief(_ visit: Visit, agenda: PlayAgenda?) -> Bool {
        guard !sample, visit.scope.role == nil, !visit.plan.goals.contains(where: \.isOpen),
              visit.plan.checklist?.advice() == nil, agenda?.personalSteps.isEmpty == true,
              visit.plan.watches.isEmpty, draft.minutes != "0" else { return false }
        return true
    }

    private func playerTitle(_ goal: PlayGoal) -> String {
        gameNames.playerGoal(goal)
    }

    private func glassPanel<Content: View>(framed: Bool = true, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10, content: content)
            .padding(framed ? 12 : 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(framed ? glassFill : .clear, in: RoundedRectangle(cornerRadius: 18))
            .overlay {
                if framed { RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(0.24)).allowsHitTesting(false) }
            }
    }

    /// Use the same agenda as the route below; the lead never promises a different plan.
    @ViewBuilder private func visitLead(at now: Date, agenda: PlayAgenda?, route: @escaping () -> Void) -> some View {
        if let saved {
            glassPanel(framed: !compactVisit) {
                if sample {
                    Text("Sample planet · changes discarded on leaving")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                } else if let name = saved.readings.first?.planetName {
                    Text(name).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                if draft.minutes == "0" {
                    Text("That’s your visit").font(.system(.title2, design: .rounded, weight: .bold))
                    Text("You used the time you planned. You can choose more time whenever you feel like it.").font(.subheadline)
                } else if !validMinutes(draft.minutes) {
                    Text("Choose your visit time").font(.system(.title2, design: .rounded, weight: .bold))
                    Text("Enter whole minutes to see which steps fit.").font(.subheadline)
                } else if saved.scope == .personal, let agenda, let shop,
                   saved.plan.watches.contains(where: { $0.evaluate(shop, at: now).reached }),
                   let reason = shop.watchLead(at: now, minutes: Int(draft.minutes) ?? saved.plan.minutes,
                                               agenda: agenda, watches: saved.plan.watches, names: gameNames, language: .player) {
                    Text("A price target is ready").font(.system(.title2, design: .rounded, weight: .bold))
                    Text(reason).font(.subheadline)
                    RoomLink { HomeShopView() } label: { OrbitHomeAction(title: String(localized: "Check bids"), prominent: true) }
                        .buttonStyle(.plain)
                } else if let goal = agenda?.selected.first {
                    Text(playerTitle(goal)).font(.system(.title2, design: .rounded, weight: .bold))
                    Text(goal.minutes.map { String(localized: "You said · Priority \(goal.priority)/5 · \($0) min") }
                         ?? String(localized: "You said · Priority \(goal.priority)/5"))
                        .font(.subheadline).foregroundStyle(.secondary)
                    Button(action: route) { OrbitHomeAction(title: String(localized: "See this step"), prominent: true) }
                        .buttonStyle(.plain)
                } else if sample && saved.plan.goals.isEmpty {
                    Text("Make a little time for your planet").font(.system(.title2, design: .rounded, weight: .bold))
                    Text("Water the plum trees in 5 minutes, then pick fruit in 10. Try changing the order or the time.")
                        .font(.subheadline)
                    Button(action: addSampleGoals) { OrbitHomeAction(title: String(localized: "Try two sample goals"), prominent: true) }
                        .buttonStyle(.plain).disabled(updating)
                } else if let suggestion = saved.progress?.unfinished(draft.focus ?? saved.plan.collectionFocus ?? .nearestFinish).first {
                    Text("Open \(CollectionVisit.displayCategory(suggestion.category)) in your Omnidex")
                        .font(.system(.title2, design: .rounded, weight: .bold))
                    Text("\(suggestion.collected) of \(suggestion.total) recorded · Time needed is unknown")
                        .font(.subheadline)
                    Button(action: route) { OrbitHomeAction(title: String(localized: "See today’s route"), prominent: true) }
                        .buttonStyle(.plain)
                } else if leadsWithPublicBrief(saved, agenda: agenda) {
                    publicBriefRows(lead: true)
                } else {
                    Text("Make this visit your own").font(.system(.title3, design: .rounded, weight: .bold))
                    Text("No saved goal fits this visit yet.").font(.subheadline)
                    Button { editing = PlayGoal(title: "") } label: { OrbitHomeAction(title: String(localized: "Add a goal"), prominent: true) }
                        .buttonStyle(.plain)
                        // The smaller offer steps aside while this one shows, so one button answers to the name.
                        .accessibilityIdentifier("first-move-add-goal")
                        .disabled(updating)
                }
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        } else {
            glassPanel(framed: !compactVisit) {
                if failed {
                    Text("Couldn’t open this plan").font(.headline)
                    Button("Try again") { attempt += 1 }
                        .buttonStyle(VisitOutlineButtonStyle())
                } else {
                    ProgressView("Opening your visit…").frame(minHeight: 76, alignment: .leading)
                }
            }
            .listRowBackground(Color.clear).listRowSeparator(.hidden)
        }
    }

    /// True while the lead is the one that offers a new goal. The smaller offer below it or in the title bar then
    /// steps aside. This follows the order of the lead's own cases in `visitLead`; change the two together.
    private func leadOffersNewGoal(at now: Date, agenda: PlayAgenda?) -> Bool {
        guard showVisitLead, let saved, draft.minutes != "0", validMinutes(draft.minutes) else { return false }
        if leadsWithPublicBrief(saved, agenda: agenda) { return false }
        if saved.scope == .personal, let agenda, let shop,
           saved.plan.watches.contains(where: { $0.evaluate(shop, at: now).reached }),
           shop.watchLead(at: now, minutes: Int(draft.minutes) ?? saved.plan.minutes,
                          agenda: agenda, watches: saved.plan.watches, names: gameNames, language: .player) != nil {
            return false
        }
        if agenda?.selected.first != nil { return false }
        if sample && saved.plan.goals.isEmpty { return false }
        let focus = draft.focus ?? saved.plan.collectionFocus ?? .nearestFinish
        return saved.progress?.unfinished(focus).first == nil
    }

    private var moodMenu: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout())
        return Menu {
            Button("Plan my visit") {
                draft.outingMood = nil
                draft.notFarming = false
                draft.farmingSkipped = []
            }
            Button("Not farming") {
                draft.outingMood = nil
                draft.notFarming = true
            }
            ForEach(JournalOuting.Mood.allCases, id: \.self) { mood in
                Button(mood.title(copy: .player)) {
                    draft.outingMood = mood
                    draft.notFarming = false
                    draft.farmingSkipped = []
                }
            }
        } label: {
            layout {
                Text(draft.notFarming ? String(localized: "and I am") : String(localized: "and I feel like")).font(.system(.headline, design: .rounded))
                Text(draft.outingMood?.title(copy: .player) ?? (draft.notFarming ? String(localized: "not farming") : String(localized: "making a plan")))
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(OrbitPalette.honeyInk)
                    .padding(.horizontal, 12).frame(minHeight: 44)
                    .background(OrbitPalette.honey, in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Visit mood")
        .accessibilityValue(draft.outingMood?.title(copy: .player) ?? (draft.notFarming ? String(localized: "Not farming") : String(localized: "Making a plan")))
        .disabled(saved == nil)
    }

    @ViewBuilder private var moodDetails: some View {
        if let saved {
            if draft.notFarming {
                DisclosureGroup("Choose farming steps to leave out") {
                    Text("Choose from your open goals. The steps stay saved, and their time becomes available for this visit.")
                        .font(.footnote).foregroundStyle(.secondary)
                    ForEach(saved.plan.goals.filter(\.isOpen)) { goal in
                        let excluded = draft.farmingSkipped.contains(goal.id)
                        Button {
                            if excluded { draft.farmingSkipped = draft.farmingSkipped.subtracting([goal.id]) }
                            else { draft.farmingSkipped = draft.farmingSkipped.union([goal.id]) }
                        } label: {
                            HStack {
                                Image(systemName: excluded ? "checkmark.circle.fill" : "circle")
                                    .accessibilityHidden(true)
                                Text(playerTitle(goal))
                                Spacer()
                                Text(excluded ? String(localized: "Left out") : String(localized: "Available")).font(.caption.weight(.semibold))
                            }
                        }
                        .buttonStyle(VisitTextButtonStyle())
                        .accessibilityLabel(excluded ? String(localized: "Bring back \(playerTitle(goal))", locale: PlayerLanguage.locale) : String(localized: "Leave out \(playerTitle(goal))", locale: PlayerLanguage.locale))
                        .accessibilityAddTraits(excluded ? .isSelected : [])
                    }
                }
            }
            if let outingMood = draft.outingMood {
                RoomLink("Take me somewhere") {
                    JournalOutingView(scope: saved.scope, goals: goals, sample: sample,
                                      name: saved.readings.first?.planetName ?? String(localized: "Your journal"),
                                      mood: outingMood, minutes: max(1, Int(draft.minutes) ?? saved.plan.minutes ?? 15))
                }
                Text("An outing leaves your saved goals and visit plan as they are.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func askVisit(_ saved: Visit) -> some View {
        PlanetChat(scope: saved.scope, cards: saved.readings, goals: goals, sample: sample,
                   visit: VisitQuestion(plan: saved.plan, minutes: Int(draft.minutes), skipping: draft.allSkipped,
                                        estimates: draft.estimates, firstGoalID: draft.firstGoalID, collectionFocus: draft.focus,
                                        reserving: draft.reserveGoalIDs, lowestFavorFirst: draft.lowestFavorFirst,
                                        notFarming: draft.notFarming, prioritizeReward: rewardOverride, names: gameNames))
    }

    @ViewBuilder private var standaloneDock: some View {
        if !inBook, let saved {
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
            layout {
                if exitSample != nil {
                    Group {
                        if dynamicTypeSize.isAccessibilitySize {
                            Menu("Leave sample") {
                                ForEach(FirstMoveView.SampleExit.allCases, id: \.self) { room in
                                    Button(room.title) { leavingSample = room }
                                }
                            }
                            .frame(minHeight: 44)
                        } else {
                            HStack(spacing: 4) {
                                VStack(spacing: 3) {
                                    Image(systemName: "sun.max").accessibilityHidden(true)
                                    Text("Today").font(.caption.weight(.semibold))
                                }
                                .frame(maxWidth: .infinity, minHeight: 48)
                                .background(.white.opacity(0.13), in: Capsule())
                                .accessibilityAddTraits(.isSelected)
                                ForEach(FirstMoveView.SampleExit.allCases, id: \.self) { room in
                                    Button { leavingSample = room } label: {
                                        VStack(spacing: 3) {
                                            Image(systemName: room.symbol).accessibilityHidden(true)
                                            Text(room.title).font(.caption.weight(.semibold))
                                        }
                                        .frame(maxWidth: .infinity, minHeight: 48)
                                        .contentShape(Rectangle())
                                    }
                                    .accessibilityHint("Leave the sample and open your \(room.title).")
                                }
                            }
                        }
                    }
                    .padding(4)
                    .background(reduceTransparency ? OrbitPalette.night : OrbitPalette.navigationGlass.opacity(0.35), in: Capsule())
                    .overlay { Capsule().strokeBorder(.white.opacity(0.30)).allowsHitTesting(false) }
                }
                RoomLink { askVisit(saved) } label: {
                    HStack(spacing: 5) {
                        if let mark = UIImage(named: "on-dark-2048x1581") {
                            Image(uiImage: mark).renderingMode(.original).resizable().scaledToFit()
                                .frame(width: 26, height: 26).accessibilityHidden(true)
                        }
                        Text("Ask").font(.caption.weight(.semibold))
                    }
                    .padding(.horizontal, 12)
                    .frame(minHeight: 48)
                    .background(reduceTransparency ? OrbitPalette.night : OrbitPalette.navigationGlass.opacity(0.35), in: Capsule())
                    .overlay { Capsule().strokeBorder(.white.opacity(0.30)).allowsHitTesting(false) }
                }
                .accessibilityLabel("Ask Sprout")
                .disabled(updating)
            }
            .padding(.horizontal, 12).padding(.vertical, 4)
            .buttonStyle(.borderless)
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .background(OrbitPalette.dayHorizon.ignoresSafeArea(edges: .bottom))
        }
    }

    @ViewBuilder private func priceTargets(_ saved: Visit, at now: Date, lead: String?) -> some View {
        if saved.scope == .personal, let shop, let end = shop.endsAt {
            let hits = saved.plan.watches.compactMap { watch -> (PriceWatch, MarketAdvice)? in
                let result = watch.evaluate(shop, at: now, language: .player)
                return result.reached ? (watch, result.advice) : nil
            }
            if !hits.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    if let lead { Text(lead).font(.headline) }
                    ForEach(hits, id: \.0.id) { watch, advice in
                        Text(gameNames.playerWatch(watch)).font(.headline)
                        MarketAdviceView(advice: advice)
                    }
                    let travel = hits.contains { $0.1.visitCode != nil }
                    Text("Period ends \((travel ? shop.comparisonEnd ?? end : end).formatted())").font(.subheadline)
                    Text("Shop observed \(shop.observedAt.formatted())").font(.footnote)
                    Text("Check the bid in game. This shop has no planet ID.").font(.footnote)
                }
            }
        }
    }

    @ViewBuilder private func marketReading(at now: Date) -> some View {
        if let saved, showsMarket(for: saved) {
            Section(shop == nil ? String(localized: "Not known yet · Market") : String(localized: "Market for this visit")) {
                if let shop {
                    LabeledContent("Observed", value: shop.observedAt.formatted())
                    Text(shop.period(at: now, language: .player)).font(.footnote).foregroundStyle(.secondary)
                    ForEach(Array(shop.bids.prefix(2).enumerated()), id: \.offset) { _, bid in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(gameNames.playerBid(bid)).font(.subheadline.weight(.semibold))
                            Text(shop.price(for: bid, language: .player)).font(.caption)
                        }
                    }
                    ForEach(shop.unavailableBoards ?? [], id: \.self) { board in
                        Text("\(board.displayTitle) was unavailable during this read.").font(.footnote).foregroundStyle(.secondary)
                    }
                    if shop.board != nil, let end = shop.comparisonEnd, now >= end {
                        Text("The saved buyer comparison has ended. Read the crop board with the home bids before traveling.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } else {
                    Text(shopFailed ? String(localized: "Couldn’t open the saved shop display.") : String(localized: "No home bids saved on this device."))
                        .font(.footnote).foregroundStyle(.secondary)
                    if inBook {
                        Text("Open Starmigo to read home prices and the current buyer board.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                Button("Read current Starmigo prices") { readingShop = true }
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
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
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    private func applyCardReadings(_ cards: [PlanetReading], scope: PlayGoalScope, role: PlanetReading.Role) {
        guard let current = saved, current.scope == scope else { return }
        guard current.readings != cards,
              (cards.first?.observedAt ?? .distantPast) >= (current.readings.first?.observedAt ?? .distantPast) else { return }
        saved = Visit(scope: scope, readings: cards,
                      progress: OmnidexProgress(for: role, in: cards), plan: current.plan)
        cardCheckMessage = String(localized: "Planet Card updated for this visit.")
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
                cardCheckMessage = String(localized: "Couldn’t update this planet. You can reopen its card to check the sign-in.")
            }
        }
    }

    private func tryEstimate(_ goal: PlayGoal) -> some View {
        Button {
            duration = ""
            estimating = (goal, false)
            if compactVisit { draft.showRouteChoices = true }
        } label: {
            if let minutes = draft.estimates[goal.id] {
                Text("This visit only · \(minutes) min")
            } else {
                Text("Try a different time")
            }
        }
        .accessibilityValue(playerTitle(goal))
        .tint(inBook ? OrbitPalette.paper : nil)
        .disabled(updating)
    }

    @ViewBuilder private func firstChoice(in visit: PlayGoals, agenda: PlayAgenda, scope: PlayGoalScope) -> some View {
        let open = visit.goals.filter { $0.isOpen }
        let preferred = open.first { $0.id == draft.firstGoalID }
        if unavailableChoice && draft.firstGoalID == nil {
            Text("That goal wasn’t open when this visit started.").font(.footnote)
        }
        if open.count > 1 || preferred != nil {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    choosingFirst.toggle()
                }
            } label: {
                HStack {
                    Text(preferred.map { String(localized: "First choice · \(playerTitle($0))") }
                         ?? String(localized: "Choose a first goal"))
                    Spacer(minLength: 4)
                    Image(systemName: choosingFirst ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .accessibilityHidden(true)
                }
            }
            .buttonStyle(VisitTextButtonStyle())
            .accessibilityIdentifier("today-first-goal-choice")
            .accessibilityValue(choosingFirst ? String(localized: "Expanded") : String(localized: "Collapsed"))
            .accessibilityHint("Reorders goals for this visit only. Your saved priorities stay the same.")
            .disabled(updating)
            if choosingFirst {
                if preferred != nil {
                    Button("Use usual goal order") {
                        draft.firstGoalID = nil
                        choosingFirst = false
                    }
                }
                ForEach(open) { goal in
                    let label = playerTitle(goal) + (goal.minutes.map { String(localized: " · \($0) min", locale: PlayerLanguage.locale) } ?? "")
                    let preview = visit.firstChoicePreview(goal.id, in: agenda, names: gameNames, language: .player)
                    Button {
                        draft.firstGoalID = goal.id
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
                    .disabled(draft.allSkipped.contains(goal.id))
                }
            }
            if let choice = LocalPlanetSession.firstChoiceAdvice(draft.firstGoalID, in: agenda, interactive: true, names: gameNames, language: .player) {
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
                .accessibilityHint("Checks the clues for “\(playerTitle(goal))” without changing this visit.")
                .disabled(updating)
        }
    }

    @ViewBuilder private func resumeBookmark(in visit: PlayGoals, agenda: PlayAgenda, scope: PlayGoalScope) -> some View {
        if let offer = visit.bookmarkOffer(in: agenda, preferring: draft.firstGoalID, names: gameNames, language: .player) {
            Button {
                if offer.needsTime {
                    duration = ""
                    estimating = (offer.goal, true)
                } else {
                    draft.firstGoalID = offer.goal.id
                    choosingFirst = false
                }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    let title = playerTitle(offer.goal)
                    Text(offer.needsTime ? String(localized: "Try a time for “\(title)”") : String(localized: "Resume “\(title)”"))
                    Text(offer.bookmark.text).foregroundStyle(.primary).lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 3)
                    if let note = offer.goal.note {
                        Text(note).lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2).foregroundStyle(.secondary)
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
        if draft.focus != nil {
            Button("Use usual focus · \(usual.playerTitle)") { draft.focus = nil }
                .disabled(updating)
        } else if let other = saved.progress?.alternative(to: usual) {
            Button("Try \(other.focus.playerTitle.lowercased()) · \(CollectionVisit.displayCategory(other.visit.category))") {
                draft.focus = other.focus
            }
            .disabled(updating)
            Text("Changes this visit only.").font(.footnote).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func skipOptions(for goal: PlayGoal, onPlanet: Bool) -> some View {
        let held = draft.reserveGoalIDs.contains(goal.id)
        Button("Skip goal for now") { draft.skipped.insert(goal.id) }
            .accessibilityValue(playerTitle(goal))
            .accessibilityHint(held ? String(localized: "Keeps the supplies you set aside.") : String(localized: "Frees its time and automatic packing for this visit."))
            .tint(inBook ? OrbitPalette.paper : nil)
            .disabled(updating)
        if onPlanet, !held, goal.recipe != nil || goal.giftVisit != nil {
            Button(goal.giftVisit == nil ? String(localized: "Skip and keep ingredients") : String(localized: "Skip and keep gift")) {
                draft.reserveGoalIDs.insert(goal.id)
                draft.skipped.insert(goal.id)
            }
            .accessibilityValue(playerTitle(goal))
            .accessibilityHint("Leaves this goal open and sets aside its saved batch or gift before pricing the surplus.")
            .tint(inBook ? OrbitPalette.paper : nil)
            .disabled(updating)
        }
    }

    private func suggestions(at now: Date, visit: PlayGoals?, agenda: PlayAgenda?, wide: Bool) -> some View {
        Group {
            if let saved {
                if let finished = draft.finished, saved.plan.goals.contains(where: { $0.id == finished.goal.id && $0.completed }) {
                    Button("Undo finish · \(playerTitle(finished.goal))") {
                        let restored = draft.minutes == finished.after ? finished.before : draft.minutes
                        change(finished.goal, completed: false, minutes: restored)
                    }
                    .accessibilityIdentifier("undo-first-goal")
                    .tint(inBook ? OrbitPalette.honey : nil)
                    .disabled(updating)
                }
                if draft.minutes == "0" {
                    Text("That’s all the time planned. Enter more minutes to keep playing.")
                    personalSteps(at: now, agenda: agenda, inline: inBook || wide)
                } else if let visit, let agenda {
                    if saved.scope.role != nil {
                        let rewardFirst = rewardOverride ?? saved.plan.prioritizeReward ?? false
                        // The visit itself stays on top. Its choices sit behind Change the plan, like the others.
                        if !compactVisit || draft.showRouteChoices || !saved.plan.goals.contains(where: \.isOpen) {
                            Toggle("Omnidex reward first", isOn: Binding(get: { rewardFirst }, set: { rewardOverride = $0 }))
                                .accessibilityHint("Changes this visit only. Your scheduled goals stay in order.")
                        }
                        if rewardFirst {
                            RewardFirstMove(scope: saved.scope, readings: saved.readings, plan: saved.plan,
                                            sample: sample, packing: agenda.packingGoals)
                        }
                    }
                    if agenda.selected.isEmpty {
                        firstChoice(in: visit, agenda: agenda, scope: saved.scope)
                    }
                    if !choosingFirst { resumeBookmark(in: visit, agenda: agenda, scope: saved.scope) }
                    let lead = shop?.watchLead(at: now, minutes: Int(draft.minutes) ?? saved.plan.minutes,
                                               agenda: agenda, watches: saved.plan.watches, names: gameNames, language: .player)
                    if let lead { priceTargets(saved, at: now, lead: lead) }
                    let focus = draft.focus ?? saved.plan.collectionFocus ?? .nearestFinish
                    let suggestion = saved.progress?.unfinished(focus).first
                    let advice = LocalPlanetSession.firstMoveAdvice(plan: saved.plan, agenda: agenda,
                                                                    visit: suggestion, focus: focus,
                                                                    rosterCard: saved.rosterCard,
                                                                    interactiveRows: true, lowestFavorFirst: draft.lowestFavorFirst,
                                                                    includeCollectionLine: false, names: gameNames, playerFacing: true)
                    let firstPackingID = agenda.packingGoals.first?.id
                    ForEach(Array(advice.scheduled.enumerated()), id: \.element.goal.id) { index, step in
                        let goal = step.goal
                        scheduledGoal(step, position: index + 1, hasNext: index + 1 < advice.scheduled.count) {
                            if goal.id == firstPackingID {
                                RecipeIngredientLink(agenda: agenda, journal: goals, scope: saved.scope, sample: sample) { updated in
                                    self.saved?.plan = updated
                                }
                            }
                            if index == 0 {
                                let remaining = (Int(draft.minutes) ?? saved.plan.minutes).map { $0 - (goal.minutes ?? 0) }
                                Button {
                                    change(goal, completed: true, minutes: remaining.map(String.init) ?? draft.minutes)
                                } label: {
                                    Text(compactVisit && remaining.map({ $0 > 0 }) == true
                                         ? String(localized: "Finish · \(remaining ?? 0) min left") : finishLabel(remaining))
                                        .font(compactVisit ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
                                }
                                .accessibilityLabel(finishLabel(remaining))
                                .accessibilityIdentifier("finish-first-goal")
                                .buttonStyle(VisitOutlineButtonStyle())
                                .disabled(updating)
                                if !compactVisit || draft.showRouteChoices || draft.firstGoalID != nil {
                                    firstChoice(in: visit, agenda: agenda, scope: saved.scope)
                                }
                            }
                            // Someone who chose this sighting for the visit needs its clues to do it, not to change the plan.
                            if !compactVisit || draft.showRouteChoices || goal.id == draft.firstGoalID {
                                savedClue(for: goal, scope: saved.scope)
                            }
                            if !compactVisit || draft.showRouteChoices {
                                if goal.setup != nil {
                                    Button("Check setup and backpack") {
                                        editing = saved.plan.goals.first { $0.id == goal.id }
                                    }
                                    .disabled(updating)
                                }
                                if index == 0 {
                                    Button(goal.bookmark == nil ? String(localized: "Leave a bookmark") : String(localized: "Update bookmark")) {
                                        editing = saved.plan.goals.first { $0.id == goal.id }
                                    }
                                    .disabled(updating)
                                }
                                tryEstimate(goal)
                                skipOptions(for: goal, onPlanet: saved.scope.role != nil)
                            }
                        }
                    }
                    ForEach(agenda.skipped) { goal in
                        Button("Bring back · \(playerTitle(goal))") {
                            draft.skipped.remove(goal.id)
                            draft.farmingSkipped.remove(goal.id)
                        }.disabled(updating)
                    }
                    if agenda.skipped.count > 1 {
                        Button("Bring back what I left out") {
                            draft.skipped.subtract(agenda.skipped.map(\.id))
                            draft.farmingSkipped.subtract(agenda.skipped.map(\.id))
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
                    if let suggestion {
                        collectionReading(suggestion, focus: focus, leading: leading && wanted == nil)
                    }
                    if advice.needsPublicBrief, lead == nil, !sample,
                       !(showVisitLead && leadsWithPublicBrief(saved, agenda: agenda)) {
                        publicBriefRows(lead: false)
                    }
                    ForEach(Array(advice.followUps.enumerated()), id: \.offset) { index, line in
                        let leads = index == 0 && leading && wanted == nil && suggestion == nil
                        Text(line).font(leads ? .headline : .body)
                            .textSelection(.enabled)
                    }
                    if let longer = agenda.longerVisit {
                        Button("Try \(longer.minutes) minutes") { draft.minutes = String(longer.minutes) }
                            .accessibilityHint("Replan this visit. Your usual budget stays the same.")
                            .disabled(updating)
                    }
                    if let addition = agenda.addingGoal {
                        Button("Keep all goals · Try \(addition.minutes) minutes") { draft.minutes = String(addition.minutes) }
                            .accessibilityHint("Add \(playerTitle(addition.goal)) to this visit. Your usual budget stays the same.")
                            .disabled(updating)
                    }
                    if !agenda.otherVisits.isEmpty {
                        DisclosureGroup("Fit another goal") {
                            Text("These totals keep your scheduled goals. Higher-priority goals that fit go first.")
                                .font(.footnote).foregroundStyle(.secondary)
                            ForEach(agenda.otherVisits.indices, id: \.self) { index in
                                let option = agenda.otherVisits[index]
                                Button("\(playerTitle(option.goal)) · Try \(option.minutes) minutes") {
                                    draft.minutes = String(option.minutes)
                                }
                                .disabled(updating)
                            }
                        }
                    }
                    if let suggestion {
                        CollectionVisitLink(categoryName: suggestion.category, journal: goals, scope: saved.scope, sample: sample)
                    }
                    if let card = saved.rosterCard, card.roster?.names.isEmpty == false {
                        if let roster = card.roster, roster.names.contains(where: { roster.favorLevel(for: $0) != nil }) {
                            Toggle("Lowest favor first", isOn: $draft.lowestFavorFirst)
                                .accessibilityHint("Changes extra visits and the Neighbor round. Your scheduled goals stay in order.")
                        }
                        NeighborVisitMove(card: card, plan: saved.plan, journal: goals, scope: saved.scope,
                                          lowestFavorFirst: draft.lowestFavorFirst) {
                            self.saved?.plan = $0
                        }
                        .disabled(updating)
                    }
                    collectionChoice(in: saved)
                    personalSteps(at: now, agenda: agenda, inline: inBook || wide)
                    if !inBook && saved.plan.checklist == nil && !saved.plan.goals.contains(where: \.isOpen) {
                        RoomLink("Match daily tasks") {
                            DailyGuideView(journal: goals, scope: saved.scope, sample: sample, sharedOnly: true)
                        }
                    }
                    if sample || (!advice.needsPublicBrief && !leadsWithPublicBrief(saved, agenda: agenda)) {
                        RoomLink("Check event deadlines") { GameEventCalendarView() }
                    }
                    if lead == nil { priceTargets(saved, at: now, lead: nil) }
                    if let firstPackingID, agenda.keptForLater.first?.id == firstPackingID {
                        RecipeIngredientLink(agenda: agenda, journal: goals, scope: saved.scope, sample: sample) {
                            self.saved?.plan = $0
                        }
                    }
                    ForEach(visit.openPackingGoals.filter { draft.reserveGoalIDs.contains($0.id) }) { goal in
                        Button("Keep only when scheduled · \(playerTitle(goal))") { draft.reserveGoalIDs.remove(goal.id) }
                            .accessibilityHint("Removes the extra reservation without changing your schedule.")
                            .disabled(updating)
                    }
                    RoomLink("Ask about this visit") {
                        askVisit(saved)
                    }
                    .disabled(updating)
                    if saved.scope.role != nil, !saved.plan.cropBag.isEmpty, let current = Binding($saved) {
                        RoomLink("Compare this visit’s surplus") {
                            BagSaleView(savedPlan: current.plan, journal: goals, scope: saved.scope, shop: $shop,
                                        sample: sample, estimates: draft.estimates, availableMinutes: Int(draft.minutes),
                                        skipped: draft.allSkipped, firstGoalID: draft.firstGoalID, reserveGoalIDs: $draft.reserveGoalIDs)
                        }
                    }
                    ForEach(agenda.needsEstimate) { goal in
                        Button("Estimate · \(playerTitle(goal))") { editing = goal }.disabled(updating)
                        if goal.id != draft.firstGoalID { tryEstimate(goal) }
                    }
                    ForEach(agenda.outsideBudget) { goal in
                        Button { editing = saved.plan.goals.first { $0.id == goal.id } } label: {
                            VStack(alignment: .leading) {
                                Text("Edit · \(playerTitle(goal))")
                                if let minutes = goal.minutes {
                                    Text("Outside this budget · \(minutes) min").font(.footnote).foregroundStyle(.secondary)
                                }
                            }
                        }.disabled(updating)
                        if goal.id != draft.firstGoalID { tryEstimate(goal) }
                    }
                } else {
                    Text("Enter a whole number from 1 to 1440 minutes.")
                    personalSteps(at: now, agenda: nil, inline: inBook || wide)
                }
                RoomLink("Edit this plan") {
                    PlayPlanView(journal: goals, scope: saved.scope, sample: sample, readings: saved.readings)
                }
                if saved.scope.role != nil, !saved.plan.collectionNotes.isEmpty {
                    RoomLink("My collection notes") { CollectionNotesView(journal: goals, scope: saved.scope, sample: sample) }
                }
                if let checklist = saved.plan.checklist, !validMinutes(draft.minutes) {
                    RoomLink("Saved checklist") {
                        SavedChecklistView(journal: goals, scope: saved.scope, checklist: checklist, sample: sample) {
                            self.saved?.plan = $0
                        }
                    }
                }
                if saved.scope == .personal, !saved.plan.watches.isEmpty {
                    RoomLink("Check price watches") { HomeShopView() }
                }
                if let card = saved.rosterCard {
                    RoomLink("Resident birthdays") {
                        ResidentBirthdayView(card: card, journal: goals, scope: saved.scope, sample: sample) { updated in
                            self.saved?.plan = updated
                        }
                    }
                    RoomLink("Plan Neighbor visits") {
                        NeighborRoundView(card: card, journal: goals, scope: saved.scope, sample: sample,
                                          visitOrder: $draft.lowestFavorFirst) { updated in
                            self.saved?.plan = updated
                        }
                    }
                }
            } else if failed && !showVisitLead {
                Text("Couldn’t open this plan.")
                Button("Try again") { attempt += 1 }
            } else if !showVisitLead {
                ProgressView("Opening plan…")
            }
        }
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 2, leading: 12, bottom: 2, trailing: 12))
    }

    private func scheduledGoal<Actions: View>(_ step: LocalPlanetSession.ScheduledVisitMove, position: Int,
                                              hasNext: Bool, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(position, format: .number)
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                .frame(width: 34, height: 34)
                .foregroundStyle(OrbitPalette.honeyInk)
                .background(position == 1 ? OrbitPalette.honey : Color(red: 0.77, green: 0.81, blue: 1), in: Circle())
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                VStack(alignment: .leading, spacing: 4) {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(playerTitle(step.goal)).font(.system(.subheadline, design: .rounded, weight: .bold))
                            Spacer(minLength: 8)
                            Text(step.goal.minutes.map { String(localized: "\($0) min") } ?? String(localized: "Time unknown")).font(.subheadline.weight(.semibold))
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(playerTitle(step.goal)).font(.headline)
                            Text(step.goal.minutes.map { String(localized: "\($0) min") } ?? String(localized: "Time unknown")).font(.subheadline)
                        }
                    }
                    let details = step.details.trimmingCharacters(in: .newlines)
                    if !details.isEmpty { Text(details).font(.footnote).textSelection(.enabled) }
                    Text("You said · Priority \(step.goal.priority)/5")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(spokenStep(step, position: position))
                .accessibilityAddTraits(.isStaticText)
                actions().buttonStyle(VisitTextButtonStyle())
            }
        }
        .padding(.vertical, 4)
        .background(alignment: .leading) {
            if hasNext {
                Rectangle().fill(OrbitPalette.honey.opacity(0.35)).frame(width: 1)
                    .padding(.leading, 16).padding(.top, 34)
                    .accessibilityHidden(true)
            }
        }
    }

    private func spokenStep(_ step: LocalPlanetSession.ScheduledVisitMove, position: Int) -> String {
        guard PlayerLanguage.locale.language.languageCode?.identifier != "en" else { return step.text(position: position) }
        let title = playerTitle(step.goal)
        let priority = step.goal.priority
        let line = step.goal.minutes.map { String(localized: "Step \(position): \(title). Priority \(priority) out of 5. \($0) min.") }
            ?? String(localized: "Step \(position): \(title). Priority \(priority) out of 5. Time unknown.")
        return line + step.details
    }

    var body: some View {
        let minutes = Int(draft.minutes) ?? saved?.plan.minutes
        let visit = saved?.plan.forVisit(estimates: draft.estimates)
        let now = max(Date.now, visitClock)
        let currentAgenda = saved.flatMap { draft.agenda(for: $0.plan, at: now) }
        let priceUpdates = shop?.priceChanges(minutes: minutes, agenda: saved?.scope == .personal ? currentAgenda : nil) ?? []
        let dayChange = saved != nil ? Calendar.current.dateInterval(of: .day, for: now)?.end : nil
        let oldestCount = saved.flatMap { ($0.plan.cropBag + $0.plan.ingredientBag).map(\.observedAt).min() }
        let freshnessChanges = [saved?.readings.first?.observedAt, shop?.observedAt, oldestCount]
            .compactMap { $0?.addingTimeInterval(60) }
        let eventChange = publicBrief?.nextEventChange(after: now)
        let nextUpdate = (priceUpdates + freshnessChanges + [dayChange, eventChange].compactMap { $0 }).filter { $0 > now }.min()
        Group {
            if inBook || sample {
                GeometryReader { book in
                    if book.size.width >= 490 && !dynamicTypeSize.isAccessibilitySize,
                       saved.map({ !leadsWithPublicBrief($0, agenda: currentAgenda) }) == true {
                        HStack(alignment: .top, spacing: 10) {
                            routeList(at: now, visit: visit, agenda: currentAgenda, wide: true).sealed()
                            .frame(width: book.size.width * 0.55)
                            List {
                                LateRows { bookReadings(at: now) }
                            }
                            .listStyle(.plain)
                            .listRowSpacing(0)
                            .environment(\.defaultMinListRowHeight, 30)
                            .scrollContentBackground(.hidden)
                            .accessibilityIdentifier("today-evidence-rail")
                        }
                    } else {
                        visitList(at: now, visit: visit, agenda: currentAgenda)
                    }
                }
            } else {
                visitList(at: now, visit: visit, agenda: currentAgenda)
            }
        }
        // The lists stand apart from everything below. Together their types took nearly all of a phone's stack.
        .sealed()
        .background { if !inBook { OrbitPalette.sky.ignoresSafeArea() } }
        .safeAreaInset(edge: .bottom, spacing: 4) { standaloneDock }
        .todayBriefPage($openedBrief, goals: goals, scope: saved?.scope ?? .personal)
        .goalMomentOffer($goalMoment, in: saved?.scope, linked: { plan, _ in self.saved?.plan = plan })
        .environment(\.colorScheme, .dark)
        .tint(OrbitPalette.paper)
        // Keep the interactive list mounted. An expiring market lead or a new day
        // updates the visit's inputs without rebuilding the accessibility tree in a timeline.
        .task(id: nextUpdate) {
            guard let nextUpdate else { return }
            try? await Task.sleep(for: .seconds(max(0, nextUpdate.timeIntervalSinceNow)))
            guard !Task.isCancelled else { return }
            visitClock = max(Date.now, nextUpdate)
            publicBrief = publicBrief?.reading(at: visitClock)
        }
        .task(id: [ReminderOccasion.dayText(now), gameNames.code, String(phase == .active)]) {
            guard !sample, phase == .active else { return }
            let reading = await TodayBrief.load(language: gameNames.language, at: now) { events in
                if !Task.isCancelled, publicBrief == nil { publicBrief = events }
            }
            if !Task.isCancelled { publicBrief = reading }
        }
        .task {
            guard inBook, !sample else { return }
            let monitor = NWPathMonitor()
            defer { monitor.cancel() }
            let connection = AsyncStream<Bool>(bufferingPolicy: .bufferingNewest(1)) { updates in
                monitor.pathUpdateHandler = { path in updates.yield(path.status == .unsatisfied) }
                monitor.start(queue: .global(qos: .utility))
            }
            for await offline in connection { noConnection = offline }
        }
        .toolbar {
            if showRoomChrome, !inBook, let saved {
                ToolbarItemGroup(placement: .primaryAction) {
                    if !leadOffersNewGoal(at: now, agenda: currentAgenda) {
                        Button("Add goal") { editing = PlayGoal(title: "") }
                            .accessibilityIdentifier("first-move-add-goal")
                            .disabled(updating)
                    }
                    if !sample && !inBook {
                        ScreenshotButton(scope: saved.scope, name: saved.readings.first?.planetName, changed: {
                            attempt += 1
                        })
                    }
                }
            }
        }
        .onChange(of: saved?.scope) { _ in rewardOverride = nil }
        .onChange(of: saved?.plan) { plan in
            if let plan {
                if draft.scope == saved?.scope { draft.lastPlan = plan }
                planChanged?()
            }
        }
        .onChange(of: saved?.plan.goals.filter(\.isPutAway).map(\.id)) { paused in
            guard let paused else { return }
            draft.skipped.subtract(paused)
            draft.farmingSkipped.subtract(paused)
            for id in paused {
                draft.estimates[id] = nil
                if draft.firstGoalID == id { draft.firstGoalID = nil }
            }
        }
        .onChange(of: saved?.plan.openPackingGoals.map(\.id)) { open in
            if let open { draft.reserveGoalIDs.formIntersection(open) }
        }
        .sheet(item: $editing) { goal in
            if let saved {
                PlayGoalEditor(goal: goal, existing: saved.plan.goals.contains { $0.id == goal.id },
                               journal: goals, scope: saved.scope, sample: sample,
                               countsChanged: { self.saved?.plan = $0 },
                               onFinish: { goalMoment = $0 },
                               save: { edited in
                                   let plan = try await goals.save(edited, in: saved.scope)
                                   if goal.minutes != edited.minutes || edited.completed {
                                       draft.estimates[edited.id] = nil
                                   }
                                   self.saved?.plan = plan
                               }, delete: {
                                   let plan = try await goals.delete(goal.id, in: saved.scope)
                                   draft.estimates[goal.id] = nil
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
                .barStays()
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .sheet(isPresented: $showingCatchUp) {
            NavigationStack {
                TodayCatchUp(brief: publicBrief, now: now, goals: goals, scope: saved?.scope ?? .personal,
                             noConnection: noConnection)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { showingCatchUp = false }
                        }
                    }
            }
        }
        .sealed()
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
            Button(choice.resume ? String(localized: "Try first") : String(localized: "Try estimate")) {
                draft.estimates[choice.goal.id] = Int(duration)
                if choice.resume { draft.firstGoalID = choice.goal.id }
            }
            .disabled(entered < 1 || entered > limit)
            if !choice.resume, draft.estimates[choice.goal.id] != nil {
                Button("Use saved time") { draft.estimates[choice.goal.id] = nil }
            }
            Button("Cancel", role: .cancel) {}
        } message: { choice in
            if choice.resume, let minutes {
                Text("How many of your \(minutes) minutes can you spend on “\(playerTitle(choice.goal))”? This tries it first without changing the saved plan.")
            } else {
                Text("Enter 1 to 1440 minutes for “\(playerTitle(choice.goal))”. Your saved plan stays the same.")
            }
        }
        .alert("Couldn’t update this goal", isPresented: $changeFailed) {
            Button("Reload plan") { attempt += 1 }
        } message: { Text("Your visit time is unchanged. Check the saved plan and try again.") }
        .alert("Couldn’t update your step", isPresented: $stepFailed) {
            Button("OK", role: .cancel) {}
        } message: { Text("Your saved steps are unchanged. Try again.") }
        .confirmationDialog("Leave the sample planet?", isPresented: Binding(get: { leavingSample != nil }, set: {
            if !$0 { leavingSample = nil }
        }), presenting: leavingSample) { room in
            Button("Leave and open \(room.title)") { exitSample?(room) }
            Button("Stay on the sample", role: .cancel) {}
        } message: { _ in
            Text("The sample visit and its changes will be discarded. Your own planet is separate.")
        }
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
        .onReceive(NotificationCenter.default.publisher(for: PlayGoalJournal.planRestored).receive(on: RunLoop.main)) { change in
            if let scope = change.object as? PlayGoalScope, scope == saved?.scope { attempt += 1 }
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
                draft.enter(scope, plan: plan)
                if !sample { HomeScreenPlanUpdate.shared.opened(scope, draft: draft) }
                if saved == nil, let initialGoalID {
                    // A search result or chat link may have outlived the goal. Never match by title.
                    draft.firstGoalID = plan.goals.first { $0.id == initialGoalID && $0.isOpen }?.id
                    unavailableChoice = draft.firstGoalID == nil
                }
                saved = loadedVisit
            } catch {
                if !Task.isCancelled { saved = nil; failed = true }
            }
        }
    }

    private func visitList(at now: Date, visit: PlayGoals?, agenda: PlayAgenda?) -> AnyView {
        routeList(at: now, visit: visit, agenda: agenda, wide: false).sealed()
    }

    private func routeList(at now: Date, visit: PlayGoals?, agenda: PlayAgenda?, wide: Bool) -> some View {
        ScrollViewReader { scroll in
            List {
                if showVisitLead {
                    LateRows {
                        visitLead(at: now, agenda: agenda) {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) { scroll.scrollTo("today-route", anchor: .top) }
                        }
                    }
                }
                if noConnection {
                    Text("You’re offline. You can still use what’s saved on this phone.")
                        .font(.footnote).foregroundStyle(.secondary)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
                if inBook {
                    let planActions = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                        : AnyLayout(HStackLayout(spacing: 8))
                    planActions {
                        planControl()
                        if saved != nil {
                            if !dynamicTypeSize.isAccessibilitySize { Spacer(minLength: 0) }
                            if !leadOffersNewGoal(at: now, agenda: agenda) {
                                Button { editing = PlayGoal(title: "") } label: {
                                    Label("Add goal", systemImage: "plus")
                                        .font(.caption.weight(.semibold))
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(minHeight: 44)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityIdentifier("first-move-add-goal")
                                .disabled(updating)
                            }
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12))
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
                } else {
                    planControl().listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        timeControl(saved?.plan.minutes).fixedSize(horizontal: true, vertical: false)
                        moodMenu.fixedSize(horizontal: true, vertical: false)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        timeControl(saved?.plan.minutes)
                        moodMenu
                    }
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 14, bottom: 6, trailing: 14))
                .listRowBackground(Color.clear).listRowSeparator(.hidden)
                LateRows { moodDetails.listRowBackground(Color.clear).listRowSeparator(.hidden) }
                LateRows { compactVisitSources(at: now) }
                HStack(spacing: 8) {
                    Text("This visit").font(.system(.subheadline, design: .rounded, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 4)
                    if compactVisit, saved?.plan.goals.contains(where: \.isOpen) == true {
                        Button {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                                draft.showRouteChoices.toggle()
                            }
                        } label: {
                            Text(draft.showRouteChoices ? String(localized: "Done changing") : String(localized: "Change the plan"))
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10)
                                .frame(minHeight: 44)
                                .overlay { Capsule().strokeBorder(.white.opacity(0.55)).allowsHitTesting(false) }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("today-change-route")
                    }
                }
                    .id("today-route")
                .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12))
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
                LateRows { suggestions(at: now, visit: visit, agenda: agenda, wide: wide) }
                if inBook, !sample, let saved, !(showVisitLead && leadsWithPublicBrief(saved, agenda: agenda)) {
                    awayButton.listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
                if !wide, let saved {
                    if inBook && !sample {
                        ScreenshotButton(scope: saved.scope, name: saved.readings.first?.planetName,
                                         title: String(localized: "Add screenshots to this visit"), changed: { attempt += 1 })
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                    LateRows { bookReadings(at: now) }
                }
            }
            .listStyle(.plain)
            // The close rows bring a phone's visit onto one screen. Beside its readings there is room for a full target.
            .environment(\.defaultMinListRowHeight, compactVisit && !wide ? 30 : 44)
            .listRowSpacing(compactVisit ? 0 : 4)
            .scrollContentBackground(.hidden)
            .background {
                if sample {
                    RoundedRectangle(cornerRadius: 28).fill(glassFill)
                        .overlay { RoundedRectangle(cornerRadius: 28).strokeBorder(.white.opacity(0.25)) }
                }
            }
            .accessibilityIdentifier("visit-plan")
            .task(id: saved?.scope) {
                // A new compact or wide list has its own scroll position. Bring the
                // retained unfinished editor into view once its plan is loaded.
                if saved != nil, let step = draft.inlineStep {
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    scroll.scrollTo(step.id, anchor: .center)
                }
            }
            .onChange(of: revealedStepID) { id in
                if let id {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) { scroll.scrollTo(id, anchor: .center) }
                }
            }
            .onChange(of: draft.revealRouteRevision) { _ in
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.24)) { scroll.scrollTo("today-route", anchor: .top) }
            }
        }
    }

    @ViewBuilder private func compactVisitSources(at now: Date) -> some View {
        if let saved, saved.scope.role != nil || !saved.readings.isEmpty || showsMarket(for: saved) {
            glassPanel {
                let layout = dynamicTypeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
                layout {
                    VStack(alignment: .leading, spacing: 5) {
                        WrappingRow { visitSources(of: saved, at: now) }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityElement(children: .combine)
                            .accessibilityIdentifier("compact-visit-sources")
                        if showsMarket(for: saved), let shop {
                            Text(shop.period(at: now, language: .player)).font(.caption)
                        }
                    }
                    if let openReadingStatus {
                        Spacer(minLength: 0)
                        readingStatusButton(openReadingStatus)
                    }
                }
                if checkingCard { Text("Asking the game…").font(.footnote) }
                if let cardCheckMessage { Text(cardCheckMessage).font(.footnote) }
            }
            .listRowBackground(Color.clear).listRowSeparator(.hidden)
        }
    }

    private var awayButton: some View {
        Button("I’ve been away") { showingCatchUp = true }
            .buttonStyle(VisitOutlineButtonStyle())
            .accessibilityIdentifier("today-away")
    }

    @ViewBuilder private func publicBriefRows(lead: Bool) -> some View {
        if let publicBrief {
            let rows = publicBrief.rows()
            VStack(alignment: .leading, spacing: 10) {
                ForEach(rows) { row in
                    TodayBriefLink(row: row, lead: lead && row.id == rows.first?.id) { openedBrief = row }
                }
                if !noConnection, let status = publicBrief.status() {
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                }
                if lead && inBook { awayButton }
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                ProgressView("Checking what’s on today…")
                if lead && inBook { awayButton }
            }
        }
    }

    @ViewBuilder private func visitSources(of saved: Visit, at now: Date) -> some View {
        if let latest = saved.readings.first {
            freshness(label: latest.source == "HoYoLAB Planet Card" ? String(localized: "Card") : String(localized: "Reading"),
                      source: latest.source, observed: latest.observedAt, now: now)
        } else {
            Text("○ Card unknown")
        }
        if showsMarket(for: saved) {
            if let shop {
                freshness(label: String(localized: "Shop"), source: String(localized: "Starmigo"), observed: shop.observedAt, now: now)
            } else {
                Text(shopFailed ? String(localized: "○ Shop unavailable") : String(localized: "○ Shop unknown"))
            }
        }
        let counts = saved.plan.cropBag + saved.plan.ingredientBag
        if let oldest = counts.min(by: { $0.observedAt < $1.observedAt }) {
            freshness(label: String(localized: "Bag"), source: String(localized: "Oldest bag count · \(oldest.sourceLabel(copy: .player))"),
                      observed: oldest.observedAt, now: now)
        } else if saved.scope.role != nil {
            Text("○ Bag unknown")
        }
    }

    private func freshness(label: String, source: String, observed: Date, now: Date) -> some View {
        let age = max(0, now.timeIntervalSince(observed))
        let today = Calendar.current.isDate(observed, inSameDayAs: now)
        let ageText = age < 60 ? String(localized: "Just now") : (today ? String(localized: "Earlier today") : (age < 86400 ? String(localized: "Yesterday") : String(localized: "A day or more ago")))
        let dot = age < 60 ? "●" : (today ? "◐" : "○")
        return Text("\(dot) \(label) \(observed.formatted(date: today ? .omitted : .abbreviated, time: .shortened))")
            .accessibilityLabel("\(source) · \(observed.formatted(date: .abbreviated, time: .shortened)) · \(ageText)")
    }

    private func readingStatusButton(_ open: @escaping () -> Void) -> some View {
        Button(action: open) {
            Text("Reading status")
                .font(.caption.weight(.semibold))
                .underline()
                .foregroundStyle(.white)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("today-reading-status")
    }

    @ViewBuilder private func personalSteps(at date: Date, agenda: PlayAgenda?, inline: Bool) -> some View {
        if let saved {
            Group {
                Text("A step of your own").font(.system(.headline, design: .rounded))
                    .accessibilityAddTraits(.isHeader)
                let steps = draft.changingSteps ? saved.plan.personalSteps : saved.plan.personalSteps(on: date)
                ForEach(steps) { step in
                    let due = step.occurs(on: date)
                    let done = step.isCompleted(on: date)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .center, spacing: 10) {
                            if due {
                                Button {
                                    updatePersonalSteps { journal, scope in
                                        try await journal.setPersonalStepCompleted(!done, id: step.id, in: scope)
                                    }
                                } label: {
                                    Image(systemName: done ? "checkmark.circle.fill" : "circle")
                                        .frame(minWidth: 44, minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel(done ? String(localized: "Undo completion of \(step.title)", locale: PlayerLanguage.locale) : String(localized: "Complete \(step.title)", locale: PlayerLanguage.locale))
                            }
                            Text(step.title).strikethrough(done)
                        }
                        let time = step.minutes == 0 ? String(localized: "No time") : String(localized: "\(step.minutes) min")
                        let status = done ? String(localized: "Done") : time
                        Text("You said · \(step.repeats.playerLabel) · \(status)")
                            .font(.footnote).foregroundStyle(.secondary)
                        if draft.changingSteps {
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
                    .id(step.id)
                }
                if let agenda, agenda.personalOverage > 0 {
                    Text("Your own steps stay in today’s plan. They need \(agenda.personalOverage) more minutes than you have.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if let agenda, agenda.personalMinutes > 0 {
                    Text("\(agenda.personalMinutes) min set aside for your own steps.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if inline, let step = draft.inlineStep {
                    personalEditor(step) { draft.inlineStep = nil }
                        .id(step.id)
                } else {
                    Button("Add your own") { openPersonalEditor(PersonalVisitStep(), inline: inline) }
                        .buttonStyle(VisitOutlineButtonStyle())
                    if !saved.plan.personalSteps.isEmpty {
                        Button(draft.changingSteps ? String(localized: "Done changing own steps") : (compactVisit ? String(localized: "Change your own steps") : String(localized: "Change the plan"))) {
                            draft.changingSteps.toggle()
                        }
                    }
                }
            }
            .disabled(updating)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    private func openPersonalEditor(_ step: PersonalVisitStep, inline: Bool) {
        if inline {
            draft.inlineStep = PersonalStepDraft(step)
            revealedStepID = step.id
        } else {
            sheetStep = PersonalStepDraft(step)
        }
    }

    private func personalEditor(_ step: PersonalStepDraft, close: @escaping () -> Void) -> some View {
        let existing = saved?.plan.personalSteps.contains { $0.id == step.id } == true
        return PersonalStepEditor(draft: step, existing: existing, cancel: close) { edited in
            // A draft left open overnight still means the day the player presses Add.
            let entry = existing ? edited : PersonalVisitStep(title: edited.title, minutes: edited.minutes,
                                                              repeats: edited.repeats)
            updatePersonalSteps({ journal, scope in
                try await journal.savePersonalStep(entry, in: scope, editing: existing)
            }, after: {
                close()
                revealedStepID = entry.id
            })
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
        HStack(alignment: .top, spacing: 12) {
            if leading {
                Text("1").font(.system(.headline, design: .rounded)).frame(minWidth: 40, minHeight: 40)
                    .foregroundStyle(OrbitPalette.honeyInk).background(OrbitPalette.honey, in: Circle())
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Open \(CollectionVisit.playerCategory(reading.category)) in your Omnidex")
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
                Text("\(focus.playerTitle) · Time needed is unknown")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 7)
        .textSelection(.enabled)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
    }

    @ViewBuilder private func bookReadings(at now: Date) -> some View {
        if let saved {
            let hasBagCounts = !saved.plan.cropBag.isEmpty || saved.plan.ingredientBag.contains { $0.itemID != saved.plan.dough?.itemID }
            if showsMarket(for: saved), let shop {
                Section {
                    if shop.observedAt <= now {
                        if let end = shop.comparisonEnd, end > now {
                            deadlineRow(String(localized: "Buyer board closes"), end: end, detail: String(localized: "From the saved Starmigo comparison."))
                        }
                        if let end = shop.endsAt, end > now {
                            deadlineRow(String(localized: "Home bids refresh"), end: end, detail: String(localized: "Prices read before this time may no longer apply after it."))
                        }
                        if !(shop.endsAt.map { $0 > now } ?? false) && !(shop.comparisonEnd.map { $0 > now } ?? false) {
                            Text("No current price deadline known").font(.footnote)
                        }
                    } else {
                        Text("Price deadlines not known yet").font(.footnote)
                    }
                } header: {
                    Text("On the ring").font(.headline).foregroundStyle(.white)
                }
                .listRowBackground(Color.clear).listRowSeparator(.hidden)
            } else if showsMarket(for: saved) {
                marketReading(at: now)
            }
            if saved.scope.role != nil, !hasBagCounts { bagGap(for: saved) }
            if let checklist = saved.plan.checklist {
                taskReadings(checklist, at: now)
            } else {
                Section("Still open today") {
                    Text("No checklist recorded. Check the game for today’s tasks.").font(.footnote)
                    RoomLink("Match daily tasks") {
                        DailyGuideView(journal: goals, scope: saved.scope, sample: sample, sharedOnly: true)
                    }
                }
                .listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
            if cardJournal == nil || saved.readings.isEmpty {
                Section("Planet readings") {
                    if let reading = saved.readings.first {
                        Text(reading.source).font(.subheadline.weight(.semibold))
                        Text(reading.observedAt.formatted()).font(.footnote).foregroundStyle(.secondary)
                    } else {
                        Text("No Planet Card for this visit.").foregroundStyle(.secondary)
                    }
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else {
                planetReading
            }
            if saved.scope.role == nil, saved.readings.isEmpty, !showsMarket(for: saved), let openReadingStatus {
                readingStatusButton(openReadingStatus)
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
            if shop != nil { marketReading(at: now) }
            if hasBagCounts { bagGap(for: saved) }
        }
    }

    private func deadlineRow(_ title: String, end: Date, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).font(.subheadline.weight(.bold))
                Spacer(minLength: 4)
                Text(end.formatted(date: Calendar.current.isDateInToday(end) ? .omitted : .abbreviated, time: .shortened))
                    .font(.caption.weight(.bold)).foregroundStyle(OrbitPalette.honey)
            }
            Text(detail).font(.caption).foregroundStyle(.secondary)
            Divider().overlay(.white.opacity(0.13))
        }
    }

    @ViewBuilder private func bagGap(for visit: Visit) -> some View {
        let doughID = visit.plan.dough?.itemID
        if visit.scope.role != nil {
            let counts = visit.plan.cropBag + visit.plan.ingredientBag.filter { $0.itemID != doughID }
            Section(counts.isEmpty ? String(localized: "Not known yet · Backpack") : String(localized: "Backpack")) {
                if counts.isEmpty {
                    Text("No backpack counts saved for this planet.")
                    Text("A Planet Card does not list what you own. A backpack screenshot can give this visit a starting count.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else {
                    ForEach(Array(counts.prefix(3).enumerated()), id: \.offset) { _, count in
                        VStack(alignment: .leading, spacing: 3) {
                            LabeledContent(gameNames.playerStack(count), value: "\(count.quantity)")
                            Text("\(count.sourceLabel(copy: .player)) · \(count.observedAt.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if counts.count > 3 { Text("More in your play plan").font(.caption) }
                }
                if !sample {
                    ScreenshotButton(scope: visit.scope, name: visit.readings.first?.planetName,
                                     title: String(localized: "Add a backpack screenshot"), changed: { attempt += 1 })
                }
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    private func taskReadings(_ checklist: DailyGuide.Checklist, at now: Date) -> some View {
        let progress = checklist.boardProgress(at: now)
        let hasOpenTasks = progress.contains { $0.recordedToday > $0.checkedToday }
        return Section {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 88))], spacing: 8) {
                ForEach(progress) { board in
                    VStack(alignment: .leading, spacing: 5) {
                        if board.recordedToday > 0 {
                            ZStack {
                                Circle().strokeBorder(.white.opacity(0.20), lineWidth: 3)
                                Circle()
                                    .trim(from: 0, to: CGFloat(board.checkedToday) / CGFloat(board.recordedToday))
                                    .stroke(OrbitPalette.honey, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                                    .rotationEffect(.degrees(-90))
                            }
                            .frame(width: 30, height: 30)
                            .accessibilityHidden(true)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(board.board.label(copy: .player)).font(.caption.weight(.semibold))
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
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(glassFill, in: RoundedRectangle(cornerRadius: 14))
                    .accessibilityElement(children: .combine)
                }
            }
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            Text("From your saved checklist. Check the game for tasks you haven’t recorded.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        } header: {
            Text(hasOpenTasks ? String(localized: "Still open today") : String(localized: "Your checklist"))
                .font(.headline)
                .foregroundStyle(.white)
        }
    }

    private func addSampleGoals() {
        guard sample, let saved, saved.plan.goals.isEmpty, !updating else { return }
        updating = true
        Task {
            defer { updating = false }
            do {
                try await goals.save(PlayGoal(title: String(localized: "Water the plum trees"), priority: 4, minutes: 5), in: saved.scope)
                self.saved?.plan = try await goals.save(PlayGoal(title: String(localized: "Pick orchard fruit"), minutes: 10), in: saved.scope)
            } catch { changeFailed = true }
        }
    }

    private func finishLabel(_ remaining: Int?) -> String {
        guard let remaining else { return String(localized: "Finish this goal") }
        if remaining == 0 { return String(localized: "Finish this goal and end the visit") }
        return String(localized: "Finish and plan for \(remaining) min")
    }

    private func change(_ goal: PlayGoal, completed: Bool, minutes: String) {
        guard let saved, !updating else { return }
        let before = draft.minutes
        updating = true
        Task {
            defer { updating = false }
            do {
                let plan = try await goals.setCompleted(completed, id: goal.id, in: saved.scope)
                self.saved?.plan = plan
                if draft.scope == saved.scope {
                    draft.finished = completed ? (goal, before, minutes) : nil
                    if draft.minutes == before { draft.minutes = minutes }
                    if completed && !sample, let finished = plan.goals.first(where: { $0.id == goal.id }) {
                        goalMoment = GoalMoment(goal: finished, journal: goals, scope: saved.scope, names: gameNames)
                    } else if goalMoment?.id == goal.id {
                        goalMoment = nil
                    }
                }
            } catch { changeFailed = true }
        }
    }
}

private extension View {
    /// The Today lead and the dated catch-up open the same pages.
    func todayBriefPage(_ opened: Binding<TodayBrief.Row?>, goals: PlayGoalJournal, scope: PlayGoalScope) -> some View {
        navigationDestination(isPresented: Binding(get: { opened.wrappedValue != nil },
                                                   set: { if !$0 { opened.wrappedValue = nil } })) {
            switch opened.wrappedValue?.destination {
            case .events(let day, let eventID)?:
                GameEventCalendarView(publishedDay: day, focusedEventID: eventID)
            case .birthdays(let name)?:
                PublicBirthdaysView(initialName: name)
            case .catches(let season)?:
                CatchGuideView(journal: goals, scope: scope, sample: false, question: .init(season: season))
            case nil:
                EmptyView()
            }
        }
    }
}

/// Several of these share one list row, where navigation links would each add an arrow and miss taps.
private struct TodayBriefLink: View {
    let row: TodayBrief.Row
    var lead = false
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.title).font(lead ? .title3.weight(.bold) : .body.weight(.semibold))
                    if let detail = row.detail {
                        Text(detail).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption).accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(lead ? "today-public-lead" : "today-public-\(row.id)")
    }
}

/// Dating the visit changes only this reading of the calendar.
private struct TodayCatchUp: View {
    let brief: TodayBrief?
    let now: Date
    let goals: PlayGoalJournal
    let scope: PlayGoalScope
    let noConnection: Bool
    @State private var since: Date
    @State private var openedBrief: TodayBrief.Row?

    init(brief: TodayBrief?, now: Date, goals: PlayGoalJournal, scope: PlayGoalScope, noConnection: Bool) {
        self.brief = brief
        self.now = now
        self.goals = goals
        self.scope = scope
        self.noConnection = noConnection
        _since = State(initialValue: Calendar.current.date(byAdding: .day, value: -14, to: now) ?? now)
    }

    var body: some View {
        List {
            DatePicker("Last time I played", selection: $since, in: ...now, displayedComponents: .date)
                .accessibilityIdentifier("today-away-date")
            if noConnection {
                Text("You’re offline. You can still use what’s saved on this phone.").font(.footnote).foregroundStyle(.secondary)
            }
            if let brief {
                let recap = brief.returning(since: since)
                Section("First in the game") {
                    TodayBriefLink(row: recap.first, lead: true) { openedBrief = recap.first }
                    if !noConnection, let status = brief.status() { Text(status).font(.footnote).foregroundStyle(.secondary) }
                }
                if recap.readEvents {
                    Section("Ended while you were away") {
                        if recap.ended.isEmpty { Text("No endings listed since that day.") }
                        ForEach(recap.ended) { row in TodayBriefLink(row: row) { openedBrief = row } }
                    }
                    Section("Still open") {
                        if recap.open.isEmpty { Text("No open events listed.") }
                        ForEach(recap.open) { row in TodayBriefLink(row: row) { openedBrief = row } }
                    }
                }
            } else {
                ProgressView("Checking what’s on today…")
            }
        }
        .todayBriefPage($openedBrief, goals: goals, scope: scope)
        .navigationTitle("I’ve been away")
        .barStays()
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// A secondary route action uses the outline grammar of the working glass.
private struct VisitOutlineButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .frame(minHeight: 44)
            .foregroundStyle(.white)
            .background(.white.opacity(configuration.isPressed ? 0.18 : 0.04), in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.65)).allowsHitTesting(false) }
            .contentShape(RoundedRectangle(cornerRadius: 12))
            .opacity(isEnabled ? 1 : 0.5)
    }
}

private struct VisitTextButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.5)
    }
}

extension PersonalVisitStep.Repeat {
    var playerLabel: String {
        switch self {
        case .today: String(localized: "Just today")
        case .daily: String(localized: "Every day")
        case .weekly: String(localized: "Every week")
        }
    }
}

private struct PersonalStepEditor: View {
    @ObservedObject var draft: PersonalStepDraft
    @FocusState private var editingTitle: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let existing: Bool
    let cancel: () -> Void
    let save: (PersonalVisitStep) -> Void

    private var timeChoices: [Int] {
        let standard = [3, 5, 10, 0]
        return standard.contains(draft.step.minutes) ? standard : standard + [draft.step.minutes]
    }

    private func choice(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(selected ? OrbitPalette.honeyInk : .white)
                .background(selected ? OrbitPalette.honey : .white.opacity(0.10), in: Capsule())
                .overlay { Capsule().strokeBorder(.white.opacity(selected ? 0 : 0.26)).allowsHitTesting(false) }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(existing ? String(localized: "Change your step") : String(localized: "Something of your own"))
                .font(.subheadline.weight(.bold))
            Text("A step you choose. It stays in the plan and the rest is fitted around it.")
                .font(.caption).foregroundStyle(.secondary)
            Text("What").font(.caption.weight(.semibold))
            TextField("What", text: $draft.step.title, prompt: Text("Rearrange the porch"))
                .textFieldStyle(.plain)
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                .overlay {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(editingTitle ? OrbitPalette.honey : .white.opacity(0.35), lineWidth: editingTitle ? 2 : 1)
                        .allowsHitTesting(false)
                }
                .focused($editingTitle)
                .submitLabel(.done)
                .onSubmit { editingTitle = false }
                .accessibilityIdentifier("personal-step-title")
            Text("How long").font(.caption.weight(.semibold))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: dynamicTypeSize.isAccessibilitySize ? 150 : 72), spacing: 6)], spacing: 6) {
                ForEach(timeChoices, id: \.self) { time in
                    choice(time == 0 ? String(localized: "No time") : String(localized: "\(time) min"), selected: draft.step.minutes == time) {
                        draft.step.minutes = time
                    }
                    .accessibilityIdentifier("personal-step-time-\(time)")
                }
            }
            Text("How often").font(.caption.weight(.semibold))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: dynamicTypeSize.isAccessibilitySize ? 150 : 92), spacing: 6)], spacing: 6) {
                ForEach(PersonalVisitStep.Repeat.allCases) { repetition in
                    choice(repetition.playerLabel, selected: draft.step.repeats == repetition) {
                        draft.step.repeats = repetition
                    }
                    .accessibilityIdentifier("personal-step-repeat-\(repetition.rawValue)")
                }
            }
            HStack {
                Button("Not now", action: cancel)
                    .buttonStyle(.borderless)
                Spacer()
                let label = existing ? String(localized: "Save") : String(localized: "Add to today")
                Button(label) { save(draft.step) }
                    .buttonStyle(.borderedProminent)
                    .tint(OrbitPalette.honey)
                    .foregroundStyle(OrbitPalette.honeyInk)
                    .disabled(draft.step.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(12)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(.white.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                .allowsHitTesting(false)
        }
    }
}
