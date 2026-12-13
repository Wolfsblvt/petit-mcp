import Foundation

private func cookingConditions(level: Int?, cookware: String?) -> String {
    (level.map { "Chef Lv. \($0)" } ?? "Check Chef Level") + " · " + (cookware ?? "Check cookware")
}

/// Alternative dishes are tried against the same counts. Combining orders belongs to packRecipes.
public struct PantryMenu: Sendable {
    public struct Dish: Identifiable, Sendable {
        public let id: String
        public let recipe: SavedRecipe
        public let goalID: UUID?
        public let detail: RecipeGuide.Recipe?
        public let level: Int?
        public let cookware: String?

        public var conditions: String {
            if goalID != nil { return recipe.station ?? "" }
            return cookingConditions(level: level, cookware: cookware)
        }
    }

    public struct Choice: Identifiable, Sendable {
        public let dish: Dish
        public let packing: RecipePacking
        public var id: String { dish.id }
    }

    public let dishes: [Dish]
    public let total: Int
    public let nextOffset: Int?
    public let unavailable: [String]

    public static func saved(in plan: PlayGoals) -> Self {
        let dishes = plan.goals.compactMap { goal -> Dish? in
            guard let recipe = goal.recipe, !recipe.isMaterialCraft else { return nil }
            return Dish(id: goal.id.uuidString, recipe: recipe, goalID: goal.id, detail: nil,
                        level: nil, cookware: recipe.station)
        }
        return Self(dishes: dishes, total: dishes.count, nextOffset: nil, unavailable: [])
    }

    public func choices(in plan: PlayGoals) -> [Choice] {
        dishes.map { Choice(dish: $0, packing: $0.recipe.packing(in: plan)) }.sorted {
            if $0.packing.covered != $1.packing.covered { return $0.packing.covered }
            return $0.dish.recipe.title < $1.dish.recipe.title
        }
    }
}

private struct CookingTable: Decodable, Sendable {
    let sections: [Section]
    struct Section: Decodable, Sendable {
        let id: String
        let rows: [Row]
    }
    struct Row: Decodable, Sendable {
        let chef: Int?
        let cookware: Text?
        let dish: [Reference]?
    }
    struct Reference: Decodable, Sendable { let ref: String?; let name: Text? }
    struct Text: Decodable, Sendable { let eng: String? }
}

/// One public cooking table. Filter and join the player's named reports on the device.
public struct DishGuide: Sendable {
    public struct Dish: Identifiable, Sendable {
        public let id: String
        public let name: String?
        public let slug: String?
        public let level: Int?
        public let cookware: String?

        public var conditions: String {
            cookingConditions(level: level, cookware: cookware)
        }
    }

    public struct Idea: Identifiable, Sendable {
        public let dish: Dish
        public let title: String
        public let entry: CollectionNote?
        public let conditionsUnknown: Bool
        public let ambiguous: Bool
        public var id: String { dish.id }
        public var status: String {
            if ambiguous { return "Several recipes share this name" }
            return entry == nil ? "Unrecorded" : "Wanted"
        }
    }

    let dishes: [Dish]

    fileprivate func matching(chefLevel: Int?, cookware: String?) -> [Dish] {
        var seen = Set<String>()
        return dishes.filter { dish in
            if let chefLevel, let level = dish.level, level > chefLevel { return false }
            if let cookware, let station = dish.cookware,
               station.caseInsensitiveCompare(cookware) != .orderedSame { return false }
            return seen.insert(dish.id).inserted
        }
    }

