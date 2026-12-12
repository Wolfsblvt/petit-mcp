import Foundation
import PlanetCore
import PlanetTools
import XCTest

private final class FixtureRecipes: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, url.host == "api.miracleparade.com" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let fields = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
        let recipe = #"{"id":"recipe.1","slug":"orchard-soup","name":{"eng":"Orchard Soup"},"extra":[{"label":{"eng":"Cooked in"},"value":{"eng":"Cooking Pot"}}],"dish":{"slots":[{"label":{"eng":"Fruit (Rare)"},"qty":2,"options":[{"fits":[{"name":{"eng":"Golden Pear"}}]}]}]}}"#
        let body: String
        let status: Int
        if url.path == "/v1/recipe", fields == ["q": "Soup & fruit", "limit": "12", "locale": "eng", "langs": "eng"] {
            body = "[" + recipe + "]"; status = 200
        } else if url.path == "/v1/recipe/orchard-soup", fields == ["langs": "eng"] {
            body = recipe; status = 200
        } else if url.path == "/v1/recipe/busy" {
            body = ""; status = 429
        } else {
            body = ""; status = 404
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil,
                                       headerFields: status == 429 ? ["Retry-After": "30"] : [:])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class RecipeGuideTests: XCTestCase {
    private func guide() -> RecipeGuide {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureRecipes.self]
        return RecipeGuide(session: URLSession(configuration: config))
    }

    func testSearchAndReadCookingRequirementsOverLocalMCP() async throws {
        let session = try await LocalPlanetSession.open(for: .init(uid: "private-role", server: "private-region"),
                                                        readings: [], recipes: guide())
        let matches = try await session.lookupRecipe(query: "Soup & fruit")
        XCTAssertTrue(matches.contains("Orchard Soup (slug: orchard-soup)"))
        let recipe = try await session.lookupRecipe(slug: "orchard-soup")
        XCTAssertTrue(recipe.contains("Cooked in: Cooking Pot"))
        XCTAssertTrue(recipe.contains("2 × Fruit (Rare)"))
        XCTAssertTrue(recipe.contains("Golden Pear"))
        XCTAssertTrue(recipe.contains("https://miracleparade.com/recipes/orchard-soup"))
        await session.close()
    }

    func testSavedDishReopensOfflineInItsOriginalPlan() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("goals.json")
        let journal = PlayGoalJournal(file: file)
        let role = PlanetReading.Role(uid: "fixture-role", server: "fixture-region")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, recipes: guide())
        _ = try await session.lookupRecipe(slug: "orchard-soup")
        let initialPlan = try await journal.read(scope)
        XCTAssertTrue(initialPlan.goals.isEmpty)
        _ = try await session.changeGoal(action: "save", title: "Cook Orchard Soup", priority: 5, minutes: 10, recipeSlug: "orchard-soup")
        let savedPlan = try await journal.read(scope)
        let goal = try XCTUnwrap(savedPlan.goals.first)
        let original = try XCTUnwrap(goal.recipe)
        _ = try await session.changeGoal(action: "save", title: "Soup for Saturday", id: goal.id.uuidString)
        _ = try await session.changeGoal(action: "finish", title: "Soup for Saturday")
        _ = try await session.changeGoal(action: "save", title: "Cook Orchard Soup", recipeSlug: "orchard-soup")
        await session.close()

        let unavailable = guide()
        do { _ = try await unavailable.recipe("busy"); XCTFail("Expected provider backoff") }
        catch RecipeGuide.Failure.rateLimited { }
        let reopened = PlayGoalJournal(file: file)
        let offline = try await LocalPlanetSession.open(in: scope, readings: [], goals: reopened, recipes: unavailable)
        let result = try await offline.lookupRecipe(savedGoalID: goal.id.uuidString)
        for expected in ["Saved on this device:", "Cooking Pot", "2 × Fruit (Rare)", "Golden Pear", "recipes/orchard-soup"] {
            XCTAssertTrue(result.contains(expected), expected)
        }
        let plan = try await reopened.read(scope)
        XCTAssertEqual(plan.goals.count, 1)
        let kept = try XCTUnwrap(plan.goals.first)
        XCTAssertEqual(kept.title, "Soup for Saturday")
        XCTAssertEqual(kept.priority, 5)
        XCTAssertEqual(kept.minutes, 10)
        XCTAssertTrue(kept.completed)
        XCTAssertEqual(kept.recipe, original)
        await offline.close()

        let other = PlayGoalScope(journalID: UUID(), role: role)
        let otherSession = try await LocalPlanetSession.open(in: other, readings: [], goals: reopened, recipes: unavailable)
        let absent = try await otherSession.lookupRecipe(savedGoalID: goal.id.uuidString)
        XCTAssertEqual(absent, "This plan has no saved recipe for that goal.")
        await otherSession.close()
    }

    func testThrottleAppliesToDetailLookupsWhileSearchRemainsAvailable() async throws {
        let catalogue = guide()
        for slug in ["busy", "orchard-soup"] {
            do { _ = try await catalogue.recipe(slug); XCTFail("Expected this recipe route to wait") }
            catch RecipeGuide.Failure.rateLimited(let until) { XCTAssertNotNil(until) }
        }
        let matches = try await catalogue.search("Soup & fruit")
        XCTAssertEqual(matches.map(\.title), ["Orchard Soup"])
    }
}
