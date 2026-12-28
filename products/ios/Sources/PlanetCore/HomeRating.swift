import Foundation

/// Only count what the selected pieces establish. A tier replaces the previous one for the same criterion.
enum HomeRating {
    private struct Tier {
        let needs, points: Int
    }

    private static func largestShare(_ values: [String]) -> Int {
        Dictionary(grouping: values, by: { $0 }).values.map(\.count).max() ?? 0
    }

    static func lines(_ table: CatalogueValue, pieces: [FurniturePiece]?) -> [String] {
        let sections = table["sections"]?.array ?? []
        let criteria = sections.first { $0["id"]?.string == "criteria" }?["rows"]?.array ?? []
        let stars = sections.first { $0["id"]?.string == "star-levels" }?["rows"]?.array ?? []
        let members = pieces ?? []
        let themes = members.compactMap(\.theme)
        let counts = [
            ("Pieces from one set", largestShare(themes)),
            ("Variety of sets", Set(themes).count),
            ("Matching colors", largestShare(members.flatMap(\.colors))),
            ("Matching material", largestShare(members.flatMap(\.materials)))
        ]
        var lines = ["Home Rating · " + ReferenceTable.source("home-rating").absoluteString]
        for (name, count) in counts.prefix(pieces == nil ? 2 : 4) {
            let rows = criteria.filter { $0["criterion"]?.english == name }
            let tiers = rows.compactMap { row -> Tier? in
                guard let check = row["check"]?.english, let threshold = check.range(of: #"^[0-9]+(?= or more)"#, options: .regularExpression),
                      let needs = Int(check[threshold]), case .integer(let points) = row["points"] else { return nil }
                return Tier(needs: needs, points: points)
            }.sorted { $0.needs < $1.needs }
            guard !tiers.isEmpty else { continue }
            if pieces == nil {
                lines.append(name + " · " + tiers.map { "\($0.needs) or more for \($0.points) points" }.joined(separator: ", "))
                continue
            }
            let reached = tiers.filter { $0.needs <= count }.map(\.points).max() ?? 0
            var line = "\(name) · \(count) in this look · \(reached) points"
            if case .integer(let cap) = rows.first?["cap"] { line += " · cap \(cap)" }
            if let next = tiers.first(where: { $0.needs > count }) {
                line += " · next: \(next.needs) for \(next.points) points"
            }
            lines.append(line)
        }
        if lines.count == 1 { lines.append("No readable matching tiers in the table.") }
        guard pieces != nil else { return lines }
        for star in stars {
            guard let name = star["rank"]?.english, case .integer(let score) = star["score"] else { continue }
            var line = "\(name) · \(score) points"
            if let unlocks = star["unlocks"]?.english { line += " · " + unlocks }
            lines.append(line)
        }
        lines.append("If every fitting piece stood in one home. Tiers don’t stack. Style, rarity, decorations, repeats and the rest of the home are uncounted. Check the in-game rating.")
        return lines
    }
}
