import Foundation
import MCP
import PlanetCore

/// The filters behind a journal answer. Opening the guide reads the current wanted list.
public struct CreatureOutingSelection: Hashable, Sendable {
    public let query: String
    public let conditions: CreatureGuide.Conditions
    public var includeVignettes = false
    public var currentServerTime: String?
}

/// Use the in-game conditions supplied by the player. The phone's clock and weather can differ.
enum CreatureOutingTool {
    static let conditionFields: [String: Value] = [
            "biome": ["type": "string", "enum": .array(CreatureGuide.Biome.allCases.map { .string($0.rawValue) })],
            "season": ["type": "string", "enum": ["spring", "summer", "autumn", "winter"]],
            "weather": ["type": "string", "enum": ["rain", "snow", "dry"]],
            "planet_hour": ["oneOf": [["type": "integer", "minimum": 0, "maximum": 23], ["type": "string", "enum": ["now"]]]],
            "game_server": ["type": "string", "enum": ["os_usa", "os_euro", "os_asia", "os_cht", "heart_of_luca"]]
    ]

    static let tool = Tool(name: "plan_creature_outing", title: "Where could I find my wanted creatures?",
        description: "Match wanted creatures with Miracle Parade by game name with language. With an empty wanted list and reported conditions, show possible catches instead. Use query to narrow the wanted list by name or clue. Choose a biome or omit to rank Starsea islets and show all habitats. Set include_vignettes to check published setups that attract the matched creatures. Use only reported game conditions. Missing rules are uncertain.",
        inputSchema: ["type": "object", "additionalProperties": false,
                      "properties": .object(conditionFields.merging([
                        "galaxy": CatchAndGiveLookup.galaxyField,
                        "language": CatalogueLanguage.schema, "query": ["type": "string", "minLength": 1], "include_vignettes": ["type": "boolean"]
                      ]) { _, new in new })],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    private static let clueFields: [String: Value] = conditionFields.merging([
        "habitat": ["type": "string", "description": .string("Use a catalogue habitat such as " + CreatureGuide.knownHabitats.joined(separator: ", ") + ".")],
        "shadow_size": ["type": "string", "enum": .array(CreatureGuide.Shadow.allCases.map { .string($0.rawValue) })]
    ]) { _, new in new }

    static let savedClues: Value = [
        "type": "object", "additionalProperties": false, "required": ["habitat"],
        "description": "On save, keep only the player's reported sighting conditions. Omit to preserve. Never include a possible creature name or a catch.",
        "properties": .object(clueFields)
    ]

    static let sighting = Tool(name: "narrow_creature_sighting", title: "What did I see?",
        description: "Give a hint without naming a creature. Ask for the habitat if unclear. Use reported game conditions only. Set reveal_names only when the player asks. A possibility is never a recorded catch.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["habitat"],
                      "properties": .object(clueFields.merging([
                        "language": CatalogueLanguage.schema, "reveal_names": ["type": "boolean"],
                        "offset": ["type": "integer", "minimum": 0]
                      ]) { _, new in new })],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func selection(_ arguments: [String: Value], role: PlanetReading.Role? = nil,
                          readings: [PlanetReading] = [], at now: Date = .now) throws -> CreatureOutingSelection {
        guard arguments.keys.allSatisfy(["query", "biome", "season", "weather", "planet_hour", "game_server", "include_vignettes", "galaxy"].contains),
              case .bool(let includeVignettes) = arguments["include_vignettes"] ?? .bool(false) else {
            throw MCPError.invalidParams("Use a name or clue, game conditions, and true or false for include_vignettes.")
        }
        var query = ""
        if let field = arguments["query"] {
            guard case .string(let value) = field, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPError.invalidParams("Supply part of a name or a written clue, or omit query.")
            }
            query = value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var inputs = arguments
        var currentServerTime: String?
        if case .string("now")? = arguments["planet_hour"] {
            guard let clock = CatchAndGiveLookup.gameClock(arguments["game_server"], role: role, readings: readings, at: now) else {
                throw MCPError.invalidParams("Which game server? Give game_server or connect a saved planet server before asking for now.")
            }
            inputs["planet_hour"] = .int(clock.hour)
            currentServerTime = "Current game hour · \(clock.server.displayName) · \(clock.serverTime) · valid until \(clock.validUntil)"
        }
        return CreatureOutingSelection(query: query, conditions: try conditions(inputs), includeVignettes: includeVignettes,
                                       currentServerTime: currentServerTime)
    }

    private static func conditions(_ arguments: [String: Value]) throws -> CreatureGuide.Conditions {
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
        return conditions
    }

    static func savedSighting(_ value: Value) throws -> CreatureGuide.Sighting {
        guard case .object(let fields) = value, fields.keys.allSatisfy({ clueFields[$0] != nil }),
              case .string(let habitat) = fields["habitat"], CreatureGuide.knownHabitats.contains(habitat) else {
            throw MCPError.invalidParams("Save a listed habitat and observed conditions only. Leave out names and display options.")
        }
        return try clues(fields)
    }

    static func clues(_ args: [String: Value]) throws -> CreatureGuide.Sighting {
        guard args.keys.allSatisfy({ clueFields[$0] != nil || ["reveal_names", "offset", "language"].contains($0) }),
              case .string(let habitat) = args["habitat"], !habitat.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw MCPError.invalidParams("Choose the habitat where you saw it.")
        }
        var shadow: CreatureGuide.Shadow?
        if let field = args["shadow_size"] {
            guard case .string(let value) = field, let size = CreatureGuide.Shadow(rawValue: value) else {
                throw MCPError.invalidParams("Choose Small, Medium or Large, or leave out the shadow size.")
            }
            shadow = size
        }
        return CreatureGuide.Sighting(habitat: habitat, shadow: shadow, conditions: try conditions(args))
    }

