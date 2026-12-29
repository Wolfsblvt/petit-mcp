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

        /// Display the selected piece or the choices that still need to be distinguished.
        public func report(in passage: PlayerPassage) -> String {
            switch self {
            case .found(let plan):
                return plan.report(in: passage)
            case .choose(let name, let candidates):
                let choices = candidates.map { "\($0.name) [\($0.id)]" }.joined(separator: "\n")
                return passage.core("Several pieces are called “%@”. Which one did you mean?", name) + "\n" + choices
            case .noExactMatch(let name, let close):
                var lines = [passage.core("No piece is listed exactly as “%@”.", name)]
                if close.isEmpty { lines.append(passage.core("Try searching the catalogue by part of its name.")) }
                else {
                    lines.append(passage.core("These pieces have similar names:"))
                    lines += close.prefix(12).map { $0.name }
                    if close.count > 12 { lines.append(passage.core("Other matches: %@", passage.number(close.count - 12))) }
                }
                return lines.joined(separator: "\n")
            }
        }
    }

    /// A recipe whose published output is this exact piece.
    public struct CraftingOption: Sendable, Identifiable {
        public let slug: String
        public let title: String
        /// Nil when the yield is missing or the catalogue lists conflicting yields.
        public let outputPerCraft: Int?
        public let craftsForQuantity: Int?
        public var id: String { slug }

        /// How much one craft makes and how many crafts the wanted pieces take.
        public func yieldNote(quantity: Int, copy: AdviceLanguage = .tool) -> String {
            guard let yield = outputPerCraft, let crafts = craftsForQuantity else {
                return copy.core("output per craft not listed")
            }
            return copy.coreCount("%2$@ per craft · %1$lld crafts for %3$@", crafts, yield, quantity,
                                  one: "%2$@ per craft · %1$lld craft for %3$@")
        }

        func line(quantity: Int) -> String { "\(title) [\(slug)] · " + yieldNote(quantity: quantity) }
    }

    /// Materials for the only recipe with a known yield, scaled to the crafts needed.
    public struct Materials: Sendable {
        public let slug: String
        public let title: String
        public let crafts: Int
        public let expectedOutput: Int?
        let requirements: [RecipeRequirement]

        public var heading: String {
            var heading = "Materials for \(crafts) × \(title)"
            if let output = expectedOutput { heading += " · makes \(output)" }
            return heading
        }

        /// One material slot: the amount for every craft together and the items that can fill it.
        public struct Slot: Sendable, Identifiable {
            public let id: Int
            /// Nil when the recipe does not give a usable quantity.
            public let amount: Int?
            public let label: String
            /// Item names that say more than the slot's own label.
            public let choices: [String]
            /// The catalogue lists only some of the eligible items.
            public let partial: Bool
        }

        public var slots: [Slot] {
            requirements.enumerated().map { index, slot in
                Slot(id: index, amount: total(slot), label: slot.label,
                     choices: slot.choices.map(\.name).filter { $0 != slot.label }, partial: slot.partial)
            }
        }

        private func total(_ slot: RecipeRequirement) -> Int? {
            slot.quantity.flatMap { per -> Int? in
                let (total, overflow) = per.multipliedReportingOverflow(by: crafts)
                return overflow || total <= 0 ? nil : total
            }
        }

        /// One line per material slot, with the amount for every craft together.
        public var lines: [String] {
            requirements.map { slot -> String in
                let amount = total(slot)
                let items = slot.choices.map { $0.name == $0.id ? $0.id : "\($0.name) [\($0.id)]" }
                var line = (amount.map { "\($0) × " } ?? "Check the quantity of ") + slot.label
                if let only = slot.choices.first, slot.choices.count == 1 {
                    if only.name == slot.label, only.id != slot.label { line += " [\(only.id)]" }
                    else if only.name != slot.label { line += " — " + items[0] }
                } else if !items.isEmpty {
                    line += " — options: " + items.joined(separator: ", ")
                }
                if slot.partial { line += " · check eligible items in game" }
                return line
            }
        }
    }

    public let id: String
    public let name: String
    public let quantity: Int
    public let clues: [String]
    public let prices: [FurniturePrice]
    /// Nil when the public recipe list could not be read.
    public let craftingOptions: [CraftingOption]?
    public let materials: Materials?
    public let materialsUnavailable: Bool
    let giftarium: ReferenceTable.FurnitureOffer?
    public let unreadOffers: [String]
    /// Set when a saved copy of a table answered instead of the source.
    public let notice: String?

    /// Omni-Vouchers for one piece at the Giftarium, when the catalogue points there and lists a price.
    public var giftariumPrice: Int? { giftarium?.unitPrice }

    /// Every table was read and none lists a standing price for this piece.
    public var noStandingPrice: Bool {
        prices.allSatisfy(\.temporary) && giftarium == nil && unreadOffers.isEmpty
    }

    public static let closing = "Check today’s shelf, price and recipe unlock in game."

    public var report: String {
        var lines = ["\(name) [\(id)] · \(quantity) wanted"]
        lines.append(clues.isEmpty ? "The catalogue lists no acquisition clue for this piece."
                                   : "Catalogue clues: " + clues.joined(separator: " · "))
        for price in prices where !price.temporary { lines.append(price.line(quantity: quantity)) }
        if noStandingPrice { lines.append("No standing shop price listed here.") }
        for price in prices where price.temporary { lines.append(price.line(quantity: quantity)) }
        if !prices.isEmpty { lines.append(ReferenceTable.source("shops").absoluteString) }
        if let options = craftingOptions {
            if options.isEmpty {
                lines.append("No published recipe makes this piece. Other sources remain possible.")
            } else {
                lines.append("Recipes that make it")
                lines += options.map { "  " + $0.line(quantity: quantity) }
            }
        } else {
            lines.append("The public recipe list could not be read. Crafting options are unknown.")
        }
        if let materials {
            lines.append(materials.heading)
            let slots = materials.lines
            if slots.isEmpty { lines.append("  The recipe lists no materials. Check it in game.") }
            lines += slots.map { "  " + $0 }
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
        if let notice { lines.append(notice) }
        lines.append(Self.closing)
        return lines.joined(separator: "\n")
    }

    private func report(in copy: PlayerPassage) -> String {
        var lines = [copy.core("%@ · quantity wanted: %@", name, copy.number(quantity))]
        if clues.isEmpty { lines.append(copy.core("The catalogue lists no acquisition clue for this piece.")) }
        else { lines += clues.map { copy.core("Published clue (original wording): %@", $0) } }
        for price in prices {
            var priceLines = [price.shop, copy.core("%@ %@ each", copy.number(price.amount), price.unit)]
            if price.temporary { priceLines.append(copy.core("Temporary offer · check in game")) }
            if let total = price.total(for: quantity) {
                priceLines.append(copy.core("%@ %@ for %@", copy.number(total), price.unit, copy.number(quantity)))
            }
            if let level = price.level, level > 1 { priceLines.append(copy.core("Shop level %@", copy.number(level))) }
            if let limit = price.limit, limit > 0 { priceLines.append(copy.core("Up to %@ per purchase", copy.number(limit))) }
            lines.append(priceLines.joined(separator: " · "))
            if let restocks = price.restocks { lines.append(copy.core("Published restock schedule (original wording): %@", restocks)) }
        }
        if noStandingPrice { lines.append(copy.core("No standing shop price listed here.")) }
        if !prices.isEmpty { lines.append(ReferenceTable.source("shops").absoluteString) }
        if let options = craftingOptions {
            if options.isEmpty { lines.append(copy.core("No published recipe makes this piece. Other sources remain possible.")) }
            else {
                lines.append(copy.core("Recipes that make it"))
                for option in options {
                    let output: String
                    if let perCraft = option.outputPerCraft, let times = option.craftsForQuantity {
                        output = copy.core("%@ per craft · times to craft: %@", copy.number(perCraft), copy.number(times))
                    } else { output = copy.core("The recipe doesn’t list how many pieces it makes.") }
                    lines.append(option.title + " · " + output)
                }
            }
        } else { lines.append(copy.core("The public recipe list could not be read. Crafting options are unknown.")) }
        if let materials {
            var heading = copy.core("Materials for %@ × %@", copy.number(materials.crafts), materials.title)
            if let output = materials.expectedOutput { heading += copy.core(" · makes %@", copy.number(output)) }
            lines.append(heading)
            if materials.slots.isEmpty { lines.append(copy.core("The recipe lists no materials. Check it in game.")) }
            for slot in materials.slots {
                var line = slot.amount.map { "\(copy.number($0)) × \(slot.label)" }
                    ?? copy.core("Check the quantity of %@", slot.label)
                if !slot.choices.isEmpty { line += copy.core(" · options: %@", slot.choices.joined(separator: ", ")) }
                if slot.partial { line += copy.core(" · check eligible items in game") }
                lines.append(line)
            }
            lines.append(copy.core("Ask Sprout to compare these materials with the counts in your bag."))
        } else if materialsUnavailable { lines.append(copy.core("The recipe’s materials could not be read. Try again later.")) }
        if let offer = giftarium {
            let unit = GameMoney.name("Omni-Voucher", language: GameLanguage.selected.rawValue)
            var line = copy.core("Giftarium · %@ %@ each", copy.number(offer.unitPrice), unit)
            let (total, overflow) = offer.unitPrice.multipliedReportingOverflow(by: quantity)
            if !overflow { line += " · " + copy.core("%@ %@ for %@", copy.number(total), unit, copy.number(quantity)) }
            lines += [line, ReferenceTable.source("neighbor-services").absoluteString]
        }
        if !unreadOffers.isEmpty { lines.append(copy.core("Published prices could not be read for %@.", unreadOffers.joined(separator: ", "))) }
        if let notice { lines.append(copy.core("Source note (original wording): %@", notice)) }
        lines.append(copy.core(Self.closing))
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

    /// One furniture piece by name, so a screen can offer the catalogue's pieces instead of asking for an exact name.
    public struct FurnitureName: Sendable, Identifiable {
        public let id, name: String
        let english: String
        public let kind: String
        public let set: String?

        /// Compare what the player typed with the game-language and English names, on this device.
        public func matches(_ query: String) -> Bool {
            let wanted = RecipeGuide.catalogueNameKey(query).split(separator: " ")
            guard !wanted.isEmpty else { return false }
            return [name, english].map(RecipeGuide.catalogueNameKey).contains { key in wanted.allSatisfy { key.contains($0) } }
        }
    }

    /// The whole public furniture table as names. Nothing the player types is sent.
    public func furnitureNames(language: String = "eng") async throws -> (names: [FurnitureName], notice: String?) {
        let table = try await reader.furnitureTable(language: language)
        let names = table.pieces.map {
            FurnitureName(id: $0.id, name: $0.name, english: $0.english, kind: $0.kind, set: $0.displayTheme ?? $0.theme)
        }.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
        return (names, CatalogueReader.savedNotice("Furniture and shops", dates: [table.savedAt], check: "Check prices and recipes in game."))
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

        var saved = [table.savedAt]
        var options: [FurniturePlan.CraftingOption]?
        var indexMaterials: [String: [Recipe.Material]] = [:]
        do {
            let (index, date) = try await reader.wholeTable([CraftLead].self, path: "recipe", route: "recipe-list", language: language)
            saved.append(date)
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
                                    materialsUnavailable: materialsUnavailable, giftarium: giftarium, unreadOffers: unread,
                                    notice: CatalogueReader.savedNotice("Furniture and shops", dates: saved,
                                                                        check: "Check prices and recipes in game.")))
    }
}
