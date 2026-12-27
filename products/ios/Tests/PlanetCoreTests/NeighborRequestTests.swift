import Foundation
import MCP
@testable import PlanetCore
@testable import PlanetTools
import XCTest

final class NeighborRequestTests: XCTestCase {
    func testReportedMemoUsesOneGoalAndOneTimedVisitStop() async throws {
        let role = PlanetReading.Role(uid: "111", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let time = "2026-03-08T05:30:00Z"
        let now = try XCTUnwrap(PlanetReading.instant(time))
        let card = PlanetReading(role: role, source: "Fixture roster", observedAt: now, counters: [:],
                                 roster: .init(names: ["Cove Friend", "Orchard Friend"], unnamedCount: 0))
        let memo = NeighborRequest(neighbor: "Cove Friend", title: "The pier bell", objective: "Bring one brass bell to the pier",
                                   kind: .bondMemo, status: .open, source: .screenshot, observedAt: time)
        let id = UUID()
        let first = try await journal.recordNeighborRequest(memo, goalID: id, in: scope, now: now)
        _ = try await journal.change(.save, title: "Pier after watering", id: id, priority: 5,
                                     minutes: 8, note: "Take the river path", in: scope)
        let repeated = try await journal.recordNeighborRequest(memo, goalID: id, in: scope, now: now)
        XCTAssertEqual(first.id, repeated.id)
        XCTAssertEqual(repeated.note, "Take the river path")
        let plan = try await journal.read(scope)
        XCTAssertEqual(plan.findGoals("brass bell").map(\.id), [id])
        XCTAssertEqual(plan.agenda(availableMinutes: 8).selected.map(\.id), [id])
        XCTAssertTrue(plan.agenda(availableMinutes: 4).selected.isEmpty)
        let round = try XCTUnwrap(NeighborRound(card: card, reports: [], goals: plan.goals))
        XCTAssertEqual(round.stops.first { $0.name == "Cove Friend" }?.requestGoals.map(\.id), [id])
        XCTAssertEqual(round.additionalStop?.name, "Orchard Friend")
        XCTAssertTrue(round.remainingGiftIDs.isEmpty)
        let played = try await journal.setCompleted(true, id: id, in: scope)
        XCTAssertTrue(played.goals[0].completed)
        XCTAssertEqual(played.goals[0].neighborRequest?.status, .open)
    }

    func testAssistantCorrectionAndNativeBackupKeepTheConfirmedObjective() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "111", server: "fixture"))
        let other = PlayGoalScope(journalID: UUID(), role: .init(uid: "112", server: "fixture"))
        let journal = PlayGoalJournal()
        let id = UUID().uuidString
        let open: [String: Value] = ["neighbor": "Pip", "title": "Pip's Crossing", "objective": "Bring two orchard pears",
                                     "kind": "bond_memo", "status": "open", "source": "player_report"]
        let saved = try await NeighborRequestLookup.run(NeighborRequestLookup.record.name, ["goal_id": .string(id), "report": .object(open)],
                                                        journal: journal, scope: scope)
        XCTAssertEqual(saved.links.first?.id.uuidString, id)
        XCTAssertTrue(saved.text.contains("Observation time unknown"))
        let listing = try await NeighborRequestLookup.run(NeighborRequestLookup.list.name, ["goal_id": .string(id)], journal: journal, scope: scope)
        let snapshot = try XCTUnwrap(listing.text.components(separatedBy: "\n\n").last)
        let previous = try JSONDecoder().decode(Value.self, from: Data(snapshot.utf8))
        let done = open.merging(["status": "completed", "source": "screenshot"]) { _, rhs in rhs }
        let finished = try await NeighborRequestLookup.run(NeighborRequestLookup.record.name,
            ["goal_id": .string(id), "report": .object(done), "replacing": previous], journal: journal, scope: scope)
        XCTAssertTrue(try XCTUnwrap(finished.links.first).completed)
        XCTAssertTrue(finished.text.contains("Reported complete"))
        do {
            _ = try await journal.save(try XCTUnwrap(saved.links.first), in: scope)
            XCTFail("A goal editor with the older observation cannot overwrite the confirmed report.")
        } catch NeighborRequestError.changedReport {}
        do {
            _ = try await NeighborRequestLookup.run(NeighborRequestLookup.record.name,
                ["goal_id": .string(id), "report": .object(open), "replacing": previous], journal: journal, scope: scope)
            XCTFail("An obsolete open report cannot replace confirmed completion.")
        } catch MCPError.invalidParams {}
        let foreign = try await NeighborRequestLookup.run(NeighborRequestLookup.list.name, ["goal_id": .string(id)],
                                                          journal: journal, scope: other)
        XCTAssertTrue(foreign.links.isEmpty)
        let backup = try await journal.exportPlan(in: scope)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: backup) as? [String: Any])
        XCTAssertEqual(object["format"] as? String, "petit-play-plan-v6")
        let receiver = PlayGoalJournal()
        let preview = try await receiver.previewPlan(backup, in: scope)
        let restored = try await receiver.restore(preview)
        XCTAssertEqual(restored.goals.first?.neighborRequest?.objective, "Bring two orchard pears")
        XCTAssertEqual(restored.goals.first?.neighborRequest?.source, .screenshot)
        object["format"] = "petit-play-plan-v5"
        do {
            _ = try await receiver.previewPlan(JSONSerialization.data(withJSONObject: object), in: scope)
            XCTFail("An earlier format cannot declare request reports.")
        } catch PlayPlanFileError.unreadable {}
        let desktop = try await receiver.exportPortablePlayer(in: scope)
        XCTAssertTrue(desktop.included.contains { $0.contains("Neighbor request reports") })
    }

    func testMemoReferenceSuppliesTheTitleAndExactListedNeighborOnly() throws {
        let fixture = try XCTUnwrap(Bundle.module.url(forResource: "sample-memos", withExtension: "json", subdirectory: "Fixtures"))
        let guide = try JSONDecoder().decode(MemoGuide.self, from: Data(contentsOf: fixture))
        let memo = try XCTUnwrap(guide.search("Pip's Crossing", neighbor: "Pip").first)
        XCTAssertEqual(memo.neighborNames, ["Pip"])
        XCTAssertEqual(memo.category, "Neighbor Memo")
        XCTAssertNil(memo.goal(sample: true).neighborRequest, "A reference goal cannot assert the player's current objective.")
        let ordinary = NeighborRequest(neighbor: "Pip", objective: "Bring one brass bell", kind: .request, status: .open)
        XCTAssertTrue(ordinary.valid)
        XCTAssertEqual(ordinary.goalTitle, "Pip · Bring one brass bell")
    }
}
