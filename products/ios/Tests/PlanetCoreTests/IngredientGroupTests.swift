import Foundation
@testable import PlanetCore
import XCTest

/// A synthetic public catalogue: three recipe cards and the crop, forage and creature tables behind their groups.
private class GroupCatalogue: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    /// Eight items fit Fruit: two crops and six forage. Two of them cook at the rare grade.
    static let crops = #"[{"id":"crop.1","name":{"eng":"Apple"},"countsAs":[{"key":"fruit"}],"cookingGrade":2},{"id":"crop.2","name":{"eng":"Pear"},"countsAs":[{"key":"fruit"}]},{"id":"crop.9","name":{"eng":"Wheat"}}]"#
    static let forage = #"[{"id":"forage.1","name":{"eng":"Strawberry"},"countsAs":[{"key":"fruit"}]},{"id":"forage.2","name":{"eng":"Cherry"},"countsAs":[{"key":"fruit"}],"cookingGrade":2},{"id":"forage.3","name":{"eng":"Plum"},"countsAs":[{"key":"fruit"}]},{"id":"forage.4","name":{"eng":"Fig"},"countsAs":[{"key":"fruit"}]},{"id":"forage.5","name":{"eng":"Lime"},"countsAs":[{"key":"fruit"}]},{"id":"forage.6","name":{"eng":"Melon"},"countsAs":[{"key":"fruit"}]},{"id":"forage.7","name":{"eng":"Daisy"},"countsAs":[{"key":"flower"}]},{"id":"forage.8","name":{"eng":"Tulip"},"countsAs":[{"key":"flower"}]}]"#

    private static func fit(_ id: String, _ name: String) -> String { #"{"id":"\#(id)","kind":"forage","name":{"eng":"\#(name)"}}"# }

    var tablesAvailable: Bool { true }

    override func startLoading() {
        guard let url = request.url, url.query == "langs=eng" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let fruitExamples = [Self.fit("crop.1", "Apple"), Self.fit("crop.2", "Pear"), Self.fit("forage.1", "Strawberry")].joined(separator: ",")
        let body: String
        switch url.path {
        case "/v1/recipe/fruit-pie":
            body = #"{"id":"recipe.1","slug":"fruit-pie","name":{"eng":"Fruit Pie"},"dish":{"slots":[{"label":{"eng":"Fruit"},"qty":2,"options":[{"classKey":"fruit","count":8,"fits":[\#(fruitExamples)]}]}]}}"#
        case "/v1/recipe/rare-tart":
            body = #"{"id":"recipe.2","slug":"rare-tart","name":{"eng":"Rare Tart"},"dish":{"slots":[{"label":{"eng":"Fruit"},"grade":"rare","qty":1,"options":[{"classKey":"fruit","count":2,"fits":[\#(Self.fit("crop.1", "Apple"))]}]}]}}"#
        case "/v1/recipe/garden-salad":
            body = #"{"id":"recipe.3","slug":"garden-salad","name":{"eng":"Garden Salad"},"dish":{"slots":[{"label":{"eng":"Fruit / Flower"},"qty":1,"options":[{"classKey":"fruit","count":8,"fits":[\#(fruitExamples)]},{"classKey":"flower","count":2,"fits":[\#(Self.fit("forage.7", "Daisy"))]}]}]}}"#
        case "/v1/recipe/miscounted-pie":
            body = #"{"id":"recipe.4","slug":"miscounted-pie","name":{"eng":"Miscounted Pie"},"dish":{"slots":[{"label":{"eng":"Fruit"},"qty":1,"options":[{"classKey":"fruit","count":9,"fits":[\#(fruitExamples)]}]}]}}"#
        case "/v1/recipe/whole-pie":
            body = #"{"id":"recipe.5","slug":"whole-pie","name":{"eng":"Whole Pie"},"dish":{"slots":[{"label":{"eng":"Fruit"},"qty":1,"options":[{"classKey":"fruit","count":3,"fits":[\#(fruitExamples)]}]}]}}"#
        case "/v1/crop" where tablesAvailable:
            body = Self.crops
        case "/v1/forage" where tablesAvailable:
            body = Self.forage
        default:
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!,
                                cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class GroupCatalogueDown: GroupCatalogue, @unchecked Sendable {
    override var tablesAvailable: Bool { false }
}

final class IngredientGroupTests: XCTestCase {
    private func guide(_ fixture: URLProtocol.Type = GroupCatalogue.self) -> RecipeGuide {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [fixture]
        return RecipeGuide(session: URLSession(configuration: config))
    }

    private func requirement(_ slug: String, using guide: RecipeGuide) async throws -> RecipeRequirement {
        let saved = SavedRecipe(try await guide.recipe(slug))
        return try XCTUnwrap(saved.requirements?.first)
    }

    func testAnIngredientTheCardDoesNotNameStillFitsTheSlot() async throws {
        let slot = try await requirement("fruit-pie", using: guide())
        XCTAssertEqual(slot.choices.count, 8)
        XCTAssertTrue(slot.choices.contains { $0.id == "forage.6" && $0.name == "Melon" })
        XCTAssertFalse(slot.choices.contains { $0.id == "crop.9" })
        XCTAssertFalse(slot.partial, "the rebuilt list agrees with the card's own total")
        XCTAssertEqual(slot.choices.prefix(3).map(\.id), ["crop.1", "crop.2", "forage.1"], "the card's examples stay first")
    }

    func testWhereToFindLinesNameOnlyTheCardsExamples() async throws {
        let slot = try await requirement("fruit-pie", using: guide())
        XCTAssertEqual(slot.examples, 3)
        XCTAssertEqual(slot.gatheringChoices.map(\.id), ["crop.1", "crop.2", "forage.1"])
    }

    func testAGradedSlotKeepsOnlyItemsCookedAtThatGrade() async throws {
        let slot = try await requirement("rare-tart", using: guide())
        XCTAssertEqual(Set(slot.choices.map(\.id)), ["crop.1", "forage.2"])
        XCTAssertFalse(slot.partial)
        XCTAssertEqual(slot.requiresGradeCheck, true)
    }

    func testAMixedSlotJoinsEveryOptionsGroup() async throws {
        let slot = try await requirement("garden-salad", using: guide())
        XCTAssertEqual(slot.choices.count, 10)
        XCTAssertTrue(slot.choices.contains { $0.id == "forage.8" }, "Tulip fits through the flower option")
        XCTAssertFalse(slot.partial)
    }

    func testATotalThatDisagreesStaysPartial() async throws {
        let slot = try await requirement("miscounted-pie", using: guide())
        XCTAssertEqual(slot.choices.count, 8)
        XCTAssertTrue(slot.partial, "the card says nine fit and the tables show eight")
    }

    func testAMissingTableLeavesTheExamplesAndSaysMoreMayFit() async throws {
        let slot = try await requirement("fruit-pie", using: guide(GroupCatalogueDown.self))
        XCTAssertEqual(slot.choices.map(\.id), ["crop.1", "crop.2", "forage.1"])
        XCTAssertTrue(slot.partial)
    }

    func testACardWhoseExamplesAreTheWholeGroupNeedsNoTable() async throws {
        let slot = try await requirement("whole-pie", using: guide(GroupCatalogueDown.self))
        XCTAssertEqual(slot.choices.count, 3)
        XCTAssertFalse(slot.partial)
    }
}
