import Foundation
import MCP
import PlanetCore

/// A report and its exact positions in the open session's newest-first reading list.
struct ReadingReport {
    let text: String
    var earlierIndex: Int?
    var latestIndex: Int?
    var nextOffset: Int?
    var nextPriceChange: Date?

    static let timeline = Tool(name: "get_progress_timeline", title: "How did my progress change over time?",
        description: "Follow each change between consecutive saved readings, including gains that later reversed. Newest five comparisons first, shown in chronological order. Keep source and since unchanged when requesting older comparisons by offset.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "since": ["type": "string", "format": "date-time"],
            "source": ["type": "string"],
            "offset": ["type": "integer", "minimum": 0]]],
        annotations: .init(readOnlyHint: true, openWorldHint: false))

    static let returning = Tool(name: "get_returning_player_brief", title: "What changed since I last played?",
        description: "Use for “I’m back after a break, what did I miss?” For two weeks away use away_days 14. For a dated visit use since with a time zone and include_game true. For recent news alone use include_game true. Pass language and the game_date if known. See what to check first, announcements, events and codes even without old readings. Separately compare saved progress, Neighbor names, home bids, shelves and collection reports. For saved changes alone omit game options. For more reports keep the returned since and pass offset.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "since": ["type": "string", "format": "date-time"],
            "away_days": ["type": "integer", "minimum": 1, "maximum": 36500],
            "include_game": ["type": "boolean"], "language": CatalogueLanguage.schema,
            "game_date": ["type": "string", "format": "date"],
            "source": ["type": "string"],
            "offset": ["type": "integer", "minimum": 0]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    /// The public recap and the private comparisons share one visit boundary.
    static func catchUp(_ selected: [PlanetReading], arguments: [String: Value], scope: PlayGoalScope,
                        journal: PlayGoalJournal, shop: HomeShopReading?, shopUnavailable: Bool,
                        reader: CatalogueReader, guidesOnly: Bool, at now: Date) async throws -> Self {
        var saved = arguments
        let language = try CatalogueLanguage.read(saved.removeValue(forKey: "language"))
        guard case .bool(let include) = saved.removeValue(forKey: "include_game") ?? .bool(false) else {
            throw MCPError.invalidParams("Use true or false for include_game.")
        }
        let gameDate = saved.removeValue(forKey: "game_date")
        let away = saved.removeValue(forKey: "away_days")
        if let away {
            guard case .int(let days) = away, (1...36500).contains(days), saved["since"] == nil else {
                throw MCPError.invalidParams("Give since or 1 to 36500 days away, not both.")
            }
            saved["since"] = .string(now.addingTimeInterval(-Double(days) * 86400).ISO8601Format())
        }
        // Without an open journal the public recap is the whole answer.
        let game = include || away != nil || gameDate != nil || guidesOnly
        var report = Self(text: "")
        if !guidesOnly {
            report = try await returningBrief(selected, arguments: saved, scope: scope, journal: journal,
                                              shop: shop, shopUnavailable: shopUnavailable, at: now,
                                              names: await reader.displayNames(GameLanguage(rawValue: language) ?? .eng))
        }
        guard game else { return report }
        let since = try LocalPlanetSession.comparisonStart(saved.filter { $0.key == "since" })
        let start = since.map { String($0.stamp.prefix(10)) }
        let today: String
        if let gameDate {
            guard case .string(let value) = gameDate, NeighborGuide.BirthdayCalendar.gameDate(value) != nil else {
                throw MCPError.invalidParams("Give game_date as YYYY-MM-DD.")
            }
            today = value
        } else {
            // Use the visit's offset even when the phone has moved to another time zone.
            let offset = since.flatMap { visit in
                PlanetReading.instant(String(visit.stamp.prefix(19)) + "Z")?.timeIntervalSince(visit.instant)
            } ?? 0
            today = String(now.addingTimeInterval(offset).ISO8601Format().prefix(10))
        }
        guard start.map({ $0 <= today }) ?? true else {
            throw MCPError.invalidParams("The visit must be on or before the game date.")
        }
        if case .int(let offset) = saved["offset"], offset > 0 { return report }
        let publicBrief = try await reader.gameCatchUp(since: start, today: today, language: language, at: now)
        let changes = guidesOnly ? "" : "\n\nYour changes\n" + report.text
        // A price-only recheck must not repeat public reads or advance a relative visit date.
        return Self(text: publicBrief + changes, earlierIndex: report.earlierIndex, latestIndex: report.latestIndex,
                    nextOffset: report.nextOffset)
    }

    /// Use the same comparisons as the standalone operations and keep their independent dates.
    static func returningBrief(_ selected: [PlanetReading], arguments: [String: Value], scope: PlayGoalScope,
                               journal: PlayGoalJournal, shop: HomeShopReading?, shopUnavailable: Bool,
                               at now: Date, names: GameNames) async throws -> Self {
        guard arguments.keys.allSatisfy(["since", "source", "offset"].contains),
              case .int(let offset) = arguments["offset"] ?? .int(0), offset >= 0,
              offset == 0 || (scope.role != nil && arguments["since"] != nil) else {
            throw MCPError.invalidParams("Use a nonnegative report offset with a date and a selected planet.")
        }
        let dateArguments = arguments.filter { $0.key == "since" }
        let since = try LocalPlanetSession.comparisonStart(dateArguments)
        var sections = ["Saved readings only. Each section uses its own dates. Events between readings are unknown."]
        var comparison: Self?
        var next: Int?
        var nextPriceChange: Date?
        if let role = scope.role {
            if offset == 0 {
                let progress = try reports(selected, arguments: arguments.filter { $0.key != "offset" }, history: false)
                comparison = progress.first
                sections.append("Planet progress\n" + progress.map(\.text).joined(separator: "\n"))
                let roster = RosterComparison(for: role, in: selected, since: since?.instant)
                sections.append("Neighbor lists\n" + (roster?.report(names: names) ?? "No two saved resident lists for this comparison."))
            }
            if let since {
                let notes = try await CollectionTools.report(CollectionTools.list.name,
                    arguments: ["since": .string(since.stamp), "offset": .int(offset),
                                "limit": .int(LocalPlanetSession.collectionPageSize)], journal: journal, scope: scope, names: names)
                sections.append("Player collection reports\n" + notes.text)
                next = notes.nextOffset
                if let next { sections.append("More player reports · since \(since.stamp) · offset \(next).") }
            }
        } else {
            sections.append("Open a saved planet to include its progress, Neighbors and collection reports.")
        }
        if offset == 0 {
            if let shop {
                let bids = shop.bidChangeReport(since: since?.instant, at: now, names: names)
                sections.append("Starmigo home shop · No planet ID\n" + bids.text)
                let shelves = shop.shelfChanges(since: since?.instant, names: names)
                sections.append("Seed and goods shelves\n" + shelves.map { $0.report(at: now) }.joined(separator: "\n\n")
                                + "\n" + HomeShopReading.stockCoverage)
                let checks = [bids.next] + shelves.flatMap { [$0.observedAt, $0.endsAt] }
                nextPriceChange = checks.compactMap { $0 }.filter { $0 > now }.min()
            } else if shopUnavailable {
                sections.append("Couldn’t open the saved home shop. Reopen Saved data or read Starmigo to try again.")
            } else {
                sections.append("No home shop display is saved. Read Starmigo to start comparing its bids and shelves.")
            }
        }
        return Self(text: sections.joined(separator: "\n\n"), earlierIndex: comparison?.earlierIndex,
                    latestIndex: comparison?.latestIndex, nextOffset: next, nextPriceChange: nextPriceChange)
    }

    /// These displays have no planet ID. Never attach them to a resident's planet history.
    static func shopCoverage(_ shop: HomeShopReading, at now: Date) -> (text: String, next: Date?) {
        var lines = ["Starmigo · No planet ID. These dates don’t confirm a live connection."]
        var changes: [Date] = []
        func display(_ name: String, _ seen: Date?, _ end: Date?) {
            guard let seen else {
                lines.append(name + " · No saved display in this visit.")
                return
            }
            var line = name + " · " + seen.ISO8601Format()
            if seen > now {
                changes.append(seen)
                line += " · Future reading. Check the clock."
            } else if let end {
                if end > now {
                    changes.append(end)
                    line += " · Recorded until " + end.ISO8601Format()
                } else {
                    line += " · Expired " + end.ISO8601Format()
                }
            } else {
                line += " · Deadline unknown"
            }
            lines.append(line)
        }
        display("Home crop bids", shop.observedAt, shop.endsAt)
        display("Buyer board (comparison period)", shop.board?.observedAt, shop.observedAt <= now ? shop.comparisonEnd : nil)
        for shelf in shop.shopShelves { display(shelf.id + " shelf", shelf.observedAt, shelf.endsAt) }
        display("Seed board", shop.seedBoard?.observedAt, shop.seedBoard?.endsAt)
        for board in shop.unavailableBoards ?? [] { lines.append(board.title + " was unavailable during this read.") }
        lines.append("Read the shop and relevant boards together before traveling if a period ended or is unknown.")
        return (lines.joined(separator: "\n"), changes.min())
    }

    /// Keep each section with its own observation. A resident count is not a roster.
    static func coverage(_ selected: [PlanetReading]) -> [Self] {
        guard !selected.isEmpty else {
            return [Self(text: "No saved account readings for this planet. Save a Planet Card or import a readings file.")]
        }
        var sections: [Int: [String]] = [:]
        var missing: [String] = []
        @discardableResult
        func latest(_ name: String, matching includes: (PlanetReading) -> Bool) -> Int? {
            guard let index = selected.firstIndex(where: includes) else {
                missing.append(name)
                return nil
            }
            sections[index, default: []].append(name)
            return index
        }
        var sectionIndices: [PlanetReading.Section: Int] = [:]
        for section in PlanetReading.Section.allCases {
            sectionIndices[section] = latest(section.rawValue, matching: section.isPresent(in:))
        }
        let categoryIndex = sectionIndices[.categories]
        let rosterIndex = sectionIndices[.neighbors]

        var reports = [Self(text: "Latest saved reading for each section. These dates don’t confirm a live connection.")]
        for (index, names) in sections.sorted(by: { $0.key < $1.key }) {
            let reading = selected[index]
            var line = "\(reading.source) · \(reading.observedAt.ISO8601Format())\n" + names.joined(separator: ", ")
            if index == categoryIndex, reading.emptyCategoryList { line += "\n" + OmnidexProgress.emptyListNotice }
            if index == rosterIndex, let roster = reading.roster, !roster.coverage.isEmpty {
                line += "\n" + roster.coverage
            }
            reports.append(Self(text: line, latestIndex: index))
        }
        if !missing.isEmpty {
            reports.append(Self(text: "No saved data for " + missing.joined(separator: ", ") + "."))
        }
        return reports
    }

    /// Filter the source before finding the baseline. Retain original indices even for tied dates.
    static func reports(_ selected: [PlanetReading], arguments: [String: Value], history: Bool) throws -> [Self] {
        var options = arguments
        var offset = 0
        if history, let value = options.removeValue(forKey: "offset") {
            guard case .int(let count) = value, count >= 0 else {
                throw MCPError.invalidParams("Use a nonnegative offset for older comparisons.")
            }
            offset = count
        }
        var indices = Array(selected.indices)
        if let source = options.removeValue(forKey: "source") {
            guard case .string(let name) = source, !name.isEmpty else {
                throw MCPError.invalidParams("Give the source name as it appears in the journal.")
            }
            indices = indices.filter { selected[$0].source == name }
            if indices.isEmpty, !selected.isEmpty {
                return [Self(text: "Choose a saved source: " + Set(selected.map(\.source)).sorted().joined(separator: ", "))]
            }
        }
        var missingBaseline = false
        if let (stamp, since) = try LocalPlanetSession.comparisonStart(options) {
            if let baseline = indices.firstIndex(where: { selected[$0].observedAt <= since }) {
                if baseline == 0 {
                    let latest = selected[indices[0]]
                    return [Self(text: "There is no newer reading since \(stamp). Latest: \(latest.source) · \(latest.observedAt.ISO8601Format()).")]
                }
                indices = Array(indices[...baseline])
            } else if history {
                missingBaseline = true
            } else {
                return [Self(text: "There is no saved reading at or before \(stamp) for this selection.")]
            }
        }
        guard indices.count >= 2 else {
            if arguments["source"] != nil, let index = indices.first {
                let only = selected[index]
                return [Self(text: "Only one reading from \(only.source) · \(only.observedAt.ISO8601Format()). Save another from this source to compare.")]
            }
            return [Self(text: "Save two dated readings of this planet to compare its progress.")]
        }
        if !history {
            let from = arguments["since"] == nil ? 1 : indices.count - 1
            return [try compare(selected, from: indices[from], to: indices[0], detailed: true)]
        }

        // Page by pair rather than by date so the boundary reading serves both pages.
        let count = indices.count - 1
        guard offset < count else { return [Self(text: "No older comparisons for this selection.")] }
        let end = offset + min(LocalPlanetSession.timelinePageSize, count - offset)
        var heading = "Showing \(end - offset) of \(count) consecutive comparisons, oldest first on this page."
        if missingBaseline { heading += " No reading at or before the start. History begins with the first saved reading." }
        if end < count { heading += " For older comparisons, use offset \(end)." }
        let pairs = try (offset..<end).reversed().map { position in
            try compare(selected, from: indices[position + 1], to: indices[position], detailed: false)
        }
        return [Self(text: heading, nextOffset: end < count ? end : nil)] + pairs
    }

    static func compare(_ selected: [PlanetReading], from: Int, to: Int, detailed: Bool) throws -> Self {
        let earlier = selected[from], latest = selected[to]
        let comparison = try PlanetProgress(earlier: earlier, latest: latest)
        var lines = ["\(earlier.source) (\(earlier.observedAt.ISO8601Format())) → \(latest.source) (\(latest.observedAt.ISO8601Format()))"]
        if let note = comparison.comparisonNote { lines.append(note) }
        if comparison.comparable.isEmpty { lines.append("No counter appeared in both readings.") }
        else if comparison.changes.isEmpty { lines.append("The comparable counters stayed the same.") }
        for change in comparison.changes {
            let name = detailed ? change.field : PlanetReading.counterLabel(change.field)
            lines.append("\(name): \(change.before) → \(change.after)")
        }
        if let labels = comparison.recordCardProgressComparison {
            lines.append("Record card · Omnidex progress: \(labels)")
        }
        let unfinished = detailed ? comparison.unchangedUnfinished : []
        if !unfinished.isEmpty {
            lines.append("Unfinished collections with the same count")
            for visit in unfinished { lines.append("\(visit.category.capitalized) · \(visit.collected) of \(visit.total)") }
            lines.append("Both readings show these counts. They can’t tell what you played in between.")
        }
        if !comparison.onlyInEarlier.isEmpty { lines.append("Only in the earlier reading: " + comparison.onlyInEarlier.joined(separator: ", ")) }
        if !comparison.onlyInLatest.isEmpty { lines.append("Only in the latest reading: " + comparison.onlyInLatest.joined(separator: ", ")) }
        return Self(text: lines.joined(separator: "\n"), earlierIndex: from, latestIndex: to)
    }
}
