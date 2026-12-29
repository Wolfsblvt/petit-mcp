import Foundation

/// A confirmed Bond reading belonging to the surrounding planet plan.
public struct NeighborBondReport: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let neighbor: String
    public let bondLevel: Int
    public let source: SnowfallReport.Source
    public let observedAt: String

    public init(id: UUID = UUID(), neighbor: String, bondLevel: Int, source: SnowfallReport.Source, observedAt: String) {
        self.id = id
        self.neighbor = neighbor.trimmingCharacters(in: .whitespacesAndNewlines)
        self.bondLevel = bondLevel
        self.source = source
        self.observedAt = observedAt
    }

    public var instant: Date? { PlanetReading.instant(observedAt) }
    public var valid: Bool {
        !neighbor.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            neighbor.unicodeScalars.count <= 300 && bondLevel >= 0 && instant != nil
    }

    enum CodingKeys: String, CodingKey, CaseIterable {
        case id = "report_id", neighbor, bondLevel = "bond_level", source, observedAt = "observed_at"
    }

    public static var fields: Set<String> { Set(CodingKeys.allCases.map(\.rawValue)) }
}

public enum NeighborBondError: LocalizedError {
    case invalidReport, changedReport

    public var errorDescription: String? {
        switch self {
        case .invalidReport: "Choose a planet and enter the Neighbor, Bond level and observation time."
        case .changedReport: "The saved reading has changed. Open it again before correcting or forgetting it."
        }
    }
}

/// Result of comparing player observations for one Neighbor.
public struct NeighborBondReading: Sendable {
    public let level: Int?
    public let observedAt: Date?
    public let source: String

    public var report: String { report(copy: .tool) }

    public func report(copy: AdviceLanguage) -> String {
        let source = if !copy.isTool, self.source.hasPrefix("Snowfall · ") {
            copy.core("Snowfall · %@", copy.core(String(self.source.dropFirst("Snowfall · ".count))))
        } else { copy.core(self.source) }
        guard let level else { return source }
        guard let observedAt else { return copy.core("Bond %@ · %@ · Observation time unknown", level, source) }
        let days = max(0, Int(Date.now.timeIntervalSince(observedAt) / 86_400))
        let age = days == 0 ? copy.core("Less than a day old")
            : copy.coreCount("%1$lld days old", days, one: "%1$lld day old")
        return copy.core("Bond %@ · %@ · %@ · %@", level, source, copy.stamp(observedAt), age)
    }
}

extension PlayGoals {
    public func bondReading(for names: Set<String>, now: Date = .now) -> NeighborBondReading? {
        bondReading(for: names, supplied: [], now: now)
    }

    func bondReading(for names: Set<String>, supplied: [MoveInProgress], now: Date) -> NeighborBondReading? {
        let keys = Set(names.map(RecipeGuide.catalogueNameKey))
        func matches(_ name: String) -> Bool { keys.contains(RecipeGuide.catalogueNameKey(name)) }
        var readings = bondReports.compactMap { report -> NeighborBondReading? in
            guard matches(report.neighbor), let at = report.instant, at <= now else { return nil }
            return NeighborBondReading(level: report.bondLevel, observedAt: at, source: report.source.title)
        }
        readings += snowfallReports.compactMap { report in
            guard matches(report.neighbor), let level = report.bondLevel, report.instant.map({ $0 <= now }) != false else { return nil }
            return NeighborBondReading(level: level, observedAt: report.instant, source: "Snowfall · " + report.source.title)
        }
        readings += (moveInReports ?? []).filter { $0.observedAt <= now && matches($0.neighbor) && $0.bond != nil }.map {
            NeighborBondReading(level: $0.bond, observedAt: $0.observedAt, source: "Saved move-in report")
        }
        readings += supplied.filter { matches($0.neighbor) && $0.bond != nil }.map {
            NeighborBondReading(level: $0.bond, observedAt: $0.observedAt, source: "Player report for this answer")
        }
        let latest = readings.compactMap(\.observedAt).max()
        let current = readings.filter { $0.observedAt == latest }
        if Set(current.compactMap(\.level)).count > 1 {
            return NeighborBondReading(level: nil, observedAt: latest, source: "Conflicting Bond reports. Check Bond in game.")
        }
        return current.first
    }
}
