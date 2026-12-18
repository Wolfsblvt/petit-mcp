import Foundation

/// Observed changes between two readings of the same role, ordered by counter name.
public struct PlanetProgress: Sendable {
    public struct Change: Equatable, Sendable {
        public let field: String
        public let before: Int
        public let after: Int
        public var delta: Int { after - before }
    }
    public enum ComparisonError: Error { case differentRole, reversedInterval }

    public let earlier: PlanetReading
    public let latest: PlanetReading
    public let comparable: [String]
    public let changes: [Change]
    public let onlyInEarlier: [String]
    public let onlyInLatest: [String]

    /// Show the original progress labels, without interpreting a missing label as zero.
    public var recordCardProgressComparison: String? {
        let before = earlier.recordCardOmnidexProgress
        let after = latest.recordCardOmnidexProgress
        guard before != nil || after != nil else { return nil }
        return "\(before ?? "Not reported") → \(after ?? "Not reported")"
    }

    /// Matching endpoints do not establish which activities happened in between.
    public var unchangedUnfinished: [CollectionVisit] {
        guard comparisonNote == nil, !latest.source.isEmpty,
              let progress = OmnidexProgress(for: latest.role, in: [latest]) else { return [] }
        return progress.unfinished(.leastComplete).filter { visit in
            let prefix = "omnidex.categories.\(visit.category)"
            return earlier.counters["\(prefix).collected"] == visit.collected
                && earlier.counters["\(prefix).total"] == visit.total
        }
    }

    /// Two observations can disagree without establishing a change over time.
    public var comparisonNote: String? {
        if earlier.observedAt == latest.observedAt {
            return "These readings share a timestamp. Differences don’t show which came first."
        }
        guard earlier.source != latest.source else { return nil }
        return "These sources may count differently. A lower number alone doesn’t mean you lost progress."
    }

    public init(earlier: PlanetReading, latest: PlanetReading) throws {
        guard earlier.role == latest.role else { throw ComparisonError.differentRole }
        guard earlier.observedAt <= latest.observedAt else { throw ComparisonError.reversedInterval }
        self.earlier = earlier
        self.latest = latest
        let before = Set(earlier.counters.keys)
        let after = Set(latest.counters.keys)
        comparable = before.intersection(after).sorted()
        changes = comparable.compactMap { key in
            guard let old = earlier.counters[key], let new = latest.counters[key], old != new else { return nil }
            return Change(field: key, before: old, after: new)
        }
        onlyInEarlier = before.subtracting(after).sorted()
        onlyInLatest = after.subtracting(before).sorted()
    }
}
