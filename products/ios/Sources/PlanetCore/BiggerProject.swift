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
        func split(_ remaining: Int, over count: Int, copy: PlayerPassage? = nil) -> String {
            BiggerProject.shares(remaining, days: count).enumerated().filter { $0.element > 0 }
                .map { "\(label($0.offset)): \(copy?.number($0.element) ?? String($0.element))" }.joined(separator: " · ")
        }
    }

    /// One row of the public house ladder. Missing details stay absent.
    public struct House: Identifiable, Sendable {
        public struct Cost: Sendable {
            public let name: String
            public let quantity: Int
            public let isDough: Bool
            public let checklistItem: SavedSetup.Item?
        }

        public let id: String
        public let name: String
        public let level: Int?
        public let unlock: String?
        public let requiredRating: Int?
        public let days: Int?
        public let interior: String?
        public let storage: Int?
        public let costs: [Cost]
        public let hasUnlistedCost: Bool
        fileprivate let names: [String]

        var rating: Int { requiredRating ?? 0 }
        var buildDays: Int { days ?? 0 }
        var dough: Int? {
            guard !hasUnlistedCost, costs.count == 1, costs[0].isDough else { return nil }
            return costs[0].quantity
        }

        fileprivate func facts(copy: AdviceLanguage, passage: PlayerPassage? = nil) -> String {
            let size = storage.map { amount in
                passage.map { $0.core("Storage %@", $0.number(amount)) } ?? copy.core("Storage %@", copy.number(amount))
            }
            let amounts = costs.map {
                "\(passage?.number($0.quantity) ?? copy.number($0.quantity)) \($0.name)"
            }
            return ([interior, size].compactMap { $0 } + amounts).joined(separator: " · ")
        }

        /// A house name in an explicit statement of ownership can prefill the picker.
        /// A rating, an idea, or an upgrade goal cannot establish which house is owned.
        public static func owned(in statement: String, among houses: [Self]) -> Self? {
            let clauses = statement.split(whereSeparator: \.isNewline).map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            }
            let prefixes = ["my house: ", "current house: ", "my house is ", "i live in ", "i live in a ", "i live in the ",
                            "mein haus: ", "aktuelles haus: ", "mein haus ist ", "ich wohne in ", "ich wohne im "]
            let names = clauses.flatMap { clause in
                prefixes.compactMap { prefix -> String? in
                    guard clause.hasPrefix(prefix) else { return nil }
                    return String(clause.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: ".! "))
                }
            }
            let matches = houses.filter { house in
                house.names.contains { names.contains($0.lowercased()) }
            }
            return matches.count == 1 ? matches.first : nil
        }
    }

    /// A saved goal that fits one evening is no project, but it fits beside one.
    static let smallGoalMinutes = 60

    static func shares(_ remaining: Int, days: Int) -> [Int] {
        let (each, extra) = remaining.quotientAndRemainder(dividingBy: days)
        return (0..<days).map { each + ($0 < extra ? 1 : 0) }
    }

    /// The published ladder, including the starting home, in house-level order.
    static func houses(_ table: CatalogueValue, language: String) -> [House] {
        let rows = table["sections"]?.array?.first { $0["id"]?.string == "my-house" }?["rows"]?.array ?? []
        let houses = rows.compactMap { row -> House? in
            guard let name = row["house"]?.localized(language) else { return nil }
            let unlock = row["unlock"]?.english ?? ""
            let gate = unlock.range(of: "Home Rating of [0-9,]+", options: .regularExpression)
                .flatMap { Int(unlock[$0].filter(\.isNumber)) }
            let parts = row["cost"]?.array ?? []
            let costs = parts.compactMap { part -> House.Cost? in
                guard let quantity = part["qty"]?.whole, quantity >= 0,
                      let publishedName = part["name"]?.localized(language) else { return nil }
                let ref = part["ref"]?.string ?? part["itemId"]?.string
                let isDough = ref == PlayGoals.doughID || part["name"]?.english == "Dough"
                let item = isDough ? GameMoney.name("Dough", language: language) : publishedName
                let checklistItem = quantity > 0
                    ? SavedSetup.Item(publishedName: item, quantity: quantity, id: isDough ? PlayGoals.doughID : ref)
                    : nil
                return House.Cost(name: item, quantity: quantity, isDough: isDough, checklistItem: checklistItem)
            }
            return House(id: row["house"]?.english ?? name, name: name, level: row["level"]?.whole,
                         unlock: row["unlock"]?.localized(language), requiredRating: gate, days: row["days"]?.whole,
                         interior: row["interior"]?.localized(language), storage: row["storage"]?.whole, costs: costs,
                         hasUnlistedCost: parts.isEmpty || costs.count != parts.count,
                         names: row["house"]?.object?.values.compactMap(\.string) ?? [name])
        }
        if houses.allSatisfy({ $0.level != nil }) {
            return houses.sorted { ($0.level ?? 0) < ($1.level ?? 0) }
        }
        return houses.sorted { $0.rating < $1.rating }
    }

    /// What each larger house costs, for a player who asks whether a better Home Rating is worth it.
    static func houseLines(_ table: CatalogueValue, language: String, copy: AdviceLanguage = .tool) -> [String] {
        let rows = houses(table, language: language)
        guard !rows.isEmpty else { return [] }
        return [copy.core("Larger houses · the rating only opens the order")] + rows.map { house in
            let gate = house.requiredRating.map { copy.core("Home Rating %@", copy.number($0)) }
                ?? (house.unlock?.lowercased() == "no home rating needed" || (house.unlock == nil && !house.costs.isEmpty)
                    ? copy.core("no Home Rating needed") : house.unlock ?? "")
            return [house.name, gate, house.facts(copy: copy)].filter { !$0.isEmpty }.joined(separator: " · ")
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
        let chosen = houses(table, language: language).enumerated()
            .filter { named($0.element.name) || named($0.element.id) }.map { all[$0.offset + 1] }
        if !chosen.isEmpty { return all.prefix(1) + chosen }
        return said.range(of: bigger, options: [.regularExpression, .caseInsensitive]) == nil ? [] : all
    }

    private static func home(_ evidence: AchievementGuide.Evidence?, table: CatalogueValue?, question: Question,
                             copy: PlayerPassage? = nil) -> String? {
        guard let evidence, let table,
              let next = houses(table, language: question.language).first(where: { $0.rating > evidence.count }) else { return nil }
        let remaining = next.rating - evidence.count
        let working = max(1, question.days - next.buildDays)
        if let copy {
            var lines = [copy.core("%@ · Home Rating %@ of %@ · points to go: %@", next.name, copy.number(evidence.count),
                                   copy.number(next.rating), copy.number(remaining)),
                         copy.core("Source note (original wording): %@", evidence.source),
                         question.split(remaining, over: working, copy: copy), next.facts(copy: .player, passage: copy)]
            if next.buildDays > 0 {
                lines.append(copy.core("Order by %@ to have the house on the last day.", question.label(working - 1)))
            }
            lines.append(copy.core("Try adding different kinds of furniture inside. Check your current house and Dough before ordering."))
            return lines.filter { !$0.isEmpty }.joined(separator: "\n")
        }
        var lines = ["\(next.name) · Home Rating \(evidence.count) of \(next.rating) · \(remaining) points to go · \(evidence.source)",
                     question.split(remaining, over: working), next.facts(copy: .tool)]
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

    private static func collectionStep(_ track: String, in copy: PlayerPassage) -> String {
        switch track {
        case "fish": copy.core("Try catching fish you haven’t registered yet.")
        case "insects": copy.core("Try catching insects you haven’t registered yet.")
        case "shore-dwellers": copy.core("Look for shore creatures you haven’t registered yet.")
        case "dishes": copy.core("Try cooking dishes you haven’t made yet.")
        case "crops": copy.core("Plant new crops on the first day. The guide doesn’t list how long they take to grow.")
        case "flowers": copy.core("Plant new flowers on the first day. The guide doesn’t list how long they take to grow.")
        case "furniture": copy.core("Craft or buy furniture you haven’t owned yet.")
        case "clothing": copy.core("Look for clothes you haven’t owned yet.")
        default: ""
        }
    }

    private static func trackSummary(_ track: OmnidexRewards.Track, in copy: PlayerPassage) -> String {
        let label: String = switch track.id {
        case "fish": copy.core("Fish")
        case "insects": copy.core("Insects")
        case "shore-dwellers": copy.core("Shore-Dwellers")
        case "dishes": copy.core("Dishes")
        case "crops": copy.core("Crops")
        case "flowers": copy.core("Flowers")
        case "furniture": copy.core("Furniture")
        case "clothing": copy.core("Clothing")
        default: copy.core(track.id.capitalized)
        }
        guard let next = track.next, let gap = track.gap else { return label }
        return copy.core("%@ · %@ of %@ · still needed: %@", label, copy.number(track.current), copy.number(next), copy.number(gap))
    }

    /// The nearest reward that still leaves something for every day. Nearer ones fit beside it.
    private static func collecting(_ plan: OmnidexRewards.Plan, question: Question,
                                   copy: PlayerPassage? = nil) -> (project: String?, small: [String]) {
        let open = plan.tracks.filter { $0.gap != nil }
        if let copy {
            func reward(_ track: OmnidexRewards.Track) -> String {
                track.prizes.isEmpty ? "" : copy.core("Published rewards (original wording): %@", track.prizes)
            }
            let small = open.filter { ($0.gap ?? 0) < question.days }.map {
                [trackSummary($0, in: copy), reward($0)].filter { !$0.isEmpty }.joined(separator: "\n")
            }
            guard let track = open.first(where: { ($0.gap ?? 0) >= question.days }), let gap = track.gap else { return (nil, small) }
            let lines = [trackSummary(track, in: copy), copy.core("Source note (original wording): %@", track.source),
                         question.split(gap, over: question.days, copy: copy), reward(track), collectionStep(track.id, in: copy)]
            return (lines.filter { !$0.isEmpty }.joined(separator: "\n"), small)
        }
        let small = open.filter { ($0.gap ?? 0) < question.days }.map { [$0.summary, $0.prizes].filter { !$0.isEmpty }.joined(separator: " · ") }
        guard let track = open.first(where: { ($0.gap ?? 0) >= question.days }), let gap = track.gap else { return (nil, small) }
        let lines = [track.summary + " · " + track.source, question.split(gap, over: question.days), track.prizes, help[track.id] ?? ""]
        return (lines.filter { !$0.isEmpty }.joined(separator: "\n"), small)
    }

    private static func goals(_ plan: PlayGoals?, question: Question, copy: PlayerPassage? = nil) -> (large: [String], small: [String]) {
        var large: [String] = [], small: [String] = []
        for goal in (plan?.goals ?? []).filter(\.isOpen).sorted(by: { $0.priority > $1.priority }) {
            guard let minutes = goal.minutes, minutes > 0 else {
                large.append(copy?.core("%@ · Your saved goal", goal.title) ?? "\(goal.title) · You saved this goal")
                continue
            }
            if minutes <= question.minutes ?? smallGoalMinutes {
                small.append(copy.map { $0.core("%@ · %@ min", goal.title, $0.number(minutes)) } ?? "\(goal.title) · \(minutes) min")
                continue
            }
            let each = (minutes + question.days - 1) / question.days
            if let copy {
                let needed = question.minutes.map { copy.coreCount(" · %1$lld days at %2$@ min per day", (minutes + $0 - 1) / $0, copy.number($0)) } ?? ""
                large.append(copy.core("%@ · Your saved goal · %@ min · about %@ min a day",
                                       goal.title, copy.number(minutes), copy.number(each)) + needed)
                continue
            }
            let needed = question.minutes.map { " · \((minutes + $0 - 1) / $0) days at \($0) min" } ?? ""
            large.append("\(goal.title) · You saved this goal · \(minutes) min · about \(each) min a day\(needed)")
        }
        return (large, small)
    }

    private static func deadlines(_ rows: [(event: CatalogueReader.EventWindow, start: Date, end: Date?)],
                                  question: Question, copy: PlayerPassage? = nil) -> [String] {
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
        return [line(copy?.core("Ends soon") ?? "Ends soon", ends),
                line(copy?.core("Starts meanwhile") ?? "Starts meanwhile", starts)].compactMap { $0 }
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
        try await answer(question, role: role, readings: readings, plan: plan, reader: reader, showPlayer: false).text
    }

    public static func answer(_ question: Question, role: PlanetReading.Role?, readings: [PlanetReading], plan: PlayGoals?,
                              reader: CatalogueReader, showPlayer: Bool) async throws -> (text: String, display: String?) {
        var missing: [String] = []
        let evidence = try await AchievementGuide.evidence(readings: readings, plan: plan, said: question.said, reader: reader).counts
        let tiers = try await optional("achievements", missing: &missing) {
            try await AchievementGuide.nextTiers(evidence, atLeast: question.days, language: question.language, reader: reader)
        } ?? [:]
        let rewards = try await optional("Omnidex rewards", missing: &missing) {
            try await OmnidexRewards.load(using: reader, language: question.language)
        }
        let upgrades = try await optional("house upgrades", missing: &missing) {
            try await reader.houseTable(language: question.language).0
        }
        let events = try await optional("events", missing: &missing) { try await reader.eventWindows(language: question.language) } ?? []

        let rewardPlan = rewards.map {
            $0.plan(role: role, readings: readings, counts: question.said.filter { OmnidexRewards.subgroups.contains($0.key) }, saved: plan)
        }
        func report(_ copy: PlayerPassage?) -> String {
            let own = goals(plan, question: question, copy: copy)
            let omnidex = rewardPlan.map { collecting($0, question: question, copy: copy) }
            var known: [Kind: String] = [:]
            known[.home] = home(evidence[AchievementGuide.homeGoal], table: upgrades, question: question, copy: copy)
            known[.collecting] = omnidex?.project
            for (kind, tier) in tiers {
                if let copy {
                    known[kind] = (tier.lines(language: question.language, in: copy)
                        + [question.split(tier.remaining, over: question.days, copy: copy),
                           copy.core("Check completed tiers in game as you go.")]).joined(separator: "\n")
                } else {
                    known[kind] = [tier.line, question.split(tier.remaining, over: question.days),
                                   "Check earned tiers in game · " + (kind == .cooking ? "plan_cooking_progress" : "find_what_to_catch")].joined(separator: "\n")
                }
            }
            func idea(_ kind: Kind) -> String { copy?.core(kind.idea) ?? kind.idea }
            var projects = Array(own.large.prefix(1))
            if let likes = question.likes { projects.append(known[likes] ?? idea(likes)) }
            let rest = Kind.allCases.filter { $0 != question.likes }
            projects += rest.compactMap { known[$0] }
            projects += rest.filter { known[$0] == nil }.map(idea)
            projects += own.large.dropFirst()

            var lines = [copy.map { $0.coreCount("A plan for %1$lld days from %2$@", question.days, question.label(0)) }
                         ?? "Over \(question.days) days from \(question.label(0))"]
            lines += projects.prefix(3).enumerated().map { "\($0.offset + 1) · \($0.element)" }
            let beside = own.small + (omnidex?.small ?? [])
            if !beside.isEmpty {
                lines.append(copy.map { $0.core("Smaller things that fit alongside") + "\n" + beside.prefix(3).joined(separator: "\n") }
                             ?? ("Fits beside it · " + beside.prefix(3).joined(separator: "; ")))
            }
            lines += deadlines(events, question: question, copy: copy)
            lines.append(copy?.core("Check daily tasks first. The daily amounts are a way to divide the work.") ??
                         "Daily things first · plan_before_reset. A daily share is arithmetic, not a promise.")
            if !missing.isEmpty {
                lines.append(copy.map { passage in
                    passage.core("These references didn’t load: %@. The missing counts are unknown.",
                                 missing.map { passage.core($0) }.joined(separator: ", "))
                } ?? "Unavailable now · \(missing.joined(separator: ", ")). Missing is not zero.")
            }
            lines.append("Miracle Parade · " + ReferenceTable.source("upgrades").absoluteString)
            return lines.joined(separator: "\n")
        }
        return (report(nil), showPlayer ? PlayerPassage.render { report($0) } : nil)
    }
}

extension CatalogueReader {
    /// The same fixed public table powers the Almanac and Sprout's house answer.
    public func houseGuide(language: String) async throws -> (houses: [BiggerProject.House], savedAt: Date?) {
        let (table, savedAt) = try await houseTable(language: language)
        return (BiggerProject.houses(table, language: language), savedAt)
    }

    func houseTable(language: String) async throws -> (CatalogueValue, Date?) {
        try await wholeTable(CatalogueValue.self, path: "datasets/upgrades", route: "datasets", language: language)
    }

    /// Nil when the name is no house. The search keeps its other results when only this table can't be read.
    public func houseAnswer(_ query: String, language: String) async throws -> String? {
        do {
            let (table, _) = try await houseTable(language: language)
            let lines = BiggerProject.houseLines(table, asked: query, language: language)
            return lines.isEmpty ? nil : (lines + ["Source: https://miracleparade.com/data/upgrades"]).joined(separator: "\n")
        } catch {
            try Task.checkCancellation()
            return nil
        }
    }
}
