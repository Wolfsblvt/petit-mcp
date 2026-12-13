import Foundation

/// Possible stops for the slots left open after allocating a single bag across recipes and gifts.
public struct GatheringGuide: Sendable {
    public struct Stop: Identifiable, Sendable {
        public let id: String
        public let name: String
        public let options: [String]
    }

    public let stops: [Stop]
    public let otherClues: [String]
    public let source: String
    public let reminder = "Check your bag first. Each line is a gap in the recorded counts. Choose among alternatives for the same slot. Check access and availability in game."

    public var report: String {
        var lines = [source, reminder]
        for stop in stops {
            lines.append(stop.name)
            lines += stop.options
        }
        if !otherClues.isEmpty { lines += ["Without a listed stop"] + otherClues }
        return lines.joined(separator: "\n")
    }
}

private struct PlaceEntry: Decodable, Sendable {
    struct Text: Decodable { let eng: String? }
    struct Location: Decodable { let id: String }
    struct Fact: Decodable { let label, value: Text }

    let id: String
    let name: Text?
    let locations: [Location]?
    let extra: [Fact]?

    var methods: [String] {
        (extra ?? []).compactMap { fact in
            guard let label = fact.label.eng, let value = fact.value.eng, !value.isEmpty,
                  ["Grows on", "Picked from", "Grown from", "Obtained from", "Found in"].contains(label) else { return nil }
            return label + " " + value
        }
    }
}

extension RecipeGuide {
    /// Resolve only public IDs. A saved goal can have been imported from another device.
    private func entities(_ ids: Set<String>) async throws -> [String: PlaceEntry] {
        let keys = ids.sorted()
        var entries: [String: PlaceEntry] = [:]
        let pageSize = 50
        for start in stride(from: 0, to: keys.count, by: pageSize) {
            let page = keys.dropFirst(start).prefix(pageSize)
            let rows = try await reader.read([PlaceEntry].self, path: "entities", route: "entities",
                params: [.init(name: "ids", value: page.joined(separator: ","))])
            for row in rows where page.contains(row.id) { entries[row.id] = row }
        }
        return entries
    }

    /// Group interchangeable choices by requirement, so two substitutes never count as two needs.
    public func gathering(for packing: RecipePacking, sample: Bool = false) async throws -> GatheringGuide {
        let itemIDs = Set(packing.gaps.flatMap { $0.slot.choices.map(\.id) }.filter {
            $0.range(of: #"^(forage|item|recipe|clothing|furniture|crop|critter|currency|material)\.[0-9]{1,24}\z"#,
                     options: .regularExpression) != nil
        })
        let items: [String: PlaceEntry]
        if sample {
            let wheat = PlaceEntry(id: "crop.1", name: nil, locations: [.init(id: "sample.field")], extra: nil)
            items = [wheat.id: wheat]
        } else {
            items = try await entities(itemIDs)
        }
        var options: [String: [String]] = [:]
        var other: [String] = []
        for gap in packing.gaps {
            let label = "\(gap.goal) · \(gap.remaining) × \(gap.slot.label)"
            var byPlace: [String: [String]] = [:]
            var unplaced: [String] = []
            for choice in gap.slot.choices {
                let entry = items[choice.id]
                let methods = entry?.methods ?? []
                let clue = ([choice.name] + methods).joined(separator: " · ")
                let locations = Set((entry?.locations ?? []).map(\.id))
                if locations.isEmpty { unplaced.append(clue) }
                for id in locations { byPlace[id, default: []].append(clue) }
            }
            for (id, clues) in byPlace {
                options[id, default: []].append(label + " — " + clues.joined(separator: " or "))
            }
            if !unplaced.isEmpty { other.append(label + " — " + unplaced.joined(separator: " or ")) }
        }
        var names: [String: String] = [:]
        if sample {
            names["sample.field"] = "Sample wheat field"
        } else {
            let ids = Set(options.keys.filter {
                $0.range(of: #"^(planetoid|islet)\.[a-z0-9-]{1,120}\z"#, options: .regularExpression) != nil
            })
            do {
                names = try await entities(ids).compactMapValues { $0.name?.eng }
            } catch {
                try Task.checkCancellation()
                // The first lookup still established which options share a location ID.
            }
        }
        let stops = options.map { GatheringGuide.Stop(id: $0.key, name: names[$0.key] ?? $0.key, options: $0.value) }
            .sorted { a, b in
                a.options.count == b.options.count ? a.id < b.id : a.options.count > b.options.count
            }
        return GatheringGuide(stops: stops, otherClues: other,
                              source: sample ? "Sample gathering places" : "Miracle Parade · possible locations")
    }
}
