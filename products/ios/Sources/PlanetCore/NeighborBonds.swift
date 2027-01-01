import Foundation

/// A read-only comparison. Card favor can guide a check and name its own next unlock, but only a reported Bond supplies a gap.
public enum NeighborBonds {
    private static let bff = 8
    public static let friendshipFlowerGuide = URL(string: "https://tooltip.gg/petit-planet/tutorials/neighbor-interactions/")!

    /// Give care advice only from a Bond reading. The flower's stage is visible in the game.
    public static func friendshipFlowerAdvice(bond: Int?, copy: AdviceLanguage) -> String? {
        guard bond == bff else { return nil }
        return copy.core("At Bond 8, look for the Friendship Flower quest. Chat or give a gift to water the flower. Open its details to see watering and days in bloom.")
    }
    private static let growth = "Bond grows from chats, one gift a day and requests"
    private static func key(_ name: String) -> String { RecipeGuide.catalogueNameKey(name) }

    fileprivate struct Gift: Sendable {
        let name: String
        let owned: Bool
        let matches: Bool
    }

    public struct Answer: Sendable {
        public let context: [String]
        public let recommendation: String
        public let residents: [Resident]
        public let unmatched: [String]
        public let sources: [String]
        fileprivate var byVisit = false

        /// Keep catalogue order in chat and put the recommended visit first on the page.
        public var text: String {
            (context + [recommendation] + residents.map(\.line) + unmatched + sources).joined(separator: "\n")
        }

        public var visitOrder: [Resident] {
            if byVisit {
                return residents.sorted {
                    if $0.listed != $1.listed { return $0.listed }
                    return ($0.visit?.reportedAt ?? .distantPast) < ($1.visit?.reportedAt ?? .distantPast)
                }
            }
            return residents.sorted { $0.priority > $1.priority }
        }
    }

    public struct Resident: Sendable {
        public let name: String
        public let favor: Int?
        public let bond: Int?
        let visit: ReportedVisit?
        let listed: Bool
        fileprivate let showsNextFavor: Bool
        fileprivate let gifts: [Gift]
        public let details: [String]
        fileprivate var line: String { ([name] + details).joined(separator: " · ") }

        fileprivate var priority: (Int, Int) {
            guard listed, gifts.contains(where: { !$0.owned }) else { return (0, 0) }
            if let bond { return (2, bond) }
            return (1, favor ?? -1)
        }
    }

    static func aliases(_ value: CatalogueValue?) -> Set<String> {
        let names = value?.object?.values.compactMap(\.label) ?? [value?.label].compactMap { $0 }
        return Set(names.map(key))
    }

    private static func gift(_ row: CatalogueValue?, kind: String, language: String, target: String,
                             plan: PlayGoals?, now: Date) -> Gift? {
        guard let items = row?[kind]?.array, items.count == 1, let item = items.first,
              let id = item["ref"]?.label, let name = item["name"]?.localized(language) else { return nil }
        var names = aliases(item["name"])
        for label in aliases(item["name"]) {
            if let colon = label.firstIndex(of: ":") {
                names.insert(key(String(label[label.index(after: colon)...])))
            }
        }
        let matches = !target.isEmpty && (target == id || names.contains { $0.contains(target) })
        let owned: Bool
        if kind == "recipe" {
            let mark = plan?.recipeBookEntries.first { $0.recipeID == id }
            let note = plan?.recipeCollectionEntry(named: "", recipeID: id) ?? plan?.collectionNotes.first {
                $0.category == .dishes && $0.linkedID == nil && names.contains(key($0.name))
            }
            owned = PlayGoals.recipeKnowledge(mark, legacy: note, at: now) == .learned
        } else {
            owned = plan?.collectionNotes.contains { note in
                note.category == .clothing && note.state == .discovered && (note.screenshotCapturedAt ?? note.reportedAt) <= now &&
                    (note.linkedID == id || (note.linkedID == nil && names.contains(key(note.name))))
            } == true
        }
        return Gift(name: name, owned: owned, matches: matches)
    }

