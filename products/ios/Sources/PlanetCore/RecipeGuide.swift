import Foundation

/// Cooking and crafting references from Miracle Parade. Requests use only public catalogue data.
public actor RecipeGuide {
    public static let shared = RecipeGuide(reader: .shared)
    public static let saved = RecipeGuide(reader: .saved)
    let reader: CatalogueReader
    public init(session: URLSession = .shared) { reader = CatalogueReader(session: session) }
    init(reader: CatalogueReader) { self.reader = reader }
    public typealias Failure = CatalogueReader.Failure
    private var tables: IngredientTables?
    private var tablesIncludeCreatures = false
    private var tablesLanguage = "eng"
    private var tablesReadAt = Date.distantPast
    /// Public tables change rarely. One read serves every recipe card for a while.
    private static let tableLifetime: TimeInterval = 6 * 3600

    private func ingredientTables(creatures: Bool, language: String) async throws -> IngredientTables? {
        if let tables, tablesLanguage == language, tablesIncludeCreatures || !creatures, Date().timeIntervalSince(tablesReadAt) < Self.tableLifetime { return tables }
        let read = try await IngredientTables.read(using: reader, creatures: creatures, language: language)
        if let read {
            tables = read
            tablesLanguage = language
            tablesIncludeCreatures = creatures
            tablesReadAt = Date()
        }
        return read
    }

    public struct Recipe: Decodable, Identifiable, Sendable {
        public let id: String
        public let slug: String
        fileprivate let name: LocalText
        private let extra: [Fact]?
        public fileprivate(set) var dish: Dish?
        private let output: Output?
        public let outputQty: Int?
        public var outputID: String? { output?.id }
        private struct Output: Decodable, Sendable { let id: String? }
        fileprivate let materials: [Material]?
        fileprivate var materialNames: [String: String] = [:]
        fileprivate(set) var marketIDs: [String: String]?
        private enum CodingKeys: String, CodingKey { case id, slug, name, extra, dish, materials, output, outputQty }
        fileprivate var language = "eng"
        public var title: String { name.localized(language) ?? slug }
        public var ingredients: String? { fact("Ingredients") }
        public var station: String? { dish?.cookware?.localized(language) ?? fact("Cooked in") }
        public var neighborTeacher: String? { dish?.neighborTeacher(in: language) }
        var sourceType: String? { dish?.sourceType }
        var chefLevel: Int? { dish?.sourceChefLevel }
        var sourceText: String? { dish?.sourceText }
        public var cookwareMemo: String? { MemoGuide.applianceMemo(for: station, language: language) }
        public var quality: String? { fact("Quality") }
        public var isMaterialCraft: Bool { dish == nil && materials?.isEmpty == false }
        public var materialRequirements: [RecipeRequirement] {
            Self.requirements(materials ?? [], names: materialNames, language: language)
        }

        static func requirements(_ materials: [Material], names: [String: String], language: String = "eng") -> [RecipeRequirement] {
            materials.map { row in
                guard let id = row.item?.id, !id.isEmpty else {
                    return RecipeRequirement(label: row.item?.name?.localized(language) ?? "Material", quantity: row.qty, choices: [], partial: true)
                }
                let name = names[id] ?? row.item?.name?.localized(language) ?? id
                return RecipeRequirement(label: name, quantity: row.qty, choices: [.init(id: id, name: name)], partial: false)
            }
        }
        /// Value only the particular stacks allocated to this cook, including repeated uses of one stack.
        func rawValue(for packing: RecipePacking) -> Double? {
            guard packing.covered, !packing.ingredientUses.isEmpty else { return nil }
            let slots = dish?.slots ?? []
            let prices = Dictionary(grouping: slots.flatMap(\.listedPrices), by: \.id)
            var total = 0.0
            for (id, amount) in packing.ingredientUses {
                guard let options = prices[id], let first = options.first?.price,
                      options.allSatisfy({ $0.price == first }) else { return nil }
                total += first * Double(amount)
            }
            return total.isFinite ? total : nil
        }

        public var source: URL { URL(string: "https://miracleparade.com/recipes/")!.appendingPathComponent(slug) }

        private func fact(_ label: String) -> String? { extra?.first { $0.label.eng == label }?.value.localized(language) }
        typealias LocalText = IngredientTables.LocalText
        struct Material: Decodable, Sendable { let qty: Int?; let item: MaterialItem? }
        struct MaterialItem: Decodable, Sendable { let id: String?; let name: LocalText? }
        private struct Fact: Decodable, Sendable { let label, value: LocalText }
        public struct Dish: Decodable, Sendable {
            public fileprivate(set) var slots: [Slot]?
            fileprivate let cookware: LocalText?
            private let source: Source?
            fileprivate var sourceType: String? { source?.type }
            fileprivate var sourceText: String? { source?.text?.eng }
            /// The Chef Level a recipe taught by the Chef track asks for. Any other source lists none.
            fileprivate var sourceChefLevel: Int? { source?.type == "chef" ? source?.chefLevel?.value : nil }
            fileprivate func neighborTeacher(in language: String) -> String? {
                guard source?.type == "neighbor" else { return nil }
                return source?.neighbor?.name?.localized(language)
            }

            private struct Source: Decodable, Sendable {
                let type: String?
                let text: LocalText?
                let neighbor: Neighbor?
                let chefLevel: Level?
                struct Neighbor: Decodable, Sendable { let name: LocalText? }
                /// An unfamiliar shape leaves the level unknown. It never hides the whole card.
                struct Level: Decodable, Sendable {
                    let value: Int?
                    init(from decoder: Decoder) throws { value = try? decoder.singleValueContainer().decode(Int.self) }
                }
            }

            /// One line to read. A card repeats an ingredient the dish needs twice.
            public struct IngredientRow: Equatable, Sendable {
                public fileprivate(set) var quantity: Int?
                public let title: String
                public let examples: [String]
            }

            public var ingredientRows: [IngredientRow] {
                (slots ?? []).reduce(into: []) { rows, slot in
                    let row = IngredientRow(quantity: slot.qty, title: slot.title, examples: slot.examples)
                    guard let quantity = slot.qty, let match = rows.firstIndex(where: {
                        $0.quantity != nil && $0.title == row.title && $0.examples == row.examples
                    }), let earlier = rows[match].quantity else { return rows.append(row) }
                    rows[match].quantity = earlier + quantity
                }
            }

            public struct Slot: Decodable, Sendable {
                private let label: LocalText
                fileprivate var language = "eng"
                public let qty: Int?
                private let options: [Option]?
                private let grade: Grade?
                /// The whole list rebuilt from the public tables. Never part of the card itself.
                fileprivate var completion: Completion?
                private enum CodingKeys: String, CodingKey { case label, qty, options, grade }
                fileprivate struct Completion: Sendable {
                    let choices: [RecipeIngredient]
                    let examples: Int
                    let partial: Bool
                    let prices: [(id: String, price: Double)]
                }
                var gradeName: String? { grade?.name }
                public var title: String {
                    let name = label.localized(language) ?? "Ingredient"
                    guard let grade else { return name }
                    return name + (grade.name.map { " · \($0) grade" } ?? " · check grade")
                }

                // An unfamiliar grade still rules out an unqualified purchase suggestion.
                private struct Grade: Decodable, Sendable {
                    let name: String?
                    init(from decoder: Decoder) throws {
                        let value = try decoder.singleValueContainer()
                        name = try? value.decode(String.self)
                    }
                }
                public var examples: [String] {
                    var seen = Set<String>()
                    return (options ?? []).flatMap { $0.fits ?? [] }.compactMap { $0.name.localized(language) }.filter { seen.insert($0).inserted }
                }
                var listedPrices: [(id: String, price: Double)] {
                    let examples = (options ?? []).flatMap { $0.fits ?? [] }.compactMap { item -> (id: String, price: Double)? in
                        guard let id = item.id, let price = item.sellPrice, price.isFinite, price >= 0 else { return nil }
                        return (id, price)
                    }
                    return examples + (completion?.prices ?? [])
                }
                var requirement: RecipeRequirement {
                    let items = (options ?? []).flatMap { $0.fits ?? [] }
                    var seen = Set<String>()
                    let choices: [RecipeIngredient] = items.compactMap { item in
                        guard let id = item.id, !id.isEmpty, seen.insert(id).inserted else { return nil }
                        return RecipeIngredient(id: id, name: item.name.localized(language) ?? id)
                    }
                    let partial = options?.contains { $0.partial == true || $0.fits == nil } != false
                        || items.contains { $0.id?.isEmpty != false }
                    // The completed list keeps the card's own examples first and stays partial unless it agrees with the card.
                    return RecipeRequirement(label: title, quantity: qty, choices: completion?.choices ?? choices,
                                             partial: completion.map { $0.partial || partial } ?? partial,
                                             requiresGradeCheck: grade == nil ? nil : true,
                                             examples: completion?.examples)
                }

                /// A card whose examples already match its total needs no table.
                fileprivate var needsTables: Bool { (options ?? []).contains { $0.needsTable } }
                fileprivate var listsLess: Bool { (options ?? []).contains { $0.listsLess } }
                /// Only a slot with creature examples needs the larger creature table.
                fileprivate var needsCreatures: Bool {
                    (options ?? []).contains { option in (option.fits ?? []).contains { $0.kind == "critter" } }
                }

                /// Add every table member that fits, keeping the card's examples first.
                /// The slot stays partial unless the rebuilt list agrees with the card's own total for every option.
                mutating func complete(using tables: IngredientTables?) {
                    guard (options ?? []).contains(where: \.listsLess) else { return }
                    let wanted: Int? = grade.flatMap { IngredientTables.grades[($0.name ?? "").lowercased()] }
                    // An unfamiliar grade cannot be matched to the tables, so only the card's own examples count.
                    let usable = (grade == nil || wanted != nil) ? tables : nil
                    var examples: [RecipeIngredient] = []
                    var others: [RecipeIngredient] = []
                    var prices: [(id: String, price: Double)] = []
                    var seen = Set<String>()
                    var agrees = true
                    for option in options ?? [] {
                        let fits = (option.fits ?? []).compactMap { item -> RecipeIngredient? in
                            guard let id = item.id, !id.isEmpty else { return nil }
                            return RecipeIngredient(id: id, name: item.name.localized(language) ?? id)
                        }
                        var mine = Set(fits.map(\.id))
                        for item in fits where seen.insert(item.id).inserted { examples.append(item) }
                        if let usable, option.classKey != nil {
                            for key in usable.keys(classKey: option.classKey, exampleIDs: fits.map(\.id)) {
                                for member in usable.members[key] ?? [] where wanted.map({ $0 == member.grade }) ?? true {
                                    mine.insert(member.id)
                                    if seen.insert(member.id).inserted {
                                        others.append(.init(id: member.id, name: member.name))
                                        if let price = member.price { prices.append((member.id, price)) }
                                    }
                                }
                            }
                        }
                        // A card with no total makes no claim beyond its own partial flag.
                        agrees = agrees && option.partial != true && (option.count.map { $0 == mine.count } ?? true)
                    }
                    completion = Completion(choices: examples + others, examples: examples.count, partial: !agrees, prices: prices)
                }
                private struct Option: Decodable, Sendable {
                    let partial: Bool?
                    let fits: [Item]?
                    let count: Int?
                    let classKey: String?
                    /// The card says more fits than it lists, or admits its own list is incomplete.
                    var listsLess: Bool { partial == true || (count ?? 0) > (fits?.count ?? 0) }
                    var needsTable: Bool { classKey != nil && listsLess }
                    struct Item: Decodable, Sendable {
                        let id: String?
                        let kind: String?
                        let name: LocalText
                        let sellPrice: Double?

                        enum CodingKeys: String, CodingKey { case id, kind, name, sellPrice }

                        init(from decoder: Decoder) throws {
                            let fields = try decoder.container(keyedBy: CodingKeys.self)
                            id = try fields.decodeIfPresent(String.self, forKey: .id)
                            kind = try? fields.decode(String.self, forKey: .kind)
                            name = try fields.decode(LocalText.self, forKey: .name)
                            // A missing numeric price still leaves an exact usable ingredient option.
                            let price = try? fields.decode(CatalogueValue.self, forKey: .sellPrice)
                            sellPrice = price?.listedPrice ?? price?["game"]?.listedPrice
                        }
                    }
                }
            }
        }
    }

    public struct CraftLead: Decodable, Identifiable, Sendable {
        public let id, slug: String
        private let name: [String: String]?
        private let output: Output?
        /// Units made by one craft. Only a positive whole number is a published yield.
        public let outputQty: Int?
        private struct Output: Decodable, Sendable { let id: String? }
        let materials: [Recipe.Material]?
        private enum CodingKeys: String, CodingKey { case id, slug, name, output, outputQty, materials }
        public var outputID: String? { output?.id }
        public var title: String { displayTitle("eng") }
        func displayTitle(_ language: String) -> String { name?.gameName(language) ?? slug }

        public init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            id = try fields.decode(String.self, forKey: .id)
            slug = try fields.decode(String.self, forKey: .slug)
            name = try fields.decodeIfPresent([String: String].self, forKey: .name)
            output = try fields.decodeIfPresent(Output.self, forKey: .output)
            // An unusual yield leaves this recipe listed with an unknown output.
            let yield = try? fields.decodeIfPresent(Int.self, forKey: .outputQty)
            outputQty = yield.flatMap { $0 > 0 ? $0 : nil }
            materials = try? fields.decodeIfPresent([Recipe.Material].self, forKey: .materials)
        }
    }

    /// Fetch the public recipe index once and match exact output IDs on-device.
    public func craftingRecipes(for ids: Set<String>) async throws -> [CraftLead] {
        let index = try await craftingIndex()
        return index.filter { $0.outputID.map(ids.contains) == true }
    }

    func craftingIndex() async throws -> [CraftLead] {
        try await reader.read([CraftLead].self, path: "recipe", route: "recipe-list", params: [])
    }

    public func search(_ query: String, language: String = "eng") async throws -> [Recipe] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { throw Failure.invalidQuery }
        if language != "eng" {
            let rows = try await reader.read([Recipe].self, path: "recipe", route: "recipe-list", params: [],
                                             language: language, publicGuide: true)
            let key = Self.catalogueNameKey(query)
            var exact: [Recipe] = []
            var partial: [Recipe] = []
            for var row in rows {
                row.language = language
                let keys = [row.title, row.name.eng].compactMap { $0 }.map(Self.catalogueNameKey)
                if keys.contains(key) { exact.append(row) }
                else if keys.contains(where: { $0.contains(key) }) { partial.append(row) }
            }
            return exact + Array(partial.prefix(max(0, 12 - exact.count)))
        }
        let params = [URLQueryItem(name: "q", value: query), .init(name: "locale", value: "eng"), .init(name: "limit", value: "12")]
        return try await reader.read([Recipe].self, path: "recipe", route: "recipe-list", params: params)
    }

    /// Sprout compares public titles locally, including English aliases, without sending the question.
    public func localRecipeMatches(_ text: String, language: String) async throws -> [(title: String, slug: String)] {
        let key = Self.catalogueNameKey(text)
        guard !key.isEmpty else { throw Failure.invalidQuery }
        struct Listing: Decodable, Sendable {
            let slug: String
            let name: IngredientTables.LocalText?
            let extra: [Fact]?
            struct Fact: Decodable, Sendable { let label, value: IngredientTables.LocalText? }
        }
        let rows = try await reader.read([Listing].self, path: "recipe", route: "recipe-list", params: [], language: language)
        let words = key.split { !$0.isLetter && !$0.isNumber }
        var exact: [(title: String, slug: String)] = []
        var partial: [(title: String, slug: String)] = []
        for row in rows {
            let title = row.name?.localized(language) ?? row.slug
            let names = [title, row.name?.eng].compactMap { $0 }.map(Self.catalogueNameKey)
            if names.contains(key) {
                exact.append((title, row.slug))
                continue
            }
            let ingredients = row.extra?.first { $0.label?.eng == "Ingredients" }?.value
            let labels = names + [ingredients?.eng, ingredients?.localized(language)].compactMap { $0 }.map(Self.catalogueNameKey)
            if !words.isEmpty && words.allSatisfy({ word in labels.contains { $0.contains(word) } }) {
                partial.append((title, row.slug))
            }
        }
        return exact.isEmpty ? Array(partial.prefix(12)) : exact
    }

    public func recipe(_ slug: String, language: String = "eng") async throws -> Recipe {
        guard slug.range(of: #"^[a-z0-9][a-z0-9-]{0,119}$"#, options: .regularExpression) != nil else { throw Failure.invalidSlug }
        var recipe = try await reader.read(Recipe.self, path: "recipe/" + slug, route: "recipe-detail", params: [], language: language, publicGuide: true)
        recipe.language = language
        let materialIDs = Set((recipe.materials ?? []).compactMap { $0.item?.id }.filter { !$0.isEmpty })
        if !materialIDs.isEmpty {
            do {
                let items = try await reader.read([Recipe.MaterialItem].self, path: "entities", route: "entity-names",
                    params: [.init(name: "ids", value: materialIDs.sorted().joined(separator: ","))], language: language)
                for item in items {
                    if let id = item.id, materialIDs.contains(id), let name = item.name?.localized(language), !name.isEmpty {
                        recipe.materialNames[id] = name
                    }
                }
            } catch {
                try Task.checkCancellation()
                // Material IDs and quantities still identify the required stacks when names are unavailable.
            }
        }
        try await completeSlots(&recipe, language: language)
        let ids = materialIDs.union((recipe.dish?.slots ?? []).flatMap { $0.requirement.choices.map(\.id) })
        recipe.marketIDs = try await reader.marketIDs(for: ids)
        return recipe
    }

    /// A voyage can use only the whole public recipe list, never a player-selected detail URL.
    func voyageRecipe(_ name: String, language: String) async throws -> SavedRecipe? {
        let rows = try await reader.wholeTable([Recipe].self, path: "recipe", route: "recipe-list", language: language).table
        let key = Self.catalogueNameKey(name)
        let matches = rows.filter { row in
            [row.id, row.slug, row.name.eng, row.name.localized(language)].compactMap { $0 }
                .map(Self.catalogueNameKey)
                // Furniture designs carry a card label before the piece: "Inspo Card: Oak Shelf".
                .contains { $0 == key || $0.split(separator: ":", maxSplits: 1).last.map(String.init).map(Self.catalogueNameKey) == key }
        }
        guard matches.count == 1, var recipe = matches.first else { return nil }
        recipe.language = language
        try await completeSlots(&recipe, language: language)
        return SavedRecipe(recipe)
    }

    private func completeSlots(_ recipe: inout Recipe, language: String) async throws {
        if var slots = recipe.dish?.slots {
            for index in slots.indices { slots[index].language = language }
            // A failed table read leaves the card's own examples, and the slot says more may fit.
            var tables: IngredientTables?
            if slots.contains(where: \.needsTables) {
                tables = try await ingredientTables(creatures: slots.contains { $0.needsTables && $0.needsCreatures }, language: language)
            }
            for index in slots.indices { slots[index].complete(using: tables) }
            recipe.dish?.slots = slots
        }
    }
}

extension CatalogueReader {
    /// Only confirmed grades can link a gift or recipe ingredient to a market stack.
    func marketIDs(for ids: Set<String>) async throws -> [String: String]? {
        guard ids.contains(where: { $0.hasPrefix("forage.") || $0.hasPrefix("crop.") }) else { return [:] }
        do {
            let grades = try await cropGrades()
            guard !grades.isEmpty else { return nil }
            return Dictionary(uniqueKeysWithValues: grades.filter { ids.contains($0.id) }.map { ($0.id, $0.itemID) })
        } catch {
            try Task.checkCancellation()
            // The public instructions remain useful when the grade table is unavailable.
            return nil
        }
    }
}
