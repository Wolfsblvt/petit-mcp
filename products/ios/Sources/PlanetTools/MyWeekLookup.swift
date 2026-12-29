import Foundation
import MCP
import PlanetCore

enum MyWeekLookup {
    static let tool = Tool(name: "plan_my_week", title: "What’s on my list this week?",
        description: "Can you make me a checklist for this week that I can tick off? What should I not miss in the next days? Call it right away, without asking what belongs on it. Lists event deadlines and starts, residents’ birthdays and open goals for seven days, soonest first. Offer to keep it. On a yes, save each chosen line with change_play_goal and exactly the title shown before the first detail, including its date. Tick with action finish and call this again to see what is left. Nothing is saved by this check.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "starting": ["type": "string", "format": "date", "description": "First day as YYYY-MM-DD. Today when omitted."],
            "language": CatalogueLanguage.schema
        ]], annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func run(_ args: [String: Value], card: PlanetReading?, plan: PlayGoals?, guide: NeighborGuide,
                    reader: CatalogueReader, showPlayer: Bool) async throws -> (text: String, display: String?) {
        guard args.keys.allSatisfy(["starting", "language"].contains) else {
            throw MCPError.invalidParams("Use only starting and language.")
        }
        var starting = Calendar(identifier: .gregorian).startOfDay(for: .now)
        if let value = args["starting"] {
            guard case .string(let text) = value, let date = NeighborGuide.BirthdayCalendar.gameDate(text) else {
                throw MCPError.invalidParams("Give the first day as YYYY-MM-DD.")
            }
            starting = date
        }
        return try await MyWeek.answer(starting: starting, language: try CatalogueLanguage.read(args["language"]), card: card,
                                       plan: plan, guide: guide, reader: reader, showPlayer: showPlayer)
    }
}
