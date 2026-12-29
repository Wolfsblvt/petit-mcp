import Foundation
import MCP
import PlanetCore

/// One account of a half-open stretch in the open journal, using only the evidence each record carries.
enum JournalRecap {
    private enum Section: String, CaseIterable {
        case pages, giftsAndVisits = "gifts_and_visits", cooking, donations, discoveries, goalsFinished = "goals_finished", profile

        func title(_ copy: AdviceLanguage) -> String {
            switch self {
            case .pages: copy.tools("Journal pages")
            case .giftsAndVisits: copy.tools("Gifts and Neighbor visits")
            case .cooking: copy.tools("Cooking")
            case .donations: copy.tools("Donations")
            case .discoveries: copy.tools("Discoveries")
            case .goalsFinished: copy.tools("Finished goals")
            case .profile: copy.tools("Profile comparison")
            }
        }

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
        let sortText: String

        init(_ date: Date, happened: Bool = false, timing: NeighborReportTime? = nil, copy: AdviceLanguage,
             _ body: (AdviceLanguage) -> String) {
            self.date = date
            let marker = happened ? "Happened" : "Only written down"
            let timestamp = PlanetReading.exportTimestamp(date)
            sortText = "\(timing?.description ?? timestamp) · \(marker) · \(body(.tool))"
            text = copy == .tool ? sortText : "\(timing?.label(copy: copy) ?? copy.stamp(date)) · \(copy.tools(marker)) · \(body(copy))"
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

    private static func pageEvent(_ page: MemoryPage, copy: AdviceLanguage) -> Event {
        Event(page.date, happened: page.happenedAt != nil, copy: copy) { wording in
            pageText(page, copy: wording, pictureCount: page.pictures.count) + " · " + page.id.uuidString
        }
    }

    private static func pageText(_ page: MemoryPage, copy: AdviceLanguage, pictureCount: Int) -> String {
        let words = page.correction ?? page.playerText
        var parts = [page.title]
        if let place = page.place { parts.append(place) }
        if !words.isEmpty { parts.append((page.correction == nil ? copy.tools("Your words") : copy.tools("Your correction")) + ": " + excerpt(words, 240)) }
        if !page.agentNote.isEmpty { parts.append((page.agentName ?? copy.tools("Agent")) + ": " + excerpt(page.agentNote, 160)) }
        if pictureCount > 0 { parts.append(copy.tools("%@ picture(s)", pictureCount)) }
        if page.happenedAt != nil { parts.append(copy.tools("Saved %@", stamp(page.recordedAt, copy))) }
        return parts.joined(separator: " · ")
    }

    /// Keep a link to the book that owns each page, even when two books have the same page ID.
    struct EarlierPages {
        struct Entry {
            let page: MemoryPage
            let scope: PlayGoalScope
        }

        let entries: [Entry]
        let pictured: Set<Int>
        let total: Int

        func text(copy: AdviceLanguage) -> String {
            let guidance = copy.tools("No saved reading reaches back that far. These pages give you a glimpse of how it was.")
            let count = copy.tools("Older journal pages: %@ · Shown here: %@", copy.number(total), copy.number(entries.count))
            let lines = entries.enumerated().map { index, entry in
                let page = entry.page
                let timing = copy.tools(page.happenedAt == nil ? "Only written down" : "Happened")
                let picture = pictured.contains(index)
                var line = "\(stamp(page.date, copy)) · \(timing) · "
                    + pageText(page, copy: copy, pictureCount: 0)
                if picture { line += " · " + copy.tools("A picture is on this page.") }
                if copy == .tool {
                    let book = entry.scope == .personal ? "personal" : "planet"
                    line += " · Journal: \(book) · Page ID: \(page.id.uuidString)"
                    if picture { line += " · Picture 1" }
                }
                return line
            }
            return ([guidance, count] + lines).joined(separator: "\n")
        }
    }

    /// Prefer two pictured memories, then fill the preview with the nearest pages as on the server.
    static func earlierPages(near since: Date?, before: Date, scope: PlayGoalScope,
                             memories: MemoryBook) async throws -> EarlierPages? {
        let scopes = scope == .personal ? [scope] : [scope, .personal]
        var candidates: [EarlierPages.Entry] = []
        for book in scopes {
            let pages = try await memories.recall("", in: book)
            candidates += pages.filter { $0.date < before }.map { EarlierPages.Entry(page: $0, scope: book) }
        }
        guard !candidates.isEmpty else { return nil }
        let near = candidates.sorted { left, right in
            let leftDistance = since.map { abs(left.page.date.timeIntervalSince($0)) } ?? 0
            let rightDistance = since.map { abs(right.page.date.timeIntervalSince($0)) } ?? 0
            return (leftDistance, left.page.date, left.scope == .personal ? 0 : 1, left.page.id.uuidString)
                < (rightDistance, right.page.date, right.scope == .personal ? 0 : 1, right.page.id.uuidString)
        }
        let pictured = Set(near.indices.lazy.filter { !near[$0].page.pictures.isEmpty }.prefix(2))
        let chosen = (pictured.sorted() + near.indices.filter { !pictured.contains($0) }).prefix(4)
        let chronological = chosen.sorted { (near[$0].page.date, $0) < (near[$1].page.date, $1) }
        let picturedRows = Set(chronological.indices.filter { pictured.contains(chronological[$0]) })
        return EarlierPages(entries: chronological.map { near[$0] }, pictured: picturedRows, total: near.count)
    }

    /// The book already orders pages by date. Format just this reply, including any ties across its edges.
    private static func pageBatch(_ oldestFirst: [MemoryPage], offset: Int, limit: Int, copy: AdviceLanguage) -> [Event] {
        guard offset < oldestFirst.count else { return [] }
        let end = offset + min(limit, oldestFirst.count - offset)
        var first = offset
        var afterLast = end
        while first > 0, oldestFirst[first - 1].date == oldestFirst[offset].date { first -= 1 }
        while afterLast < oldestFirst.count, oldestFirst[afterLast].date == oldestFirst[end - 1].date { afterLast += 1 }
        let ordered = oldestFirst[first..<afterLast].map { pageEvent($0, copy: copy) }.sorted { ($0.date, $0.sortText) < ($1.date, $1.sortText) }
        return Array(ordered.dropFirst(offset - first).prefix(limit))
    }

    private static func stamp(_ date: Date, _ copy: AdviceLanguage) -> String {
        copy == .tool ? PlanetReading.exportTimestamp(date) : copy.stamp(date)
    }

    private static func heading(_ section: Section, count: Int, copy: AdviceLanguage) -> String {
        copy.tools("%@ · %@ saved", copy == .tool ? section.rawValue : section.title(copy), count)
    }

    private static func more(_ section: Section, offset: Int, copy: AdviceLanguage) -> String {
        if copy == .tool { return "see_more · section \(section.rawValue), offset \(offset)" }
        return copy.tools("Ask Sprout for more about: %@.", section.title(copy))
    }

    private static func append(_ batch: [Event], total: Int, offset: Int, section: Section,
                               copy: AdviceLanguage, to lines: inout [String]) {
        guard total > 0 else { lines.append(copy.tools(section.empty) + copy.tools(" for these days.")); return }
        lines.append(heading(section, count: total, copy: copy))
        lines += batch.map(\.text)
        if offset < total - batch.count { lines.append(more(section, offset: offset + batch.count, copy: copy)) }
    }

    private static func excerpt(_ text: String, _ limit: Int) -> String {
        text.count > limit ? String(text.prefix(limit)) + "…" : text
    }

    private static func batches(_ rows: [(Date, String)], verb: String, copy: AdviceLanguage) -> [Event] {
        Dictionary(grouping: rows, by: { $0.0 }).map { date, entries in
            let names = entries.map { $0.1 }.sorted()
            return Event(date, copy: copy) { wording in
                let remaining = names.count > 8 ? wording.tools(" and %@ more", names.count - 8) : ""
                return wording.tools(verb) + " · " + names.prefix(8).joined(separator: ", ") + remaining
            }
        }
    }

    private static func profile(_ readings: [PlanetReading], window: DateInterval, copy: AdviceLanguage) throws -> String {
        guard let latest = readings.firstIndex(where: { $0.observedAt < window.end }) else {
            return copy.tools("No profile reading saved before the end of this stretch.")
        }
        guard let start = readings.firstIndex(where: { $0.observedAt <= window.start }) else {
            return copy.tools("No baseline reading saved by the start of this stretch.")
        }
        guard readings[latest].observedAt > readings[start].observedAt else {
            return copy.tools("No newer reading saved during this stretch.")
        }
        let comparison = try ReadingReport.compare(readings, from: start, to: latest, detailed: false, copy: copy)
        return copy.tools("Only written down · Two saved readings. What happened between them is unknown.") + "\n" + comparison.text
    }

    static func run(_ args: [String: Value], scope: PlayGoalScope, goals: PlayGoalJournal, readings: [PlanetReading],
                    memories: MemoryBook?, reader: CatalogueReader, showPlayer: Bool = false) async throws -> (text: String, display: String?) {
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
        let pages = sections.contains(.pages)
            ? try await memories?.recall("", in: scope).filter { includes($0.date) } : nil
        let passage = showPlayer ? PlayerPassage.begin() : nil
        let text = try render()
        let display = try passage.flatMap { try $0.finish(render(copy: .passage($0))) }
        return (text, display)

        func render(copy: AdviceLanguage = .tool) throws -> String {
            var lines = [copy.tools("%@ to before %@ · Open journal", stamp(window.start, copy), stamp(window.end, copy)),
                         copy.tools("Nothing saved for a stretch doesn’t mean nothing happened.")]
            for section in sections {
                if scope.role == nil && section != .pages && section != .goalsFinished {
                    lines.append(copy.tools("Open a planet journal for %@.", copy == .tool ? section.rawValue : section.title(copy)))
                    continue
                }
                var events: [Event] = []
                switch section {
                case .pages:
                    guard let pages else {
                        lines.append(copy.tools("Journal pages are unavailable in this conversation."))
                        continue
                    }
                    let places = Dictionary(grouping: pages.compactMap(\.place), by: ReportedVisit.nameKey)
                    if !places.isEmpty {
                        let names = places.values.sorted { (-$0.count, $0[0]) < (-$1.count, $1[0]) }.prefix(10)
                        let summaries = names.map { entries in
                            copy.toolsCount("%2$@ (%1$lld pages)", entries.count, entries[0], one: "%2$@ (%1$lld page)")
                        }
                        lines.append(copy.tools("Places · %@", summaries.joined(separator: ", ")))
                    }
                    let oldestFirst = Array(pages.reversed())
                    if args["section"] == nil, oldestFirst.count > limit {
                        lines += overview(oldestFirst.map(\.date), section: section, limit: limit, copy: copy) { pageEvent(oldestFirst[$0], copy: copy).text }
                        continue
                    }
                    append(pageBatch(oldestFirst, offset: offset, limit: limit, copy: copy),
                           total: pages.count, offset: offset, section: section, copy: copy, to: &lines)
                    continue
                case .giftsAndVisits:
                    events = plan.visits.filter { includes($0.reportedAt) }.map {
                        let visit = $0
                        return Event(visit.reportedAt, happened: true, copy: copy) { wording in
                            wording.tools("Visit · %@", names.neighbor(named: visit.name)) + (visit.note.map { " · " + excerpt($0, 160) } ?? "")
                        }
                    }
                    for gift in plan.giftReports {
                        guard let time = gift.timing.earliest, time < window.end,
                              gift.timing.dayBounds.map({ $0.end > window.start }) ?? includes(time) else { continue }
                        let note = gift.note.isEmpty ? "" : " · " + excerpt(gift.note, 160)
                        events.append(Event(time, happened: true, timing: gift.timing, copy: copy) { wording in
                            wording.tools("Gift to %@ · %@", names.neighbor(named: gift.name), gift.gift) + note
                        })
                    }
                case .cooking:
                    for report in plan.cookingReports {
                        guard let date = report.instant, includes(date) else { continue }
                        events.append(Event(date, copy: copy) { wording in
                            let details = [report.chefLevel.map { wording.tools("Chef Level %@", $0) }, report.chefXP.map { wording.tools("%@ XP", $0) },
                                           report.learnedTotal.map { wording.tools("%@ learned", $0) }, report.cookedTotal.map { wording.tools("%@ cooked", $0) },
                                           report.proficientTotal.map { wording.tools("%@ proficient", $0) }, report.gameDay,
                                           report.dishes.map { wording.toolsCount("%1$lld dishes with progress", $0.count) }, report.milestoneNotes].compactMap { $0 }
                            return ([wording.tools("Cooking report")] + details).joined(separator: " · ")
                        })
                    }
                    events += batches(plan.recipeBookEntries.compactMap { row in
                        guard row.mark == .learned, let date = row.instant, includes(date) else { return nil }
                        return (date, names.name(row.recipeID, fallback: row.name))
                    }, verb: "Marked learned", copy: copy)
                case .donations:
                    events = batches(plan.museumDonations.compactMap { row in
                        guard row.mark == .donated, let date = row.instant, includes(date) else { return nil }
                        return (date, names.name(row.id, fallback: row.name))
                    }, verb: "Marked donated", copy: copy)
                case .discoveries:
                    events = batches(plan.collectionNotes.compactMap { row in
                        let date = row.screenshotCapturedAt ?? row.reportedAt
                        return row.state == .discovered && includes(date) ? (date, names.note(row)) : nil
                    }, verb: "Marked discovered", copy: copy)
                case .goalsFinished:
                    let undated = plan.goals.filter { $0.completed && $0.finishDate == nil }.count
                    if undated > 0 { lines.append(copy.tools("%@ finished goal(s) have no saved finish date and can’t be placed in a stretch.", undated)) }
                    events = plan.goals.compactMap { goal in
                        guard let date = goal.finishDate, includes(date) else { return nil }
                        return Event(date, copy: copy) { $0.tools("Marked finished · %@", names.goal(goal)) }
                    }
                case .profile:
                    lines.append(try profile(readings, window: window, copy: copy))
                    continue
                }
                let ordered = events.sorted { ($0.date, $0.sortText) < ($1.date, $1.sortText) }
                if args["section"] == nil, ordered.count > limit {
                    lines += overview(ordered.map(\.date), section: section, limit: limit, copy: copy) { ordered[$0].text }
                    continue
                }
                append(Array(ordered.dropFirst(offset).prefix(limit)), total: events.count, offset: offset, section: section, copy: copy, to: &lines)
            }
            return lines.joined(separator: "\n")
        }
    }

    /// A busy section opens with entries from its first to its last, so a season isn't told from its first weeks.
    /// Years of pages can qualify, so only the chosen entries are written out.
    private static func overview(_ dates: [Date], section: Section, limit: Int, copy: AdviceLanguage, text: (Int) -> String) -> [String] {
        let last = dates.count - 1
        let chosen = limit > 1 ? (0..<limit).map { Int((Double($0 * last) / Double(limit - 1)).rounded()) } : [last]
        let note = copy == .tool ? "\(limit) of \(dates.count), picked from across the whole stretch. Tell the player so. "
            + "These can’t show what came most often, first or last, or how things changed."
            : copy.tools("%@ of %@ across this stretch. This sample can’t show frequency, order or how things changed.", limit, dates.count)
        var lines = [heading(section, count: dates.count, copy: copy), note]
        let calendar = Calendar(identifier: .gregorian)
        let months = Dictionary(grouping: dates) { date -> String in
            let day = calendar.dateComponents([.year, .month], from: date)
            return String(format: "%04d-%02d", day.year ?? 0, day.month ?? 0)
        }
        if months.count > 1 {
            lines.append(copy.tools("By month · %@", months.keys.sorted().map { "\($0): \(months[$0]?.count ?? 0)" }.joined(separator: ", ")))
        }
        return lines + chosen.map(text) + [more(section, offset: 0, copy: copy)]
    }
}
