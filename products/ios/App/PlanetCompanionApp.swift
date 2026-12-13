import AppIntents
import SwiftUI
import PlanetCore

@main
struct PlanetCompanionApp: App {
    var body: some Scene {
        WindowGroup { PlanetJournalView() }
    }
}

/// A shortcut can arrive before SwiftUI has opened either journal or while a player is editing.
/// Only the latest request survives until home is ready. Nothing is written to the saved plan.
@MainActor
final class FirstMoveRequest: ObservableObject {
    static let shared = FirstMoveRequest()
    @Published var pending: String?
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
        FirstMoveRequest.shared.pending = time
        return .result()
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
    }
}

/// Files and player-selected web cards have distinct local histories. A viewed card does not prove account ownership.
actor DeviceJournal {
    enum Origin: String { case files = "importedPlanetJournal", planetCard = "viewedPlanetCardJournal" }
    let origin: Origin
    private var history: PlanetHistory?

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
    func journalID() throws -> UUID { try open().accountID }
    func readings(for role: PlanetReading.Role) throws -> [PlanetReading] { try open().readings(for: role) }
    func removeReadings(for role: PlanetReading.Role, matching reviewed: [PlanetReading]) throws {
        try open().removeReadings(for: role, matching: reviewed)
    }

    func save(_ card: PlanetReading) throws -> [PlanetReading.Role] {
        let store = try open()
        try store.remember(card)
        return try store.roles()
    }

    func importProgress(from url: URL) throws -> (all: [PlanetReading.Role], imported: Set<PlanetReading.Role>) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let store = try open()
        let imported = try store.importProgress(Data(contentsOf: url))
        return (try store.roles(), imported)
    }
}
