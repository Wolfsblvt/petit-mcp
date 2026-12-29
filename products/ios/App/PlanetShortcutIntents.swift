import AppIntents
import PlanetCore
import SwiftUI
import UIKit

enum ShortcutCatchKind: String, AppEnum {
    case fish, bugs, shore

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Catch kind"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .fish: "Fish", .bugs: "Bugs", .shore: "Shore creatures"
    ]

    var kind: CatchGuide.Kind {
        switch self {
        case .fish: return .fish
        case .bugs: return .bug
        case .shore: return .shore
        }
    }
}

struct CatchNowIntent: AppIntent {
    static let title: LocalizedStringResource = "What Can I Catch?"
    static let description = IntentDescription("Check the saved creature guide for this hour. You can ask for fish, bugs or shore creatures.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Kind") var kind: ShortcutCatchKind?
    @Parameter(title: "Planet") var planet: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Check what I can catch") {
            \.$kind
            \.$planet
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog & ShowsSnippetView {
        try PlanetShortcut.requireUnlocked()
        let now = Date.now
        let selection: PlanetShortcut.Selection
        do { selection = try await PlanetShortcut.select(planet) }
        catch PlanetShortcut.Problem.choosePlanet { throw $planet.needsValueError("Which planet? You can also say Personal.") }
        let plan = try await PlayGoalJournal.device.read(selection.scope)
        let clock = GameServerChoice.known(for: selection.scope).map { BeforeResetGuide.Clock($0, at: now) }
        let hour = clock?.hour ?? Calendar.current.component(.hour, from: now)
        var question = CatchGuide.Question(kind: kind?.kind, hour: hour)
        question.language = GameLanguage.selected.rawValue
        question.useHome(HomeGalaxy(plan: plan, readings: selection.readings, at: now))
        let route = PlanetShortcutRoute(page: .catches, scope: selection.scope, hour: hour)
        let text: String
        let presentation: String
        if let saved = try? await CatchGuide.savedAnswer(question, plan: plan, limit: 3) {
            let rows = saved.answer.rows.map { row in row.place.map { "\(row.name) at \($0)" } ?? row.name }
            let matches = rows.isEmpty ? "No catches listed for this hour." : "You might find " + rows.joined(separator: ", ") + "."
            let season = saved.answer.question.season == nil ? " Season unconfirmed." : ""
            let area = question.region == nil ? " Galaxy unconfirmed." : ""
            text = matches + " Saved guide\(PlanetShortcut.dated(saved.referenceDate)). \(clock?.line(copy: .tool) ?? "Using your phone’s hour.")\(season)\(area) Check conditions in game."
            let names = saved.answer.rows.map { row in
                row.place.map { String(localized: "\(row.name) at \($0)") } ?? row.name
            }
            let list = names.formatted(.list(type: .and).locale(PlayerLanguage.locale))
            let result = names.isEmpty ? String(localized: "No catches listed for this hour.")
                : String(localized: "You might find \(list).")
            let date = PlanetShortcut.shownDate(saved.referenceDate)
            let source = clock.map { String(localized: "Saved guide · \(date).") + " " + $0.line(copy: .player) }
                ?? String(localized: "Saved guide · \(date). Using your phone’s hour.")
            var lines = [result, source]
            if saved.answer.question.season == nil { lines.append(String(localized: "Season unconfirmed.")) }
            if question.region == nil { lines.append(String(localized: "Galaxy unconfirmed.")) }
            lines.append(String(localized: "Check conditions in game."))
            presentation = lines.joined(separator: " ")
        } else {
            text = "No saved creature guide is available yet. Open the catch guide to read it."
            presentation = String(localized: "No saved creature guide is available yet. Open the catch guide to read it.")
        }
        try PlanetShortcut.requireUnlocked()
        return try PlanetShortcut.reply(text, presentation: presentation, opening: route)
    }
}

