import Foundation
import MCP
import PlanetCore

enum NeighborChatLookup {
    private static let name: Value = ["type": "string", "minLength": 1, "maxLength": 300]
    private static let uuid: Value = ["type": "string", "format": "uuid"]
    private static let time: Value = ["type": "string", "format": "date-time"]
    private static let report: Value = [
        "type": "object", "additionalProperties": false, "required": ["id", "name", "source"],
        "properties": ["id": uuid, "name": name, "source": ["type": "string", "enum": ["player_report", "screenshot"]],
                       "chatted_at": time, "chatted_on": ["type": "string", "format": "date"],
                       "time_zone": ["type": "string"]],
    ]

    static let plan = Tool(name: "plan_neighbor_chats", title: "Who should I chat with before reset?",
        description: "Check this planet’s dated or player-confirmed Neighbor names against confirmed chat reports. The planet’s own game server sets the reset unless you supply game_server or the next_reset_at shown in game with an offset. With an unknown reset, ask for the clock and keep the saved report dates. A visit or gift alone does not confirm a chat.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "game_server": ["type": "string", "enum": .array(BeforeResetGuide.Server.allCases.map { .string($0.rawValue) })],
            "next_reset_at": time, "names": ["type": "array", "minItems": 1, "maxItems": 100, "items": name],
        ]], annotations: .init(readOnlyHint: true, openWorldHint: false))

    static let history = Tool(name: "list_neighbor_chats", title: "Read confirmed Neighbor chats",
        description: "Read this planet’s chat reports by Neighbor, or the exact chat snapshot by id for a requested correction. Reports keep their original time precision and source.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": ["id": uuid, "name": name]],
        annotations: .init(readOnlyHint: true, openWorldHint: false))

    static let record = Tool(name: "record_neighbor_chat", title: "Remember a confirmed Neighbor chat",
        description: "Save a confirmed chat on the selected planet when the player asks. Use chatted_at with an offset or a date-only chatted_on with an IANA time_zone. Supply a stable UUID and reuse it for retry. To correct a chat, pass the exact old report from list_neighbor_chats by id as replacing.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["report"],
                      "properties": ["report": report, "replacing": report]],
        annotations: .init(readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false))

    static let forget = Tool(name: "forget_neighbor_chat", title: "Forget a confirmed Neighbor chat",
        description: "Forget the exact report ID from this planet on the player’s request.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["id"], "properties": ["id": uuid]],
        annotations: .init(readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false))

    static let tools = [plan, history, record, forget]

    static func run(_ tool: String, _ args: [String: Value], journal: PlayGoalJournal,
                    scope: PlayGoalScope, card: PlanetReading?, at now: Date = .now) async throws -> String {
        try await reply(tool, args, journal: journal, scope: scope, card: card, at: now, showTranslation: false).text
    }

    static func reply(_ tool: String, _ args: [String: Value], journal: PlayGoalJournal,
                      scope: PlayGoalScope, card: PlanetReading?, at now: Date,
                      showTranslation: Bool) async throws -> (text: String, display: String?) {
        guard let role = scope.role else { throw MCPError.invalidParams("Open the planet you want to check first.") }
        let player = AdviceLanguage.player
        switch tool {
        case plan.name:
            let chats = try await journal.read(scope).neighborChats
            let roster = card?.role == role ? card : nil
            let home = ShoppingLookup.gameServer(role)
            return (try planReport(args, card: roster, chats: chats, home: home, at: now, copy: .tool),
                    showTranslation ? try planReport(args, card: roster, chats: chats, home: home, at: now, copy: player) : nil)
        case history.name:
            guard args.keys.allSatisfy(["id", "name"].contains) else { throw MCPError.invalidParams("Use a Neighbor name or report ID.") }
            let id = try args["id"].map { try reportID($0) }
            let name = try args["name"].map { try neighborName($0) }
            let chats = try await journal.read(scope).neighborChats
            let matches = chats.reversed().filter { chat in
                (id == nil || chat.id == id) && (name?.caseInsensitiveCompare(chat.name) ?? .orderedSame) == .orderedSame
            }
            guard let first = matches.first else {
                let message = "No matching confirmed chats on this planet."
                return (message, showTranslation ? player.tools(message) : nil)
            }
            if id != nil {
                let data = try JSONEncoder().encode(fields(first))
                return (first.summary + "\n" + String(decoding: data, as: UTF8.self),
                        showTranslation ? first.summary(copy: player) : nil)
            }
            func history(copy: AdviceLanguage) -> String {
                matches.map { "\($0.summary(copy: copy)) · \($0.id.uuidString)" }.joined(separator: "\n")
            }
            return (history(copy: .tool), showTranslation ? history(copy: player) : nil)
        case record.name:
            guard args.keys.allSatisfy(["report", "replacing"].contains) else {
                throw MCPError.invalidParams("Supply the confirmed chat and the exact previous report only for a correction.")
            }
            let report = try decode(args["report"])
            let previous = try args["replacing"].map { try decode($0) }
            do { _ = try await journal.recordNeighborChat(report, replacing: previous, in: scope, now: now) }
            catch let error as NeighborChatError { throw MCPError.invalidParams(error.localizedDescription) }
            let undo = previous.map { player.tools("To take back the correction, ask me to put back this report: %@", $0.summary(copy: player)) }
                ?? player.tools("Ask me to remove this report to take it back.")
            return ("Chat saved · \(report.summary) · \(report.id.uuidString)",
                    showTranslation ? player.tools("Chat saved · %@", report.summary(copy: player)) + "\n" + undo : nil)
        case forget.name:
            guard args.count == 1 else { throw MCPError.invalidParams("Supply the exact chat ID.") }
            let id = try reportID(args["id"])
            guard let report = try await journal.read(scope).neighborChats.first(where: { $0.id == id }) else {
                return ("That chat report is already absent.", showTranslation ? player.tools("That chat report is already absent.") : nil)
            }
            do { _ = try await journal.forgetNeighborChat(report, in: scope) }
            catch let error as NeighborChatError { throw MCPError.invalidParams(error.localizedDescription) }
            return ("Forgot the chat with \(report.name) · \(id.uuidString)",
                    showTranslation ? player.tools("Removed the chat report for %@. To add it again, tell me when you spoke.", report.name) : nil)
        default: throw MCPError.invalidParams("Choose a Neighbor chat operation.")
        }
    }

    private static func planReport(_ args: [String: Value], card: PlanetReading?, chats: [NeighborChatReport],
                                   home: BeforeResetGuide.Server?, at now: Date, copy: AdviceLanguage) throws -> String {
        guard args.keys.allSatisfy(["game_server", "next_reset_at", "names"].contains) else {
            throw MCPError.invalidParams("Supply the game server, next reset, or names of Neighbors you checked in game.")
        }
        let server: BeforeResetGuide.Server? = try args["game_server"].map { value in
            guard case .string(let raw) = value, let match = BeforeResetGuide.Server(rawValue: raw) else {
                throw MCPError.invalidParams("Choose a known game server.")
            }
            return match
        }
        let nextReset: Date? = try args["next_reset_at"].map { value in
            guard case .string(let stamp) = value, let reset = PlanetReading.instant(stamp),
                  now < reset, reset <= now.addingTimeInterval(86_400) else {
                throw MCPError.invalidParams("Give the upcoming game reset with an offset and within the next 24 hours.")
            }
            return reset
        }
        let names: [String]? = try args["names"].map { value in
            guard case .array(let rows) = value, (1...100).contains(rows.count) else {
                throw MCPError.invalidParams("Give one to one hundred confirmed Neighbor names.")
            }
            return try rows.map(neighborName)
        }
        let clock = BeforeResetGuide(now: now, server: server ?? home, localZone: .current, reportedReset: nextReset)
        let round = NeighborChatRound(card: card, names: names, chats: chats, clock: clock)
        var lines: [String] = []
        if let reset = round.reset {
            let basis = clock.usedReportedReset ? copy.tools("player report") : copy.tools("published server schedule · %@", BeforeResetGuide.resetSource)
            lines.append(copy.tools("Checking chats since %@ · %@", copy.stamp(reset), basis))
        } else { lines.append(copy.tools("Game reset unknown. Choose the server or report the reset shown in game.")) }
        if let card = round.card {
            lines.append(copy.tools("Roster · %@ · %@", card.source, copy.stamp(card.observedAt)))
            if let coverage = card.roster?.coverage(copy: copy), !coverage.isEmpty { lines.append(coverage) }
        } else if names != nil { lines.append(copy.tools("Using the names you confirmed in game.")) }
        if round.stops.isEmpty { lines.append(copy.tools("Give the Neighbor names you checked in game or import a card with a roster.")) }
        lines += round.stops.map { stop in
            let previous = stop.latest.map { " · \($0.timing.label(copy: copy)) · \($0.sourceLabel(copy: copy))" } ?? ""
            return "\(stop.name) · \(stop.status.label(copy: copy))" + previous
        }
        lines.append(copy.tools("Tap a Neighbor’s portrait on the in-game map to check today’s chat and gift. Check Bond and task credit separately. Daily chat reference · %@", NeighborChatRound.guide.absoluteString))
        return lines.joined(separator: "\n")
    }

    private static func neighborName(_ value: Value) throws -> String {
        if case .string(let text) = value {
            let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if (1...300).contains(name.count) { return name }
        }
        throw MCPError.invalidParams("Give one confirmed Neighbor name.")
    }

    private static func reportID(_ value: Value?) throws -> UUID {
        guard case .string(let text) = value, let id = UUID(uuidString: text) else {
            throw MCPError.invalidParams("Give the exact chat report UUID.")
        }
        return id
    }

    private static func decode(_ value: Value?) throws -> NeighborChatReport {
        guard case .object(let row) = value, row.keys.allSatisfy(["id", "name", "source", "chatted_at", "chatted_on", "time_zone"].contains),
              let name = row["name"], case .string(let label) = row["source"], let source = NeighborReportSource(rawValue: label) else {
            throw MCPError.invalidParams("Supply a chat report with its UUID, Neighbor, source and observation time.")
        }
        let timing: NeighborReportTime
        if case .string(let stamp) = row["chatted_at"], let instant = PlanetReading.instant(stamp),
           row["chatted_on"] == nil, row["time_zone"] == nil {
            timing = .instant(instant)
        } else if row["chatted_at"] == nil, case .string(let date) = row["chatted_on"], case .string(let zone) = row["time_zone"] {
            timing = .day(date: date, timeZone: zone)
        } else { throw MCPError.invalidParams("Use one offset-bearing instant or one date with its time zone.") }
        return try NeighborChatReport(id: reportID(row["id"]), name: neighborName(name), timing: timing, source: source)
    }

    private static func fields(_ report: NeighborChatReport) -> [String: Value] {
        var row: [String: Value] = ["id": .string(report.id.uuidString), "name": .string(report.name), "source": .string(report.source.rawValue)]
        switch report.timing {
        case .instant(let instant):
            row["chatted_at"] = .string(PlanetReading.exportTimestamp(instant))
        case .day(let date, let zone):
            row["chatted_on"] = .string(date)
            row["time_zone"] = .string(zone)
        }
        return row
    }
}