    /// The journal identifies dishes by name. A shared title cannot prove which recipe was found.
    public func ideas(in plan: PlayGoals, chefLevel: Int?, cookware: String?) -> [Idea] {
        var ids: [String: Set<String>] = [:]
        for dish in dishes {
            if let name = dish.name { ids[name.lowercased(), default: []].insert(dish.id) }
        }
        var result: [Idea] = []
        for dish in matching(chefLevel: chefLevel, cookware: cookware) {
            guard let title = dish.name, !title.isEmpty else { continue }
            let ambiguous = (ids[title.lowercased()]?.count ?? 0) > 1
            let entry = ambiguous ? nil : plan.collectionEntry(named: title, category: .dishes)
            guard entry?.state != .discovered else { continue }
            let unknown = (chefLevel != nil && dish.level == nil) || (cookware != nil && dish.cookware == nil)
            result.append(Idea(dish: dish, title: title, entry: entry, conditionsUnknown: unknown, ambiguous: ambiguous))
        }
        result.sort { a, b in
            if a.conditionsUnknown != b.conditionsUnknown { return !a.conditionsUnknown }
            if (a.entry == nil) != (b.entry == nil) { return a.entry != nil }
            let left = a.dish.level ?? Int.max, right = b.dish.level ?? Int.max
            if left != right { return left < right }
            if a.title != b.title { return a.title < b.title }
            return a.id < b.id
        }
        return result
    }

    public static let sample = DishGuide(dishes: [
        Dish(id: "sample.loaf", name: "Sample Garden Loaf", slug: nil, level: 1, cookware: "Oven"),
        Dish(id: "sample.crackers", name: "Sample Wheat Crackers", slug: nil, level: 2, cookware: "Oven")
    ])
}

extension RecipeGuide {
    /// Read the catalogue once for the list. Only a selected recipe needs ingredient details.
    public func dishGuide() async throws -> DishGuide {
        let table = try await reader.read(CookingTable.self, path: "datasets/cooking", route: "cooking", params: [])
        guard let rows = table.sections.first(where: { $0.id == "dishes" })?.rows else { throw Failure.unavailable }
        struct Listing: Decodable, Sendable { let id: String; let slug: String; let name: CookingTable.Text? }
        let index = try await reader.read([Listing].self, path: "recipe", route: "recipe-list", params: [])
        let listings = Dictionary(grouping: index, by: \.id)
        var dishes: [DishGuide.Dish] = []
        for row in rows {
            for item in row.dish ?? [] {
                guard let id = item.ref, id.hasPrefix("recipe.") else { continue }
                let link = listings[id]?.count == 1 ? listings[id]?.first : nil
                let name = (item.name?.eng ?? link?.name?.eng)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let station = row.cookware?.eng?.trimmingCharacters(in: .whitespacesAndNewlines)
                dishes.append(.init(id: id, name: name, slug: link?.slug,
                                    level: row.chef.flatMap { $0 > 0 ? $0 : nil },
                                    cookware: station?.isEmpty == true ? nil : station))
            }
        }
        return DishGuide(dishes: dishes)
    }

    /// The public menu lacks ingredient slots. Request details only for the page the player is comparing.
    public func menu(chefLevel: Int?, cookware: String?, offset: Int) async throws -> PantryMenu {
        guard offset >= 0, chefLevel.map({ $0 > 0 }) ?? true else { throw Failure.invalidQuery }
        let guide = try await dishGuide()
        let matches = guide.matching(chefLevel: chefLevel, cookware: cookware)
        let page = matches.dropFirst(offset).prefix(5)
        var dishes: [PantryMenu.Dish] = []
        var unavailable: [String] = []
        for row in page {
            let id = row.id
            try Task.checkCancellation()
            guard let slug = row.slug else {
                unavailable.append(id)
                continue
            }
            do {
                let detail = try await recipe(slug)
                guard detail.id == id, !detail.isMaterialCraft else { throw Failure.missing }
                dishes.append(.init(id: id, recipe: SavedRecipe(detail), goalID: nil, detail: detail,
                                    level: row.level, cookware: row.cookware))
            } catch Failure.missing {
                unavailable.append(slug)
            }
        }
        let end = offset + page.count
        return PantryMenu(dishes: dishes, total: matches.count, nextOffset: end < matches.count ? end : nil,
                          unavailable: unavailable)
    }
}
