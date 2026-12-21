import AppIntents
import SwiftUI
import UserNotifications
import PlanetCore

@main
struct PlanetCompanionApp: App {
    init() {
        UNUserNotificationCenter.current().delegate = JournalRequest.shared
    }

    var body: some Scene {
        WindowGroup {
            PlanetJournalView()
                .onOpenURL { url in
                    if url == JournalWidgetRoute.landmark {
                        JournalRequest.shared.pending = .widgetLandmark
                    }
                }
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
        case widgetLandmark
    }

    static let shared = JournalRequest()
    @Published var pending: Destination?

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        notification.request.identifier == ShopPeriodReminderView.identifier ? [.banner, .sound] : []
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let request = response.notification.request
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              request.identifier == ShopPeriodReminderView.identifier,
              let seconds = request.content.userInfo["periodEnd"] as? Double else { return }
        await openShopReminder(periodEnd: seconds)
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

    @Parameter(title: "Screenshot", supportedTypeIdentifiers: ["public.image"])
    var picture: IntentFile

    static var parameterSummary: some ParameterSummary {
        Summary("Queue \(\.$picture) for my planet journal")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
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
    }
}

/// Files and player-selected web cards have distinct local histories. A viewed card does not prove account ownership.
actor DeviceJournal {
    static let connectedCards = DeviceJournal(.planetCard)
    enum Origin: String, Sendable { case files = "importedPlanetJournal", planetCard = "viewedPlanetCardJournal" }
    enum RefreshError: Error { case differentPlanet, missingPlanet }
    let origin: Origin
    private var history: PlanetHistory?
    private let automaticRefreshKey = "keepViewedPlanetCardCurrent"
    private var automaticRefreshGeneration = UUID()
    private var nextCardCheck: [PlanetReading.Role: Date] = [:]
    private var activeCardChecks = Set<PlanetReading.Role>()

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
    func readings(for role: PlanetReading.Role) throws -> [PlanetReading] { try open().readings(for: role) }

    /// Only resolve a connected journal the player actually opened, never a file import with the same UID.
    func connectedReadings(in scope: PlayGoalScope) throws -> [PlanetReading]? {
        guard origin == .planetCard, let role = scope.role, let id = scope.journalID,
              UserDefaults.standard.string(forKey: origin.rawValue).flatMap(UUID.init(uuidString:)) == id else { return nil }
        return try readings(for: role)
    }

    func removeReadings(for role: PlanetReading.Role, matching reviewed: [PlanetReading]) throws {
        try open().removeReadings(for: role, matching: reviewed)
        if origin == .planetCard, activeCardChecks.contains(role) {
            automaticRefreshGeneration = UUID()
            activeCardChecks.removeAll()
            nextCardCheck.removeAll()
        }
    }

    func save(_ card: PlanetReading) throws -> [PlanetReading.Role] {
        let store = try open()
        try store.remember(card)
        if origin == .planetCard { UserDefaults.standard.set(true, forKey: automaticRefreshKey) }
        return try store.roles()
    }

    /// Append to a still-saved Card and return its current timeline.
    func refreshCard(_ card: PlanetReading, for role: PlanetReading.Role) throws -> [PlanetReading] {
        guard origin == .planetCard, card.role == role else { throw RefreshError.differentPlanet }
        let store = try open()
        guard !(try store.readings(for: role, limit: 1)).isEmpty else { throw RefreshError.missingPlanet }
        try store.remember(card)
        UserDefaults.standard.set(true, forKey: automaticRefreshKey)
        return try store.readings(for: role)
    }

    /// Keep a second window or a quick return to the same visit from opening the provider twice.
    func beginAutomaticCardCheck(for role: PlanetReading.Role, interval: TimeInterval, force: Bool = false) throws -> UUID? {
        guard origin == .planetCard, automaticCardChecksEnabled, !activeCardChecks.contains(role),
              let latest = try latest(for: role) else { return nil }
        let now = Date.now
        if !force {
            guard now.timeIntervalSince(latest.observedAt) >= interval,
                  nextCardCheck[role].map({ $0 <= now }) ?? true else { return nil }
        }
        nextCardCheck[role] = now.addingTimeInterval(interval)
        activeCardChecks.insert(role)
        return automaticRefreshGeneration
    }

    func finishAutomaticCardCheck(for role: PlanetReading.Role, generation: UUID) {
        if generation == automaticRefreshGeneration { activeCardChecks.remove(role) }
    }

    func saveAutomaticCard(_ card: PlanetReading, for role: PlanetReading.Role, generation: UUID) throws -> [PlanetReading]? {
        try Task.checkCancellation()
        guard generation == automaticRefreshGeneration, automaticCardChecksEnabled else { return nil }
        guard card.role == role else { throw RefreshError.differentPlanet }
        guard let latest = try latest(for: role) else { throw RefreshError.missingPlanet }
        if card.observedAt <= latest.observedAt { return try readings(for: role) }
        return try refreshCard(card, for: role)
    }

    func stopAutomaticCardChecks() {
        UserDefaults.standard.set(false, forKey: automaticRefreshKey)
        automaticRefreshGeneration = UUID()
        nextCardCheck.removeAll()
        activeCardChecks.removeAll()
    }

    private var automaticCardChecksEnabled: Bool {
        (UserDefaults.standard.object(forKey: automaticRefreshKey) as? Bool) ?? true
    }

    func importProgress(from url: URL) throws -> (all: [PlanetReading.Role], imported: Set<PlanetReading.Role>) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let store = try open()
        let imported = try store.importProgress(Data(contentsOf: url))
        return (try store.roles(), imported)
    }
}
