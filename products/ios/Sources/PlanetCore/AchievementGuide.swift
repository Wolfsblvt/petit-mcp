import Foundation

/// Public tiers, joined to the open planet only after the table arrives.
public struct AchievementGuide: Decodable, Sendable {
    public static let source = URL(string: "https://api.miracleparade.com/v1/datasets/achievements?langs=eng")!
    private struct Section: Decodable, Sendable { let rows: [Row] }
    fileprivate struct Goal: Hashable {
        let name, text: String
    }
    fileprivate struct Row: Decodable, Sendable {
        let name, goal: [String: String]
        let tier, count, points: Int

        var identity: Goal? {
            guard let title = name["eng"], let text = goal["eng"], !title.isEmpty, !text.isEmpty,
                  tier > 0, count > 0, points > 0 else { return nil }
            return Goal(name: title, text: text)
        }

        func labels(_ language: String) -> [String] {
            [name["eng"], goal["eng"], name[language], goal[language]].compactMap { $0 }.map(AchievementGuide.key)
        }

        var threshold: String { "tier \(tier) · \(count) · \(points) points" }
    }

    struct Evidence: Sendable {
        let count: Int
        let source: String
        let minimum: Bool
    }

    /// The next tier that still leaves something to do on every day.
    struct Step: Sendable {
        let line: String
        let remaining: Int
        fileprivate let tiers: [Row]
        fileprivate let evidence: Evidence?

        func lines(language: String, in copy: PlayerPassage) -> [String] {
            AchievementGuide.playerProgress(tiers, language: language, evidence: evidence, listTiers: false, in: copy)
        }
    }

    public struct Answer: Sendable {
        public let rows: [Progress]
        public let notes: [String]
        public let notices: [String]
        public let display: String?

        public var text: String {
            let footer = "Miracle Parade · \(AchievementGuide.source.absoluteString)\nHoYoLAB and the companion cannot see completed achievements. Check the game for earned tiers."
            return (rows.map(\.line) + notes + [footer]).joined(separator: "\n")
        }
    }

    public struct Progress: Sendable {
        public enum Rank: Int, Sendable { case measured, bounded, unknown, finished }
        public let title: String
        public let details: String
        public let rank: Rank
        fileprivate var order = (0, 0)
        fileprivate var line: String { title + " · " + details }

        static func earlier(_ a: Self, _ b: Self) -> Bool {
            (a.rank.rawValue, a.order.0, a.order.1) < (b.rank.rawValue, b.order.0, b.order.1)
        }
    }

    private let sections: [Section]
    static let homeGoal = "Reach a Home Rating of"
    private static let recipeGoal = "Discover more recipes"
    private static let counters = [homeGoal: "record_card.home_rating",
                                   "Omnidex collection reaches": "omnidex.collected"]
    private static let donations: [CatchGuide.Kind: String] = [.fish: "Donate Fish", .bug: "Donate Insects",
                                                                 .shore: "Donate Shore-Dwellers"]

