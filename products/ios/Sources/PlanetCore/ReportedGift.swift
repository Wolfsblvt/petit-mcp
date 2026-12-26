import Foundation

/// A gift the player says they gave, independent of chat visits and open gift goals.
public struct ReportedGift: Codable, Equatable, Sendable {
    public enum Source: String, Codable, Sendable {
        case playerReport = "player_report"
        case screenshot
    }

    public enum Timing: Codable, Hashable, Sendable {
        case instant(Date)
        case day(date: String, timeZone: String)

        public var description: String {
            switch self {
            case .instant(let date): date.ISO8601Format()
            case .day(let date, let timeZone): "\(date) (\(timeZone), time unknown)"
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

    public let name, gift, note: String
    public let timing: Timing
    public let source: Source

    public init(name: String, gift: String, timing: Timing, source: Source = .playerReport, note: String = "") {
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.gift = gift.trimmingCharacters(in: .whitespacesAndNewlines)
        self.timing = timing
        self.source = source
        self.note = note
    }

    var valid: Bool {
        func label(_ value: String) -> Bool {
            !value.isEmpty && value.count <= 300 && value == value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return label(name) && label(gift) && note.count <= 1_500 && timing.earliest?.timeIntervalSinceReferenceDate.isFinite == true
    }

    public var report: String {
        let provenance = source == .screenshot ? "gift history screenshot" : "player report"
        return "\(name) · \(gift) · \(timing.description) · \(provenance)" + (note.isEmpty ? "" : " · \(note)")
    }

    struct Key: Hashable { let name: String; let timing: Timing }
    var key: Key { Key(name: ReportedVisit.nameKey(name), timing: timing) }

    public func matches(items labels: [String]) -> Bool {
        let key = ReportedVisit.nameKey(gift)
        return labels.contains { ReportedVisit.nameKey($0) == key }
    }
}

extension PlayGoals {
    /// Keep all possibilities when a day-only report and another report overlap.
    public func possibleLastGifts(for name: String) -> [ReportedGift] {
        let reports = giftReports.filter { $0.key.name == ReportedVisit.nameKey(name) }
        guard let latestStart = reports.compactMap({ $0.timing.earliest }).max() else { return [] }
        return reports.filter { $0.timing.mayBeAtOrAfter(latestStart) }
    }

    public func giftTiming(for name: String, since cutoff: Date) -> GiftRoundTiming {
        let reports = giftReports.filter { $0.key.name == ReportedVisit.nameKey(name) }
        if reports.contains(where: { $0.timing.earliest.map { $0 >= cutoff } == true }) { return .recorded }
        return reports.contains { $0.timing.mayBeAtOrAfter(cutoff) } ? .checkGift : .unreported
    }
}

public enum GiftRoundTiming: Equatable, Sendable { case recorded, checkGift, unreported }