    private static func suggestion(_ rows: [Resident], target: String, neglected: Bool, copy: AdviceLanguage) -> String {
        let listed = rows.filter(\.listed)
        if !target.isEmpty {
            let matches = listed.flatMap { row in row.gifts.filter(\.matches).map { (row.name, $0) } }
            guard let (name, gift) = matches.first else { return copy.core("No matching reward listed here. Check the name.") }
            guard matches.count == 1 else { return copy.core("Which reward? %@", copy.names(matches.map { $0.1.name })) }
            return gift.owned ? copy.core("You already recorded %@ from %@.", gift.name, name) : copy.core("%@ · %@ at Bond 8. Check ownership in game.", name, gift.name)
        }
        if listed.isEmpty {
            return rows.contains(where: \.showsNextFavor)
                ? copy.core("The Bond table lists nobody here. See what follows the favor level on the Card.")
                : copy.core("Check Starcove for unlocks. No listed route to compare here.")
        }
        if neglected, let first = listed.min(by: { ($0.visit?.reportedAt ?? .distantPast) < ($1.visit?.reportedAt ?? .distantPast) }) {
            return first.name + (first.visit == nil ? copy.core(" · No saved visit. Check when you last saw them.") : copy.core(" · Oldest last recorded visit."))
        }
        guard let first = listed.max(by: { $0.priority < $1.priority }), first.priority.0 > 0 else {
            return copy.core("No outstanding listed reward to compare. Try a visit or check the game for more.")
        }
        if let level = first.bond {
            if level >= bff { return first.name + copy.core(" · Already at the listed BFF level. Check the unconfirmed gifts in game.") }
            return copy.core("%@ · Fewest levels to BFF among reported Bonds with a reward to check. %@ left to Bond 8.", first.name, bff - level)
        }
        let reason = first.favor == nil ? "" : copy.core("Highest displayed favor. ")
        return copy.core("Check %@ first in Starcove.", first.name) + " " + reason + copy.core("No reported Bond levels to compare.")
    }

    public static func answer(neighbor: String?, reward: String?, neglected: Bool, progress: [MoveInProgress],
                              later: Bool, language: String, readings: [PlanetReading], plan: PlayGoals?,
                              reader: CatalogueReader, now: Date) async throws -> String {
        try await compare(neighbor: neighbor, reward: reward, neglected: neglected, progress: progress,
                          later: later, language: language, readings: readings, plan: plan, reader: reader, now: now).text
    }

    public static func compare(neighbor: String? = nil, reward: String? = nil, neglected: Bool = false,
                               progress: [MoveInProgress] = [], later: Bool = false, language: String,
                               readings: [PlanetReading], plan: PlayGoals?, reader: CatalogueReader,
                               now: Date = .now, copy: AdviceLanguage = .tool) async throws -> Answer {
        guard CatalogueReader.languageCodes.contains(language), progress.allSatisfy({ $0.valid(at: now) && $0.bond != nil }) else {
            throw CatalogueReader.Failure.invalidQuery
        }
        let (tables, sources) = try await catalogue(reader)
        return try render(neighbor: neighbor, reward: reward, neglected: neglected, progress: progress, later: later,
                          language: language, readings: readings, plan: plan, tables: tables, sources: sources, now: now, copy: copy)
    }

    public static func report(neighbor: String?, reward: String?, neglected: Bool, progress: [MoveInProgress],
                              later: Bool, language: String, readings: [PlanetReading], plan: PlayGoals?,
                              reader: CatalogueReader, now: Date, showPlayer: Bool) async throws -> (text: String, display: String?) {
        guard CatalogueReader.languageCodes.contains(language), progress.allSatisfy({ $0.valid(at: now) && $0.bond != nil }) else {
            throw CatalogueReader.Failure.invalidQuery
        }
        let (tables, sources) = try await catalogue(reader)
        func text(_ copy: AdviceLanguage) throws -> String {
            try render(neighbor: neighbor, reward: reward, neglected: neglected, progress: progress, later: later,
                       language: language, readings: readings, plan: plan, tables: tables, sources: sources, now: now, copy: copy).text
        }
        let player = showPlayer ? PlayerPassage.begin() : nil
        return (try text(.tool), try player.flatMap { try $0.finish(text(.passage($0))) })
    }

    private static func catalogue(_ reader: CatalogueReader) async throws -> ([String: CatalogueValue], [String]) {
        let paths = ["neighbor", "datasets/bond-levels", "datasets/friendship"]
        return try await NeighborTables.load(paths: paths, langs: CatalogueReader.languageCodes.joined(separator: ","), reader: reader)
    }

