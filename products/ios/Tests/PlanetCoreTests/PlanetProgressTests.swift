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
}
