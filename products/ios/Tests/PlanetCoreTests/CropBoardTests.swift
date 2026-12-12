import Foundation
import PlanetCore
import PlanetTools
import XCTest

final class CropBoardTests: XCTestCase {
    let observed = Date(timeIntervalSinceNow: -300)
    var end: Date { observed.addingTimeInterval(3600) }

    func packet(boardVisit: String = "joint", newerHome: Bool = false) throws -> Data {
        let home: [String: Any] = [
            "source": "Starmigo", "kind": "shop", "visit": "joint", "observed_at": observed.ISO8601Format(),
            "facts": ["crop_refresh_end_unix": Int(end.timeIntervalSince1970),
                      "crops": [["id": 41, "name": "Wheat", "unit_price": 17]]]
        ]
        func offer(_ id: String, _ price: Int?, _ code: String, stale: Bool? = false) -> [String: Any] {
            var row: [String: Any] = ["id": id, "name": "Wheat", "visit_code": code]
            row["unit_price"] = price
            row["stale_period"] = stale
            return row
        }
        let board: [String: Any] = [
            "source": "Starmigo", "kind": "crop_list", "visit": boardVisit, "observed_at": observed.ISO8601Format(),
            "facts": ["entries": [
                offer("41", 21, "Garden"), offer("41", 80, "Gone", stale: true),
                offer("41", 42, "Disputed"), offer("41", 29, "Disputed"), offer("41", 50, "Unclear", stale: nil),
                offer("042", 100, "OtherGrade"), offer("41", 85, " "), offer("41", 21, "Meadow"),
                offer("41", 38, "Missing"), offer("41", nil, "Missing")
            ]]
        ]
        var packet: [String: Any] = ["format": "petit-readings-v4", "markets": ["shop": home, "crop_list": board]]
        if newerHome {
            var newer = home
            newer["observed_at"] = observed.addingTimeInterval(30).ISO8601Format()
            packet["home_price_history"] = [newer]
        }
        return try JSONSerialization.data(withJSONObject: packet)
    }

    func testPlayerComparesOneHarvestThroughReopenedPersonalMCP() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("shop.json")
        _ = try await HomeShopJournal(file: file).importReading(packet())
        let reopened = try await HomeShopJournal(file: file).read()
        let shop = try XCTUnwrap(reopened)
        let personal = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), homeShop: shop)
        let result = try await personal.answer("get_home_crop_bids", cropUnits: 8)
        await personal.close()
        for expected in ["10 listings", "Garden", "168 Dough for 8", "32 more than home", "incomplete bids: 2"] {
            XCTAssertTrue(result.contains(expected), expected)
        }
        let sections = result.components(separatedBy: "Board only · ")
        XCTAssertEqual(sections.count, 2)
        XCTAssertFalse(sections[0].contains("OtherGrade"))
        let extra = try XCTUnwrap(sections.last)
        for expected in ["Wheat [042]", "OtherGrade", "800 Dough for 8", "home comparison unavailable"] {
            XCTAssertTrue(extra.contains(expected), expected)
        }
        XCTAssertFalse(extra.contains("more than home"))
        for excluded in ["Gone", "Disputed", "Missing", "Meadow", "Unclear"] {
            XCTAssertFalse(result.contains(excluded), excluded)
        }
        XCTAssertFalse(shop.report(at: end).contains("Garden"))
        XCTAssertFalse(shop.report(at: end).contains("OtherGrade"))
        XCTAssertTrue(shop.report(at: end).contains("Refresh the shop and board"))
    }

    func testUnpairedBoardDoesNotTravelWithAnotherHomeReading() throws {
        for data in [try packet(boardVisit: "other"), try packet(newerHome: true)] {
            let shop = try HomeShopJournal.latestDisplay(in: data)
            XCTAssertNil(shop.board)
            XCTAssertTrue(shop.report().contains("17 Dough per unit"))
        }
    }
}
