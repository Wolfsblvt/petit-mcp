import Foundation
import MCP
import PlanetCore

/// Both questions work without a planet. Only an explicit request can bring in its saved counts.
enum OutfitAndCraftLookup {
    private static let name: Value = ["type": "string", "minLength": 1, "maxLength": 300]
    private static let amount: Value = ["type": "integer", "minimum": 0, "maximum": 1000000000]

    private static func list(_ limit: Int) -> Value {
        ["type": "array", "minItems": 1, "maxItems": .int(limit), "items": name]
    }

    private static let outfitFields: [String: Value] = [
        "feel": ["type": "string", "minLength": 1, "maxLength": 2000],
        "styles": list(12), "colors": list(12), "materials": list(12),
        "wearing": list(30), "have": list(30), "pieces": list(30), "set_name": name,
        "budget": ["type": "object", "additionalProperties": false, "required": ["amount", "currency"],
                   "properties": ["amount": amount, "currency": name]],
        "language": CatalogueLanguage.schema, "use_saved": ["type": "boolean"]
    ]

    static let outfit = Tool(name: "plan_outfit", title: "What should I wear?",
        description: "Suggest a player outfit, like a cool winter look in blue, or what goes with my Simple Long Jeans. Give the player's words in feel, their catalogue language and English styles, colors, materials and winter cues when translating. Use wearing for starting pieces, have for other owned pieces and use_saved for this planet’s dated wardrobe. Price a published set with set_name or an exact selection with pieces. Give budget with amount and currency. Explain the pairing separately from listed styles. Missing means ownership is unconfirmed or zero. Check stock in game.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": .object(outfitFields)],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    private static let craftFields: [String: Value] = [
        "said_counts": ["type": "array", "minItems": 1, "maxItems": 500,
            "items": ["type": "object", "additionalProperties": false, "required": ["name"],
                      "properties": ["name": name, "quantity": ["type": ["integer", "null"], "minimum": 0,
                                                                "maximum": 1000000000]]]],
        "item": name, "place": ["type": "string", "enum": ["garden", "room"]],
        "crafts": ["type": "integer", "minimum": 1, "maximum": 1000000000],
        "limit": ["type": "integer", "minimum": 1, "maximum": 12],
        "offset": ["type": "integer", "minimum": 0],
        "language": CatalogueLanguage.schema, "use_saved": ["type": "boolean"],
        "for_dough": ["type": "boolean"], "keep_in_bag": NeighborGiftRoundLookup.reserveSchema
    ]

