import Foundation

public enum CollectionFocus: String, Codable, CaseIterable, Sendable {
    case nearestFinish = "nearest_finish"
    case leastComplete = "least_complete"

    public var title: String {
        switch self {
        case .nearestFinish: "Closest to finishing"
        case .leastComplete: "Least explored"
        }
    }

    public var playerTitle: String {
        switch self {
        case .nearestFinish: AdviceLanguage.player.core("Closest to finishing")
        case .leastComplete: AdviceLanguage.player.core("Least explored")
        }
    }
}

/// All categories come from one dated observation of the selected planet.
public struct OmnidexProgress: Sendable {
    public static let emptyListNotice = "This reading returned an empty category list. Check the Omnidex in game before choosing a collection."

    public struct Category: Identifiable, Sendable {
        public let id: String
        public let collected: Int?
        public let total: Int?
        public var remaining: Int? {
            guard let collected, let total, total > 0, (0...total).contains(collected) else { return nil }
            return total - collected
        }
        public var counts: String {
            "\(collected.map(String.init) ?? "Unknown") of \(total.map(String.init) ?? "unknown")"
        }
    }

    public let source: String
    public let observedAt: Date
    public let categories: [Category]

    public init?(for role: PlanetReading.Role, in readings: [PlanetReading]) {
        let prefix = "omnidex.categories."
        let relevant = readings.filter { $0.role == role && $0.hasCategoryList }
        guard let reading = relevant.sorted(by: {
            $0.observedAt == $1.observedAt ? $0.source < $1.source : $0.observedAt > $1.observedAt
        }).first else { return nil }
        source = reading.source
        observedAt = reading.observedAt
        let names = Set(reading.counters.keys.compactMap { key -> String? in
            guard key.hasPrefix(prefix), let suffix = key.lastIndex(of: "."),
                  ["collected", "total"].contains(String(key[key.index(after: suffix)...])) else { return nil }
            let name = key[..<suffix].dropFirst(prefix.count)
            return name.isEmpty ? nil : String(name)
        })
        categories = names.sorted().map { name in
            let key = prefix + name + "."
            return Category(id: name, collected: reading.counters[key + "collected"], total: reading.counters[key + "total"])
        }
    }

    /// Only offer a different approach when it would change where the player goes.
    public func alternative(to focus: CollectionFocus) -> (focus: CollectionFocus, visit: CollectionVisit)? {
        let other: CollectionFocus = focus == .nearestFinish ? .leastComplete : .nearestFinish
        guard let current = unfinished(focus).first, let next = unfinished(other).first,
              current.category != next.category else { return nil }
        return (other, next)
    }

    public func unfinished(_ focus: CollectionFocus) -> [CollectionVisit] {
        categories.compactMap { row -> CollectionVisit? in
            guard let remaining = row.remaining, remaining > 0, let have = row.collected, let total = row.total else { return nil }
            return CollectionVisit(category: row.id, collected: have, total: total, source: source, observedAt: observedAt)
        }.sorted { a, b in
            if focus == .leastComplete {
                let first = Double(a.collected) / Double(a.total), second = Double(b.collected) / Double(b.total)
                if first != second { return first < second }
            }
            if a.remaining != b.remaining { return a.remaining < b.remaining }
            return a.category < b.category
        }
    }
}
