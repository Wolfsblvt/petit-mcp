import Foundation

/// Possible stops for the slots left open after allocating a single bag across recipes and gifts.
public struct GatheringGuide: Sendable {
    public struct Stop: Identifiable, Sendable {
        public let id: String
        public let name: String
        public let options: [String]
    }

    public let stops: [Stop]
    public let shopping: Shopping?
    public let otherClues: [String]
    public let source: String
    public let reminder = "Check your bag first. Each line is a gap in the recorded counts. Choose among alternatives for the same slot. Check access and availability in game."

    public var report: String {
        var lines = [source, reminder]
        if let shopping { lines += [shopping.title] + shopping.lines + [shopping.reminder] }
        for stop in stops {
            lines.append(stop.name)
            lines += stop.options
        }
        if !otherClues.isEmpty { lines += ["Other sources and items to check"] + otherClues }
        return lines.joined(separator: "\n")
    }

    /// One subtotal across the packed goals, independent of how many places offer each item.
    public struct Shopping: Sendable {
        public let lines: [String]
        public let subtotal: Int
        public var title: String { "Glenn’s Goods · \(subtotal) Dough estimate" }
        public let reminder = "Only the items listed here are priced. Confirm grades, prices and stock in game."
        fileprivate let included: Set<Int>

        fileprivate init?(gaps: [RecipePacking.Gap], items: [String: PlaceEntry]) {
            var quantities: [String: Int] = [:]
            var included = Set<Int>()
            for (index, gap) in gaps.enumerated() {
                let slot = gap.slot
                guard !slot.partial, slot.requiresGradeCheck != true, slot.choices.count == 1,
                      let id = slot.choices.first?.id, items[id]?.purchasePrice != nil else { continue }
                let (count, overflow) = quantities[id, default: 0].addingReportingOverflow(gap.remaining)
                guard !overflow else { return nil }
                quantities[id] = count
                included.insert(index)
            }
            guard !quantities.isEmpty else { return nil }
            var lines: [String] = []
            var total = 0
            for (id, count) in quantities.sorted(by: { $0.key < $1.key }) {
                guard let item = items[id], let price = item.purchasePrice else { return nil }
                let (cost, overflow) = count.multipliedReportingOverflow(by: price)
                let (sum, sumOverflow) = total.addingReportingOverflow(cost)
                guard !overflow, !sumOverflow else { return nil }
                total = sum
                let unit = count > 1 ? " at \(price) Dough each" : ""
                lines.append("\(count) × \(item.name?.eng ?? id)\(unit) · \(cost) Dough")
            }
            self.lines = lines
            self.subtotal = total
            self.included = included
        }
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

    var purchasePrice: Int? {
        let prices = Set((extra ?? []).compactMap { fact -> Int? in
            guard fact.label.eng == "How to get", let clue = fact.value.eng,
                  let price = clue.wholeMatch(of: /Glenn's Goods: ([1-9][0-9]*) Dough/) else { return nil }
            return Int(price.1)
        })
        return prices.count == 1 ? prices.first : nil
    }

    var methods: [String] {
        (extra ?? []).compactMap { fact in
            guard let label = fact.label.eng, let value = fact.value.eng, !value.isEmpty else { return nil }
            if label == "How to get" { return value }
            guard ["Grows on", "Picked from", "Grown from", "Obtained from", "Found in"].contains(label) else { return nil }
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
        // Several grades can grow from the same seed. Show that clue once per slot.
        func summary(_ choices: [RecipeIngredient]) -> String {
            let groups = Dictionary(grouping: choices) { item in
                items[item.id]?.methods.joined(separator: " · ") ?? ""
            }
            return groups.keys.sorted().map { method in
                let names = (groups[method] ?? []).map(\.name).joined(separator: " or ")
                return method.isEmpty ? names : names + " (" + method + ")"
            }.joined(separator: " or ")
        }
        var options: [String: [String]] = [:]
        var other: [String] = []
        let shopping = GatheringGuide.Shopping(gaps: packing.gaps, items: items)
        for (index, gap) in packing.gaps.enumerated() {
            let label = "\(gap.goal) · \(gap.remaining) × \(gap.slot.label)"
            var byPlace: [String: [RecipeIngredient]] = [:]
            var unplaced: [RecipeIngredient] = []
            for choice in gap.slot.choices {
                let entry = items[choice.id]
                let locations = Set((entry?.locations ?? []).map(\.id))
                if locations.isEmpty { unplaced.append(choice) }
                for id in locations { byPlace[id, default: []].append(choice) }
            }
            for (id, clues) in byPlace {
                let description = summary(clues)
                options[id, default: []].append(description == gap.slot.label ? label : label + " — " + description)
            }
            if !unplaced.isEmpty, shopping?.included.contains(index) != true {
                other.append(label + " — " + summary(unplaced))
            }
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
        var stops: [GatheringGuide.Stop] = []
        for (id, lines) in options {
            stops.append(GatheringGuide.Stop(id: id, name: names[id] ?? id, options: lines))
        }
        stops.sort { a, b in
            if a.options.count != b.options.count { return a.options.count > b.options.count }
            return a.id < b.id
        }
        return GatheringGuide(stops: stops, shopping: shopping, otherClues: other,
                              source: sample ? "Sample gathering places" : "Miracle Parade · possible locations")
    }
}