struct NextNeighborVisitIntent: AppIntent {
    static let title: LocalizedStringResource = "Who Should I Visit?"
    static let description = IntentDescription("Plan the next Neighbor stop and check whether there’s a gift in your recorded bag.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Planet") var planet: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Find my next Neighbor visit") { \.$planet }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog & ShowsSnippetView {
        try PlanetShortcut.requireUnlocked()
        let now = Date.now
        let selection: PlanetShortcut.Selection
        do { selection = try await PlanetShortcut.select(planet) }
        catch PlanetShortcut.Problem.choosePlanet { throw $planet.needsValueError("Which planet? You can also say Personal.") }
        let roster = PlanetReading.rosterForPlanning(in: selection.readings, at: now).card
        let (plan, _) = await RecipeGuide.saved.naming(try await PlayGoalJournal.device.read(selection.scope),
                                                      language: GameLanguage.selected.rawValue)
        let language = GameLanguage.selected.rawValue
        let clock = BeforeResetGuide(now: now, server: GameServerChoice.saved(for: selection.scope),
                                     localZone: .current, reportedReset: nil)
        let round = try await NeighborGuide.saved.planGiftRound(card: roster, in: plan, recipes: .saved,
            since: clock.gameDayStart, at: now, language: language)
        let text: String
        let presentation: String
        if let stop = round.stops.first {
            let name = stop.visit?.neighbor.title(in: language) ?? stop.name
            let next = "Try visiting \(name)."
            let gift = stop.suggestedGiftName.map { " You could bring \($0)." } ?? " I couldn’t confirm a gift from the saved bag."
            let observed = (plan.recordedIngredients + plan.cropBag).map(\.observedAt).filter { $0 <= now }.min()
            let evidence = " Roster\(PlanetShortcut.dated(roster?.observedAt))."
            let bag = observed.map { " Oldest bag count\(PlanetShortcut.dated($0))." } ?? ""
            text = next + gift + evidence + bag + " Check today’s gifts in game."
            let rosterDate = PlanetShortcut.shownDate(roster?.observedAt)
            let nextStop = String(localized: "Try visiting \(name).")
            let giftHint = stop.suggestedGiftName.map { String(localized: "You could bring \($0).") }
                ?? String(localized: "I couldn’t confirm a gift from the saved bag.")
            var lines = [nextStop, giftHint, String(localized: "Roster · \(rosterDate).")]
            if let observed {
                let date = PlanetShortcut.shownDate(observed)
                lines.append(String(localized: "Oldest bag count · \(date)."))
            }
            lines.append(String(localized: "Check today’s gifts in game."))
            presentation = lines.joined(separator: " ")
        } else if let idea = round.firstBagIdea {
            text = "If \(idea.neighbor) is on your planet, you could bring \(idea.item). Saved bag count"
                + PlanetShortcut.dated(idea.countedAt) + ". Check in game first."
            let date = PlanetShortcut.shownDate(idea.countedAt)
            presentation = String(localized: "If \(idea.neighbor) is on your planet, you could bring \(idea.item). Saved bag count · \(date). Check in game first.")
        } else if roster != nil {
            text = "No next stop in the saved gift round. Roster\(PlanetShortcut.dated(roster?.observedAt)). Check who’s around in game."
            let date = PlanetShortcut.shownDate(roster?.observedAt)
            presentation = String(localized: "No next stop in the saved gift round. Roster · \(date). Check who’s around in game.")
        } else {
            text = "No saved roster or confirmed gift idea for this plan. Open the gift round to check your bag or name a Neighbor."
            presentation = String(localized: "No saved roster or confirmed gift idea for this plan. Open the gift round to check your bag or name a Neighbor.")
        }
        try PlanetShortcut.requireUnlocked()
        return try PlanetShortcut.reply(text, presentation: presentation, opening: .init(page: .neighbors, scope: selection.scope))
    }
}

struct SavedCropPriceIntent: AppIntent {
    static let title: LocalizedStringResource = "Check a Crop Price"
    static let description = IntentDescription("Read the latest home crop bid saved on this device. The answer includes its date.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Crop or exact grade ID", requestValueDialog: "Which crop?")
    var crop: String

