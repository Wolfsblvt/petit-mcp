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
        let oldNames = Set(before.names.map(ReportedVisit.nameKey))
        let currentNames = Set(after.names.map(ReportedVisit.nameKey))
        newlyListed = after.names.filter { !oldNames.contains(ReportedVisit.nameKey($0)) }
        noLongerListed = before.names.filter { !currentNames.contains(ReportedVisit.nameKey($0)) }
        earlierUnnamed = before.unnamedCount
        latestUnnamed = after.unnamedCount
    }

    public var report: String { report(names: .init()) }

    public func report(names: GameNames, copy: AdviceLanguage = .tool) -> String {
        var lines = ["\(earlier.source) (\(copy.stamp(earlier.observedAt))) → \(latest.source) (\(copy.stamp(latest.observedAt)))"]
        if !newlyListed.isEmpty { lines.append(copy.core("Newly listed: %@", copy.names(newlyListed.map(names.neighbor(named:))))) }
        if !noLongerListed.isEmpty { lines.append(copy.core("No longer listed: %@", copy.names(noLongerListed.map(names.neighbor(named:))))) }
        if newlyListed.isEmpty && noLongerListed.isEmpty { lines.append(copy.core("The displayed names stayed the same.")) }
        if let before = earlier.roster, let after = latest.roster {
            for name in after.names {
                guard let old = before.favorLevel(for: name), let new = after.favorLevel(for: name),
                      old != new else { continue }
                lines.append(copy.core("%@ · Favor %@ → %@", names.neighbor(named: name), old, new))
            }
        }
        if earlierUnnamed > 0 || latestUnnamed > 0 {
            lines.append(copy.core("Unnamed entries: %@ earlier, %@ latest.", earlierUnnamed, latestUnnamed))
        }
        lines.append(copy.core("The cards show who was listed on those dates. Move-in and move-out dates are unknown."))
        return lines.joined(separator: "\n")
    }
}
