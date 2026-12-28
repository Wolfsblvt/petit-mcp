import Foundation
import MCP
import PlanetCore

enum VoyageLookup {
    private static let name: Value = ["type": "string", "minLength": 1, "maxLength": 120]
    private static let choices: Value = ["type": "array", "items": name]
    private static let count: Value = ["type": "integer", "minimum": 0]

    static let tool = Tool(name: "plan_starsea_voyage", title: "Which islet tonight and what should I bring?",
        description: "Pick a Starsea trip from wanted creatures, donation marks and open goals, or just what the player says. Use report.want for creatures or materials, craft for a dish or craft name, and planet_hour (tonight = 22), season and weather when known. Pass the reported unlock, anchors, dockable islets, selectable crew and capture time. Use destination for a specific islet, resource, creature or Neighbor. One Star Anchor per docking. Read only.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "language": CatalogueLanguage.schema, "galaxy": CatchAndGiveLookup.galaxyField,
            "report": ["type": "object", "additionalProperties": false, "properties": [
                "want": choices, "craft": name,
                "season": ["type": "string", "enum": ["spring", "summer", "autumn", "winter"]],
                "weather": ["type": "string", "enum": ["rain", "snow", "dry"]],
                "planet_hour": ["oneOf": [["type": "integer", "minimum": 0, "maximum": 23], ["type": "string", "enum": ["now"]]]],
                "game_server": ["type": "string", "enum": ["os_usa", "os_euro", "os_asia", "os_cht", "heart_of_luca"]],
                "voyage_unlocked": ["type": "boolean"],
                "anchors": count, "planned_landings": ["type": "integer", "minimum": 1],
                "zone": name, "destination": name, "dockable_islets": choices,
                "distinct_landings": count, "companions": choices,
                "skill": ["type": "string", "enum": .array(VoyageGuide.Skill.allCases.map { .string($0.rawValue) })],
                "observed_at": ["type": "string", "format": "date-time"],
            ]],
        ]], annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func report(_ arguments: [String: Value], reader: CatalogueReader, saved: PlayGoals? = nil,
                       at referenceTime: Date? = nil, readings: [PlanetReading] = [], role: PlanetReading.Role? = nil) async throws -> String {
        guard arguments.keys.allSatisfy({ $0 == "report" || $0 == "language" || $0 == "galaxy" }),
              case .object(let values) = arguments["report"] ?? .object([:]),
              VoyageGuide.Report.fields.union(["game_server"]).isSuperset(of: values.keys) else {
            throw MCPError.invalidParams("Supply one voyage report with the facts the player can confirm.")
        }
        var clockLine: String?
        var decodedValues = values
        if case .string("now")? = values["planet_hour"] {
            guard let clock = CatchAndGiveLookup.gameClock(values["game_server"], role: role, readings: readings, at: referenceTime ?? .now) else {
                throw MCPError.invalidParams("Which game server? Give game_server or connect a saved planet server before asking for now.")
            }
            decodedValues["planet_hour"] = .int(clock.hour)
            clockLine = "Current game hour · \(clock.server.displayName) · \(clock.serverTime) · valid until \(clock.validUntil)"
        }
        decodedValues.removeValue(forKey: "game_server")
        let report: VoyageGuide.Report
        do {
            report = try JSONDecoder().decode(VoyageGuide.Report.self, from: JSONEncoder().encode(decodedValues))
        } catch {
            throw MCPError.invalidParams("Check the chart and crew names, whole counts and reported voyage conditions.")
        }
        let language = try CatalogueLanguage.read(arguments["language"])
        let home = try CatchAndGiveLookup.home(arguments["galaxy"], plan: saved, readings: readings)
        let guide = try await VoyageGuide.load(using: reader, language: language)
        let tonight: VoyageGuide.Tonight
        do {
            tonight = try await guide.tonight(report, saved: saved, reader: reader, language: language, at: referenceTime ?? .now, home: home)
        } catch {
            throw MCPError.invalidParams(error.localizedDescription)
        }
        let plan = tonight.plan
        var lines = ["Starsea voyage · Miracle Parade · \(plan.observedAt.map { "Player report from \($0)" } ?? "Report time unknown")",
                     "Season and deadlines checked at \(plan.checkedAt.ISO8601Format()).", plan.anchorSummary]
        lines.append(home.note)
        lines += plan.actions
        if (plan.shortage ?? 0) == 0 {
            lines.append("Loomix Mart sells up to three Star Anchors a day at 300 Footprints each, after the two free ones.")
        }
        for (index, choice) in tonight.choices.enumerated() {
            let place = choice.destination.islet
            let label = index == 0 ? "First choice" : "Alternative"
            lines.append("\(label) · \(place.displayName) · \(choice.destination.access.label)")
            if let end = choice.destination.seasonEnd { lines.append("Leaving · Season ends \(end.ISO8601Format())") }
            lines += choice.reasons
            lines.append("Bring one Star Anchor, \(choice.bring) and free bag space.")
        }
        lines += tonight.warnings
        lines.append("Listed finds are leads. Unmarked creatures and uncounted stacks are unknown.")
        if !guide.isletsAvailable { lines.append("The public islet table was unavailable. Check your voyage chart.") }
        if guide.isletsAvailable, plan.destinations.isEmpty { lines.append("No matching islets in the returned reference.") }
        for choice in plan.destinations.prefix(report.destination == nil ? 0 : 6) {
            let place = choice.islet
            let facts = [place.displayName, place.zone.title, place.kind, choice.access.label, place.unlock,
                         place.tiers.map { "Published tier chances \($0)" },
                         choice.seasonEnd.map { "Season ends \($0.ISO8601Format())" }]
                .compactMap { $0 }
            lines.append(facts.joined(separator: " · "))
            for (label, items) in [("Specialties", place.specialties), ("Featured creatures", place.creatures),
                                   ("Encounter leads", place.encounters)] where !items.isEmpty {
                lines.append("\(label) · \(items.map(\.title).joined(separator: ", "))")
            }
        }
        if report.destination != nil && plan.destinations.count > 6 { lines.append("Showing 6 of \(plan.destinations.count) matches. Tell me the islet or resource to narrow the list.") }
        if !guide.skillsAvailable { lines.append("The companion skills table was unavailable. Check abilities in the game’s crew picker.") }
        if let skill = plan.skill {
            let basis = plan.crewIsReported ? "Reported selectable crew" : "Catalogue examples · check who is selectable"
            let title = [skill.label, plan.crewFor, basis].compactMap { $0 }.joined(separator: " · ")
            lines.append(title)
            for person in plan.companions { lines.append("\(person.name) · \(person.rating ?? "Skill not listed")") }
            if !plan.crew.isEmpty { lines.append("Crew choices · \(plan.crew.map(\.name).joined(separator: ", "))") }
        }
        for name in plan.unmatchedCompanions { lines.append("No exact skill entry for \(name). Check the crew picker.") }
        lines += [
            "Allow one Star Anchor per docking, including a return to the same islet. Published tiers describe islet variants. Confirm resources and encounters when you arrive.",
            "Seasonal move-in has separate encounter and Bond requirements. Use plan_snowfall_invitation for a named Snowfall Neighbor.",
            VoyageGuide.preparation.absoluteString, VoyageGuide.anchorGuide.absoluteString,
            VoyageGuide.map.absoluteString, VoyageGuide.skillsSource.absoluteString,
            Snowfall.notice.absoluteString,
        ]
        if let clockLine { lines.insert(clockLine, at: 0) }
        return lines.joined(separator: "\n")
    }
}
