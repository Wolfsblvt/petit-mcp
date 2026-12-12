import Foundation

/// A next activity supported by the closest unfinished Omnidex category in one reading.
public struct CollectionVisit: Sendable {
    public let category: String
    public let collected: Int
    public let total: Int
    public let source: String
    public let observedAt: Date
    public var remaining: Int { total - collected }

    /// Use the newest role-scoped reading with category counters. Keep all comparisons on that reading.
    public static func next(for role: PlanetReading.Role, in readings: [PlanetReading]) -> CollectionVisit? {
        let prefix = "omnidex.categories."
        let eligible = readings.filter { $0.role == role && $0.counters.keys.contains { $0.hasPrefix(prefix) } }
        guard let reading = eligible.sorted(by: {
            $0.observedAt == $1.observedAt ? $0.source < $1.source : $0.observedAt > $1.observedAt
        }).first else { return nil }
        let choices = reading.counters.compactMap { key, have -> CollectionVisit? in
            let suffix = ".collected"
            guard key.hasPrefix(prefix), key.hasSuffix(suffix) else { return nil }
            let base = key.dropLast(suffix.count)
            let category = String(base.dropFirst(prefix.count))
            guard !category.isEmpty, let total = reading.counters[String(base) + ".total"], have >= 0, have < total else { return nil }
            return CollectionVisit(category: category, collected: have, total: total, source: reading.source, observedAt: reading.observedAt)
        }
        return choices.min {
            if $0.remaining != $1.remaining { return $0.remaining < $1.remaining }
            return $0.category < $1.category
        }
    }
}
