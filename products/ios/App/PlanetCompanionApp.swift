import AppIntents
import BackgroundTasks
import CoreSpotlight
import SwiftUI
import UIKit
import UserNotifications
import PlanetCore

private struct GameNamesKey: EnvironmentKey {
    static let defaultValue = GameNames()
}

extension EnvironmentValues {
    var gameNames: GameNames {
        get { self[GameNamesKey.self] }
        set { self[GameNamesKey.self] = newValue }
    }
}

private struct PageOnSkyKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True where a page shows the night sky behind its list.
    var pageOnSky: Bool {
        get { self[PageOnSkyKey.self] }
        set { self[PageOnSkyKey.self] = newValue }
    }
}

private struct TabletReadingWidth: ViewModifier {
    @Environment(\.pageOnSky) private var pageOnSky
    let width: CGFloat
    let onSky: Bool

    func body(content: Content) -> some View {
        content.frame(maxWidth: width).frame(maxWidth: .infinity)
            .background(onSky || pageOnSky ? Color.clear : Color(uiColor: .systemGroupedBackground))
    }
}

extension View {
    /// Keep a single reading measure without changing the phone's layout or view identity.
    /// A list paints only its own column, so the page beside it takes the same color. Pages on the sky stay clear.
    @MainActor @ViewBuilder func tabletReadingWidth(_ width: CGFloat = 680, onSky: Bool = false) -> some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            modifier(TabletReadingWidth(width: width, onSky: onSky))
        } else {
            self
        }
    }
}

/// Keep both scroll containers mounted while the window changes width.
struct TabletDetailColumns<Index: View, Detail: View>: View {
    @ScaledMetric(relativeTo: .body) private var minimumIndexWidth: CGFloat = 244
    @ScaledMetric(relativeTo: .body) private var minimumDetailWidth: CGFloat = 390
    let hasSelection: Bool
    @ViewBuilder let index: () -> Index
    @ViewBuilder let detail: () -> Detail

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let showsBoth = width >= minimumIndexWidth + minimumDetailWidth + 1
            let showsIndex = showsBoth || !hasSelection
            let indexWidth = showsBoth ? max(minimumIndexWidth, min(360, width * 0.34)) : width
            ZStack(alignment: .leading) {
                index()
                    .frame(width: indexWidth)
                    .opacity(showsIndex ? 1 : 0)
                    .disabled(!showsIndex)
                    .accessibilityHidden(!showsIndex)
                if showsBoth {
                    Rectangle()
                        .fill(Color(uiColor: .separator))
                        .frame(width: 1)
                        .padding(.leading, indexWidth)
                        .accessibilityHidden(true)
                }
                if hasSelection || showsBoth {
                    detail()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.leading, showsBoth ? indexWidth + 1 : 0)
                }
            }
        }
    }
}

