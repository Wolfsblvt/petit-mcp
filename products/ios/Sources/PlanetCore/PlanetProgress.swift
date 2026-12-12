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
