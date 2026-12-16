import Foundation

/// Resolve relative requests at the time of the search, even if the chat was opened yesterday.
enum JournalPeriod: String, CaseIterable {
    case today, yesterday
    case thisWeek = "this_week", lastWeek = "last_week"
    case thisMonth = "this_month", lastMonth = "last_month"
    case lastWeekend = "last_weekend"

    func interval(at now: Date, calendar: Calendar) -> DateInterval? {
        func span(_ unit: Calendar.Component, previous: Bool) -> DateInterval? {
            guard let current = calendar.dateInterval(of: unit, for: now) else { return nil }
            return previous ? calendar.dateInterval(of: unit, for: current.start.addingTimeInterval(-1)) : current
        }
        switch self {
        case .today, .yesterday: return span(.day, previous: self == .yesterday)
        case .thisWeek, .lastWeek: return span(.weekOfYear, previous: self == .lastWeek)
        case .thisMonth, .lastMonth: return span(.month, previous: self == .lastMonth)
        case .lastWeekend:
            // Skip a weekend still in progress. Weekend days depend on the player's region.
            let anchor = calendar.dateIntervalOfWeekend(containing: now)?.start.addingTimeInterval(-1) ?? now
            return calendar.nextWeekend(startingAfter: anchor, direction: .backward)
        }
    }
}