@main
struct PlanetCompanionApp: App {
    @UIApplicationDelegateAdaptor(JournalAppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var phase
    @AppStorage(GameLanguage.preferenceKey) private var gameLanguageOverride: String?
    @State private var names = GameNames(language: GameLanguage.selected)
    @ObservedObject private var requests = JournalRequest.shared

    init() {
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["JOURNAL_TEST_RESET_SPROUT_PROVIDER"] == "1" {
            UserDefaults.standard.removeObject(forKey: SproutEntry.preferenceKey)
        }
        if ProcessInfo.processInfo.environment["JOURNAL_TEST_GAME_NAMES"] != nil,
           ProcessInfo.processInfo.environment["JOURNAL_TEST_PLAY_PLAN"] != nil,
           ProcessInfo.processInfo.environment["JOURNAL_TEST_RESET_LANGUAGE"] == "1" {
            UserDefaults.standard.set(GameLanguage.eng.rawValue, forKey: GameLanguage.preferenceKey)
        }
        if ProcessInfo.processInfo.environment["JOURNAL_TEST_RESET_READING_CHOICES"] == "1" {
            let defaults = UserDefaults.standard
            for key in [BackgroundReadings.foregroundCardChoiceKey, BackgroundReadings.openingCardKey,
                        BackgroundReadings.foregroundCardRevisionKey, BackgroundReadings.enabledKey,
                        BackgroundReadings.enabledKey + "Revision", ForegroundMarket.foregroundChoiceKey,
                        HomeShopJournal.deviceRefreshGrantKey] {
                defaults.removeObject(forKey: key)
            }
            if ProcessInfo.processInfo.environment["JOURNAL_TEST_LEGACY_OPENING_OFF"] == "1" {
                defaults.set(false, forKey: BackgroundReadings.openingCardKey)
            }
        }
        #endif
        UNUserNotificationCenter.current().delegate = JournalRequest.shared
    }

    var body: some Scene {
        let language = gameLanguageOverride.flatMap(GameLanguage.init(rawValue:)) ?? GameLanguage.selected
        WindowGroup {
            #if DEBUG && CHATGPT_PLAN_BROWSER_TEST && targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-ChatGPTPlanBrowserJourney") {
                ChatGPTPlanBrowserJourney()
            } else {
                journalOrPictures(language)
            }
            #else
            journalOrPictures(language)
            #endif
        }
        .backgroundTask(.appRefresh(BackgroundReadings.identifier)) {
            await BackgroundReadings.refresh()
        }
    }

    @ViewBuilder private func journalOrPictures(_ language: GameLanguage) -> some View {
        #if targetEnvironment(simulator)
        // The picture journey shows the answer cards alone, in states that are hard to reach by playing.
        if ProcessInfo.processInfo.arguments.contains("-AnswerCardPictures") {
            AnswerCardPictures()
        } else {
            journal(language)
        }
        #else
        journal(language)
        #endif
    }

    private func journal(_ language: GameLanguage) -> some View {
        PlanetJournalView()
            .environment(\.locale, PlayerLanguage.locale)
            .environment(\.gameNames, names)
            // A number pad has no Return key. Every form inherits this way to close it.
            .scrollDismissesKeyboard(.interactively)
            .task(id: language) {
                let choice = language
                let reader = CatalogueReader.shared
                let saved = await reader.savedNames(choice)
                guard !Task.isCancelled, choice == GameLanguage.selected else { return }
                names = saved ?? GameNames(language: choice)
                let followEnglishDevice = choice == .eng && !GameLanguage.isChosen
                if saved != nil || followEnglishDevice { await HomeScreenPlanUpdate.shared.use(names) }
                guard !followEnglishDevice, !Task.isCancelled else { return }
                let loaded = try? await reader.gameNames(choice)
                guard !Task.isCancelled, choice == GameLanguage.selected else { return }
                if let loaded { names = loaded }
                else if saved != nil { return }
                await HomeScreenPlanUpdate.shared.use(names)
            }
            .onContinueUserActivity(CSSearchableItemActionType) { activity in
                JournalSearch.shared.open(activity)
            }
            .task(id: phase) {
                if phase == .active { JournalSearch.shared.resume() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
                JournalSearch.shared.resume()
            }
            .onReceive(NotificationCenter.default.publisher(for: MemoryBook.savedPagesDidChange).receive(on: RunLoop.main)) { change in
                if let scope = change.object as? PlayGoalScope { JournalSearch.shared.changed(scope) }
            }
            .task(id: phase == .active ? requests.quickAction : nil) {
                JournalQuickActionPresentation.openPending(names: names)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIWindow.didBecomeKeyNotification)) { _ in
                Task { @MainActor in JournalQuickActionPresentation.openPending(names: names) }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
                Task { @MainActor in JournalQuickActionPresentation.openPending(names: names) }
            }
    }
}

