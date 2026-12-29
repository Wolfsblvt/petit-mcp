import Foundation
import MCP
import PlanetCore

enum FoundThingLookup {
    static let tool = Tool(name: "identify_what_i_found", title: "What did I find?",
        description: "What is this thing I found, saw or caught, and is it worth keeping? For a description or a picture when they want its name. Pass looks as single English words in any chat language: colors, shape, pattern, size and guesses such as anemone or mushroom. Give kind when sure: fish, bug, shore for a creature on the beach, or plant for flowers, crops, shells and other gathered things. Add habitat when they said where a creature was. Name the best one or two as a possibility and ask for one detail that separates them. For who wants it, use find_who_likes_item. If they want a hint or like the mystery, use narrow_creature_sighting.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["looks"], "properties": [
            "looks": ["type": "array", "minItems": 1, "maxItems": 16, "items": ["type": "string", "minLength": 2, "maxLength": 40]],
            "kind": ["type": "string", "enum": .array(FoundThing.Kind.allCases.map { .string($0.rawValue) })],
            "habitat": ["type": "string", "description": .string("A catalogue habitat such as " + CreatureGuide.knownHabitats.joined(separator: ", ")
                + ", or river, sea, shore.")],
            "language": CatalogueLanguage.schema
        ]], annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func run(_ args: [String: Value], plan: PlayGoals?, reader: CatalogueReader, sample: Bool, showPlayer: Bool) async throws
        -> (text: String, display: String?) {
        guard args.keys.allSatisfy(["looks", "kind", "habitat", "language"].contains),
              case .array(let values) = args["looks"], (1...16).contains(values.count) else {
            throw MCPError.invalidParams("Give 1 to 16 look words, and only looks, kind, habitat and language.")
        }
        let looks = try values.map { value -> String in
            guard case .string(let word) = value else { throw MCPError.invalidParams("Give each look as a word.") }
            let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (2...40).contains(trimmed.count) else { throw MCPError.invalidParams("Use 2 to 40 letters for each look.") }
            return trimmed
        }
        var kind: FoundThing.Kind?
        if let value = args["kind"] {
            guard case .string(let word) = value, let known = FoundThing.kind(word) else {
                throw MCPError.invalidParams("Choose fish, bug, shore or plant, or leave out kind.")
            }
            kind = known
        }
        var habitat: String?
        if let value = args["habitat"] {
            guard case .string(let word) = value,
                  let known = CatchGuide.habitatWords[word.trimmingCharacters(in: .whitespaces).lowercased()] else {
                throw MCPError.invalidParams("Choose a habitat such as " + CreatureGuide.knownHabitats.joined(separator: ", ") + ".")
            }
            habitat = known
        }
        return try await FoundThing.report(looks: looks, kind: kind, habitat: habitat, language: CatalogueLanguage.read(args["language"]),
                                           plan: plan, using: reader, sample: sample, showPlayer: showPlayer)
    }
}
