import Foundation

/// A next activity supported by the closest unfinished Omnidex category in one reading.
public struct CollectionVisit: Sendable {
    public let category: String
    public let collected: Int
    public let total: Int
    public let source: String
    public let observedAt: Date
    public var remaining: Int { total - collected }

    /// Common collection labels are descriptive. Unknown source category IDs keep their spelling.
    public static func playerCategory(_ id: String) -> String { playerCategory(id, copy: .player) }

    public static func playerCategory(_ id: String, copy language: AdviceLanguage) -> String {
        switch id.lowercased() {
        case "fish": return language.core("Fish")
        case "insects", "bugs": return language.core("Insects")
        case "shore-dwellers": return language.core("Shore-Dwellers")
        case "crops": return language.core("Crops")
        case "flowers": return language.core("Flowers")
        case "dishes": return language.core("Dishes")
        case "furniture": return language.core("Furniture")
        case "clothing": return language.core("Clothing")
        case "creatures": return language.core("Creatures")
        case "plants": return language.core("Plants")
        case "miscellaneous": return language.core("Miscellaneous")
        default:
            return language.usesLocalizedProse ? language.core("%@ (game name unconfirmed)", id.capitalized) : id.capitalized
        }
    }

    /// Use the newest category list for this planet, even when it is empty.
    public static func next(for role: PlanetReading.Role, in readings: [PlanetReading], focus: CollectionFocus = .nearestFinish) -> CollectionVisit? {
        OmnidexProgress(for: role, in: readings)?.unfinished(focus).first
    }
}
