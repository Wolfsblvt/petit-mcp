import Foundation

/// Explicit player requests. A guide answer or a model response cannot enter this path.
public enum ReminderRequest: Equatable, Sendable {
    case schedule(target: String, kind: ReminderOccasion.Kind?, days: Int, hour: Int, minute: Int)
    case list
    case cancel(target: String)
    case help

    public init?(_ message: String, playerLanguage: String = "en") {
        let line = message.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased().replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".?! "))
        // These are exact, read-only asks. Broader German requests remain regular chat.
        if Locale.Language(identifier: playerLanguage).languageCode?.identifier == "de" {
            if ["zeig mir meine erinnerungen", "welche erinnerungen habe ich"].contains(line) {
                self = .list
                return
            }
            if line == "hilfe zu erinnerungen" { self = .help; return }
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
