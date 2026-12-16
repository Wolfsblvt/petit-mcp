import Foundation
import XCTest
@testable import PlanetCore
import PlanetTools

final class CropBagTests: XCTestCase {
    func testReviewedCropStacksCommitTogetherAcrossGradesAndRelaunch() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let journal = PlayGoalJournal(file: file)
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "1", server: "fixture"))
        let captured = Date(timeIntervalSince1970: 3600)
        let later = captured.addingTimeInterval(60)
        let counts: [(String, String?, Int)] = [("41", "Wheat", 12), ("42", "Wheat", 0)]
        let initial = try await journal.recordCrop(itemID: "44", name: "Pear", quantity: 3, in: scope, now: later)
        let saved = try await journal.recordCrops(counts, in: scope, now: later, screenshotTakenAt: captured)
        XCTAssertEqual(saved.cropBag.first { $0.itemID == "44" }, initial.cropBag.first)
        let wheat = saved.cropBag.filter { $0.name == "Wheat" }
        XCTAssertEqual(wheat.map(\.quantity), [12, 0])
        XCTAssertTrue(wheat.allSatisfy { $0.observedAt == captured && $0.origin == .screenshot })
        let revised = try await journal.recordCrops([("41", nil, 11), ("42", nil, 1)],
                                                    in: scope, now: later, screenshotTakenAt: captured)
        XCTAssertEqual(revised.cropBag.filter { $0.name == "Wheat" }.map(\.quantity), [11, 1])
        do {
            try await journal.recordCrops([("41", nil, 2), ("44", nil, 8)], in: scope,
                                          now: later, screenshotTakenAt: captured)
            XCTFail("An older image must not change even the first stack when another row is stale.")
        } catch PlayGoalJournal.InputError.supersededCount {}
        do {
            try await journal.recordCrops([("41", nil, 2), (" 41 ", nil, 9)], in: scope)
            XCTFail("The same grade cannot be counted twice.")
        } catch PlayGoalJournal.InputError.invalidBagCount {}
        let reopened = try await PlayGoalJournal(file: file).read(scope)
        XCTAssertEqual(reopened, revised)
    }

    func testScreenshotCountIsReviewedAndCannotReplaceANewerCount() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "sample-crop-bag", withExtension: "png", subdirectory: "Fixtures"))
        let text = try await ScreenshotText.read(Data(contentsOf: url))
        let suggestions = text.counts
        XCTAssertTrue(text.matches("  wheat  12 "))
        XCTAssertFalse(text.matches("wheat riverbank"))
        XCTAssertFalse(text.matches("   "))
        XCTAssertTrue(text.names.contains("Wheat"), "\(text.names)")
        XCTAssertEqual(ScreenshotText.name("  Blue fin × 14 "), "Blue fin")
        XCTAssertEqual(ScreenshotText.name("Box 12"), "Box 12")
        XCTAssertNil(ScreenshotText.name("× 14"))
        XCTAssertNil(ScreenshotText.name("12/20"))
        XCTAssertTrue(suggestions.contains { $0.quantity == 12 }, "\(suggestions)")
        XCTAssertEqual(ScreenshotCount.candidate("× 0")?.quantity, 0)
        for ambiguous in ["Wheat 12/24", "x1.5", "Box12", "-2", "Level 12"] {
            XCTAssertNil(ScreenshotCount.candidate(ambiguous))
        }

        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "1", server: "fixture"))
        let captured = Date(timeIntervalSince1970: 3600)
        let later = captured.addingTimeInterval(60)
        let empty = try await journal.read(scope)
        XCTAssertTrue(empty.cropBag.isEmpty)
        let saved = try await journal.recordCrop(itemID: "41", name: "Wheat", quantity: 11,
                                                 in: scope, now: later, screenshotTakenAt: captured)
        XCTAssertEqual(saved.cropBag.first?.quantity, 11)
        XCTAssertEqual(saved.cropBag.first?.observedAt, captured)
        XCTAssertEqual(saved.cropBag.first?.origin, .screenshot)
        XCTAssertTrue(saved.bagReport.contains("confirmed screenshot"))
        _ = try await journal.recordCrop(itemID: "41", name: "Wheat", quantity: 0, in: scope, now: later)
        for stale in [captured, later] {
            do {
                _ = try await journal.recordCrop(itemID: "41", name: "Wheat", quantity: 12,
                                                 in: scope, now: later, screenshotTakenAt: stale)
                XCTFail("An older or same-time screenshot replaced a manual correction")
            } catch PlayGoalJournal.InputError.supersededCount {}
        }
        let retained = try await journal.read(scope)
        XCTAssertEqual(retained.cropBag.first?.quantity, 0)
        XCTAssertNil(retained.cropBag.first?.origin)
    }

    func testAssistantRecordsOneWholeCropReportOrLeavesTheBagAlone() async throws {
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "1", server: "fixture"))
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal)
        let catalogue = try await session.catalogue()
        let report = try await session.changeBag(action: "record", itemID: "41", name: "Wheat", quantity: 3,
                                                 additionalCounts: [("42", "Pear", 0), ("43", nil, 2)])
        XCTAssertTrue(report.contains("Pear [42] · 0 counted"), report)
        let initial = try await journal.read(scope)
        XCTAssertEqual(initial.cropBag.count, 3)
        XCTAssertEqual(Set(initial.cropBag.map(\.observedAt)).count, 1)
        for invalid in [
            #"{"action":"record","item_id":"41","quantity":8,"additional_counts":[{"item_id":" 41 ","quantity":1}]}"#,
            #"{"action":"record","item_id":"41","quantity":8,"additional_counts":[{"item_id":"42","quantity":-1}]}"#,
            #"{"action":"record","item_id":"41","quantity":8,"additional_counts":[{"item_id":"42","quantity":1.5}]}"#,
            #"{"action":"record","item_id":"41","quantity":8,"recipe_goal_id":"154BED84-AE23-4B9D-A1D1-E8B6556E8ADD","additional_counts":[{"item_id":"42","quantity":1}]}"#,
            #"{"action":"record","item_id":"41","quantity":8,"additional_counts":[{"item_id":"42","quantity":1,"action":"forget"}]}"#,
            #"{"action":"forget","item_id":"41","additional_counts":[{"item_id":"42","quantity":1}]}"#
        ] {
            do {
                _ = try await catalogue.reply("change_crop_bag", argumentsJSON: invalid)
                XCTFail("Accepted invalid batch \(invalid)")
            } catch {}
            let unchanged = try await journal.read(scope)
            XCTAssertEqual(unchanged, initial)
        }
        let revised = try await catalogue.reply("change_crop_bag", argumentsJSON:
            #"{"action":"record","item_id":"41","quantity":8,"additional_counts":[{"item_id":"42","quantity":1}]}"#)
        XCTAssertTrue(revised.text.contains("Wheat [41] · 8 counted"), revised.text)
        XCTAssertTrue(revised.text.contains("Pear [42] · 1 counted"), revised.text)
        let latest = try await journal.read(scope)
        XCTAssertEqual(latest.cropBag.first { $0.itemID == "43" }, initial.cropBag.first { $0.itemID == "43" })
        XCTAssertTrue(latest.cropBag.allSatisfy { $0.origin == nil })
        await session.close()
    }

    func testReopenedPlanetBagAndLocalAssistantUseTheSameDatedSurplus() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("plan.json")
        let journal = PlayGoalJournal(file: file)
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "1", server: "fixture"))
        let date = Date(timeIntervalSinceNow: -90)
        let board = CropBoard(observedAt: date, rowsSeen: 1, offers: [.init(itemID: "41", code: "Hill", unitPrice: 21, name: "Wheat")])
        let shop = HomeShopReading(observedAt: date, endsAt: date.addingTimeInterval(3600),
                                   bids: [.init(itemID: "41", name: "Wheat", unitPrice: 17)], board: board)
        let stored = try await journal.recordCrop(itemID: "41", name: "Wheat", quantity: 10, in: scope, now: date)
        XCTAssertEqual(stored.cropBag.first?.observedAt, date)
        let reopened = PlayGoalJournal(file: file)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: reopened, homeShop: shop)
        let reply = try await session.reply("plan_bag_sale", keep: ["41": 4])
        let sale = reply.text
        let update = try XCTUnwrap(reply.nextPriceChange)
        XCTAssertEqual(update.timeIntervalSince1970, date.addingTimeInterval(3600).timeIntervalSince1970.rounded(.up))
        for expected in ["Check buyer Hill", "Total: 126 Dough", "10 counted · keep 4 · 6 available", date.ISO8601Format()] {
            XCTAssertTrue(sale.contains(expected), sale)
        }
        let list = try await session.answer("get_crop_bag")
        XCTAssertEqual(list, stored.bagReport)
        let zero = try await session.changeBag(action: "record", itemID: "41", quantity: 0)
        XCTAssertTrue(zero.contains("Wheat [41] · 0 counted"))
        let empty = try await session.changeBag(action: "forget", itemID: "41")
        XCTAssertTrue(empty.contains("No crop counts"))
        await session.close()
    }

    func testReserveAndShopIdentityBoundaries() async throws {
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "1", server: "a"))
        let date = Date.now
        let shop = HomeShopReading(observedAt: date, endsAt: date.addingTimeInterval(300),
            bids: [.init(itemID: "42", name: "41", unitPrice: 30)], board: CropBoard(observedAt: date, rowsSeen: 0, offers: []))
        let plan = try await journal.recordCrop(itemID: "41", name: "Wheat", quantity: 7, in: scope)
        XCTAssertTrue(plan.bagSale(using: shop).contains("no confirmed bid"))
        XCTAssertFalse(plan.bagSale(using: shop).contains("210 Dough"))
        XCTAssertTrue(plan.bagSale(using: nil, keep: ["41": 10]).contains("No recorded surplus"))
        XCTAssertTrue(plan.bagSale(using: nil).contains("Home crop bids"))
        XCTAssertTrue(plan.bagSale(using: shop, keep: ["42": 1]).contains("Use recorded crop IDs"))
        for other in [PlayGoalScope.personal, .init(journalID: UUID(), role: scope.role!),
                      .init(journalID: scope.journalID!, role: .init(uid: "1", server: "b"))] {
            let isolated = try await journal.read(other)
            XCTAssertTrue(isolated.cropBag.isEmpty)
        }
        let personal = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal, homeShop: shop)
        let choices = try await personal.questions()
        XCTAssertFalse(choices.contains { $0.id == "plan_bag_sale" || $0.id == "get_crop_bag" })
        await personal.close()
    }
}
