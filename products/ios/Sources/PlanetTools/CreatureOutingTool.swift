import Foundation
import MCP
import PlanetCore

/// The filters behind a journal answer. Opening the guide reads the current wanted list.
public struct CreatureOutingSelection: Hashable, Sendable {
    public let query: String
    public let conditions: CreatureGuide.Conditions
}

/// Use the in-game conditions supplied by the player. The phone's clock and weather can differ.
enum CreatureOutingTool {
    static let tool = Tool(name: "plan_creature_outing", title: "Where could I find my wanted creatures?",
        description: "Match wanted creatures with Miracle Parade by English name. Use query to narrow the wanted list by name or clue. Choose a biome or omit to rank Starsea islets and show all habitats. Use only reported game conditions. Missing rules are uncertain.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "query": ["type": "string", "minLength": 1],
            "biome": ["type": "string", "enum": .array(CreatureGuide.Biome.allCases.map { .string($0.rawValue) })],
            "season": ["type": "string", "enum": ["spring", "summer", "autumn", "winter"]],
            "weather": ["type": "string", "enum": ["rain", "snow", "dry"]],
            "planet_hour": ["type": "integer", "minimum": 0, "maximum": 23]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func selection(_ arguments: [String: Value]) throws -> CreatureOutingSelection {
        guard arguments.keys.allSatisfy(["query", "biome", "season", "weather", "planet_hour"].contains) else {
            throw MCPError.invalidParams("Use a name or clue and the planet’s biome, season, weather or hour.")
        }
        var query = ""
        if let field = arguments["query"] {
            guard case .string(let value) = field, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPError.invalidParams("Supply part of a name or a written clue, or omit query.")
            }
            query = value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var conditions = CreatureGuide.Conditions()
        if let field = arguments["biome"] {
            guard case .string(let value) = field, let biome = CreatureGuide.Biome(rawValue: value) else {
                throw MCPError.invalidParams("Choose a listed biome or omit it to compare across locations.")
            }
            conditions.biome = biome
        }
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
        return CreatureOutingSelection(query: query, conditions: conditions)
    }

    static func report(_ arguments: [String: Value], plan: PlayGoals, reader: CatalogueReader) async throws -> String {
        let filters = try selection(arguments)
        let query = filters.query
        let conditions = filters.conditions
        let wanted = plan.wantedCreatures(matching: query)
        guard !wanted.isEmpty else {
            if !query.isEmpty { return "No wanted creatures matched your search on this planet." }
            return "No creatures on this planet’s wanted list. Add one under My collection notes."
        }
        let guide = try await CreatureGuide.load(using: reader)
        let outing = guide.outing(for: wanted, conditions: conditions)
        let title = conditions.biome?.title ?? "Possible islet stops"
        var lines = [title + " · Check unlocks, weather and sightings in game."]
        if outing.stops.isEmpty { lines.append("No matching stops listed for these conditions.") }
        for stop in outing.stops {
            let access = conditions.includesIslets ? " · " + (stop.unlock ?? "Check access") : ""
            lines.append(stop.title + access + "\n" + stop.summary(for: conditions))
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
