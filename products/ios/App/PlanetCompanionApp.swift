import SwiftUI
import PlanetCore

@main
struct PlanetCompanionApp: App {
    var body: some Scene {
        WindowGroup { PlanetJournalView() }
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
