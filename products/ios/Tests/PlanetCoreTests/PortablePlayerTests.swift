import Foundation
@testable import PlanetCore
import XCTest

final class PortablePlayerTests: XCTestCase {
    func testPythonNativePlayerRoundTrip() async throws {
        guard let path = ProcessInfo.processInfo.environment["PETIT_NATIVE_TRANSFER_DIR"] else {
            throw XCTSkip("Set PETIT_NATIVE_TRANSFER_DIR using tests/native_player_transfer.py prepare.")
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        let file = directory.appendingPathComponent("native-plan.json")
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "123", server: "fixture"))
        let other = PlayGoalScope(journalID: UUID(), role: .init(uid: "124", server: "fixture"))
        let journal = PlayGoalJournal(file: file)
        _ = try await journal.change(.save, title: "Native-only goal", in: scope)
        let initial = try await journal.read(scope)
        let version20 = try await journal.previewPortablePlayer(from: directory.appendingPathComponent("seed.json"), in: scope)
        XCTAssertEqual(version20.added.count, 5)
        let pythonURL = directory.appendingPathComponent("python.json")
        let pythonData = try Data(contentsOf: pythonURL)
        let header = try XCTUnwrap(JSONSerialization.jsonObject(with: pythonData) as? [String: Any])
        print("Synthetic Python header: format=\(header["format"] ?? "absent"), exported_at=\(header["exported_at"] ?? "absent")")
        let preview = try await journal.previewPortablePlayer(from: pythonURL, in: scope)
        XCTAssertEqual(preview.added.count, 5)
        XCTAssertTrue(preview.skipped.contains { $0.contains("goals") })
        XCTAssertTrue(preview.skipped.contains { $0.contains("another planet") })
        XCTAssertTrue(preview.skipped.contains { $0.contains("gift/note") })
        XCTAssertTrue(preview.skipped.contains { $0.contains("museum_donations") })
        let before = try await journal.read(scope)
        XCTAssertEqual(before, initial)
        _ = try await journal.restore(preview.plan)
        let prior = try await journal.previewPortablePlayer(from: directory.appendingPathComponent("prior.json"), in: scope)
        XCTAssertEqual(prior.added.count, 1)
        _ = try await journal.restore(prior.plan)

        let reopened = PlayGoalJournal(file: file)
        let saved = try await reopened.read(scope)
        XCTAssertEqual(saved.goals, initial.goals)
        XCTAssertEqual(saved.recipeBookEntries.count, 2)
        XCTAssertTrue(saved.recipeBookEntries.contains { $0.isFutureObservation })
        XCTAssertEqual(saved.collectionNotes.first?.portableEntryID, "recipe.20")
        XCTAssertEqual(saved.ingredientBag.count, 2)
        XCTAssertEqual(saved.visits.count, 1)
        let foreign = try await reopened.read(other)
        XCTAssertTrue(foreign.recipeBookEntries.isEmpty)
        let repeated = try await reopened.previewPortablePlayer(from: directory.appendingPathComponent("python.json"), in: scope)
        XCTAssertTrue(repeated.added.isEmpty)
        let nativeBackup = try await reopened.exportPlan(in: scope)
        let nativeRestore = try await PlayGoalJournal().previewPlan(nativeBackup, in: scope)
        XCTAssertEqual(nativeRestore.incoming, saved)
        let exported = try await reopened.exportPortablePlayer(in: scope)
        XCTAssertTrue(exported.omitted.contains { $0.contains("Goals") })
        try exported.data.write(to: directory.appendingPathComponent("native.json"), options: .withoutOverwriting)
    }

    func testPortableHeaderAcceptsPythonOffsetAndFractionalSeconds() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "123", server: "fixture"))
        let journal = PlayGoalJournal()
        let expected = try XCTUnwrap(PlanetReading.instant("2026-12-21T20:13:47.123456Z"))
        for timestamp in ["2026-12-21T20:13:47.123456+00:00", "2026-12-21T21:13:47.123456+01:00"] {
            let packet: [String: Any] = ["format": "petit-player-v1", "exported_at": timestamp,
                                        "goals": [], "observations": [], "markets": [:]]
            let preview = try await journal.previewPortablePlayer(JSONSerialization.data(withJSONObject: packet), in: scope)
            XCTAssertEqual(preview.plan.exportedAt.timeIntervalSince1970, expected.timeIntervalSince1970, accuracy: 0.000001)
        }
    }

    func testPortablePreviewLeavesCurrentConflictsAndNewerPlanIntact() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "123", server: "fixture"))
        let journal = PlayGoalJournal()
        let packet = Data(#"{"format":"petit-player-v20","exported_at":"2026-01-02T03:04:05Z","goals":[],"observations":[],"markets":{},"crop_watches":[],"ingredient_counts":[],"home_price_history":[],"collection_entries":[],"play_preferences":{},"home_stock_history":[],"neighbor_visits":[],"journal_pages":[],"saved_task_boards":[],"recipe_book_entries":[{"uid":"123","server":"fixture","recipe_id":"recipe.1","name":"Tart","mark":"learned","observed_at":"2026-01-02T03:04:05Z"}]}"#.utf8)
        let preview = try await journal.previewPortablePlayer(packet, in: scope)
        _ = try await journal.change(.save, title: "A new local goal", in: scope)
        do {
            _ = try await journal.restore(preview.plan)
            XCTFail("The plan changed since preview")
        } catch PlayPlanFileError.planChanged {}
        let entry = RecipeBookEntry(uid: "123", server: "fixture", recipeID: "recipe.1", name: "Tart", mark: .locked,
                                    observedAt: "2026-01-02T03:04:05Z")
        _ = try await journal.recordRecipeBook([entry], in: scope)
        let conflict = try await journal.previewPortablePlayer(packet, in: scope)
        XCTAssertTrue(conflict.added.isEmpty)
        XCTAssertEqual(conflict.skipped.count, 1)
        XCTAssertEqual(conflict.plan.incoming.recipeBookEntries, [entry])
    }
}
