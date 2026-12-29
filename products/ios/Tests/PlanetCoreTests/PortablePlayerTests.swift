import Foundation
@testable import PlanetCore
import XCTest

final class PortablePlayerTests: XCTestCase {
    func testPythonNativeGoalPagesRoundTrip() async throws {
        guard let path = ProcessInfo.processInfo.environment["PETIT_NATIVE_TRANSFER_DIR"] else {
            throw XCTSkip("Set PETIT_NATIVE_TRANSFER_DIR using tests/native_player_transfer.py prepare.")
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        let data = try Data(contentsOf: directory.appendingPathComponent("python-v31.json"))
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "123", server: "fixture"))
        let book = MemoryBook(directory: directory.appendingPathComponent("pages", isDirectory: true))
        let journal = PlayGoalJournal(file: directory.appendingPathComponent("goals-v31.json"))
        let preview = try await journal.previewPortablePlayer(data, in: scope, memories: book)
        let before = try await book.pages(in: scope)
        XCTAssertTrue(before.isEmpty)
        let restored = try await journal.restore(preview.plan)
        let goal = try XCTUnwrap(restored.goals.first { $0.portableID == "pond" })
        XCTAssertEqual(goal.journalPageID, UUID(uuidString: "00000000-0000-4000-8000-000000000023"))
        XCTAssertEqual(goal.supportingJournalPageIDs, [try XCTUnwrap(UUID(uuidString: "00000000-0000-4000-8000-000000000031"))])
        let pages = try await book.pages(in: scope)
        XCTAssertEqual(pages.count, 2)
        let later = try XCTUnwrap(pages.first { $0.id == goal.supportingJournalPageIDs.first })
        XCTAssertEqual(later.correction, "By the pond")
        XCTAssertEqual(later.pictures.count, 2)
        let retry = try await journal.previewPortablePlayer(data, in: scope, memories: book)
        XCTAssertTrue(retry.added.isEmpty)
        let export = try await journal.exportPortablePlayer(in: scope, memories: book)
        try export.data.write(to: directory.appendingPathComponent("native-v31.json"), options: .withoutOverwriting)

        let privatePage = try await book.save(id: UUID(), in: scope, title: "Hidden", playerText: "Private", allowsRecall: false)
        var changed = goal
        changed.addSupportingJournalPage(privatePage.id)
        _ = try await journal.save(changed, in: scope)
        let filtered = try await journal.exportPortablePlayer(in: scope, memories: book)
        XCTAssertFalse(String(decoding: filtered.data, as: UTF8.self).contains("Hidden"))
        XCTAssertFalse(String(decoding: filtered.data, as: UTF8.self).contains(privatePage.id.uuidString.lowercased()))

        // A page the player moved stays in its new book, and a goal that names it still arrives.
        let other = PlayGoalScope(journalID: UUID(), role: .init(uid: "124", server: "fixture"))
        try await book.move(later, from: scope, to: other)
        let fresh = PlayGoalJournal(file: directory.appendingPathComponent("goals-v31-moved.json"))
        let moved = try await fresh.previewPortablePlayer(data, in: scope, memories: book)
        XCTAssertTrue(moved.skipped.contains { $0.contains(later.title) && $0.contains("another book") }, "\(moved.skipped)")
        let replanned = try await fresh.restore(moved.plan)
        XCTAssertTrue(replanned.goals.contains { $0.portableID == "pond" })
        let away = try await book.pages(in: scope)
        XCTAssertFalse(away.contains { $0.id == later.id })
        let followed = try await book.linkedPage(later.id, from: scope)
        XCTAssertEqual(followed?.scope, other)

