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
    public let reminder: String
    private let copy: AdviceLanguage

    init(stops: [Stop], shopping: Shopping?, otherClues: [String], source: String, copy: AdviceLanguage) {
        self.stops = stops
        self.shopping = shopping
        self.otherClues = otherClues
        self.source = source
        self.copy = copy
        reminder = copy.core("Check your bag first. Each line is a gap in the recorded counts. Choose among alternatives for the same slot. Check access and availability in game.")
    }

    public var report: String {
        var lines = [source, reminder]
        if let shopping { lines += [shopping.title] + shopping.lines + [shopping.reminder] }
        for stop in stops {
            lines.append(stop.name)
            lines += stop.options
        }
        if !otherClues.isEmpty { lines += [copy.core("Other sources and items to check")] + otherClues }
        return lines.joined(separator: "\n")
    }

    /// One subtotal across the packed goals, independent of how many places offer each item.
    public struct Shopping: Sendable {
        public let lines: [String]
        public let subtotal: Int
        public var title: String { copy.core("Glenn’s Goods · %@ %@ estimate", subtotal, currency) }
        private let currency: String
        private let copy: AdviceLanguage
        public let reminder: String
        fileprivate let included: Set<Int>

        fileprivate init?(gaps: [RecipePacking.Gap], items: [String: PlaceEntry], copy: AdviceLanguage, names: GameNames) {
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
            let currency = GameMoney.name("Dough", language: copy == .player ? names.code : "eng")
            var lines: [String] = []
            var total = 0
            for (id, count) in quantities.sorted(by: { $0.key < $1.key }) {
                guard let item = items[id], let price = item.purchasePrice else { return nil }
                let (cost, overflow) = count.multipliedReportingOverflow(by: price)
                let (sum, sumOverflow) = total.addingReportingOverflow(cost)
                guard !overflow, !sumOverflow else { return nil }
                total = sum
                let unit = count > 1 ? copy.core(" at %@ %@ each", price, currency) : ""
                let label = copy == .player ? names.playerName(id, fallback: item.name?.eng ?? id) : item.name?.eng ?? id
                lines.append(copy.core("%@ × %@%@ · %@ %@", count, label, unit, cost, currency))
            }
            self.lines = lines
            self.subtotal = total
            self.included = included
            self.copy = copy
            self.currency = currency
            reminder = copy.core("Only the items listed here are priced. Confirm grades, prices and stock in game.")
        }
    }
}

struct PlaceEntry: Decodable, Sendable {
    struct Text: Decodable, Sendable {
        let eng: String?
        private let names: IngredientTables.LocalText?

        init(eng: String?) { self.eng = eng; names = nil }

        init(from decoder: Decoder) throws {
            let value = try IngredientTables.LocalText(from: decoder)
            eng = value.eng
            names = value
        }

        func localized(_ language: String) -> String? { names?.localized(language) ?? eng }
    }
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
    public func gathering(for packing: RecipePacking, sample: Bool = false, copy: AdviceLanguage = .tool,
                          names: GameNames = .init()) async throws -> GatheringGuide {
        let (items, places) = try await gatheringSources(for: packing, sample: sample)
        return gathering(for: packing, sample: sample, items: items, stopNames: places, copy: copy, names: names)
    }

    /// Share the possible stops between the crafting session's two answer renderings.
    public func gatheringReports(for packing: RecipePacking, playerPacking: RecipePacking?, sample: Bool,
                                 player: PlayerPassage?) async throws -> (text: String, display: String?) {
        let (items, places) = try await gatheringSources(for: packing, sample: sample)
        let original = gathering(for: packing, sample: sample, items: items, stopNames: places, copy: .tool, names: .init())
        let shown = player.flatMap { passage in
            playerPacking.map {
                gathering(for: $0, sample: sample, items: items, stopNames: places, copy: .passage(passage), names: .init()).report
            }
        }
        return (original.report, shown)
    }

    private func gatheringSources(for packing: RecipePacking, sample: Bool) async throws
        -> (items: [String: PlaceEntry], places: [String: String]) {
        let itemIDs = Set(packing.gaps.flatMap { $0.slot.gatheringChoices.map(\.id) }.filter(Self.isGatheringItemID))
        let items: [String: PlaceEntry]
        if sample {
            let wheat = PlaceEntry(id: "crop.1", name: nil, locations: [.init(id: "sample.field")], extra: nil)
            items = [wheat.id: wheat]
        } else {
            items = try await entities(itemIDs)
        }
        let choices = Set(packing.gaps.flatMap { $0.slot.gatheringChoices.map(\.id) })
        let locations = Set(choices.flatMap { items[$0]?.locations?.map(\.id) ?? [] })
        return (items, try await placeNames(locations, sample: sample))
    }