    private static func render(neighbor: String?, reward: String?, neglected: Bool, progress: [MoveInProgress],
                               later: Bool, language: String, readings: [PlanetReading], plan: PlayGoals?,
                               tables: [String: CatalogueValue], sources: [String], now: Date, copy: AdviceLanguage) throws -> Answer {
        let roster = PlanetReading.rosterForPlanning(in: readings, at: now)
        let card = roster.card
        let names = card?.roster?.names ?? []
        var lines = ["Miracle Parade · https://miracleparade.com/data/bond-levels",
                     copy.core("Planet Card favor and Bond may use different scales. Check Bond in Starcove.")]
        if let card { lines.append(copy.core("Card · %@ · %@", copy.stamp(card.observedAt), card.roster?.coverage(copy: copy) ?? "")) }
        if let pending = roster.pending { lines.append(copy.core("Later Card excluded · %@", copy.stamp(pending))) }
        // Without a roster, compare the Neighbors the player gave a level for, or everyone the table lists gifts for.
        let player = plan ?? PlayGoals()
        let savedNames = player.bondReports.map(\.neighbor) + player.snowfallReports.filter { $0.bondLevel != nil }.map(\.neighbor)
            + (player.moveInReports ?? []).filter { $0.bond != nil }.map(\.neighbor)
        let told = progress.map(\.neighbor) + savedNames
        let everyone = names.isEmpty && neighbor == nil
        let guideOnly = everyone && told.isEmpty
        let wanted = neighbor.map { [$0] } ?? (names + told)
        let wantedKeys = Set(wanted.map(key))
        func unknown(_ name: String, note: String) throws -> String {
            let supplied = progress.filter { key($0.neighbor) == key(name) }
            guard supplied.count <= 1 else { throw CatalogueReader.Failure.invalidQuery }
            let bond = player.bondReading(for: [name], supplied: supplied, now: now)
            return "\(name) · \(note) · " + (bond?.report(copy: copy) ?? copy.core("Bond unknown"))
        }
        guard let people = tables["neighbor"]?.array, !people.isEmpty else {
            var seen = Set<String>()
            let retained = try wanted.filter { seen.insert(key($0)).inserted }.map {
                try unknown($0, note: copy.core("Public unlocks unavailable."))
            }
            return Answer(context: lines, recommendation: copy.core("Public tables unavailable. Try again later."),
                          residents: [], unmatched: retained, sources: sources)
        }
        let facts = NeighborTables(tables: tables, language: language)
        if neighbor != nil { lines.append(copy.core(growth + ". No source says how much each one adds.")) }
        let target = key(reward ?? "")
        var rows: [Resident] = []
        var used = Set<String>()
        for person in people {
            guard let id = person["id"]?.label, let name = person["name"]?.localized(language) else { continue }
            var keys = aliases(person["name"])
            keys.insert(key(id))
            if let slug = person["slug"]?.label { keys.insert(key(slug)) }
            let shown = names.filter { keys.contains(key($0)) }
            guard !keys.isDisjoint(with: wantedKeys) ||
                    (guideOnly && !facts.rows("bond-levels", "bff-gifts", id: id).isEmpty) else { continue }
            used.formUnion(keys)
            let favor = shown.count == 1 ? card?.roster?.favorLevel(for: shown[0]) : nil
            let supplied = progress.filter { keys.contains(key($0.neighbor)) }
            guard supplied.count <= 1 else { throw CatalogueReader.Failure.invalidQuery }
            let bond = player.bondReading(for: keys, supplied: supplied, now: now)
            let level = bond?.level
            let visit = plan?.visits.filter { $0.reportedAt <= now && keys.contains(key($0.name)) }
                .max { $0.reportedAt < $1.reportedAt }
            var text = [copy.core("Favor %@", favor.map(copy.number) ?? copy.core("unknown")), bond?.report(copy: copy) ?? copy.core("Bond unknown")]
            if neglected { text.append(visit.map { copy.core("Last visit %@", copy.isTool ? $0.dateLabel : copy.stamp($0.reportedAt)) } ?? copy.core("No saved visit")) }
            let memos = facts.rows("bond-levels", "bond-memos", id: id)
            let rewards = facts.rows("bond-levels", "bff-gifts", id: id)
            let listed = !memos.isEmpty || !rewards.isEmpty
            // A comparison stays short. The next unlock answers for one person, or where the Bond table has nothing.
            let next = neighbor != nil || !listed ? nextFavor(after: favor, id: id, staff: person["role"]?.string == "npc", facts: facts, copy: copy) : []
            var gifts: [Gift] = []
            if !listed {
                text.append(copy.core("No rows listed for this person in the Bond table.") + (next.isEmpty ? " " + copy.core("Check in game for unlocks.") : ""))
            } else {
                text.append(requirements(memos, level: level, language: language, later: later, copy: copy))
                if let advice = friendshipFlowerAdvice(bond: level, copy: copy) {
                    text.append(advice)
                    text.append(friendshipFlowerGuide.absoluteString)
                }
                let giftRow = rewards.count == 1 ? rewards.first : nil
                for (kind, title) in [("outfit", "BFF outfit"), ("recipe", "Secret Recipe")] {
                    guard let gift = gift(giftRow, kind: kind, language: language, target: target, plan: plan, now: now) else {
                        text.append(copy.core("%@ not listed", copy.core(title)))
                        continue
                    }
                    gifts.append(gift)
                    let gap = level.map { copy.coreCount("%1$lld levels left", max(0, bff - $0)) } ?? copy.core("gap unknown")
                    text.append(copy.core("%@ · %@ · Bond 8 · %@ · %@", copy.core(title), gift.name, gap, gift.owned ? copy.core("owned") : copy.core("ownership unknown")))
                }
            }
            text += next
            rows.append(Resident(name: name, favor: favor, bond: level, visit: visit, listed: listed, showsNextFavor: !next.isEmpty,
                                 gifts: gifts, details: guideOnly ? gifts.map(\.name) : text))
        }
        let recommendation: String
        var unmatched: [String] = []
        if neighbor != nil && rows.count > 1 {
            recommendation = copy.core("Which Neighbor? %@", copy.names(rows.map(\.name)))
            rows = []
        } else if guideOnly {
            lines.append(copy.core("No saved roster. These gifts come at Bond 8. No source rates anyone as harder to befriend: %@, and each level waits for that Neighbor’s own Bond Memo.", copy.core(growth)))
            recommendation = target.isEmpty ? copy.core("Pick by the outfit or dish you like. Bond levels you know can find the quickest one.")
                : suggestion(rows, target: target, neglected: false, copy: copy)
        } else {
            recommendation = suggestion(rows, target: target, neglected: neglected, copy: copy)
            for name in wanted where used.insert(key(name)).inserted {
                unmatched.append(try unknown(name, note: copy.core("No matching catalogue name. Check Bond and unlocks in game.")))
            }
        }
        return Answer(context: lines, recommendation: recommendation, residents: rows, unmatched: unmatched,
                      sources: sources.filter { $0.hasPrefix("Saved reference") }, byVisit: neglected)
    }

