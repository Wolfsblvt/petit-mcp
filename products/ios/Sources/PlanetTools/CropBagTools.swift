import Foundation
import MCP
import PlanetCore

enum CropBagTools {
    static let reservedGoals: Value = [
        "type": "array", "items": ["type": "string", "format": "uuid"],
        "description": "Pack once for these open recipe or gift goals, even when skipped or outside the visit. Does not schedule them."
    ]

    static func reservations(_ value: Value?, in plan: PlayGoals) throws -> Set<UUID> {
        let ids = try LocalPlanetSession.openGoalIDs(value, in: plan)
        guard ids.isSubset(of: Set(plan.openPackingGoals.map(\.id))) else {
            throw MCPError.invalidParams("Only open recipes and gift visits can be packed.")
        }
        return ids
    }

    static let homeOnly: Value = ["type": "boolean", "description": "Use only home bids for this sale, without visiting buyers."]
    static let skipBuyers: Value = ["type": "array", "items": ["type": "string", "minLength": 1],
                                    "description": "Exact buyer Star Codes to ignore for this sale only."]
    static let harvestSchema: Value = [
        "type": "array", "minItems": 1, "maxItems": 100, "items": [
            "type": "object", "additionalProperties": false, "required": ["crop", "quantity"],
            "properties": ["crop": ["type": "string", "minLength": 1], "quantity": ["type": "integer", "minimum": 1]],
        ],
    ]

    static func harvestStacks(_ value: Value) throws -> [HarvestStack] {
        guard case .array(let rows) = value, (1...100).contains(rows.count) else {
            throw MCPError.invalidParams("Supply 1 to 100 harvest stacks.")
        }
        return try rows.map { row in
            guard case .object(let fields) = row, fields.count == 2, case .string(let crop) = fields["crop"],
                  !crop.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  case .int(let quantity) = fields["quantity"], quantity > 0 else {
                throw MCPError.invalidParams("Each stack needs a crop and a positive whole quantity.")
            }
            return HarvestStack(crop: crop, quantity: quantity)
        }
    }

