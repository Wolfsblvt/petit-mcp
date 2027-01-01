import Foundation

/// The coming seven days as a list to tick: published deadlines, dated residents and open goals.
/// A tick is a finished goal with the same title, so nothing else has to be stored.
public enum MyWeek {
    private struct Item {
        let title, detail: String
        let day: String?
        var activityTime: String? = nil
        let playerTitle: String
        let playerDetail: (PlayerPassage) -> String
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
            if let timing = row.event.supplementalTiming, let end = row.end, row.event.parentEvent != nil {
                let startsThisWeek = first <= row.start && row.start <= last
                let endsThisWeek = row.start <= first && first <= end && end <= last
                if startsThisWeek || endsThisWeek {
                    let event = row.event
                    let displayDay = startsThisWeek ? calendarDay(event.start) : day
                    let exactTime = startsThisWeek ? event.activityStartsAt : event.activityEndExclusive
                    let source = event.announcementURL?.absoluteString
                    items.append(.init(title: dated(name, day),
                        detail: [timing, event.playerAction(copy: .tool), source].compactMap { $0 }.joined(separator: " · "),
                        day: displayDay, activityTime: exactTime,
                        playerTitle: dated(event.playerTitle(in: .selected), day),
                        playerDetail: { _ in
                            [timing, event.playerAction(copy: .player), source].compactMap { $0 }.joined(separator: " · ")
                        }))
                } else if row.start <= first && end > last {
                    longer.append("\(name) (\(day))")
                }
                continue
            }
            let reward = row.event.rewardSummary.map { " · " + $0 } ?? ""
            if row.start > first, row.start <= last {
                let starts = calendarDay(row.event.start)
                items.append(.init(title: dated(name, day), detail: "Starts \(starts)" + reward, day: starts,
                    playerTitle: dated(row.event.playerTitle(in: .selected), day),
                    playerDetail: { $0.core("Starts %@", starts) + rewardLine(row.event.rewardSummary, in: $0) }))
            } else if row.start <= first, let end = row.end {
                if end >= first, end <= last {
                    items.append(.init(title: dated(name, day), detail: "Ends" + ownTime(row.event.end ?? "") + reward, day: day,
                        playerTitle: dated(row.event.playerTitle(in: .selected), day),
                        playerDetail: { copy in
                            let ending = row.event.end.flatMap { ISO8601DateFormatter().date(from: $0) }
                            let line = ending.map { copy.core("Ends %@ local time", copy.date($0)) }
                                ?? copy.core("Ends %@ · exact time unknown", day)
                            return line + rewardLine(row.event.rewardSummary, in: copy)
                        }))
                } else if end > last {
                    longer.append("\(name) (\(day))")
                }
            } else if row.start <= first, row.event.continuesUntilClaimed {
                items.append(.init(title: name, detail: "Until claimed" + reward, day: nil,
                    playerTitle: row.event.playerTitle(in: .selected),
                    playerDetail: { $0.core("Until claimed") + rewardLine(row.event.rewardSummary, in: $0) }))
            }
        }
        return (items, longer)
    }

    private static func rewardLine(_ reward: String?, in copy: PlayerPassage) -> String {
        reward.map { "\n" + copy.core("Published rewards (original wording): %@", $0) } ?? ""
    }

    /// The day at the end of a kept title, such as “Fireworks · 2027-01-04”.
    private static func day(of goal: PlayGoal) -> Date? {
        guard let found = goal.title.range(of: #" · \d{4}-\d{2}-\d{2}$"#, options: .regularExpression) else { return nil }
        return NeighborGuide.BirthdayCalendar.gameDate(String(goal.title[found].suffix(10)))
    }

    /// Only fixed public tables are requested. Residents and goals are compared on the device.
    public static func answer(starting: Date, language: String, card: PlanetReading?, plan: PlayGoals?, guide: NeighborGuide,
                              reader: CatalogueReader) async throws -> String {
        try await answer(starting: starting, language: language, card: card, plan: plan, guide: guide,
                         reader: reader, showPlayer: false).text
    }

    public static func answer(starting: Date, language: String, card: PlanetReading?, plan: PlayGoals?, guide: NeighborGuide,
                              reader: CatalogueReader, showPlayer: Bool) async throws -> (text: String, display: String?) {
        let calendar = Calendar(identifier: .gregorian)
        let last = calendar.date(byAdding: .day, value: 6, to: starting) ?? starting
        let goals = plan?.goals ?? []
        var items: [Item] = [], longer: [String] = [], unknown: [String] = []
        var birthdays: NeighborGuide.BirthdayCalendar.Week?
        do {
            let published = try await reader.eventWindows(language: language)
            let first = NeighborGuide.BirthdayCalendar.dayText(starting)
            let activities: [(event: CatalogueReader.EventWindow, start: Date, end: Date?)] =
                (CatalogueReader.curatedEventActivities?.announcedOn ?? "9999") <= first
                ? CatalogueReader.activityWindows(language: language).compactMap { event in
                    guard let start = NeighborGuide.BirthdayCalendar.gameDate(event.start) else { return nil }
                    return (event, start, event.end.flatMap(NeighborGuide.BirthdayCalendar.gameDate))
                } : []
            (items, longer) = events(published + activities, from: starting, to: last, language: language)
        } catch {
            try Task.checkCancellation()
            unknown.append("The event calendar did not load, so event dates are unknown.")
        }
        if let card, let roster = card.roster, !roster.names.isEmpty {
            do {
                let week = try await guide.birthdays(language: language).week(starting: starting, roster: roster, plan: plan ?? PlayGoals())
                items += week.occasions.map {
                    .init(title: dated($0.neighbor.title(in: language), $0.date),
                          detail: "Birthday · plan_resident_birthdays", day: $0.date,
                          playerTitle: dated($0.neighbor.title(in: GameLanguage.selected.rawValue), $0.date),
                          playerDetail: { $0.core("Birthday") })
                }
                birthdays = week
            } catch {
                try Task.checkCancellation()
                unknown.append("The birthday calendar did not load, so birthdays are unknown.")
            }
        } else {
            unknown.append("Birthdays are unknown, because no Planet Card with named residents is saved.")
        }
        items.sort { ($0.day ?? "9999", $0.activityTime ?? "", $0.title) < ($1.day ?? "9999", $1.activityTime ?? "", $1.title) }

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
        if let gaps = birthdays?.gaps, !gaps.isEmpty { lines.append("Birthdays to check · " + gaps.joined(separator: "; ")) }
        lines.append("Daily things have their own deadline · plan_before_reset. A tick is your own mark, not a reading from the game.")
        lines.append("Miracle Parade · " + ReferenceTable.source("events").absoluteString)
        let display = showPlayer ? PlayerPassage.render { copy in
            var shown = [copy.core("Your week · %@ to %@", first, NeighborGuide.BirthdayCalendar.dayText(last))]
            for item in items {
                let goal = kept(item)
                // Keep the title used for a saved tick so players can refer to it again.
                let title = goal?.title ?? item.playerTitle
                let keptLabel = goal == nil ? "" : copy.core(" · saved to your plan")
                shown.append("[\(goal?.completed == true ? "x" : " ")] \(title) · " + item.playerDetail(copy) + keptLabel)
            }
            shown += own.prefix(goalLimit).map { goal in
                let minutes = goal.minutes.map { copy.core(" · %@ min", copy.number($0)) } ?? ""
                return "[ ] " + copy.core("%@ · Your goal", goal.title) + minutes
            }
            if own.count > goalLimit {
                shown.append(copy.core("More open goals in your play plan: %@", copy.number(own.count - goalLimit)))
            }
            if !recent.isEmpty {
                shown.append(copy.core("Already past") + "\n" + recent.map { "[\($0.completed ? "x" : " ")] \($0.title)" }.joined(separator: "\n"))
            }
            if !longer.isEmpty {
                shown.append(copy.core("Events that run beyond this week") + "\n" + longer.prefix(longerLimit).joined(separator: "\n"))
            }
            shown += unknown.map { copy.core($0) }
            if let gaps = birthdays?.gaps(in: copy), !gaps.isEmpty {
                shown.append(copy.core("Birthdays to check") + "\n" + gaps.joined(separator: "\n"))
            }
            shown.append(copy.core("Check daily tasks too. They have their own deadline. Checkmarks show what you marked yourself."))
            shown.append("Miracle Parade · " + ReferenceTable.source("events").absoluteString)
            return shown.joined(separator: "\n")
        } : nil
        return (lines.joined(separator: "\n"), display)
    }
}
