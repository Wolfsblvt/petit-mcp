import Foundation
import MCP
import PlanetCore

enum BiggerProjectLookup {
    static let tool = Tool(name: "plan_bigger_project", title: "Something bigger to work towards",
        description: "I have a few days off, what’s a nice bigger thing to work towards, and how do I split it? For a weekend, a holiday or an aim over several days, not tonight. Also for “what unlocks next on my planet?” Give days, what they like, and starting as a date when it is not today. Compares saved goals, Home Rating, Omnidex rewards, recipes and donations, then splits the gap per day. Lead with the first and its days. When it asks for a count, call again with that number in said. Nothing is saved.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "days": ["type": "integer", "minimum": .int(BiggerProject.Question.days.lowerBound),
                     "maximum": .int(BiggerProject.Question.days.upperBound)],
            "likes": ["type": "string", "enum": .array(BiggerProject.Kind.allCases.map { .string($0.rawValue) })],
            "starting": ["type": "string", "format": "date"],
            "minutes_per_day": ["type": "integer", "minimum": 1, "maximum": 1440],
            "said": ["type": "object", "additionalProperties": false, "properties":
                .object(Dictionary(uniqueKeysWithValues: BiggerProject.Question.counts.map {
                    ($0, Value.object(["type": "integer", "minimum": 0]))
                }))],
            "language": CatalogueLanguage.schema
        ]], annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func run(_ args: [String: Value], role: PlanetReading.Role?, readings: [PlanetReading], plan: PlayGoals?,
                    reader: CatalogueReader, showPlayer: Bool) async throws -> (text: String, display: String?) {
        guard args.keys.allSatisfy(["days", "likes", "starting", "minutes_per_day", "said", "language"].contains),
              case .int(let days) = args["days"] ?? .int(3), BiggerProject.Question.days.contains(days) else {
            throw MCPError.invalidParams("Use 2 to 14 days, and only days, likes, starting, minutes_per_day, said and language.")
        }
        var likes: BiggerProject.Kind?
        if let value = args["likes"] {
            guard case .string(let name) = value, let kind = BiggerProject.Kind(rawValue: name) else {
                throw MCPError.invalidParams("Choose home, collecting, cooking or museum.")
            }
            likes = kind
        }
        var starting = Calendar(identifier: .gregorian).startOfDay(for: .now)
        if let value = args["starting"] {
            guard case .string(let text) = value, let date = NeighborGuide.BirthdayCalendar.gameDate(text) else {
                throw MCPError.invalidParams("Give the first day as YYYY-MM-DD.")
            }
            starting = date
        }
        var minutes: Int?
        if let value = args["minutes_per_day"] {
            guard case .int(let count) = value, (1...1440).contains(count) else {
                throw MCPError.invalidParams("Give 1 to 1440 minutes per day.")
            }
            minutes = count
        }
        var said: [String: Int] = [:]
        if let value = args["said"] {
            guard case .object(let fields) = value else { throw MCPError.invalidParams("Give said counts by name.") }
            for (name, count) in fields {
                guard BiggerProject.Question.counts.contains(name), case .int(let number) = count, number >= 0 else {
                    throw MCPError.invalidParams("Use nonnegative whole counts for \(BiggerProject.Question.counts.joined(separator: ", ")).")
                }
                said[name] = number
            }
        }
        let question = BiggerProject.Question(days: days, starting: starting, minutes: minutes, likes: likes, said: said,
                                              language: try CatalogueLanguage.read(args["language"]))
        return try await BiggerProject.answer(question, role: role, readings: readings, plan: plan, reader: reader, showPlayer: showPlayer)
    }
}
