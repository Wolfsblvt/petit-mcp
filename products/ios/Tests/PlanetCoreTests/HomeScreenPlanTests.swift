import Foundation
@testable import PlanetCore
import XCTest

final class HomeScreenPlanTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 3600)!
        return calendar
    }

    private func instant(_ text: String) throws -> Date { try XCTUnwrap(PlanetReading.instant(text)) }

    private func plan(minutes: Int?) async throws -> PlayGoals {
        let journal = PlayGoalJournal()
        for goal in [PlayGoal(title: "Pick the pears", priority: 3, minutes: 10),
                     PlayGoal(title: "Water the pear trees", priority: 5, minutes: 5),
                     PlayGoal(title: "Build the long pier", priority: 4, minutes: 90)] {
            _ = try await journal.save(goal, in: .personal)
        }
        _ = try await journal.setMinutes(minutes, in: .personal)
        return try await journal.read(.personal)
    }

    func testShowsTheSameFirstStepsAsTodayWithinTheUsualTime() async throws {
        let now = try instant("2026-12-27T13:05:00Z")
        let goals = try await plan(minutes: 20)
        let shown = goals.homeScreenPlan(named: "Quiet Landing", server: nil, at: now, calendar: calendar)
        XCTAssertEqual(shown.steps.map(\.title), goals.agenda(on: now, calendar: calendar).selected.map(\.title))
        XCTAssertEqual(shown.steps.map(\.title), ["Water the pear trees", "Pick the pears"])
        XCTAssertNil(shown.nextReset(after: now), "A server the player never chose has no countdown.")

        let first = try XCTUnwrap(goals.goals.first { $0.priority == 5 })
        let skipped = goals.homeScreenPlan(named: nil, server: nil, skipping: [first.id], at: now, calendar: calendar)
        XCTAssertEqual(skipped.steps.map(\.title), ["Pick the pears"])
    }

    func testDistinguishesAFinishedPlanFromGoalsThatNeedMoreTime() async throws {
        let now = try instant("2026-12-27T13:05:00Z")
        let short = try await plan(minutes: 2).homeScreenPlan(named: nil, server: nil, at: now, calendar: calendar)
        XCTAssertTrue(short.steps.isEmpty)
        XCTAssertTrue(short.hasOpenGoals)
        let done = PlayGoals().homeScreenPlan(named: nil, server: nil, at: now, calendar: calendar)
        XCTAssertTrue(done.steps.isEmpty)
        XCTAssertFalse(done.hasOpenGoals)
    }

    func testAnOldPlanStaysDatedWhileTheResetKeepsCounting() async throws {
        let saved = try instant("2026-12-25T13:05:00Z")
        let shown = try await plan(minutes: 20).homeScreenPlan(named: nil, server: .europe, at: saved, calendar: calendar)
        XCTAssertTrue(shown.isFromToday(at: saved, calendar: calendar))
        XCTAssertEqual(shown.nextReset(after: saved), try instant("2026-12-26T05:00:00Z"))

        let later = try instant("2026-12-27T13:05:00Z")
        XCTAssertFalse(shown.isFromToday(at: later, calendar: calendar))
        XCTAssertEqual(shown.nextReset(after: later), try instant("2026-12-28T05:00:00Z"))
        let reset = try instant("2026-12-28T05:00:00Z")
        XCTAssertEqual(shown.nextReset(after: reset), reset.addingTimeInterval(86_400), "At the reset, count to the next one.")
        XCTAssertEqual(shown.changes(after: later, calendar: calendar), [try instant("2026-12-27T23:00:00Z"), reset])
    }

    func testTheSharedCopyHoldsOnlyWhatTheWidgetShowsAndCanBeRemoved() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = HomeScreenPlanFile(directory: folder)
        XCTAssertNil(try file.read())
        let shown = try await plan(minutes: nil).homeScreenPlan(named: "Quiet Landing", server: .asia, at: .now, calendar: calendar)
        try file.write(shown)
        XCTAssertEqual(try file.read()?.steps, shown.steps)
        let saved = try Data(contentsOf: folder.appendingPathComponent("home-screen-plan.json"))
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["planetName", "steps", "hasOpenGoals", "savedAt", "reset"])
        try file.remove()
        try file.remove()
        XCTAssertNil(try file.read())
    }
}
