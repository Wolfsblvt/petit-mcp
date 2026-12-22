import Foundation

extension PlanetReading {
    /// Export the saved, normalized readings for one planet using the collector's progress format.
    public static func exportProgress(for role: Role, in readings: [PlanetReading]) throws -> Data {
        let observations = readings.filter { $0.role == role }.map { $0.exportedObservation }
        guard !observations.isEmpty else { throw PlanetHistory.ImportError.noPlanetReadings }
        let packet: [String: Any] = ["format": "petit-readings-v1", "observations": observations, "markets": [:]]
        return try JSONSerialization.data(withJSONObject: packet, options: [.sortedKeys])
    }

    private var exportedObservation: [String: Any] {
        var sections: [String: [String: Any]] = [:]
        var categories: [String: [String: Any]] = [:]
        for (key, count) in counters {
            let prefix = "omnidex.categories."
            if key.hasPrefix(prefix), let dot = key.lastIndex(of: ".") {
                let category = String(key[..<dot].dropFirst(prefix.count))
                categories[category, default: ["type": category]][String(key[key.index(after: dot)...])] = count
            } else if let dot = key.firstIndex(of: ".") {
                sections[String(key[..<dot]), default: [:]][String(key[key.index(after: dot)...])] = count
            }
        }
        if hasCategoryList {
            sections["omnidex", default: [:]]["categories"] = categories.sorted { $0.key < $1.key }.map(\.value)
        }
        if let planetName { sections["profile", default: [:]]["planet"] = planetName }
        if let galaxyName { sections["profile", default: [:]]["galaxy"] = galaxyName }
        if let recordCardOmnidexProgress {
            sections["record_card", default: [:]]["omnidex_progress"] = recordCardOmnidexProgress
        }
        if !activity.isEmpty {
            var profile: [String: Any] = [:]
            profile["registered_at"] = activity.registeredAt.map(Self.exportTimestamp)
            profile["last_login_at"] = activity.lastLoginAt.map(Self.exportTimestamp)
            profile["online_at_observation"] = activity.onlineAtObservation
            sections["profile", default: [:]]["activity"] = profile
        }
        if let roster {
            let entries = roster.names.map { name -> [String: Any] in
                var row: [String: Any] = ["npc_name": name]
                row["favor_level"] = roster.favorLevel(for: name)
                return row
            }
            sections["neighbors"] = ["entries": entries,
                                     "returned_count": roster.names.count + roster.unnamedCount]
        }
        return ["role": ["uid": role.uid, "server": role.server], "source": source,
                "observed_at": Self.exportTimestamp(observedAt), "facts": sections]
    }

    /// Keep a recorded instant's fractional seconds when writing portable timestamps.
    public static func exportTimestamp(_ date: Date) -> String {
        let whole = Date(timeIntervalSinceReferenceDate: floor(date.timeIntervalSinceReferenceDate))
        let fraction = date.timeIntervalSince(whole)
        guard fraction != 0 else { return whole.ISO8601Format() }
        // Keep original microsecond observations intact in both Python and Apple readers.
        let micros = Int((fraction * 1_000_000).rounded())
        let digits = whole.addingTimeInterval(Double(micros) / 1_000_000) == date
            ? String(format: "%06d", micros) : String(format: "%09d", Int((fraction * 1_000_000_000).rounded()))
        return String(whole.ISO8601Format().dropLast()) + "." + digits + "Z"
    }
}
