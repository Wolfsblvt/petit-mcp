import Foundation
import MCP
import PlanetCore

/// A report and its exact positions in the open session's newest-first reading list.
struct ReadingReport {
    let text: String
    var earlierIndex: Int?
    var latestIndex: Int?
    var nextOffset: Int?

    static let timeline = Tool(name: "get_progress_timeline", title: "How did my progress change over time?",
        description: "Follow each change between consecutive saved readings, including gains that later reversed. Newest five comparisons first, shown in chronological order. Keep source and since unchanged when requesting older comparisons by offset.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "since": ["type": "string", "format": "date-time"],
            "source": ["type": "string"],
            "offset": ["type": "integer", "minimum": 0]]],
        annotations: .init(readOnlyHint: true, openWorldHint: false))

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
            return [Self(text: "No saved readings for this planet. Save a Planet Card or import a readings file.")]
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
        latest("Profile") { $0.counters.keys.contains { $0.hasPrefix("profile.") } }
        latest("Account activity") { !$0.activity.isEmpty }
        latest("Record card") { $0.counters.keys.contains { $0.hasPrefix("record_card.") } }
        latest("Omnidex summary") { reading in
            reading.counters.keys.contains { $0.hasPrefix("omnidex.") && !$0.hasPrefix("omnidex.categories.") }
        }
        let categoryIndex = latest("Omnidex categories") { $0.hasCategoryList }
        let rosterIndex = latest("Neighbor list") { $0.roster != nil }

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

    private static func compare(_ selected: [PlanetReading], from: Int, to: Int, detailed: Bool) throws -> Self {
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