/// Use the system's opportunistic runtime without starting another sign-in or collection loop.
@MainActor enum BackgroundReadings {
    nonisolated static let identifier = "com.wolfsblvt.petitplanet.journal.readings"
    nonisolated static let enabledKey = "allowBackgroundReadingChecks"
    nonisolated static let cardKey = "backgroundReadingCard"
    nonisolated static let lastOpportunityKey = "lastBackgroundReadingOpportunity"
    nonisolated static let lastCardAttemptKey = "lastBackgroundCardAttempt"
    nonisolated static let lastMarketAttemptKey = "lastBackgroundMarketAttempt"
    nonisolated static let openingCardKey = "allowOpeningPlanetCardChecks"
    nonisolated static let foregroundCardChoiceKey = "foregroundPlanetCardChoice"
    nonisolated static let foregroundCardRevisionKey = openingCardKey + "Revision"

    struct ForegroundCheckKey: Equatable {
        let scope: PlayGoalScope
        let revision: String?
    }

    struct CardAttempt: Codable {
        let finishedAt: Date
        let outcome: PlanetCardBrowser.BackgroundCheck
    }

    struct MarketAttempt: Codable {
        let finishedAt: Date
        let message: String
    }

    nonisolated static func currentPermission(_ key: String) -> @Sendable () -> Bool {
        let revisionKey = key + "Revision"
        let revision = UserDefaults.standard.string(forKey: revisionKey)
        return {
            UserDefaults.standard.bool(forKey: key) &&
                UserDefaults.standard.string(forKey: revisionKey) == revision
        }
    }

    static func changePermission(_ allowed: Bool, for key: String) {
        UserDefaults.standard.set(UUID().uuidString, forKey: key + "Revision")
        UserDefaults.standard.set(allowed, forKey: key)
    }

    static func setForegroundCardChecks(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: foregroundCardChoiceKey)
        changePermission(enabled, for: openingCardKey)
    }

    /// Old versions could store an opening-only choice. Preserve it until the player chooses the new all-app control.
    private static func storedOpeningChoice() -> Bool? {
        guard let domain = Bundle.main.bundleIdentifier else { return nil }
        return UserDefaults.standard.persistentDomain(forName: domain)?[openingCardKey] as? Bool
    }

    static func enableForegroundCardAfterReview() {
        if let choice = UserDefaults.standard.object(forKey: foregroundCardChoiceKey) as? Bool {
            changePermission(choice, for: openingCardKey)
        } else if storedOpeningChoice() == nil {
            setForegroundCardChecks(true)
        }
    }

    static func suspendForegroundCardChecks() {
        let legacy = storedOpeningChoice()
        if legacy == true, UserDefaults.standard.object(forKey: foregroundCardChoiceKey) == nil {
            UserDefaults.standard.set(true, forKey: foregroundCardChoiceKey)
        }
        changePermission(false, for: openingCardKey)
        if legacy == nil, UserDefaults.standard.object(forKey: foregroundCardChoiceKey) == nil {
            UserDefaults.standard.removeObject(forKey: openingCardKey)
        }
    }

    nonisolated static func currentVisitPermission() -> @Sendable () -> Bool {
        let revision = UserDefaults.standard.string(forKey: foregroundCardRevisionKey)
        return {
            (UserDefaults.standard.object(forKey: foregroundCardChoiceKey) as? Bool) != false &&
                UserDefaults.standard.string(forKey: foregroundCardRevisionKey) == revision
        }
    }

    static func roleData(_ role: PlanetReading.Role) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return (try? encoder.encode(role)) ?? Data()
    }

    @discardableResult static func schedule() -> Bool {
        let scheduler = BGTaskScheduler.shared
        guard UserDefaults.standard.bool(forKey: enabledKey) else {
            scheduler.cancel(taskRequestWithIdentifier: identifier)
            return true
        }
        guard UIApplication.shared.backgroundRefreshStatus == .available else { return false }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = .now.addingTimeInterval(15 * 60)
        do {
            try scheduler.submit(request)
            return true
        } catch {
            return false
        }
    }

    static func refresh() async {
        let allowed = currentPermission(enabledKey)
        guard allowed(), !Task.isCancelled else { return }
        UserDefaults.standard.set(Date.now.timeIntervalSince1970, forKey: lastOpportunityKey)
        schedule()
        async let market: Void = refreshMarket(allowed: allowed)
        async let card: Void = refreshCard(allowed: allowed)
        _ = await (market, card)
    }

    private static func refreshMarket(allowed: @escaping @Sendable () -> Bool) async {
        guard let message = await ForegroundMarket.shared.checkOnceIfDue(allowed: allowed),
              allowed(), !Task.isCancelled,
              let receipt = try? JSONEncoder().encode(MarketAttempt(finishedAt: .now, message: message)) else { return }
        UserDefaults.standard.set(receipt, forKey: lastMarketAttemptKey)
    }

    private static func refreshCard(allowed: @escaping @Sendable () -> Bool) async {
        let journal = DeviceJournal.connectedCards
        guard let roles = try? await journal.roles(), !Task.isCancelled,
              allowed() else { return }
        let data = UserDefaults.standard.data(forKey: cardKey) ?? Data()
        let selected = try? JSONDecoder().decode(PlanetReading.Role.self, from: data)
        let role = data.isEmpty && roles.count == 1 ? roles.first : selected.flatMap { roles.contains($0) ? $0 : nil }
        guard let role else { return }
        guard let outcome = await PlanetCardBrowser.checkOnceIfDue(role: role, journal: journal, allowed: allowed),
              allowed(), !Task.isCancelled,
              let receipt = try? JSONEncoder().encode(CardAttempt(finishedAt: .now, outcome: outcome)) else { return }
        UserDefaults.standard.set(receipt, forKey: lastCardAttemptKey)
    }
}