    static let crafts = Tool(name: "find_crafts_from_my_bag", title: "What can I craft with these materials?",
        description: "Compare furniture designs independently. Set for_dough for listed furniture vs raw material prices, gains and losses. Give both prices and the buyer caution. Set use_saved for the open planet’s dated bag and keep_in_bag for extra holds by catalogue ID when pricing. Spoken counts in said_counts replace those stacks for this answer: null for some, zero for none. Omit use_saved for leftovers alone. Pass language, item for a name or kind, place for garden or room, and crafts for batches. Follow next_offset. Nothing is saved.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": .object(craftFields)],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    private static func text(_ value: Value, limit: Int = 300) throws -> String {
        guard case .string(let raw) = value else { throw MCPError.invalidParams("Give a name or description.") }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...limit).contains(trimmed.count) else {
            throw MCPError.invalidParams("Give 1 to \(limit) characters.")
        }
        return trimmed
    }

    private static func names(_ value: Value?, limit: Int) throws -> [String] {
        guard let value else { return [] }
        guard case .array(let rows) = value, (1...limit).contains(rows.count) else {
            throw MCPError.invalidParams("Give a list of 1 to \(limit) names.")
        }
        return try rows.map { try text($0) }
    }

    static func run(_ tool: String, _ args: [String: Value], reader: CatalogueReader,
                    journal: PlayGoalJournal, scope: PlayGoalScope,
                    copy: AdviceLanguage = .tool, showPlayer: Bool = false) async throws -> (text: String, display: String?) {
        let fields = tool == outfit.name ? outfitFields : craftFields
        guard args.keys.allSatisfy({ fields[$0] != nil }),
              case .bool(let saved) = args["use_saved"] ?? .bool(false) else {
            throw MCPError.invalidParams("Use the listed fields and true or false for use_saved.")
        }
        let language = try CatalogueLanguage.read(args["language"])
        var plan: PlayGoals?
        if saved {
            guard scope.role != nil else { throw MCPError.invalidParams("Open a planet to check its saved counts.") }
            plan = try await journal.read(scope)
        }
        if tool == outfit.name {
            var question = OutfitGuide.Question()
            question.language = copy.usesLocalizedProse ? GameLanguage.selected.rawValue : language
            if let value = args["feel"] { question.feel = try text(value, limit: 2000) }
            question.setName = try args["set_name"].map { try text($0) }
            question.wearing = try names(args["wearing"], limit: 30)
            question.have = try names(args["have"], limit: 30)
            question.pieces = try names(args["pieces"], limit: 30)
            for key in ["styles", "colors", "materials"] {
                question.traits += try names(args[key], limit: 12)
            }
            if let value = args["budget"] {
                guard case .object(let budget) = value, budget.count == 2, case .int(let amount) = budget["amount"],
                      (0...1000000000).contains(amount), let currency = budget["currency"] else {
                    throw MCPError.invalidParams("Give a nonnegative whole amount and its currency.")
                }
                question.budget = (amount, try text(currency))
            }
            return (try await OutfitGuide.report(question, using: reader, plan: plan, copy: copy), nil)
        }
        var question = CraftGuide.Question()
        question.language = language
        guard case .bool(let forDough) = args["for_dough"] ?? .bool(false) else {
            throw MCPError.invalidParams("Use true or false for for_dough.")
        }
        guard forDough || args["keep_in_bag"] == nil else {
            throw MCPError.invalidParams("Set for_dough to compare crafts while keeping extra materials.")
        }
        question.keepInBag = try NeighborGiftRoundLookup.reserves(args["keep_in_bag"])
        question.item = try args["item"].map { try text($0) }
        if let value = args["place"] {
            guard case .string(let place) = value, ["garden", "room"].contains(place) else {
                throw MCPError.invalidParams("Choose garden or room.")
            }
            question.place = place
        }
        guard case .int(let crafts) = args["crafts"] ?? .int(1), (1...1000000000).contains(crafts),
              case .int(let limit) = args["limit"] ?? .int(5), (1...12).contains(limit),
              case .int(let offset) = args["offset"] ?? .int(0), offset >= 0 else {
            throw MCPError.invalidParams("Give positive crafts, a limit from 1 to 12 and a nonnegative offset.")
        }
        question.crafts = crafts
        question.limit = limit
        question.offset = offset
        if let value = args["said_counts"] {
            guard case .array(let rows) = value, (1...500).contains(rows.count) else {
                throw MCPError.invalidParams("List 1 to 500 materials in said_counts.")
            }
            for row in rows {
                guard case .object(let stack) = row, let name = stack["name"],
                      stack.keys.allSatisfy(["name", "quantity"].contains) else {
                    throw MCPError.invalidParams("Give each material a name and optional quantity.")
                }
                var quantity: Int?
                if let value = stack["quantity"], value != .null {
                    guard case .int(let count) = value, (0...1000000000).contains(count) else {
                        throw MCPError.invalidParams("Give a nonnegative whole count or null for an open amount.")
                    }
                    quantity = count
                }
                question.said.append((try text(name), quantity))
            }
        }
        guard forDough || plan != nil || !question.said.isEmpty || question.item != nil else {
            throw MCPError.invalidParams("Name a design, give materials or choose the open planet’s bag.")
        }
        return try await CraftGuide.bagAnswer(question, using: reader, plan: plan, forDough: forDough, showPlayer: showPlayer)
    }
}
