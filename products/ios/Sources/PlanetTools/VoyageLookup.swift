import Foundation
import MCP
import PlanetCore

enum VoyageLookup {
    private static let name: Value = ["type": "string", "minLength": 1, "maxLength": 120]
    private static let choices: Value = ["type": "array", "items": name]
    private static let count: Value = ["type": "integer", "minimum": 0]

    static let tool = Tool(name: "plan_starsea_voyage", title: "Plan a Starsea voyage",
        description: "Use a departure screen or player report to check the voyage unlock, Star Anchor budget, current chart and selectable crew. Search published islets for an English place name, material, creature or Neighbor. Keep visibility and access separate. An absent count or list stays unknown. Give a capture time when known. This spends nothing.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "report": ["type": "object", "additionalProperties": false, "properties": [
                "voyage_unlocked": ["type": "boolean"],
                "anchors": count, "planned_landings": ["type": "integer", "minimum": 1],
                "zone": name, "destination": name, "dockable_islets": choices,
                "distinct_landings": count, "companions": choices,
                "skill": ["type": "string", "enum": .array(VoyageGuide.Skill.allCases.map { .string($0.rawValue) })],
                "observed_at": ["type": "string", "format": "date-time"],
            ]],
        ]], annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func report(_ arguments: [String: Value], reader: CatalogueReader, at referenceTime: Date? = nil) async throws -> String {
        guard arguments.keys.allSatisfy({ $0 == "report" }),
              case .object(let values) = arguments["report"] ?? .object([:]),
              VoyageGuide.Report.fields.isSuperset(of: values.keys) else {
            throw MCPError.invalidParams("Supply one voyage report with the facts the player can confirm.")
        }
        let report: VoyageGuide.Report
        do {
            report = try JSONDecoder().decode(VoyageGuide.Report.self, from: JSONEncoder().encode(values))
        } catch {
            throw MCPError.invalidParams("Check the chart and crew names, whole counts and reported voyage conditions.")
        }
        let guide = try await VoyageGuide.load(using: reader)
        let plan: VoyageGuide.Plan
        do {
            plan = try guide.plan(report, at: referenceTime ?? .now)
        } catch {
            throw MCPError.invalidParams(error.localizedDescription)
        }
        var lines = ["Starsea voyage · \(plan.observedAt.map { "Player report from \($0)" } ?? "Report time unknown")",
                     "Season and deadlines checked at \(plan.checkedAt.ISO8601Format()).", plan.anchorSummary]
        lines += plan.actions
        if !guide.isletsAvailable { lines.append("The public islet table was unavailable. Check your voyage chart.") }
        if guide.isletsAvailable, plan.destinations.isEmpty { lines.append("No matching islets in the returned reference.") }
        for choice in plan.destinations.prefix(6) {
            let place = choice.islet
            let facts = [place.name, place.zone.title, place.kind, choice.access.label, place.unlock,
                         place.tiers.map { "Published tier chances \($0)" },
                         choice.seasonEnd.map { "Season ends \($0.ISO8601Format())" }]
                .compactMap { $0 }
            lines.append(facts.joined(separator: " · "))
            for (label, items) in [("Specialties", place.specialties), ("Featured creatures", place.creatures),
                                   ("Encounter leads", place.encounters)] where !items.isEmpty {
                lines.append("\(label) · \(items.map(\.title).joined(separator: ", "))")
            }
        }
        if plan.destinations.count > 6 { lines.append("Showing 6 of \(plan.destinations.count) matches. Tell me the islet or resource to narrow the list.") }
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
        return lines.joined(separator: "\n")
    }
}
