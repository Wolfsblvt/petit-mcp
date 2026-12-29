import Foundation
import MCP
import PlanetCore

/// Only catalogue language codes can select a public table. Never put free text in a request.
enum CatalogueLanguage {
    static let codes = CatalogueReader.languageCodes
    static let schema: Value = ["type": "string", "enum": .array(codes.map(Value.string)),
                                "description": "Game language for names, e.g. deu for German or fra for French. English names also work. Defaults to the phone’s game language."]

    static func read(_ value: Value?) throws -> String {
        guard case .string(let code) = value ?? .string(GameLanguage.selected.rawValue), codes.contains(code) else {
            throw MCPError.invalidParams("Use a catalogue language code, such as eng, deu or jpn.")
        }
        return code
    }
}

enum BagChangeTools {
    private static let id: Value = ["type": "string", "format": "uuid"]
    static let change = Tool(name: "change_bag_by_name", title: "What I gained or used",
        description: "When asked to update the bag, pass the whole sentence as changes, e.g. 3 potatoes gained and 2 strawberries used. Sold, given away or lost is used, also by accident. Give a fresh change_id for a new request and reuse it for retries. Report each total and ask for a count if unknown. Save a gift to a Neighbor separately. Use undo_bag_change for a mistake.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["changes", "change_id"],
            "properties": ["change_id": id, "language": CatalogueLanguage.schema, "changes": [
                "type": "array", "minItems": 1, "maxItems": 50, "items": [
                    "type": "object", "additionalProperties": false, "required": ["name", "direction", "quantity"],
                    "properties": ["name": ["type": "string", "minLength": 1, "maxLength": 300],
                                   "direction": ["type": "string", "enum": ["gained", "used"]],
                                   "quantity": ["type": "integer", "minimum": 1, "maximum": .int(1 << 62)]]]]]],
        annotations: .init(readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: true))

    static let undo = Tool(name: "undo_bag_change", title: "Take back a bag change",
        description: "When the player asks to undo a mistake, use the change_id from the receipt. Restore earlier counts and dates, leaving later changes alone.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["change_id"],
                      "properties": ["change_id": id]],
        annotations: .init(readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false))

    static func run(_ name: String, arguments: [String: Value], journal: PlayGoalJournal,
                    scope: PlayGoalScope, reader: CatalogueReader) async throws -> (text: String, display: String) {
        guard case .string(let raw) = arguments["change_id"], let id = UUID(uuidString: raw) else {
            throw MCPError.invalidParams("Give the change_id as a UUID.")
        }
        if name == undo.name {
            guard arguments.count == 1 else { throw MCPError.invalidParams("Give only the change_id to take back.") }
            return try await journal.undoBagChangeReceipt(id, in: scope)
        }
        guard arguments.keys.allSatisfy(["change_id", "changes", "language"].contains),
              case .array(let rows) = arguments["changes"], (1...50).contains(rows.count) else {
            throw MCPError.invalidParams("Give 1 to 50 gained or used items.")
        }
        let changes = try rows.map { row -> BagChange in
            guard case .object(let fields) = row, fields.count == 3,
                  case .string(let name) = fields["name"], (1...300).contains(name.count),
                  !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  case .string(let direction) = fields["direction"], ["gained", "used"].contains(direction),
                  case .int(let count) = fields["quantity"], (1...(1 << 62)).contains(count) else {
                throw MCPError.invalidParams("Each change needs an item name, gained or used, and a positive whole quantity.")
            }
            return BagChange(name: name, amount: direction == "used" ? -count : count)
        }
        return try await journal.changeBagReceipt(changes, id: id, language: CatalogueLanguage.read(arguments["language"]),
                                                  reader: reader, in: scope)
    }
}
