import Foundation
import XCTest
@testable import PlanetCore

final class PlanetHistoryTests: XCTestCase {
    func testImportPreviewMatchesOnlyTheObservationThatCanBeOverwritten() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let history = try PlanetHistory(accountID: UUID(), directory: directory)
        let role = PlanetReading.Role(uid: "42", server: "garden")
        let time = Date(timeIntervalSinceReferenceDate: 700_000_000)
        let saved = PlanetReading(role: role, source: "Card", observedAt: time, counters: ["level": 1])
        let revised = PlanetReading(role: role, source: "Card", observedAt: time, counters: ["level": 2])
        try history.remember(saved)
        let matches = try history.matchingObservations([
            revised, revised,
            .init(role: role, source: "Chronicle", observedAt: time, counters: [:]),
            .init(role: role, source: "Card", observedAt: time.addingTimeInterval(1), counters: [:]),
            .init(role: .init(uid: "42", server: "hill"), source: "Card", observedAt: time, counters: [:])
        ])
        XCTAssertEqual(matches, [.init(role: role, source: "Card", observedAt: time)])
        XCTAssertEqual(try history.readings(for: role), [saved])
        try history.remember(revised)
        XCTAssertEqual(try history.readings(for: role), [revised])
    }

    func testEmptyListSupersedesOldCountsWhileAnOmittedListLeavesThemAvailable() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = try PlanetHistory(accountID: UUID(), directory: directory)
        func card(_ day: Int, _ omnidex: String) throws -> PlanetReading {
            let data = Data(#"""
            {"role":{"uid":"42","server":"garden"},"source":"Card","observed_at":"2026-03-0\#(day)T10:00:00Z",
             "facts":{"omnidex":\#(omnidex)}}
            """#.utf8)
            return try JSONDecoder().decode(PlanetReading.self, from: data)
        }
        let counts = #"{"categories":[{"type_id":3,"collected":7,"total":8}]}"#
        let old = try card(1, counts)
        let role = old.role
        let partial = try card(2, #"{"score":10,"categories":null}"#)
        try journal.remember([old, partial])
        let initial = try journal.readings(for: role)
        XCTAssertEqual(CollectionVisit.next(for: role, in: initial)?.category, "dishes")

        let empty = try card(2, #"{"categories":[]}"#)
        try journal.remember([empty, partial, try card(3, #"{"score":12}"#)])
        let reopened = try PlanetHistory(accountID: journal.accountID, directory: directory)
        let saved = try reopened.readings(for: role)
        let latest = try XCTUnwrap(OmnidexProgress(for: role, in: saved))
        XCTAssertEqual(latest.observedAt, empty.observedAt)
        XCTAssertTrue(latest.categories.isEmpty)
        XCTAssertNil(CollectionVisit.next(for: role, in: saved))
        XCTAssertEqual(saved.last, old)
        let imported = try PlanetHistory(accountID: UUID(), directory: directory)
        try imported.importProgress(PlanetReading.exportProgress(for: role, in: saved))
        XCTAssertEqual(try imported.readings(for: role), saved)

        // A corrected list at the same instant replaces the empty one, in either direction.
        try imported.remember(card(2, counts))
        let corrected = try imported.readings(for: role)
        XCTAssertEqual(CollectionVisit.next(for: role, in: corrected)?.observedAt, empty.observedAt)
        try imported.remember(empty)
        XCTAssertEqual(try imported.readings(for: role), saved)
    }

    func testRemoveReviewedReadingsKeepsOtherServersAndJournals() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = try PlanetHistory(accountID: UUID(), directory: directory)
        let files = try PlanetHistory(accountID: UUID(), directory: directory)
        let role = PlanetReading.Role(uid: "1", server: "garden")
        let other = PlanetReading.Role(uid: "1", server: "hill")
        let time = Date(timeIntervalSinceReferenceDate: 700_000_000)
        let reading = PlanetReading(role: role, source: "Card", observedAt: time, counters: ["level": 1])
        let elsewhere = PlanetReading(role: other, source: "Card", observedAt: time, counters: [:])
        try journal.remember([reading, elsewhere])
        try files.remember(reading)
        let reviewed = try journal.readings(for: role)
        try journal.remember(PlanetReading(role: role, source: "Card", observedAt: time, counters: [:],
                                           roster: .init(names: ["Rue"], unnamedCount: 0)))
        XCTAssertThrowsError(try journal.removeReadings(for: role, matching: reviewed))
        let updated = try journal.readings(for: role)
        XCTAssertNotNil(updated.first?.roster)
        try journal.removeReadings(for: role, matching: updated)
        let reopened = try PlanetHistory(accountID: journal.accountID, directory: directory)
        XCTAssertEqual(try reopened.roles(), [other])
        XCTAssertEqual(try reopened.readings(for: other), [elsewhere])
        XCTAssertEqual(try files.readings(for: role), reviewed)
    }

    func testTransferSavesBothFilesForJustOnePlanetAndPreservesEarlierCopies() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = PlayGoalJournal()
        let fixture = try XCTUnwrap(Bundle.module.url(forResource: "progress", withExtension: "json", subdirectory: "Fixtures"))
        let cards = try JSONDecoder().decode([PlanetReading].self, from: Data(contentsOf: fixture))
        let role = try XCTUnwrap(cards.first?.role)
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let date = Date(timeIntervalSince1970: 1_798_000_000)
        let other = PlanetReading(role: .init(uid: role.uid, server: "other"), source: "Other", observedAt: date, counters: [:])
        _ = try await journal.change(.save, title: "Visit orchard", in: scope)
        let pair = try await journal.saveTransfer(in: scope, readings: cards + [other], to: directory, at: date)
        let history = try PlanetHistory(accountID: UUID(), directory: directory)
        try history.importProgress(Data(contentsOf: pair.readings))
        XCTAssertEqual(try history.roles(), [role])
        let target = PlayGoalScope(journalID: UUID(), role: role)
        let preview = try await journal.previewPlan(from: pair.plan, in: target)
        XCTAssertEqual(preview.incoming.goals.map(\.title), ["Visit orchard"])
        XCTAssertTrue(preview.current.goals.isEmpty)
        _ = try await journal.change(.save, title: "Go fishing", in: scope)
        do {
            _ = try await journal.saveTransfer(in: scope, readings: cards, to: directory, at: date)
            XCTFail("A second export must not replace the first")
        } catch CocoaError.fileWriteFileExists { }
        let preserved = try await journal.previewPlan(from: pair.plan, in: target)
        XCTAssertEqual(preserved.incoming, preview.incoming)
        try FileManager.default.removeItem(at: pair.readings)
        do {
            _ = try await journal.saveTransfer(in: scope, readings: cards, to: directory, at: date)
            XCTFail("An existing plan must not be reported as part of a new pair")
        } catch PlayPlanFileError.readingsOnly(let saved) {
            XCTAssertEqual(saved, pair.readings.lastPathComponent)
            XCTAssertTrue(FileManager.default.fileExists(atPath: pair.readings.path))
        }
    }

    func testMovingOnePlanetsReadingsThroughFilesRestoresItsTimelineOnAnotherDevice() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = try PlanetHistory(accountID: UUID(), directory: directory)
        let fixture = try XCTUnwrap(Bundle.module.url(forResource: "progress", withExtension: "json", subdirectory: "Fixtures"))
        let fixtureCards = try JSONDecoder().decode([PlanetReading].self, from: Data(contentsOf: fixture))
        let first = try XCTUnwrap(fixtureCards.first)
        let role = first.role
        let elsewhere = PlanetReading.Role(uid: role.uid, server: "other")
        try original.remember(fixtureCards)
        let second = PlanetReading(role: role, source: first.source, observedAt: first.observedAt.addingTimeInterval(0.000001),
                                   counters: ["omnidex.categories.fruit.tree.collected": 0], roster: .init(names: [], unnamedCount: 0))
        try original.remember(second)
        let otherReading = PlanetReading(role: elsewhere, source: "Different planet", observedAt: first.observedAt, counters: [:])
        let cards = try original.readings(for: role)
        let url = directory.appendingPathComponent("readings.json")
        try PlanetReading.exportProgress(for: role, in: cards + [otherReading]).write(to: url)
        XCTAssertThrowsError(try PlanetReading.exportProgress(for: elsewhere, in: cards))

        let newAccount = UUID()
        let destination = try PlanetHistory(accountID: newAccount, directory: directory)
        let data = try Data(contentsOf: url)
        try destination.importProgress(data)
        try destination.importProgress(data)
        let reopened = try PlanetHistory(accountID: newAccount, directory: directory)
        XCTAssertEqual(try reopened.roles(), [role])
        let moved = try reopened.readings(for: role)
        XCTAssertEqual(moved.map(\.observedAt), cards.map(\.observedAt))
        XCTAssertEqual(moved.map(\.source), cards.map(\.source))
        XCTAssertEqual(moved.map(\.counters), cards.map(\.counters))
        XCTAssertEqual(moved.map(\.roster), cards.map(\.roster))
    }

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
        let original = PlanetReading.Role(uid: "1", server: "fixture")
        for version in 1...4 {
            let imported = try history.importProgress(packet("petit-readings-v\(version)", observations + observations))
            XCTAssertEqual(imported, [original])
        }
        let roles = try history.roles()
        XCTAssertEqual(roles.count, 1)
        XCTAssertEqual(try history.readings(for: XCTUnwrap(roles.first)).count, observations.count)

        var another = try XCTUnwrap(observations.first)
        another["role"] = ["uid": "1", "server": "other"]
        let other = PlanetReading.Role(uid: "1", server: "other")
        let both = try history.importProgress(packet("petit-readings-v4", observations + [another]))
        XCTAssertEqual(both, [original, other])
        let repeated = try history.importProgress(packet("petit-readings-v4", [another]))
        XCTAssertEqual(repeated, [other])
        XCTAssertEqual(Set(try history.roles()), both)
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

    func testNamesFollowTheDatedProfileAcrossRenamesAndPersonalExports() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let role = PlanetReading.Role(uid: "7", server: "fixture")
        func reading(_ hour: Int, _ profile: String) throws -> PlanetReading {
            let json = #"""
            {"role":{"uid":"7","server":"fixture"},"source":"Card","observed_at":"2026-01-03T\#(hour):00:00Z",
             "facts":{"profile":\#(profile)}}
            """#
            return try JSONDecoder().decode(PlanetReading.self, from: Data(json.utf8))
        }
        let source = try PlanetHistory(accountID: UUID(), directory: directory)
        try source.remember([
            reading(10, #"{"planet":" Pebble ","level":4}"#),
            reading(10, #"{"galaxy":"Little Dipper"}"#),
            reading(11, #"{"planet":"Mooncake","galaxy":42}"#),
            reading(12, #"{"planet":" \n ","galaxy":"bad\nlabel","level":5}"#)
        ])
        let saved = try source.readings(for: role)
        XCTAssertEqual(saved.map(\.planetName), [nil, "Mooncake", "Pebble"])
        XCTAssertEqual(saved.map(\.galaxyName), [nil, nil, "Little Dipper"])
        XCTAssertEqual(saved.first?.counters["profile.level"], 5)
        XCTAssertTrue(PlanetReading.Section.profile.isPresent(in: saved[1]))
        XCTAssertFalse(PlanetReading.Section.profile.isPresent(in: saved[1].withoutProfileNames))
        let destination = try PlanetHistory(accountID: UUID(), directory: directory)
        try destination.importProgress(PlanetReading.exportProgress(for: role, in: saved))
        XCTAssertEqual(try destination.readings(for: role), saved)
    }

    func testActivityExtendsOnlyTheSameObservationAndTravelsWithTheReading() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let account = UUID()
        let role = PlanetReading.Role(uid: "7", server: "fixture")
        func reading(_ time: String, _ activity: String) throws -> PlanetReading {
            let json = #"""
            {"role":{"uid":"7","server":"fixture"},"source":"Card","observed_at":"\#(time)",
             "facts":{"profile":{"level":2,"activity":\#(activity)}}}
            """#
            return try JSONDecoder().decode(PlanetReading.self, from: Data(json.utf8))
        }
        let stamp = "2026-01-03T10:00:00Z"
        let earlier = try reading(stamp, #"{"registered_at":"2025-01-01T04:00:00+02:00","online_at_observation":true}"#)
        let partial = try reading(stamp, #"{"last_login_at":"2026-01-03T09:00:00.123456Z","online_at_observation":false}"#)
        let newer = try reading("2026-01-03T11:00:00Z", #"{"registered_at":0,"last_login_at":"unknown","online_at_observation":"false"}"#)
        let original = try PlanetHistory(accountID: account, directory: directory)
        try original.remember([earlier, partial, newer])
        let saved = try PlanetHistory(accountID: account, directory: directory).readings(for: role)
        XCTAssertEqual(saved.count, 2)
        XCTAssertTrue(try XCTUnwrap(saved.first).activity.isEmpty)
        let merged = try XCTUnwrap(saved.last)
        XCTAssertEqual(merged.counters, ["profile.level": 2])
        XCTAssertEqual(merged.activity.registeredAt, PlanetReading.instant("2025-01-01T02:00:00Z"))
        XCTAssertEqual(merged.activity.lastLoginAt, PlanetReading.instant("2026-01-03T09:00:00.123456Z"))
        XCTAssertEqual(merged.activity.onlineAtObservation, false)
        let destination = try PlanetHistory(accountID: UUID(), directory: directory)
        try destination.importProgress(PlanetReading.exportProgress(for: role, in: saved))
        XCTAssertEqual(try destination.readings(for: role), saved)
    }

    func testRecordCardProgressRetainsItsOwnReadingAndSurvivesExport() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let account = UUID()
        let role = PlanetReading.Role(uid: "7", server: "fixture")
        func reading(_ hour: Int, _ facts: String) throws -> PlanetReading {
            let json = #"{"role":{"uid":"7","server":"fixture"},"source":"Chronicle","observed_at":"2026-01-03T\#(hour):00:00Z","facts":\#(facts)}"#
            return try JSONDecoder().decode(PlanetReading.self, from: Data(json.utf8))
        }
        let reported = try reading(10, #"{"record_card":{"omnidex_progress":"16/25"}}"#)
        XCTAssertTrue(PlanetReading.Section.record.isPresent(in: reported))
        XCTAssertTrue(reported.counters.isEmpty)
        let history = try PlanetHistory(accountID: account, directory: directory)
        try history.remember([reported, reading(10, #"{"profile":{"level":2}}"#),
                              reading(11, #"{"profile":{"level":3}}"#)])
        let saved = try PlanetHistory(accountID: account, directory: directory).readings(for: role)
        XCTAssertEqual(saved.map(\.recordCardOmnidexProgress), [nil, "16/25"])
        let destination = try PlanetHistory(accountID: UUID(), directory: directory)
        try destination.importProgress(PlanetReading.exportProgress(for: role, in: saved))
        XCTAssertEqual(try destination.readings(for: role), saved)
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
            try history.remember(reading(#"{"neighbors":{"entries":[{"npc_name":" Cove ","favor_level":3},{"name":"COVE","favor_level":4},null,{"npc_name":" " ,"name":"Hill","favor_level":0}],"returned_count":"6"}}"#))
            try history.remember(reading(#"{"record_card":{"residents":0},"neighbors":{"returned_count":0}}"#))
        }
        let reopened = try PlanetHistory(accountID: account, directory: directory)
        let card = try XCTUnwrap(reopened.readings(for: role).first)
        XCTAssertEqual(card.roster?.names, ["Cove", "Hill"])
        XCTAssertNil(card.roster?.favorLevel(for: "Cove"))
        XCTAssertEqual(card.roster?.favorLevel(for: "HILL"), 0)
        let destination = try PlanetHistory(accountID: UUID(), directory: directory)
        try destination.importProgress(PlanetReading.exportProgress(for: role, in: [card]))
        XCTAssertEqual(try destination.readings(for: role).first?.roster, card.roster)
        XCTAssertEqual(card.roster?.unnamedCount, 3)
        XCTAssertEqual(card.counters, ["profile.level": 2, "record_card.residents": 0])
        try reopened.remember(reading(#"{"neighbors":{"entries":[]}}"#))
        XCTAssertEqual(try reopened.readings(for: role).first?.roster, .init(names: [], unnamedCount: 0))
    }
}
