import Foundation

/// A public calendar entry. Its published time and the player's notification time are separate.
public struct ReminderOccasion: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable {
        case event, launchReward, season, birthday
    }

    public struct Key: Codable, Hashable, Sendable {
        public let kind: Kind
        public let sourceID: String
    }

    public let key: Key
    public let title: String
    public let published: String

    public init?(kind: Kind, sourceID: String, title: String, published: String) {
        guard !sourceID.isEmpty, !title.isEmpty,
              Self.day(String(published.prefix(10)), in: Self.calendar(in: .gmt)) != nil else { return nil }
        if published.count != 10 {
            let serverWallTime = kind == .season &&
                published.range(of: #"^\d{4}-\d{2}-\d{2}T(?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d$"#, options: .regularExpression) != nil
            guard serverWallTime || ISO8601DateFormatter().date(from: published) != nil else { return nil }
        }
        key = Key(kind: kind, sourceID: sourceID)
        self.title = title
        self.published = published
    }

    public var publishedDay: String { String(published.prefix(10)) }

    public var publishedLabel: String {
        switch key.kind {
        case .season: return published.replacingOccurrences(of: "T", with: " ") + " (game server)"
        case .birthday: return published
        case .event, .launchReward: return published.replacingOccurrences(of: "T", with: " ")
        }
    }

    public var subject: String {
        switch key.kind {
        case .birthday: return title + "’s birthday"
        case .season: return title + " season"
        case .event, .launchReward: return title
        }
    }

    public var sourceTimingLabel: String {
        (key.kind == .birthday ? "Published birthday · " : "Published end · ") + publishedLabel
    }

    public func dateChanged(from saved: ReminderOccasion) -> Bool {
        guard key == saved.key else { return false }
        if key.kind == .birthday {
            return publishedDay.suffix(5) != saved.publishedDay.suffix(5)
        }
        return published != saved.published
    }

    /// Prefer an exact name, then return every partial match for disambiguation.
    public static func matching(_ query: String, in occasions: [Self]) -> [Self] {
        let key = RecipeGuide.catalogueNameKey(query)
        guard !key.isEmpty else { return [] }
        let names: (Self) -> [String] = { occasion in
            [occasion.title, occasion.subject,
             occasion.title + " on " + occasion.publishedDay,
             occasion.subject + " on " + occasion.publishedDay].map(RecipeGuide.catalogueNameKey)
        }
        let exact = occasions.filter { names($0).contains(key) }
        return exact.isEmpty ? occasions.filter { names($0).contains(where: { $0.contains(key) }) } : exact
    }

    /// Count back by local calendar days. An offset-free server clock never becomes a local cutoff.
    public func notificationTime(daysBefore: Int, hour: Int, minute: Int, now: Date = .now,
                                 timeZone: TimeZone = .current) -> Date? {
        guard daysBefore >= 0, (0..<24).contains(hour), (0..<60).contains(minute) else { return nil }
        let calendar = Self.calendar(in: timeZone)
        let deadline = ISO8601DateFormatter().date(from: published)
        let anchor = deadline.map { calendar.startOfDay(for: $0) } ?? Self.day(publishedDay, in: calendar)
        guard let anchor,
              let daysLeft = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: anchor).day,
              daysBefore <= daysLeft,
              let leadDay = calendar.date(byAdding: .day, value: -daysBefore, to: anchor),
              let time = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: leadDay,
                                       matchingPolicy: .strict, repeatedTimePolicy: .first),
              calendar.isDate(time, inSameDayAs: leadDay),
              time > now, deadline.map({ time < $0 }) ?? true else { return nil }
        return time
    }

    static func isCalendarDay(_ text: String) -> Bool {
        day(text, in: calendar(in: .gmt)) != nil
    }

    /// Convert an explicit local day to the same offset used by the existing reminder receipt.
    /// Reject skipped and repeated local clock times before any notification can be scheduled.
    public func reminderOffset(on requestedDay: ReminderRequest.Day, hour: Int, minute: Int,
                               now: Date = .now, timeZone: TimeZone = .current) -> Int? {
        guard (0..<24).contains(hour), (0..<60).contains(minute) else { return nil }
        let calendar = Self.calendar(in: timeZone)
        let localDay: Date?
        switch requestedDay {
        case .relative(let days):
            localDay = calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: now))
        case .date(let date):
            localDay = Self.day(date, in: calendar)
        }
        let deadline = ISO8601DateFormatter().date(from: published)
        let anchor = deadline.map { calendar.startOfDay(for: $0) } ?? Self.day(publishedDay, in: calendar)
        guard let localDay, let anchor,
              let offset = calendar.dateComponents([.day], from: localDay, to: anchor).day,
              let time = notificationTime(daysBefore: offset, hour: hour, minute: minute, now: now, timeZone: timeZone),
              calendar.isDate(time, inSameDayAs: localDay),
              let later = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: localDay,
                                        matchingPolicy: .strict, repeatedTimePolicy: .last),
              time == later else { return nil }
        return offset
    }

    public static func dayText(_ date: Date, timeZone: TimeZone = .current) -> String {
        let calendar = calendar(in: timeZone)
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    static func calendar(in timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    private static func day(_ text: String, in calendar: Calendar) -> Date? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3,
              let date = calendar.date(from: .init(year: parts[0], month: parts[1], day: parts[2])),
              dayText(date, timeZone: calendar.timeZone) == text else { return nil }
        return date
    }

    static func birthdayDay(month: Int, day: Int, from date: Date, occurrenceYear: Int?) -> String? {
        let calendar = calendar(in: .current)
        let first = occurrenceYear ?? calendar.component(.year, from: date)
        // The next leap day can be eight years away across a non-leap century.
        for year in first...(occurrenceYear == nil ? first + 8 : first) {
            let parts = DateComponents(year: year, month: month, day: day)
            guard parts.isValidDate(in: calendar), let candidate = calendar.date(from: parts) else { continue }
            if occurrenceYear != nil || candidate >= calendar.startOfDay(for: date) { return dayText(candidate) }
        }
        return nil
    }
}
