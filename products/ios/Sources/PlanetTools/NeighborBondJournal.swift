import Foundation
import MCP
import PlanetCore

enum NeighborBondJournal {
    private static let id: Value = ["type": "string", "format": "uuid"]
    private static let report: Value = [
        "type": "object", "additionalProperties": false,
        "required": ["neighbor", "bond_level", "source"],
        "properties": [
            "neighbor": MoveInLookup.name, "bond_level": MoveInLookup.count, "observed_at": MoveInLookup.date,
            "source": ["type": "string", "enum": ["player_report", "screenshot"]],
        ],
    ]

    static let record = Tool(name: "record_neighbor_bond", title: "Remember or correct a Neighbor’s Bond",
        description: "When asked, save a confirmed Bond level for any Neighbor on this planet. Omit observed_at for now, else give the observation or screenshot capture time with offset. Never use Planet Card favor. Use a new UUID for a new observation, reuse it for retry, and supply the exact previous report as replacing when correcting it.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["report_id", "report"],
                      "properties": ["report_id": id, "report": report, "replacing": report]],
        annotations: .init(readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false))

    static let list = Tool(name: "list_neighbor_bonds", title: "Read this planet’s saved Bond readings",
        description: "Read saved Bond observations, source, times and report IDs. Use one exact report ID to find the previous report for correction or forgetting.",
        inputSchema: ["type": "object", "additionalProperties": false,
                      "properties": ["neighbor": MoveInLookup.name, "report_id": id]],
        annotations: .init(readOnlyHint: true, openWorldHint: false))

    static let forget = Tool(name: "forget_neighbor_bond", title: "Forget a saved Bond reading",
        description: "When asked, remove the exact Bond reading on this planet. Older readings can still inform plans.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["report_id"],
                      "properties": ["report_id": id]],
        annotations: .init(readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false))

    static let tools = [record, list, forget]
    private static let invalid = MCPError.invalidParams("Use an exact UUID and a confirmed Bond level, Neighbor, source and observation time.")

    private static func reportID(_ value: Value?) throws -> UUID? {
        try value.map {
            guard case .string(let text) = $0, let id = UUID(uuidString: text) else { throw invalid }
            return id
        }
    }

    static func listReport(_ args: [String: Value], journal: PlayGoalJournal, scope: PlayGoalScope,
                           showPlayer: Bool) async throws -> (text: String, display: String?) {
        guard scope.role != nil else { throw MCPError.invalidParams("Open the plan for the selected planet first.") }
        guard args.keys.allSatisfy(["report_id", "neighbor"].contains) else { throw invalid }
        let id = try reportID(args["report_id"])
        let neighbor = try MoveInLookup.text(args["neighbor"]).map(RecipeGuide.catalogueNameKey)
        let matches = try await journal.read(scope).bondReports.filter { (id == nil || $0.id == id)
            && (neighbor == nil || RecipeGuide.catalogueNameKey($0.neighbor) == neighbor) }
            .sorted { ($0.instant ?? .distantPast) > ($1.instant ?? .distantPast) }
        if matches.isEmpty {
            return PlayerPassage.answer(showPlayer: showPlayer) { $0.tools("No saved Bond readings match on this planet.") }
        }
        let text = try matches.map { report in
            let evidence = ["neighbor": Value.string(report.neighbor), "bond_level": .int(report.bondLevel),
                            "source": .string(report.source.rawValue), "observed_at": .string(report.observedAt)]
            let snapshot = try JSONEncoder().encode(evidence)
            return report.id.uuidString + " · " + String(decoding: snapshot, as: UTF8.self)
        }.joined(separator: "\n")
        let display = showPlayer ? PlayerPassage.render { passage in
            let copy = AdviceLanguage.passage(passage)
            return matches.map {
                copy.tools("%@ · Bond Level %@ · %@ · %@", $0.neighbor, copy.number($0.bondLevel),
                           $0.source.title(copy: copy), $0.instant.map(copy.stamp) ?? $0.observedAt)
            }.joined(separator: "\n")
        } : nil
        return (text, display)
    }

    static func run(_ name: String, _ args: [String: Value], journal: PlayGoalJournal,
                    scope: PlayGoalScope) async throws -> (text: String, display: String) {
        guard scope.role != nil else { throw MCPError.invalidParams("Open the plan for the selected planet first.") }
        let copy = AdviceLanguage.player
        func display(_ report: NeighborBondReport) -> String {
            copy.tools("%@ · Bond Level %@ · %@ · %@", report.neighbor, copy.number(report.bondLevel),
                       report.source.title(copy: copy), report.instant.map(copy.stamp) ?? report.observedAt)
        }
        if name == list.name {
            let report = try await listReport(args, journal: journal, scope: scope, showPlayer: true)
            return (report.text, report.display ?? report.text)
        }
        let id = try reportID(args["report_id"])
        func decode(_ value: Value?, id: UUID) throws -> NeighborBondReport {
            guard case .object(var fields) = value, Set(fields.keys) == NeighborBondReport.fields.subtracting(["report_id"]) else {
                throw invalid
            }
            fields["report_id"] = .string(id.uuidString)
            guard let report = try? JSONDecoder().decode(NeighborBondReport.self, from: JSONEncoder().encode(fields)) else {
                throw invalid
            }
            return report
        }
        if name == record.name {
            guard let id, args.keys.allSatisfy(["report_id", "report", "replacing"].contains),
                  case .object(var told) = args["report"] else { throw invalid }
            if told["observed_at"] == nil {
                // Read out now. A retry keeps the time from its first attempt.
                let first = try await journal.read(scope).bondReports.first { $0.id == id }
                told["observed_at"] = .string(first?.observedAt ?? PlanetReading.exportTimestamp(.now))
            }
            let report = try decode(.object(told), id: id)
            let previous = try args["replacing"].map { try decode($0, id: id) }
            try await journal.saveBond(report, replacing: previous, in: scope)
            let undo = previous.map { copy.tools("To take back the correction, ask me to put back this reading: %@", display($0)) }
                ?? copy.tools("Ask me to remove this reading to take it back.")
            return ("Saved Bond \(report.bondLevel) for \(report.neighbor) · \(report.source.title) · \(report.observedAt) · \(id.uuidString)",
                    copy.tools("Saved · %@", display(report)) + "\n" + undo)
        }
        let saved = try await journal.read(scope).bondReports
        if name == forget.name {
            guard let id, args.count == 1 else { throw invalid }
            guard let report = saved.first(where: { $0.id == id }) else {
                let message = "That Bond reading is already absent."
                return (message, copy.tools(message))
            }
            try await journal.forgetBond(report, in: scope)
            return ("Forgot the Bond \(report.bondLevel) reading for \(report.neighbor) from \(report.observedAt).",
                    copy.tools("Removed · %@. Tell me the reading and its original date to add it again.", display(report)))
        }
        throw invalid
    }
}
