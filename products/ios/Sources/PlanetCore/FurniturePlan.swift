import Foundation

/// Published ways to get one furniture piece. Stock, prices in game, unlocks and today's offers remain unknown.
public struct FurniturePlan: Sendable {
    /// The exact piece, or why a typed name could not choose one.
    public enum Resolution: Sendable {
        case found(FurniturePlan)
        case choose(name: String, candidates: [(id: String, name: String)])
        case noExactMatch(String, close: [(id: String, name: String)])

        /// The piece, or the pieces to choose from.
        public var pieceIDs: [String] {
            switch self {
            case .found(let plan): return [plan.id]
            case .choose(_, let candidates): return candidates.map { $0.id }
            case .noExactMatch(_, let close): return close.map { $0.id }
            }
        }

        public var report: String {
            switch self {
            case .found(let plan): return plan.report
            case .choose(let name, let candidates):
                return "Several furniture pieces are named “\(name)”: "
                    + candidates.map { "\($0.name) [\($0.id)]" }.joined(separator: ", ")
                    + ". Choose one by its furniture ID."
            case .noExactMatch(let name, let close):
                let missing = "No furniture piece in the public catalogue is named exactly “\(name)”. "
                guard !close.isEmpty else { return missing + "Use search_catalogue to find its furniture ID." }
                return missing + "Pieces with that word: "
                    + close.prefix(12).map { "\($0.name) [\($0.id)]" }.joined(separator: ", ")
                    + (close.count > 12 ? " and \(close.count - 12) more" : "") + ". Choose one by its furniture ID."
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
    let prices: [FurniturePrice]
    /// Nil when the public recipe list could not be read.
    let craftingOptions: [CraftingOption]?
    let materials: Materials?
    let materialsUnavailable: Bool
    let giftarium: ReferenceTable.FurnitureOffer?
    let unreadOffers: [String]

    public var report: String {
        var lines = ["\(name) [\(id)] · \(quantity) wanted"]
        lines.append(clues.isEmpty ? "The catalogue lists no acquisition clue for this piece."
                                   : "Catalogue clues: " + clues.joined(separator: " · "))
        for price in prices where !price.temporary { lines.append(price.line(quantity: quantity)) }
        if prices.allSatisfy(\.temporary) && giftarium == nil && unreadOffers.isEmpty {
            lines.append("No standing shop price listed here.")
        }
        for price in prices where price.temporary { lines.append(price.line(quantity: quantity)) }
        if !prices.isEmpty { lines.append(ReferenceTable.source("shops").absoluteString) }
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
            if !overflow { line += " · \(total) Omni-Vouchers for \(quantity)" }
            lines.append(line + " · " + ReferenceTable.source("neighbor-services").absoluteString)
        }
        if !unreadOffers.isEmpty {
            lines.append("Published prices could not be read for " + unreadOffers.joined(separator: " and ") + ".")
        }
        lines.append("Check today’s shelf, price and recipe unlock in game.")
        return lines.joined(separator: "\n")
    }
}

extension RecipeGuide {
    /// Typographic apostrophes and letter case do not distinguish catalogue names.
    public static func catalogueNameKey(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: .caseInsensitive, locale: nil)
            .replacingOccurrences(of: "’", with: "'")
    }

