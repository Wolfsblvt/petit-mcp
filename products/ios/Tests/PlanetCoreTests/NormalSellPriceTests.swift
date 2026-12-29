import Foundation
import XCTest
@testable import PlanetCore

final class NormalSellPriceTests: XCTestCase {
    func testLookupSharesSproutsPricesAndKeepsMissingPricesDistinct() async throws {
        let reader = CatalogueReader(sampleTables: [
            "search-index": Data(#"""
                [{"id":"crop.120110","name":"Erdbeere","alt":"Strawberry"},
                 {"id":"crop.120109","name":"Kleine Erdbeere"},
                 {"id":"critter.41003","name":"Regenbogenforelle"},
                 {"id":"recipe.2010312","name":"Erdbeer-Sahnekuchen"},
                 {"id":"recipe.7","name":"Suppe"},
                 {"id":"item.8","name":"Suppe"},
                 {"id":"guide.turnip","name":"Turnip"}]
                """#.utf8),
            "crop": Data(#"""
                [{"id":"crop.120110","name":{"deu":"Erdbeere","eng":"Strawberry"},"sellPrice":{"value":24,"game":29}},
                 {"id":"crop.120109","name":{"deu":"Kleine Erdbeere"},"sellPrice":0}]
                """#.utf8),
            "critter": Data(#"[{"id":"critter.41003","name":"Regenbogenforelle","sell_price":{"game":38}}]"#.utf8),
            "recipe": Data(#"[{"id":"recipe.2010312","name":"Erdbeer-Sahnekuchen"}]"#.utf8)
        ])
        let index = try await reader.normalSellIndex(language: "deu")
        let strawberry = try XCTUnwrap(index.matches(" Erdbeere ").exact)
        XCTAssertEqual(index.matches("Strawberry").exact, strawberry)
        XCTAssertEqual(index.matches("erdbe").items.count, 3)
        XCTAssertEqual(index.examples.first, strawberry)

        let fish = try XCTUnwrap(index.matches("Regenbogenforelle").exact)
        let cake = try XCTUnwrap(index.matches("Erdbeer-Sahnekuchen").exact)
        let small = try XCTUnwrap(index.matches("Kleine Erdbeere").exact)
        let strawberryPrice = try await reader.normalSellPrice(for: strawberry, language: "deu")
        let fishPrice = try await reader.normalSellPrice(for: fish, language: "deu")
        let cakePrice = try await reader.normalSellPrice(for: cake, language: "deu")
        let zero = try await reader.normalSellPrice(for: small, language: "deu")
        XCTAssertEqual(strawberryPrice, 24)
        XCTAssertEqual(fishPrice, 38)
        XCTAssertNil(cakePrice)
        XCTAssertEqual(zero, 0)
        XCTAssertTrue(index.matches("Turnip").items.isEmpty)
        XCTAssertNil(index.matches("Suppe").exact)
        XCTAssertEqual(index.matches("Suppe").items.count, 2)

        let report = await RecipeGuide(reader: reader).normalPrices(
            harvest: [.init(crop: strawberry.id, quantity: 1), .init(crop: fish.id, quantity: 1)], language: "deu")
        XCTAssertTrue(report.contains("Erdbeere [crop.120110] · 1 counted · 24 each"), report)
        XCTAssertTrue(report.contains("Regenbogenforelle [critter.41003] · 1 counted · 38 each"), report)
    }

    func testSavedCountUsesOnlyTheSelectedGradeAndKeepsAReportedZero() async throws {
        let reader = CatalogueReader(sampleTables: [
            "search-index": Data(#"[{"id":"crop.120110","name":"Strawberry"},{"id":"crop.120109","name":"Stunted Strawberry"}]"#.utf8)
        ])
        let index = try await reader.normalSellIndex(language: "eng")
        let ordinary = try XCTUnwrap(index.matches("Strawberries").exact)
        let small = try XCTUnwrap(index.matches("Stunted Strawberry").exact)
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "7", server: "fixture"))
        _ = try await journal.recordCrop(itemID: "120109", name: "Stunted Strawberry", quantity: 7, in: scope)
        let otherGrade = try await journal.read(scope)
        XCTAssertNil(otherGrade.savedCount(for: ordinary))
        XCTAssertEqual(otherGrade.savedCount(for: small)?.quantity, 7)
        _ = try await journal.recordCrop(itemID: "120110", name: "Strawberry", quantity: 0, in: scope)
        let counted = try await journal.read(scope)
        XCTAssertEqual(counted.savedCount(for: ordinary)?.quantity, 0)
    }
}
