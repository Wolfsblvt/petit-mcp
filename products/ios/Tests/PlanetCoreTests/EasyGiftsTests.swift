import Foundation
import PlanetCore
import PlanetTools
import XCTest

final class EasyGiftsTests: XCTestCase {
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
            XCTAssertFalse(try XCTUnwrap(mannaReply["alternatives"] as? [[String: Any]]).isEmpty)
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
        let batches = EasyGifts.batches(for: [skewers, otherDish, skewers, sameRecipeOtherStation, skewers])
        XCTAssertEqual(batches.map(\.count), [3, 1, 1])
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

        let share = try await reopened.exportPlan(in: .personal)
        XCTAssertFalse(String(decoding: share, as: UTF8.self).contains("mentioned a lamp"))
        let revised = try await reopened.setQuickGiftNote("A small lamp", on: oldDay, zone: zone,
                                                         for: "manna", replacing: first, in: .personal)
        XCTAssertEqual(revised?.date, first?.date)
        _ = try await reopened.setQuickGiftNote(nil, on: oldDay, zone: zone, for: "manna", replacing: revised, in: .personal)
        let result = try await reopened.read(.personal)
        XCTAssertNil(result.quickGiftNote(for: "manna"))
    }
}
