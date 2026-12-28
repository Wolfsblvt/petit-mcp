import Foundation

/// The Chef Level a dish answer compares recipes with, and where it came from.
///
/// A level the player gives in the question wins and filters the menu. Otherwise the latest saved cooking report
/// supplies one, and the answer names that report and its date. A saved level only marks each dish, because the
/// player may have levelled up since and may be asking about higher dishes on purpose.
public struct ChefLevelEvidence: Sendable {
    public enum Source: Sendable {
        case stated
        case savedReport(ids: [String], at: Date)
        case conflicting(ids: [String], at: Date)
    }

    public let level: Int?
    public let source: Source

    static func from(stated: Int?, reports: [CookingReport], at now: Date) -> Self? {
        if let stated { return Self(level: stated, source: .stated) }
        let found = CookingReadings(reports, at: now).fact(false) { $0.chefLevel }
        guard let fact = found else { return nil }
        guard let saved = fact.value else { return Self(level: nil, source: .conflicting(ids: fact.IDs, at: fact.date)) }
        return Self(level: saved, source: .savedReport(ids: fact.IDs, at: fact.date))
    }

    public var line: String {
        let shown = level.map(String.init) ?? "unknown"
        switch source {
        case .stated:
            return "Chef Level \(shown) · the level you gave."
        case .savedReport(let ids, let date):
            return "Chef Level \(shown) · from your saved cooking report [\(ids.joined(separator: ", "))] · "
                + PlanetReading.exportTimestamp(date) + ". You may have levelled up since. Give a newer level to filter by it."
        case .conflicting(let ids, let date):
            return "Saved cooking reports from the same moment [\(ids.joined(separator: ", "))] · "
                + PlanetReading.exportTimestamp(date) + " give different Chef Levels. Check the level in game."
        }
    }

    /// A saved level marks each listed dish. A level the player gave already filtered the list.
    public func mark(required: Int?) -> String? {
        guard case .savedReport = source else { return nil }
        return check(required: required)
    }

    /// How a dish's listed level compares with this one. Nothing to say when either is unknown.
    public func check(required: Int?) -> String? {
        guard let required, let level else { return nil }
        let basis: String
        if case .stated = source { basis = "the level you gave" } else { basis = "your saved Chef Level" }
        if level >= required { return "Chef Level \(required) reached at \(basis) \(level)" }
        let gap = required - level
        return "\(gap) \(gap == 1 ? "level" : "levels") above \(basis) \(level)"
    }
}

extension PlayGoals {
    /// The level to compare dishes with: the one in the question, else the latest saved cooking report's.
    public func chefLevelEvidence(stated: Int?, at now: Date = .now) -> ChefLevelEvidence? {
        ChefLevelEvidence.from(stated: stated, reports: cookingReports, at: now)
    }
}