    private func gathering(for packing: RecipePacking, sample: Bool, items: [String: PlaceEntry],
                           stopNames: [String: String], copy: AdviceLanguage, names: GameNames) -> GatheringGuide {
        // Several grades can grow from the same seed. Show that clue once per slot.
        func summary(_ choices: [RecipeIngredient]) -> String {
            let groups = Dictionary(grouping: choices) { item in
                items[item.id]?.methods.joined(separator: " · ") ?? ""
            }
            return groups.keys.sorted().map { method in
                let names = (groups[method] ?? []).map { item in
                    copy == .player ? names.playerName(item.id, fallback: item.name) : item.name
                }.joined(separator: copy.core(" or "))
                return method.isEmpty ? names : names + " (" + method + ")"
            }.joined(separator: copy.core(" or "))
        }
        var options: [String: [String]] = [:]
        var other: [String] = []
        let shopping = GatheringGuide.Shopping(gaps: packing.gaps, items: items, copy: copy, names: names)
        for (index, gap) in packing.gaps.enumerated() {
            // A full ingredient group can hold dozens of items. Show the card's own examples and count the rest.
            let more = gap.slot.choices.count - gap.slot.gatheringChoices.count
            let label = "\(gap.goal) · \(gap.remaining) × \(gap.slot.label)" + (more > 0 ? copy.coreCount(" (%1$lld more items fit)", more) : "")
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
        var stops: [GatheringGuide.Stop] = []
        for (id, lines) in options {
            stops.append(GatheringGuide.Stop(id: id, name: stopNames[id] ?? id, options: lines))
        }
        stops.sort { a, b in
            if a.options.count != b.options.count { return a.options.count > b.options.count }
            return a.id < b.id
        }
        return GatheringGuide(stops: stops, shopping: shopping, otherClues: other,
                              source: sample ? copy.core("Sample gathering places") : copy.core("Miracle Parade · possible locations"), copy: copy)
    }

    /// Compare desired final quantities with one planet's saved ingredient and exact-grade counts.
    /// Keep a count that needs checking distinct from a definite shortage.
    public func gathering(targets: [String: Int], in plan: PlayGoals, sample: Bool = false,
                          names: [String: String] = [:], gameNames: GameNames = .init(),
                          copy: AdviceLanguage = .tool) async throws -> String {
        try await gatheringReports(targets: targets, in: plan, sample: sample, names: names,
                                   copies: [(copy, gameNames)])[0]
    }

    /// Render both readings from the same counts, acquisition clues and shop offers.
    public func gatheringAnswer(targets: [String: Int], in plan: PlayGoals, sample: Bool, names: [String: String],
                                gameNames: GameNames, player: PlayerPassage?) async throws -> (text: String, display: String?) {
        let copies: [(AdviceLanguage, GameNames)] = [(.tool, .init())] +
            (player.map { [(.passage($0), gameNames)] } ?? [])
        let reports = try await gatheringReports(targets: targets, in: plan, sample: sample, names: names,
                                                 copies: copies, publishedChecklist: true)
        return (reports[0], reports.dropFirst().first)
    }

    private func gatheringReports(targets: [String: Int], in plan: PlayGoals, sample: Bool, names: [String: String],
                                  copies: [(AdviceLanguage, GameNames)], publishedChecklist: Bool = false) async throws -> [String] {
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
        if sample || (!publishedChecklist && plan.cropBag.isEmpty) { lookedUp = nil }
        else { lookedUp = try await reader.marketIDs(for: publishedChecklist ? Set(targets.keys) : unresolved) }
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
        // A named public checklist determines its public requests even if the player already has every item.
        let publicItems = publishedChecklist ? Set(targets.keys) : pending
        if !publicItems.isEmpty {
            if sample {
                items["crop.1"] = PlaceEntry(id: "crop.1", name: .init(eng: "Wheat"),
                                              locations: [.init(id: "sample.field")], extra: nil)
            } else {
                do { items = try await entities(publicItems) }
                catch {
                    try Task.checkCancellation()
                    catalogueUnavailable = true
                }
            }
        }
        let catalogueItems = items
        async let giftariumRead = furnitureOffers(.giftarium, items: catalogueItems)
        async let glennRead = furnitureOffers(.glenn, items: catalogueItems)
        let (giftarium, glenn) = try await (giftariumRead, glennRead)
        let locationIDs = Set(items.values.flatMap { ($0.locations ?? []).map(\.id) }).subtracting([""])
        let locations = locationIDs.isEmpty ? [:] : try await placeNames(locationIDs, sample: sample)
        return copies.map { copy, gameNames in
            var lines = [sample ? copy.core("Sample gathering trip") : copy.core("Gathering trip · saved ingredient counts")]
            var stops: [String: (needed: [String], check: [String])] = [:]
            let vouchers = copy == .player ? GameMoney.name("Omni-Voucher", language: gameNames.code) : "Omni-Vouchers"
            let dough = GameMoney.name("Dough", language: gameNames.code)
            var voucherPieces: [(price: Int, quantity: Int, unchecked: Bool)] = []
            for (id, target) in targets.sorted(by: { $0.key < $1.key }) {
                let item = items[id]
                let count = counts[id]
                let name = item?.name?.eng ?? names[id] ?? count?.name ?? id
                let title = copy.isTool ? name : gameNames.playerName(id, fallback: name == id ? copy.core("Unnamed item") : name)
                let label = copy == .player || title == id ? title : "\(title) [\(id)]"
                var shortage: Int?
                if let count {
                    let evidence = copy.core("%@ counted · %@ · %@", count.quantity, count.sourceLabel(copy: copy), copy.stamp(count.observedAt))
                    if let warning = plan.countWarning(count, ingredientID: id, ingredientName: name, at: now, copy: copy) {
                        lines.append(copy.core("%@ · target %@ · %@ · %@", label, target, evidence, warning))
                    } else if needsName.contains(id), name == id {
                        lines.append(copy.core("%@ · target %@ · %@ · Check the item name against the later gift before using this count.", label, target, evidence))
                    } else {
                        let short = max(0, target - max(0, count.quantity))
                        let action = short == 0 ? copy.core("covered by saved count") : copy.core("gather %@", short)
                        lines.append(copy.core("%@ · target %@ · %@ · %@", label, target, evidence, action))
                        shortage = short
                    }
                } else {
                    lines.append(copy.core("%@ · target %@ · No saved count. Check bag first.", label, target))
                }
                guard pending.contains(id), shortage != 0 else { continue }
                let methods = item?.methods ?? []
                if !methods.isEmpty {
                    let clues = methods.joined(separator: " · ")
                    lines.append(copy.isTool ? "  " + clues : copy.core("  Published acquisition note: “%@”", clues))
                }
                if let offer = giftarium?[id] {
                    voucherPieces.append((price: offer.unitPrice, quantity: shortage ?? target, unchecked: shortage == nil))
                    lines.append(copy.core("  Giftarium · %@ %@ each", offer.unitPrice, vouchers))
                }
                if let offer = glenn?[id] {
                    var price = copy.core("  Glenn’s Goods · %@ %@ each if the offer is open", offer.unitPrice, dough)
                    if let level = offer.level, level > 0 { price += copy.core(" · Shop level %@", level) }
                    if let limit = offer.limit, limit > 0 { price += copy.core(" · %@ per purchase", limit) }
                    lines.append(price)
                }
                let locations = Set((item?.locations ?? []).map(\.id)).subtracting([""])
                if locations.isEmpty && methods.isEmpty && !catalogueUnavailable {
                    lines.append(copy.core("  The catalogue has no recorded acquisition clue for this item."))
                }
                for place in locations {
                    if let shortage {
                        stops[place, default: ([], [])].needed.append(copy.core("Gather %@ · %@", shortage, label))
                    } else {
                        stops[place, default: ([], [])].check.append(copy.core("Check bag first · %@", label))
                    }
                }
            }
            if !voucherPieces.isEmpty {
                let source = ReferenceTable.source("neighbor-services").absoluteString
                lines.append(copy.core("Giftarium prices · %@", source))
            }
            if let total = voucherTotal(voucherPieces) {
                if total.known > 0 { lines.append(copy.core("Giftarium · %@ %@ for recorded shortages.", total.known, vouchers)) }
                if total.checkedAndUnchecked > total.known {
                    lines.append(copy.core("Giftarium · %@ %@ if the unchecked pieces are missing.", total.checkedAndUnchecked, vouchers))
                }
            }
            if glenn?.isEmpty == false {
                let source = ReferenceTable.source("shops").absoluteString
                lines.append(copy.core("Glenn’s Goods offers · %@", source))
                lines.append(copy.core("Check temporary Glenn’s Goods offers in game before finishing a Vignette."))
            }
            if giftarium == nil || glenn == nil { lines.append(copy.core("Some published shop prices could not be read.")) }
            if catalogueUnavailable && !pending.isEmpty { lines.append(copy.core("Miracle Parade is unavailable. The saved bag comparison still applies.")) }
            if !stops.isEmpty {
                lines.append(sample ? copy.core("Possible sample stops") : copy.core("Possible stops · Miracle Parade"))
                for (id, items) in stops.sorted(by: { a, b in
                    if a.value.needed.count != b.value.needed.count { return a.value.needed.count > b.value.needed.count }
                    if a.value.check.count != b.value.check.count { return a.value.check.count > b.value.check.count }
                    return a.key < b.key
                }) {
                    lines.append(locations[id] ?? (copy.isTool ? id : copy.core("Unnamed location")))
                    lines += items.needed + items.check
                }
            }
            if !sample && !pending.isEmpty && !catalogueUnavailable {
                lines.append(copy.core("Acquisition clues and possible stops from Miracle Parade."))
            }
            lines.append(copy.core("Check access and availability in game. Counts describe what was saved at the time shown."))
            return lines.joined(separator: "\n")
        }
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