    /// What the published favor list and this Neighbor's own perks add after the level on the Card.
    private static func nextFavor(after level: Int?, id: String, staff: Bool, facts: NeighborTables, copy: AdviceLanguage) -> [String] {
        let ladder = facts.section("friendship", "favor-levels")
        guard let level, !ladder.isEmpty else { return [] }
        var lines: [String] = []
        if let step = ladder.first(where: { $0["level"]?.whole == level + 1 }) {
            let words = [step["stage"]?.localized(facts.language), step["unlocks"]?.localized(facts.language)].compactMap { $0 }
            lines.append(([copy.core("Next favor %@", level + 1)] + words).joined(separator: " · "))
        } else {
            lines.append(copy.core("The favor list ends at this level."))
        }
        let perks = facts.rows("friendship", "perks", id: id).compactMap { row -> (Int, String)? in
            guard let number = row["level"]?.whole, number > level else { return nil }
            let words = [row["perk"]?.localized(facts.language), row["effect"]?.localized(facts.language)].compactMap { $0 }
            return words.isEmpty ? nil : (number, copy.core("Own perk at %@ · %@", number, words.joined(separator: " · ")))
        }.sorted { $0.0 < $1.0 }
        lines += perks.map { $0.1 }
        if staff { lines.append(copy.core("The favor list describes Neighbors in general. Planet staff may differ, so check in game.")) }
        return lines
    }

    private static func requirements(_ rows: [CatalogueValue], level: Int?, language: String, later: Bool, copy: AdviceLanguage) -> String {
        guard let level else { return copy.core("Check Bond for the next requirement.") }
        guard level < bff else { return copy.core("Check the BFF gifts in game.") }
        let steps = rows.compactMap { row -> (Int, String)? in
            guard let number = row["level"]?.whole, number > level, number <= bff, later || number == level + 1,
                  let title = row["memo"]?.localized(language) else { return nil }
            let kind = number == 2 ? copy.core("Starsea encounter") : copy.core("Bond Memo")
            return (number, copy.core("Bond %@ %@ · %@", number, kind, title))
        }.sorted { $0.0 < $1.0 }
        var result = steps.map { $0.1 }
        if steps.first?.0 != level + 1 { result.insert(copy.core("Next requirement not listed"), at: 0) }
        return result.joined(separator: " · ")
    }
}
