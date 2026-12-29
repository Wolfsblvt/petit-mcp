import Foundation
import MCP
import PlanetCore

enum MoveInLookup {
    static let name: Value = ["type": "string", "minLength": 1]
    private static let map: Value = ["type": "string", "enum": ["Hexia", "Taffeh"]]
    static let count: Value = ["type": "integer", "minimum": 0]
    static let date: Value = ["type": "string", "format": "date-time",
                                     "description": "Known observation time with offset. Omit only for a current report."]
    private static let fields: [String: Value] = ["neighbor": name, "bond_level": count,
                                                  "starsea_encounters": count, "observed_at": date]

    static let plan = Tool(name: "plan_neighbor_invitation", title: "Who moves in next?",
        description: "Compare move-in choices on this device, even without a planet. Start with permanence. Use favorite for one Neighbor in full, or perk, the player's galaxy and dated progress. Never infer Bond or Starsea encounters from visits or favor. A missing name is only not seen. Give goal_id to check a saved move-in wish. No changes.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "language": CatalogueLanguage.schema, "favorite": name, "perk": name, "galaxy": map,
            "galaxy_observed_at": date, "goal_id": ["type": "string", "format": "uuid"],
            "progress": ["type": "array", "items": ["type": "object", "required": ["neighbor"],
                                                     "additionalProperties": false, "properties": .object(fields)]]
        ]], annotations: .init(readOnlyHint: true, openWorldHint: true))

    static let remember = Tool(name: "record_move_in_progress", title: "Remember my move-in progress",
        description: "Only when requested, keep a reported galaxy or one Neighbor’s current Bond level and/or Starsea encounters. A new reading replaces that Neighbor’s earlier reading. Use observed_at for a known past time. No game action.",
        inputSchema: ["type": "object", "additionalProperties": false,
                      "properties": .object(fields.merging(["galaxy": map]) { first, _ in first })],
        annotations: .init(readOnlyHint: false, openWorldHint: false))

    static let save = Tool(name: "save_move_in_goal", title: "Keep my move-in choice",
        description: "Only when the player asks to keep a choice, save a local goal using the exact Neighbor ID from plan_neighbor_invitation. This does not invite anyone. Recheck with the saved goal ID.",
        inputSchema: ["type": "object", "required": ["neighbor_id"], "additionalProperties": false,
                      "properties": ["neighbor_id": name, "language": CatalogueLanguage.schema]],
        annotations: .init(readOnlyHint: false, idempotentHint: true, openWorldHint: true))

    static let tools = [plan, remember, save]

    static func text(_ value: Value?) throws -> String? {
        guard let value else { return nil }
        guard case .string(let raw) = value else { throw invalid }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw invalid }
        return text
    }

    private static var invalid: MCPError {
        .invalidParams("Use a Neighbor name, nonnegative whole counts and a known observation time with offset.")
    }

    private static func time(_ value: Value?, now: Date) throws -> Date {
        guard let stamp = try text(value) else { return now }
        guard let time = PlanetReading.instant(stamp), time <= now else { throw invalid }
        return time
    }

    static func progress(_ args: [String: Value], now: Date) throws -> MoveInProgress {
        func count(_ key: String) throws -> Int? {
            guard let value = args[key] else { return nil }
            guard case .int(let n) = value, n >= 0 else { throw invalid }
            return n
        }
        guard args.keys.allSatisfy({ fields[$0] != nil }), let neighbor = try text(args["neighbor"]),
              args["bond_level"] != nil || args["starsea_encounters"] != nil else { throw invalid }
        return try MoveInProgress(neighbor: neighbor, bond: count("bond_level"),
                                  encounters: count("starsea_encounters"), observedAt: time(args["observed_at"], now: now))
    }

    private static func galaxy(_ value: Value?, observed: Value?, now: Date) throws -> MoveInGalaxy? {
        guard let name = try text(value) else {
            guard observed == nil else { throw invalid }
            return nil
        }
        guard ["Hexia", "Taffeh"].contains(name) else { throw MCPError.invalidParams("Use Hexia or Taffeh.") }
        return try MoveInGalaxy(name: name, observedAt: time(observed, now: now))
    }

    static func record(_ args: [String: Value], journal: PlayGoalJournal, scope: PlayGoalScope) async throws -> (text: String, display: String) {
        let copy = AdviceLanguage.player
        let now = Date.now
        let map = try galaxy(args["galaxy"], observed: args["galaxy"] == nil ? nil : args["observed_at"], now: now)
        var facts = args
        facts.removeValue(forKey: "galaxy")
        let report = try facts.keys.allSatisfy({ $0 == "observed_at" }) ? nil : progress(facts, now: now)
        guard map != nil || report != nil else { throw invalid }
        do { try await journal.recordMoveIn(report, galaxy: map, in: scope) }
        catch PlayGoalJournal.InputError.changedPlan {
            let message = "A newer reading is saved. Check it before replacing it. Nothing changed."
            return (message, copy.tools(message))
        }
        var lines = ["Saved on this device."]
        var display = [copy.tools("Move-in progress saved on this device.")]
        if let map {
            lines.append("\(map.name) · \(map.observedAt.ISO8601Format())")
            display.append(copy.tools("Galaxy: %@ · %@", map.name, copy.stamp(map.observedAt)))
        }
        if let report {
            lines.append("\(report.neighbor) · \(report.evidence)")
            var facts = [report.neighbor, copy.stamp(report.observedAt)]
            if let bond = report.bond { facts.append(copy.tools("Bond Level %@", copy.number(bond))) }
            if let encounters = report.encounters { facts.append(copy.tools("Starsea encounters: %@", copy.number(encounters))) }
            display.append(facts.joined(separator: " · "))
        }
        display.append(copy.tools("If a detail was wrong, tell me the corrected observation and when you saw it."))
        return (lines.joined(separator: "\n"), display.joined(separator: "\n"))
    }

    static func compare(_ args: [String: Value], reader: CatalogueReader, readings: [PlanetReading],
                        journal: PlayGoalJournal, scope: PlayGoalScope, showPlayer: Bool) async throws -> (text: String, display: String?) {
        let now = Date.now
        guard args.keys.allSatisfy(["favorite", "perk", "language", "galaxy", "galaxy_observed_at", "goal_id", "progress"].contains),
              case .array(let rows) = args["progress"] ?? .array([]) else { throw invalid }
        let reports = try rows.map { value in
            guard case .object(let fields) = value else { throw invalid }
            return try progress(fields, now: now)
        }
        let favorite = try text(args["favorite"])
        let perk = try text(args["perk"])
        let map = try galaxy(args["galaxy"], observed: args["galaxy_observed_at"], now: now)
        let saved = try await journal.read(scope)
        var id: UUID?
        if let raw = try text(args["goal_id"]) {
            guard let goalID = UUID(uuidString: raw), saved.goals.contains(where: { $0.id == goalID && $0.moveIn != nil && $0.isOpen }),
                  favorite == nil, perk == nil else { throw MCPError.invalidParams("Choose one open move-in goal from list_play_goals.") }
            id = goalID
        }
        return try await MoveIn.invitation(favorite: favorite, perk: perk, goalID: id, using: reader,
                                           language: CatalogueLanguage.read(args["language"]), readings: readings,
                                           plan: saved, galaxy: map, progress: reports, at: now, showPlayer: showPlayer)
    }

    static func keep(_ args: [String: Value], reader: CatalogueReader, readings: [PlanetReading],
                     journal: PlayGoalJournal, scope: PlayGoalScope) async throws -> PlayGoal {
        guard args.keys.allSatisfy(["neighbor_id", "language"].contains), let id = try text(args["neighbor_id"]) else { throw invalid }
        let answer = try await MoveIn.load(using: reader, language: CatalogueLanguage.read(args["language"]),
                                           readings: readings, plan: journal.read(scope))
        guard let choice = answer.candidates.first(where: { $0.id == id }) else {
            throw MCPError.invalidParams("Choose a listed Neighbor ID. If the guide is offline, try again when it’s available.")
        }
        return try await journal.saveMoveIn(choice, in: scope)
    }
}
