import Foundation
@testable import PlanetCore
import PlanetTools
import XCTest

final class EasyGiftsTests: XCTestCase {
    func testReverseTipsPreserveEvidenceForFlowersAndConcreteDishes() throws {
        let guide = try JSONDecoder().decode([String: EasyGifts.Row].self, from: Data("""
            {
                "friend": {
                    "names":{"eng":"Garden Friend"}, "aliases":[],
                    "first":{"id":"flower.white","basis":"category","reaction":"liked","matching_ids":["forage.50215"],
                             "item":{"eng":"White Flower"},"how":{"eng":"Pick a spare."},"why":{"eng":"Category tip."}},
                    "alternatives":[
                        {"id":"recipe.2010311","basis":"category","reaction":"liked",
                         "item":{"eng":"Skewers"},"how":{"eng":"Cook two spare fruit."},"why":{"eng":"Category tip."}},
                        {"id":"recipe.2010027","basis":"guide","reaction":"guide_only",
                         "item":{"eng":"Soup"},"how":{"eng":"Cook two spare fish."},"why":{"eng":"Community tip."},
                         "sources":["https://example.com/gift-guide"]}
                    ]
                }
            }
            """.utf8))
        func compare(_ id: String, kind: String, name: String, sample: Bool = false,
                     table: [GiftFinder.Neighbor] = []) -> GiftFinder.Matches {
            GiftFinder.compare(.fields(["kind": .text(kind), "name": .fields(["eng": .text(name)])]),
                               id: id, table: table, planet: nil, language: "eng", sample: sample, guide: guide)
        }

        let flower = try XCTUnwrap(compare("forage.50215", kind: "forage", name: "White Bellflower").sourcedTips.first)
        XCTAssertEqual(flower.item, "White Bellflower")
        XCTAssertEqual(flower.basis, "category")
        let skewers = compare("recipe.2010311", kind: "recipe", name: "Sizzling Mixed Fruit Skewers")
        XCTAssertEqual(skewers.sourcedTips.first?.basis, "category")
        XCTAssertEqual(skewers.sourcedTips.first?.how, "Cook two spare fruit.")
        XCTAssertTrue(skewers.others.isEmpty)
        let soup = try XCTUnwrap(compare("recipe.2010027", kind: "recipe", name: "Catch of the Day Soup").sourcedTips.first)
        XCTAssertEqual(soup.reaction, "guide_only")
        XCTAssertEqual(soup.sources, ["https://example.com/gift-guide"])
        XCTAssertEqual(PlayerPassage.render(identifier: "de", locale: Locale(identifier: "de_DE")) {
            soup.evidence(copy: .passage($0))
        }, "Community-Guide")

        let dislikesSoup = GiftFinder.Neighbor(row: .fields([
            "id": .text("neighbor.1"), "slug": .text("friend"), "name": .fields(["eng": .text("Garden Friend")]),
            "dislikedGifts": .list([.fields(["id": .text("recipe.2010027")])])
        ]))
        let conflict = compare("recipe.2010027", kind: "recipe", name: "Catch of the Day Soup", table: [dislikesSoup])
        XCTAssertEqual(conflict.others.first?.reaction, .disliked)
        XCTAssertTrue(conflict.sourcedTips.isEmpty)
        XCTAssertTrue(compare("forage.50215", kind: "forage", name: "Sample Flower", sample: true).sourcedTips.isEmpty)
        XCTAssertTrue(compare("item.30240", kind: "item", name: "White Daisy Seeds").sourcedTips.isEmpty)
    }

