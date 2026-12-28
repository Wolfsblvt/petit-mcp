import Foundation

/// Only count what the selected pieces establish. A tier replaces the previous one for the same criterion.
enum HomeRating {
    private struct Tier {
        let needs, points: Int
    }

    private static func largestShare(_ values: [String]) -> Int {
        Dictionary(grouping: values, by: { $0 }).values.map(\.count).max() ?? 0
    }

    /// Everything the evaluator counts, for a player who asks how to raise the rating before naming a style.
    static func rules(_ table: CatalogueValue) -> [String] {
        let sections = table["sections"]?.array ?? []
        let criteria = sections.first { $0["id"]?.string == "criteria" }?["rows"]?.array ?? []
        var names: [String] = []
        var checks: [String: [String]] = [:]
        for row in criteria {
            guard let name = row["criterion"]?.english, let check = row["check"]?.english,
                  case .integer(let points) = row["points"] else { continue }
            if checks[name] == nil {
                names.append(name)
                if case .integer(let cap) = row["cap"] { checks[name] = ["up to \(cap) points"] }
            }
            checks[name, default: []].append("\(check) (\(points))")
        }
        var lines = ["Home Rating · " + ReferenceTable.source("home-rating").absoluteString]
        lines += names.map { name in ([name] + (checks[name] ?? [])).joined(separator: " · ") }
        if names.isEmpty { lines.append("No readable criteria in the table.") }
        lines += starLines(table)
        lines.append("The evaluator looks inside the home. A garden piece doesn’t count. Tiers of one criterion don’t stack. Sprout can’t see what stands in the home. The Home Rating screen shows the current score.")
        return lines
    }

    private static func starLines(_ table: CatalogueValue) -> [String] {
        let stars = table["sections"]?.array?.first { $0["id"]?.string == "star-levels" }?["rows"]?.array ?? []
        return stars.compactMap { star in
            guard let name = star["rank"]?.english, case .integer(let score) = star["score"] else { return nil }
            return "\(name) · \(score) points" + (star["unlocks"]?.english.map { " · " + $0 } ?? "")
        }
    }

    static func lines(_ table: CatalogueValue, pieces: [FurniturePiece]) -> [String] {
        let members = pieces.filter { $0.place != "garden" }
        let sections = table["sections"]?.array ?? []
        let criteria = sections.first { $0["id"]?.string == "criteria" }?["rows"]?.array ?? []
        let themes = members.compactMap(\.theme)
        let counts = [
            ("Pieces from one set", largestShare(themes)),
            ("Variety of sets", Set(themes).count),
            ("Matching colors", largestShare(members.flatMap(\.colors))),
            ("Matching material", largestShare(members.flatMap(\.materials)))
        ]
        var lines = ["Home Rating · " + ReferenceTable.source("home-rating").absoluteString]
        for (name, count) in counts {
            let rows = criteria.filter { $0["criterion"]?.english == name }
            let tiers = rows.compactMap { row -> Tier? in
                guard let check = row["check"]?.english, let threshold = check.range(of: #"\b[0-9]+(?= or more)"#, options: .regularExpression),
                      let needs = Int(check[threshold]), case .integer(let points) = row["points"] else { return nil }
                return Tier(needs: needs, points: points)
            }.sorted { $0.needs < $1.needs }
            guard !tiers.isEmpty else { continue }
            let reached = tiers.filter { $0.needs <= count }.map(\.points).max() ?? 0
            var line = "\(name) · \(count) in this look · \(reached) points"
            if case .integer(let cap) = rows.first?["cap"] { line += " · cap \(cap)" }
            if let next = tiers.first(where: { $0.needs > count }) {
                line += " · next: \(next.needs) for \(next.points) points"
            }
            lines.append(line)
        }
        if lines.count == 1 { lines.append("No readable matching tiers in the table.") }
        lines += starLines(table)
        if members.count < pieces.count { lines.append("Garden pieces not counted · \(pieces.count - members.count)") }
        lines.append("If every fitting piece stood inside one home. Tiers don’t stack. Style, rarity, decorations, repeats and the rest of the home are uncounted. Check the in-game rating.")
        return lines
    }
}
