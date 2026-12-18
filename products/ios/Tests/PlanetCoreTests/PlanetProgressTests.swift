import Foundation
import XCTest
@testable import PlanetCore

final class PlanetProgressTests: XCTestCase {
    private func readings() throws -> [PlanetReading] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "progress", withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode([PlanetReading].self, from: Data(contentsOf: url))
    }

    func testAlternateFocusOnlyWhenTheSameReadingSupportsTwoDifferentTrips() throws {
        let cards = try readings()
        let role = cards[0].role
        let card = try XCTUnwrap(OmnidexProgress(for: role, in: [cards[0]]))
        let explore = try XCTUnwrap(card.alternative(to: .nearestFinish))
        XCTAssertEqual(explore.focus, .leastComplete)
        XCTAssertEqual(explore.visit.category, "plants")
        XCTAssertEqual(card.alternative(to: explore.focus)?.visit.category, "dishes")
        // The newer Chronicle lacks a plants total. The older card cannot fill it in.
        let latest = try XCTUnwrap(OmnidexProgress(for: role, in: cards))
        XCTAssertNil(latest.alternative(to: .nearestFinish))
    }

    func testReturningPlayerSeesOnlyChangesObservedAtBothEnds() throws {
        let cards = try readings()
        let progress = try PlanetProgress(earlier: cards[0], latest: cards[1])
        XCTAssertEqual(progress.changes.map(\.field), ["omnidex.categories.plants.collected", "omnidex.collected", "profile.active_days"])
        XCTAssertEqual(progress.changes.map(\.delta), [1, -1, 1])
        XCTAssertEqual(progress.onlyInEarlier, ["omnidex.categories.plants.total"])
        XCTAssertEqual(progress.onlyInLatest, ["record_card.residents"])
        XCTAssertEqual(progress.recordCardProgressComparison, "Not reported → 16/25")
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

    func testUnfinishedComparisonNeedsTheSameSourceAndBothCountsAtDifferentTimes() throws {
        let role = PlanetReading.Role(uid: "1", server: "fixture")
        let start = Date(timeIntervalSince1970: 0)
        let counts = ["omnidex.categories.plants.collected": 3, "omnidex.categories.plants.total": 10,
                      "omnidex.categories.creatures.collected": 0, "omnidex.categories.creatures.total": 5,
                      "omnidex.categories.dishes.collected": 5, "omnidex.categories.dishes.total": 5,
                      "omnidex.categories.clothing.collected": 2, "omnidex.categories.clothing.total": 10,
                      "omnidex.categories.furniture.collected": 1, "omnidex.categories.furniture.total": 3]
        var old = counts
        old["omnidex.categories.clothing.total"] = 9
        old["omnidex.categories.furniture.collected"] = nil
        let first = PlanetReading(role: role, source: "Card", observedAt: start, counters: old)
        func matches(_ source: String, _ seconds: TimeInterval) throws -> [String] {
            let last = PlanetReading(role: role, source: source, observedAt: start.addingTimeInterval(seconds), counters: counts)
            return try PlanetProgress(earlier: first, latest: last).unchangedUnfinished.map(\.category)
        }
        XCTAssertEqual(try matches("Card", 1), ["creatures", "plants"])
        XCTAssertEqual(try matches("Card", 0), [])
        XCTAssertEqual(try matches("Chronicle", 1), [])
    }

    func testDuplicateCategoryRowsCannotInventACompletePairOfCounts() throws {
        let data = Data(#"""
        {"role":{"uid":"1","server":"fixture"},"source":"Card","observed_at":"2026-01-03T10:00:00Z",
         "facts":{"omnidex":{"categories":[{"type_id":2,"collected":3},{"type":"plants","total":10},
                                           {"type_id":3,"collected":2,"total":8}]}}}
        """#.utf8)
        let reading = try JSONDecoder().decode(PlanetReading.self, from: data)
        XCTAssertEqual(reading.counters, ["omnidex.categories.dishes.collected": 2, "omnidex.categories.dishes.total": 8])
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
