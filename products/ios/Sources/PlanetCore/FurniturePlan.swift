import Foundation

/// Published ways to get one furniture piece. Stock, prices in game, unlocks and today's offers remain unknown.
public struct FurniturePlan: Sendable {
    /// The exact piece, or why a typed name could not choose one.
    public enum Resolution: Sendable {
        case found(FurniturePlan)
        case choose(name: String, candidates: [(id: String, name: String)])
        case noExactMatch(String)

        public var report: String {
            switch self {
            case .found(let plan): return plan.report
            case .choose(let name, let candidates):
                return "Several furniture pieces are named “\(name)”: "
                    + candidates.map { "\($0.name) [\($0.id)]" }.joined(separator: ", ")
                    + ". Choose one by its furniture ID."
            case .noExactMatch(let name):
                return "No furniture piece in the public catalogue is named exactly “\(name)”. Use search_catalogue to find its furniture ID."
            }
        }
    }

    /// A recipe whose published output is this exact piece.
    struct CraftingOption: Sendable {
        let slug: String
        let title: String
        /// Nil when the yield is missing or the catalogue lists conflicting yields.
        let outputPerCraft: Int?
        let craftsForQuantity: Int?
    }

    /// Materials for the only recipe with a known yield, scaled to the crafts needed.
    struct Materials: Sendable {
        let slug: String
        let title: String
        let crafts: Int
        let expectedOutput: Int?
        let requirements: [RecipeRequirement]
    }

    let id: String
    let name: String
    let quantity: Int
    let clues: [String]
    let listedBuyValue: Double?
    /// Nil when the public recipe list could not be read.
    let craftingOptions: [CraftingOption]?
    let materials: Materials?
    let materialsUnavailable: Bool
    let giftarium: ReferenceTable.FurnitureOffer?
    let glenn: ReferenceTable.FurnitureOffer?
    let unreadOffers: [String]

    public var report: String {
        var lines = ["\(name) [\(id)] · \(quantity) wanted"]
        lines.append(clues.isEmpty ? "The catalogue lists no acquisition clue for this piece."
                                   : "Catalogue clues: " + clues.joined(separator: " · "))
        if let value = listedBuyValue {
            let shown = value.rounded() == value && abs(value) < 1e15 ? String(Int(value)) : String(value)
            lines.append("Listed buy value: \(shown). The catalogue does not name its currency.")
        }
        if let options = craftingOptions {
            if options.isEmpty {
                lines.append("No published recipe makes this piece. Other sources remain possible.")
            } else {
                lines.append("Recipes that make it")
                for option in options {
                    var line = "  \(option.title) [\(option.slug)]"
                    if let yield = option.outputPerCraft, let crafts = option.craftsForQuantity {
                        line += " · \(yield) per craft · \(crafts) \(crafts == 1 ? "craft" : "crafts") for \(quantity)"
                    } else {
                        line += " · output per craft not listed"
                    }
                    lines.append(line)
                }
            }
        } else {
            lines.append("The public recipe list could not be read. Crafting options are unknown.")
        }
        if let materials {
            var heading = "Materials for \(materials.crafts) × \(materials.title)"
            if let output = materials.expectedOutput { heading += " · makes \(output)" }
            lines.append(heading)
            if materials.requirements.isEmpty { lines.append("  The recipe lists no materials. Check it in game.") }
            for slot in materials.requirements {
                let amount = slot.quantity.flatMap { per -> Int? in
                    let (total, overflow) = per.multipliedReportingOverflow(by: materials.crafts)
                    return overflow || total <= 0 ? nil : total
                }
                let items = slot.choices.map { $0.name == $0.id ? $0.id : "\($0.name) [\($0.id)]" }
                var line = "  " + (amount.map { "\($0) × " } ?? "Check the quantity of ") + slot.label
                if let only = slot.choices.first, slot.choices.count == 1 {
                    if only.name == slot.label, only.id != slot.label { line += " [\(only.id)]" }
                    else if only.name != slot.label { line += " — " + items[0] }
                } else if !items.isEmpty {
                    line += " — options: " + items.joined(separator: ", ")
                }
                if slot.partial { line += " · check eligible items in game" }
                lines.append(line)
            }
            lines.append("To compare these materials with a planet’s counted bag, open the planet and use plan_crafting_session with \(materials.slug): \(materials.crafts).")
        } else if materialsUnavailable {
            lines.append("The recipe’s materials could not be read. Try again later.")
        }
        if let offer = giftarium {
            var line = "Giftarium · \(offer.unitPrice) Omni-Vouchers each"
            let (total, overflow) = offer.unitPrice.multipliedReportingOverflow(by: quantity)
            if !overflow { line += " · \(total) for \(quantity)" }
            lines.append(line + " · " + ReferenceTable.source("neighbor-services").absoluteString)
        }
        if let offer = glenn {
            var line = "Glenn’s Goods · \(offer.unitPrice) Dough each if the offer is open"
            let (total, overflow) = offer.unitPrice.multipliedReportingOverflow(by: quantity)
            if !overflow { line += " · \(total) Dough for \(quantity)" }
            if let limit = offer.limit, limit > 0 {
                let purchases = (quantity + limit - 1) / limit
                line += " · \(purchases) \(purchases == 1 ? "purchase" : "purchases") of up to \(limit)"
            }
            if let level = offer.level, level > 0 { line += " · Shop level \(level)" }
            lines.append(line + " · " + ReferenceTable.source("shops").absoluteString)
            lines.append("Glenn’s offers are temporary. Check the shop in game.")
        }
        if !unreadOffers.isEmpty {
            lines.append("Published prices could not be read for " + unreadOffers.joined(separator: " and ") + ".")
        }
        lines.append("Acquisition clues and values come from the public catalogue. Check the currency, price, availability and recipe unlock in game.")
        return lines.joined(separator: "\n")
    }
}