    func testCategoryChoicesDecodeExactMatchingIDsAndOptionalSources() throws {
        let category = Data("""
            {"id":"flower.white","reaction":"liked","basis":"category",
             "item":{"eng":"White flower"},"how":{"eng":"Pick one"},"why":{"eng":"A listed category"},
             "matching_ids":["forage.50215"]}
            """.utf8)
        let choice = try JSONDecoder().decode(EasyGifts.Choice.self, from: category)
        XCTAssertEqual(choice.matchingIDs, ["forage.50215"])
        XCTAssertNil(choice.sources)

        let legacy = Data("""
            {"id":"recipe.2010027","reaction":"guide_only","basis":"guide",
             "item":{"eng":"Catch of the Day Soup"},"how":{"eng":"Cook it"},"why":{"eng":"Community tip"}}
            """.utf8)
        let soup = try JSONDecoder().decode(EasyGifts.Choice.self, from: legacy)
        XCTAssertNil(soup.matchingIDs)
        XCTAssertNil(soup.sources)
    }

    func testFreshLocalMCPGivesTheFirstPickInBothLanguages() async throws {
        let session = try await LocalPlanetSession.openGuides()
        do {
            let manna = try await session.client.callTool(name: "find_easy_neighbor_gifts",
                arguments: ["neighbor": "Mann", "language": "eng"])
            let yunguo = try await session.client.callTool(name: "find_easy_neighbor_gifts",
                arguments: ["neighbor": "Yunuo", "language": "deu"])
            let unknown = try await session.client.callTool(name: "find_easy_neighbor_gifts",
                arguments: ["neighbor": "a different name", "language": "eng"])
            await session.close()

            guard case .text(let mannaText, _, _) = manna.content.first,
                  case .text(let yunguoText, _, _) = yunguo.content.first,
                  case .text(let unknownText, _, _) = unknown.content.first else {
                return XCTFail("Missing native gift guide reply")
            }
            func object(_ text: String) throws -> [String: Any] {
                try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
            }
            let mannaReply = try object(mannaText)
            XCTAssertEqual(mannaReply["slug"] as? String, "manna")
            let alternatives = try XCTUnwrap(mannaReply["alternatives"] as? [[String: Any]])
            let skewers = try XCTUnwrap(alternatives.first { $0["id"] as? String == "recipe.2010311" })
            XCTAssertEqual(skewers["station"] as? String, "oven")
            XCTAssertTrue(try XCTUnwrap(skewers["unlock"] as? String).contains("Chef Level 4"))
            let yunguoReply = try object(yunguoText)
            let first = try XCTUnwrap(yunguoReply["first_pick"] as? [String: Any])
            XCTAssertEqual(yunguoReply["slug"] as? String, "yunguo")
            XCTAssertEqual(first["item"] as? String, "Apfel")
            XCTAssertEqual(first["basis"] as? String, "exact")
            XCTAssertEqual(first["sale_value"] as? Int, 2)
            let unknownReply = try object(unknownText)
            XCTAssertEqual(unknownReply["status"] as? String, "not_found")
            XCTAssertNil(unknownReply["first_pick"])
        } catch {
            await session.close()
            throw error
        }
    }

    func testCombinedPrepKeepsDifferentItemsAndStationsSeparate() throws {
        func choice(_ id: String, _ station: String) throws -> EasyGifts.Choice {
            let data = Data("""
                {"id":"\(id)","station":"\(station)","reaction":"liked","basis":"guide",
                 "item":{"eng":"Trial dish","deu":"Testgericht"},
                 "how":{"eng":"Cook it"},"why":{"eng":"Fixture"},
                 "inputs":[{"item":{"eng":"Fruit","deu":"Obst"},"quantity":2}]}
                """.utf8)
            return try JSONDecoder().decode(EasyGifts.Choice.self, from: data)
        }
        let skewers = try choice("recipe.fixture-skewers", "pot")
        let sameRecipeOtherStation = try choice("recipe.fixture-skewers", "oven")
        let otherDish = try choice("recipe.fixture-other", "pot")
        let batches = EasyGifts.batches(for: [
            ("Manna", skewers), ("Tika", otherDish), ("Dorjelang", skewers),
            ("Heyu", sameRecipeOtherStation), ("Msafiri", skewers)
        ])
        XCTAssertEqual(batches.map(\.count), [3, 1, 1])
        XCTAssertEqual(batches.first?.recipients, ["Manna", "Dorjelang", "Msafiri"])
        XCTAssertEqual(batches.map { $0.inputs.map(\.quantity) }, [[6], [2], [2]])
    }

