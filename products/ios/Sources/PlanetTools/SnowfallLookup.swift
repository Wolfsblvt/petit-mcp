import Foundation
import MCP
import PlanetCore

enum SnowfallLookup {
    private static let neighbors: Value = ["type": "string", "enum": .array(Snowfall.neighbors.map { .string($0) })]
    private static let countField: Value = ["type": "integer", "minimum": 0]
    private static let timeField: Value = ["type": "string", "format": "date-time"]
    private static let idField: Value = ["type": "string", "format": "uuid"]
    private static let progressFields: [String: Value] = [
        "completed_stage": countField, "remaining_for_next_stage": countField,
        "available_archiboos": countField,
        "has_travel_pass": ["type": "boolean", "description": "True for either Travel Pass or Wonder Travel Pass."],
    ]
    private static let invitationFields: [String: Value] = [
        "starsea_encounters": countField, "bond_level": countField, "observed_at": timeField,
    ]
    private static let reportSchema: Value = [
        "type": "object", "additionalProperties": false, "required": ["report_id", "neighbor", "source"],
        "properties": .object(progressFields.merging(invitationFields) { _, rhs in rhs }.merging([
            "report_id": idField, "neighbor": neighbors,
            "source": ["type": "string", "enum": ["player_report", "screenshot"]],
        ]) { _, rhs in rhs }),
    ]

