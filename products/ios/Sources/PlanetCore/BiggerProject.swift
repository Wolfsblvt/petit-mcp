import Foundation

/// Something to work towards over several days. Saved evidence sets the gap and public tables set the finish.
public struct BiggerProject: Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case home, collecting, cooking, museum

        var idea: String {
            switch self {
            case .home: return "A bigger house · Which Home Rating does the game show, and which house do you live in? Small Cottage needs none."
            case .collecting: return "The next Omnidex reward · How many fish, insects or shore finds does your Omnidex show?"
            case .cooking: return "More recipes · How many recipes have you learned?"
            case .museum: return "A museum wing · How many fish, insects or shore finds have you donated?"
            }
        }
    }

    public struct Question: Sendable {
        public static let days = 2...14
        public static let counts = ["home_rating", "recipes", "donated_fish", "donated_insects", "donated_shore"] + OmnidexRewards.subgroups
        let days: Int
        let starting: Date
        let minutes: Int?
        let likes: Kind?
        let said: [String: Int]
        let language: String

        public init(days: Int, starting: Date, minutes: Int?, likes: Kind?, said: [String: Int], language: String) {
            self.days = days
            self.starting = starting
            self.minutes = minutes
            self.likes = likes
            self.said = said
            self.language = language
        }

        func day(_ offset: Int) -> Date {
            Calendar(identifier: .gregorian).date(byAdding: .day, value: offset, to: starting) ?? starting
        }

        func label(_ offset: Int) -> String { NeighborGuide.BirthdayCalendar.dayText(day(offset)) }

        /// Larger shares come first, so a missed evening leaves room at the end.
        func split(_ remaining: Int, over count: Int) -> String {
            BiggerProject.shares(remaining, days: count).enumerated().filter { $0.element > 0 }
                .map { "\(label($0.offset)): \($0.element)" }.joined(separator: " · ")
        }
    }

    private struct House {
        let name: String
        let rating, buildDays: Int
        let facts: String
    }

    /// A saved goal that fits one evening is no project, but it fits beside one.
    static let smallGoalMinutes = 60

    static func shares(_ remaining: Int, days: Int) -> [Int] {
        let (each, extra) = remaining.quotientAndRemainder(dividingBy: days)
        return (0..<days).map { each + ($0 < extra ? 1 : 0) }
    }

    /// The houses a player can order, smallest first. A house without a published Home Rating needs none.
    private static func houses(_ table: CatalogueValue, language: String, copy: AdviceLanguage = .tool) -> [House] {
        let rows = table["sections"]?.array?.first { $0["id"]?.string == "my-house" }?["rows"]?.array ?? []
        return rows.compactMap { row -> House? in
            guard let name = row["house"]?.localized(language) else { return nil }
            let unlock = row["unlock"]?.english ?? ""
            let gate = unlock.range(of: "Home Rating of [0-9,]+", options: .regularExpression)
                .flatMap { Int(unlock[$0].filter(\.isNumber)) }
            let cost = (row["cost"]?.array ?? []).compactMap { part -> String? in
                guard let quantity = part["qty"]?.whole, let item = part["name"]?.localized(language) else { return nil }
                return "\(copy.number(quantity)) \(item)"
            }
            guard gate != nil || !cost.isEmpty else { return nil }
            let facts = [row["interior"]?.localized(language), row["storage"]?.whole.map { copy.core("Storage %@", copy.number($0)) }]
                .compactMap { $0 } + cost
            return House(name: name, rating: gate ?? 0, buildDays: row["days"]?.whole ?? 0, facts: facts.joined(separator: " · "))
        }.sorted { $0.rating < $1.rating }
    }

    /// What each larger house costs, for a player who asks whether a better Home Rating is worth it.
    static func houseLines(_ table: CatalogueValue, language: String, copy: AdviceLanguage = .tool) -> [String] {
        let rows = houses(table, language: language, copy: copy)
        guard !rows.isEmpty else { return [] }
        return [copy.core("Larger houses · the rating only opens the order")] + rows.map { house in
            let gate = house.rating > 0 ? copy.core("Home Rating %@", copy.number(house.rating)) : copy.core("no Home Rating needed")
            return [house.name, gate, house.facts].filter { !$0.isEmpty }.joined(separator: " · ")
        }
    }

    /// Houses are upgrades, not catalogue entries, so a name search finds nothing without this table.
    static func houseLines(_ table: CatalogueValue, asked query: String, language: String) -> [String] {
        let said = query.trimmingCharacters(in: .whitespacesAndNewlines)
        func named(_ name: String) -> Bool {
            said.range(of: name, options: .caseInsensitive) != nil || (said.count > 4 && name.range(of: said, options: .caseInsensitive) != nil)
        }
        let all = houseLines(table, language: language)
        let bigger = #"\b(bigger|larger|next|new|upgrade\w*( \w+)?) (house|home)\b|\bhouse upgrades?\b"#
        let chosen = zip(houses(table, language: language), houses(table, language: "eng")).enumerated()
            .filter { named($0.element.0.name) || named($0.element.1.name) }.map { all[$0.offset + 1] }
        if !chosen.isEmpty { return all.prefix(1) + chosen }
        return said.range(of: bigger, options: [.regularExpression, .caseInsensitive]) == nil ? [] : all
    }

    private static func home(_ evidence: AchievementGuide.Evidence?, table: CatalogueValue?, question: Question) -> String? {
        guard let evidence, let table,
              let next = houses(table, language: question.language).first(where: { $0.rating > evidence.count }) else { return nil }
        let remaining = next.rating - evidence.count
        let working = max(1, question.days - next.buildDays)
        var lines = ["\(next.name) · Home Rating \(evidence.count) of \(next.rating) · \(remaining) points to go · \(evidence.source)",
                     question.split(remaining, over: working), next.facts]
        if next.buildDays > 0 {
            lines.append("Order by \(question.label(working - 1)) to have it on the last day.")
        }
        lines.append("Add and vary furniture inside, then ask for a new rating. Check your current house and Dough first · plan_decorating")
        return lines.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private static let help = [
        "fish": "Catch fish you have not registered · find_what_to_catch",
        "insects": "Catch insects you have not registered · find_what_to_catch",
        "shore-dwellers": "Pick up shore finds you have not registered · find_what_to_catch",
        "dishes": "Cook dishes you have not made · plan_dish_discoveries",
        "crops": "Plant new crops on the first day. Growing hours are unknown · compare_crops_to_plant",
        "flowers": "Plant new flowers on the first day. Growing hours are unknown · plan_flower_breeding",
        "furniture": "Craft or buy furniture you have not owned · browse_shops",
        "clothing": "Get clothes you have not owned · browse_shops",
    ]

    /// The nearest reward that still leaves something for every day. Nearer ones fit beside it.
    private static func collecting(_ plan: OmnidexRewards.Plan, question: Question) -> (project: String?, small: [String]) {
        let open = plan.tracks.filter { $0.gap != nil }
        let small = open.filter { ($0.gap ?? 0) < question.days }.map { [$0.summary, $0.prizes].filter { !$0.isEmpty }.joined(separator: " · ") }
        guard let track = open.first(where: { ($0.gap ?? 0) >= question.days }), let gap = track.gap else { return (nil, small) }
        let lines = [track.summary + " · " + track.source, question.split(gap, over: question.days), track.prizes, help[track.id] ?? ""]
        return (lines.filter { !$0.isEmpty }.joined(separator: "\n"), small)
    }

    private static func goals(_ plan: PlayGoals?, question: Question) -> (large: [String], small: [String]) {
        var large: [String] = [], small: [String] = []
        for goal in (plan?.goals ?? []).filter(\.isOpen).sorted(by: { $0.priority > $1.priority }) {
            guard let minutes = goal.minutes, minutes > 0 else {
                large.append("\(goal.title) · You saved this goal")
                continue
            }
            if minutes <= question.minutes ?? smallGoalMinutes {
                small.append("\(goal.title) · \(minutes) min")
                continue
            }
            let each = (minutes + question.days - 1) / question.days
            let needed = question.minutes.map { " · \((minutes + $0 - 1) / $0) days at \($0) min" } ?? ""
            large.append("\(goal.title) · You saved this goal · \(minutes) min · about \(each) min a day\(needed)")
        }
        return (large, small)
    }

    private static func deadlines(_ rows: [(event: CatalogueReader.EventWindow, start: Date, end: Date?)], question: Question) -> [String] {
        let last = question.day(question.days - 1), soon = question.day(question.days + 6)
        let ending = rows.filter { row in row.start <= question.starting && row.end.map { $0 >= question.starting && $0 <= soon } == true }
        let begins = rows.filter { $0.start > question.starting && $0.start <= last }
        func line(_ title: String, _ events: [String]) -> String? {
            events.isEmpty ? nil : title + " · " + events.prefix(3).joined(separator: ", ")
        }
        let ends = ending.sorted { ($0.end ?? .distantFuture) < ($1.end ?? .distantFuture) }.map { row in
            "\(row.event.title(in: question.language)) (\(row.event.end?.prefix(10) ?? ""))"
        }
        let starts = begins.sorted { $0.start < $1.start }.map { row in
            "\(row.event.title(in: question.language)) (\(row.event.start.prefix(10)))"
        }
        return [line("Ends soon", ends), line("Starts meanwhile", starts)].compactMap { $0 }
    }

    private static func optional<T: Sendable>(_ name: String, missing: inout [String], _ load: () async throws -> T) async throws -> T? {
        do { return try await load() } catch {
            try Task.checkCancellation()
            missing.append(name)
            return nil
        }
    }

    /// Only fixed public tables are requested. Goals, counts and marks are compared on the device.
    public static func answer(_ question: Question, role: PlanetReading.Role?, readings: [PlanetReading], plan: PlayGoals?,
                              reader: CatalogueReader) async throws -> String {
        var missing: [String] = []
        let evidence = try await AchievementGuide.evidence(readings: readings, plan: plan, said: question.said, reader: reader).counts
        let tiers = try await optional("achievements", missing: &missing) {
            try await AchievementGuide.nextTiers(evidence, atLeast: question.days, language: question.language, reader: reader)
        } ?? [:]
        let rewards = try await optional("Omnidex rewards", missing: &missing) {
            try await OmnidexRewards.load(using: reader, language: question.language)
        }
        let upgrades = try await optional("house upgrades", missing: &missing) {
            try await reader.read(CatalogueValue.self, path: "datasets/upgrades", route: "datasets", params: [], language: question.language)
        }
        let events = try await optional("events", missing: &missing) { try await reader.eventWindows(language: question.language) } ?? []

        let own = goals(plan, question: question)
        let omnidex = rewards.map {
            collecting($0.plan(role: role, readings: readings, counts: question.said.filter { OmnidexRewards.subgroups.contains($0.key) },
                               saved: plan), question: question)
        }
        var known: [Kind: String] = [:]
        known[.home] = home(evidence[AchievementGuide.homeGoal], table: upgrades, question: question)
        known[.collecting] = omnidex?.project
        for (kind, tier) in tiers {
            known[kind] = [tier.line, question.split(tier.remaining, over: question.days),
                           "Check earned tiers in game · " + (kind == .cooking ? "plan_cooking_progress" : "find_what_to_catch")].joined(separator: "\n")
        }
        var projects = Array(own.large.prefix(1))
        if let likes = question.likes { projects.append(known[likes] ?? likes.idea) }
        let rest = Kind.allCases.filter { $0 != question.likes }
        projects += rest.compactMap { known[$0] }
        projects += rest.filter { known[$0] == nil }.map(\.idea)
        projects += own.large.dropFirst()

        var lines = ["Over \(question.days) days from \(question.label(0))"]
        lines += projects.prefix(3).enumerated().map { "\($0.offset + 1) · \($0.element)" }
        let beside = own.small + (omnidex?.small ?? [])
        if !beside.isEmpty { lines.append("Fits beside it · " + beside.prefix(3).joined(separator: "; ")) }
        lines += deadlines(events, question: question)
        lines.append("Daily things first · plan_before_reset. A daily share is arithmetic, not a promise.")
        if !missing.isEmpty { lines.append("Unavailable now · \(missing.joined(separator: ", ")). Missing is not zero.") }
        lines.append("Miracle Parade · " + ReferenceTable.source("upgrades").absoluteString)
        return lines.joined(separator: "\n")
    }
}

extension CatalogueReader {
    /// Nil when the name is no house. The search keeps its other results when only this table can't be read.
    public func houseAnswer(_ query: String, language: String) async throws -> String? {
        do {
            let table = try await read(CatalogueValue.self, path: "datasets/upgrades", route: "datasets", params: [],
                                       language: language, publicGuide: true)
            let lines = BiggerProject.houseLines(table, asked: query, language: language)
            return lines.isEmpty ? nil : (lines + ["Source: https://miracleparade.com/data/upgrades"]).joined(separator: "\n")
        } catch {
            try Task.checkCancellation()
            return nil
        }
    }
}