struct ReadingRefreshSettings: View {
    let roles: [PlanetReading.Role]
    @Environment(\.dismiss) private var dismiss
    @AppStorage(BackgroundReadings.enabledKey) private var enabled = false
    @AppStorage(BackgroundReadings.openingCardKey) private var allowOpeningCard = false
    @AppStorage(BackgroundReadings.foregroundCardChoiceKey) private var foregroundCardChoice: Bool?
    @AppStorage(BackgroundReadings.cardKey) private var selectedCard = Data()
    @AppStorage(BackgroundReadings.lastOpportunityKey) private var lastOpportunity: Double = 0
    @AppStorage(BackgroundReadings.lastCardAttemptKey) private var lastCardAttempt = Data()
    @AppStorage(BackgroundReadings.lastMarketAttemptKey) private var lastMarketAttempt = Data()
    @State private var schedulingUnavailable = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Allow background reading checks", isOn: Binding(get: { enabled }, set: {
                        BackgroundReadings.changePermission($0, for: BackgroundReadings.enabledKey)
                    }))
                        .accessibilityIdentifier("allow-background-readings")
                    if enabled, roles.count > 1 {
                        Picker("Planet Card", selection: $selectedCard) {
                            Text("Choose a Card").tag(Data())
                            ForEach(roles, id: \.self) { role in
                                Text(FirstMoveView.Planet(origin: .planetCard, role: role).title)
                                    .tag(BackgroundReadings.roleData(role))
                            }
                        }
                    }
                    if enabled, schedulingUnavailable {
                        Text("Background refresh is currently unavailable. Check Background App Refresh in iOS Settings. You can still refresh readings while using the app.")
                            .foregroundStyle(.secondary)
                    }
                    if lastOpportunity > 0 {
                        LabeledContent("Last background opportunity", value: Date(timeIntervalSince1970: lastOpportunity).formatted())
                    } else if enabled {
                        Text("Waiting for iOS to grant a background opportunity.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    if let attempt = try? JSONDecoder().decode(BackgroundReadings.CardAttempt.self, from: lastCardAttempt) {
                        LabeledContent("Last background Planet Card check", value: attempt.finishedAt.formatted())
                        Text(attempt.outcome.message).font(.footnote).foregroundStyle(.secondary)
                    }
                    if let attempt = try? JSONDecoder().decode(BackgroundReadings.MarketAttempt.self, from: lastMarketAttempt) {
                        LabeledContent("Last background Market check", value: attempt.finishedAt.formatted())
                        Text(AnswerCardView.playerLine(attempt.message)).font(.footnote).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("While you’re away")
                } footer: {
                    Text("When iOS gives Dear Planet time, it can check a saved Planet Card and your opted-in Market. It uses the existing game sign-ins. The system chooses when to run these checks. Confirm the reading time before using a price.")
                }
                Section("During play") {
                    Toggle("Keep Planet Card current while using Dear Planet", isOn: Binding(get: { allowOpeningCard }, set: {
                        BackgroundReadings.setForegroundCardChecks($0)
                    }))
                    .accessibilityIdentifier("allow-opening-card")
                    if !allowOpeningCard, foregroundCardChoice == nil {
                        Text("Your earlier setting checks in visits and chat. Turn on to check throughout the app, or pause all foreground checks.")
                        Button("Pause all foreground Card checks") { BackgroundReadings.setForegroundCardChecks(false) }
                    } else {
                        Text("Uses the existing sign-in to check the selected connected Card during use. Manual refresh and saved readings remain available when this is off.")
                    }
                }
            }
            .navigationTitle("Reading refresh")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onAppear {
                if !roles.contains(where: { BackgroundReadings.roleData($0) == selectedCard }) { selectedCard = Data() }
                schedulingUnavailable = UIApplication.shared.backgroundRefreshStatus != .available
            }
            .onChange(of: enabled) { _ in schedulingUnavailable = !BackgroundReadings.schedule() }
        }
    }
}

