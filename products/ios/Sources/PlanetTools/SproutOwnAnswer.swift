import Foundation
import MCP
import PlanetCore

extension LocalPlanetSession {
    /// Ask's model-free path supplies only arguments for these read-only lookups.
    public func ownAnswer(to signpost: SproutSignpost, language: String) async throws -> Reply? {
        switch signpost {
        case .returningPlayer:
            return try await callForReply("get_returning_player_brief", arguments: [:])
        case .recipe(let dish):
            guard let slug = dish?.slug else { return nil }
            return try await callForReply(RecipeLookup.tool.name,
                                          arguments: ["slug": .string(slug), "language": .string(language)])
        case .price(let item):
            guard let item else { return nil }
            let stack: Value = .object(["crop": .string(item), "quantity": .int(1)])
            return try await callForReply(CropBagTools.normalPrices.name,
                                          arguments: ["harvest": .array([stack]), "language": .string(language)])
        case .catchNow(let habitat):
            var arguments: [String: Value] = ["planet_hour": .string("now"), "language": .string(language)]
            arguments["habitat"] = habitat.map(Value.string)
            return try await callForReply(CatchAndGiveLookup.catchTool.name, arguments: arguments)
        case .leaving(let season):
            guard let season else { return nil }
            return try await callForReply(CatchAndGiveLookup.catchTool.name, arguments: [
                "season": .string(season.rawValue), "gone_next_season": .bool(true), "language": .string(language)
            ])
        case .firstMove(let minutes):
            // Reward-first cooking can choose recipe requests based on the saved bag.
            return try await reply("plan_play_session", availableMinutes: minutes, prioritizeReward: false,
                                   rewardLanguage: language)
        case .recipeIfNamed, .gifts, .market, .house, .journalPrivacy, .cannotAct, .page, .guide:
            return nil
        }
    }
}
