import Foundation
import MCP
import PlanetCore

enum SnowfallLookup {
    static let keepsake = Tool(name: "plan_snowfall_keepsake", title: "Budget for a Snowfall Keepsake",
        description: "Search English rewards by name or Neighbor. Supply the player's last completed stage (0 before the first), Archiboos still needed for the next stage, current balance and Travel Pass access when known. Use open for reported tasks or use_saved_checklist for unchecked tasks from this plan. A stage budget and reward access are separate.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "neighbor": ["type": "string", "enum": ["Heyu", "Medowlyn", "Rebella"]],
            "reward": ["type": "string", "minLength": 1],
            "open": DailyLookup.openTasks,
            "use_saved_checklist": ["type": "boolean"],
            "has_travel_pass": ["type": "boolean", "description": "True for either an active Travel Pass or Wonder Travel Pass. Omit if unknown."],
            "completed_stage": ["type": "integer", "minimum": 0],
            "remaining_for_next_stage": ["type": "integer", "minimum": 0],
            "available_archiboos": ["type": "integer", "minimum": 0]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static let invitation = Tool(name: "plan_snowfall_invitation", title: "Invite a Snowfall Neighbor",
        description: "Check reported Starsea encounters and Bond level. For earlier readings use observed_at with a UTC offset. A dated report can show both conditions were met before the season ended. Ordinary visits do not count as Starsea encounters.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["neighbor"], "properties": [
            "neighbor": ["type": "string", "enum": ["Heyu", "Medowlyn", "Rebella"]],
            "starsea_encounters": ["type": "integer", "minimum": 0],
            "bond_level": ["type": "integer", "minimum": 0],
            "observed_at": ["type": "string", "format": "date-time"]]],
        annotations: .init(readOnlyHint: true, openWorldHint: false))

    static func run(_ name: String, _ args: [String: Value], reader: CatalogueReader,
                    journal: PlayGoalJournal, scope: PlayGoalScope, at now: Date = .now) async throws -> String {
        func count(_ key: String) throws -> Int? {
            guard let value = args[key] else { return nil }
            guard case .int(let n) = value, n >= 0 else { throw MCPError.invalidParams("Use a nonnegative integer for \(key).") }
            return n
        }
        let source = Snowfall.period(at: now) + "\n" + Snowfall.notice.absoluteString
        var neighbor: String?
        if let value = args["neighbor"] {
            guard case .string(let person) = value, Snowfall.neighbors.contains(person) else {
                throw MCPError.invalidParams("Choose Heyu, Medowlyn or Rebella.")
            }
            neighbor = person
        }
        if name == invitation.name {
            guard let neighbor, args.keys.allSatisfy({ ["neighbor", "starsea_encounters", "bond_level", "observed_at"].contains($0) }) else {
                throw MCPError.invalidParams("Name the Neighbor and include reported Starsea encounters, Bond and observation time if known.")
            }
            var observedAt: Date?
            if let value = args["observed_at"] {
                guard case .string(let stamp) = value, let date = PlanetReading.instant(stamp), date <= now else {
                    throw MCPError.invalidParams("Use a past observation time with a UTC offset or leave it unknown.")
                }
                observedAt = date
            }
            let action = try Snowfall.invitation(neighbor, encounters: count("starsea_encounters"), bond: count("bond_level"),
                                                  observedAt: observedAt, at: now)
            let evidence = observedAt.map { "Player report from \($0.ISO8601Format())." }
            return [action, evidence, Snowfall.requirements, source].compactMap { $0 }.joined(separator: "\n")
        }
        let keys = ["neighbor", "reward", "completed_stage", "remaining_for_next_stage", "available_archiboos",
                    "open", "use_saved_checklist", "has_travel_pass"]
        guard args.keys.allSatisfy(keys.contains) else { throw MCPError.invalidParams("Use the listed Keepsake fields.") }
        var hasTravelPass: Bool?
        if let value = args["has_travel_pass"] {
            guard case .bool(let hasPass) = value else { throw MCPError.invalidParams("Use true or false for Travel Pass access or leave it unknown.") }
            hasTravelPass = hasPass
        }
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
        let active = (Snowfall.start..<Snowfall.end).contains(now)
        if let footprints {
            if !active { evidence.append("Footprints amounts are reference only outside the redemption window.") }
            evidence.append(footprints.summary + "\n" + footprints.details)
        }
        var lines = matches.map { reward in
            var facts = [reward.title, reward.details, reward.access(hasTravelPass: hasTravelPass, at: now),
                         guide.budget(for: reward, completed: stage, remaining: remaining, balance: balance,
                                      footprints: footprints, at: now)]
            if active, reward.track == "Travel Pass", hasTravelPass == false {
                let free = guide.freeAlternatives(for: reward).map(\.title)
                if !free.isEmpty { facts.append("Free rewards at this stage · " + free.joined(separator: ", ")) }
            }
            return facts.joined(separator: "\n")
        }
        lines += evidence
        if let notice = guide.offlineNotice { lines.insert(notice, at: 0) }
        if matches.isEmpty { lines.append("No matching Keepsakes. Try a shorter English name.") }
        if matches.contains(where: { $0.track == "Travel Pass" }) {
            lines.append([Snowfall.passRequirement, Snowfall.passSales(at: now)].joined(separator: "\n"))
        }
        if active { lines.append("Confirm redemption in game.") }
        lines.append("Miracle Parade · \(SnowfallGuide.source.absoluteString)")
        lines.append(source)
        return lines.joined(separator: "\n\n")
    }
}
