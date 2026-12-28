import Foundation
@testable import PlanetCore
import PlanetTools
import XCTest

/// The same synthetic catalogue as tests/test_native_parity.py. Any other request fails,
/// so a typed furniture name can never reach the source.
private final class ParityCatalogue: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, url.host == "api.miracleparade.com" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let route = url.path + "?" + query.map { "\($0.name)=\($0.value ?? "")" }.sorted().joined(separator: "&")
        let body: String
        switch route {
        case "/v1/search-index?lang=eng&langs=eng":
            body = #"""
            [{"id":"furniture.1","kind":"furniture","name":"Sample Bench"},
             {"id":"furniture.2","kind":"furniture","name":"Sample Seat"},
             {"id":"furniture.3","kind":"furniture","name":"Sample Seat"},
             {"id":"recipe.50","kind":"recipe","name":"Sample Bench"}]
            """#
        case "/v1/entities?ids=furniture.1&langs=eng":
            body = #"""
            [{"id":"furniture.1","kind":"furniture","name":{"eng":"Sample Bench"},"buyPrice":{"value":21},
              "extra":[{"label":{"eng":"Obtained from"},"value":{"eng":"Town shop"}}]}]
            """#
        case "/v1/entities?ids=furniture.7&langs=eng":
            body = #"""
            [{"id":"furniture.7","kind":"furniture","name":{"eng":"Sample Arch"},"buyPrice":{"value":900},
              "extra":[{"label":{"eng":"Obtained from"},"value":{"eng":"Redeemed at Giftarium"}}]}]
            """#
        case "/v1/entities?ids=furniture.8&langs=eng":
            body = #"""
            [{"id":"furniture.8","kind":"furniture","name":{"eng":"Sample Lamp"},
              "extra":[{"label":{"eng":"How to get"},"value":{"eng":"Glenn's Goods"}}]}]
            """#
        case "/v1/entities?ids=material.10&langs=eng":
            body = #"[{"id":"material.10","name":{"eng":"Fixture wood"}}]"#
        case "/v1/recipe?langs=eng":
            body = #"""
            [{"id":"recipe.50","slug":"bench","name":{"eng":"Bench"},"output":{"id":"furniture.1"},"outputQty":2},
             {"id":"recipe.51","slug":"lookalike","name":{"eng":"Lookalike"},"output":{"id":"furniture.4"},"outputQty":1},
             {"id":"recipe.52","slug":"stool","name":{"eng":"Stool"},"output":{"id":"furniture.5"},"outputQty":1}]
            """#
        case "/v1/recipe/bench?langs=eng":
            body = #"""
            {"id":"recipe.50","kind":"recipe","slug":"bench","name":{"eng":"Bench"},"outputQty":2,
             "materials":[{"qty":3,"item":{"id":"material.10"}}]}
            """#
        case "/v1/recipe/stool?langs=eng":
            body = #"""
            {"id":"recipe.52","kind":"recipe","slug":"stool","name":{"eng":"Stool"},"outputQty":1,
             "materials":[{"qty":2,"item":{"id":"material.10"}}]}
            """#
        case "/v1/datasets/neighbor-services?langs=eng":
            body = #"""
            {"sections":[{"id":"giftarium","columns":[],"rows":[
              {"item":[{"ref":"furniture.2"}],"price":[{"qty":6,"name":{"eng":"Omni-Voucher"}}]},
              {"item":[{"ref":"furniture.7"}],"price":[{"qty":15,"name":{"eng":"Omni-Voucher"}}]}]}]}
            """#
        case "/v1/datasets/shops?langs=eng":
            body = #"""
            {"sections":[{"id":"glenn-offers","columns":[{"key":"item","type":"items"},{"key":"price"},{"key":"currency"},{"key":"limit"},{"key":"level"}],"rows":[
              {"item":[{"ref":"furniture.8"}],"price":25,"currency":{"eng":"Dough"},"level":2,"limit":10}]}]}
            """#
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class NativeToolParityTests: XCTestCase {
    private func guide() -> RecipeGuide {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ParityCatalogue.self]
        return RecipeGuide(session: URLSession(configuration: config))
    }

    func testFurnitureResolvesExactNamesOnDeviceAndKeepsBuyValueSeparateFromCrafting() async throws {
        let planet = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "one"))
        let session = try await LocalPlanetSession.open(in: planet, readings: [], goals: PlayGoalJournal(), recipes: guide())
        let tools = try await session.catalogue()
        XCTAssertTrue(tools.contains("plan_furniture"))

        let bench = try await tools.perform("plan_furniture", argumentsJSON: #"{"item":"sample bench","quantity":3}"#)
        XCTAssertTrue(bench.contains("Sample Bench [furniture.1] · 3 wanted"), bench)
        XCTAssertTrue(bench.contains("Catalogue clues: Town shop"), bench)
        XCTAssertTrue(bench.contains("Listed buy value: 21. The catalogue does not name its currency."), bench)
        XCTAssertTrue(bench.contains("Bench [bench] · 2 per craft · 2 crafts for 3"), bench)
        XCTAssertFalse(bench.contains("lookalike"), bench)
        XCTAssertTrue(bench.contains("Materials for 2 × Bench · makes 4"), bench)
        XCTAssertTrue(bench.contains("6 × Fixture wood [material.10]"), bench)
        XCTAssertTrue(bench.contains("plan_crafting_session with bench: 2"), bench)
        XCTAssertFalse(bench.contains("Giftarium"), bench)

        let ambiguous = try await tools.perform("plan_furniture", argumentsJSON: #"{"item":"Sample Seat"}"#)
        XCTAssertTrue(ambiguous.contains("Several furniture pieces are named “Sample Seat”"), ambiguous)
        XCTAssertTrue(ambiguous.contains("[furniture.2]") && ambiguous.contains("[furniture.3]"), ambiguous)
        let unknown = try await tools.perform("plan_furniture", argumentsJSON: #"{"item":"Sample Throne"}"#)
        XCTAssertTrue(unknown.contains("No furniture piece in the public catalogue is named exactly"), unknown)
        await session.close()
    }

    func testFurnitureOffersUseTheirOwnCurrencyAndStayConditional() async throws {
        let guides = try await LocalPlanetSession.openGuides(gradeReader: guide().reader)
        let tools = try await guides.catalogue()
        XCTAssertTrue(tools.contains("plan_furniture"))
        await guides.close()
        // The guides-only session reads the shared recipe guide, so check the offers through the same core with the fixture.
        let catalogue = guide()
        let arch = try await catalogue.furniture("furniture.7", quantity: 3).report
        XCTAssertTrue(arch.contains("Listed buy value: 900."), arch)
        XCTAssertTrue(arch.contains("No published recipe makes this piece. Other sources remain possible."), arch)
        XCTAssertTrue(arch.contains("Giftarium · 15 Omni-Vouchers each · 45 for 3 · https://miracleparade.com/data/neighbor-services"), arch)

        let lamp = try await catalogue.furniture("furniture.8", quantity: 12).report
        XCTAssertFalse(lamp.contains("Listed buy value"), lamp)
        XCTAssertTrue(lamp.contains("Glenn’s Goods · 25 Dough each if the offer is open · 300 Dough for 12 · 2 purchases of up to 10 · Shop level 2"), lamp)
        XCTAssertTrue(lamp.contains("Glenn’s offers are temporary. Check the shop in game."), lamp)
    }

    func testCraftingSessionSharesOneBagAcrossPublicRecipesAndOpenGoals() async throws {
        let guide = guide()
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "one"))
        let stool = SavedRecipe(try await guide.recipe("stool"))
        let goal = try await journal.change(.save, title: "Craft Stool", recipe: stool, in: scope)
        _ = try await journal.countIngredient(goalID: goal.id, itemID: "material.10", quantity: 7, in: scope)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, recipes: guide)
        let tools = try await session.catalogue()

        let fits = try await tools.perform("plan_crafting_session", argumentsJSON: #"{"crafts_by_recipe":{"bench":1,"stool":2}}"#)
        XCTAssertTrue(fits.contains("Recorded counts cover these 2 recipes together."), fits)
        XCTAssertTrue(fits.contains("Preview only. Goals and counts stay unchanged."), fits)

        let short = try await tools.perform("plan_crafting_session", argumentsJSON: #"{"crafts_by_recipe":{"bench":2,"stool":2}}"#)
        XCTAssertFalse(short.contains("Recorded counts cover"), short)
        XCTAssertTrue(short.contains("Bench [bench]: try 1 instead."), short)
        XCTAssertFalse(short.contains("Stool [stool]: try"), short)

        let mixed = try await tools.perform("plan_crafting_session",
            argumentsJSON: #"{"goal_ids":["\#(goal.id.uuidString)"],"crafts_by_recipe":{"bench":2}}"#)
        XCTAssertTrue(mixed.contains("Each saved goal uses its saved batch: Stool × 1."), mixed)
        XCTAssertTrue(mixed.contains("Bench [bench]: try 1 instead."), mixed)

        let single = try await tools.perform("plan_crafting_session", argumentsJSON: #"{"crafts_by_recipe":{"bench":3}}"#)
        XCTAssertTrue(single.contains("Largest batch from the recorded counts: 2."), single)

        do {
            _ = try await tools.perform("plan_crafting_session", argumentsJSON: #"{"goal_ids":["\#(UUID().uuidString)"]}"#)
            XCTFail("Accepted a goal outside this plan")
        } catch {
            XCTAssertTrue(String(describing: error).contains("Choose open goals with saved recipes"), String(describing: error))
        }
        let plan = try await journal.read(scope)
        XCTAssertEqual(plan.goals.count, 1)
        XCTAssertEqual(plan.ingredientBag.first { $0.itemID == "material.10" }?.quantity, 7)
        await session.close()

        let personal = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal, recipes: guide)
        let personalTools = try await personal.catalogue()
        XCTAssertFalse(personalTools.contains("plan_crafting_session"))
        await personal.close()
    }

    func testSavedBatchAndCountsForThisCheckMatchTheServer() async throws {
        let guide = guide()
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "one"))
        let stool = SavedRecipe(try await guide.recipe("stool"))
        let goal = try await journal.change(.save, title: "Craft Stool", recipe: stool, in: scope)
        let idea = try await journal.change(.save, title: "Tidy the porch", in: scope)
        _ = try await journal.countIngredient(goalID: goal.id, itemID: "material.10", quantity: 7, in: scope)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, recipes: guide)
        let tools = try await session.catalogue()
        let id = goal.id.uuidString

        let saved = try await tools.perform("change_play_goal",
            argumentsJSON: #"{"action":"save","title":"Craft Stool","goal_id":"\#(id)","crafts":3}"#)
        XCTAssertTrue(saved.contains("saved recipe: Stool × 3 crafts"), saved)
        var plan = try await journal.read(scope)
        XCTAssertEqual(plan.goals.first { $0.id == goal.id }?.batchSize, 3)
        do {
            _ = try await tools.perform("change_play_goal",
                argumentsJSON: #"{"action":"save","title":"Tidy the porch","goal_id":"\#(idea.id.uuidString)","crafts":2}"#)
            XCTFail("A goal without a recipe has no batch")
        } catch {}

        let batch = try await tools.perform("plan_crafting_session", argumentsJSON: #"{"goal_ids":["\#(id)"]}"#)
        XCTAssertTrue(batch.contains("Each saved goal uses its saved batch: Stool × 3."), batch)
        XCTAssertTrue(batch.contains("Recorded counts cover"), batch)
        XCTAssertTrue(batch.contains("Keep 6 × Fixture wood [material.10]"), batch)

        _ = try await journal.change(.save, title: "Craft Stool", id: goal.id, crafts: 4, in: scope)
        let larger = try await tools.perform("plan_crafting_session", argumentsJSON: #"{"goal_ids":["\#(id)"]}"#)
        XCTAssertFalse(larger.contains("Recorded counts cover"), larger)
        let visit = try await tools.perform("lookup_cooking_recipe", argumentsJSON: #"{"saved_goal_id":"\#(id)"}"#)
        XCTAssertTrue(visit.contains("Saved batch: 4 crafts."), visit)
        XCTAssertTrue(visit.contains("Still need 1 after allocating the recorded stacks."), visit)

        let told = try await tools.perform("lookup_cooking_recipe",
            argumentsJSON: #"{"saved_goal_id":"\#(id)","counts_for_this_check":{"material.10":9,"material.99":2}}"#)
        XCTAssertTrue(told.contains("Counts for this check only, not saved: Fixture wood [material.10] × 9."), told)
        XCTAssertTrue(told.contains("Not part of this check: material.99."), told)
        XCTAssertTrue(told.contains("Keep 8 × Fixture wood [material.10] · 9 counted"), told)
        XCTAssertTrue(told.contains("your count for this check, not saved"), told)
        XCTAssertTrue(told.contains("Largest batch from these counts: 4."), told)
        XCTAssertFalse(told.contains("Recheck"), told)

        let zero = try await tools.perform("lookup_cooking_recipe",
            argumentsJSON: #"{"saved_goal_id":"\#(id)","counts_for_this_check":{"material.10":0}}"#)
        XCTAssertTrue(zero.contains("Still need 8 after allocating the recorded stacks."), zero)
        let once = try await tools.perform("lookup_cooking_recipe",
            argumentsJSON: #"{"saved_goal_id":"\#(id)","crafts":1,"counts_for_this_check":{"material.10":1}}"#)
        XCTAssertTrue(once.contains("Still need 1 after allocating the recorded stacks."), once)
        for invalid in [#"{"saved_goal_id":"\#(id)","counts_for_this_check":{"personal.jar":1}}"#,
                        #"{"saved_goal_id":"\#(id)","counts_for_this_check":{"material.10":-1}}"#,
                        #"{"saved_goal_id":"\#(id)","price_surplus":true,"counts_for_this_check":{"material.10":1}}"#] {
            do {
                _ = try await tools.perform("lookup_cooking_recipe", argumentsJSON: invalid)
                XCTFail("Accepted \(invalid)")
            } catch {}
        }

        plan = try await journal.read(scope)
        XCTAssertEqual(plan.ingredientBag.map(\.quantity), [7])
        XCTAssertNil(plan.ingredientBag.first?.origin)
        _ = try await journal.change(.save, title: "Craft Stool", id: goal.id, crafts: 1, in: scope)
        plan = try await journal.read(scope)
        XCTAssertEqual(plan.goals.first { $0.id == goal.id }?.batchSize, 1)
        await session.close()
    }

    func testPlayPreferencesBelongToOnePlanAndCanBeUndone() async throws {
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "one"))
        try await journal.save(PlayGoal(title: "Long walk", minutes: 30), in: scope)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal)
        let tools = try await session.catalogue()

        let initial = try await tools.perform("get_play_preferences", argumentsJSON: "{}")
        XCTAssertTrue(initial.contains("Usual visit: no saved length"), initial)
        XCTAssertTrue(initial.contains("Collection focus: Closest to finishing [nearest_finish] · default"), initial)

        let saved = try await tools.perform("update_play_preferences",
            argumentsJSON: #"{"default_minutes":25,"collection_focus":"least_complete"}"#)
        XCTAssertTrue(saved.contains("Usual visit: 25 minutes · saved"), saved)
        XCTAssertTrue(saved.contains("Collection focus: Least explored [least_complete] · saved"), saved)
        XCTAssertTrue(saved.contains(#"To undo, update_play_preferences with {"default_minutes": null, "collection_focus": null}."#), saved)
        var plan = try await journal.read(scope)
        XCTAssertEqual(plan.minutes, 25)
        XCTAssertEqual(plan.collectionFocus, .leastComplete)
        let visit = try await session.answer("plan_play_session")
        XCTAssertTrue(visit.contains("Outside this budget: Long walk"), visit)

        let kept = try await tools.perform("update_play_preferences", argumentsJSON: #"{"default_minutes":40}"#)
        XCTAssertTrue(kept.contains(#"{"default_minutes": 25}"#), kept)
        plan = try await journal.read(scope)
        XCTAssertEqual(plan.collectionFocus, .leastComplete)

        _ = try await tools.perform("update_play_preferences", argumentsJSON: #"{"default_minutes":null,"collection_focus":null}"#)
        plan = try await journal.read(scope)
        XCTAssertNil(plan.minutes)
        XCTAssertNil(plan.collectionFocus)
        let repeated = try await tools.perform("update_play_preferences", argumentsJSON: #"{"default_minutes":null}"#)
        XCTAssertTrue(repeated.contains("No change."), repeated)
        for invalid in [#"{"default_minutes":0}"#, #"{"collection_focus":"newest"}"#, "{}"] {
            do {
                _ = try await tools.perform("update_play_preferences", argumentsJSON: invalid)
                XCTFail("Accepted \(invalid)")
            } catch {}
        }
        await session.close()

        let personal = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal)
        let personalTools = try await personal.catalogue()
        do {
            _ = try await personalTools.perform("update_play_preferences", argumentsJSON: #"{"collection_focus":"least_complete"}"#)
            XCTFail("A personal plan has no collection focus")
        } catch {}
        let personalSaved = try await personalTools.perform("update_play_preferences", argumentsJSON: #"{"default_minutes":10}"#)
        XCTAssertTrue(personalSaved.hasPrefix("Personal play plan"), personalSaved)
        XCTAssertFalse(personalSaved.contains("Collection focus"), personalSaved)
        let personalPlan = try await journal.read(.personal)
        let planetPlan = try await journal.read(scope)
        XCTAssertEqual(personalPlan.minutes, 10)
        XCTAssertNil(planetPlan.minutes)
        await personal.close()
    }
}