    func testDatedNoteSurvivesReopeningAndStaysInItsNeighborAndJournal() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("play-goals.json")
        let journal = PlayGoalJournal(file: file)
        let zone = try XCTUnwrap(TimeZone(identifier: "Europe/Berlin"))
        let oldDay = Date(timeIntervalSince1970: 1_767_225_600)
        let first = try await journal.setQuickGiftNote("Manna mentioned a lamp", on: oldDay, zone: zone,
                                                      for: "manna", replacing: nil, in: .personal)

        let reopened = PlayGoalJournal(file: file)
        let plan = try await reopened.read(.personal)
        XCTAssertEqual(plan.quickGiftNote(for: "manna"), first)
        XCTAssertEqual(first?.date, .day(date: "2026-01-01", timeZone: zone.identifier))
        XCTAssertNil(plan.quickGiftNote(for: "yunguo"))
        XCTAssertTrue(plan.goals.isEmpty && plan.visits.isEmpty && plan.giftReports.isEmpty && plan.neighborChats.isEmpty)
        let otherScope = PlayGoalScope(journalID: UUID(), role: .init(uid: "other", server: "test"))
        let other = try await reopened.read(otherScope)
        XCTAssertNil(other.quickGiftNote(for: "manna"))

        let revised = try await reopened.setQuickGiftNote("A small lamp", on: oldDay, zone: zone,
                                                         for: "manna", replacing: first, in: .personal)
        XCTAssertEqual(revised?.date, first?.date)
        _ = try await reopened.setQuickGiftNote(nil, on: oldDay, zone: zone, for: "manna", replacing: revised, in: .personal)
        let result = try await reopened.read(.personal)
        XCTAssertNil(result.quickGiftNote(for: "manna"))
    }

    func testNativePlanFileRestoresTheRecordedDayAndOnlyTheChosenJournal() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let role = PlanetReading.Role(uid: "100000918", server: "test_region")
        let sourceScope = PlayGoalScope(journalID: UUID(), role: role)
        let destinationScope = PlayGoalScope(journalID: UUID(), role: role)
        let zone = try XCTUnwrap(TimeZone(identifier: "Pacific/Kiritimati"))
        let heardAt = try XCTUnwrap(PlanetReading.instant("2026-01-01T10:01:00Z"))
        let source = PlayGoalJournal()
        let oldBytes = try await source.exportPlan(in: sourceScope)
        let note = try await source.setQuickGiftNote("Manna mentioned a lamp", on: heardAt, zone: zone,
                                                    for: "manna", replacing: nil, in: sourceScope)
        let bytes = try await source.exportPlan(in: sourceScope)
        XCTAssertTrue(String(decoding: bytes, as: UTF8.self).contains("petit-play-plan-v12"))
        let planFile = folder.appendingPathComponent("my-planet.petitplan")
        try bytes.write(to: planFile)
        let (kind, routedBytes) = try SharedFileFormat.readJSON(at: planFile, hintedBy: "petitplan")
        XCTAssertEqual(kind, .plan)
        XCTAssertEqual(routedBytes, bytes)

        let receiverFile = folder.appendingPathComponent("receiver.json")
        let receiver = PlayGoalJournal(file: receiverFile)
        do {
            _ = try await receiver.previewPlan(from: planFile, in: .personal)
            XCTFail("A planet backup must not open in the device plan")
        } catch PlayPlanFileError.wrongPlan(_) {}
        let review = try await receiver.previewPlan(from: planFile, in: destinationScope)
        XCTAssertEqual(review.quickGiftNotesInFile?["manna"], note)
        XCTAssertTrue(review.quickGiftNotesBeingReplaced.isEmpty)
        let restored = try await receiver.restore(review)
        XCTAssertEqual(restored.quickGiftNote(for: "manna")?.date, .day(date: "2026-01-02", timeZone: zone.identifier))
        XCTAssertTrue(restored.visits.isEmpty && restored.goals.isEmpty && restored.giftReports.isEmpty)

        let reopened = PlayGoalJournal(file: receiverFile)
        let otherCopy = try await reopened.read(sourceScope)
        let reopenedPlan = try await reopened.read(destinationScope)
        XCTAssertNil(otherCopy.quickGiftNote(for: "manna"))
        XCTAssertEqual(reopenedPlan.quickGiftNote(for: "manna"), note)

        let oldReview = try await reopened.previewPlan(oldBytes, in: destinationScope)
        XCTAssertNil(oldReview.quickGiftNotesInFile)
        XCTAssertTrue(oldReview.keepsCurrentQuickGiftNotes)
        let oldRestored = try await reopened.restore(oldReview)
        XCTAssertEqual(oldRestored.quickGiftNote(for: "manna"), note)
        let portable = try await reopened.exportPortablePlayer(in: destinationScope,
                                                               memories: MemoryBook(directory: folder.appendingPathComponent("memories")))
        XCTAssertFalse(String(decoding: portable.data, as: UTF8.self).contains("mentioned a lamp"))
    }

    func testNewBackupReviewsConflictingAndMissingNotesBeforeReplacement() async throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let day = Date(timeIntervalSince1970: 1_767_225_600)
        let source = PlayGoalJournal()
        let incoming = try await source.setQuickGiftNote("A floor lamp", on: day, zone: zone,
                for: "manna", replacing: nil, in: .personal)
        let bytes = try await source.exportPlan(in: .personal)
        let target = PlayGoalJournal()
        let manna = try await target.setQuickGiftNote("A table lamp", on: day, zone: zone,
                for: "manna", replacing: nil, in: .personal)
        let yunguo = try await target.setQuickGiftNote("A bench", on: day, zone: zone,
                for: "yunguo", replacing: nil, in: .personal)

        var oldHeader = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        oldHeader["format"] = "petit-play-plan-v11"
        do {
            _ = try await target.previewPlan(JSONSerialization.data(withJSONObject: oldHeader), in: .personal)
            XCTFail("An older format must not silently import a note set")
        } catch PlayPlanFileError.unreadable {}

        let review = try await target.previewPlan(bytes, in: .personal)
        XCTAssertEqual(review.quickGiftNotesInFile?["manna"], incoming)
        XCTAssertEqual(review.quickGiftNotesBeingReplaced["manna"], manna)
        XCTAssertEqual(review.quickGiftNotesBeingReplaced["yunguo"], yunguo)
        let edited = try await target.setQuickGiftNote("A new local note", on: day, zone: zone,
                for: "manna", replacing: manna, in: .personal)
        do {
            _ = try await target.restore(review)
            XCTFail("Restore must ask for a new review after a local note changed")
        } catch PlayPlanFileError.planChanged {}
        let refreshedReview = try await target.previewPlan(bytes, in: .personal)
        XCTAssertEqual(refreshedReview.quickGiftNotesBeingReplaced["manna"], edited)
        let result = try await target.restore(refreshedReview)
        XCTAssertEqual(result.quickGiftNote(for: "manna"), incoming)
        XCTAssertNil(result.quickGiftNote(for: "yunguo"))

        _ = try await source.setQuickGiftNote(nil, on: day, zone: zone, for: "manna", replacing: incoming, in: .personal)
        let emptyBytes = try await source.exportPlan(in: .personal)
        let emptyReview = try await target.previewPlan(emptyBytes, in: .personal)
        XCTAssertEqual(emptyReview.quickGiftNotesInFile, [:])
        XCTAssertEqual(emptyReview.quickGiftNotesBeingReplaced["manna"], incoming)
        let emptied = try await target.restore(emptyReview)
        XCTAssertNil(emptied.quickGiftNote(for: "manna"))
    }
}
