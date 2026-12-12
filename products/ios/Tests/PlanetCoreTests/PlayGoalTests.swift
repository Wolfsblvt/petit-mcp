import Foundation
import PlanetCore
import XCTest

final class PlayGoalTests: XCTestCase {
    func testReopenedPlanKeepsOneSharedBudgetAndSeparatesUnestimatedAndFinishedGoals() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("goals.json")
        let store = PlayGoalJournal(file: file)
        let first = PlayGoal(title: "Harvest", priority: 5, minutes: 8)
        let long = PlayGoal(title: "Visit friends", priority: 5, minutes: 10)
        let short = PlayGoal(title: "Plant flowers", priority: 3, minutes: 5)
        let unknown = PlayGoal(title: "Finish recipe", priority: 5)
        for goal in [long, unknown, short, first] { try await store.save(goal, in: .personal) }
        try await store.setMinutes(15, in: .personal)
        let restored = PlayGoalJournal(file: file)
        let plan = try await restored.read(.personal)
        let agenda = plan.agenda()
        XCTAssertEqual(agenda.selected, [first, short])
        XCTAssertEqual(agenda.remainingMinutes, 2)
        XCTAssertEqual(agenda.outsideBudget, [long])
        XCTAssertEqual(agenda.needsEstimate, [unknown])
        let done = try await restored.setCompleted(true, id: first.id, in: .personal)
        XCTAssertEqual(done.agenda().selected, [long, short])
        XCTAssertTrue(done.goals.contains { $0.id == first.id && $0.completed })
        let reopened = try await restored.setCompleted(false, id: first.id, in: .personal)
        XCTAssertEqual(reopened.agenda().selected, [first, short])
        let removed = try await restored.delete(first.id, in: .personal)
        XCTAssertFalse(removed.goals.contains { $0.id == first.id })
        let other = try await restored.read(.init(journalID: UUID(), role: .init(uid: "1", server: "fixture")))
        XCTAssertTrue(other.goals.isEmpty)
    }
}
