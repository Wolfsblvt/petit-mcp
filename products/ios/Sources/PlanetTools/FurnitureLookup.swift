import Foundation
import MCP
import PlanetCore

enum FurnitureLookup {
    static let tool = Tool(name: "plan_furniture", title: "How do I get this furniture?",
        description: "Find one furniture piece by catalogue name or furniture ID. A part of a name lists matching pieces. Shows whether it can be dyed, acquisition clues, published shop prices with their currencies, temporary offers, Giftarium vouchers and recipes. When one recipe has a known yield, see its materials for the requested quantity. Name matching stays on this device. Use plan_decorating for a look and plan_crafting_session to compare materials with the bag.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["item"],
                      "properties": ["language": CatalogueLanguage.schema, "item": ["type": "string", "minLength": 1, "maxLength": 300],
                                     "quantity": ["type": "integer", "minimum": 1,
                                                  "description": "Pieces wanted. Defaults to 1."]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func run(_ args: [String: Value], guide: RecipeGuide, showPlayer: Bool = false) async throws -> (text: String, display: String?) {
        guard args.keys.allSatisfy({ ["item", "quantity", "language"].contains($0) }), case .string(let item) = args["item"],
              !item.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, item.count <= 300 else {
            throw MCPError.invalidParams("Supply a furniture name or furniture ID in item, with an optional quantity.")
        }
        var quantity = 1
        if let value = args["quantity"] {
            guard case .int(let count) = value, count > 0 else {
                throw MCPError.invalidParams("quantity must be a whole number of at least 1.")
            }
            quantity = count
        }
        let language = try CatalogueLanguage.read(args["language"])
        let found = try await guide.furniture(item, quantity: quantity, language: language)
        return try await guide.furnitureReport(found, language: language, showPlayer: showPlayer)
    }
}
