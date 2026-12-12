import Foundation
import MCP
import PlanetCore

enum PantryLookup {
    static let tool = Tool(name: "find_dishes_from_my_bag", title: "What can I cook from this bag?",
        description: "Compare saved dishes offline by default, including completed goals. Set browse to true to check five public menu entries at a time with optional chef_level, cookware and offset. Each dish independently uses this planet’s dated counts.",
        inputSchema: ["type": "object", "additionalProperties": false,
                      "properties": ["browse": ["type": "boolean"], "chef_level": ["type": "integer", "minimum": 1],
                                     "cookware": ["type": "string", "minLength": 1],
                                     "offset": ["type": "integer", "minimum": 0]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func report(_ arguments: [String: Value], guide: RecipeGuide, plan: PlayGoals) async throws -> String {
        guard arguments.keys.allSatisfy({ ["browse", "chef_level", "cookware", "offset"].contains($0) }),
              case .bool(let browse) = arguments["browse"] ?? .bool(false),
              case .int(let offset) = arguments["offset"] ?? .int(0), offset >= 0,
              browse || arguments.keys.allSatisfy({ $0 == "browse" }) else {
            throw MCPError.invalidParams("Set browse to true for menu filters or a nonnegative offset.")
        }
        var level: Int?
        if let value = arguments["chef_level"] {
            guard case .int(let number) = value, number > 0 else {
                throw MCPError.invalidParams("Give a positive Chef Level.")
            }
            level = number
        }
        var station: String?
        if let value = arguments["cookware"] {
            guard case .string(let name) = value, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPError.invalidParams("Give the cookware name.")
            }
            station = name.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let menu: PantryMenu
        if browse { menu = try await guide.menu(chefLevel: level, cookware: station, offset: offset) }
        else { menu = .saved(in: plan) }
        var lines = [browse ? "Miracle Parade · \(menu.total) possible dishes across all pages."
                            : "Offline · \(menu.total) saved cooking goals, including completed ones."]
        lines.append("Compare these alternatives separately. Confirm your unlocks, Chef Level and cookware in game. Missing conditions are unconfirmed.")
        if menu.dishes.isEmpty {
            lines.append(browse ? "No dishes checked on this page." : "Save a cooking goal or use browse to check the public menu.")
        }
        for choice in menu.choices(in: plan) {
            let dish = choice.dish
            let key = dish.goalID.map { "saved_goal_id: " + $0.uuidString } ?? "slug: " + dish.recipe.slug
            lines.append([dish.recipe.title, key, dish.conditions, choice.packing.nextAction].filter { !$0.isEmpty }.joined(separator: " · "))
        }
        if !menu.unavailable.isEmpty { lines.append("Missing details: " + menu.unavailable.joined(separator: ", ")) }
        if let next = menu.nextOffset { lines.append("Next offset: \(next). Keep the same filters and browse enabled.") }
        return lines.joined(separator: "\n")
    }
}