    private static func key(_ value: String) -> String {
        value.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: .caseInsensitive, locale: nil).replacingOccurrences(of: "’", with: "'")
    }

    private static func savedCounts(_ readings: [PlanetReading], plan: PlayGoals?, now: Date) -> [String: Evidence] {
        var counts: [String: Evidence] = [:]
        for (goal, field) in counters {
            let cards = readings.filter { $0.observedAt <= now && $0.counters[field] != nil }
            if let card = cards.max(by: { $0.observedAt < $1.observedAt }), let value = card.counters[field] {
                counts[goal] = Evidence(count: value, source: card.source + " · " + card.observedAt.ISO8601Format(), minimum: false)
            }
        }
        guard let plan else { return counts }
        let ids = Set(plan.recipeBookEntries.map(\.recipeID) + plan.collectionNotes.compactMap {
            $0.catalogueID?.hasPrefix("recipe.") == true ? $0.catalogueID : nil
        })
        let dates = ids.compactMap { id -> Date? in
            let mark = plan.recipeBookEntries.first { $0.recipeID == id }
            let note = plan.recipeCollectionEntry(named: "", recipeID: id)
            guard PlayGoals.recipeKnowledge(mark, legacy: note, at: now) == .learned else { return nil }
            let learned = mark?.mark == .learned ? mark?.instant : nil
            let discovered = note?.state == .discovered ? note.map { $0.screenshotCapturedAt ?? $0.reportedAt } : nil
            return [learned, discovered].compactMap { $0 }.filter { $0 <= now }.max()
        }
        if let latest = dates.max() {
            counts[recipeGoal] = Evidence(count: dates.count, source: "Saved learned recipes · " + latest.ISO8601Format(), minimum: true)
        }
        return counts
    }

    private static func donated(_ plan: PlayGoals, reader: CatalogueReader, now: Date) async throws -> (counts: [String: Evidence], notice: String?) {
        let marks = plan.museumDonations.filter { $0.mark == .donated && ($0.instant ?? .distantFuture) <= now }
        guard !marks.isEmpty else { return ([:], nil) }
        let table = try await CatchGuide.loadTable(using: reader)
        let rows = table.rows
        var dates: [String: [Date]] = [:]
        for mark in marks {
            guard let row = rows.first(where: { $0["id"]?.string == mark.creatureID }),
                  let category = row["category"]?.string, let kind = CatchGuide.categoryKind[category],
                  let goal = donations[kind], let date = mark.instant else { continue }
            dates[goal, default: []].append(date)
        }
        let counts = dates.compactMapValues { stamps -> Evidence? in
            guard let latest = stamps.max() else { return nil }
            return Evidence(count: stamps.count, source: "Saved Gallery donations · " + latest.ISO8601Format(), minimum: true)
        }
        return (counts, table.notice)
    }

    private static func compare(_ rows: [Row], language: String, evidence: Evidence?, listTiers: Bool) -> Progress {
        let first = rows[0]
        let title = "\(first.name.gameName(language) ?? "") · \(first.goal.gameName(language) ?? "")"
        guard let evidence else {
            // Points follow difficulty. One legendary catch pays 1,000, two gifts to Neighbors pay 100.
            // A named goal lists every tier, so the player can compare the count shown in game.
            let later = listTiers ? rows.dropFirst().map { " · Then \($0.threshold)" }.joined() : ""
            return Progress(title: title, details: "First \(first.threshold)\(later) · Gap unknown",
                          rank: .unknown, order: (first.points, first.count))
        }
        let count = evidence.count
        let prefix = evidence.minimum ? "At least " : ""
        var line = "\(prefix)\(count) (\(evidence.source))"
        if let reached = rows.last(where: { $0.count <= count }) {
            line += " · Check \(reached.threshold) in game"
        }
        guard let next = rows.first(where: { $0.count > count }) else {
            return Progress(title: title, details: line + " · No higher tier listed", rank: .finished)
        }
        let gap = next.count - count
        let limit = evidence.minimum ? "at most " : ""
        return Progress(title: title, details: "\(line) · Next \(next.threshold) · \(limit)\(gap) left",
                      rank: evidence.minimum ? .bounded : .measured, order: (gap, -next.points))
    }

    private static func playerProgress(_ rows: [Row], language: String, evidence: Evidence?,
                                       listTiers: Bool, in copy: PlayerPassage) -> [String] {
        let first = rows[0]
        var lines = [first.name.gameName(language) ?? "", first.goal.gameName(language) ?? ""]
        func threshold(_ row: Row) -> String {
            copy.core("Tier %@ · target %@ · points: %@", copy.number(row.tier), copy.number(row.count), copy.number(row.points))
        }
        guard let evidence else {
            let tiers = listTiers ? rows[...] : rows.prefix(1)
            lines += tiers.map(threshold)
            return lines + [copy.core("Give the count you see in game to find out what’s left.")]
        }
        let count = evidence.count
        lines.append(evidence.minimum ? copy.core("At least %@ counted", copy.number(count))
            : copy.core("Count used: %@", copy.number(count)))
        if evidence.source == "Player report for this answer" { lines.append(copy.core("You gave this count for this answer.")) }
        else { lines.append(copy.core("Source note (original wording): %@", evidence.source)) }
        if let reached = rows.last(where: { $0.count <= count }) {
            lines.append(copy.core("Check in game whether you earned this tier:") + " " + threshold(reached))
        }
        guard let next = rows.first(where: { $0.count > count }) else {
            return lines + [copy.core("No higher tier is listed.")]
        }
        lines.append(copy.core("Next tier to check:") + " " + threshold(next))
        let gap = copy.number(next.count - count)
        lines.append(evidence.minimum ? copy.core("At most %@ left", gap) : copy.core("Still needed: %@", gap))
        return lines
    }

    private static func playerAnswer(show: Bool, savedAt: Date?, notice: [String],
                                     _ body: (PlayerPassage) -> [String]) -> String? {
        guard show else { return nil }
        return PlayerPassage.render { copy in
            var lines = body(copy)
            if let savedAt { lines.append(copy.core("Achievement reference saved on %@.", copy.date(savedAt))) }
            lines += notice.map { copy.core("Source note (original wording): %@", $0) }
            lines += [copy.core("Check your earned achievements in game. This list compares counts with published targets."),
                      source.absoluteString]
            return lines.joined(separator: "\n")
        }
    }

    private static func ladders(_ reader: CatalogueReader, language: String) async throws -> (goals: [Goal: [Row]], savedAt: Date?) {
        let guide = try await reader.wholeTable(Self.self, path: "datasets/achievements", route: "datasets",
                                                language: language)
        let rows = guide.table.sections.flatMap(\.rows)
        guard !rows.isEmpty else { throw CatalogueReader.Failure.unavailable }
        var all: [Goal: [Row]] = [:]
        for row in rows {
            guard let goal = row.identity else { throw CatalogueReader.Failure.unavailable }
            all[goal, default: []].append(row)
        }
        return (all, guide.savedAt)
    }

    /// Saved readings and marks by English goal. A count said now replaces them for this answer only.
    static func evidence(readings: [PlanetReading], plan: PlayGoals?, said: [String: Int] = [:], reader: CatalogueReader,
                         donations wanted: Bool = true, at now: Date = .now) async throws -> (counts: [String: Evidence], notices: [String]) {
        var notices: [String] = []
        var evidence = savedCounts(readings, plan: plan, now: now)
        if let plan, wanted {
            do {
                let donations = try await donated(plan, reader: reader, now: now)
                evidence.merge(donations.counts) { _, new in new }
                if let notice = donations.notice { notices.append(notice) }
            } catch {
                try Task.checkCancellation()
                notices.append("Couldn’t match saved donations to creatures. Check those counts in game.")
            }
        }
        let spoken: [String: String?] = ["home_rating": homeGoal, "recipes": recipeGoal, "donated_fish": donations[.fish],
                      "donated_insects": donations[.bug], "donated_shore": donations[.shore]]
        for case (let key, let goal?) in spoken {
            guard let count = said[key] else { continue }
            evidence[goal] = Evidence(count: count, source: "Player report for this answer", minimum: false)
        }
        return (evidence, notices)
    }

    static func nextTiers(_ evidence: [String: Evidence], atLeast days: Int, language: String,
                          reader: CatalogueReader) async throws -> [BiggerProject.Kind: Step] {
        var steps: [BiggerProject.Kind: Step] = [:]
        for (goal, rows) in try await ladders(reader, language: language).goals {
            let kind: BiggerProject.Kind? = goal.text == recipeGoal ? .cooking : donations.values.contains(goal.text) ? .museum : nil
            let tiers = rows.sorted { $0.count < $1.count }
            guard let kind, let count = evidence[goal.text]?.count,
                  let next = tiers.first(where: { $0.count > count }) else { continue }
            let remaining = next.count - count
            guard remaining >= days, remaining < steps[kind]?.remaining ?? .max else { continue }
            let result = compare(tiers, language: language, evidence: evidence[goal.text], listTiers: false)
            steps[kind] = Step(line: result.title + " · " + result.details, remaining: remaining,
                               tiers: tiers, evidence: evidence[goal.text])
        }
        return steps
    }

    public static func answer(query: String, count: Int?, language: String, readings: [PlanetReading],
                              plan: PlayGoals?, reader: CatalogueReader) async throws -> String {
        try await shortlist(query: query, count: count, language: language, readings: readings,
                            plan: plan, reader: reader).text
    }

    public static func shortlist(query: String, count: Int?, language: String, readings: [PlanetReading],
                                 plan: PlayGoals?, reader: CatalogueReader, at now: Date = .now,
                                 showPlayer: Bool = false) async throws -> Answer {
        let guide = try await ladders(reader, language: language)
        let all = guide.goals
        let search = key(query)
        let exact = all.filter { $0.value.contains { $0.labels(language).contains(search) } }
        let groups = !exact.isEmpty ? exact : all.filter { group in
            search.isEmpty || group.value.contains { row in
                GameNames.finds(search, in: [row.name[language], row.goal[language]], aliases: [row.name["eng"], row.goal["eng"]])
            }
        }
        let goals = Set(groups.keys.map(\.text))
        let notice = CatalogueReader.savedNotice("Achievements", dates: [guide.savedAt], check: "Check tiers in game.")
        var notices = [notice].compactMap { $0 }
        if groups.isEmpty {
            let display = playerAnswer(show: showPlayer, savedAt: guide.savedAt, notice: []) {
                [$0.core("No matching achievement. Try a name or goal.")]
            }
            return Answer(rows: [], notes: ["No matching achievement. Try a name or goal."], notices: notices, display: display)
        }
        if count != nil && (search.isEmpty || goals.count > 1) {
            let choices = Set(groups.values.compactMap { $0.first?.goal.gameName(language) })
            let notes = ["Which goal does this count describe?"] + (search.isEmpty ? [] : choices.sorted())
            let display = playerAnswer(show: showPlayer, savedAt: guide.savedAt, notice: []) {
                [$0.core("Which goal does this count describe?")] + (search.isEmpty ? [] : choices.sorted())
            }
            return Answer(rows: [], notes: notes, notices: notices, display: display)
        }

        var evidence: [String: Evidence] = [:]
        if count == nil {
            let saved = try await Self.evidence(readings: readings, plan: plan, reader: reader,
                                                donations: !goals.isDisjoint(with: donations.values), at: now)
            evidence = saved.counts
            notices += saved.notices
        }
        let listTiers = !search.isEmpty && goals.count == 1
        let results = groups.map { goal, entries -> (progress: Progress, tiers: [Row], current: Evidence?) in
            let tiers = entries.sorted { $0.count < $1.count }
            let current = count.map { Evidence(count: $0, source: "Player report for this answer", minimum: false) } ?? evidence[goal.text]
            return (compare(tiers, language: language, evidence: current, listTiers: listTiers), tiers, current)
        }.sorted { Progress.earlier($0.progress, $1.progress) }
        let shown = search.isEmpty || goals.count > 1 ? Array(results.prefix(5)) : results
        var lines: [String] = []
        if !search.isEmpty && shown.count < results.count {
            lines.append("Showing \(shown.count) of \(results.count) matches. Give a more specific name or goal.")
        }
        if shown.contains(where: { $0.progress.rank == .unknown }) {
            lines.append("First tiers are ideas to check. Give a count for a named goal to calculate its gap.")
        }
        let display = playerAnswer(show: showPlayer, savedAt: guide.savedAt, notice: Array(notices.dropFirst(notice == nil ? 0 : 1))) { copy in
            var shownLines = shown.map {
                playerProgress($0.tiers, language: language, evidence: $0.current, listTiers: listTiers, in: copy).joined(separator: "\n")
            }
            if !search.isEmpty && shown.count < results.count {
                shownLines.append(copy.coreCount("Showing %2$@ of %1$lld matches. Try a more specific name or goal.", results.count, copy.number(shown.count)))
            }
            return [shownLines.joined(separator: "\n\n")]
        }
        return Answer(rows: shown.map { $0.progress }, notes: lines, notices: notices, display: display)
    }
}
