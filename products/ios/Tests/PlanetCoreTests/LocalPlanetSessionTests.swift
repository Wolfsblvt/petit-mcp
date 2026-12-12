import Foundation
import PlanetCore
import PlanetTools
import XCTest

final class LocalPlanetSessionTests: XCTestCase {
    func testDiscoverAndCallQuestionsForTheSelectedPlanet() async throws {
        let fixture = try XCTUnwrap(Bundle.module.url(forResource: "progress", withExtension: "json", subdirectory: "Fixtures"))
        let cards = try JSONDecoder().decode([PlanetReading].self, from: Data(contentsOf: fixture))
        let role = try XCTUnwrap(cards.first?.role)
        let session = try await LocalPlanetSession.open(for: role, readings: cards)
        let choices = try await session.questions()
        XCTAssertEqual(Set(choices.map(\.id)), ["plan_play_session", "next_collection_visit", "compare_planet_readings", "latest_planet_reading"])
        let latest = try await session.answer("latest_planet_reading")
        XCTAssertTrue(latest.contains("Synthetic Chronicle · 2026-01-03T10:30:00Z"))
        XCTAssertTrue(latest.contains("Profile · Level: 5"))
        XCTAssertTrue(latest.contains("Record Card · Residents: 0"))
        XCTAssertFalse(latest.contains("Plants · Total"))
        let answer = try await session.answer("next_collection_visit")
        XCTAssertTrue(answer.contains("7 of 8"))
        XCTAssertTrue(answer.contains("Synthetic Chronicle"))
        let change = try await session.answer("compare_planet_readings")
        XCTAssertTrue(change.contains("profile.active_days: 0 → 1"))
        await session.close()

        let other = try await LocalPlanetSession.open(for: .init(uid: "another", server: role.server), readings: cards)
        let noEvidence = try await other.answer("next_collection_visit")
        XCTAssertFalse(noEvidence.contains("7 of 8"))
        XCTAssertTrue(noEvidence.contains("no unfinished category"))
        let otherReading = try await other.answer("latest_planet_reading")
        XCTAssertEqual(otherReading, "There are no saved readings for this planet.")
        await other.close()
    }

    func testOneTimeBudgetUsesOnlyGoalsFromThisJournalAndPlanet() async throws {
        let journal = PlayGoalJournal()
        let role = PlanetReading.Role(uid: "1", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        try await journal.save(PlayGoal(title: "Water flowers", minutes: 5), in: scope)
        try await journal.save(PlayGoal(title: "Visit neighbors", priority: 5, minutes: 20), in: scope)
        try await journal.save(PlayGoal(title: "Another journal"), in: .init(journalID: UUID(), role: role))
        try await journal.setMinutes(30, in: scope)
        let session = try await LocalPlanetSession.open(for: role, readings: [], goals: journal, journalID: try XCTUnwrap(scope.journalID))
        let short = try await session.answer("plan_play_session", availableMinutes: 10)
        XCTAssertTrue(short.hasPrefix("1. Water flowers"))
        XCTAssertTrue(short.contains("5 min left"))
        XCTAssertTrue(short.contains("Outside this budget: Visit neighbors"))
        XCTAssertFalse(short.contains("Another journal"))
        let regular = try await session.answer("plan_play_session")
        XCTAssertTrue(regular.hasPrefix("1. Visit neighbors"))
        await session.close()
        try await journal.save(PlayGoal(title: "Check my shopping list", minutes: 2), in: .personal)
        let personal = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal)
        let choices = try await personal.questions()
        XCTAssertEqual(choices.map(\.id), ["plan_play_session"])
        let personalAnswer = try await personal.answer("plan_play_session", availableMinutes: 5)
        XCTAssertTrue(personalAnswer.contains("Check my shopping list"))
        XCTAssertFalse(personalAnswer.contains("Visit neighbors"))
        await personal.close()
    }
}
