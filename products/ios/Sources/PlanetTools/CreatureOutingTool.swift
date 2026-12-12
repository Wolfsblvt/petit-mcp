import MCP
import PlanetCore

/// Use the in-game conditions supplied by the player. The phone's clock and weather can differ.
enum CreatureOutingTool {
    static let tool = Tool(name: "plan_creature_outing", title: "Where could I find my wanted creatures?",
        description: "Match this planet's wanted creatures with Miracle Parade by English name. Compare possible islets and catch windows. Only supply known in-game conditions. Missing rules are uncertain.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "season": ["type": "string", "enum": ["spring", "summer", "autumn", "winter"]],
            "weather": ["type": "string", "enum": ["rain", "snow", "dry"]],
            "planet_hour": ["type": "integer", "minimum": 0, "maximum": 23]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func report(_ arguments: [String: Value], plan: PlayGoals, reader: CatalogueReader) async throws -> String {
        guard arguments.keys.allSatisfy(["season", "weather", "planet_hour"].contains) else {
            throw MCPError.invalidParams("Use the planet’s season, weather or hour.")
        }
        var conditions = CreatureGuide.Conditions()
        if let field = arguments["season"] {
            guard case .string(let value) = field, let season = CreatureGuide.Season(rawValue: value) else {
                throw MCPError.invalidParams("Choose spring, summer, autumn or winter.")
            }
            conditions.season = season
        }
        if let field = arguments["weather"] {
            guard case .string(let value) = field, let weather = CreatureGuide.Weather(rawValue: value) else {
                throw MCPError.invalidParams("Choose rain, snow or dry.")
            }
            conditions.weather = weather
        }
        if let field = arguments["planet_hour"] {
            guard case .int(let hour) = field, (0...23).contains(hour) else {
                throw MCPError.invalidParams("Use the in-game hour from 0 to 23.")
            }
            conditions.hour = hour
        }
        guard plan.collectionNotes.contains(where: { $0.category == .creatures && $0.state == .wanted }) else {
            return "No creatures on this planet’s wanted list. Add one under My collection notes."
        }
        let guide = try await CreatureGuide.load(using: reader)
        let outing = guide.outing(for: plan.collectionNotes, conditions: conditions)
        var lines = ["Possible islet stops · Check unlocks, weather and sightings in game."]
        if outing.stops.isEmpty { lines.append("No matching islets listed for these conditions.") }
        for stop in outing.stops {
            lines.append("\(stop.title) · \(stop.names.joined(separator: ", ")) · \(stop.unlock ?? "Check access")")
        }
        if let later = outing.later {
            lines.append(later.suggestion + " Check the weather and season again before you go.")
            if let unlock = later.stop.unlock { lines.append("Access · " + unlock) }
        }
        for creature in outing.targets {
            lines.append("\(creature.title) · \(creature.fit(conditions).rawValue)\n" + creature.clues)
            if let record = plan.collectionEntry(named: creature.title, category: .creatures), !record.note.isEmpty {
                lines.append("Your note · " + record.note)
            }
        }
        for name in outing.unmatched { lines.append("No unique English match · " + name) }
        lines.append("Miracle Parade · https://api.miracleparade.com/v1/critter?langs=eng · https://api.miracleparade.com/v1/islet?langs=eng")
        return lines.joined(separator: "\n")
    }
}
