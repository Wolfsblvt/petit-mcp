import Foundation

public enum NeighborReportSource: String, CaseIterable, Codable, Sendable {
    case playerReport = "player_report"
    case screenshot
}

/// A point in time or a local date whose exact time was not observed.
public enum NeighborReportTime: Codable, Hashable, Sendable {
    case instant(Date)
    case day(date: String, timeZone: String)

    /// Keep a calendar date with the zone in which the player reported it.
    public static func day(containing instant: Date, in zone: TimeZone) -> Self {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd"
        return .day(date: formatter.string(from: instant), timeZone: zone.identifier)
    }

    public var description: String { label(copy: .tool) }

    public func label(copy: AdviceLanguage) -> String {
        switch self {
        case .instant(let date): copy.stamp(date)
        case .day(let date, let timeZone): copy.core("%@ (%@, time unknown)", copy.publishedTime(date), timeZone)
        }
    }

    /// A local day can be shorter or longer than 24 hours, or skipped altogether.
    public var dayBounds: DateInterval? {
        guard case .day(let date, let identifier) = self, let zone = TimeZone(identifier: identifier),
              date.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil else { return nil }
        let parts = date.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, parts[0] > 0 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        // Noon avoids assuming that midnight exists on a clock-change day.
        guard let local = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)),
              calendar.component(.year, from: local) == parts[0],
              calendar.component(.month, from: local) == parts[1],
              calendar.component(.day, from: local) == parts[2] else { return nil }
        return calendar.dateInterval(of: .day, for: local)
    }

    public var earliest: Date? {
        switch self {
        case .instant(let date): date
        case .day: dayBounds?.start
        }
    }

    /// A report dated after the plan waits until its time or day begins.
    public func hasBegun(by now: Date) -> Bool { earliest.map { $0 <= now } ?? false }

    public func mayFollow(_ count: Date) -> Bool {
        switch self {
        case .instant(let date): date > count
        case .day: dayBounds.map { $0.end > count } ?? false
        }
    }

    func mayBeAtOrAfter(_ cutoff: Date) -> Bool {
        switch self {
        case .instant(let date): date >= cutoff
        case .day: dayBounds.map { $0.end > cutoff } ?? false
        }
    }
}