extension RecipeGuide {
    private struct IndexRow: Decodable, Sendable {
        let id: String
        let name: String
        let alt: String?
        let kind: String?
        private enum CodingKeys: String, CodingKey { case id, name, alt, kind }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            id = try fields.decode(String.self, forKey: .id)
            name = try fields.decode(String.self, forKey: .name)
            alt = try? fields.decodeIfPresent(String.self, forKey: .alt)
            kind = try? fields.decodeIfPresent(String.self, forKey: .kind)
        }
    }

    private struct FurnitureEntity: Decodable, Sendable {
        struct Text: Decodable, Sendable { let eng: String? }
        struct Fact: Decodable, Sendable { let label, value: Text? }
        struct Price: Decodable, Sendable {
            let value: Double?
            private enum CodingKeys: String, CodingKey { case value }
            init(from decoder: Decoder) throws {
                value = try? decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(Double.self, forKey: .value)
            }
        }
        let id: String
        let kind: String?
        let name: Text?
        let extra: [Fact]?
        let buyPrice: Price?
        private enum CodingKeys: String, CodingKey { case id, kind, name, extra, buyPrice }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            id = try fields.decode(String.self, forKey: .id)
            kind = try? fields.decodeIfPresent(String.self, forKey: .kind)
            name = try? fields.decodeIfPresent(Text.self, forKey: .name)
            extra = try? fields.decodeIfPresent([Fact].self, forKey: .extra)
            buyPrice = try? fields.decodeIfPresent(Price.self, forKey: .buyPrice)
        }
    }

    /// Typographic apostrophes and letter case do not distinguish catalogue names.
    static func catalogueNameKey(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: .caseInsensitive, locale: nil)
            .replacingOccurrences(of: "’", with: "'")
    }

    static func isFurnitureID(_ value: String) -> Bool {
        value.range(of: #"^furniture\.[0-9]{1,24}\z"#, options: .regularExpression) != nil
    }

    private static func isPublicItemID(_ value: String) -> Bool {
        value.range(of: #"^(forage|item|recipe|clothing|furniture|crop|critter|currency)\.[0-9]{1,24}\z"#,
                    options: .regularExpression) != nil
    }

    /// Match a typed name against the full public index on device. The name itself is never sent.
    private func furnitureID(named name: String) async throws -> IndexMatch {
        let rows = try await reader.read([IndexRow].self, path: "search-index", route: "search-index",
                                         params: [.init(name: "lang", value: "eng")])
        guard !rows.isEmpty else { throw Failure.unavailable }
        let key = Self.catalogueNameKey(name)
        var matches: [(id: String, name: String)] = []
        for row in rows where row.kind == "furniture" && Self.isPublicItemID(row.id) {
            let aliases = [row.name, row.alt].compactMap { $0 }.map(Self.catalogueNameKey)
            if aliases.contains(key), !matches.contains(where: { $0.id == row.id }) { matches.append((row.id, row.name)) }
        }
        if matches.count == 1, let match = matches.first { return .id(match.id) }
        return matches.isEmpty ? .unmatched : .several(matches)
    }

    private enum IndexMatch {
        case id(String)
        case several([(id: String, name: String)])
        case unmatched
    }

    /// Resolve one piece by exact name or furniture ID, then gather its published crafting and shop information.
    public func furniture(_ item: String, quantity: Int) async throws -> FurniturePlan.Resolution {
        let typed = item.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, quantity > 0 else { throw Failure.invalidQuery }
        let key: String
        if Self.isFurnitureID(typed) {
            key = typed
        } else {
            switch try await furnitureID(named: typed) {
            case .id(let id): key = id
            case .several(let options): return .choose(name: typed, candidates: options)
            case .unmatched: return .noExactMatch(typed)
            }
        }
        let rows = try await reader.read([FurnitureEntity].self, path: "entities", route: "entities",
                                         params: [.init(name: "ids", value: key)])
        guard let entity = rows.first(where: { $0.id == key && $0.kind == "furniture" }) else { throw Failure.missing }

        var clues: [String] = []
        var atGiftarium = false
        var atGlenn = false
        for fact in entity.extra ?? [] {
            guard let label = fact.label?.eng, ["How to get", "Obtained from"].contains(label),
                  let value = fact.value?.eng, !value.isEmpty else { continue }
            clues.append(value)
            if value.localizedCaseInsensitiveContains("giftarium") { atGiftarium = true }
            if value == "Glenn's Goods" || value.hasPrefix("Glenn's Goods: ") { atGlenn = true }
        }

        var options: [FurniturePlan.CraftingOption]?
        do {
            let index = try await reader.read([CraftLead].self, path: "recipe", route: "recipe-list", params: [])
            var bySlug: [String: (title: String, yield: Int?, conflicting: Bool)] = [:]
            var order: [String] = []
            for lead in index where lead.outputID == key
                && lead.slug.range(of: #"^[a-z0-9][a-z0-9-]{0,119}\z"#, options: .regularExpression) != nil {
                if let prior = bySlug[lead.slug] {
                    bySlug[lead.slug]?.conflicting = prior.conflicting || prior.yield != lead.outputQty
                } else {
                    bySlug[lead.slug] = (lead.title, lead.outputQty, false)
                    order.append(lead.slug)
                }
            }
            options = order.compactMap { slug -> FurniturePlan.CraftingOption? in
                guard let row = bySlug[slug] else { return nil }
                let yield = row.conflicting ? nil : row.yield
                return FurniturePlan.CraftingOption(slug: slug, title: row.title, outputPerCraft: yield,
                             craftsForQuantity: yield.map { (quantity + $0 - 1) / $0 })
            }
        } catch {
            try Task.checkCancellation()
            options = nil
        }

        var materials: FurniturePlan.Materials?
        var materialsUnavailable = false
        if let options, options.count == 1, let only = options.first, let crafts = only.craftsForQuantity {
            do {
                let recipe = try await self.recipe(only.slug)
                let saved = SavedRecipe(recipe)
                let output = recipe.outputQty.flatMap { per -> Int? in
                    let (total, overflow) = per.multipliedReportingOverflow(by: crafts)
                    return per > 0 && !overflow ? total : nil
                }
                materials = FurniturePlan.Materials(slug: only.slug, title: recipe.title, crafts: crafts, expectedOutput: output,
                                  requirements: saved.requirements ?? [])
            } catch {
                try Task.checkCancellation()
                materialsUnavailable = true
            }
        }

        // Returns the offer, or `unread` when the listed shop table could not be read.
        func offer(_ shop: ReferenceTable.FurnitureShop, listed: Bool) async throws
            -> (offer: ReferenceTable.FurnitureOffer?, unread: Bool) {
            guard listed else { return (nil, false) }
            do { return (try await reader.referenceTable(shop.dataset).furnitureOffers(at: shop, ids: [key])[key], false) }
            catch {
                try Task.checkCancellation()
                return (nil, true)
            }
        }
        let giftariumRead = try await offer(.giftarium, listed: atGiftarium)
        let glennRead = try await offer(.glenn, listed: atGlenn)
        let giftarium = giftariumRead.offer
        let glenn = glennRead.offer
        var unread: [String] = []
        if giftariumRead.unread { unread.append("the Giftarium") }
        if glennRead.unread { unread.append("Glenn’s Goods") }
        return .found(FurniturePlan(id: key, name: entity.name?.eng ?? key, quantity: quantity, clues: clues,
                                    listedBuyValue: entity.buyPrice?.value, craftingOptions: options,
                                    materials: materials, materialsUnavailable: materialsUnavailable,
                                    giftarium: giftarium, glenn: glenn, unreadOffers: unread))
    }
}