    static let record = Tool(name: "record_snowfall_report", title: "Remember confirmed Snowfall progress",
        description: "Save a confirmed report on the selected planet when the player asks. Use the actual observation time if known. Supply a stable report UUID and reuse it for retries. To correct a report, read it by exact ID and pass the returned object as replacing. Keep its ID, Neighbor and any facts that still apply. Leave unknown fields out.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["report"], "properties": [
            "report": reportSchema, "replacing": reportSchema,
        ]], annotations: .init(readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false))

    static let reports = Tool(name: "list_snowfall_reports", title: "Read this planet’s saved Snowfall reports",
        description: "List confirmed reports and their IDs, source, observation time and known facts. Select an exact report ID to also read the complete object for a requested correction.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "neighbor": neighbors, "report_id": idField,
        ]], annotations: .init(readOnlyHint: true, openWorldHint: false))

    static let forget = Tool(name: "forget_snowfall_report", title: "Forget a Snowfall report",
        description: "Remove the exact saved report the player asks to forget from this planet.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["report_id"],
                      "properties": ["report_id": idField]],
        annotations: .init(readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false))

    static let journalTools = [record, reports, forget]

    static let keepsake = Tool(name: "plan_snowfall_keepsake", title: "Budget for a Snowfall Keepsake",
        description: "Search English rewards by name or Neighbor. Supply the player's last completed stage (0 before the first), Archiboos still needed for the next stage, current balance and Travel Pass access when known. Or select an exact saved_report_id and use its recorded facts. Use open for reported tasks or use_saved_checklist for unchecked tasks from this plan. A stage budget and reward access are separate.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": .object(progressFields.merging([
            "neighbor": neighbors,
            "reward": ["type": "string", "minLength": 1],
            "open": DailyLookup.openTasks,
            "use_saved_checklist": ["type": "boolean"],
            "saved_report_id": idField,
        ]) { _, rhs in rhs })],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static let invitation = Tool(name: "plan_snowfall_invitation", title: "Invite a Snowfall Neighbor",
        description: "Check reported Starsea encounters and Bond level, or select an exact saved_report_id. For earlier readings use observed_at with a UTC offset. A dated report can show both conditions were met before the season ended. Ordinary visits do not count as Starsea encounters.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": .object(invitationFields.merging([
            "neighbor": neighbors, "saved_report_id": idField,
        ]) { _, rhs in rhs })],
        annotations: .init(readOnlyHint: true, openWorldHint: false))

    static func run(_ name: String, _ args: [String: Value], reader: CatalogueReader,
                    journal: PlayGoalJournal, scope: PlayGoalScope, at now: Date = .now) async throws -> String {
        try await answer(name, args, reader: reader, journal: journal, scope: scope, at: now).text
    }

    static func answer(_ name: String, _ args: [String: Value], reader: CatalogueReader,
                       journal: PlayGoalJournal, scope: PlayGoalScope, at now: Date = .now,
                       showPlayer: Bool = false) async throws -> (text: String, display: String?) {
        if journalTools.contains(where: { $0.name == name }) {
            let report = try await journalReply(name, args, journal: journal, scope: scope, at: now)
            return (report.text, report.display)
        }
        func source(_ copy: AdviceLanguage) -> String {
            Snowfall.period(at: now, language: copy) + "\n" + Snowfall.notice.absoluteString
        }
        func count(_ key: String) throws -> Int? {
            guard let value = args[key] else { return nil }
            guard case .int(let n) = value, n >= 0 else { throw MCPError.invalidParams("Use a nonnegative integer for \(key).") }
            return n
        }
        let specifiedNeighbor = try Self.neighbor(args["neighbor"])
        var saved: SnowfallReport?
        if let value = args["saved_report_id"] {
            let id = try reportID(value)
            let fields = name == invitation.name ? invitationFields : progressFields
            guard scope.role != nil, args.keys.allSatisfy({ fields[$0] == nil }) else {
                throw MCPError.invalidParams("Use one saved report on the selected planet, or enter the observations for this estimate.")
            }
            guard let report = try await journal.read(scope).snowfallReports.first(where: { $0.id == id }),
                  specifiedNeighbor.map({ $0 == report.neighbor }) != false,
                  (name == invitation.name ? report.hasInvitationFacts : report.hasKeepsakeFacts) else {
                throw MCPError.invalidParams("Choose a saved Snowfall report for this Neighbor and type of check.")
            }
            saved = report
        }
        let neighbor = saved?.neighbor ?? specifiedNeighbor
        func reportEvidence(_ copy: AdviceLanguage) -> String? {
            saved.map { report in
                let heading = copy == .tool
                    ? "Saved report \(report.id.uuidString) · \(report.provenance)"
                    : copy.tools("Saved report · %@", report.provenance(copy: copy))
                return heading + "\n" + report.evidence(copy: copy).joined(separator: " · ")
            }
        }
        if name == invitation.name {
            guard let neighbor, args.keys.allSatisfy({ ["neighbor", "saved_report_id"].contains($0) || invitationFields[$0] != nil }) else {
                throw MCPError.invalidParams("Name the Neighbor and include reported Starsea encounters, Bond and observation time if known.")
            }
            if saved != nil, saved?.instant == nil {
                return PlayerPassage.answer(showPlayer: showPlayer) { copy in
                    [copy.tools("Use a dated report or check the current counts for %@. The saved observation time is unknown.", neighbor),
                     reportEvidence(copy) ?? "", Snowfall.requirements(copy: copy), source(copy)].joined(separator: "\n")
                }
            }
            var observedAt = saved?.instant
            if let value = args["observed_at"] {
                guard case .string(let stamp) = value, let date = PlanetReading.instant(stamp), date <= now else {
                    throw MCPError.invalidParams("Use a past observation time with a UTC offset or leave it unknown.")
                }
                observedAt = date
            }
            let encounters = try saved?.starseaEncounters ?? count("starsea_encounters")
            let bond = try saved?.bondLevel ?? count("bond_level")
            return PlayerPassage.answer(showPlayer: showPlayer) { copy in
                let action = Snowfall.invitation(neighbor, encounters: encounters, bond: bond,
                                                 observedAt: observedAt, at: now, copy: copy)
                let evidence = reportEvidence(copy) ?? observedAt.map { copy.tools("Player report from %@.", copy.stamp($0)) }
                return [action, evidence, Snowfall.requirements(copy: copy), source(copy)].compactMap { $0 }.joined(separator: "\n")
            }
        }
        let keys = ["neighbor", "reward", "open", "use_saved_checklist", "saved_report_id"]
        guard args.keys.allSatisfy({ keys.contains($0) || progressFields[$0] != nil }) else {
            throw MCPError.invalidParams("Use the listed Keepsake fields.")
        }
        var hasTravelPass = saved?.hasTravelPass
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
        let stage = try saved?.completedStage ?? count("completed_stage")
        let remaining = try saved?.remainingForNextStage ?? count("remaining_for_next_stage")
        let balance = try saved?.availableArchiboos ?? count("available_archiboos")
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
        let guide = try await SnowfallGuide.load(using: reader, language: GameLanguage.selected.rawValue)
        let matches = guide.search(query, neighbor: neighbor)
        var footprints: Snowfall.Footprints?
        var evidence: [(AdviceLanguage) -> String?] = []
        if useSaved && !matches.isEmpty {
            let plan = try await journal.read(scope)
            if let board = plan.checklist {
                evidence.append { board.offlineNotice(copy: $0) }
                footprints = Snowfall.Footprints(board.currentOpen(at: now), savedAt: board.savedAt)
                if board.entries.contains(where: { $0.archiboos != nil && board.needsRecheck($0, at: now) }) {
                    evidence.append { $0.tools("Recheck older Footprints in game before counting their possible rewards.") }
                }
                if footprints == nil {
                    evidence.append { $0.tools("No unchecked Archiboo rewards on the checklist saved %@.", $0.stamp(board.savedAt)) }
                }
            } else {
                evidence.append { $0.tools("No saved checklist available in this chat.") }
            }
        } else if !tasks.isEmpty && !matches.isEmpty {
            let daily = try await DailyGuide.load(using: reader, language: GameLanguage.selected.rawValue)
            let selection = try DailyLookup.select(tasks, in: daily)
            evidence = selection.unresolved.map { issue in
                { copy in
                    if issue.matches.isEmpty {
                        return copy.tools("No match for %@ on %@.", issue.title, issue.board.label(copy: copy))
                    }
                    let prompt = issue.chooseSet ? copy.tools("Which set for %@?", issue.title)
                        : copy.tools("Which objective for %@?", issue.title)
                    return prompt + "\n" + issue.matches.map { "\($0.label(copy: copy)) · \($0.action)" }.joined(separator: "\n")
                }
            }
            evidence.append { daily.offlineNotice(copy: $0) }
            footprints = Snowfall.Footprints(daily.activities(openIDs: selection.ids))
            if footprints == nil {
                evidence.append { $0.tools("No confirmed Archiboo amounts for the selected tasks.") }
            }
            evidence.append { $0.tools("Miracle Parade · %@", DailyGuide.source.absoluteString) }
        }
        let active = (Snowfall.start..<Snowfall.end).contains(now)
        return PlayerPassage.answer(showPlayer: showPlayer) { copy in
            var lines = matches.map { reward in
                var facts = [reward.title, reward.details(copy: copy), reward.access(hasTravelPass: hasTravelPass, at: now, copy: copy),
                             guide.budget(for: reward, completed: stage, remaining: remaining, balance: balance,
                                          footprints: footprints, at: now, copy: copy)]
                if active, reward.track == "Travel Pass", hasTravelPass == false {
                    let free = guide.freeAlternatives(for: reward).map(\.title)
                    if !free.isEmpty { facts.append(copy.tools("Free rewards at this stage · %@", free.joined(separator: ", "))) }
                }
                return facts.joined(separator: "\n")
            }
            lines += evidence.compactMap { $0(copy) }
            if let footprints {
                if !active { lines.append(copy.tools("Footprints amounts are reference only outside the redemption window.")) }
                lines.append(footprints.summary(copy: copy) + "\n" + footprints.details)
            }
            if let report = reportEvidence(copy) {
                lines.insert(report + "\n" + copy.tools("Check whether these reported figures still apply."), at: 0)
            }
            if let notice = guide.offlineNotice(copy: copy) { lines.insert(notice, at: 0) }
            if matches.isEmpty { lines.append(copy.tools("No matching Keepsakes. Try a shorter English name.")) }
            if matches.contains(where: { $0.track == "Travel Pass" }) {
                lines.append([Snowfall.passRequirement(copy: copy), Snowfall.passSales(at: now, language: copy)].joined(separator: "\n"))
            }
            if active { lines.append(copy.tools("Confirm redemption in game.")) }
            lines.append(copy.tools("Miracle Parade · %@", SnowfallGuide.source.absoluteString))
            lines.append(source(copy))
            return lines.joined(separator: "\n\n")
        }
    }

    private static func neighbor(_ value: Value?) throws -> String? {
        guard let value else { return nil }
        guard case .string(let name) = value, Snowfall.neighbors.contains(name) else {
            throw MCPError.invalidParams("Choose Heyu, Medowlyn or Rebella.")
        }
        return name
    }

    private static func reportID(_ value: Value?) throws -> UUID {
        guard case .string(let text) = value, let id = UUID(uuidString: text) else {
            throw MCPError.invalidParams("Use the exact Snowfall report UUID.")
        }
        return id
    }

    private static func report(_ value: Value?) throws -> SnowfallReport {
        guard case .object(let payload) = value, SnowfallReport.fields.isSuperset(of: payload.keys),
              let report = try? JSONDecoder().decode(SnowfallReport.self, from: JSONEncoder().encode(payload)) else {
            throw MCPError.invalidParams("Give a Snowfall report with its UUID, Neighbor, source and confirmed facts.")
        }
        return report
    }

    static func journalReply(_ name: String, _ args: [String: Value], journal: PlayGoalJournal,
                             scope: PlayGoalScope, at now: Date = .now) async throws -> (text: String, display: String) {
        guard scope.role != nil else { throw MCPError.invalidParams("Open the plan for the selected planet first.") }
        let copy = AdviceLanguage.player
        func display(_ report: SnowfallReport) -> String {
            let date = report.instant.map(copy.stamp) ?? copy.tools("Observation time unknown")
            return [report.neighbor, report.source.title(copy: copy) + " · " + date,
                    report.evidence(copy: copy).joined(separator: " · ")].joined(separator: "\n")
        }
        switch name {
        case record.name:
            guard args.keys.allSatisfy({ ["report", "replacing"].contains($0) }) else {
                throw MCPError.invalidParams("Give one confirmed report and the exact previous report only for a correction.")
            }
            let report = try Self.report(args["report"])
            let previous = try args["replacing"].map { try Self.report($0) }
            do { try await journal.saveSnowfall(report, replacing: previous, in: scope, now: now) }
            catch let error as SnowfallReportError { throw MCPError.invalidParams(error.localizedDescription) }
            let text = "Saved Snowfall report \(report.id.uuidString) for \(report.neighbor).\n\(report.provenance)\n" +
                report.evidence.joined(separator: " · ")
            let undo = previous.map { copy.tools("To take back the correction, ask me to put back this report: %@", display($0)) }
                ?? copy.tools("Ask me to remove this report to take it back.")
            return (text, [copy.tools("Snowfall report saved."), display(report), undo].joined(separator: "\n"))
        case reports.name:
            guard args.keys.allSatisfy({ ["neighbor", "report_id"].contains($0) }) else {
                throw MCPError.invalidParams("Use a Neighbor name or an exact report UUID.")
            }
            let neighbor = try Self.neighbor(args["neighbor"])
            let id = try args["report_id"].map { try reportID($0) }
            let saved = try await journal.read(scope).snowfallReports
            let matches = saved.reversed().filter { (neighbor == nil || $0.neighbor == neighbor) && (id == nil || $0.id == id) }
            guard !matches.isEmpty else {
                let message = "No saved Snowfall reports match in the selected planet."
                return (message, copy.tools(message))
            }
            let descriptions = matches.map {
                "\($0.neighbor) · \($0.id.uuidString)\n\($0.provenance)\n" + $0.evidence.joined(separator: " · ")
            }.joined(separator: "\n\n")
            let displayed = matches.map(display).joined(separator: "\n\n")
            guard id != nil, let match = matches.first else { return (descriptions, displayed) }
            let snapshot = try JSONEncoder().encode(match)
            return (descriptions + "\n\n" + String(decoding: snapshot, as: UTF8.self), displayed)
        case forget.name:
            guard args.count == 1 else { throw MCPError.invalidParams("Give the exact Snowfall report UUID to forget.") }
            let id = try reportID(args["report_id"])
            let saved = try await journal.read(scope).snowfallReports
            guard let report = saved.first(where: { $0.id == id }) else {
                let message = "That Snowfall report is already absent."
                return (message, copy.tools(message))
            }
            do { _ = try await journal.forgetSnowfall(report, in: scope) }
            catch let error as SnowfallReportError { throw MCPError.invalidParams(error.localizedDescription) }
            return ("Forgot Snowfall report \(id.uuidString) for \(report.neighbor).",
                    copy.tools("Removed the Snowfall report. To add it again, ask me to save these details:") + "\n" + display(report))
        default: throw MCPError.invalidParams("Unknown Snowfall journal operation.")
        }
    }
}
