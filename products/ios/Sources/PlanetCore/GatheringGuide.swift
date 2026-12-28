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

    func lists(_ shop: ReferenceTable.FurnitureShop) -> Bool {
        guard id.hasPrefix("furniture.") else { return false }
        return (extra ?? []).contains { fact in
            guard ["How to get", "Obtained from"].contains(fact.label.eng ?? ""),
                  let value = fact.value.eng else { return false }
            switch shop {
            case .giftarium: return value.localizedCaseInsensitiveContains("Giftarium")
            case .glenn: return value == "Glenn's Goods" || value.hasPrefix("Glenn's Goods: ")
            }
        }
    }
}

extension RecipeGuide {
    /// Validate public IDs before a gathering lookup. Personal labels have no public acquisition record.
    public static func isGatheringItemID(_ id: String) -> Bool {
        id.range(of: #"^(forage|item|recipe|clothing|furniture|crop|critter|currency|material)\.[0-9]{1,24}\z"#,
                 options: .regularExpression) != nil
    }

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
        let itemIDs = Set(packing.gaps.flatMap { $0.slot.gatheringChoices.map(\.id) }.filter(Self.isGatheringItemID))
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
            // A full ingredient group can hold dozens of items. Show the card's own examples and count the rest.
            let more = gap.slot.choices.count - gap.slot.gatheringChoices.count
            let label = "\(gap.goal) · \(gap.remaining) × \(gap.slot.label)" + (more > 0 ? " (\(more) more items fit)" : "")
            var byPlace: [String: [RecipeIngredient]] = [:]
            var unplaced: [RecipeIngredient] = []
            for choice in gap.slot.gatheringChoices {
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
        let names = try await placeNames(Set(options.keys), sample: sample)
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

    /// Compare desired final quantities with one planet's saved ingredient and exact-grade counts.
    /// Keep a count that needs checking distinct from a definite shortage.
    public func gathering(targets: [String: Int], in plan: PlayGoals, sample: Bool = false,
                          names: [String: String] = [:]) async throws -> String {
        let now = Date.now
        let targets = targets.filter { Self.isGatheringItemID($0.key) && $0.value > 0 }
        var savedLinks: [String: Set<String>] = [:]
        for stack in plan.cropBag {
            if let id = stack.catalogueItemID, targets[id] != nil { savedLinks[id, default: []].insert(stack.itemID) }
        }
        for goal in plan.goals {
            for (id, grade) in goal.marketIDs ?? [:] where targets[id] != nil {
                savedLinks[id, default: []].insert(grade)
            }
        }
        let unresolved = Set(targets.keys.filter { savedLinks[$0]?.count != 1 })
        let lookedUp: [String: String]?
        if sample || plan.cropBag.isEmpty { lookedUp = nil }
        else { lookedUp = try await reader.marketIDs(for: unresolved) }
        var counts: [String: BagCrop] = [:]
        var pending: Set<String> = []
        var needsName: Set<String> = []
        for (id, target) in targets {
            let saved = savedLinks[id]
            let marketID = saved?.count == 1 ? saved?.first : lookedUp?[id]
            let ingredient = RecipeIngredient(id: id, name: id)
            if let count = plan.count(for: ingredient, marketID: marketID) {
                counts[id] = count
                let name = names[id] ?? count.name
                // An imported ID alone cannot rule out a later gift reported by name.
                if count.quantity > 0, name == nil || name == id, plan.giftReports.contains(where: {
                    $0.timing.hasBegun(by: now) && $0.timing.mayFollow(count.observedAt) && !Self.isGatheringItemID($0.gift)
                }) {
                    needsName.insert(id)
                }
                if !needsName.contains(id), count.quantity >= target,
                   plan.countWarning(count, ingredientID: id, ingredientName: name, at: now) == nil { continue }
            }
            pending.insert(id)
        }
        var items: [String: PlaceEntry] = [:]
        var catalogueUnavailable = false
        if !pending.isEmpty {
            if sample {
                items["crop.1"] = PlaceEntry(id: "crop.1", name: .init(eng: "Wheat"),
                                              locations: [.init(id: "sample.field")], extra: nil)
            } else {
                do { items = try await entities(pending) }
                catch {
                    try Task.checkCancellation()
                    catalogueUnavailable = true
                }
            }
        }
        var lines = [sample ? "Sample gathering trip" : "Gathering trip · saved ingredient counts"]
        var stops: [String: (needed: [String], check: [String])] = [:]
        let catalogueItems = items
        async let giftariumRead = furnitureOffers(.giftarium, items: catalogueItems)
        async let glennRead = furnitureOffers(.glenn, items: catalogueItems)
        let (giftarium, glenn) = try await (giftariumRead, glennRead)
        var voucherPieces: [(price: Int, quantity: Int, unchecked: Bool)] = []
        for (id, target) in targets.sorted(by: { $0.key < $1.key }) {
            let item = items[id]
            let count = counts[id]
            let name = item?.name?.eng ?? names[id] ?? count?.name ?? id
            let label = name == id ? id : "\(name) [\(id)]"
            var shortage: Int?
            if let count {
                let evidence = "\(count.quantity) counted · \(count.sourceLabel) · \(count.observedAt.ISO8601Format())"
                if let warning = plan.countWarning(count, ingredientID: id, ingredientName: name, at: now) {
                    lines.append("\(label) · target \(target) · \(evidence) · \(warning)")
                } else if needsName.contains(id), name == id {
                    lines.append("\(label) · target \(target) · \(evidence) · Check the item name against the later gift before using this count.")
                } else {
                    let short = max(0, target - max(0, count.quantity))
                    lines.append("\(label) · target \(target) · \(evidence) · \(short == 0 ? "covered by saved count" : "gather \(short)")")
                    shortage = short
                }
            } else {
                lines.append("\(label) · target \(target) · No saved count. Check bag first.")
            }
            guard pending.contains(id), shortage != 0 else { continue }
            let methods = item?.methods ?? []
            if !methods.isEmpty { lines.append("  " + methods.joined(separator: " · ")) }
            if let offer = giftarium?[id] {
                voucherPieces.append((price: offer.unitPrice, quantity: shortage ?? target, unchecked: shortage == nil))
                lines.append("  Giftarium · \(offer.unitPrice) Omni-Vouchers each")
            }
            if let offer = glenn?[id] {
                var price = "  Glenn’s Goods · \(offer.unitPrice) Dough each if the offer is open"
                if let level = offer.level, level > 0 { price += " · Shop level \(level)" }
                if let limit = offer.limit, limit > 0 { price += " · \(limit) per purchase" }
                lines.append(price)
            }
            let locations = Set((item?.locations ?? []).map(\.id)).subtracting([""])
            if locations.isEmpty && methods.isEmpty && !catalogueUnavailable {
                lines.append("  The catalogue has no recorded acquisition clue for this item.")
            }
            for place in locations {
                if let shortage {
                    stops[place, default: ([], [])].needed.append("Gather \(shortage) · \(label)")
                } else {
                    stops[place, default: ([], [])].check.append("Check bag first · \(label)")
                }
            }
        }
        if !voucherPieces.isEmpty {
            lines.append("Giftarium prices · \(ReferenceTable.source("neighbor-services").absoluteString)")
        }
        if let total = voucherTotal(voucherPieces) {
            if total.known > 0 { lines.append("Giftarium · \(total.known) Omni-Vouchers for recorded shortages.") }
            if total.checkedAndUnchecked > total.known {
                lines.append("Giftarium · \(total.checkedAndUnchecked) Omni-Vouchers if the unchecked pieces are missing.")
            }
        }
        if glenn?.isEmpty == false {
            lines.append("Glenn’s Goods offers · \(ReferenceTable.source("shops").absoluteString)")
            lines.append("Check temporary Glenn’s Goods offers in game before finishing a Vignette.")
        }
        if giftarium == nil || glenn == nil { lines.append("Some published shop prices could not be read.") }
        if catalogueUnavailable { lines.append("Miracle Parade is unavailable. The saved bag comparison still applies.") }
        if !stops.isEmpty {
            let names = try await placeNames(Set(stops.keys), sample: sample)
            lines.append(sample ? "Possible sample stops" : "Possible stops · Miracle Parade")
            for (id, items) in stops.sorted(by: { a, b in
                if a.value.needed.count != b.value.needed.count { return a.value.needed.count > b.value.needed.count }
                if a.value.check.count != b.value.check.count { return a.value.check.count > b.value.check.count }
                return a.key < b.key
            }) {
                lines.append(names[id] ?? id)
                lines += items.needed + items.check
            }
        }
        if !sample && !pending.isEmpty && !catalogueUnavailable {
            lines.append("Acquisition clues and possible stops from Miracle Parade.")
        }
        lines.append("Check access and availability in game. Counts describe what was saved at the time shown.")
        return lines.joined(separator: "\n")
    }

    private func furnitureOffers(_ shop: ReferenceTable.FurnitureShop,
                                 items: [String: PlaceEntry]) async throws -> [String: ReferenceTable.FurnitureOffer]? {
        let ids = Set(items.values.filter { $0.lists(shop) }.map(\.id))
        guard !ids.isEmpty else { return [:] }
        do {
            let table = try await reader.referenceTable(shop.dataset)
            return table.furnitureOffers(at: shop, ids: ids)
        } catch {
            try Task.checkCancellation()
            return nil
        }
    }

    private func voucherTotal(_ pieces: [(price: Int, quantity: Int, unchecked: Bool)]) -> (known: Int, checkedAndUnchecked: Int)? {
        var known = 0
        var combined = 0
        for piece in pieces {
            let (amount, overflow) = piece.price.multipliedReportingOverflow(by: piece.quantity)
            let (total, totalOverflow) = combined.addingReportingOverflow(amount)
            guard !overflow, !totalOverflow else { return nil }
            combined = total
            if !piece.unchecked { known += amount }
        }
        return (known, combined)
    }

    private func placeNames(_ ids: Set<String>, sample: Bool) async throws -> [String: String] {
        if sample { return ["sample.field": "Sample wheat field"] }
        let publicIDs = ids.filter {
            $0.range(of: #"^(planetoid|islet)\.[a-z0-9-]{1,120}\z"#, options: .regularExpression) != nil
        }
        do {
            return try await entities(publicIDs).compactMapValues { $0.name?.eng }
        } catch {
            try Task.checkCancellation()
            // The item lookup still established which options share a location ID.
            return [:]
        }
    }
}
