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
        let id = defaults.string(forKey: key).flatMap(UUID.init(uuidString:)) ?? UUID()
        defaults.set(id.uuidString, forKey: key)
        let opened = try PlanetHistory(accountID: id)
        history = opened
        return opened
    }

    func roles() throws -> [PlanetReading.Role] { try open().roles() }
    func readings(for role: PlanetReading.Role) throws -> [PlanetReading] { try open().readings(for: role) }

    struct Packet: Decodable {
        let format: String
        let observations: [PlanetReading]
    }

    func importProgress(from url: URL) throws -> [PlanetReading.Role] {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let packet = try JSONDecoder().decode(Packet.self, from: Data(contentsOf: url))
        guard ["petit-readings-v1", "petit-readings-v2", "petit-readings-v3", "petit-readings-v4"].contains(packet.format),
              !packet.observations.isEmpty else { throw CocoaError(.fileReadUnsupportedScheme) }
        let store = try open()
        try store.remember(packet.observations)
        return try store.roles()
    }
}
