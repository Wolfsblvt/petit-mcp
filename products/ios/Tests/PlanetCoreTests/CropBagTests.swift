import Foundation
import XCTest
@testable import PlanetCore
import PlanetTools

final class CropBagTests: XCTestCase {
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
        let sale = try await session.answer("plan_bag_sale", keep: ["41": 4])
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
