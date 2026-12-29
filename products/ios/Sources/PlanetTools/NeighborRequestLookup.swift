import Foundation
import MCP
import PlanetCore

enum NeighborRequestLookup {
    private static let uuid: Value = ["type": "string", "format": "uuid"]
    private static let report: Value = ["type": "object", "additionalProperties": false,
        "required": ["neighbor", "objective", "kind", "status", "source"], "properties": [
            "neighbor": ["type": "string", "minLength": 1, "maxLength": 300],
            "title": ["type": "string", "minLength": 1, "maxLength": 300],
            "objective": ["type": "string", "minLength": 1, "maxLength": 1500],
            "kind": ["type": "string", "enum": ["request", "bond_memo"]],
            "status": ["type": "string", "enum": ["open", "completed"]],
            "source": ["type": "string", "enum": ["player_report", "screenshot"]],
            "observed_at": ["type": "string", "format": "date-time"],
    ]]

    static let record = Tool(name: "record_neighbor_request", title: "Save a confirmed Neighbor request",
        description: "When the player asks, save the objective actually seen in game as a goal for this planet. Use the actual observation time if known. Generate one goal_id and reuse it for retry. For a correction or confirmed completion, read the exact previous report by goal_id and pass it as replacing. Report completed only if the player says the game shows completion.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["goal_id", "report"],
                      "properties": ["goal_id": uuid, "report": report, "replacing": report]],
        annotations: .init(readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false))

    static let list = Tool(name: "list_neighbor_requests", title: "Which Neighbor requests have I reported?",
        description: "Read the selected planet’s confirmed requests and Bond Memos, with observation source and local goal status. Filter by one Neighbor or read a goal_id for its exact saved report. Use plan_memo separately for public prerequisites and clues.",
        inputSchema: ["type": "object", "additionalProperties": false,
                      "properties": ["goal_id": uuid, "neighbor": ["type": "string"]]],
        annotations: .init(readOnlyHint: true, openWorldHint: false))

    static func run(_ tool: String, _ arguments: [String: Value], journal: PlayGoalJournal,
                    scope: PlayGoalScope, at now: Date = .now, showPlayer: Bool = false) async throws
        -> (text: String, links: [PlayGoal], display: String?) {
        guard scope.role != nil else { throw MCPError.invalidParams("Open the planet you want to check first.") }
        if tool == record.name {
            guard arguments.keys.allSatisfy(["goal_id", "report", "replacing"].contains) else {
                throw MCPError.invalidParams("Give a goal ID, a confirmed report and the exact previous report only for a correction.")
            }
            let id = try goalID(arguments["goal_id"])
            let report = try decode(arguments["report"])
            let previous = try arguments["replacing"].map { try decode($0) }
            do {
                let goal = try await journal.recordNeighborRequest(report, goalID: id, replacing: previous, in: scope, now: now)
                let copy = AdviceLanguage.player
                let undo = previous == nil ? copy.tools("Ask me to remove the request from this plan to take it back.")
                    : copy.tools("Ask me to put back the earlier report if the correction was a mistake.")
                let display = [copy.tools("Saved in this planet’s play plan."), describe(goal: goal, report: report, copy: copy), undo]
                return ("Saved in this planet’s play plan.\n" + describe(goal: goal, report: report), [goal],
                        display.joined(separator: "\n"))
            } catch let error as NeighborRequestError { throw MCPError.invalidParams(error.localizedDescription) }
        }
        guard tool == list.name, arguments.keys.allSatisfy(["goal_id", "neighbor"].contains),
              case .string(let candidate) = arguments["neighbor"] ?? .string("") else {
            throw MCPError.invalidParams("Search by Neighbor or use the exact goal ID.")
        }
        let id = try arguments["goal_id"].map { try goalID($0) }
        let name = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        let plan = try await journal.read(scope)
        let matches = plan.goals.reversed().compactMap { goal -> (PlayGoal, NeighborRequest)? in
            guard let report = goal.neighborRequest, id == nil || id == goal.id,
                  name.isEmpty || name.caseInsensitiveCompare(report.neighbor) == .orderedSame else { return nil }
            return (goal, report)
        }
        guard let (goal, report) = matches.first else {
            let reply = PlayerPassage.answer(showPlayer: showPlayer) { $0.tools("No matching request reports in the selected planet.") }
            return (reply.text, [], reply.display)
        }
        if id != nil {
            let snapshot = try JSONEncoder().encode(report)
            let display = showPlayer ? PlayerPassage.render { describe(goal: goal, report: report, copy: .passage($0)) } : nil
            return (describe(goal: goal, report: report) + "\n\n" + String(decoding: snapshot, as: UTF8.self), [goal], display)
        }
        let reply = PlayerPassage.answer(showPlayer: showPlayer) { copy in
            matches.map { describe(goal: $0.0, report: $0.1, copy: copy) }.joined(separator: "\n\n")
        }
        return (reply.text, matches.map(\.0), reply.display)
    }

    private static func describe(goal: PlayGoal, report: NeighborRequest, copy: AdviceLanguage = .tool) -> String {
        if copy.isTool {
            let plan = goal.isPutAway ? "Put away" : (goal.completed ? "Finished" : "Open")
            return "\(report.summary)\n\(plan) in play plan · Goal \(goal.id.uuidString)"
        }
        let state = goal.isPutAway ? copy.tools("Put away in your plan.")
            : (goal.completed ? copy.tools("Finished in your plan.") : copy.tools("Open in your plan."))
        return report.summary(copy: copy) + "\n" + state
    }

    private static func goalID(_ value: Value?) throws -> UUID {
        guard case .string(let raw) = value, let id = UUID(uuidString: raw) else {
            throw MCPError.invalidParams("Use an exact UUID for this request goal.")
        }
        return id
    }

    private static func decode(_ value: Value?) throws -> NeighborRequest {
        guard case .object(let fields) = value, NeighborRequest.fields.isSuperset(of: fields.keys),
              let report = try? JSONDecoder().decode(NeighborRequest.self, from: JSONEncoder().encode(fields)), report.valid else {
            throw MCPError.invalidParams("Supply the confirmed Neighbor, objective, kind, status and source. Include the title or observation time when known.")
        }
        return report
    }
}
