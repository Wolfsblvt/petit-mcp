import Foundation
import MCP
import PlanetCore

enum CreatureHomesLookup {
    static let tool = Tool(name: "find_creature_homes", title: "Homes for creatures",
        description: "Can I keep a fish, have a pet, or find a home for my beetle? Use this for aquariums, terrariums, "
            + "tidepool aquariums, the Eco-Tank, dogs or cats as pets, and Vignettes that attract creatures. "
            + "Give kind for fish, bug or shore, or creature for an exact game name, ID, or a pet such as dog. "
            + "Give a friendly next step and preserve unknown species compatibility, capacity and removal.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "kind": ["type": "string", "enum": ["fish", "bug", "shore"]],
            "creature": ["type": "string", "minLength": 1, "maxLength": 300],
            "language": CatalogueLanguage.schema
        ]], annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func report(_ arguments: [String: Value], plan: PlayGoals?, reader: CatalogueReader, sample: Bool, showPlayer: Bool) async throws
        -> (text: String, display: String?) {
        guard arguments.keys.allSatisfy(["kind", "creature", "language"].contains) else {
            throw MCPError.invalidParams("Use kind, creature or language.")
        }
        let language = try CatalogueLanguage.read(arguments["language"])
        var kind: CatchGuide.Kind?
        if let field = arguments["kind"] {
            guard case .string(let value) = field, let group = CatchGuide.Kind(rawValue: value) else {
                throw MCPError.invalidParams("Choose fish, bug or shore.")
            }
            kind = group
        }
        var creature: String?
        if let field = arguments["creature"] {
            guard case .string(let value) = field, (1...300).contains(value.count),
                  !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPError.invalidParams("Give one creature name or public ID.")
            }
            creature = value
        }
        if sample {
            return PlayerPassage.answer(showPlayer: showPlayer) { copy in
                copy.tools("The sample planet doesn’t include creature home listings.") + " "
                    + CreatureHomes.petNote(copy: copy)
            }
        }
        return try await CreatureHomes.answer(kind: kind, creature: creature, language: language, plan: plan,
                                             using: reader, showPlayer: showPlayer)
    }
}
