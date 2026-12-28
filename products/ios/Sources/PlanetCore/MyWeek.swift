import Foundation

/// The coming seven days as a list to tick: published deadlines, dated residents and open goals.
/// A tick is a finished goal with the same title, so nothing else has to be stored.
public enum MyWeek {
    private struct Item {
        let title, detail: String
        let day: String?
    }

    private static let goalLimit = 3
    private static let longerLimit = 3

    private static func calendarDay(_ value: String) -> String { String(value.prefix(10)) }

    private static func dated(_ name: String, _ day: String) -> String { "\(name) · \(day)" }

    /// A deadline in the game's zone can fall on the day before for the player.
    private static func ownTime(_ value: String) -> String {
        guard let moment = ISO8601DateFormatter().date(from: value) else { return "" }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm"
        return " · until \(format.string(from: moment)) your time"
    }

    private static func events(_ rows: [(event: CatalogueReader.EventWindow, start: Date, end: Date?)], from first: Date, to last: Date,
                               language: String) -> (items: [Item], longer: [String]) {
        var items: [Item] = [], longer: [String] = []
        for row in rows {
            let name = row.event.title(in: language)
            // The same title before and during an event keeps its tick.
            let day = calendarDay(row.event.end ?? row.event.start)
            let reward = row.event.rewardSummary.map { " · " + $0 } ?? ""
            if row.start > first, row.start <= last {
                let starts = calendarDay(row.event.start)
                items.append(.init(title: dated(name, day), detail: "Starts \(starts)" + reward, day: starts))
            } else if row.start <= first, let end = row.end {
                if end >= first, end <= last {
                    items.append(.init(title: dated(name, day), detail: "Ends" + ownTime(row.event.end ?? "") + reward, day: day))
                } else if end > last {
                    longer.append("\(name) (\(day))")
                }
            } else if row.start <= first, row.event.continuesUntilClaimed {
                items.append(.init(title: name, detail: "Until claimed" + reward, day: nil))
            }
        }
        return (items, longer)
    }

    /// The day at the end of a kept title, such as “Fireworks · 2027-01-04”.
    private static func day(of goal: PlayGoal) -> Date? {
        guard let found = goal.title.range(of: #" · \d{4}-\d{2}-\d{2}$"#, options: .regularExpression) else { return nil }
        return NeighborGuide.BirthdayCalendar.gameDate(String(goal.title[found].suffix(10)))
    }

    /// Only fixed public tables are requested. Residents and goals are compared on the device.
    public static func answer(starting: Date, language: String, card: PlanetReading?, plan: PlayGoals?, guide: NeighborGuide,
                              reader: CatalogueReader) async throws -> String {
        let calendar = Calendar(identifier: .gregorian)
        let last = calendar.date(byAdding: .day, value: 6, to: starting) ?? starting
        let goals = plan?.goals ?? []
        var items: [Item] = [], longer: [String] = [], unknown: [String] = []
        do {
            (items, longer) = events(try await reader.eventWindows(language: language), from: starting, to: last, language: language)
        } catch {
            try Task.checkCancellation()
            unknown.append("The event calendar did not load, so event dates are unknown.")
        }
        if let card, let roster = card.roster, !roster.names.isEmpty {
            do {
                let week = try await guide.birthdays(language: language).week(starting: starting, roster: roster, plan: plan ?? PlayGoals())
                items += week.occasions.map {
                    .init(title: dated($0.neighbor.title(in: language), $0.date), detail: "Birthday · plan_resident_birthdays", day: $0.date)
                }
                if !week.gaps.isEmpty { unknown.append("Birthdays to check · " + week.gaps.joined(separator: "; ")) }
            } catch {
                try Task.checkCancellation()
                unknown.append("The birthday calendar did not load, so birthdays are unknown.")
            }
        } else {
            unknown.append("Birthdays are unknown, because no Planet Card with named residents is saved.")
        }
        items.sort { ($0.day ?? "9999", $0.title) < ($1.day ?? "9999", $1.title) }

        func kept(_ item: Item) -> PlayGoal? { goals.first { $0.title.caseInsensitiveCompare(item.title) == .orderedSame } }
        let first = NeighborGuide.BirthdayCalendar.dayText(starting)
        var lines = ["Your week from \(first) to \(NeighborGuide.BirthdayCalendar.dayText(last))"]
        lines += items.map { item in
            let goal = kept(item)
            return "[\(goal?.completed == true ? "x" : " ")] \(item.title) · \(item.detail)\(goal == nil ? "" : " · kept")"
        }
        let listed = Set(items.compactMap { kept($0)?.id })
        let passed = goals.filter { goal in day(of: goal).map { $0 < starting } == true && !listed.contains(goal.id) }
        let own = goals.filter { goal in goal.isOpen && !listed.contains(goal.id) && !passed.contains { $0.id == goal.id } }
            .sorted { $0.priority > $1.priority }
        lines += own.prefix(goalLimit).map { "[ ] \($0.title) · Your goal\($0.minutes.map { " · \($0) min" } ?? "")" }
        if own.count > goalLimit { lines.append("\(own.count - goalLimit) more open goals · list_play_goals") }
        let recent = passed.filter { goal in
            day(of: goal).flatMap { calendar.dateComponents([.day], from: $0, to: starting).day }.map { $0 < 7 } == true
        }
        if !recent.isEmpty {
            lines.append("Day has passed · " + recent.map { "[\($0.completed ? "x" : " ")] \($0.title)" }.joined(separator: "; "))
        }
        if !longer.isEmpty { lines.append("Runs longer · " + longer.prefix(longerLimit).joined(separator: ", ")) }
        lines += unknown
        lines.append("Daily things have their own deadline · plan_before_reset. A tick is your own mark, not a reading from the game.")
        lines.append("Miracle Parade · " + ReferenceTable.source("events").absoluteString)
        return lines.joined(separator: "\n")
    }
}
