import Foundation

extension PlayerLanguage {
    /// Word a published game date or time in the player's language. The clock stays the publisher's.
    ///
    /// A source writes `2026-12-27T06:00:00` on the game server's clock, or a bare day. A time that names its own
    /// zone, or anything else this cannot read whole, keeps the published words. `showsYear` is for a page whose
    /// other dates already say which year it is.
    public static func publishedTime(_ published: String, showsYear: Bool = true,
                                     locale: Locale = PlayerLanguage.locale) -> String {
        let zone = TimeZone.gmt
        let source = DateFormatter()
        source.locale = Locale(identifier: "en_US_POSIX")
        source.calendar = Calendar(identifier: .gregorian)
        source.timeZone = zone
        let words = published.replacingOccurrences(of: "(?<=[0-9])T(?=[0-9])", with: " ", options: .regularExpression)
        for (format, showsTime) in [("yyyy-MM-dd HH:mm:ss", true), ("yyyy-MM-dd HH:mm", true), ("yyyy-MM-dd", false)] {
            source.dateFormat = format
            guard let date = source.date(from: words), source.string(from: date) == words else { continue }
            var style = Date.FormatStyle(locale: locale).month(.abbreviated).day()
            if showsYear { style = style.year() }
            if showsTime { style = style.hour().minute() }
            style.timeZone = zone
            style.calendar = Calendar(identifier: .gregorian)
            return date.formatted(style)
        }
        return words
    }
}