/// Keep the latest shortcut or reminder tap until the journal can open it without losing an edit.
@MainActor
final class JournalRequest: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    enum Destination: Equatable {
        case firstMove(String)
        case findGoals(String)
        case shop(reminderEnd: Date?)
        case priceNotice(PriceNotice, crop: String)
        case calendarReminder(CalendarReminder)
        case widgetLandmark
        case widgetPlan
        case shortcut(PlanetShortcutRoute)
        case journalSearch(JournalSearchRoute)
    }

    static let shared = JournalRequest()
    @Published var pending: Destination?
    @Published var quickAction: JournalQuickAction?

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        if notification.request.identifier == ShopPeriodReminderView.identifier { return [.banner, .sound] }
        if CalendarReminder.receipt(from: notification.request) != nil { return [.banner, .sound] }
        guard let notice = PriceWatchAlerts.notice(from: notification.request),
              let plan = try? await PlayGoalJournal.device.read(.personal),
              plan.watches.contains(where: { $0.itemID == notice.itemID && plan.notifies($0) }),
              Date.now < notice.endsAt else { return [] }
        return [.banner, .list]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let request = response.notification.request
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
        if let reminder = CalendarReminder.receipt(from: request) {
            await MainActor.run { self.pending = .calendarReminder(reminder) }
            return
        }
        if let notice = PriceWatchAlerts.notice(from: request) {
            let crop = request.content.title
            await MainActor.run { self.pending = .priceNotice(notice, crop: crop) }
            return
        }
        guard request.identifier == ShopPeriodReminderView.identifier,
              let seconds = request.content.userInfo["periodEnd"] as? Double else { return }
        await openShopReminder(periodEnd: seconds)
    }

    func openWidgetLink(_ url: URL) {
        switch url {
        case JournalWidgetRoute.landmark: pending = .widgetLandmark
        case JournalWidgetRoute.today: pending = .widgetPlan
        default: break
        }
    }

    func openShopReminder(periodEnd: Double) {
        pending = .shop(reminderEnd: Date(timeIntervalSince1970: periodEnd))
    }
}

struct PlanFirstMoveIntent: AppIntent {
    static var title: LocalizedStringResource = "Plan My First Move"
    static var description = IntentDescription("Open the journal’s offline plan. Leave minutes empty to use your saved budget.")
    static var openAppWhenRun: Bool { true }
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .foreground(.immediate) }

    @Parameter(title: "Minutes for this visit")
    var minutes: Int?

    @MainActor
    func perform() async throws -> some IntentResult {
        let time = minutes.map(String.init) ?? ""
        guard validMinutes(time) else {
            throw $minutes.needsValueError("Enter 1 to 1440 minutes for this visit.")
        }
        JournalRequest.shared.pending = .firstMove(time)
        return .result()
    }
}

