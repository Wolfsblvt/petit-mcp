import Foundation

/// Public ingredient lines preserve separate slots, including repeated ingredients and alternatives.
struct QuestPantry: Sendable {
    struct Listing: Decodable, Sendable {
        struct Fact: Decodable, Sendable {
            let label, value: [String: String]?
        }
        let id, slug: String
        let name: [String: String]?
        let extra: [Fact]?

        func fact(_ key: String, language: String) -> String? {
            let value = extra?.first { $0.label?["eng"] == key }?.value
            return value?[language] ?? value?["eng"]
        }
    }

    struct Dish: Sendable {
        let listing: Listing
        let slots: [[String]]
        let line: String
    }

    private var members: [String: Set<String>] = [:]
    private var titles: [String: String] = [:]
    private var named: [String: Set<String>] = [:]
    private var displayNames: [String: String] = [:]
    private var dishes: [Dish] = []
    private let language: String

    static func read(using reader: CatalogueReader, language: String) async throws -> Self {
        var pantry = Self(language: language)
        for table in IngredientTables.Table.allCases {
            let rows = try await IngredientTables.rows(using: reader, table: table, language: language)
            for row in rows { pantry.add(row) }
        }
        let recipes = try await reader.read([Listing].self, path: "recipe", route: "recipe-list", params: [], language: language)
        for recipe in recipes { pantry.add(recipe) }
        return pantry
    }

    init(language: String) { self.language = language }

    mutating func add(_ row: IngredientTables.Row) {
        guard let id = row.id else { return }
        displayNames[id] = row.name?.localized(language)
        for name in [row.name?.eng, row.name?.names[language]].compactMap({ $0 }) {
            named[RecipeGuide.catalogueNameKey(name), default: []].insert(id)
        }
        let groups = (row.countsAs ?? []).compactMap(\.name) + [row.creatureClass].compactMap { $0 }
        for group in groups {
            guard let label = group.eng else { continue }
            members[label, default: []].insert(id)
            register(label, group.names[language])
        }
        if let kind = row.creatureClass?.eng {
            let group = ["Freshwater Fish", "Saltwater Fish"].contains(kind) ? "Fish" : "Seafood"
            members[group, default: []].insert(id)
        }
    }

    private mutating func register(_ label: String, _ local: String?) {
        for name in [label, local].compactMap({ $0 }) {
            let key = RecipeGuide.catalogueNameKey(name)
            if titles[key] == nil { titles[key] = label }
        }
    }

