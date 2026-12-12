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
    public static func next(for role: PlanetReading.Role, in readings: [PlanetReading], focus: CollectionFocus = .nearestFinish) -> CollectionVisit? {
        OmnidexProgress(for: role, in: readings)?.unfinished(focus).first
    }
}