    static func hint(_ args: [String: Value], reader: CatalogueReader, sample: Bool) async throws -> String {
        let sighting = try clues(args)
        let language = try CatalogueLanguage.read(args["language"])
        guard case .bool(let reveal) = args["reveal_names"] ?? .bool(false),
              case .int(let offset) = args["offset"] ?? .int(0), offset >= 0 else {
            throw MCPError.invalidParams("Use true or false for reveal_names and a nonnegative offset.")
        }
        let directory: CreatureGuide.Directory
        if sample {
            directory = try CreatureGuide.sample().directory
        } else {
            do {
                directory = try await CreatureGuide.loadDirectory(using: reader, language: language)
            } catch {
                try Task.checkCancellation()
                guard CreatureGuide.knownHabitats.contains(sighting.habitat),
                      error is URLError || error is CatalogueReader.Failure else { throw error }
                return "Your clues · " + sighting.clues + "\nCouldn’t check possible matches. " + error.localizedDescription
            }
        }
        guard directory.creatures.contains(where: { $0.habitat == sighting.habitat }) else {
            let habitats = Set(directory.creatures.compactMap(\.habitat)).sorted()
            throw MCPError.invalidParams("Choose a listed habitat: " + habitats.joined(separator: ", "))
        }
        let leads = sighting.candidates(in: directory.creatures)
        var lines = [CreatureGuide.habitatTitle(sighting.habitat), sighting.hint(for: leads),
                     "Missing traits are omitted. Locations can overlap. Check the possibilities in game."]
        if let notice = directory.offlineNotice { lines.append(notice) }
        if reveal {
            let page = leads.dropFirst(offset).prefix(10)
            for lead in page {
                lines.append(lead.creature.title + " · " + lead.confidence + "\n" + lead.creature.clues)
            }
            if offset + page.count < leads.count { lines.append("Next offset · \(offset + page.count)") }
        }
        lines.append(sample ? "Sample creatures" : "Miracle Parade · https://api.miracleparade.com/v1/critter?langs=eng")
        return lines.joined(separator: "\n")
    }

