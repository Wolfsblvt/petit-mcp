import Foundation
import XCTest
@testable import PlanetCore

final class PlanetProgressTests: XCTestCase {
    private func readings() throws -> [PlanetReading] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "progress", withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode([PlanetReading].self, from: Data(contentsOf: url))
    }

    func testReturningPlayerSeesOnlyChangesObservedAtBothEnds() throws {
        let cards = try readings()
        let progress = try PlanetProgress(earlier: cards[0], latest: cards[1])
        XCTAssertEqual(progress.changes.map(\.field), ["omnidex.categories.plants.collected", "omnidex.collected", "profile.active_days"])
        XCTAssertEqual(progress.changes.map(\.delta), [1, -1, 1])
        XCTAssertEqual(progress.onlyInEarlier, ["omnidex.categories.plants.total"])
        XCTAssertEqual(progress.onlyInLatest, ["record_card.residents"])
        XCTAssertTrue(progress.comparable.contains("profile.level"))
        XCTAssertEqual(progress.latest.source, "Synthetic Chronicle")
    }

    func testRejectsAnotherPlanetAndReversedTime() throws {
        let cards = try readings()
        let other = Data(#"{"role":{"uid":"1","server":"elsewhere"},"source":"fixture","observed_at":"2026-01-04T00:00:00Z","facts":{}}"#.utf8)
        let otherPlanet = try JSONDecoder().decode(PlanetReading.self, from: other)
        XCTAssertThrowsError(try PlanetProgress(earlier: cards[0], latest: otherPlanet)) {
            XCTAssertEqual($0 as? PlanetProgress.ComparisonError, .differentRole)
        }
        XCTAssertThrowsError(try PlanetProgress(earlier: cards[1], latest: cards[0])) {
            XCTAssertEqual($0 as? PlanetProgress.ComparisonError, .reversedInterval)
        }
    }

    func testFirstMoveUsesOneDatedCategoryReadingAndNeverBorrowsAnotherPlanetsCounts() throws {
        let cards = try readings()
        let role = cards[0].role
        let first = try XCTUnwrap(CollectionVisit.next(for: role, in: cards))
        XCTAssertEqual(first.category, "dishes")
        XCTAssertEqual(first.remaining, 1)
        XCTAssertEqual(first.observedAt, cards[1].observedAt)
        let later = cards[1].observedAt.addingTimeInterval(60)
        let profileOnly = PlanetReading(role: role, source: "Card", observedAt: later, counters: ["profile.level": 8])
        XCTAssertEqual(CollectionVisit.next(for: role, in: cards + [profileOnly])?.observedAt, first.observedAt)
        let partial = PlanetReading(role: role, source: "Chronicle", observedAt: later, counters: ["omnidex.categories.dishes.collected": 8])
        XCTAssertNil(CollectionVisit.next(for: role, in: cards + [partial]))
        XCTAssertNil(CollectionVisit.next(for: .init(uid: "1", server: "other"), in: cards))
    }
}