    static func travel(_ arguments: [String: Value]) throws -> SaleTravel {
        guard case .bool(let home) = arguments["home_only"] ?? .bool(false),
              case .array(let codes) = arguments["skip_buyer_codes"] ?? .array([]) else {
            throw MCPError.invalidParams("Use true or false for home_only and an array of Star Codes for skip_buyer_codes.")
        }
        var skipped = Set<String>()
        for value in codes {
            guard case .string(let code) = value, !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPError.invalidParams("Supply a nonempty Star Code for each buyer to skip.")
            }
            skipped.insert(code)
        }
        return SaleTravel(homeOnly: home, skipped: skipped)
    }

    static let keepSchema: Value = ["type": "object", "additionalProperties": ["type": "integer", "minimum": 0]]

    static func quantitiesToKeep(_ value: Value?) throws -> [String: Int] {
        guard case .object(let values) = value ?? .object([:]) else {
            throw MCPError.invalidParams("Use keep quantities by exact market ID.")
        }
        return try values.mapValues { value in
            guard case .int(let count) = value, count >= 0 else { throw MCPError.invalidParams("Use nonnegative whole quantities.") }
            return count
        }
    }

    static let list = Tool(name: "get_crop_bag", title: "What’s in my backpack?",
        description: "Read this planet’s dated backpack counts, including crop market grades, catalogue ingredients and gifts, and personally named items. Personal labels do not establish crafting or sale eligibility. Ask for a new count when a recipe or gift may have used a stack.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": .object([:])],
        annotations: .init(readOnlyHint: true, openWorldHint: false))

    static let sale = Tool(name: "plan_bag_sale", title: "What surplus could I sell at the home shop?",
        description: "Compare this planet’s counts against the device shop and board (no planet ID). Pack one craft or gift per goal in Next up. Pass keep as minimum totals by exact market ID, including packed units. Set reserve_visit false only to ignore planned goals on request. Supply target_dough to sell the fewest surplus units for that amount.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "reserve_visit": ["type": "boolean", "default": true],
            "reserve_goal_ids": reservedGoals,
            "target_dough": ["type": "integer", "minimum": 1],
            "home_only": homeOnly, "skip_buyer_codes": skipBuyers,
            "available_minutes": LocalPlanetSession.visitMinutesSchema,
            "skip_goal_ids": LocalPlanetSession.skippedGoalsSchema,
            "first_goal_id": LocalPlanetSession.firstGoalSchema,
            "visit_estimates": LocalPlanetSession.visitEstimatesSchema,
            "keep": keepSchema]],
        annotations: .init(readOnlyHint: true, openWorldHint: false))

    static let normalPrices = Tool(name: "get_normal_sell_prices", title: "What are these worth at normal prices?",
        description: "Rank stacks by the catalogue's normal sell price. Use it when no live Starmigo price is saved or the player asks what something normally sells for. Give harvest as in-game names or exact IDs with quantities, or leave it out to price this planet's recorded bag surplus. The bag keeps one cook of each learned dish and what open goals need, and any minimum totals passed in keep by exact ID. Says that today's shop or a buyer may pay differently.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "harvest": harvestSchema, "keep": keepSchema]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static let change = Tool(name: "change_crop_bag", title: "Record crop counts or forget a count",
        description: "Use exact market IDs and absolute counts reported by the player. Record multiple crops together with additional_counts. Zero is a known count. Forget one item at a time. For a single ingredient or gift, use its catalogue item_id and pass its saved goal ID as recipe_goal_id.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["action", "item_id"],
            "properties": ["action": ["type": "string", "enum": ["record", "forget"]], "item_id": ["type": "string"],
                           "name": ["type": "string"], "quantity": ["type": "integer", "minimum": 0],
                           "additional_counts": ["type": "array", "items": [
                               "type": "object", "additionalProperties": false, "required": ["item_id", "quantity"],
                               "properties": ["item_id": ["type": "string"], "name": ["type": "string"],
                                              "quantity": ["type": "integer", "minimum": 0]]]],
                           "recipe_goal_id": ["type": "string", "format": "uuid"]]],
        annotations: .init(readOnlyHint: false, openWorldHint: false))

    static func report(_ operation: String, arguments: [String: Value], journal: PlayGoalJournal,
                       scope: PlayGoalScope, shop: HomeShopReading?, reader: CatalogueReader,
                       sampleDate: Date?) async throws -> String {
        switch operation {
        case list.name:
            guard arguments.isEmpty else { throw MCPError.invalidParams("This operation takes no arguments.") }
            return try await journal.read(scope).backpackReport
        case sale.name:
            guard Set(arguments.keys).isSubset(of: ["keep", "reserve_visit", "available_minutes", "skip_goal_ids",
                                                    "visit_estimates", "first_goal_id", "target_dough", "reserve_goal_ids",
                                                    "home_only", "skip_buyer_codes"]),
                  case .bool(let reserve) = arguments["reserve_visit"] ?? .bool(true) else {
                throw MCPError.invalidParams("Use true or false for reserve_visit and keep quantities by exact market ID.")
            }
            let keep = try quantitiesToKeep(arguments["keep"])
            let target = try LocalPlanetSession.doughTarget(arguments["target_dough"])
            let minutes = try LocalPlanetSession.visitMinutes(arguments["available_minutes"])
            let visit = try await LocalPlanetSession.visitPlan(journal.read(scope), estimates: arguments["visit_estimates"])
            let plan = if shop != nil { try await reader.marketSalePlan(visit) } else { visit }
            let skipped = try LocalPlanetSession.openGoalIDs(arguments["skip_goal_ids"], in: plan)
            let extra = try reservations(arguments["reserve_goal_ids"], in: plan)
            let first = try LocalPlanetSession.firstGoal(arguments["first_goal_id"], in: plan)
            let prefix = sampleDate == nil ? "" : "Sample prices at the time of the reading.\n"
            return prefix + plan.bagSale(using: shop, keep: keep, reserveVisit: reserve,
                                         availableMinutes: minutes, skipping: skipped, firstGoalID: first,
                                         reserveGoalIDs: extra, at: sampleDate ?? .now, targetDough: target,
                                         travel: try travel(arguments))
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
            var primary = arguments
            primary.removeValue(forKey: "action")
            guard action == "record", case .array(let extra) = primary.removeValue(forKey: "additional_counts") ?? .array([]) else {
                throw MCPError.invalidParams("Only a crop count report can include a list of additional counts.")
            }
            let counts = try ([Value.object(primary)] + extra).map { value -> (String, String?, Int) in
                guard case .object(let row) = value,
                      row.keys.allSatisfy({ ["item_id", "name", "quantity"].contains($0) }),
                      case .string(let key) = row["item_id"], case .int(let count) = row["quantity"], count >= 0 else {
                    throw MCPError.invalidParams("Each crop needs an exact market ID and a nonnegative whole quantity.")
                }
                guard let name = row["name"] else { return (key, nil, count) }
                guard case .string(let text) = name else { throw MCPError.invalidParams("Use a crop name as text.") }
                return (key, text, count)
            }
            do {
                return try await journal.recordCrops(counts, in: scope).bagReport
            } catch PlayGoalJournal.InputError.invalidBagCount {
                throw MCPError.invalidParams("No counts saved. Use a distinct, nonempty market ID for each crop grade.")
            }
        }
    }
}
