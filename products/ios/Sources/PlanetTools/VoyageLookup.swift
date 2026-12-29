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
                "game_server": BeforeResetLookup.clockFields["game_server"]!,
                "voyage_unlocked": ["type": "boolean"],
                "anchors": count, "planned_landings": ["type": "integer", "minimum": 1],
                "zone": name, "destination": name, "dockable_islets": choices,
                "distinct_landings": count, "companions": choices,
                "skill": ["type": "string", "enum": .array(VoyageGuide.Skill.allCases.map { .string($0.rawValue) })],
                "observed_at": ["type": "string", "format": "date-time"],
            ]],
        ]], annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func report(_ arguments: [String: Value], reader: CatalogueReader, saved: PlayGoals? = nil,
                       at referenceTime: Date? = nil, readings: [PlanetReading] = [], role: PlanetReading.Role? = nil,
                       showPlayer: Bool) async throws -> (text: String, display: String?) {
        guard arguments.keys.allSatisfy({ $0 == "report" || $0 == "language" || $0 == "galaxy" }),
              case .object(let values) = arguments["report"] ?? .object([:]),
              VoyageGuide.Report.fields.union(["game_server"]).isSuperset(of: values.keys) else {
            throw MCPError.invalidParams("Supply one voyage report with the facts the player can confirm.")
        }
        var resolvedClock: BeforeResetGuide.Clock?
        var decodedValues = values
        if case .string("now")? = values["planet_hour"] {
            let clock = try CatchAndGiveLookup.clockForNow(values["game_server"], role: role, readings: readings, at: referenceTime ?? .now)
            decodedValues["planet_hour"] = .int(clock.hour)
            resolvedClock = clock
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
        let passage = showPlayer ? PlayerPassage.begin() : nil
        let player = passage.map(AdviceLanguage.passage) ?? .tool
        let tonight: VoyageGuide.Tonight
        do {
            tonight = try await guide.tonight(report, saved: saved, reader: reader, language: language, at: referenceTime ?? .now, home: home, player: player)
        } catch {
            throw MCPError.invalidParams(error.localizedDescription)
        }
        let text = render(tonight, guide: guide, report: report, home: home, clock: resolvedClock, copy: .tool)
        let display = passage.flatMap { $0.finish(render(tonight, guide: guide, report: report, home: home,
                                                        clock: resolvedClock, copy: player)) }
        return (text, display)
    }

    private static func render(_ tonight: VoyageGuide.Tonight, guide: VoyageGuide, report: VoyageGuide.Report,
                               home: HomeGalaxy, clock: BeforeResetGuide.Clock?, copy: AdviceLanguage) -> String {
        let plan = tonight.plan
        let time = plan.observedAt.map { stamp in
            copy.tools("Player report from %@", copy.isTool ? stamp : PlanetReading.instant(stamp).map(copy.stamp) ?? stamp)
        } ?? copy.tools("Report time unknown")
        let heading = copy.isTool ? "Starsea voyage · Miracle Parade · " + time : copy.tools("Your Starsea voyage · %@", time)
        var lines = [heading, copy.tools("Season and deadlines checked at %@.", copy.stamp(plan.checkedAt)),
                     plan.anchorSummary(language: copy), home.note(copy: copy)]
        lines += copy.isTool ? plan.actions : tonight.playerActions
        if (plan.shortage ?? 0) == 0 {
            lines.append(copy.tools("Loomix Mart sells up to three Star Anchors a day at 300 Footprints each, after the two free ones."))
        }
        for (index, choice) in tonight.choices.enumerated() {
            let place = choice.destination.islet
            let label = index == 0 ? copy.tools("First choice") : copy.tools("Alternative")
            lines.append([label, place.displayName, choice.destination.access.title(language: copy)].joined(separator: " · "))
            if let end = choice.destination.seasonEnd {
                lines.append(copy.tools("Leaving · Season ends %@", copy.stamp(end)))
            }
            lines += copy.isTool ? choice.reasons : choice.playerReasons
            lines.append(copy.tools("Bring one Star Anchor, %@ and free bag space.", copy.isTool ? choice.bring : choice.playerBring))
        }
        lines += copy.isTool ? tonight.warnings : tonight.playerWarnings
        lines.append(copy.tools("Listed finds are leads. Unmarked creatures and uncounted stacks are unknown."))
        if !guide.isletsAvailable { lines.append(copy.tools("The public islet table was unavailable. Check your voyage chart.")) }
        if guide.isletsAvailable, plan.destinations.isEmpty { lines.append(copy.tools("No matching islets in the returned reference.")) }
        for choice in plan.destinations.prefix(report.destination == nil ? 0 : 6) {
            let place = choice.islet
            let facts = [place.displayName, place.zone.title, place.kind, choice.access.title(language: copy), place.unlock,
                         place.tiers.map { copy.tools("Published tier chances %@", $0) },
                         choice.seasonEnd.map { copy.tools("Season ends %@", copy.stamp($0)) }]
                .compactMap { $0 }
            lines.append(facts.joined(separator: " · "))
            for (label, items) in [("Specialties", place.specialties), ("Featured creatures", place.creatures),
                                   ("Encounter leads", place.encounters)] where !items.isEmpty {
                lines.append(copy.tools(label) + " · " + copy.names(items.map(\.title)))
            }
        }
        if report.destination != nil && plan.destinations.count > 6 {
            lines.append(copy.toolsCount("Showing 6 of %1$lld matches. Tell me the islet or resource to narrow the list.", plan.destinations.count))
        }
        if !guide.skillsAvailable {
            lines.append(copy.tools("The companion skills table was unavailable. Check abilities in the game’s crew picker."))
        }
        if let skill = plan.skill {
            let basis = plan.crewIsReported ? copy.tools("Reported selectable crew") : copy.tools("Catalogue examples · check who is selectable")
            let title = [copy.tools(skill.label), plan.crewFor, basis].compactMap { $0 }.joined(separator: " · ")
            lines.append(title)
            for person in plan.companions {
                lines.append(person.name + " · " + (person.rating(copy: copy) ?? copy.tools("Skill not listed")))
            }
            if !plan.crew.isEmpty { lines.append(copy.tools("Crew choices · %@", copy.names(plan.crew.map(\.name)))) }
        }
        for name in plan.unmatchedCompanions { lines.append(copy.tools("No exact skill entry for %@. Check the crew picker.", name)) }
        lines.append(copy.tools("Allow one Star Anchor per docking, including a return to the same islet. Published tiers describe islet variants. Confirm resources and encounters when you arrive."))
        lines.append(copy.isTool
            ? "Seasonal move-in has separate encounter and Bond requirements. Use plan_snowfall_invitation for a named Snowfall Neighbor."
            : copy.tools("Seasonal invitations have their own encounter and Bond requirements. Ask Sprout about a specific Neighbor from the Season of Snowfall."))
        lines += [VoyageGuide.preparation.absoluteString, VoyageGuide.anchorGuide.absoluteString,
                  VoyageGuide.map.absoluteString, VoyageGuide.skillsSource.absoluteString,
                  Snowfall.notice.absoluteString]
        if let clock { lines.insert(clock.line(copy: copy), at: 0) }
        return lines.joined(separator: "\n")
    }
}
