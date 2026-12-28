import Foundation

/// A read-only comparison. Card favor can guide a check, but only a reported Bond supplies a gap.
public enum NeighborBonds {
    private static let bff = 8
    private static func key(_ name: String) -> String { RecipeGuide.catalogueNameKey(name) }

    private struct Gift {
        let name: String
        let owned: Bool
        let matches: Bool
    }

    private struct Resident {
        let name: String
        let favor: Int?
        let bond: Int?
        let visit: ReportedVisit?
        let listed: Bool
        let gifts: [Gift]
        let text: String
    }

    private static func aliases(_ value: CatalogueValue?) -> Set<String> {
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

    private static func suggestion(_ rows: [Resident], target: String, neglected: Bool) -> String {
        let listed = rows.filter(\.listed)
        if !target.isEmpty {
            let matches = listed.flatMap { row in row.gifts.filter(\.matches).map { (row.name, $0) } }
            guard let (name, gift) = matches.first else { return "No matching reward listed here. Check the name." }
            guard matches.count == 1 else { return "Which reward? " + matches.map { $0.1.name }.joined(separator: ", ") }
            return gift.owned ? "You already recorded \(gift.name) from \(name)." : "\(name) · \(gift.name) at Bond 8. Check ownership in game."
        }
        if listed.isEmpty { return "Check Starcove for unlocks. No listed route to compare here." }
        if neglected, let first = listed.min(by: { ($0.visit?.reportedAt ?? .distantPast) < ($1.visit?.reportedAt ?? .distantPast) }) {
            return first.name + (first.visit == nil ? " · No saved visit. Check when you last saw them." : " · Oldest last recorded visit.")
        }
        let eligible = listed.filter { $0.gifts.contains { !$0.owned } }
        if let first = eligible.max(by: { ($0.bond ?? -1) < ($1.bond ?? -1) }), let level = first.bond {
            if level >= bff { return first.name + " · Already at the listed BFF level. Check the unconfirmed gifts in game." }
            return "\(first.name) · Fewest levels to BFF among reported Bonds with a reward to check. \(bff - level) left to Bond 8."
        }
        guard let first = eligible.max(by: { ($0.favor ?? -1) < ($1.favor ?? -1) }) else {
            return "No outstanding listed reward to compare. Try a visit or check the game for more."
        }
        let reason = first.favor == nil ? "" : "Highest displayed favor. "
        return "Check \(first.name) first in Starcove. \(reason)No reported Bond levels to compare."
    }

    public static func answer(neighbor: String?, reward: String?, neglected: Bool, progress: [MoveInProgress],
                              later: Bool, language: String, readings: [PlanetReading], plan: PlayGoals?,
                              reader: CatalogueReader, now: Date) async throws -> String {
        guard CatalogueReader.languageCodes.contains(language), progress.allSatisfy({ $0.valid(at: now) && $0.bond != nil }) else {
            throw CatalogueReader.Failure.invalidQuery
        }
        let roster = PlanetReading.rosterForPlanning(in: readings, at: now)
        let card = roster.card
        let names = card?.roster?.names ?? []
        var lines = ["Miracle Parade · https://miracleparade.com/data/bond-levels",
                     "Planet Card favor and Bond may use different scales. Check Bond in Starcove."]
        if let card { lines.append("Card · " + card.observedAt.ISO8601Format() + " · " + (card.roster?.coverage ?? "")) }
        if let pending = roster.pending { lines.append("Later Card excluded · " + pending.ISO8601Format()) }
        // Without a roster, compare the Neighbors the player gave a level for, or everyone the table lists gifts for.
        let everyone = names.isEmpty && neighbor == nil
        let told = Set(progress.map { key($0.neighbor) })
        let paths = ["neighbor", "datasets/bond-levels"]
        let (tables, sources) = try await NeighborTables.load(paths: paths, langs: CatalogueReader.languageCodes.joined(separator: ","), reader: reader)
        guard let people = tables["neighbor"]?.array, !people.isEmpty,
              let sections = tables["datasets/bond-levels"]?["sections"]?.array,
              sections.contains(where: { ["bond-memos", "bff-gifts"].contains($0["id"]?.label ?? "") &&
                  $0["rows"]?.array?.isEmpty == false }) else {
            return (lines + ["Public tables unavailable. Try again later."] + sources).joined(separator: "\n")
        }
        let facts = NeighborTables(tables: tables, language: language)
        let saved = plan?.datedMoveInReports(at: now).filter { $0.bond != nil } ?? []
        let target = key(reward ?? "")
        var rows: [Resident] = []
        var used = Set<String>()
        for person in people {
            guard let id = person["id"]?.label, let name = person["name"]?.localized(language) else { continue }
            var keys = aliases(person["name"])
            keys.insert(id)
            if let slug = person["slug"]?.label { keys.insert(key(slug)) }
            let shown = names.filter { keys.contains(key($0)) }
            if let neighbor {
                guard keys.contains(key(neighbor)) else { continue }
            } else if everyone, told.isEmpty {
                guard !facts.rows("bond-levels", "bff-gifts", id: id).isEmpty else { continue }
            } else if everyone {
                guard !keys.isDisjoint(with: told) else { continue }
                used.formUnion(keys)
            } else if shown.isEmpty { continue }
            used.formUnion(shown)
            let favor = shown.count == 1 ? card?.roster?.favorLevel(for: shown[0]) : nil
            let supplied = progress.filter { keys.contains(key($0.neighbor)) }
            guard supplied.count <= 1 else { throw CatalogueReader.Failure.invalidQuery }
            let reports = saved.filter { keys.contains(key($0.neighbor)) } + supplied
            let latest = reports.map(\.observedAt).max()
            let current = reports.filter { $0.observedAt == latest }
            let conflict = Set(current.compactMap(\.bond)).count > 1
            let level: Int? = conflict ? nil : current.first?.bond
            let visit = plan?.visits.filter { $0.reportedAt <= now && keys.contains(key($0.name)) }
                .max { $0.reportedAt < $1.reportedAt }
            var text = [name, "Favor " + (favor.map { String($0) } ?? "unknown"), "Bond " + (level.map { String($0) } ?? "unknown")]
            if conflict { text.append("Conflicting reports. Check Bond in game.") }
            if let latest, !conflict {
                let source = supplied.first?.observedAt == latest ? "Player report" : "Saved report"
                text.append(source + " " + latest.ISO8601Format())
            }
            if neglected { text.append(visit.map { "Last visit " + $0.dateLabel } ?? "No saved visit") }
            let memos = facts.rows("bond-levels", "bond-memos", id: id)
            let rewards = facts.rows("bond-levels", "bff-gifts", id: id)
            let listed = !memos.isEmpty || !rewards.isEmpty
            var gifts: [Gift] = []
            if !listed {
                text.append("No rows listed for this person in the Bond table. Check in game for unlocks.")
            } else {
                text.append(requirements(memos, level: level, language: language, later: later))
                let giftRow = rewards.count == 1 ? rewards.first : nil
                for (kind, title) in [("outfit", "BFF outfit"), ("recipe", "Secret Recipe")] {
                    guard let gift = gift(giftRow, kind: kind, language: language, target: target, plan: plan, now: now) else {
                        text.append(title + " not listed")
                        continue
                    }
                    gifts.append(gift)
                    let gap = level.map { "\(max(0, bff - $0)) levels left" } ?? "gap unknown"
                    text.append("\(title) · \(gift.name) · Bond 8 · \(gap) · " + (gift.owned ? "owned" : "ownership unknown"))
                }
            }
            rows.append(Resident(name: name, favor: favor, bond: level, visit: visit, listed: listed,
                                 gifts: gifts, text: text.joined(separator: " · ")))
        }
        if neighbor != nil && rows.count != 1 {
            let choices = rows.map(\.name).joined(separator: ", ")
            lines.append(choices.isEmpty ? "Check the name against the Neighbor list." : "Which Neighbor? " + choices)
        } else if everyone, told.isEmpty {
            if !target.isEmpty { lines.append(suggestion(rows, target: target, neglected: false)) }
            lines.append("No saved roster. These gifts come at Bond 8. No source rates anyone as harder to befriend: Bond grows from "
                         + "chats, one gift a day and requests, and each level waits for that Neighbor’s own Bond Memo.")
            lines += rows.map { row in ([row.name] + row.gifts.map(\.name)).joined(separator: " · ") }
            lines.append("Pick by the outfit or dish you like. Bond levels you know can find the quickest one.")
        } else {
            lines.append(suggestion(rows, target: target, neglected: neglected))
            lines += rows.map(\.text)
            if neighbor == nil {
                for name in names where !used.contains(name) {
                    let favor = card?.roster?.favorLevel(for: name).map { String($0) } ?? "unknown"
                    lines.append("\(name) · Favor \(favor) · No matching catalogue name. Check the spelling in game.")
                }
                for item in progress where everyone && !used.contains(key(item.neighbor)) {
                    lines.append("\(item.neighbor) · No matching catalogue name. Check the spelling in game.")
                }
            }
        }
        lines += sources.filter { $0.hasPrefix("Saved reference") }
        return lines.joined(separator: "\n")
    }

    private static func requirements(_ rows: [CatalogueValue], level: Int?, language: String, later: Bool) -> String {
        guard let level else { return "Check Bond for the next requirement." }
        guard level < bff else { return "Check the BFF gifts in game." }
        let steps = rows.compactMap { row -> (Int, String)? in
            guard let number = row["level"]?.whole, number > level, number <= bff, later || number == level + 1,
                  let title = row["memo"]?.localized(language) else { return nil }
            let kind = number == 2 ? "Starsea encounter" : "Bond Memo"
            return (number, "Bond \(number) \(kind) · \(title)")
        }.sorted { $0.0 < $1.0 }
        var result = steps.map { $0.1 }
        if steps.first?.0 != level + 1 { result.insert("Next requirement not listed", at: 0) }
        return result.joined(separator: " · ")
    }
}