    static var parameterSummary: some ParameterSummary {
        Summary("Check the saved price of \(\.$crop)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog & ShowsSnippetView {
        try PlanetShortcut.requireUnlocked()
        let text: String
        let presentation: String
        if let reading = try await HomeShopJournal.appDisplay.read(), reading.observedAt <= .now {
            let names = await PlanetShortcut.savedNames()
            let price = reading.savedPrice(crop: crop, names: names)
            let period = reading.period(at: .now)
            text = price + " Saved Starmigo reading\(PlanetShortcut.dated(reading.observedAt)). \(period)."
            let date = PlanetShortcut.shownDate(reading.observedAt)
            let displayedPeriod = reading.period(at: .now, language: .player)
            let displayedPrice = reading.savedPrice(crop: crop, names: names, language: .player)
            presentation = String(localized: "\(displayedPrice) Saved Starmigo reading · \(date). \(displayedPeriod).")
        } else {
            text = "No saved home prices are available. Open Market to check Starmigo."
            presentation = String(localized: "No saved home prices are available. Open Market to check Starmigo.")
        }
        try PlanetShortcut.requireUnlocked()
        return try PlanetShortcut.reply(text, presentation: presentation, opening: .init(page: .market))
    }
}

struct SavePlanetNoteIntent: AppIntent {
    static let title: LocalizedStringResource = "Save a Journal Note"
    static let description = IntentDescription("Keep your words as a private page on this device. Leave Planet empty for your personal journal.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Note", requestValueDialog: "What would you like to keep?")
    var note: String
    @Parameter(title: "Planet") var planet: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Save \(\.$note) in my journal") { \.$planet }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog & ShowsSnippetView {
        try PlanetShortcut.requireUnlocked()
        let words = PlanetShortcut.trim(note)
        guard !words.isEmpty else { throw $note.needsValueError("Say or type a few words to keep.") }
        let selection: PlanetShortcut.Selection
        do { selection = try await PlanetShortcut.select(planet, personalByDefault: true) }
        catch PlanetShortcut.Problem.choosePlanet { throw $planet.needsValueError("Use the planet’s exact label, including its source.") }
        try PlanetShortcut.requireUnlocked()
        let page = try await MemoryBook.device.save(id: UUID(), in: selection.scope, playerText: words,
                                                   allowsRecall: false, requireNew: true)
        let personal = selection.scope == .personal
        let receipt = personal
            ? String(localized: "Just saved in your personal journal, for you only.")
            : String(localized: "Just saved in the selected planet’s journal, for you only.")
        // Existing shortcuts can consume the returned value. Only Siri and the snippet receive translated prose.
        let value = personal ? "Just saved in your personal journal, for you only."
            : "Just saved in the selected planet’s journal, for you only."
        return try PlanetShortcut.reply(value, presentation: receipt,
            opening: .init(page: .journal, scope: selection.scope, itemID: page.id))
    }
}

struct FinishSavedGoalIntent: AppIntent {
    static let title: LocalizedStringResource = "Finish a Saved Goal"
    static let description = IntentDescription("Mark a matching goal as done in your play plan. Reopen it in the app to take it back.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Exact goal title", requestValueDialog: "Which saved goal did you finish?")
    var goal: String
    @Parameter(title: "Planet") var planet: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Finish \(\.$goal)") { \.$planet }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog & ShowsSnippetView {
        try PlanetShortcut.requireUnlocked()
        let title = PlanetShortcut.trim(goal)
        guard !title.isEmpty else { throw $goal.needsValueError("Say or type the goal’s exact title.") }
        let journal = PlayGoalJournal.device
        let names = await PlanetShortcut.savedNames()
        let scopes: [PlayGoalScope]
        if PlanetShortcut.trim(planet).isEmpty {
            scopes = [.personal] + (try await PlanetShortcut.planets()).map(\.scope)
        } else {
            do { scopes = [(try await PlanetShortcut.select(planet)).scope] }
            catch PlanetShortcut.Problem.choosePlanet { throw $planet.needsValueError("Use the planet’s exact label, including its source.") }
        }
        var matches: [(scope: PlayGoalScope, goal: PlayGoal)] = []
        for scope in scopes {
            let plan = try await journal.read(scope)
            matches += plan.goals.filter { $0.matchesTitle(title, names: names) }.map { (scope, $0) }
        }
        if Set(matches.map(\.scope)).count > 1 {
            throw $planet.needsValueError("That title is in more than one plan. Which planet? You can also say Personal.")
        }
        guard matches.count == 1, let match = matches.first else {
            let text = matches.isEmpty ? "No saved goal has that exact title."
                : "More than one goal has that title. Specify a planet or choose the goal in the app."
            let presentation = matches.isEmpty ? String(localized: "No saved goal has that exact title.")
                : String(localized: "More than one goal has that title. Specify a planet or choose the goal in the app.")
            return try PlanetShortcut.reply(text, presentation: presentation, opening: .init(page: .goals))
        }
        try PlanetShortcut.requireUnlocked()
        _ = try await journal.change(.finish, title: title, id: match.goal.id, in: match.scope, names: names)
        let receipt = match.goal.completed
            ? "Already marked done\(PlanetShortcut.dated(match.goal.finishDate))."
            : "Just marked done in your saved play plan."
        let next = match.goal.completed ? " Open the goal to reopen it."
            : " Open the goal to keep this moment or reopen it."
        let date = PlanetShortcut.shownDate(match.goal.finishDate)
        let presentation = match.goal.completed
            ? String(localized: "Already marked done · \(date). Open the goal to reopen it.")
            : String(localized: "Just marked done in your saved play plan. Open the goal to keep this moment or reopen it.")
        return try PlanetShortcut.reply(receipt + next, presentation: presentation,
            opening: .init(page: .goals, scope: match.scope, itemID: match.goal.id,
                           offerFinishedMoment: match.goal.completed ? nil : true))
    }
}

