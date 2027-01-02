import Foundation
import MCP
import PlanetCore

/// Read-only, on-device equivalent of the servers' one-Neighbor lookup.
enum EasyGiftLookup {
    static let tool = Tool(name: "find_easy_neighbor_gifts", title: "Find an easy gift for one Neighbor",
        description: "For a quick, typical visit, pass one Neighbor name. Get the first practical gift and alternatives with reasons, "
            + "recipe supplies, station, sources and normal sale value when known. Distinguish exact, category and guide evidence. "
            + "Does not check your bag, today's game availability or gift eligibility. Reply with the choices if a name is ambiguous.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["neighbor"], "properties": [
            "neighbor": ["type": "string", "minLength": 1],
            "language": CatalogueLanguage.schema
        ]], annotations: .init(readOnlyHint: true, openWorldHint: false))

    static func reply(_ arguments: [String: Value]) throws -> String {
        guard case .string(let name) = arguments["neighbor"],
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MCPError.invalidParams("Give one Neighbor name.")
        }
        let language = try CatalogueLanguage.read(arguments["language"])
        let german = language == "deu"
        let guide = EasyGifts.guide

        func localized(_ text: [String: String]) -> String { EasyGifts.localized(text, language: language) }

        func fields(_ choice: EasyGifts.Choice) -> Value {
            var fields: [String: Value] = [
                "id": .string(choice.id), "item": .string(localized(choice.item)),
                "how": .string(localized(choice.how)), "why": .string(localized(choice.why)),
                "reaction": .string(choice.reaction.rawValue), "basis": .string(choice.basis.rawValue),
                "sources": .array((choice.sources ?? []).map(Value.string))
            ]
            if let value = choice.saleValue { fields["sale_value"] = .int(value) }
            if let station = choice.station { fields["station"] = .string(station.rawValue) }
            if let unlock = choice.unlock { fields["unlock"] = .string(localized(unlock)) }
            if let inputs = choice.inputs {
                fields["inputs"] = .array(inputs.map { ["item": .string(localized($0.item)), "quantity": .int($0.quantity)] })
            }
            return .object(fields)
        }

        let rows = guide.sorted { $0.key < $1.key }
        let matches = EasyGifts.matches(name, in: guide)
        let result: [String: Value]
        if guide.isEmpty {
            result = ["status": "unavailable", "note": .string(german
                ? "Der Offline-Geschenkführer ist nicht verfügbar." : "The offline gift guide is unavailable.")]
        } else if matches.count == 1, let slug = matches.first, let row = guide[slug] {
            let choices = [row.first] + row.alternatives
            result = [
                "status": "ok", "neighbor": .string(localized(row.names)), "slug": .string(slug),
                "first_pick": fields(row.first), "alternatives": .array(row.alternatives.map(fields)),
                "other_neighbors": .array(rows.filter { $0.key != slug }.map {
                    ["neighbor": .string(localized($0.value.names)), "first_pick": .string(localized($0.value.first.item))]
                }),
                "sources": .array(Set(choices.flatMap { $0.sources ?? [] }).sorted().map(Value.string)),
                "note": .string(german
                    ? "Tipps für einen üblichen Besuch. Prüfe Vorräte, Freischaltungen und Geschenkverfügbarkeit im Spiel."
                    : "Typical-visit guidance. Check your bag, unlocks and gift availability in the game.")
            ]
        } else {
            result = [
                "status": matches.isEmpty ? "not_found" : "ambiguous",
                "matches": .array(matches.compactMap { guide[$0] }.map { .string(localized($0.names)) }),
                "known_neighbors": .array(rows.map { .string(localized($0.value.names)) })
            ]
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(result), as: UTF8.self)
    }
}
