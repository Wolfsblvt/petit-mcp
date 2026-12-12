import Foundation
import XCTest
@testable import PlanetCore

final class PlanetHistoryTests: XCTestCase {
    func testImportSupportsCollectorReadingsAndRejectsAnInvalidPacketAsAWhole() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = try PlanetHistory(accountID: UUID(), directory: directory)
        let fixture = try XCTUnwrap(Bundle.module.url(forResource: "progress", withExtension: "json", subdirectory: "Fixtures"))
        let observations = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fixture)) as? [[String: Any]])
        func packet(_ format: String, _ rows: [[String: Any]]) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["format": format, "observations": rows, "markets": [:]])
        }
        XCTAssertThrowsError(try history.importProgress(packet("petit-player-v1", observations)))
        XCTAssertThrowsError(try history.importProgress(packet("petit-readings-v4", observations + [[:]])))
        XCTAssertTrue(try history.roles().isEmpty)
        for version in 1...4 {
            try history.importProgress(packet("petit-readings-v\(version)", observations + observations))
        }
        let roles = try history.roles()
        XCTAssertEqual(roles.count, 1)
        XCTAssertEqual(try history.readings(for: XCTUnwrap(roles.first)).count, 2)
    }

    func testReopenedHistoryKeepsPartialReadingsAndSeparatesAccountsAndRegions() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let account = UUID()
        let role = PlanetReading.Role(uid: "1", server: "alpha")
        let otherRegion = PlanetReading.Role(uid: "1", server: "beta")
        let at = Date(timeIntervalSinceReferenceDate: 820_000_000)
        let first = PlanetReading(role: role, source: "Card", observedAt: at, counters: ["level": 1])
        let later = PlanetReading(role: role, source: "Card", observedAt: at.addingTimeInterval(10), counters: ["level": 3])
        do {
            let history = try PlanetHistory(accountID: account, directory: directory)
            try history.remember(later)
            try history.remember(first)
            try history.remember(first)
            try history.remember(PlanetReading(role: role, source: "Card", observedAt: at, counters: ["plants": 0]))
            try history.remember(PlanetReading(role: otherRegion, source: "Card", observedAt: at, counters: ["level": 17]))
        }
        let reopened = try PlanetHistory(accountID: account, directory: directory)
        XCTAssertEqual(try reopened.roles(), [role, otherRegion])
        let cards = try reopened.readings(for: role)
        XCTAssertEqual(cards.count, 2)
        XCTAssertEqual(cards[1].counters, ["level": 1, "plants": 0])
        let progress = try PlanetProgress(earlier: cards[1], latest: cards[0])
        XCTAssertEqual(progress.changes.map(\.delta), [2])
        XCTAssertEqual(progress.onlyInEarlier, ["plants"])
        XCTAssertEqual(try reopened.readings(for: role, limit: 1).first?.observedAt, later.observedAt)
        XCTAssertEqual(try reopened.readings(for: otherRegion).first?.counters, ["level": 17])
        let otherAccount = try PlanetHistory(accountID: UUID(), directory: directory)
        XCTAssertEqual(try otherAccount.roles(), [])
        XCTAssertTrue(try otherAccount.readings(for: role).isEmpty)
    }

    func testSubmillisecondReadingsAndDifferentSourcesRemainDistinct() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = try PlanetHistory(accountID: UUID(), directory: directory)
        func save(_ time: String, _ source: String) throws {
            let json = #"{"role":{"uid":"7","server":"a"},"source":"\#(source)","observed_at":"\#(time)","facts":{}}"#
            try history.remember(JSONDecoder().decode(PlanetReading.self, from: Data(json.utf8)))
        }
        try save("2026-01-03T10:00:00.123400Z", "Card")
        try save("2026-01-03T10:00:00.123401Z", "Card")
        try save("2026-01-03T11:00:00.123401+01:00", "Card")
        try save("2026-01-03T10:00:00.123401Z", "Chronicle")
        let results = try history.readings(for: .init(uid: "7", server: "a"))
        XCTAssertEqual(results.map(\.source), ["Card", "Chronicle", "Card"])
        XCTAssertGreaterThan(results[0].observedAt, results[2].observedAt)
    }

    func testReopenedRosterRetainsNamesAcrossPartialImportsAndAcceptsAnExplicitEmptyList() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let account = UUID()
        let role = PlanetReading.Role(uid: "7", server: "fixture")
        func reading(_ facts: String) throws -> PlanetReading {
            let json = #"{"role":{"uid":"7","server":"fixture"},"source":"Card","observed_at":"2026-01-03T10:00:00Z","facts":\#(facts)}"#
            return try JSONDecoder().decode(PlanetReading.self, from: Data(json.utf8))
        }
        do {
            let history = try PlanetHistory(accountID: account, directory: directory)
            try history.remember(reading(#"{"profile":{"level":2}}"#))
            try history.remember(reading(#"{"neighbors":{"entries":[{"npc_name":" Cove "},{"name":"COVE"},null,{"npc_name":" " ,"name":"Hill"}],"returned_count":"6"}}"#))
            try history.remember(reading(#"{"record_card":{"residents":0},"neighbors":{"returned_count":0}}"#))
        }
        let reopened = try PlanetHistory(accountID: account, directory: directory)
        let card = try XCTUnwrap(reopened.readings(for: role).first)
        XCTAssertEqual(card.roster?.names, ["Cove", "Hill"])
        XCTAssertEqual(card.roster?.unnamedCount, 3)
        XCTAssertEqual(card.counters, ["profile.level": 2, "record_card.residents": 0])
        try reopened.remember(reading(#"{"neighbors":{"entries":[]}}"#))
        XCTAssertEqual(try reopened.readings(for: role).first?.roster, .init(names: [], unnamedCount: 0))
    }
}
