import Foundation
import MCP
import PlanetCore

extension LocalPlanetSession {
    /// Look up an everyday question with this journal's own operations. No model takes part.
    ///
    /// Empty when the signpost names a place to open instead of a lookup. A dish, a crop or a creature is matched
    /// against the public lists on this device, so the question's words go nowhere. Only the slug of a single
    /// matching dish is requested from the public catalogue.
    public func ownAnswer(to signpost: SproutSignpost,
                          gameLanguage: String = GameLanguage.selected.rawValue) async throws -> [Reply] {
        let language = Value.string(gameLanguage)
        switch signpost {
        case .recipe(let dish):
            let matches = try await callForReply(RecipeLookup.tool.name, arguments: ["query": .string(dish), "language": language])
            let slugs = RecipeLookup.slugs(in: matches.text)
            // Several dishes stay a list to choose from, and none stays “no recipes”.
            guard slugs.count == 1 else { return [matches] }
            return [try await callForReply(RecipeLookup.tool.name, arguments: ["slug": .string(slugs[0]), "language": language])]
        case .price(let item):
            let one = Value.array([.object(["crop": .string(item), "quantity": .int(1)])])
            return [try await callForReply(CropBagTools.normalPrices.name, arguments: ["harvest": one, "language": language])]
        case .catchNow:
            // Without a known game server the operation refuses to assume an hour, and so does this.
            return [try await callForReply(CatchAndGiveLookup.catchTool.name,
                                           arguments: ["planet_hour": .string("now"), "language": language])]
        case .firstMove(let minutes):
            return [try await reply("plan_play_session", availableMinutes: minutes)]
        case .nextHouse, .gifts, .market, .whoReads, .whoIsSprout:
            return []
        }
    }
}

extension RecipeLookup {
    /// The slugs a name search listed, read from the same lines the search writes for a model.
    static func slugs(in matches: String) -> [String] {
        guard let pattern = try? NSRegularExpression(pattern: #"\(slug: ([a-z0-9][a-z0-9-]{0,119})\)"#) else { return [] }
        let whole = NSRange(matches.startIndex..., in: matches)
        return pattern.matches(in: matches, range: whole).compactMap { match in
            Range(match.range(at: 1), in: matches).map { String(matches[$0]) }
        }
    }
}
