import Foundation
import MCP
import PlanetCore

enum SnowfallLookup {
    static let keepsake = Tool(name: "plan_snowfall_keepsake", title: "Budget for a Snowfall Keepsake",
        description: "Search English rewards by name or Neighbor. Supply the player's last completed stage (0 before the first), Archiboos still needed for the next stage and current balance when known. Use open for reported tasks or use_saved_checklist for unchecked tasks from this plan to estimate the gap after collecting their rewards. Travel Pass rewards require a pass.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "neighbor": ["type": "string", "enum": ["Heyu", "Medowlyn", "Rebella"]],
            "reward": ["type": "string", "minLength": 1],
            "open": DailyLookup.openTasks,
            "use_saved_checklist": ["type": "boolean"],
            "completed_stage": ["type": "integer", "minimum": 0],
            "remaining_for_next_stage": ["type": "integer", "minimum": 0],
            "available_archiboos": ["type": "integer", "minimum": 0]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static let invitation = Tool(name: "plan_snowfall_invitation", title: "Invite a Snowfall Neighbor",
        description: "Check current reported Starsea encounters and Bond level. Ordinary visits do not count as Starsea encounters.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["neighbor"], "properties": [
            "neighbor": ["type": "string", "enum": ["Heyu", "Medowlyn", "Rebella"]],
            "starsea_encounters": ["type": "integer", "minimum": 0],
            "bond_level": ["type": "integer", "minimum": 0]]],
        annotations: .init(readOnlyHint: true, openWorldHint: false))

    static func run(_ name: String, _ args: [String: Value], reader: CatalogueReader,
                    journal: PlayGoalJournal, scope: PlayGoalScope) async throws -> String {
        func count(_ key: String) throws -> Int? {
            guard let value = args[key] else { return nil }
            guard case .int(let n) = value, n >= 0 else { throw MCPError.invalidParams("Use a nonnegative integer for \(key).") }
            return n
        }
        let now = Date()
        let source = Snowfall.period(at: now) + "\n" + Snowfall.notice.absoluteString
        var neighbor: String?
        if let value = args["neighbor"] {
            guard case .string(let person) = value, Snowfall.neighbors.contains(person) else {
                throw MCPError.invalidParams("Choose Heyu, Medowlyn or Rebella.")
            }
            neighbor = person
        }
        if name == invitation.name {
            guard let neighbor, args.keys.allSatisfy({ ["neighbor", "starsea_encounters", "bond_level"].contains($0) }) else {
                throw MCPError.invalidParams("Name the Neighbor and include only current Starsea encounters and Bond level if known.")
            }
            let action = try Snowfall.invitation(neighbor, encounters: count("starsea_encounters"), bond: count("bond_level"), at: now)
            return [action, Snowfall.requirements, source].joined(separator: "\n")
        }
        let keys = ["neighbor", "reward", "completed_stage", "remaining_for_next_stage", "available_archiboos", "open", "use_saved_checklist"]
        guard args.keys.allSatisfy(keys.contains) else { throw MCPError.invalidParams("Use the listed Keepsake fields.") }
        var query = ""
        if let value = args["reward"] {
            guard case .string(let text) = value, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw MCPError.invalidParams("Enter a reward name.")
            }
            query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let stage = try count("completed_stage")
        let remaining = try count("remaining_for_next_stage")
        let balance = try count("available_archiboos")
        guard neighbor != nil || (!query.isEmpty && stage == nil) else {
            throw MCPError.invalidParams("Name a Neighbor for progress, or search for a reward without progress.")
        }
        guard remaining == nil || stage != nil else { throw MCPError.invalidParams("Include the last completed stage.") }
        guard case .array(let tasks) = args["open"] ?? .array([]) else {
            throw MCPError.invalidParams("Supply open Footprints by board and title.")
        }
        guard case .bool(let useSaved) = args["use_saved_checklist"] ?? .bool(false),
              !useSaved || tasks.isEmpty else {
            throw MCPError.invalidParams("Use either the saved checklist or the open tasks you report here.")
        }
        let guide = try await SnowfallGuide.load(using: reader)
        let matches = guide.search(query, neighbor: neighbor)
        var footprints: Snowfall.Footprints?
        var evidence: [String] = []
        if useSaved && !matches.isEmpty {
            let plan = try await journal.read(scope)
            if let board = plan.checklist {
                if let notice = board.offlineNotice { evidence.append(notice) }
                let now = Date.now
                footprints = Snowfall.Footprints(board.currentOpen(at: now), savedAt: board.savedAt)
                if board.entries.contains(where: { $0.archiboos != nil && board.needsRecheck($0, at: now) }) {
                    evidence.append("Recheck older Footprints in game before counting their possible rewards.")
                }
                if footprints == nil {
                    evidence.append("No unchecked Archiboo rewards on the checklist saved \(board.savedAt.ISO8601Format()).")
                }
            } else {
                evidence.append("No saved checklist available in this chat.")
            }
        } else if !tasks.isEmpty && !matches.isEmpty {
            let daily = try await DailyGuide.load(using: reader)
            let selection = try DailyLookup.select(tasks, in: daily)
            evidence = selection.questions
            if let notice = daily.offlineNotice { evidence.append(notice) }
            footprints = Snowfall.Footprints(daily.activities(openIDs: selection.ids))
            if footprints == nil {
                evidence.append("No confirmed Archiboo amounts for the selected tasks.")
            }
            evidence.append("Miracle Parade · \(DailyGuide.source.absoluteString)")
        }
        if let footprints { evidence.append(footprints.summary + "\n" + footprints.details) }
        var lines = matches.map { reward in
            reward.title + "\n" + reward.details + "\n" +
                guide.budget(for: reward, completed: stage, remaining: remaining, balance: balance,
                             footprints: footprints, at: now)
        }
        lines += evidence
        if let notice = guide.offlineNotice { lines.insert(notice, at: 0) }
        if matches.isEmpty { lines.append("No matching Keepsakes. Try a shorter English name.") }
        lines.append("Travel Pass rewards require a pass. Confirm redemption in game.\nMiracle Parade · \(SnowfallGuide.source.absoluteString)")
        lines.append(source)
        return lines.joined(separator: "\n\n")
    }
}
