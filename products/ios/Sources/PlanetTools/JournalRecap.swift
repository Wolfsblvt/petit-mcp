import Foundation
import MCP
import PlanetCore

/// One account of a half-open stretch in the open journal, using only the evidence each record carries.
enum JournalRecap {
    private enum Section: String, CaseIterable {
        case pages, giftsAndVisits = "gifts_and_visits", cooking, donations, discoveries, goalsFinished = "goals_finished", profile

        var empty: String {
            switch self {
            case .pages: "No recallable pages saved"
            case .giftsAndVisits: "No gifts or Neighbor visits saved"
            case .cooking: "No cooking progress or learned recipes saved"
            case .donations: "No donations marked"
            case .discoveries: "No discoveries marked"
            case .goalsFinished: "No goals marked finished"
            case .profile: "No profile comparison available"
            }
        }
    }

    static let tool = Tool(name: "what_did_i_do", title: "What did I do this week?",
        description: "Recap the open journal for any stretch, including pages and places when available, gifts and visits, cooking, donations, discoveries, finished goals and profile changes. Use period for this week or other local calendar dates, or since inclusive and before exclusive with UTC offsets (end defaults to now, start to seven days before it). Distinguish what happened from what was only written down. Say what was missing. A busy section shows a spread. Follow see_more with the same window, section and offset to read all.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "period": ["type": "string", "enum": .array(JournalPeriod.allCases.map { .string($0.rawValue) })],
            "since": ["type": "string", "format": "date-time"], "before": ["type": "string", "format": "date-time"],
            "section": ["type": "string", "enum": .array(Section.allCases.map { .string($0.rawValue) })],
            "offset": ["type": "integer", "minimum": 0], "limit": ["type": "integer", "minimum": 1, "maximum": 25]]],
        annotations: .init(readOnlyHint: true, openWorldHint: false))

    private struct Event {
        let date: Date
        let text: String
        init(_ date: Date, _ text: String, happened: Bool = false, day: String? = nil) {
            self.date = date
            let time = day ?? PlanetReading.exportTimestamp(date)
            self.text = "\(time) · \(happened ? "Happened" : "Only written down") · \(text)"
        }
    }

    private static func window(_ args: [String: Value]) throws -> DateInterval {
        if let period = args["period"] {
            guard args["since"] == nil, args["before"] == nil, case .string(let name) = period,
                  let interval = JournalPeriod(rawValue: name)?.interval(at: .now, calendar: .current) else {
                throw MCPError.invalidParams("Give one local period or an explicit date range.")
            }
            return interval
        }
        guard case .string(let end) = args["before"] ?? .string(PlanetReading.exportTimestamp(.now)),
              let before = PlanetReading.instant(end),
              // With no start named, tell the seven days before the end.
              case .string(let start) = args["since"] ?? .string(PlanetReading.exportTimestamp(before.addingTimeInterval(-7 * 86_400))),
              let since = PlanetReading.instant(start), since < before else {
            throw MCPError.invalidParams("Give since and before as times with time zones, since earlier than before.")
        }
        return DateInterval(start: since, end: before)
    }

    private static func pageEvent(_ page: MemoryPage) -> Event {
        let words = page.correction ?? page.playerText
        var parts = [page.title]
        if let place = page.place { parts.append(place) }
        if !words.isEmpty { parts.append((page.correction == nil ? "Your words" : "Your correction") + ": " + excerpt(words, 240)) }
        if !page.agentNote.isEmpty { parts.append((page.agentName ?? "Agent") + ": " + excerpt(page.agentNote, 160)) }
        if !page.pictures.isEmpty { parts.append("\(page.pictures.count) picture(s)") }
        if page.happenedAt != nil { parts.append("Saved \(PlanetReading.exportTimestamp(page.recordedAt))") }
        parts.append(page.id.uuidString)
        return Event(page.date, parts.joined(separator: " · "), happened: page.happenedAt != nil)
    }

    /// The book already orders pages by date. Format just this reply, including any ties across its edges.
    private static func pageBatch(_ oldestFirst: [MemoryPage], offset: Int, limit: Int) -> [Event] {
        guard offset < oldestFirst.count else { return [] }
        let end = offset + min(limit, oldestFirst.count - offset)
        var first = offset
        var afterLast = end
        while first > 0, oldestFirst[first - 1].date == oldestFirst[offset].date { first -= 1 }
        while afterLast < oldestFirst.count, oldestFirst[afterLast].date == oldestFirst[end - 1].date { afterLast += 1 }
        let ordered = oldestFirst[first..<afterLast].map(pageEvent).sorted { ($0.date, $0.text) < ($1.date, $1.text) }
        return Array(ordered.dropFirst(offset - first).prefix(limit))
    }

    private static func append(_ batch: [Event], total: Int, offset: Int, section: Section, to lines: inout [String]) {
        guard total > 0 else { lines.append(section.empty + " for these days."); return }
        lines.append("\(section.rawValue) · \(total) saved")
        lines += batch.map(\.text)
        if offset < total - batch.count {
            lines.append("see_more · section \(section.rawValue), offset \(offset + batch.count)")
        }
    }

    private static func excerpt(_ text: String, _ limit: Int) -> String {
        text.count > limit ? String(text.prefix(limit)) + "…" : text
    }

    private static func batches(_ rows: [(Date, String)], verb: String) -> [Event] {
        Dictionary(grouping: rows, by: { $0.0 }).map { date, entries in
            let names = entries.map { $0.1 }.sorted()
            let more = names.count > 8 ? " and \(names.count - 8) more" : ""
            return Event(date, verb + " · " + names.prefix(8).joined(separator: ", ") + more)
        }
    }

    private static func profile(_ readings: [PlanetReading], window: DateInterval) throws -> String {
        guard let latest = readings.firstIndex(where: { $0.observedAt < window.end }) else {
            return "No profile reading saved before the end of this stretch."
        }
        guard let start = readings.firstIndex(where: { $0.observedAt <= window.start }) else {
            return "No baseline reading saved by the start of this stretch."
        }
        guard readings[latest].observedAt > readings[start].observedAt else {
            return "No newer reading saved during this stretch."
        }
        let comparison = try ReadingReport.compare(readings, from: start, to: latest, detailed: false)
        return "Only written down · Two saved readings. What happened between them is unknown.\n" + comparison.text
    }

    static func run(_ args: [String: Value], scope: PlayGoalScope, goals: PlayGoalJournal, readings: [PlanetReading],
                    memories: MemoryBook?, reader: CatalogueReader) async throws -> String {
        guard args.keys.allSatisfy(["period", "since", "before", "section", "offset", "limit"].contains),
              case .int(let offset) = args["offset"] ?? .int(0), offset >= 0,
              case .int(let limit) = args["limit"] ?? .int(args["section"] == nil ? 6 : 10),
              (1...25).contains(limit) else { throw MCPError.invalidParams("Use a nonnegative offset and a limit of 1 to 25.") }
        let window = try window(args)
        let sections: [Section]
        if let value = args["section"] {
            guard case .string(let name) = value, let section = Section(rawValue: name) else {
                throw MCPError.invalidParams("Choose a recap section.")
            }
            sections = [section]
        } else {
            guard offset == 0 else { throw MCPError.invalidParams("Choose a section to read more.") }
            sections = scope.role == nil ? [.pages, .goalsFinished] : Section.allCases
        }
        let needsPlan = sections.contains { $0 != .pages && $0 != .profile }
        let plan = needsPlan ? try await goals.read(scope) : PlayGoals()
        let names = needsPlan ? await reader.displayNames() : GameNames()
        func includes(_ time: Date) -> Bool { time >= window.start && time < window.end }
        var lines = ["\(PlanetReading.exportTimestamp(window.start)) to before \(PlanetReading.exportTimestamp(window.end)) · Open journal",
                     "Nothing saved for a stretch doesn’t mean nothing happened."]
        for section in sections {
            if scope.role == nil && section != .pages && section != .goalsFinished {
                lines.append("Open a planet journal for \(section.rawValue).")
                continue
            }
            var events: [Event] = []
            switch section {
            case .pages:
                guard let memories else {
                    lines.append("Journal pages are unavailable in this conversation.")
                    continue
                }
                let pages = try await memories.recall("", in: scope).filter { includes($0.date) }
                let places = Dictionary(grouping: pages.compactMap(\.place), by: ReportedVisit.nameKey)
                if !places.isEmpty {
                    let names = places.values.sorted { (-$0.count, $0[0]) < (-$1.count, $1[0]) }.prefix(10)
                    let summaries = names.map { entries in
                        "\(entries[0]) (\(entries.count) \(entries.count == 1 ? "page" : "pages"))"
                    }
                    lines.append("Places · " + summaries.joined(separator: ", "))
                }
                let oldestFirst = Array(pages.reversed())
                if args["section"] == nil, oldestFirst.count > limit {
                    lines += overview(oldestFirst.map(\.date), section: section, limit: limit) { pageEvent(oldestFirst[$0]).text }
                    continue
                }
                append(pageBatch(oldestFirst, offset: offset, limit: limit),
                       total: pages.count, offset: offset, section: section, to: &lines)
                continue
            case .giftsAndVisits:
                events = plan.visits.filter { includes($0.reportedAt) }.map {
                    Event($0.reportedAt, "Visit · " + names.neighbor(named: $0.name) + ($0.note.map { " · " + excerpt($0, 160) } ?? ""), happened: true)
                }
                for gift in plan.giftReports {
                    guard let time = gift.timing.earliest, time < window.end,
                          gift.timing.dayBounds.map({ $0.end > window.start }) ?? includes(time) else { continue }
                    let note = gift.note.isEmpty ? "" : " · " + excerpt(gift.note, 160)
                    events.append(Event(time, "Gift to \(names.neighbor(named: gift.name)) · \(gift.gift)" + note,
                                        happened: true, day: gift.timing.description))
                }
            case .cooking:
                for report in plan.cookingReports {
                    guard let date = report.instant, includes(date) else { continue }
                    let details = [report.chefLevel.map { "Chef Level \($0)" }, report.chefXP.map { "\($0) XP" },
                                   report.learnedTotal.map { "\($0) learned" }, report.cookedTotal.map { "\($0) cooked" },
                                   report.proficientTotal.map { "\($0) proficient" }, report.gameDay,
                                   report.dishes.map { "\($0.count) dishes with progress" }, report.milestoneNotes].compactMap { $0 }
                    events.append(Event(date, (["Cooking report"] + details).joined(separator: " · ")))
                }
                events += batches(plan.recipeBookEntries.compactMap { row in
                    guard row.mark == .learned, let date = row.instant, includes(date) else { return nil }
                    return (date, names.name(row.recipeID, fallback: row.name))
                }, verb: "Marked learned")
            case .donations:
                events = batches(plan.museumDonations.compactMap { row in
                    guard row.mark == .donated, let date = row.instant, includes(date) else { return nil }
                    return (date, names.name(row.id, fallback: row.name))
                }, verb: "Marked donated")
            case .discoveries:
                events = batches(plan.collectionNotes.compactMap { row in
                    let date = row.screenshotCapturedAt ?? row.reportedAt
                    return row.state == .discovered && includes(date) ? (date, names.note(row)) : nil
                }, verb: "Marked discovered")
            case .goalsFinished:
                let undated = plan.goals.filter { $0.completed && $0.finishDate == nil }.count
                if undated > 0 { lines.append("\(undated) finished goal(s) have no saved finish date and can’t be placed in a stretch.") }
                events = plan.goals.compactMap { goal in
                    guard let date = goal.finishDate, includes(date) else { return nil }
                    return Event(date, "Marked finished · " + names.goal(goal))
                }
            case .profile:
                lines.append(try profile(readings, window: window))
                continue
            }
            let ordered = events.sorted { ($0.date, $0.text) < ($1.date, $1.text) }
            if args["section"] == nil, ordered.count > limit {
                lines += overview(ordered.map(\.date), section: section, limit: limit) { ordered[$0].text }
                continue
            }
            append(Array(ordered.dropFirst(offset).prefix(limit)), total: events.count, offset: offset, section: section, to: &lines)
        }
        return lines.joined(separator: "\n")
    }

    /// A busy section opens with entries from its first to its last, so a season isn't told from its first weeks.
    /// Years of pages can qualify, so only the chosen entries are written out.
    private static func overview(_ dates: [Date], section: Section, limit: Int, text: (Int) -> String) -> [String] {
        let last = dates.count - 1
        let chosen = limit > 1 ? (0..<limit).map { Int((Double($0 * last) / Double(limit - 1)).rounded()) } : [last]
        var lines = ["\(section.rawValue) · \(dates.count) saved",
                     "\(limit) of \(dates.count), picked from across the whole stretch. Tell the player so. "
                     + "These can’t show what came most often, first or last, or how things changed."]
        let calendar = Calendar(identifier: .gregorian)
        let months = Dictionary(grouping: dates) { date -> String in
            let day = calendar.dateComponents([.year, .month], from: date)
            return String(format: "%04d-%02d", day.year ?? 0, day.month ?? 0)
        }
        if months.count > 1 {
            lines.append("By month · " + months.keys.sorted().map { "\($0): \(months[$0]?.count ?? 0)" }.joined(separator: ", "))
        }
        return lines + chosen.map(text) + ["see_more · section \(section.rawValue), offset 0"]
    }
}