/// Carries an app destination and record identifiers. The app reloads the record when opened.
struct PlanetShortcutRoute: Codable, Equatable, Sendable {
    enum Page: String, Codable, Sendable { case catches, neighbors, market, journal, goals }
    let page: Page
    var scope: PlayGoalScope?
    var itemID: UUID?
    var hour: Int?
    var offerFinishedMoment: Bool?
}

struct OpenPlanetShortcutPageIntent: AppIntent {
    static let title: LocalizedStringResource = "Open in Dear Little Planet"
    static let isDiscoverable = false
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static var openAppWhenRun: Bool { true }
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .foreground(.immediate) }

    @Parameter(title: "Page") var routeData: String

    init() {}
    init(routeData: String) { self.routeData = routeData }

    @MainActor
    func perform() async throws -> some IntentResult {
        try PlanetShortcut.requireUnlocked()
        guard let data = Data(base64Encoded: routeData),
              let route = try? JSONDecoder().decode(PlanetShortcutRoute.self, from: data) else {
            throw PlanetShortcut.Problem.missingPage
        }
        JournalRequest.shared.pending = .shortcut(route)
        return .result()
    }
}

@MainActor
enum PlanetShortcut {
    struct Selection {
        var scope: PlayGoalScope = .personal
        var readings: [PlanetReading] = []
        var label: String?
        var legacyLabel: String?
    }

    enum Problem: LocalizedError {
        case locked, choosePlanet, unknownPlanet, missingPage

        var errorDescription: String? {
            switch self {
            case .locked: return String(localized: "Unlock this iPhone to use that journal action.")
            case .choosePlanet: return String(localized: "Choose a saved planet by its exact label, or enter Personal.")
            case .unknownPlanet: return String(localized: "No saved planet matches. Check its label in the app.")
            case .missingPage: return String(localized: "This journal page is no longer available.")
            }
        }
    }

    static func requireUnlocked() throws {
        // The system policy requires this device to unlock before perform. Recheck after asynchronous reads.
        guard UIApplication.shared.isProtectedDataAvailable else { throw Problem.locked }
    }

