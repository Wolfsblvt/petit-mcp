import Foundation
import MCP
import PlanetCore

/// Suggest furniture or open one look without sending any part of the player's question to the catalogue.
enum DecoratingLookup {
    private static func list(_ limit: Int) -> Value {
        ["type": "array", "minItems": 1, "maxItems": .int(limit),
         "items": ["type": "string", "minLength": 1, "maxLength": 300]]
    }

    static let tool = Tool(name: "plan_decorating", title: "What would suit my room or garden?",
        description: "Suggest sets and pieces for a room or garden. Pass the player's own words in feel, adding English mood words for another language. Give colors, materials, kinds such as bed or lighting, max_size such as 2x2 and a budget with its currency only when specified. For someone broke or wanting it cheap without an amount, use 300 Dough and say so. Open a set with set_name or choose pieces by game name with language or ID. Pass have for pieces already owned. Set home_rating when they ask about it or how to raise it; no style is needed. Mood and placement are Sprout’s suggestions. Prices come from the public shop table. Nothing is saved.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "feel": ["type": "string", "minLength": 1, "maxLength": 2000],
            "place": ["type": "string", "enum": ["room", "garden"]],
            "colors": list(15), "materials": list(15), "kinds": list(10),
            "max_size": ["type": "string", "description": "Maximum footprint, such as 2x3"],
            "budget": ["type": "object", "additionalProperties": false, "required": ["amount", "currency"],
                       "properties": ["amount": ["type": "integer", "minimum": 1, "maximum": 1000000000],
                                      "currency": ["type": "string", "enum": ["Dough", "Footprint", "Bazaar Jelly"]]]],
            "language": CatalogueLanguage.schema, "set_name": ["type": "string", "minLength": 1, "maxLength": 300],
            "pieces": list(60), "have": list(60), "home_rating": ["type": "boolean"]
        ]], annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func run(_ args: [String: Value], reader: CatalogueReader, copy: AdviceLanguage = .tool) async throws -> String {
        guard args.keys.allSatisfy(["language", "feel", "place", "colors", "materials", "kinds", "max_size", "budget",
                                   "set_name", "pieces", "have", "home_rating"].contains) else {
            throw MCPError.invalidParams("Use the decorating fields listed by plan_decorating.")
        }
        func text(_ value: Value, field: String, limit: Int = 300) throws -> String {
            guard case .string(let raw) = value else { throw MCPError.invalidParams("Give text for \(field).") }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= limit else {
                throw MCPError.invalidParams("Give 1 to \(limit) characters for \(field).")
            }
            return trimmed
        }
        func names(_ key: String, limit: Int) throws -> [String] {
            guard let value = args[key] else { return [] }
            guard case .array(let array) = value, (1...limit).contains(array.count) else {
                throw MCPError.invalidParams("Give a list of 1 to \(limit) names for \(key).")
            }
            return try array.map { try text($0, field: key) }
        }
        var question = DecoratingGuide.Question()
        let requestedLanguage = try CatalogueLanguage.read(args["language"])
        question.language = copy.usesLocalizedProse ? GameLanguage.selected.rawValue : requestedLanguage
        if let value = args["feel"] { question.feel = try text(value, field: "feel", limit: 2000) }
        if let value = args["set_name"] { question.setName = try text(value, field: "set_name") }
        if let value = args["place"] {
            guard case .string(let place) = value, ["room", "garden"].contains(place) else {
                throw MCPError.invalidParams("Choose room or garden.")
            }
            question.place = place
        }
        if let value = args["max_size"] {
            guard case .string(let size) = value, let limit = DecoratingGuide.Size(text: size) else {
                throw MCPError.invalidParams("Give a positive width and depth such as 2x3 for max_size.")
            }
            question.maxSize = limit
        }
        if let value = args["budget"] {
            guard case .object(let fields) = value, fields.count == 2, case .int(let amount) = fields["amount"],
                  case .string(let currency) = fields["currency"],
                  let budget = DecoratingGuide.Budget(amount: amount, currency: currency) else {
                throw MCPError.invalidParams("Give a positive whole amount up to one billion and a currency: Dough, Footprint or Bazaar Jelly.")
            }
            question.budget = budget
        }
        guard case .bool(let rating) = args["home_rating"] ?? .bool(false) else {
            throw MCPError.invalidParams("Use true or false for home_rating.")
        }
        question.homeRating = rating
        question.kinds = try names("kinds", limit: 10)
        question.pieces = try names("pieces", limit: 60)
        question.have = try names("have", limit: 60)
        let colors = try names("colors", limit: 15)
        let materials = try names("materials", limit: 15)
        guard question.setTraits(colors: colors, materials: materials) else {
            throw MCPError.invalidParams("Use catalogue colours and materials such as brown, wood or natural-fiber.")
        }
        return try await DecoratingGuide.report(question, using: reader, copy: copy)
    }
}
