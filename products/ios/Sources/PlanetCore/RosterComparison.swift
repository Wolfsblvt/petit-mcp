import Foundation

/// Two distinct observations of the displayed resident list on one planet.
public struct RosterComparison: Sendable {
    public let earlier: PlanetReading
    public let latest: PlanetReading
    public let newlyListed: [String]
    public let noLongerListed: [String]
    public let earlierUnnamed: Int
    public let latestUnnamed: Int

    public init?(for role: PlanetReading.Role, in readings: [PlanetReading], since: Date? = nil) {
        let cards = readings.filter { $0.role == role && $0.roster != nil }.sorted {
            $0.observedAt == $1.observedAt ? $0.source < $1.source : $0.observedAt > $1.observedAt
        }
        guard let latest = cards.first, let after = latest.roster,
              since.map({ latest.observedAt > $0 }) ?? true else { return nil }
        let earlier = cards.first { card in
            card.observedAt < latest.observedAt && (since.map { card.observedAt <= $0 } ?? true)
        }
        guard let earlier, let before = earlier.roster else { return nil }
        self.earlier = earlier
        self.latest = latest
        let oldNames = Set(before.names.map { $0.lowercased() })
        let currentNames = Set(after.names.map { $0.lowercased() })
        newlyListed = after.names.filter { !oldNames.contains($0.lowercased()) }
        noLongerListed = before.names.filter { !currentNames.contains($0.lowercased()) }
        earlierUnnamed = before.unnamedCount
        latestUnnamed = after.unnamedCount
    }

    public var report: String {
        var lines = ["\(earlier.source) (\(earlier.observedAt.ISO8601Format())) → \(latest.source) (\(latest.observedAt.ISO8601Format()))"]
        if !newlyListed.isEmpty { lines.append("Newly listed: " + newlyListed.joined(separator: ", ")) }
        if !noLongerListed.isEmpty { lines.append("No longer listed: " + noLongerListed.joined(separator: ", ")) }
        if newlyListed.isEmpty && noLongerListed.isEmpty { lines.append("The displayed names stayed the same.") }
        if earlierUnnamed > 0 || latestUnnamed > 0 {
            lines.append("Unnamed entries: \(earlierUnnamed) earlier, \(latestUnnamed) latest.")
        }
        lines.append("The cards show who was listed on those dates. Move-in and move-out dates are unknown.")
        return lines.joined(separator: "\n")
    }
}
