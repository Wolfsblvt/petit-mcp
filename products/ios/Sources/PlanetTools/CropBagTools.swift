import Foundation
import MCP
import PlanetCore

enum CropBagTools {
    static let list = Tool(name: "get_crop_bag", title: "What crops have I counted?",
        description: "Read this planet’s player-reported crop quantities, exact market grade IDs and count dates.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": .object([:])],
        annotations: .init(readOnlyHint: true, openWorldHint: false))

    static let sale = Tool(name: "plan_bag_sale", title: "What surplus could I sell at the home shop?",
        description: "On request, compare this planet’s dated counts against the selected device home shop and board. Pass keep as units to reserve by exact item ID. The shop has no planet ID.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "keep": ["type": "object", "additionalProperties": ["type": "integer", "minimum": 0]]]],
        annotations: .init(readOnlyHint: true, openWorldHint: false))

    static let change = Tool(name: "change_crop_bag", title: "Record or forget a crop count",
        description: "Record or forget a player-reported count by market ID. For an ingredient or gift, use its catalogue item_id and pass the saved recipe or gift goal ID as recipe_goal_id. Zero is a known count.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["action", "item_id"],
            "properties": ["action": ["type": "string", "enum": ["record", "forget"]], "item_id": ["type": "string"],
                           "name": ["type": "string"], "quantity": ["type": "integer", "minimum": 0],
                           "recipe_goal_id": ["type": "string", "format": "uuid"]]],
        annotations: .init(readOnlyHint: false, openWorldHint: false))

    static func report(_ operation: String, arguments: [String: Value], journal: PlayGoalJournal,
                       scope: PlayGoalScope, shop: HomeShopReading?, sampleDate: Date?) async throws -> String {
        switch operation {
        case list.name:
            guard arguments.isEmpty else { throw MCPError.invalidParams("This operation takes no arguments.") }
            return try await journal.read(scope).bagReport
        case sale.name:
            var keep: [String: Int] = [:]
            if !arguments.isEmpty {
                guard arguments.count == 1, case .object(let values) = arguments["keep"] else {
                    throw MCPError.invalidParams("Supply a keep quantity by exact item ID.")
                }
                for (id, value) in values {
                    guard case .int(let count) = value, count >= 0 else { throw MCPError.invalidParams("Use nonnegative whole quantities.") }
                    keep[id] = count
                }
            }
            let plan = try await journal.read(scope)
            let prefix = sampleDate == nil ? "" : "Sample prices at the time of the reading.\n"
            return prefix + plan.bagSale(using: shop, keep: keep, at: sampleDate ?? .now)
        default:
            guard case .string(let action) = arguments["action"], case .string(let id) = arguments["item_id"],
                  !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPError.invalidParams("Choose record or forget and an exact market item ID.")
            }
            if let value = arguments["recipe_goal_id"] {
                guard case .string(let goalID) = value, let goal = UUID(uuidString: goalID) else {
                    throw MCPError.invalidParams("Use a saved recipe or gift goal ID.")
                }
                let count: Int?
                if action == "forget", arguments.count == 3 { count = nil }
                else if action == "record", arguments.count == 4, case .int(let n) = arguments["quantity"], n >= 0 { count = n }
                else { throw MCPError.invalidParams("Use the saved goal and item IDs, plus a quantity only when recording.") }
                do {
                    _ = try await journal.countIngredient(goalID: goal, itemID: id, quantity: count, in: scope)
                } catch PlayGoalJournal.InputError.missingGradeTable {
                    throw MCPError.invalidParams("Refresh the saved recipe or gift online to match its market grades.")
                }
                return count.map { "Recorded \($0) units of \(id)." } ?? "The count for \(id) is now unknown."
            }
            if action == "forget", arguments.count == 2 {
                return try await journal.forgetCrop(itemID: id, in: scope).bagReport
            }
            guard action == "record", case .int(let count) = arguments["quantity"], count >= 0,
                  arguments.keys.allSatisfy({ ["action", "item_id", "name", "quantity"].contains($0) }) else {
                throw MCPError.invalidParams("Recording a count requires a nonnegative whole quantity.")
            }
            var name: String?
            if let value = arguments["name"] {
                guard case .string(let text) = value else { throw MCPError.invalidParams("Use a crop name as text.") }
                name = text
            }
            return try await journal.recordCrop(itemID: id, name: name, quantity: count, in: scope).bagReport
        }
    }
}
