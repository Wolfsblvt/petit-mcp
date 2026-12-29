import Foundation

/// Explicit player requests. A guide answer or a model response cannot enter this path.
public enum ReminderRequest: Equatable, Sendable {
    public enum Day: Equatable, Sendable {
        case relative(Int)
        case date(String)
    }

    case schedule(target: String, kind: ReminderOccasion.Kind?, days: Int, hour: Int, minute: Int)
    case scheduleOn(target: String, day: Day, hour: Int, minute: Int, changing: Bool)
    case list
    case cancel(target: String)
    case cancelNamed(target: String)
    case help

    public init?(_ message: String, playerLanguage: String = "en") {
        let line = message.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased().replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".?! "))
        if let request = PlayerLanguageText.forLanguage(playerLanguage)?.reminders?.request(line) {
            self = request
            return
        }
        let request = Self.groups(#"^(?:please |(?:can|could|would) you )?(.+?)(?:,? please)?$"#, in: line)?.first ?? line
        if Self.groups(#"^(?:(?:list|show me|show)(?: my| all my| all| the)? (?:calendar )?reminders|what reminders (?:are set|do i have)|what are my reminders)$"#,
                       in: request) != nil {
            self = .list
            return
        }
        if let match = Self.groups(#"^(?:cancel|remove|delete) (?:(?:my|the) )?(?:(?:calendar )?reminder (?:for|about) (.+)|(.+?) (?:calendar )?reminder)$"#,
                                   in: request) {
            self = .cancel(target: match[0].isEmpty ? match[1] : match[0])
            return
        }
        let scheduling: String
        if let match = Self.groups(#"^(?:set (?:me )?(?:a |my )?reminder|remind me) (.+)$"#, in: request) {
            scheduling = match[0]
        } else {
            return nil
        }
        // "Remind me what I wrote" is an ordinary journal question.
        let hasTiming = scheduling.hasPrefix("on ") || scheduling.contains(" before ") ||
            scheduling.contains("birthday") || scheduling.hasSuffix(" ends")
        guard hasTiming else { return nil }

        guard let match = Self.groups(
            #"^(?:(.+?) days? before|on) (.+?)(?: at ([0-9]{1,2})(?::([0-9]{2}))?\s*(am|pm)?)?$"#, in: scheduling),
              let days = match[0].isEmpty ? 0 : Self.dayCount(match[0]),
              let clock = Self.clock(hour: match[2], minute: match[3], meridiem: match[4]) else {
            self = .help
            return
        }
        var target = match[1]
        var qualifier = ""
        if let dated = Self.groups(#"^(.+) on (\d{4}-\d{2}-\d{2})$"#, in: target) {
            target = dated[0]
            qualifier = " on " + dated[1]
        }
        if target.hasPrefix("the ") { target.removeFirst(4) }
        let kind: ReminderOccasion.Kind?
        if target.hasSuffix(" birthday") {
            target = String(target.dropLast(" birthday".count))
            if target.hasSuffix("'s") { target.removeLast(2) }
            kind = .birthday
        } else {
            if target.hasSuffix(" ends") { target.removeLast(" ends".count) }
            if target.hasSuffix(" season") || target == "season" {
                if target.hasSuffix(" season") { target.removeLast(" season".count) }
                kind = .season
            } else {
                kind = nil
            }
        }
        guard !target.isEmpty else { self = .help; return }
        self = .schedule(target: target + qualifier, kind: kind, days: days, hour: clock.hour, minute: clock.minute)
    }

    /// The name behind a leading article, for titles the calendar publishes without one.
    public static func withoutArticle(_ target: String, playerLanguage: String = PlayerLanguage.identifier) -> String? {
        guard let article = PlayerLanguageText.forLanguage(playerLanguage)?.reminders?.articles.first(where: { target.hasPrefix($0) }) else { return nil }
        return String(target.dropFirst(article.count))
    }

    /// The published day can disambiguate titles shared by multiple events.
    public static func datedNames(_ name: String, day: String, playerLanguage: String = PlayerLanguage.identifier) -> [String] {
        let templates = PlayerLanguageText.forLanguage(playerLanguage)?.reminders?.datedNameTemplates ?? []
        return ["\(name) on \(day)"] + templates.map { String(format: $0, name, day) }
    }

    /// Named fields let a translation move the day, time and title independently.
    struct Phrases: Decodable, Sendable {
        let list: [String]
        let help: String
        let cancel: String
        let schedule: String
        let change: String
        let incomplete: String
        let days: [String: Int]
        let articles: [String]
        let datedNameTemplates: [String]

        func request(_ line: String) -> ReminderRequest? {
            if list.contains(line) { return .list }
            if line == help { return .help }
            if let target = Self.fields(["target"], matching: cancel, in: line)?.first, !target.isEmpty {
                return .cancelNamed(target: target)
            }
            let fields = ["target", "day", "hour", "minute"]
            let rescheduling = Self.fields(fields, matching: change, in: line)
            if let match = rescheduling ?? Self.fields(fields, matching: schedule, in: line) {
                guard !match[0].isEmpty, !match[2].isEmpty,
                      let clock = ReminderRequest.clock(hour: match[2], minute: match[3], meridiem: "") else { return .help }
                let day: Day
                if let relative = days[match[1]] {
                    day = .relative(relative)
                } else {
                    guard ReminderOccasion.isCalendarDay(match[1]) else { return .help }
                    day = .date(match[1])
                }
                return .scheduleOn(target: match[0], day: day, hour: clock.hour, minute: clock.minute,
                                   changing: rescheduling != nil)
            }
            return ReminderRequest.groups(incomplete, in: line) == nil ? nil : .help
        }

        private static func fields(_ names: [String], matching pattern: String, in line: String) -> [String]? {
            let range = NSRange(line.startIndex..., in: line)
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: line, range: range), match.range == range else { return nil }
            return names.map { name in
                Range(match.range(withName: name), in: line).map { String(line[$0]) } ?? ""
            }
        }
    }

    private static func groups(_ pattern: String, in text: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (1..<match.numberOfRanges).map { index in
            Range(match.range(at: index), in: text).map { String(text[$0]) } ?? ""
        }
    }

    private static let smallNumbers = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight",
                                       "nine", "ten", "eleven", "twelve", "thirteen", "fourteen"]

    private static func dayCount(_ text: String) -> Int? {
        Int(text) ?? smallNumbers.firstIndex(of: text)
    }

    private static func clock(hour: String, minute: String, meridiem: String) -> (hour: Int, minute: Int)? {
        let h = hour.isEmpty ? 9 : (Int(hour) ?? -1)
        let m = minute.isEmpty ? 0 : (Int(minute) ?? -1)
        guard (0..<60).contains(m) else { return nil }
        if meridiem.isEmpty { return (0..<24).contains(h) ? (h, m) : nil }
        guard (1...12).contains(h) else { return nil }
        return (h % 12 + (meridiem == "pm" ? 12 : 0), m)
    }
}