    static func slots(_ line: String) -> [[String]] {
        line.components(separatedBy: " + ").map { part in
            part.replacingOccurrences(of: #"\s*[(（][^()（）]*[)）]$"#, with: "", options: .regularExpression)
                .components(separatedBy: " / ")
        }
    }

    mutating func add(_ recipe: Listing) {
        guard let english = recipe.fact("Ingredients", language: "eng"), !english.isEmpty else { return }
        let line = recipe.fact("Ingredients", language: language) ?? english
        let slots = Self.slots(english)
        let local = Self.slots(line)
        if slots.map(\.count) == local.map(\.count) {
            for (label, title) in zip(slots.flatMap { $0 }, local.flatMap { $0 }) { register(label, title) }
        }
        dishes.append(Dish(listing: recipe, slots: slots, line: line))
    }

    /// The food itself, its wider groups and the narrower kinds that fit a named group.
    private func labels(_ words: String) -> Set<String> {
        let forms = BagChange(name: words, amount: 1).spellings
        for word in forms {
            let key = RecipeGuide.catalogueNameKey(word)
            let group = titles[key]
            let food = group.flatMap { members[$0] } ?? named[key] ?? []
            var labels = Set<String>()
            if let group { labels.insert(group) }
            if !food.isEmpty {
                for (label, items) in members where food.isSubset(of: items) || items.isSubset(of: food) {
                    labels.insert(label)
                }
            }
            if !labels.isEmpty { return labels }
        }
        return []
    }

    private func foods(in clue: String, listed: [String]) -> (named: [String: Set<String>], unknown: [String]) {
        var result: [String: Set<String>] = [:]
        var unknown: [String] = []
        var seen = Set<String>()
        func add(_ name: String, _ options: Set<String>) {
            let keys = BagChange(name: name, amount: 1).spellings.map(RecipeGuide.catalogueNameKey)
            guard seen.isDisjoint(with: keys) else { return }
            seen.formUnion(keys)
            if options.isEmpty { unknown.append(name) }
            else { result[name] = options }
        }
        for name in listed { add(name, labels(name)) }
        var words = clue.split(whereSeparator: { !$0.isLetter && !$0.isNumber })[...]
        while !words.isEmpty {
            var consumed = 1
            for size in (1...min(3, words.count)).reversed() {
                let name = words.prefix(size).joined(separator: " ")
                let options = labels(name)
                if !options.isEmpty {
                    add(name, options)
                    consumed = size
                    break
                }
            }
            words = words.dropFirst(consumed)
        }
        return (result, unknown)
    }

    /// Try every assignment. A single vegetable slot cannot satisfy both tomato and carrot.
    private func fit(_ foods: ArraySlice<Set<String>>, slots: [[String]]) -> Int? {
        guard let first = foods.first else { return 0 }
        guard foods.count <= slots.count else { return nil }
        var best: Int?
        for (index, slot) in slots.enumerated() {
            let hits = first.intersection(slot)
            guard let cost = hits.map({ members[$0]?.count ?? 0 }).min() else { continue }
            var rest = slots
            rest.remove(at: index)
            if let after = fit(foods.dropFirst(), slots: rest) {
                best = min(best ?? Int.max, after + cost)
            }
        }
        return best
    }

    private func taking(_ foods: [Set<String>]) -> [Dish] {
        dishes.compactMap { dish -> (cost: Int, dish: Dish)? in
            guard let cost = fit(foods[...], slots: dish.slots) else { return nil }
            return (cost, dish)
        }.sorted { ($0.cost, $0.dish.slots.count, $0.dish.listing.id) < ($1.cost, $1.dish.slots.count, $1.dish.listing.id) }
            .map(\.dish)
    }

    private func title(_ dish: Dish) -> String {
        dish.listing.name?[language] ?? dish.listing.name?["eng"] ?? dish.listing.slug
    }

    /// A short ingredient line is a lead. Keep repeated slots distinct and expand each group locally.
    func bagDishes() -> [String: [RecipeRequirement]] {
        var result: [String: [RecipeRequirement]] = [:]
        for dish in dishes {
            result[dish.listing.id] = dish.slots.map { labels in
                let ids = labels.reduce(into: Set<String>()) { ids, label in
                    ids.formUnion(members[label] ?? [])
                    ids.formUnion(named[RecipeGuide.catalogueNameKey(label)] ?? [])
                }
                let choices = ids.sorted().map { RecipeIngredient(id: $0, name: displayNames[$0] ?? $0) }
                return RecipeRequirement(label: labels.joined(separator: " / "), quantity: 1, choices: choices, partial: true)
            }
        }
        return result
    }

    func answer(clue: String, ingredients: [String], plan: PlayGoals, guide: DishGuide?) -> (lines: [String], dishes: [Dish])? {
        for word in ingredients {
            let ids = named[RecipeGuide.catalogueNameKey(word)] ?? []
            if ids.count > 1 {
                let choices = ids.sorted().map { "\(displayNames[$0] ?? $0) [\($0)]" }
                return (["Which ingredient is “\(word)”? " + choices.joined(separator: ", ")], [])
            }
        }
        let (named, unknown) = foods(in: clue, listed: ingredients)
        guard !named.isEmpty || !unknown.isEmpty else { return nil }
        var lines: [String] = []
        if !unknown.isEmpty {
            lines.append("Unrecognised ingredient: " + unknown.joined(separator: ", ") + ". Check the name before choosing a dish.")
            return (lines, [])
        }
        let matches = taking(Array(named.values))
        let names = named.keys.sorted().joined(separator: ", ")
        if matches.isEmpty {
            lines.append("No listed dish has a separate slot for every named ingredient: \(names).")
            if named.count > 1 {
                for key in named.keys.sorted() {
                    let alone = taking([named[key]!])
                    lines.append("\(key) alone · \(alone.count) dishes · " + alone.prefix(3).map(title).joined(separator: ", "))
                }
            }
        } else {
            lines.append("\(matches.count) dishes take all of \(names) · one slot per ingredient. Check grades on the card.")
            for dish in matches.prefix(10) {
                let listing = dish.listing
                let publicDish = guide?.recipeBookDish(id: listing.id)
                let station = listing.fact("Cooked in", language: language) ?? publicDish?.localStation ?? publicDish?.cookware
                let level = publicDish?.level.map { "Chef Level \($0)" }
                let mark = plan.recipeBookEntries.first { $0.recipeID == listing.id }
                let legacy = plan.recipeCollectionEntry(named: listing.name?["eng"] ?? title(dish), recipeID: listing.id)
                let state = PlayGoals.recipeKnowledge(mark, legacy: legacy)
                let details = [title(dish), dish.line, station, level, "Recipe book: \(state)"].compactMap { $0 }
                lines.append(details.joined(separator: " · "))
            }
        }
        return (lines, matches)
    }
}