    static func trim(_ text: String?) -> String {
        (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func dated(_ date: Date?) -> String {
        date.map { " from " + $0.formatted(date: .abbreviated, time: .shortened) } ?? ", date unknown"
    }

    /// The displayed receipt uses the player's locale. Workflow outputs still use dated(_:).
    static func shownDate(_ date: Date?) -> String {
        let style = Date.FormatStyle(date: .abbreviated, time: .shortened).locale(PlayerLanguage.locale)
        return date?.formatted(style) ?? String(localized: "Date unknown")
    }

    static func savedNames() async -> GameNames {
        let language = GameLanguage.selected
        return await CatalogueReader.shared.savedNames(language) ?? GameNames(language: language)
    }

    static func planets() async throws -> [Selection] {
        var saved: [Selection] = []
        for origin in [DeviceJournal.Origin.planetCard, .files] {
            guard UserDefaults.standard.string(forKey: origin.rawValue).flatMap(UUID.init(uuidString:)) != nil else { continue }
            let journal = origin == .planetCard ? DeviceJournal.connectedCards : DeviceJournal(.files)
            let id = try await journal.journalID()
            for role in try await journal.roles() {
                let readings = try await journal.readings(for: role)
                let planet = FirstMoveView.Planet(origin: origin, role: role)
                let name = readings.first?.planetName
                saved.append(.init(scope: PlayGoalScope(journalID: id, role: role), readings: readings,
                                   label: planet.displayTitle(named: name), legacyLabel: planet.legacyShortcutLabel(named: name)))
            }
        }
        return saved
    }

    static func select(_ planet: String?, personalByDefault: Bool = false) async throws -> Selection {
        let label = trim(planet)
        if label.caseInsensitiveCompare("Personal") == .orderedSame
            || label.caseInsensitiveCompare(String(localized: "Personal")) == .orderedSame
            || (personalByDefault && label.isEmpty) { return .init() }
        let saved = try await planets()
        if label.isEmpty {
            guard saved.count <= 1 else { throw Problem.choosePlanet }
            return saved.first ?? .init()
        }
        let matches = saved.filter { choice in
            choice.label?.caseInsensitiveCompare(label) == .orderedSame ||
                choice.legacyLabel?.caseInsensitiveCompare(label) == .orderedSame ||
                choice.readings.first?.planetName?.caseInsensitiveCompare(label) == .orderedSame
        }
        guard matches.count <= 1 else { throw Problem.choosePlanet }
        guard let selected = matches.first else { throw Problem.unknownPlanet }
        return selected
    }

    static func reply(_ text: String, presentation: String? = nil, opening route: PlanetShortcutRoute) throws
        -> some IntentResult & ReturnsValue<String> & ProvidesDialog & ShowsSnippetView {
        let path = try JSONEncoder().encode(route).base64EncodedString()
        // An intent returned with opensIntent runs by itself, which would take the player out of the game.
        let shown = PlayerLanguage.identifier.hasPrefix("en") ? text : presentation ?? text
        return .result(value: text, dialog: "\(shown)", view: PlanetShortcutAnswer(text: shown, routeData: path))
    }
}

/// The answer under Siri or a shortcut. Opening the app stays the player’s choice.
struct PlanetShortcutAnswer: View {
    let text: String
    let routeData: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(text)
            if #available(iOS 17.0, *) {
                Button("Open in Dear Little Planet", intent: OpenPlanetShortcutPageIntent(routeData: routeData))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
    }
}

/// Opens the existing views after re-reading the selected scope and its current record.
struct PlanetShortcutDestination: View {
    let route: PlanetShortcutRoute
    @State private var selection: PlanetShortcut.Selection?
    @State private var journalPage: MemoryPage?
    @State private var unavailable = false

    var body: some View {
        Group {
            if unavailable {
                Text("This saved page or planet is no longer available.")
            } else if let selection {
                let scope = selection.scope
                switch route.page {
                case .catches:
                    CreatureOutingView(journal: .device, scope: scope, sample: false, conditions: .init(hour: route.hour ?? currentHour(in: scope)))
                case .neighbors:
                    NeighborGiftRoundView(journal: .device, scope: scope,
                        rosterCard: PlanetReading.rosterForPlanning(in: selection.readings, at: .now).card)
                case .journal:
                    if let journalPage {
                        ReviewMemoryPage(scope: scope, page: journalPage)
                    }
                case .goals:
                    PlayPlanView(journal: .device, scope: scope, readings: selection.readings,
                                 requestedGoalID: route.itemID, offerForRequestedGoal: route.offerFinishedMoment == true)
                case .market:
                    HomeShopView()
                }
            } else {
                ProgressView("Opening the journal…")
            }
        }
        .task(id: route) {
            do {
                let scope = route.scope ?? .personal
                let current: PlanetShortcut.Selection
                if route.page == .catches, route.scope == nil {
                    // The quick action names no planet. The one last opened in Today knows the server's clock.
                    let last = HomeScreenPlanUpdate.shared.scope
                    current = try await PlanetShortcut.planets().first { $0.scope == last } ?? .init()
                } else if scope == .personal {
                    current = .init()
                } else {
                    guard let saved = try await PlanetShortcut.planets().first(where: { $0.scope == scope }) else {
                        throw PlanetShortcut.Problem.missingPage
                    }
                    current = saved
                }
                if route.page == .journal {
                    guard let id = route.itemID,
                          let page = try await MemoryBook.device.page(id, in: scope, forAssistant: false) else {
                        throw PlanetShortcut.Problem.missingPage
                    }
                    journalPage = page
                }
                try Task.checkCancellation()
                selection = current
            } catch {
                if !Task.isCancelled { unavailable = true }
            }
        }
    }

    private func currentHour(in scope: PlayGoalScope) -> Int {
        GameServerChoice.known(for: scope).map { BeforeResetGuide.Clock($0).hour }
            ?? Calendar.current.component(.hour, from: .now)
    }
}
