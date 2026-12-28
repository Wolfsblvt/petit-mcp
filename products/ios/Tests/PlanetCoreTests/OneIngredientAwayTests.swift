import Foundation
@testable import PlanetCore
import PlanetTools
import XCTest

private final class NoCookingRequests: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        XCTFail("Expected only saved public tables, got \(request.url?.path ?? "no path")")
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
}

final class OneIngredientAwayTests: XCTestCase {
    private let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "7", server: "fixture"))

    func testSavedTablesRankLocalizedGroupsAndNeverSpendTheSameUnitTwice() async throws {
        let guide = try guideWithSavedTables()
        let journal = PlayGoalJournal()
        // The dated stocks can cover the flexible slot and the Fruit by putting Oats in the flexible slot.
        _ = try await journal.recordCrops([("crop.101", "Oats", 1), ("crop.102", "Rare Pear", 1)], in: scope)
        let plan = try await journal.read(scope)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, recipes: guide)
        let tools = try await session.catalogue()
        XCTAssertTrue(tools.selectionIndex.contains("one ingredient away"))
        _ = try await tools.perform("record_cooking_report", argumentsJSON: #"""
        {"report":{"report_id":"sample-level","observed_at":"2026-03-01T10:00:00Z","source":"screenshot","chef_level":1}}
        """#)
        let saved = try await journal.read(scope)
        let answer = try await guide.oneIngredientAway(in: saved, language: "deu")
        guard case .matches(let groups, let evidence) = answer else { return XCTFail("Expected grouped dishes") }
        XCTAssertEqual(evidence?.level, 1)
        XCTAssertEqual(groups.map(\.ingredient), ["Salz", "Obst", "Obst (Stellar)"])
        XCTAssertEqual(groups.map { $0.dishes.count }, [2, 1, 1])
        let salt = try XCTUnwrap(groups.first { $0.ingredient == "Salz" })
        XCTAssertEqual(salt.dishes.map(\.name), ["Getreidesuppe", "Obstbrühe"])
        XCTAssertEqual(salt.dishes.map(\.slug), ["grain-soup", "fruit-broth"])
        XCTAssertEqual(salt.dishes.last?.displayIngredients, "Obst / Getreide + Obst + Salz")
        XCTAssertEqual(salt.aboveChefLevel.map(\.name), ["Festmahl"])
        XCTAssertEqual(groups.first { $0.ingredient == "Obst" }?.dishes.map(\.name), ["Doppelobst"])

        let report = try await tools.perform("find_dishes_from_my_bag", argumentsJSON: #"{"one_ingredient_away":true,"language":"deu"}"#)
        XCTAssertTrue(report.contains("5 dishes one ingredient away"), report)
        XCTAssertTrue(report.contains("Salz · Opens 2 dishes · 1 above your saved Chef Level"), report)
        XCTAssertTrue(report.contains("Obst · Opens 1 dish"), report)
        XCTAssertTrue(report.contains("Obst · Doppelobst"), report)
        XCTAssertTrue(report.contains("Obst (Stellar) · Opens 1 dish"), report)
        XCTAssertTrue(report.contains("haven’t counted may already fill the gap"), report)
        XCTAssertFalse(report.contains("Rare Pear"), report)
        XCTAssertFalse(report.contains("crop.102"), report)
        let stated = try await tools.perform("find_dishes_from_my_bag", argumentsJSON:
            #"{"one_ingredient_away":true,"language":"deu","chef_level":3}"#)
        XCTAssertTrue(stated.contains("Salz · Opens 3 dishes"), stated)
        XCTAssertFalse(stated.contains("above your saved Chef Level"), stated)
        let after = try await journal.read(scope)
        XCTAssertEqual(after.cropBag.map(\.quantity), plan.cropBag.map(\.quantity))

        // With two Pears, either Fruit or Grains can be the gap. The server's slot order leaves Fruit open.
        let moreFruit = try await journal.recordCrop(itemID: "crop.102", name: "Rare Pear", quantity: 2, in: scope)
        guard case .matches(let fullerGroups, _) = try await guide.oneIngredientAway(in: moreFruit, language: "deu") else {
            return XCTFail("Expected grouped dishes after recording more fruit")
        }
        XCTAssertEqual(fullerGroups.first { $0.dishes.contains { $0.id == "recipe.108" } }?.ingredient, "Obst")
        await session.close()
    }

    func testNoCountsNeedsNoCatalogueAndMissingFoodTableDoesNotReadAsEmptyStock() async throws {
        let guide = try guideWithSavedTables(includeCrop: false)
        let journal = PlayGoalJournal()
        let plan = try await journal.read(scope)
        guard case .guidance(let instruction) = try await guide.oneIngredientAway(in: plan) else {
            return XCTFail("Expected a bag-count instruction")
        }
        XCTAssertTrue(instruction.contains("positive count for a cooking ingredient"))
        let stocked = try await journal.recordCrop(itemID: "crop.101", name: "Oats", quantity: 1, in: scope)
        do {
            _ = try await guide.oneIngredientAway(in: stocked, language: "deu")
            XCTFail("A missing food table should not become an empty match")
        } catch CatalogueReader.Failure.unavailable {}
    }

    private func guideWithSavedTables(includeCrop: Bool = true) throws -> RecipeGuide {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NoCookingRequests.self]
        let cache = URLCache(memoryCapacity: 1_000_000, diskCapacity: 0, directory: nil)
        config.urlCache = cache
        let headers = ["Cache-Control": "public, max-age=60", "Date": "Mon, 02 Mar 2026 10:00:00 GMT"]
        var tables = ["recipe": Self.recipes, "datasets/cooking": Self.menu]
        if includeCrop { tables["crop"] = Self.crop }
        for (path, body) in tables {
            let url = try XCTUnwrap(URL(string: "https://api.miracleparade.com/v1/\(path)?langs=deu,eng"))
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers))
            cache.storeCachedResponse(CachedURLResponse(response: response, data: Data(body.utf8)), for: URLRequest(url: url))
        }
        return RecipeGuide(reader: CatalogueReader(session: URLSession(configuration: config), savedOnly: true))
    }

    private static let crop = #"""
    [{"id":"crop.101","name":{"eng":"Oats"},"countsAs":[{"name":{"eng":"Grains"}}]},
     {"id":"crop.102","name":{"eng":"Rare Pear"},"cookingGrade":2,"countsAs":[{"name":{"eng":"Fruit"}}]}]
    """#

    private static let menu = #"""
    {"sections":[{"id":"dishes","rows":[
        {"chef":1,"dish":[{"ref":"recipe.101","name":{"eng":"Fruit Broth","deu":"Obstbrühe"}},
                           {"ref":"recipe.102","name":{"eng":"Grain Soup","deu":"Getreidesuppe"}},
                           {"ref":"recipe.103","name":{"eng":"Double Fruit","deu":"Doppelobst"}},
                           {"ref":"recipe.104","name":{"eng":"Star Pear Tart","deu":"Sternbirnenkuchen"}},
                           {"ref":"recipe.105","name":{"eng":"Rare Pear Tart"}},
                           {"ref":"recipe.106","name":{"eng":"Salted Star Pear"}},
                           {"ref":"recipe.108","name":{"eng":"Pear Porridge","deu":"Birnenbrei"}}]},
        {"chef":3,"dish":[{"ref":"recipe.107","name":{"eng":"Feast","deu":"Festmahl"}}]}
    ]}]}
    """#

    private static let recipes = #"""
    [{"id":"recipe.101","slug":"fruit-broth","extra":[{"label":"Ingredients","value":{"eng":"Fruit / Grains + Fruit + Salt","deu":"Obst / Getreide + Obst + Salz"}}]},
     {"id":"recipe.102","slug":"grain-soup","extra":[{"label":"Ingredients","value":{"eng":"Grains + Salt","deu":"Getreide + Salz"}}]},
     {"id":"recipe.103","slug":"double-fruit","extra":[{"label":"Ingredients","value":{"eng":"Fruit + Fruit","deu":"Obst + Obst"}}]},
     {"id":"recipe.104","slug":"star-pear-tart","extra":[{"label":"Ingredients","value":{"eng":"Fruit (Stellar) + Grains","deu":"Obst (Stellar) + Getreide"}}]},
     {"id":"recipe.105","slug":"rare-pear-tart","extra":[{"label":"Ingredients","value":"Fruit (Rare) + Grains"}]},
     {"id":"recipe.106","slug":"salted-star-pear","extra":[{"label":"Ingredients","value":"Fruit (Stellar) + Salt + Grains"}]},
     {"id":"recipe.107","slug":"feast","extra":[{"label":"Ingredients","value":{"eng":"Grains + Salt","deu":"Getreide + Salz"}}]},
     {"id":"recipe.108","slug":"pear-porridge","extra":[{"label":"Ingredients","value":{"eng":"Fruit + Fruit / Grains + Grains + Fruit","deu":"Obst + Obst / Getreide + Getreide + Obst"}}]}]
    """#
}
