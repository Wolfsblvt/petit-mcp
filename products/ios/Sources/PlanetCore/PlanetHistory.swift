import CoreData
import Foundation

/// Offline progress readings for one local account. Open one history per account in the app.
public final class PlanetHistory {
    public let accountID: UUID
    private let context: NSManagedObjectContext

    /// The account ID is the stable local identity of a connection, independent of its sign-in session.
    public init(accountID: UUID, directory: URL = URL.applicationSupportDirectory) throws {
        self.accountID = accountID
        let folder = directory.appendingPathComponent("PlanetHistory", isDirectory: true)
            .appendingPathComponent(accountID.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: Self.model())
        var options: [AnyHashable: Any] = [:]
        #if os(iOS)
        options[NSPersistentStoreFileProtectionKey] = FileProtectionType.completeUntilFirstUserAuthentication
        #endif
        try coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil,
                                           at: folder.appendingPathComponent("readings.sqlite"), options: options)
        context = NSManagedObjectContext(concurrencyType: .privateQueueConcurrencyType)
        context.performAndWait { context.persistentStoreCoordinator = coordinator }
    }

    /// Save a reading or extend a partial reading from the same source, role and instant.
    /// If a repeated source field changed, keep its latest supplied value.
    public func remember(_ reading: PlanetReading) throws {
        try remember([reading])
    }

    public enum ImportError: Error { case unsupportedFormat, noPlanetReadings }

    /// Return the planets in this file, including unchanged readings, only after the whole import succeeds.
    @discardableResult
    public func importProgress(_ data: Data) throws -> Set<PlanetReading.Role> {
        let readings = try Self.readProgress(data)
        try remember(readings)
        return Set(readings.map(\.role))
    }

    /// Validate the complete packet for a read-only import preview.
    public static func readProgress(_ data: Data) throws -> [PlanetReading] {
        struct Packet: Decodable {
            let format: String
            let observations: [PlanetReading]
        }
        let packet = try JSONDecoder().decode(Packet.self, from: data)
        guard ["petit-readings-v1", "petit-readings-v2", "petit-readings-v3", "petit-readings-v4"].contains(packet.format)
        else { throw ImportError.unsupportedFormat }
        guard !packet.observations.isEmpty else { throw ImportError.noPlanetReadings }
        return packet.observations
    }

    /// Identity of a saved observation that an import can merge into.
    public struct Observation: Hashable, Sendable {
        public let role: PlanetReading.Role
        public let source: String
        public let observedAt: Date
    }

    /// Match the same planet, source and time as the write path, without loading saved reading payloads.
    public func matchingObservations(_ readings: [PlanetReading]) throws -> [Observation] {
        let groups = Dictionary(grouping: readings, by: \.role)
        return try context.performAndWait {
            var matches: Set<Observation> = []
            for (role, readings) in groups {
                let incoming = Set(readings.map { Observation(role: role, source: $0.source, observedAt: $0.observedAt) })
                let request = NSFetchRequest<NSDictionary>(entityName: "Reading")
                request.predicate = NSPredicate(format: "uid == %@ AND server == %@", role.uid, role.server)
                request.resultType = .dictionaryResultType
                request.propertiesToFetch = ["source", "observedAt"]
                for row in try context.fetch(request) {
                    guard let source = row["source"] as? String, let observedAt = row["observedAt"] as? Date else { continue }
                    let observation = Observation(role: role, source: source, observedAt: observedAt)
                    if incoming.contains(observation) { matches.insert(observation) }
                }
            }
            return matches.sorted {
                ($0.role.server, $0.role.uid, $0.observedAt, $0.source) < ($1.role.server, $1.role.uid, $1.observedAt, $1.source)
            }
        }
    }

    /// Save a group from one source visit or import together. A failed save commits none of it.
    public func remember(_ readings: [PlanetReading]) throws {
        try context.performAndWait {
            do {
                for reading in readings { try merge(reading) }
                if context.hasChanges { try context.save() }
            } catch {
                context.rollback()
                throw error
            }
        }
    }

    private func merge(_ reading: PlanetReading) throws {
        let request = NSFetchRequest<NSManagedObject>(entityName: "Reading")
        request.predicate = NSPredicate(format: "uid == %@ AND server == %@ AND source == %@ AND observedAt == %@",
                                        reading.role.uid, reading.role.server, reading.source, reading.observedAt as NSDate)
        request.fetchLimit = 1
        let existing = try context.fetch(request).first
        let previous = try existing.map(Self.reading)
        var counters = (previous?.counters ?? [:]).merging(reading.counters) { _, latest in latest }
        // A profile-only update at the same instant leaves the last category report intact.
        let emptyList = reading.hasCategoryList ? reading.emptyCategoryList : (previous?.emptyCategoryList ?? false)
        if emptyList { counters = counters.filter { !$0.key.hasPrefix("omnidex.categories.") } }
        let roster = reading.roster ?? previous?.roster
        let planetName = reading.planetName ?? previous?.planetName
        let galaxyName = reading.galaxyName ?? previous?.galaxyName
        let recordCardOmnidexProgress = reading.recordCardOmnidexProgress ?? previous?.recordCardOmnidexProgress
        let activity = PlanetReading.Activity(
            registeredAt: reading.activity.registeredAt ?? previous?.activity.registeredAt,
            lastLoginAt: reading.activity.lastLoginAt ?? previous?.activity.lastLoginAt,
            onlineAtObservation: reading.activity.onlineAtObservation ?? previous?.activity.onlineAtObservation)
        if let previous, previous.counters == counters, previous.emptyCategoryList == emptyList,
           previous.planetName == planetName, previous.galaxyName == galaxyName,
           previous.recordCardOmnidexProgress == recordCardOmnidexProgress,
           previous.roster == roster, previous.activity == activity { return }
        let row = existing ?? NSEntityDescription.insertNewObject(forEntityName: "Reading", into: context)
        row.setValue(reading.role.uid, forKey: "uid")
        row.setValue(reading.role.server, forKey: "server")
        row.setValue(reading.source, forKey: "source")
        row.setValue(reading.observedAt, forKey: "observedAt")
        let encoder = JSONEncoder()
        let data: Data
        if roster == nil && activity.isEmpty && !emptyList && planetName == nil && galaxyName == nil && recordCardOmnidexProgress == nil {
            data = try encoder.encode(counters)
        } else {
            data = try encoder.encode(StoredFacts(counters: counters, roster: roster, activity: activity.isEmpty ? nil : activity,
                                                  emptyCategoryList: emptyList ? true : nil,
                                                  planetName: planetName, galaxyName: galaxyName,
                                                  recordCardOmnidexProgress: recordCardOmnidexProgress))
        }
        row.setValue(data, forKey: "counters")
    }

    /// Discover planets with saved observations even when the network or sign-in is unavailable.
    public func roles() throws -> [PlanetReading.Role] {
        try context.performAndWait {
            let request = NSFetchRequest<NSDictionary>(entityName: "Reading")
            request.resultType = .dictionaryResultType
            request.propertiesToFetch = ["uid", "server"]
            request.returnsDistinctResults = true
            request.sortDescriptors = [NSSortDescriptor(key: "server", ascending: true), NSSortDescriptor(key: "uid", ascending: true)]
            return try context.fetch(request).map {
                guard let uid = $0["uid"] as? String, let server = $0["server"] as? String else { throw CocoaError(.coderReadCorrupt) }
                return PlanetReading.Role(uid: uid, server: server)
            }
        }
    }

    /// Browse the newest readings first. A limit of two supplies the current and previous observation.
    public func readings(for role: PlanetReading.Role, limit: Int? = nil) throws -> [PlanetReading] {
        if let limit, limit <= 0 { return [] }
        return try context.performAndWait {
            let request = Self.request(for: role)
            request.fetchLimit = limit ?? 0
            return try context.fetch(request).map(Self.reading)
        }
    }

    public enum RemovalError: Error { case changedReadings }

    /// Remove only the reviewed timeline in this journal, including any rosters on those readings.
    public func removeReadings(for role: PlanetReading.Role, matching reviewed: [PlanetReading]) throws {
        try context.performAndWait {
            let rows = try context.fetch(Self.request(for: role))
            guard try rows.map(Self.reading) == reviewed else { throw RemovalError.changedReadings }
            rows.forEach(context.delete)
            do { if context.hasChanges { try context.save() } }
            catch { context.rollback(); throw error }
        }
    }

    private static func request(for role: PlanetReading.Role) -> NSFetchRequest<NSManagedObject> {
        let request = NSFetchRequest<NSManagedObject>(entityName: "Reading")
        request.predicate = NSPredicate(format: "uid == %@ AND server == %@", role.uid, role.server)
        request.sortDescriptors = [NSSortDescriptor(key: "observedAt", ascending: false), NSSortDescriptor(key: "source", ascending: true)]
        return request
    }

    // Counter-only readings retain the original journal's flat dictionary representation.
    private struct StoredFacts: Codable {
        let counters: [String: Int]
        let roster: ResidentRoster?
        let activity: PlanetReading.Activity?
        let emptyCategoryList: Bool?
        let planetName: String?
        let galaxyName: String?
        let recordCardOmnidexProgress: String?
    }

    private static func reading(_ row: NSManagedObject) throws -> PlanetReading {
        guard let uid = row.value(forKey: "uid") as? String, let server = row.value(forKey: "server") as? String,
              let source = row.value(forKey: "source") as? String, let date = row.value(forKey: "observedAt") as? Date,
              let data = row.value(forKey: "counters") as? Data else { throw CocoaError(.coderReadCorrupt) }
        let decoder = JSONDecoder()
        let role = PlanetReading.Role(uid: uid, server: server)
        if let facts = try? decoder.decode(StoredFacts.self, from: data) {
            return PlanetReading(role: role, source: source, observedAt: date, counters: facts.counters,
                                 roster: facts.roster, activity: facts.activity ?? .init(),
                                 emptyCategoryList: facts.emptyCategoryList ?? false,
                                 planetName: facts.planetName, galaxyName: facts.galaxyName,
                                 recordCardOmnidexProgress: facts.recordCardOmnidexProgress)
        }
        return PlanetReading(role: role, source: source, observedAt: date, counters: try decoder.decode([String: Int].self, from: data))
    }

    private static func model() -> NSManagedObjectModel {
        let reading = NSEntityDescription()
        reading.name = "Reading"
        reading.managedObjectClassName = NSStringFromClass(NSManagedObject.self)
        let fields: [(String, NSAttributeType)] = [("uid", .stringAttributeType), ("server", .stringAttributeType),
            ("source", .stringAttributeType), ("observedAt", .dateAttributeType), ("counters", .binaryDataAttributeType)]
        reading.properties = fields.map { name, type in
            let attribute = NSAttributeDescription()
            attribute.name = name
            attribute.attributeType = type
            attribute.isOptional = false
            return attribute
        }
        reading.uniquenessConstraints = [["uid", "server", "source", "observedAt"]]
        let model = NSManagedObjectModel()
        model.entities = [reading]
        return model
    }
}