    static func report(_ arguments: [String: Value], plan: PlayGoals, reader: CatalogueReader,
                       sample: Bool, readings: [PlanetReading] = [], role: PlanetReading.Role? = nil) async throws -> String {
        var options = arguments
        let language = try CatalogueLanguage.read(options.removeValue(forKey: "language"))
        let home = try CatchAndGiveLookup.home(options.removeValue(forKey: "galaxy"), plan: plan, readings: readings)
        let filters = try selection(options, role: role, readings: readings)
        let query = filters.query
        let conditions = filters.conditions
        var wanted = plan.wantedCreatures(matching: query)
        if !query.isEmpty && language != "eng" {
            let directory = try await CreatureGuide.loadDirectory(using: reader, language: language)
            let candidates = directory.museumCandidates(query)
            if candidates.count > 1 {
                return "Which creature do you mean? " + candidates.map { "\($0.title) [\($0.id)]" }.joined(separator: ", ")
            }
            if let creature = candidates.first {
                wanted = plan.wantedCreatures(matching: "").filter { $0.portableEntryID == creature.id || creature.matchesName($0.name) }
            }
        }
        guard !wanted.isEmpty else {
            if !query.isEmpty { return "No wanted creatures matched your search on this planet." }
            guard conditions.hasWindowFilters || conditions.biome != nil else {
                return "No creatures on this planet’s wanted list. Add one under My collection notes."
            }
            let region = conditions.biome.flatMap { CatchGuide.Region(rawValue: $0.rawValue.replacingOccurrences(of: "planetoid.", with: "")) }
            var question = CatchGuide.Question(region: region, season: conditions.season, hour: conditions.hour,
                                               weather: conditions.weather)
            question.useHome(home)
            question.language = language
            let catches = try await CatchGuide.answer(question, using: reader, sample: sample, plan: plan)
            return [filters.currentServerTime, "No wanted creatures on this planet. Here’s what could come out in those conditions.", catches.text]
                .compactMap { $0 }.joined(separator: "\n")
        }
        let guide = try await CreatureGuide.load(using: reader, language: language)
        let outing = guide.outing(for: wanted, conditions: conditions)
        let title = conditions.biome?.title ?? "Possible islet stops"
        var lines = [title + " · Check unlocks, weather and sightings in game."]
        if let currentServerTime = filters.currentServerTime { lines.insert(currentServerTime, at: 0) }
        if let notice = guide.directory.offlineNotice { lines.append(notice) }
        if conditions.includesIslets, let notice = guide.isletNotice { lines.append(notice) }
        if outing.stops.isEmpty && !(conditions.includesIslets && guide.missingIslets) {
            lines.append("No matching stops listed for these conditions.")
        }
        for stop in outing.stops {
            let access = conditions.includesIslets ? " · " + (stop.unlock ?? "Check access") : ""
            lines.append(stop.title + access + "\n" + stop.summary(for: conditions))
        }
        if let later = outing.later {
            lines.append(later.suggestion + " Check the weather and season again before you go.")
            if let unlock = later.stop.unlock { lines.append("Access · " + unlock) }
        }
        var local = conditions
        if conditions.biome == nil {
            lines.append(home.note)
            local.biome = home.region.flatMap { CreatureGuide.Biome(rawValue: "planetoid." + $0.rawValue) }
            if let other = home.other {
                let away = outing.targets.filter { $0.onlyIn(other) }.map(\.title)
                if let line = home.elsewhere(away) { lines.append(line) }
            }
        }
        for creature in outing.targets {
            lines.append("\(creature.title) · \(creature.fit(local).rawValue)\n" + creature.clues)
            if let record = plan.collectionEntry(named: creature.title, category: .creatures) ?? plan.collectionEntry(named: creature.english, category: .creatures), !record.note.isEmpty {
                lines.append("Your note · " + record.note)
            }
        }
        for name in outing.unmatched {
            let options = guide.directory.museumCandidates(name).map { "\($0.title) [\($0.id)]" }
            let message = language == "eng" ? "No unique English match · " : "No unique match · "
            lines.append(options.isEmpty ? message + name : "Which creature is “\(name)”? " + options.joined(separator: ", "))
        }
        if filters.includeVignettes && sample {
            lines.append("Vignette leads are available from the live catalogue outside the sample journal.")
        } else if filters.includeVignettes && !outing.targets.isEmpty {
            do {
                let table = try await reader.referenceTable("vignettes")
                let leads = table.vignetteLeads(for: outing.targets)
                lines.append("Published Vignette leads · Check setup requirements and catch conditions in game.")
                if leads.isEmpty { lines.append("No published Vignettes listed for these targets.") }
                for lead in leads {
                    lines.append(lead.name + " · May attract " + lead.creatures.map(\.title).joined(separator: ", "))
                }
                lines.append("Vignettes · " + ReferenceTable.source("vignettes").absoluteString)
            } catch {
                try Task.checkCancellation()
                lines.append("Couldn’t read the public Vignette table. The other creature clues are still available.")
            }
        }
        lines.append("Miracle Parade · https://api.miracleparade.com/v1/critter?langs=eng · https://api.miracleparade.com/v1/islet?langs=eng")
        return lines.joined(separator: "\n")
    }
}
