import Foundation
import MCP
import PlanetCore

enum MuseumLookup {
    static let list = Tool(name: "list_museum_donations", title: "Read my dated Omni-Gallery marks",
        description: "Read the selected planet’s explicit donation observations. Missing marks are unknown; discovery totals do not prove donation.",
        inputSchema: ["type": "object", "additionalProperties": false],
        annotations: .init(readOnlyHint: true, openWorldHint: false))

    static let record = Tool(name: "record_museum_donations", title: "Save a confirmed Omni-Gallery mark",
        description: "When asked, record a confirmed donated or not_donated mark from a player report or screenshot. Use an exact public creature ID or unambiguous English name and the observation's actual timestamp. Omitted creatures stay unknown.",
        inputSchema: ["type": "object", "additionalProperties": false,
            "required": ["creature", "mark", "source", "observed_at"], "properties": [
                "creature": ["type": "string"], "mark": ["type": "string", "enum": ["donated", "not_donated"]],
                "source": ["type": "string", "enum": ["player_report", "screenshot"]],
                "observed_at": ["type": "string", "format": "date-time"], "confirm_conflict": ["type": "boolean"]]],
        annotations: .init(readOnlyHint: false, idempotentHint: true, openWorldHint: true))

    static let forget = Tool(name: "forget_museum_donation", title: "Forget a saved donation mark",
        description: "When asked, remove the exact confirmed donation mark shown by list_museum_donations, leaving discovery notes intact.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["creature_id", "observed_at"],
            "properties": ["creature_id": ["type": "string"], "observed_at": ["type": "string"]]],
        annotations: .init(readOnlyHint: false, idempotentHint: true, openWorldHint: false))

    static let plan = Tool(name: "plan_saved_museum_donations", title: "Plan an Omni-Gallery donation trip",
        description: "Compare saved donation marks with the public creature directory, dated backpack counts and reported catch conditions. Only explicit not_donated marks become targets. Unknown rows stay unknown.",
        inputSchema: CreatureOutingTool.tool.inputSchema,
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func report(_ plan: PlayGoals) -> String {
        let marks = plan.museumDonations
        return (["\(marks.filter { $0.mark == .donated }.count) marked donated · \(marks.filter { $0.mark == .notDonated }.count) marked not donated. Other creatures are unknown."] + marks.map(\.report)).joined(separator: "\n")
    }

    static func run(_ name: String, arguments: [String: Value], journal: PlayGoalJournal,
                    scope: PlayGoalScope, reader: CatalogueReader, sample: Bool) async throws -> String {
        guard let role = scope.role else { throw MCPError.invalidParams("Open the planet you want to review.") }
        let saved = try await journal.read(scope)
        if name == list.name {
            guard arguments.isEmpty else { throw MCPError.invalidParams("Open the selected planet’s donation list.") }
            return report(saved)
        }
        if name == forget.name {
            guard arguments.count == 2, case .string(let id) = arguments["creature_id"],
                  case .string(let at) = arguments["observed_at"],
                  let entry = saved.museumDonations.first(where: { $0.id == id && $0.observedAt == at }) else {
                throw MCPError.invalidParams("Review the current mark with list_museum_donations first.")
            }
            try await journal.forgetMuseumDonation(entry, in: scope)
            return "Forgot the donation mark for \(entry.name). Donation status is unknown."
        }
        if name == record.name {
            guard arguments.keys.allSatisfy(["creature", "mark", "source", "observed_at", "confirm_conflict"].contains),
                  case .string(let query) = arguments["creature"], case .string(let raw) = arguments["mark"],
                  let mark = MuseumDonation.Mark(rawValue: raw), case .string(let origin) = arguments["source"],
                  let source = MuseumDonation.Source(rawValue: origin), case .string(let stamp) = arguments["observed_at"],
                  let at = PlanetReading.instant(stamp), case .bool(let confirm) = arguments["confirm_conflict"] ?? .bool(false) else {
                throw MCPError.invalidParams("Give a creature, confirmed mark, observation source and timestamp.")
            }
            let directory = sample ? try CreatureGuide.sample().directory : try await CreatureGuide.loadDirectory(using: reader)
            guard let creature = directory.museumMatch(query) else { throw MCPError.invalidParams("Resolve a unique creature in the public directory before saving.") }
            let entry = MuseumDonation(role: role, creature: creature, mark: mark, source: source, at: at)
            let count = try await journal.recordMuseumDonations([entry], in: scope, confirmConflict: confirm)
            return count == 0 ? "Existing same or newer mark retained." : "Saved " + entry.report
        }
        let filters = try CreatureOutingTool.selection(arguments)
        let guide = sample ? try CreatureGuide.sample() : try await CreatureGuide.load(using: reader)
        let notes = saved.museumOutingNotes(in: guide.directory).filter { $0.matches(filters.query) }
        let outing = guide.outing(for: notes, conditions: filters.conditions)
        var lines = [report(saved), "Public creature directory · \(guide.creatures.count) rows. Unmarked creatures remain unknown."]
        if let notice = guide.directory.offlineNotice { lines.append(notice) }
        if let notice = guide.isletNotice { lines.append(notice) }
        for creature in outing.targets {
            let stack = saved.recordedIngredients.first { $0.itemID == creature.id }
            lines.append(creature.title + " · " + creature.clues)
            if let stack, !saved.needsRecount(stack, ingredientID: creature.id) {
                lines.append("\(stack.quantity) counted · \(stack.sourceLabel) · \(stack.observedAt.ISO8601Format()). Check bag before catching.")
            } else { lines.append("No comparable bag count. Check in game.") }
        }
        for stop in outing.stops { lines.append(stop.title + " · " + stop.summary(for: filters.conditions)) }
        if let later = outing.later { lines.append(later.suggestion) }
        if filters.includeVignettes && !sample && !outing.targets.isEmpty {
            do {
                let table = try await reader.referenceTable("vignettes")
                lines += table.vignetteLeads(for: outing.targets).map { $0.name + " · May attract " + $0.creatures.map(\.title).joined(separator: ", ") }
            } catch { try Task.checkCancellation(); lines.append("Vignette attraction reference unavailable.") }
        }
        lines.append("Catch and donation remain separate. Verify access, bag and game conditions before visiting.")
        return lines.joined(separator: "\n")
    }
}
