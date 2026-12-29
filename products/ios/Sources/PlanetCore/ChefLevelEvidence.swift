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

    public var line: String { line(copy: .tool) }

    /// Show which Chef Level was used and when it was reported.
    public func line(copy: AdviceLanguage) -> String {
        let shown = level.map(String.init) ?? copy.core("unknown")
        switch source {
        case .stated:
            return copy.core("Chef Level %@ · the level you gave.", shown)
        case .savedReport(let ids, let date):
            return copy.core("Chef Level %@ · from your saved cooking report [%@] · %@. You may have levelled up since. Give a newer level to filter by it.", shown, copy.names(ids), stamp(date, copy: copy))
        case .conflicting(let ids, let date):
            return copy.core("Saved cooking reports from the same moment [%@] · %@ give different Chef Levels. Check the level in game.", copy.names(ids), stamp(date, copy: copy))
        }
    }

    private func stamp(_ date: Date, copy: AdviceLanguage) -> String {
        copy.usesLocalizedProse ? copy.stamp(date) : PlanetReading.exportTimestamp(date)
    }

    /// A saved level marks each listed dish. A level the player gave already filtered the list.
    public func mark(required: Int?, copy: AdviceLanguage = .tool) -> String? {
        guard case .savedReport = source else { return nil }
        return check(required: required, copy: copy)
    }

    /// How a dish's listed level compares with this one. Nothing to say when either is unknown.
    public func check(required: Int?, copy: AdviceLanguage = .tool) -> String? {
        guard let required, let level else { return nil }
        let basis: String
        if case .stated = source { basis = copy.core("the level you gave") } else { basis = copy.core("your saved Chef Level") }
        if level >= required { return copy.core("Chef Level %@ reached at %@ %@", required, basis, level) }
        let gap = required - level
        return gap == 1 ? copy.core("1 level above %@ %@", basis, level) : copy.core("%@ levels above %@ %@", gap, basis, level)
    }
}

extension PlayGoals {
    /// The level to compare dishes with: the one in the question, else the latest saved cooking report's.
    public func chefLevelEvidence(stated: Int?, at now: Date = .now) -> ChefLevelEvidence? {
        ChefLevelEvidence.from(stated: stated, reports: cookingReports, at: now)
    }
}