struct FindSavedGoalsIntent: AppIntent {
    static var title: LocalizedStringResource = "Find Saved Goals"
    static var description = IntentDescription("Search goals and collection clues on this device. Leave the search empty to see recent bookmarks first.")
    static var openAppWhenRun: Bool { true }
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .foreground(.immediate) }

    @Parameter(title: "Words to find")
    var query: String?

    @MainActor
    func perform() async throws -> some IntentResult {
        JournalRequest.shared.pending = .findGoals(query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
        return .result()
    }
}

/// A screenshot can go straight from the Shortcuts Take Screenshot action to the same private inbox as Share.
struct QueuePlanetScreenshotIntent: AppIntent {
    static var title: LocalizedStringResource = "Queue Planet Screenshot"
    static var description = IntentDescription("Keep a selected screenshot on this device for review in Shared screenshots. Choose the journal and confirm any inventory changes in the app.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication

    @Parameter(title: "Screenshot", supportedTypeIdentifiers: ["public.image"])
    var picture: IntentFile

    static var parameterSummary: some ParameterSummary {
        Summary("Queue \(\.$picture) for my planet journal")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        try PlanetShortcut.requireUnlocked()
        guard let inbox = SharedScreenshots.device else { throw CocoaError(.fileNoSuchFile) }
        try inbox.enqueue(picture.data, suggestedName: picture.filename)
        return .result(dialog: "Screenshot kept on this device. Find it in Shared screenshots when you open the journal.")
    }
}

struct PlanetJournalShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PlanFirstMoveIntent(),
            phrases: [
                "Plan my first move in \(.applicationName)",
                "What should I do first in \(.applicationName)"
            ],
            shortTitle: "Plan My First Move",
            systemImageName: "list.bullet.clipboard"
        )
        AppShortcut(
            intent: FindSavedGoalsIntent(),
            phrases: [
                "Find my saved goals in \(.applicationName)",
                "Where did I leave off in \(.applicationName)"
            ],
            shortTitle: "Find Saved Goals",
            systemImageName: "magnifyingglass"
        )
        AppShortcut(
            intent: CatchNowIntent(),
            phrases: ["What can I catch in \(.applicationName)", "What \(\.$kind) can I catch in \(.applicationName)"],
            shortTitle: "What Can I Catch?",
            systemImageName: "fish"
        )
        AppShortcut(
            intent: NextNeighborVisitIntent(),
            phrases: ["Who should I visit in \(.applicationName)"],
            shortTitle: "Who Should I Visit?",
            systemImageName: "gift"
        )
        AppShortcut(
            intent: SavedCropPriceIntent(),
            phrases: ["Check a crop price in \(.applicationName)"],
            shortTitle: "Check a Crop Price",
            systemImageName: "tag"
        )
        AppShortcut(
            intent: SavePlanetNoteIntent(),
            phrases: ["Save a journal note in \(.applicationName)"],
            shortTitle: "Save a Journal Note",
            systemImageName: "note.text"
        )
        AppShortcut(
            intent: FinishSavedGoalIntent(),
            phrases: ["Finish a saved goal in \(.applicationName)"],
            shortTitle: "Finish a Saved Goal",
            systemImageName: "checkmark.circle"
        )
    }
}

