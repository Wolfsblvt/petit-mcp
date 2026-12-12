import Foundation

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
            return (level.map { "Chef Lv. \($0)" } ?? "Check Chef Level") + " · " + (cookware ?? "Check cookware")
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
    struct Reference: Decodable, Sendable { let ref: String? }
    struct Text: Decodable, Sendable { let eng: String? }
}

extension RecipeGuide {
    /// The public menu lacks ingredient slots. Request details only for the page the player is comparing.
    public func menu(chefLevel: Int?, cookware: String?, offset: Int) async throws -> PantryMenu {
        guard offset >= 0, chefLevel.map({ $0 > 0 }) ?? true else { throw Failure.invalidQuery }
        let table = try await reader.read(CookingTable.self, path: "datasets/cooking", route: "cooking", params: [])
        guard let rows = table.sections.first(where: { $0.id == "dishes" })?.rows else { throw Failure.unavailable }
        struct Listing: Decodable, Sendable { let id: String; let slug: String }
        let index = try await reader.read([Listing].self, path: "recipe", route: "recipe-list", params: [])
        let listings = Dictionary(grouping: index, by: \.id)
        var matches: [(id: String, row: CookingTable.Row)] = []
        var seen = Set<String>()
        for row in rows {
            if let chefLevel, let level = row.chef, level > chefLevel { continue }
            if let cookware, let station = row.cookware?.eng,
               station.caseInsensitiveCompare(cookware) != .orderedSame { continue }
            for item in row.dish ?? [] {
                guard let id = item.ref, id.hasPrefix("recipe."), seen.insert(id).inserted else { continue }
                matches.append((id, row))
            }
        }
        let page = matches.dropFirst(offset).prefix(5)
        var dishes: [PantryMenu.Dish] = []
        var unavailable: [String] = []
        for (id, row) in page {
            try Task.checkCancellation()
            guard let links = listings[id], links.count == 1, let slug = links.first?.slug else {
                unavailable.append(id)
                continue
            }
            do {
                let detail = try await recipe(slug)
                guard detail.id == id, !detail.isMaterialCraft else { throw Failure.missing }
                dishes.append(.init(id: id, recipe: SavedRecipe(detail), goalID: nil, detail: detail,
                                    level: row.chef, cookware: row.cookware?.eng))
            } catch Failure.missing {
                unavailable.append(slug)
            }
        }
        let end = offset + page.count
        return PantryMenu(dishes: dishes, total: matches.count, nextOffset: end < matches.count ? end : nil,
                          unavailable: unavailable)
    }
}
