import Foundation

extension PlayerLanguage {
    /// Word a published game date or time in the player's language. The clock stays the publisher's.
    ///
    /// A source writes `2026-12-27T06:00:00` on the game server's clock, a bare day, or a time that names its own
    /// zone, which then stays visible. Anything this cannot read whole keeps the published words. `showsYear` is for
    /// a page whose other dates already say which year it is.
    public static func publishedTime(_ published: String, showsYear: Bool = true,
                                     locale: Locale = PlayerLanguage.locale) -> String {
        let zone = TimeZone.gmt
        let source = DateFormatter()
        source.locale = Locale(identifier: "en_US_POSIX")
        source.calendar = Calendar(identifier: .gregorian)
        source.timeZone = zone
        let spaced = published.replacingOccurrences(of: "(?<=[0-9])T(?=[0-9])", with: " ", options: .regularExpression)
        var words = spaced, zoneLabel = ""
        if let named = spaced.range(of: "(?<=:[0-9]{2})(Z|[+-][0-9]{2}:[0-9]{2})$", options: .regularExpression) {
            zoneLabel = " (UTC" + offset(String(spaced[named])) + ")"
            words = String(spaced[..<named.lowerBound])
        }
        for (format, showsTime) in [("yyyy-MM-dd HH:mm:ss", true), ("yyyy-MM-dd HH:mm", true), ("yyyy-MM-dd", false)] {
            source.dateFormat = format
            guard let date = source.date(from: words), source.string(from: date) == words else { continue }
            var style = Date.FormatStyle(locale: locale).month(.abbreviated).day()
            if showsYear { style = style.year() }
            if showsTime { style = style.hour().minute() }
            style.timeZone = zone
            style.calendar = Calendar(identifier: .gregorian)
            return date.formatted(style) + zoneLabel
        }
        return spaced
    }

    /// The same moment on the player's own clock. Only a published time that names its zone fixes a moment, and it
    /// needs no second line where the player's clock already shows it.
    public static func ownClock(_ published: String, timeZone: TimeZone = .current,
                                locale: Locale = PlayerLanguage.locale) -> String? {
        guard let zone = published.range(of: "(Z|[+-][0-9]{2}:[0-9]{2})$", options: .regularExpression),
              published.contains(":"), let moment = ISO8601DateFormatter().date(from: published) else { return nil }
        let parts = published[zone].dropFirst().split(separator: ":").compactMap { Int($0) }
        let seconds = parts.count == 2 ? (parts[0] * 60 + parts[1]) * 60 : 0
        guard timeZone.secondsFromGMT(for: moment) != (published[zone].hasPrefix("-") ? -seconds : seconds) else { return nil }
        var style = Date.FormatStyle(locale: locale, timeZone: timeZone).month(.abbreviated).day().hour().minute()
        style.calendar = Calendar(identifier: .gregorian)
        return moment.formatted(style)
    }

    /// `+08:00` reads as +8 and `+05:30` stays +5:30. Coordinated universal time needs no number.
    private static func offset(_ published: String) -> String {
        let parts = published.dropFirst().split(separator: ":").compactMap { Int($0) }
        guard parts.count == 2, parts != [0, 0] else { return "" }
        return "\(published.prefix(1))\(parts[0])" + (parts[1] == 0 ? "" : ":\(parts[1])")
    }
}