/// Files and player-selected web cards have distinct local histories. A viewed card does not prove account ownership.
actor DeviceJournal {
    static let connectedCards = DeviceJournal(.planetCard)
    static let cardDidChange = Notification.Name("DeviceJournal.cardDidChange")
    struct CardUpdate: Sendable {
        let scope: PlayGoalScope
        let readings: [PlanetReading]
    }
    enum Origin: String, Sendable { case files = "importedPlanetJournal", planetCard = "viewedPlanetCardJournal" }
    enum RefreshError: Error { case differentPlanet, missingPlanet }
    let origin: Origin
    private var history: PlanetHistory?
    private let automaticRefreshKey = "keepViewedPlanetCardCurrent"
    private var nextCardCheck: [PlanetReading.Role: Date] = [:]
    private var activeCardChecks: [PlanetReading.Role: UUID] = [:]

    init(_ origin: Origin) { self.origin = origin }

    private func open() throws -> PlanetHistory {
        if let history { return history }
        let defaults = UserDefaults.standard
        let key = origin.rawValue
        let id: UUID
        if let saved = defaults.string(forKey: key).flatMap(UUID.init(uuidString:)) {
            id = saved
        } else {
            id = UUID()
            defaults.set(id.uuidString, forKey: key)
        }
        let opened = try PlanetHistory(accountID: id)
        history = opened
        return opened
    }

    func roles() throws -> [PlanetReading.Role] { try open().roles() }
    func latest(for role: PlanetReading.Role) throws -> PlanetReading? {
        try open().readings(for: role, limit: 1).first
    }
    func journalID() throws -> UUID { try open().accountID }
    func readings(for role: PlanetReading.Role, limit: Int? = nil) throws -> [PlanetReading] {
        try open().readings(for: role, limit: limit)
    }

    /// Only resolve a connected journal the player actually opened, never a file import with the same UID.
    func connectedReadings(in scope: PlayGoalScope, limit: Int? = nil) throws -> [PlanetReading]? {
        guard origin == .planetCard, let role = scope.role, let id = scope.journalID,
              UserDefaults.standard.string(forKey: origin.rawValue).flatMap(UUID.init(uuidString:)) == id else { return nil }
        return try open().readings(for: role, limit: limit)
    }

    /// Read this planet's saved history from the journal it belongs to. The journal ID keeps equal UIDs apart.
    static func savedReadings(in scope: PlayGoalScope, limit: Int? = nil) async throws -> [PlanetReading] {
        guard let role = scope.role, let id = scope.journalID else { return [] }
        if let cards = try await connectedCards.connectedReadings(in: scope, limit: limit) { return cards }
        guard UserDefaults.standard.string(forKey: Origin.files.rawValue).flatMap(UUID.init(uuidString:)) == id else { return [] }
        let files = DeviceJournal(.files)
        return try await files.readings(for: role, limit: limit)
    }

    func removeReadings(for role: PlanetReading.Role, matching reviewed: [PlanetReading]) throws {
        try open().removeReadings(for: role, matching: reviewed)
        if origin == .planetCard, activeCardChecks[role] != nil {
            activeCardChecks.removeAll()
            nextCardCheck.removeAll()
        }
    }

    func save(_ card: PlanetReading, allowed: @Sendable () -> Bool = { true }) throws -> (roles: [PlanetReading.Role], firstForPlanet: Bool) {
        guard allowed() else { throw CancellationError() }
        let store = try open()
        let firstForPlanet = try store.readings(for: card.role, limit: 1).isEmpty
        try store.remember(card)
        if origin == .planetCard {
            UserDefaults.standard.set(true, forKey: automaticRefreshKey)
            notifyCardChange(accountID: store.accountID, role: card.role, readings: try store.readings(for: card.role))
        }
        return (try store.roles(), firstForPlanet)
    }

    /// Undo a newly kept Card only while it is still the planet's entire reading history.
    func undoFirstCard(_ card: PlanetReading) throws -> [PlanetReading.Role] {
        try removeReadings(for: card.role, matching: [card])
        return try roles()
    }

    /// Append to a still-saved Card and return its current timeline.
    func refreshCard(_ card: PlanetReading, for role: PlanetReading.Role,
                     allowed: @Sendable () -> Bool = { true }) throws -> [PlanetReading] {
        guard allowed() else { throw CancellationError() }
        guard origin == .planetCard, card.role == role else { throw RefreshError.differentPlanet }
        let store = try open()
        guard !(try store.readings(for: role, limit: 1)).isEmpty else { throw RefreshError.missingPlanet }
        try store.remember(card)
        UserDefaults.standard.set(true, forKey: automaticRefreshKey)
        let readings = try store.readings(for: role)
        notifyCardChange(accountID: store.accountID, role: role, readings: readings)
        return readings
    }

    private func notifyCardChange(accountID: UUID, role: PlanetReading.Role, readings: [PlanetReading]) {
        let update = CardUpdate(scope: .init(journalID: accountID, role: role), readings: readings)
        NotificationCenter.default.post(name: Self.cardDidChange, object: update)
    }

    /// Keep a second window or a quick return to the same visit from opening the provider twice.
    func beginAutomaticCardCheck(for role: PlanetReading.Role, interval: TimeInterval, force: Bool = false) throws -> UUID? {
        guard origin == .planetCard, automaticCardChecksEnabled, activeCardChecks[role] == nil,
              let latest = try latest(for: role) else { return nil }
        let now = Date.now
        if !force {
            guard now.timeIntervalSince(latest.observedAt) >= interval,
                  nextCardCheck[role].map({ $0 <= now }) ?? true else { return nil }
        }
        nextCardCheck[role] = now.addingTimeInterval(interval)
        let generation = UUID()
        activeCardChecks[role] = generation
        return generation
    }

    func permitsAutomaticCardRequest(for role: PlanetReading.Role, generation: UUID) -> Bool {
        origin == .planetCard && automaticCardChecksEnabled && activeCardChecks[role] == generation
    }

    func delayUntilCardCheck(for role: PlanetReading.Role, interval: TimeInterval) -> TimeInterval {
        if activeCardChecks[role] != nil { return 5 }
        guard automaticCardChecksEnabled else { return interval }
        guard let next = nextCardCheck[role] else { return 5 }
        return min(interval, max(1, next.timeIntervalSinceNow))
    }

    func finishAutomaticCardCheck(for role: PlanetReading.Role, generation: UUID, interrupted: Bool = false) {
        if activeCardChecks[role] == generation {
            activeCardChecks.removeValue(forKey: role)
            if interrupted { nextCardCheck.removeValue(forKey: role) }
        }
    }

    func saveAutomaticCard(_ card: PlanetReading, for role: PlanetReading.Role, generation: UUID,
                           allowed: @Sendable () -> Bool = { true }) throws -> [PlanetReading]? {
        try Task.checkCancellation()
        guard allowed(), permitsAutomaticCardRequest(for: role, generation: generation) else { return nil }
        guard card.role == role else { throw RefreshError.differentPlanet }
        guard let latest = try latest(for: role) else { throw RefreshError.missingPlanet }
        if card.observedAt <= latest.observedAt { return try readings(for: role) }
        return try refreshCard(card, for: role, allowed: allowed)
    }

    func stopAutomaticCardChecks() {
        UserDefaults.standard.set(false, forKey: automaticRefreshKey)
        nextCardCheck.removeAll()
        activeCardChecks.removeAll()
    }

    private var automaticCardChecksEnabled: Bool {
        (UserDefaults.standard.object(forKey: automaticRefreshKey) as? Bool) ?? true
    }

    func importProgress(from url: URL) throws -> (all: [PlanetReading.Role], imported: Set<PlanetReading.Role>) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return try importProgress(PlanetHistory.readProgress(Data(contentsOf: url)))
    }

    func importProgress(_ readings: [PlanetReading]) throws -> (all: [PlanetReading.Role], imported: Set<PlanetReading.Role>) {
        let store = try open()
        try store.remember(readings)
        return (try store.roles(), Set(readings.map(\.role)))
    }

    func matchingObservations(_ readings: [PlanetReading]) throws -> [PlanetHistory.Observation] {
        if let history { return try history.matchingObservations(readings) }
        guard UserDefaults.standard.string(forKey: origin.rawValue).flatMap(UUID.init(uuidString:)) != nil else { return [] }
        return try open().matchingObservations(readings)
    }
}
