import Foundation
@testable import PlanetCore
import PlanetTools
import XCTest

final class CollectionNoteTests: XCTestCase {
    func testWantedSuggestionUsesPlayerNamesAndLeavesTheCardAlone() async throws {
        let role = PlanetReading.Role(uid: "1", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let card = PlanetReading(role: role, source: "Fixture", observedAt: .now, counters: [
            "omnidex.categories.dishes.collected": 4, "omnidex.categories.dishes.total": 5])
        let journal = PlayGoalJournal()
        let session = try await LocalPlanetSession.open(in: scope, readings: [card], goals: journal)
        let tools = try await session.catalogue()
        let original = try await session.answer("get_collection_progress")
        let empty = try await session.answer("list_collection_entries")
        XCTAssertTrue(empty.contains("No collection notes"))
        let dish = #"{"category":"dishes","state":"wanted","name":"Pear tart","note":"Use the oven"}"#
        let first = try await tools.perform("record_collection_entry", argumentsJSON: dish)
        let retry = try await tools.perform("record_collection_entry", argumentsJSON: dish)
        XCTAssertEqual(first, retry)
        _ = try await tools.perform("record_collection_entry", argumentsJSON:
            #"{"category":"creatures","state":"wanted","name":"Blue fin"}"#)
        let advice = try await session.answer("plan_play_session")
        XCTAssertTrue(advice.contains("Look for Pear tart"))
        XCTAssertTrue(advice.contains("Use the oven"))
        _ = try await tools.perform("record_collection_entry", argumentsJSON:
            #"{"category":"dishes","state":"discovered","name":" PEAR TART "}"#)
        let next = try await session.answer("plan_play_session")
        XCTAssertTrue(next.contains("Look for Blue fin"))
        XCTAssertFalse(next.contains("Pear tart"))
        let list = try await session.answer("list_collection_entries")
        XCTAssertTrue(list.contains("Pear tart · Dishes · discovered"))
        XCTAssertTrue(list.contains("Use the oven"))
        let after = try await session.answer("get_collection_progress")
        XCTAssertEqual(after, original)
        await session.close()

        let device = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal)
        let personal = try await device.catalogue()
        XCTAssertFalse(personal.contains("list_collection_entries"))
        XCTAssertFalse(personal.contains("record_collection_entry"))
        await device.close()
    }

    func testTransferRestoresNamedEntriesOnlyToTheSamePlanet() async throws {
        let journalID = UUID()
        let scope = PlayGoalScope(journalID: journalID, role: .init(uid: "4", server: "fixture"))
        let other = PlayGoalScope(journalID: journalID, role: .init(uid: "5", server: "fixture"))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let source = PlayGoalJournal(file: file)
        let wanted = try await source.recordCollection("Amber", category: .plants, state: .wanted,
                                                       note: "By the pond", replacing: nil, in: scope)
        let discovered = try await source.recordCollection("Amber", category: .clothing, state: .discovered,
                                                           replacing: nil, in: scope)
        let backup = try await PlayGoalJournal(file: file).exportPlan(in: scope)
        let journal = PlayGoalJournal()
        do {
            _ = try await journal.previewPlan(backup, in: other)
            XCTFail("Restored another planet’s entries")
        } catch PlayPlanFileError.wrongPlan {}
        let preview = try await journal.previewPlan(backup, in: scope)
        let restored = try await journal.restore(preview)
        XCTAssertEqual(restored.collectionNotes, [discovered, wanted])
        let updated = try await journal.recordCollection("Amber", category: .plants, state: .discovered,
                                                          replacing: wanted, in: scope)
        do {
            try await journal.removeCollectionNote(wanted, in: scope)
            XCTFail("Deleted a changed note from an old window")
        } catch PlayGoalJournal.InputError.invalidCollectionNote {}
        try await journal.removeCollectionNote(updated, in: scope)
        let remaining = try await journal.read(scope)
        XCTAssertEqual(remaining.collectionNotes, [discovered])
    }
}
