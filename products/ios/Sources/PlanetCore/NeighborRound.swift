import Foundation

/// A report the player made in a particular planet journal.
public struct ReportedVisit: Codable, Equatable, Sendable {
    public let name: String
    public let reportedAt: Date

    static func nameKey(_ name: String) -> String {
        name.folding(options: .caseInsensitive, locale: nil)
    }
}

/// Plans from the latest observed roster, even when a newer reading contains only counters.
public struct NeighborRound: Sendable {
    public struct Stop: Identifiable, Sendable {
        public let name: String
        public let lastReport: Date?
        public let visitedToday: Bool
        public var id: String { name }
    }

    public let card: PlanetReading
    public let stops: [Stop]
    public var next: Stop? { stops.first { !$0.visitedToday } }
    public var advice: String {
        guard let next else {
            return stops.isEmpty ? "This roster had no displayed Neighbor names." :
                "You’ve recorded a visit today for every named Neighbor on this card."
        }
        let reason = next.lastReport.map { "Your last recorded visit was \($0.ISO8601Format())." }
            ?? "Your journal has no visit recorded for them."
        return "Look for \(next.name) for a Neighbor visit. \(reason) Source: \(card.source), \(card.observedAt.ISO8601Format())."
    }

    public init?(card: PlanetReading?, reports: [ReportedVisit], now: Date = .now, calendar: Calendar = .current) {
        guard let card, let roster = card.roster else { return nil }
        self.card = card
        stops = Self.orderedStops(roster, reports: reports, now: now, calendar: calendar)
    }

    static func orderedStops(_ roster: ResidentRoster, reports: [ReportedVisit], now: Date, calendar: Calendar) -> [Stop] {
        var latest: [String: Date] = [:]
        for report in reports {
            let key = ReportedVisit.nameKey(report.name)
            latest[key] = max(latest[key] ?? report.reportedAt, report.reportedAt)
        }
        return roster.names.map { name in
            let date = latest[ReportedVisit.nameKey(name)]
            return Stop(name: name, lastReport: date, visitedToday: date.map { calendar.isDate($0, inSameDayAs: now) } ?? false)
        }.sorted { lhs, rhs in
            if lhs.visitedToday != rhs.visitedToday { return !lhs.visitedToday }
            if lhs.lastReport != rhs.lastReport { return (lhs.lastReport ?? .distantPast) < (rhs.lastReport ?? .distantPast) }
            return lhs.name.caseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }
}