        // Moved back, it is an ordinary page of this book again.
        try await book.move(later, from: other, to: scope)
        let settled = try await fresh.previewPortablePlayer(data, in: scope, memories: book)
        XCTAssertTrue(settled.added.isEmpty, "\(settled.added)")
        XCTAssertFalse(settled.skipped.contains { $0.contains(later.title) }, "\(settled.skipped)")
    }

    func testPythonNativeGoalRoundTrip() async throws {
        guard let path = ProcessInfo.processInfo.environment["PETIT_NATIVE_TRANSFER_DIR"] else {
            throw XCTSkip("Set PETIT_NATIVE_TRANSFER_DIR using tests/native_player_transfer.py prepare.")
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        let file = directory.appendingPathComponent("native-goals.json")
        let source = try Data(contentsOf: directory.appendingPathComponent("python-v29.json"))
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "123", server: "fixture"))
        let journal = PlayGoalJournal(file: file)
        let preview = try await journal.previewPortablePlayer(source, in: scope)
        XCTAssertTrue(preview.skipped.contains { $0.contains("Unscoped desktop goal") })
        let restored = try await journal.restore(preview.plan)
        XCTAssertEqual(restored.goals.filter { $0.portableID != nil }.count, 3)
        let seat = try XCTUnwrap(restored.goals.first { $0.portableID == "river-seat" })
        XCTAssertTrue(seat.completed)
        XCTAssertEqual(seat.portableFinishedAt, "2026-01-02T03:04:05.123456+00:00")
        XCTAssertEqual(seat.decoratingLook?.have, ["furniture.1"])
        let reopened = PlayGoalJournal(file: file)
        let retry = try await reopened.previewPortablePlayer(source, in: scope)
        XCTAssertTrue(retry.added.isEmpty)
        XCTAssertFalse(retry.skipped.contains { $0.contains("Move the seat") })
        let export = try await reopened.exportPortablePlayer(in: scope)
        try export.data.write(to: directory.appendingPathComponent("native-v29.json"), options: .withoutOverwriting)

        _ = try await reopened.setCompleted(false, id: seat.id, in: scope)
        let conflict = try await reopened.previewPortablePlayer(source, in: scope)
        let local = try XCTUnwrap(conflict.plan.incoming.goals.first { $0.id == seat.id })
        XCTAssertFalse(local.completed)
        XCTAssertNil(local.portableFinishedAt)
        XCTAssertEqual(local.decoratingLook, seat.decoratingLook)
        XCTAssertTrue(conflict.skipped.contains { $0.contains("Move the seat") && $0.contains("different version") })

        // Finished again on the phone, it carries the new date instead of the imported one.
        _ = try await reopened.setCompleted(true, id: seat.id, in: scope)
        let again = try await reopened.exportPortablePlayer(in: scope)
        let packet = try XCTUnwrap(JSONSerialization.jsonObject(with: again.data) as? [String: Any])
        let rows = try XCTUnwrap(packet["goals"] as? [[String: Any]])
        let stamp = try XCTUnwrap(rows.first { $0["id"] as? String == "river-seat" }?["finished_at"] as? String)
        XCTAssertGreaterThan(try XCTUnwrap(PlanetReading.instant(stamp)), Date.now.addingTimeInterval(-300))
    }

    func testPythonNativeCrownBedRoundTrip() async throws {
        guard let path = ProcessInfo.processInfo.environment["PETIT_NATIVE_TRANSFER_DIR"] else {
            throw XCTSkip("Set PETIT_NATIVE_TRANSFER_DIR using tests/native_player_transfer.py prepare.")
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        let source = directory.appendingPathComponent("python-v27.json")
        let original = try Data(contentsOf: source)
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "123", server: "fixture"))
        let journal = PlayGoalJournal()
        let preview = try await journal.previewPortablePlayer(original, in: scope)
        let plan = try await journal.restore(preview.plan)
        XCTAssertEqual(plan.cropFields.count, 2)
        let captured = try XCTUnwrap(plan.cropFields.first(where: { $0.name == "Lower orchard" }))
        XCTAssertEqual(captured.id.uuidString, "00000000-0000-4000-8000-000000000029")
        XCTAssertEqual(captured.field.source, .screenshot)
        XCTAssertEqual(captured.field.observedAt, "2026-03-08T06:00:05.123456789-04:00")
        XCTAssertEqual(captured.field.seedsOnHand, 0)
        XCTAssertEqual(captured.field.tiles.last?.state, .unknown)
        XCTAssertEqual(captured.field.dugUpPlants?.strange, 1)
        XCTAssertEqual(captured.field.harvestedProduce?.plump, 2)
        XCTAssertNil(plan.cropFields.first(where: { $0.name == "River path" })?.field.observedAt)
        let retry = try await journal.previewPortablePlayer(original, in: scope)
        XCTAssertTrue(retry.added.isEmpty)
        let exported = try await journal.exportPortablePlayer(in: scope)
        try exported.data.write(to: directory.appendingPathComponent("native-v27.json"), options: .withoutOverwriting)
        XCTAssertEqual(try Data(contentsOf: source), original)

        let correction = CropFieldReport.Saved(id: captured.id, name: "Lower path", crop: captured.crop,
                                               target: captured.target, field: captured.field)
        try await journal.saveCropField(correction, replacing: captured, in: scope)
        let conflict = try await journal.previewPortablePlayer(original, in: scope)
        XCTAssertTrue(conflict.plan.incoming.cropFields.contains(correction))
        XCTAssertTrue(conflict.skipped.contains { $0.contains("Lower orchard") && $0.contains("different report") })
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
        old["format"] = "petit-player-v26"
        do {
            _ = try await journal.previewPortablePlayer(JSONSerialization.data(withJSONObject: old), in: scope)
            XCTFail("Version 26 cannot carry Crown bed reports.")
        } catch PortablePlayerError.invalidFile {}
    }

    func testPlayerReportedGalaxyTravelsWithOnlyItsPlanet() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "123", server: "os_euro"))
        let source = PlayGoalJournal()
        try await source.recordMoveIn(nil, galaxy: MoveInGalaxy(name: "Hexia"), in: scope)
        let file = try await source.exportPortablePlayer(in: scope)
        let target = PlayGoalJournal()
        let preview = try await target.previewPortablePlayer(file.data, in: scope)
        XCTAssertEqual(preview.plan.incoming.moveInGalaxy?.name, "Hexia")
        let other = PlayGoalScope(journalID: UUID(), role: .init(uid: "124", server: "os_euro"))
        let unrelated = try await target.previewPortablePlayer(file.data, in: other)
        XCTAssertNil(unrelated.plan.incoming.moveInGalaxy)
    }

    func testPlanetsNamedInAConversationStayInTheSourceFile() async throws {
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "123", server: "os_euro"))
        func packet(_ version: Int) -> Data {
            Data(#"""
            {"format":"petit-player-v\#(version)","exported_at":"2026-12-26T15:00:00Z","goals":[],"observations":[],"markets":{},
             "crop_watches":[],"ingredient_counts":[{"uid":"123","server":"os_euro","item_id":"forage.10","quantity":4,
             "observed_at":"2026-12-26T14:00:00Z"}],"home_price_history":[],"collection_entries":[],"play_preferences":{},
             "home_stock_history":[],"neighbor_visits":[],"journal_pages":[],"saved_task_boards":[],"recipe_book_entries":[],
             "museum_donations":[],"journal_taken_back":[],"cooking_reports":[],"neighbor_gift_days":[],"neighbor_reports":[],
             "crop_field_reports":[],"told_planets":[{"uid":"123","server":"os_euro","name":"Quiet Landing",
             "told_at":"2026-12-26T13:00:00Z"}]}
            """#.utf8)
        }
        let preview = try await journal.previewPortablePlayer(packet(28), in: scope)
        XCTAssertFalse(preview.added.isEmpty)
        XCTAssertTrue(preview.skipped.contains { $0.contains("1 planet named in a conversation stays in the source file") })
        do {
            _ = try await journal.previewPortablePlayer(packet(27), in: scope)
            XCTFail("Version 27 cannot carry named planets.")
        } catch PortablePlayerError.invalidFile {}
        var backup = try XCTUnwrap(JSONSerialization.jsonObject(with: packet(29)) as? [String: Any])
        let goal: [String: Any] = ["id": "garden", "title": "Garden", "priority": 3, "minutes": NSNull(),
                                   "done": true, "finished_at": "2026-12-24T11:15:00Z",
                                   "look": ["pieces": ["furniture.1"]], "crafts": ["bench": 1]]
        backup["goals"] = [goal]
        let newer = try await journal.previewPortablePlayer(JSONSerialization.data(withJSONObject: backup), in: scope)
        XCTAssertTrue(newer.skipped.contains { $0.contains("Planet names") })
        XCTAssertTrue(newer.skipped.contains { $0.contains("Garden") && $0.contains("crafts") })
        XCTAssertEqual(newer.plan.incoming.goals.first?.decoratingLook?.pieces, ["furniture.1"])
        for version in [28, 32] {
            backup["format"] = "petit-player-v\(version)"
            do {
                _ = try await journal.previewPortablePlayer(JSONSerialization.data(withJSONObject: backup), in: scope)
                XCTFail("Version \(version) cannot carry this goal.")
            } catch PortablePlayerError.invalidFile {}
        }
        backup["format"] = "petit-player-v29"
        for (key, value) in [("done", false as Any), ("finished_at", "yesterday" as Any),
                             ("look", ["pieces": []] as Any)] {
            var damaged = goal
            damaged[key] = value
            backup["goals"] = [damaged]
            do {
                _ = try await journal.previewPortablePlayer(JSONSerialization.data(withJSONObject: backup), in: scope)
                XCTFail("Invalid \(key) should refuse the file.")
            } catch PortablePlayerError.invalidFile {}
        }
    }

    func testPythonNativeSnowfallRoundTrip() async throws {
        guard let path = ProcessInfo.processInfo.environment["PETIT_NATIVE_TRANSFER_DIR"] else {
            throw XCTSkip("Set PETIT_NATIVE_TRANSFER_DIR using tests/native_player_transfer.py prepare.")
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        let source = directory.appendingPathComponent("python-v26.json")
        let original = try Data(contentsOf: source)
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "123", server: "fixture"))
        let journal = PlayGoalJournal()
        let preview = try await journal.previewPortablePlayer(from: source, in: scope)
        let plan = try await journal.restore(preview.plan)
        XCTAssertEqual(plan.snowfallReports.count, 2)
        let dated = try XCTUnwrap(plan.snowfallReports.first { $0.neighbor == "Heyu" })
        XCTAssertEqual(dated.id.uuidString, "00000000-0000-4000-8000-000000000027")
        XCTAssertEqual(dated.source, .screenshot)
        XCTAssertEqual(dated.observedAt, "2026-12-11T09:00:00.123456789+08:00")
        XCTAssertEqual(dated.completedStage, 0)
        XCTAssertEqual(dated.hasTravelPass, false)
        let undated = try XCTUnwrap(plan.snowfallReports.first { $0.neighbor == "Rebella" })
        XCTAssertNil(undated.observedAt)
        XCTAssertEqual(undated.bondLevel, 0)
        let retry = try await journal.previewPortablePlayer(from: source, in: scope)
        XCTAssertTrue(retry.added.isEmpty)
        let exported = try await journal.exportPortablePlayer(in: scope)
        try exported.data.write(to: directory.appendingPathComponent("native-v26.json"), options: .withoutOverwriting)
        XCTAssertEqual(try Data(contentsOf: source), original)

        let corrected = SnowfallReport(id: dated.id, neighbor: dated.neighbor, source: dated.source,
                                       observedAt: dated.observedAt, completedStage: 1)
        try await journal.saveSnowfall(corrected, replacing: dated, in: scope)
        let conflict = try await journal.previewPortablePlayer(from: source, in: scope)
        XCTAssertTrue(conflict.skipped.contains { $0.contains("Snowfall") && $0.contains("different report") })
        XCTAssertTrue(conflict.plan.incoming.snowfallReports.contains(corrected))

        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: original) as? [String: Any])
        old["format"] = "petit-player-v25"
        do {
            _ = try await journal.previewPortablePlayer(JSONSerialization.data(withJSONObject: old), in: scope)
            XCTFail("Version 25 cannot carry a Snowfall report.")
        } catch PortablePlayerError.invalidFile {}
    }

    func testPythonNativeNeighborReportRoundTrip() async throws {
        guard let path = ProcessInfo.processInfo.environment["PETIT_NATIVE_TRANSFER_DIR"] else {
            throw XCTSkip("Set PETIT_NATIVE_TRANSFER_DIR using tests/native_player_transfer.py prepare.")
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        let source = directory.appendingPathComponent("python-v25.json")
        let original = try Data(contentsOf: source)
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "123", server: "fixture"))
        let journal = PlayGoalJournal()
        let preview = try await journal.previewPortablePlayer(from: source, in: scope)
        let plan = try await journal.restore(preview.plan)
        let chat = try XCTUnwrap(plan.neighborChats.first)
        XCTAssertEqual(plan.neighborChats.count, 1)
        XCTAssertEqual(chat.id.uuidString, "00000000-0000-4000-8000-000000000025")
        XCTAssertEqual(chat.timing, .day(date: "2026-03-08", timeZone: "America/New_York"))
        XCTAssertEqual(chat.source, .screenshot)
        let goal = try XCTUnwrap(plan.goals.first)
        XCTAssertEqual(plan.goals.count, 1)
        XCTAssertEqual(goal.id.uuidString, "00000000-0000-4000-8000-000000000026")
        XCTAssertEqual(goal.neighborRequest?.objective, "Bring one brass bell")
        let local = try await journal.change(.finish, title: goal.title, id: goal.id, in: scope)
        XCTAssertTrue(local.completed)
        let retried = try await journal.previewPortablePlayer(from: source, in: scope)
        XCTAssertTrue(retried.added.isEmpty)
        XCTAssertTrue(try XCTUnwrap(retried.plan.incoming.goals.first).completed)
        XCTAssertEqual(retried.plan.incoming.goals.first?.neighborRequest?.status, .open)
        let exported = try await journal.exportPortablePlayer(in: scope)
        try exported.data.write(to: directory.appendingPathComponent("native-v25.json"), options: .withoutOverwriting)
        XCTAssertEqual(try Data(contentsOf: source), original)
    }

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
        XCTAssertEqual(version20.added.count, 7)
        let version21 = try await journal.previewPortablePlayer(from: directory.appendingPathComponent("python-v21.json"), in: scope)
        XCTAssertEqual(version21.added.count, 8)
        let pythonURL = directory.appendingPathComponent("python.json")
        let pythonData = try Data(contentsOf: pythonURL)
        let header = try XCTUnwrap(JSONSerialization.jsonObject(with: pythonData) as? [String: Any])
        print("Synthetic Python header: format=\(header["format"] ?? "absent"), exported_at=\(header["exported_at"] ?? "absent")")
        let preview = try await journal.previewPortablePlayer(from: pythonURL, in: scope)
        XCTAssertEqual(preview.added.count, 8)
        XCTAssertTrue(preview.skipped.contains { $0.contains("goals") })
        XCTAssertTrue(preview.skipped.contains { $0.contains("another planet") })
        XCTAssertEqual(Set(preview.plan.incoming.giftReports.map(\.gift)), ["Pear", "material.99"])
        XCTAssertEqual(preview.plan.incoming.museumDonations.first?.id, "critter.1")
        for scopeName in ["fixture/123", "fixture/124", "personal"] {
            XCTAssertTrue(preview.skipped.contains {
                $0.contains("Journal take-back · " + scopeName) && $0.contains("00000000-0000-4000-8000-000000000022")
            })
        }
        XCTAssertTrue(preview.skipped.contains { $0.contains("Journal archive · 1 page stays") })
        XCTAssertTrue(preview.skipped.contains { $0.contains("Keep the original journal archive") })
        XCTAssertEqual(preview.plan.incoming, version21.plan.incoming)
        var missingTakeBack = header
        missingTakeBack.removeValue(forKey: "journal_taken_back")
        do {
            _ = try await journal.previewPortablePlayer(JSONSerialization.data(withJSONObject: missingTakeBack), in: scope)
            XCTFail("A v22 backup requires its take-back array.")
        } catch PortablePlayerError.invalidFile {}
        XCTAssertTrue(preview.skipped.contains { $0.contains("material.99") && $0.contains("recount") })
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
        XCTAssertEqual(saved.museumDonations.count, 1)
        XCTAssertTrue(saved.recipeBookEntries.contains { $0.isFutureObservation })
        XCTAssertEqual(saved.collectionNotes.first?.portableEntryID, "recipe.20")
        XCTAssertEqual(saved.ingredientBag.count, 2)
        XCTAssertEqual(saved.visits.count, 1)
        XCTAssertEqual(saved.giftReports.count, 2)
        let foreign = try await reopened.read(other)
        XCTAssertTrue(foreign.recipeBookEntries.isEmpty)
        XCTAssertTrue(foreign.museumDonations.isEmpty)
        let repeated = try await reopened.previewPortablePlayer(from: directory.appendingPathComponent("python.json"), in: scope)
        XCTAssertTrue(repeated.added.isEmpty)
        let nativeBackup = try await reopened.exportPlan(in: scope)
        let nativeRestore = try await PlayGoalJournal().previewPlan(nativeBackup, in: scope)
        XCTAssertEqual(nativeRestore.incoming, saved)
        let captured = try XCTUnwrap(PlanetReading.instant("2026-01-02T03:04:05.123456Z"))
        let dishes = DishGuide.sample
        _ = try await reopened.confirmLearnedDishes(dishes.recipeBookMatches(["Sample Garden Loaf", "Sample Wheat Crackers"]),
                                                   capturedAt: captured, in: scope)
        _ = try await reopened.recordRecipeBook([.init(uid: "123", server: "fixture", recipeID: "recipe.900001",
            name: "Sample Garden Loaf", mark: .locked, observedAt: "2026-01-02T03:04:05.123456Z")], in: scope)
        _ = try await reopened.recordCollection("Unknown Native Dish", category: .dishes, state: .discovered, replacing: nil, in: scope)
        let recipe = try JSONDecoder().decode(RecipeGuide.Recipe.self, from: Data(#"{"id":"recipe.50","slug":"bench","name":{"eng":"Sample Bench"},"materials":[{"qty":1,"item":{"id":"material.55","name":{"eng":"Wood"}}}]}"#.utf8))
        let goal = try await reopened.change(.save, title: "Craft Sample Bench", recipe: SavedRecipe(recipe), in: scope)
        _ = try await reopened.countIngredient(goalID: goal.id, itemID: "material.55", quantity: 3, in: scope, now: captured)
        let completed = try await reopened.setCompleted(true, id: goal.id, in: scope)
        XCTAssertTrue(completed.needsRecount(try XCTUnwrap(completed.ingredientBag.first { $0.itemID == "material.55" }), ingredientID: "material.55"))
        let exported = try await reopened.exportPortablePlayer(in: scope, dishGuide: dishes)
        XCTAssertTrue(exported.omitted.contains { $0.contains("Goals") })
        XCTAssertTrue(exported.omitted.contains { $0.hasPrefix("Bag") && $0.contains("until you recount") })
        XCTAssertTrue(exported.omitted.contains { $0.contains("Unknown Native Dish") && $0.contains("which recipe it is") })
        try exported.data.write(to: directory.appendingPathComponent("native.json"), options: .withoutOverwriting)
        XCTAssertEqual(try Data(contentsOf: pythonURL), pythonData, "Partial import/export must preserve the original archive.")
    }

    func testDateOnlyGiftSurvivesPortablePreviewAndRestore() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "123", server: "fixture"))
        let journal = PlayGoalJournal()
        let timing = ReportedGift.Timing.day(date: "2026-03-08", timeZone: "America/New_York")
        let gift = ReportedGift(name: "Cove", gift: "forage.10", timing: timing, source: .screenshot, note: "Gift history")
        try await journal.recordGift(gift, in: scope, now: try XCTUnwrap(PlanetReading.instant("2026-03-09T12:00:00Z")))
        let exported = try await journal.exportPortablePlayer(in: scope)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: exported.data) as? [String: Any])
        XCTAssertEqual(object["format"] as? String, "petit-player-v24")
        XCTAssertEqual(object["cooking_reports"] as? [String], [])
        let rows = try XCTUnwrap(object["neighbor_gift_days"] as? [[String: String]])
        XCTAssertEqual(rows, [["uid": "123", "server": "fixture", "name": "Cove", "gift": "forage.10",
                               "gifted_on": "2026-03-08", "time_zone": "America/New_York",
                               "source": "screenshot", "note": "Gift history"]])

        let receiver = PlayGoalJournal()
        var fixture = object
        fixture["ingredient_counts"] = [["uid": "123", "server": "fixture", "item_id": "forage.10",
                                          "quantity": 3, "observed_at": "2026-03-08T06:00:00Z"]]
        let preview = try await receiver.previewPortablePlayer(JSONSerialization.data(withJSONObject: fixture), in: scope)
        XCTAssertEqual(preview.plan.incoming.giftReports, [gift])
        XCTAssertTrue(preview.plan.incoming.visits.isEmpty)
        XCTAssertTrue(preview.plan.incoming.ingredientBag.isEmpty)
        XCTAssertTrue(preview.skipped.contains { $0.contains("recount") && $0.contains("2026-03-08") })
        let stored = try await receiver.restore(preview.plan)
        XCTAssertEqual(stored.giftReports, [gift])
        let backup = try await receiver.exportPlan(in: scope)
        let backupObject = try XCTUnwrap(JSONSerialization.jsonObject(with: backup) as? [String: Any])
        XCTAssertEqual(backupObject["format"] as? String, "petit-play-plan-v2")
        let restoredPlan = try await PlayGoalJournal().previewPlan(backup, in: scope)
        XCTAssertEqual(restoredPlan.incoming.giftReports, [gift])
        let other = PlayGoalScope(journalID: UUID(), role: .init(uid: "124", server: "fixture"))
        let unmatched = try await receiver.previewPortablePlayer(exported.data, in: other)
        XCTAssertTrue(unmatched.plan.incoming.giftReports.isEmpty)
    }

    func testPythonNativeDateOnlyGiftRoundTrip() async throws {
        guard let path = ProcessInfo.processInfo.environment["PETIT_NATIVE_TRANSFER_DIR"] else {
            throw XCTSkip("Set PETIT_NATIVE_TRANSFER_DIR using tests/native_player_transfer.py prepare.")
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        let source = directory.appendingPathComponent("python-v24.json")
        let file = directory.appendingPathComponent("native-plan-v24.json")
        let before = try Data(contentsOf: source)
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "123", server: "fixture"))
        let journal = PlayGoalJournal(file: file)
        let preview = try await journal.previewPortablePlayer(from: source, in: scope)
        let dayRows = preview.plan.incoming.giftReports.filter { if case .day = $0.timing { true } else { false } }
        let gift = ReportedGift(name: "Cove", gift: "forage.77",
                                timing: .day(date: "2026-03-08", timeZone: "America/New_York"),
                                source: .screenshot, note: "From gift history")
        XCTAssertEqual(dayRows, [gift])
        XCTAssertTrue(preview.skipped.contains { $0.contains("forage.77") && $0.contains("recount") })
        XCTAssertEqual(preview.plan.incoming.cookingReports.map(\.reportID), ["portable-cooking-fixture"])
        XCTAssertEqual(preview.plan.incoming.visits.map(\.name), ["Sample Friend"])
        _ = try await journal.restore(preview.plan)
        let reopened = PlayGoalJournal(file: file)
        let exported = try await reopened.exportPortablePlayer(in: scope)
        try exported.data.write(to: directory.appendingPathComponent("native-v24.json"), options: .withoutOverwriting)
        XCTAssertEqual(try Data(contentsOf: source), before)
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

    func testWantedRecommendationsUseImportedObservationDatesAndPreserveTies() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "123", server: "fixture"))
        let journal = PlayGoalJournal()
        func packet(_ rows: [(String, String)]) throws -> Data {
            let entries = rows.map { row -> [String: Any] in
                ["uid": "123", "server": "fixture", "entry_id": "local.\(row.0.lowercased())", "name": row.0,
                 "category": "creatures", "state": "wanted", "observed_at": row.1]
            }
            let data: [String: Any] = ["format": "petit-player-v5", "exported_at": "2026-01-03T00:00:00Z",
                "goals": [], "observations": [], "markets": [:], "crop_watches": [], "ingredient_counts": [],
                "home_price_history": [], "collection_entries": entries]
            return try JSONSerialization.data(withJSONObject: data)
        }
        let old = try await journal.previewPortablePlayer(packet([("Old", "2026-01-01T00:00:00Z")]), in: scope)
        _ = try await journal.restore(old.plan)
        let incoming = try await journal.previewPortablePlayer(packet([("Older", "2026-01-01T12:00:00Z"),
            ("Newest", "2026-01-02T00:00:00Z"), ("Tie", "2026-01-02T00:00:00Z")]), in: scope)
        let merged = try await journal.restore(incoming.plan)
        XCTAssertEqual(merged.nextWanted(for: nil)?.name, "Newest")
        XCTAssertEqual(merged.wantedCreatures(matching: "").map(\.name), ["Newest", "Tie", "Older", "Old"])
        XCTAssertEqual(merged.collectionNotes.map(\.name), ["Old", "Older", "Newest", "Tie"])
    }

    func testPortableExportUsesTheLatestCountOfAnExactlyLinkedCrop() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "123", server: "fixture"))
        let journal = PlayGoalJournal()
        let captured = try XCTUnwrap(PlanetReading.instant("2026-12-26T14:00:00Z"))
        let recounted = try XCTUnwrap(PlanetReading.instant("2026-12-26T16:00:00Z"))
        let giftAt = try XCTUnwrap(PlanetReading.instant("2026-12-26T17:00:00Z"))
        let grade = CropGrade(id: "crop.8", itemID: "8", name: "Sunbean")
        let slot = BackpackSlot(sample: Data(repeating: 100, count: 240), quantity: 5, confident: true)
        _ = try await journal.identifySlot(slot, name: "", grade: grade, quantity: 5, replacing: nil,
                                           in: scope, takenAt: captured)
        _ = try await journal.recordCrop(itemID: "9", name: "Another grade", quantity: 7, in: scope, now: captured)

        func checkCount(_ quantity: Int, at date: String, source: String, in export: PortablePlayerExport) throws {
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: export.data) as? [String: Any])
            let rows = try XCTUnwrap(object["ingredient_counts"] as? [[String: Any]])
            XCTAssertEqual(rows.count, 1)
            let row = try XCTUnwrap(rows.first)
            XCTAssertEqual(row["uid"] as? String, "123")
            XCTAssertEqual(row["server"] as? String, "fixture")
            XCTAssertEqual(row["item_id"] as? String, "crop.8")
            XCTAssertEqual(row["quantity"] as? Int, quantity)
            XCTAssertEqual(row["observed_at"] as? String, date)
            XCTAssertEqual(row["source"] as? String, source)
        }

        let initial = try await journal.exportPortablePlayer(in: scope, at: captured)
        try checkCount(5, at: "2026-12-26T14:00:00Z", source: "screenshot", in: initial)
        let transfer = Data(#"""
        {"format":"petit-player-v3","exported_at":"2026-12-26T15:00:00Z","goals":[],"observations":[],
         "crop_watches":[],"markets":{},"ingredient_counts":[
            {"uid":"123","server":"fixture","item_id":"crop.8","quantity":1,"observed_at":"2026-12-26T15:00:00Z"}
         ]}
        """#.utf8)
        let preview = try await journal.previewPortablePlayer(transfer, in: scope)
        _ = try await journal.restore(preview.plan)
        let imported = try await journal.exportPortablePlayer(in: scope, at: recounted)
        try checkCount(1, at: "2026-12-26T15:00:00Z", source: "player_report", in: imported)

        _ = try await journal.recordCrop(itemID: "8", name: "Sunbean", quantity: 3, in: scope, now: recounted)
        let exported = try await journal.exportPortablePlayer(in: scope, at: recounted)
        try checkCount(3, at: "2026-12-26T16:00:00Z", source: "player_report", in: exported)
        if let directory = ProcessInfo.processInfo.environment["PETIT_NATIVE_TRANSFER_DIR"] {
            let destination = URL(fileURLWithPath: directory).appendingPathComponent("native-linked-crop.json")
            try exported.data.write(to: destination, options: .withoutOverwriting)
        }

        let gift = ReportedGift(name: "Cove", gift: "Sunbean", timing: .instant(giftAt),
                                source: .playerReport, note: "")
        try await journal.recordGift(gift, in: scope, now: giftAt)
        let afterGift = try await journal.exportPortablePlayer(in: scope, at: giftAt)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: afterGift.data) as? [String: Any])
        XCTAssertEqual((object["ingredient_counts"] as? [Any])?.count, 0)
    }

    func testPortablePreviewKeepsNewerMarketCountsAndShowsSameTimeConflicts() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "123", server: "fixture"))
        let journal = PlayGoalJournal()
        let saved = try XCTUnwrap(PlanetReading.instant("2026-12-26T14:00:00Z"))
        let grade = CropGrade(id: "crop.8", itemID: "8", name: "Sunbean")
        let readings = ["Inventory", "Sunbean × 5"]
        let screenshot = ScreenshotText(lines: readings, confident: readings)
        let update = try await journal.applyScreenshot(screenshot, grades: [grade], takenAt: saved, in: scope)
        XCTAssertEqual(update?.applied.first?.origin, .automaticScreenshot)
        func transfer(_ date: String, quantity: Int, source: String = "screenshot") -> Data {
            Data("""
            {"format":"petit-player-v3","exported_at":"2026-12-26T16:00:00Z","goals":[],"observations":[],
             "crop_watches":[],"markets":{},"ingredient_counts":[
                {"uid":"123","server":"fixture","item_id":"crop.8","quantity":\(quantity),
                 "observed_at":"\(date)","source":"\(source)"}
             ]}
            """.utf8)
        }

        for date in ["2026-12-26T13:00:00Z", "2026-12-26T14:00:00Z"] {
            let preview = try await journal.previewPortablePlayer(transfer(date, quantity: 2), in: scope)
            XCTAssertTrue(preview.added.isEmpty)
            XCTAssertTrue(preview.plan.incoming.recordedIngredients.isEmpty)
            XCTAssertEqual(preview.plan.incoming.cropBag.first?.quantity, 5)
            XCTAssertTrue(preview.skipped.contains { $0.contains("Sunbean") && $0.contains("crop.8")
                && $0.contains("5 from 2026-12-26T14:00:00Z") && $0.contains("2 from \(date)") })
        }
        let duplicate = try await journal.previewPortablePlayer(transfer("2026-12-26T14:00:00Z", quantity: 5), in: scope)
        XCTAssertTrue(duplicate.added.isEmpty)
        XCTAssertFalse(duplicate.skipped.contains { $0.contains("crop.8") })
        let playerCount = transfer("2026-12-26T14:00:00Z", quantity: 5, source: "player_report")
        let mismatchedSource = try await journal.previewPortablePlayer(playerCount, in: scope)
        XCTAssertTrue(mismatchedSource.added.isEmpty)
        XCTAssertTrue(mismatchedSource.skipped.contains { $0.contains("automatically read from screenshot")
            && $0.contains("player count") })

        let newer = try await journal.previewPortablePlayer(transfer("2026-12-26T15:00:00Z", quantity: 3), in: scope)
        XCTAssertFalse(newer.added.isEmpty)
        let restored = try await journal.restore(newer.plan)
        XCTAssertEqual(restored.cropBag.first?.quantity, 5)
        XCTAssertEqual(restored.recordedIngredients.first?.quantity, 3)

        let conflict = try await journal.previewPortablePlayer(transfer("2026-12-26T16:00:00Z", quantity: 4), in: scope)
        XCTAssertTrue(conflict.added.isEmpty)
        XCTAssertEqual(conflict.plan.incoming.recordedIngredients.first?.quantity, 3)
    }

    func testPagesWithSeveralOriginalsStayInTheirVersion30Archive() async throws {
        func packet(_ version: Int) -> Data {
            Data(#"""
            {"format":"petit-player-v\#(version)","exported_at":"2026-01-02T03:04:05Z","goals":[],"observations":[],"markets":{},
             "crop_watches":[],"ingredient_counts":[],"home_price_history":[],"collection_entries":[],"play_preferences":{},
             "home_stock_history":[],"neighbor_visits":[],"saved_task_boards":[],"museum_donations":[],"journal_taken_back":[],
             "cooking_reports":[],"neighbor_gift_days":[],"neighbor_reports":[],"crop_field_reports":[],"told_planets":[],
             "journal_pages":[{"scope":"fixture/123","id":"00000000-0000-4000-8000-000000000028",
                               "extra_pictures":[{"image":"AA==","image_sha256":"fixture"}]}],
             "recipe_book_entries":[{"uid":"123","server":"fixture","recipe_id":"recipe.1","name":"Tart","mark":"learned",
                                     "observed_at":"2026-01-02T03:04:05Z"}]}
            """#.utf8)
        }
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "123", server: "fixture"))
        let journal = PlayGoalJournal()
        let preview = try await journal.previewPortablePlayer(packet(30), in: scope)
        XCTAssertEqual(preview.added.count, 1)
        XCTAssertTrue(preview.skipped.contains { $0.contains("1 page stays in the source file with original pictures") })
        do {
            _ = try await journal.previewPortablePlayer(packet(29), in: scope)
            XCTFail("Ordered originals need the version 30 format")
        } catch PortablePlayerError.invalidFile {}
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
