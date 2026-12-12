import SwiftUI
import PlanetCore

@main
struct PlanetCompanionApp: App {
    var body: some Scene {
        WindowGroup { PlanetJournalView() }
    }
}

/// Imported observations have a separate, persistent local journal from future signed-in connections.
actor ImportedJournal {
    private var history: PlanetHistory?

    private func open() throws -> PlanetHistory {
        if let history { return history }
        let defaults = UserDefaults.standard
        let key = "importedPlanetJournal"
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

    func importProgress(from url: URL) throws -> [PlanetReading.Role] {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let store = try open()
        try store.importProgress(Data(contentsOf: url))
        return try store.roles()
    }
}