    static func isFurnitureID(_ value: String) -> Bool {
        value.range(of: #"^furniture\.[0-9]{1,24}\z"#, options: .regularExpression) != nil
    }

    static func isPublicItemID(_ value: String) -> Bool {
        value.range(of: #"^(forage|item|recipe|clothing|furniture|crop|critter|currency)\.[0-9]{1,24}\z"#,
                    options: .regularExpression) != nil
    }

    /// Resolve one piece by exact name or furniture ID, then gather its published crafting and shop information.
    public func furniture(_ item: String, quantity: Int, language: String = "eng") async throws -> FurniturePlan.Resolution {
        let typed = item.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty, quantity > 0 else { throw Failure.invalidQuery }
        let table = try await reader.furnitureTable(language: language)
        let keyName = Self.catalogueNameKey(typed)
        let matches = table.pieces.filter {
            $0.id == typed || [$0.name, $0.english].map(Self.catalogueNameKey).contains(keyName)
        }
        guard let entity = matches.first else {
            let close = table.pieces.filter { piece in
                [piece.name, piece.english].contains { Self.catalogueNameKey($0).contains(keyName) }
            }
            return .noExactMatch(typed, close: close.map { ($0.id, $0.name) })
        }
        guard matches.count == 1 else {
            return .choose(name: typed, candidates: matches.map { ($0.id, $0.name) })
        }
        let key = entity.id

        var options: [FurniturePlan.CraftingOption]?
        var indexMaterials: [String: [Recipe.Material]] = [:]
        do {
            let index = try await reader.read([CraftLead].self, path: "recipe", route: "recipe-list", params: [], language: language)
            var bySlug: [String: (title: String, yield: Int?, conflicting: Bool)] = [:]
            var order: [String] = []
            for lead in index where lead.outputID == key
                && lead.slug.range(of: #"^[a-z0-9][a-z0-9-]{0,119}\z"#, options: .regularExpression) != nil {
                if let materials = lead.materials { indexMaterials[lead.slug] = materials }
                if let prior = bySlug[lead.slug] {
                    bySlug[lead.slug]?.conflicting = prior.conflicting || prior.yield != lead.outputQty
                } else {
                    bySlug[lead.slug] = (lead.displayTitle(language), lead.outputQty, false)
                    order.append(lead.slug)
                }
            }
            options = order.compactMap { slug -> FurniturePlan.CraftingOption? in
                guard let row = bySlug[slug] else { return nil }
                let yield = row.conflicting ? nil : row.yield
                return FurniturePlan.CraftingOption(slug: slug, title: row.title, outputPerCraft: yield,
                             craftsForQuantity: yield.flatMap { $0 > 0 ? 1 + (quantity - 1) / $0 : nil })
            }
        } catch {
            try Task.checkCancellation()
            options = nil
        }

        var materials: FurniturePlan.Materials?
        var materialsUnavailable = false
        if let options, options.count == 1, let only = options.first, let crafts = only.craftsForQuantity {
            do {
                let requirements: [RecipeRequirement]
                if let rows = indexMaterials[only.slug], !rows.isEmpty {
                    requirements = Recipe.requirements(rows, names: [:], language: language)
                } else {
                    // The index can omit materials. Only the catalogue's own recipe slug identifies the detail.
                    let recipe = try await self.recipe(only.slug, language: language)
                    requirements = SavedRecipe(recipe).requirements ?? []
                }
                let output = only.outputPerCraft.flatMap { per -> Int? in
                    let (total, overflow) = per.multipliedReportingOverflow(by: crafts)
                    return overflow ? nil : total
                }
                materials = FurniturePlan.Materials(slug: only.slug, title: only.title, crafts: crafts,
                                                    expectedOutput: output, requirements: requirements)
            } catch {
                try Task.checkCancellation()
                materialsUnavailable = true
            }
        }

        var unread: [String] = table.pricesAvailable ? [] : ["the shop table"]
        var giftarium: ReferenceTable.FurnitureOffer?
        if entity.sources.contains(where: { $0.localizedCaseInsensitiveContains("giftarium") }) {
            do {
                giftarium = try await reader.referenceTable("neighbor-services").furnitureOffers(at: .giftarium, ids: [key])[key]
            } catch {
                try Task.checkCancellation()
                unread.append("the Giftarium")
            }
        }
        return .found(FurniturePlan(id: key, name: entity.name, quantity: quantity, clues: entity.sources,
                                    prices: entity.prices, craftingOptions: options, materials: materials,
                                    materialsUnavailable: materialsUnavailable, giftarium: giftarium, unreadOffers: unread))
    }
}
