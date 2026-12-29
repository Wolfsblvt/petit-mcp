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
    private var acquisition: [String: [String]] = [:]
    private var ordinarySource: Set<String> = []
    private var dishes: [Dish] = []
    private let language: String
    private static let fish = ["Freshwater Fish", "Saltwater Fish", "Freshwater and Saltwater Fish"]
    private static let seafood = ["Seafood", "Shellfish", "Crab", "Lobster", "Sea Urchin", "Shrimp"]
    private static let foodGroups = Set(fish + seafood + ["Fish", "Grains", "Vegetable", "Vegetables", "Fruit", "Mushroom"])
    private static let acquisitionFacts: Set<String> = [
        "How to get", "Obtained from", "Grown from", "Grows on", "Habitat", "Distribution", "Islets", "Seed unlocked", "Galaxy"
    ]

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
        acquisition[id] = row.extra.compactMap { fact in
            guard let label = fact.label?.eng, Self.acquisitionFacts.contains(label),
                  let value = fact.value?.localized(language) else { return nil }
            return (fact.label?.localized(language) ?? label) + " · " + value
        }
        let specialized = row.extra.contains { fact in
            switch fact.label?.eng {
            case "Distribution": return fact.value?.eng != "All Regions"
            case "Grade": return fact.value?.eng != "Regular"
            default: return false
            }
        }
        if !specialized { ordinarySource.insert(id) }
        for name in [row.name?.eng, row.name?.names[language]].compactMap({ $0 }) {
            named[RecipeGuide.catalogueNameKey(name), default: []].insert(id)
        }
        let groups = (row.countsAs ?? []).compactMap(\.name) + [row.creatureClass].compactMap { $0 }
        for group in groups {
            guard let label = group.eng else { continue }
            members[label, default: []].insert(id)
            register(label, group.names[language])
        }
        if let kind = row.creatureClass?.eng, Self.fish.contains(kind) { members["Fish", default: []].insert(id) }
        if let kind = row.creatureClass?.eng, Self.seafood.contains(kind) { members["Seafood", default: []].insert(id) }
    }

    private mutating func register(_ label: String, _ local: String?) {
        for name in [label, local].compactMap({ $0 }) {
            let key = RecipeGuide.catalogueNameKey(name)
            if titles[key] == nil { titles[key] = label }
            if Self.foodGroups.contains(label) {
                for form in BagChange(name: name, amount: 1).spellings.dropFirst() {
                    let key = RecipeGuide.catalogueNameKey(form)
                    if titles[key] == nil { titles[key] = label }
                }
            }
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
            let food = group.map(groupMembers) ?? named[key] ?? []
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

    private func groupMembers(_ group: String) -> Set<String> {
        members[group] ?? (group == "Vegetable" ? members["Vegetables"] ?? [] : [])
    }

    private func group(_ words: String) -> String? {
        BagChange(name: words, amount: 1).spellings
            .compactMap { titles[RecipeGuide.catalogueNameKey($0)] }.first(where: Self.foodGroups.contains)
    }

    private func whereToGet(_ group: String) -> [String] {
        var seen = Set<String>()
        var examples: [String] = []
        let candidates = groupMembers(group).sorted {
            let first = ordinarySource.contains($0), second = ordinarySource.contains($1)
            return first != second ? first : $0 < $1
        }
        for id in candidates {
            guard let name = displayNames[id], let facts = acquisition[id], !facts.isEmpty,
                  seen.insert(name).inserted else { continue }
            examples.append(([name] + facts).joined(separator: " · "))
            if examples.count == 2 { break }
        }
        return examples
    }

    func groupDishes(_ words: String, copy: AdviceLanguage = .tool) -> (ids: Set<String>, notes: [String])? {
        guard let group = group(words) else { return nil }
        let matches = taking([labels(words)])
        let notes = [copy.core("%@ · matched the public ingredient lines. Check exact choices and grades on the recipe card.", words)]
            + whereToGet(group)
        return (Set(matches.map(\.listing.id)), notes)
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

    func answer(clue: String, ingredients: [String], plan: PlayGoals, guide: DishGuide?, copy: AdviceLanguage = .tool) -> (lines: [String], dishes: [Dish])? {
        for word in ingredients {
            let ids = named[RecipeGuide.catalogueNameKey(word)] ?? []
            if group(word) == nil && ids.count > 1 {
                let choices = ids.sorted().map { "\(displayNames[$0] ?? $0) [\($0)]" }
                return ([copy.core("Which ingredient is “%@”? %@", word, copy.names(choices))], [])
            }
        }
        let (named, unknown) = foods(in: clue, listed: ingredients)
        guard !named.isEmpty || !unknown.isEmpty else { return nil }
        var lines: [String] = []
        if !unknown.isEmpty {
            lines.append(copy.core("Unrecognised ingredient: %@. Check the name before choosing a dish.", copy.names(unknown)))
            return (lines, [])
        }
        let matches = taking(Array(named.values))
        let names = copy.names(named.keys.sorted())
        if matches.isEmpty {
            lines.append(copy.core("No listed dish has a separate slot for every named ingredient: %@.", names))
            if named.count > 1 {
                for key in named.keys.sorted() {
                    let alone = taking([named[key]!])
                    lines.append(copy.coreCount("%2$@ alone · %1$lld dishes · %3$@", alone.count, key, copy.names(alone.prefix(3).map(title))))
                }
            }
        } else {
            lines.append(copy.coreCount("%1$lld dishes take all of %2$@ · one slot per ingredient. Check grades on the card.", matches.count, names))
            for dish in matches.prefix(10) {
                let listing = dish.listing
                let publicDish = guide?.recipeBookDish(id: listing.id)
                let station = listing.fact("Cooked in", language: language) ?? publicDish?.localStation ?? publicDish?.cookware
                let level = publicDish?.level.map { copy.core("Chef Level %@", $0) }
                let mark = plan.recipeBookEntries.first { $0.recipeID == listing.id }
                let legacy = plan.recipeCollectionEntry(named: listing.name?["eng"] ?? title(dish), recipeID: listing.id)
                let state = PlayGoals.recipeKnowledge(mark, legacy: legacy)
                let details = [title(dish), dish.line, station, level, copy.core("Recipe book: %@", state.label(copy: copy))].compactMap { $0 }
                lines.append(details.joined(separator: " · "))
            }
        }
        for word in named.keys.sorted() {
            if let group = group(word) { lines += whereToGet(group) }
        }
        return (lines, matches)
    }
}
