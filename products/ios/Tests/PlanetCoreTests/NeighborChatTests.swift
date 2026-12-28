import Foundation
import MCP
import PlanetCore
@testable import PlanetTools
import XCTest

final class NeighborChatTests: XCTestCase {
    func testChatsFollowGameResetAndKeepAnAmbiguousDayAmbiguous() throws {
        let reset = try instant("2026-03-08T05:00:00Z")
        let now = reset.addingTimeInterval(1_800)
        let clock = BeforeResetGuide(now: now, server: .europe, localZone: .current, reportedReset: nil)
        let chats = [
            NeighborChatReport(name: "Cove", timing: .instant(reset.addingTimeInterval(-1))),
            NeighborChatReport(name: "Meadow", timing: .day(date: "2026-03-08", timeZone: "UTC"), source: .screenshot),
            NeighborChatReport(name: "Orchard", timing: .instant(reset)),
            NeighborChatReport(name: "Future", timing: .instant(now.addingTimeInterval(1))),
        ]
        let names = ["Cove", "Meadow", "Orchard", "orchard", "Future"]
        let round = NeighborChatRound(card: nil, names: names, chats: chats, clock: clock)
        XCTAssertEqual(round.reset, reset)
        XCTAssertEqual(round.stops.map(\.name), ["Cove", "Future", "Meadow", "Orchard"])
        XCTAssertEqual(round.stops.map(\.status), [.unreported, .unreported, .checkTime, .recorded])
        XCTAssertEqual(round.stops.first { $0.name == "Meadow" }?.latest?.source, .screenshot)
        let unknown = BeforeResetGuide(now: now, server: nil, localZone: .current, reportedReset: nil)
        XCTAssertTrue(NeighborChatRound(card: nil, names: names, chats: chats, clock: unknown).stops.allSatisfy {
            $0.status == .resetUnknown
        })
        let newDay = BeforeResetGuide(now: reset.addingTimeInterval(86_400), server: .europe,
                                      localZone: .current, reportedReset: nil)
        XCTAssertTrue(NeighborChatRound(card: nil, names: names, chats: chats, clock: newDay).stops.allSatisfy {
            $0.status == .unreported
        })
    }

    func testChatJournalAndToolKeepVisitsAndGiftsSeparateThroughRestore() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "111", server: "fixture"))
        let other = PlayGoalScope(journalID: UUID(), role: .init(uid: "112", server: "fixture"))
        let journal = PlayGoalJournal()
        let now = try instant("2026-03-08T05:30:00Z")
        let stamp = "2026-03-08T05:25:00.123456Z"
        let id = UUID().uuidString
        let args: [String: Value] = ["names": ["Cove"], "game_server": "europe"]
        let report: [String: Value] = ["id": .string(id), "name": "Cove", "source": "player_report", "chatted_at": .string(stamp)]
        func run(_ tool: Tool, _ args: [String: Value], in planet: PlayGoalScope? = nil) async throws -> String {
            try await NeighborChatLookup.run(tool.name, args, journal: journal, scope: planet ?? scope, card: nil, at: now)
        }

        _ = try await journal.setVisited(true, name: "Cove", in: scope, now: now)
        try await journal.recordGift(.init(name: "Cove", gift: "Pear", timing: .instant(now)), in: scope, now: now)
        let before = try await run(NeighborChatLookup.plan, args)
        XCTAssertTrue(before.contains("No chat reported since reset"))
        _ = try await run(NeighborChatLookup.record, ["report": .object(report)])
        _ = try await run(NeighborChatLookup.record, ["report": .object(report)])
        let seen = try await run(NeighborChatLookup.plan, args)
        XCTAssertTrue(seen.contains("Chat reported since reset"))
        let foreign = try await run(NeighborChatLookup.plan, args, in: other)
        XCTAssertTrue(foreign.contains("No chat reported since reset"))
        let listed = try await run(NeighborChatLookup.history, ["id": .string(id)])
        let snapshot = try XCTUnwrap(listed.split(separator: "\n").last)
        let old = try JSONDecoder().decode(Value.self, from: Data(snapshot.utf8))
        let corrected = report.merging(["source": "screenshot"]) { _, rhs in rhs }
        _ = try await run(NeighborChatLookup.record, ["report": .object(corrected), "replacing": old])

        let backup = try await journal.exportPlan(in: scope, at: now)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: backup) as? [String: Any])
        XCTAssertEqual(object["format"] as? String, "petit-play-plan-v5")
        let receiver = PlayGoalJournal()
        let preview = try await receiver.previewPlan(backup, in: scope)
        let restored = try await receiver.restore(preview)
        XCTAssertEqual(restored.visits.count, 1)
        XCTAssertEqual(restored.giftReports.count, 1)
        XCTAssertEqual(restored.neighborChats.count, 1)
        XCTAssertEqual(restored.neighborChats.first?.source, .screenshot)
        XCTAssertEqual(restored.neighborChats.first?.timing.earliest, try instant(stamp))
        object["format"] = "petit-play-plan-v4"
        do {
            _ = try await receiver.previewPlan(JSONSerialization.data(withJSONObject: object), in: scope)
            XCTFail("A v4 backup cannot declare a chat history.")
        } catch PlayPlanFileError.unreadable {}
        let transfer = try await receiver.exportPortablePlayer(in: scope, at: now)
        XCTAssertTrue(transfer.included.contains { $0.contains("Neighbor chat reports") })

        _ = try await run(NeighborChatLookup.forget, ["id": .string(id)])
        let after = try await journal.read(scope)
        XCTAssertTrue(after.neighborChats.isEmpty)
        XCTAssertEqual(after.visits.count, 1)
        XCTAssertEqual(after.giftReports.count, 1)
    }

    private func instant(_ timestamp: String) throws -> Date { try XCTUnwrap(PlanetReading.instant(timestamp)) }
}
