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
        XCTAssertEqual(Set(choices.map(\.id)), ["next_collection_visit", "compare_planet_readings", "latest_planet_reading"])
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
}
