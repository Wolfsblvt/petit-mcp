import Foundation
@testable import PlanetCore
import PlanetTools
import XCTest

private final class GiftRoundCatalogue: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let body: String
        guard let url = request.url, !request.httpShouldHandleCookies, request.httpBody == nil,
              url.host == "api.miracleparade.com" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let keys = Set(query.map(\.name))
        let moreDishes = (20...24).map { ("recipe.\($0)", "garden-broth-\($0)", "Garden Broth \($0)") }
        switch url.path {
        case "/v1/neighbor" where keys == ["langs"]:
            body = #"""
            [
              {"id":"neighbor.apiary","kind":"neighbor","slug":"apiary","name":{"eng":"Apiary"},
               "lovedGifts":[{"id":"material.1"},{"id":"material.9"}],"likedGifts":[{"id":"material.2"}]},
              {"id":"neighbor.aster","kind":"neighbor","slug":"aster","name":{"eng":"Aster"},"lovedGifts":[{"id":"material.3"}]},
              {"id":"neighbor.baker","kind":"neighbor","slug":"baker","name":{"eng":"Baker"},"lovedGifts":[{"id":"recipe.20"}]},
              {"id":"neighbor.brook","kind":"neighbor","slug":"brook","name":{"eng":"Brook"},"lovedGifts":[{"id":"material.1"}]},
              {"id":"neighbor.cook","kind":"neighbor","slug":"cook","name":{"eng":"Cook"},"lovedGifts":[{"id":"recipe.19"}]},
              {"id":"neighbor.dyer","kind":"neighbor","slug":"dyer","name":{"eng":"Dyer"},"lovedGifts":[{"id":"recipe.21"}]},
              {"id":"neighbor.early","kind":"neighbor","slug":"early","name":{"eng":"Early"},
               "extra":[{"label":{"eng":"Also likes"},"value":{"eng":"Stews"}}]},
              {"id":"neighbor.keeper","kind":"neighbor","slug":"keeper","name":{"eng":"Keeper"},"lovedGifts":[],
               "role":"npc","giftProfile":{"game":"none","value":"none"}},
              {"id":"neighbor.tika","kind":"neighbor","slug":"tika","name":{"eng":"Tika"},
               "extra":[{"label":{"eng":"Also likes"},"value":{"eng":"Fruit Dishes"}}]},
              {"id":"neighbor.fern","kind":"neighbor","slug":"fern","name":{"eng":"Fern"},
               "lovedGifts":[{"id":"material.9"}],"likedGifts":[{"id":"recipe.19"}]},
              {"id":"neighbor.late","kind":"neighbor","slug":"late","name":{"eng":"Late"},"lovedGifts":[{"id":"recipe.19"}]},
              {"id":"neighbor.linden","kind":"neighbor","slug":"linden","name":{"eng":"Linden"},"lovedGifts":[{"id":"material.9"}]},
              {"id":"neighbor.mallow","kind":"neighbor","slug":"mallow","name":{"eng":"Mallow"},"lovedGifts":[{"id":"material.9"}]},
              {"id":"neighbor.miller","kind":"neighbor","slug":"miller","name":{"eng":"Miller"},"lovedGifts":[{"id":"material.4"}]},
              {"id":"neighbor.sunny","kind":"neighbor","slug":"sunny","name":{"eng":"Sunny"},"lovedGifts":[{"id":"material.9"}],
               "likedTags":{"value":["color:yellow"]},"dislikedTags":{"value":["color:red"]}}
            ]
            """#
        case "/v1/search-index" where keys == ["lang", "langs"]:
            // The public name list names no stack here, so counts keep their catalogue IDs.
            body = #"[{"id":"furniture.900","kind":"furniture","name":"Fixture Lamp"}]"#
        case "/v1/neighbor/aster" where keys == ["langs"]:
            body = #"{"id":"neighbor.aster","kind":"neighbor","slug":"aster","name":{"eng":"Aster"},"lovedGifts":[{"id":"material.3"}]}"#
        case "/v1/neighbor/sunny" where keys == ["langs"]:
            body = #"{"id":"neighbor.sunny","kind":"neighbor","slug":"sunny","name":{"eng":"Sunny"},"lovedGifts":[{"id":"material.9"}]}"#
        case "/v1/forage" where keys == ["langs"]:
            body = #"""
            [{"id":"forage.71","kind":"forage","name":{"eng":"Sample Root"},"countsAs":[{"key":"yellow-vegetable","name":{"eng":"Yellow Vegetable"}}]},
             {"id":"forage.72","kind":"forage","name":{"eng":"Sample Beet"},"countsAs":[{"key":"red-vegetable","name":{"eng":"Red Vegetable"}}]}]
            """#
        case "/v1/material" where keys == ["langs"]:
            body = #"""
            [{"id":"material.1","kind":"material","name":{"eng":"Shared Button"},"sellPrice":1},
             {"id":"material.2","kind":"material","name":{"eng":"Pocket Bell"},"sellPrice":100},
             {"id":"material.9","kind":"material","name":{"eng":"Dried Pear"},"sellPrice":84}]
            """#
        case "/v1/neighbor/cook" where keys == ["langs"]:
            body = #"{"id":"neighbor.cook","kind":"neighbor","slug":"cook","name":{"eng":"Cook"},"lovedGifts":[{"id":"recipe.19"}]}"#
        case "/v1/neighbor/quiet" where keys == ["langs"]:
            body = #"{"id":"neighbor.quiet","kind":"neighbor","slug":"quiet","name":{"eng":"Quiet"}}"#
        case "/v1/neighbor/tika" where keys == ["langs"]:
            body = #"{"id":"neighbor.tika","kind":"neighbor","slug":"tika","name":{"eng":"Tika"},"extra":[{"label":{"eng":"Also likes"},"value":{"eng":"Fruit Dishes"}}]}"#
        case "/v1/neighbor/early" where keys == ["langs"]:
            body = #"{"id":"neighbor.early","kind":"neighbor","slug":"early","name":{"eng":"Early"},"extra":[{"label":{"eng":"Also likes"},"value":{"eng":"Stews"}}]}"#
        case "/v1/entities" where keys == ["ids", "langs"]:
            body = #"""
            [{"id":"material.1","name":{"eng":"Shared Button"}},{"id":"material.2","name":{"eng":"Pocket Bell"}},
             {"id":"material.3","name":{"eng":"Oats"}},{"id":"material.4","name":{"eng":"Plump Barley"}},
             {"id":"material.9","name":{"eng":"Dried Pear"}},{"id":"recipe.19","name":{"eng":"Oat Broth"}},
             {"id":"recipe.20","name":{"eng":"Garden Broth 20"}},{"id":"recipe.21","name":{"eng":"Garden Broth 21"}}]
            """#
        case "/v1/datasets/bond-levels" where keys == ["langs"]:
            body = #"""
            {"sections":[{"id":"bond-memos","columns":[],"rows":[
              {"memo":{"eng":"Ring the garden bell"},"level":3,"neighbor":[{"ref":"neighbor.brook","name":{"eng":"Brook"}}]},
              {"memo":{"eng":"Not Brook's Memo"},"level":3,"neighbor":[{"ref":"neighbor.cook","name":{"eng":"Cook"}}]}
            ]}]}
            """#
        case "/v1/datasets/cooking" where keys == ["langs"]:
            let extraRows = moreDishes.map { id, _, name in
                #"{"chef":1,"category":{"eng":"Simple"},"dish":[{"ref":"\#(id)","name":{"eng":"\#(name)"}}]}"#
            }.joined(separator: ",")
            body = #"""
            {"sections":[{"id":"dishes","rows":[
              {"chef":1,"category":{"eng":"Simple"},"dish":[{"ref":"recipe.19","name":{"eng":"Oat Broth"}}],"cookware":{"eng":"Cooking Pot"}},
              \#(extraRows)
            ]},{"id":"dish-effects","rows":[
              {"dish":[{"ref":"recipe.19"}],"gift":{"eng":"Joyful Steam"},"gift_chance":25},
              {"dish":[{"ref":"recipe.20"}],"effect":{"eng":"Joyful Steam"},"chance":25}
            ]}]}
            """#
        case "/v1/recipe" where keys == ["langs"]:
            let rows = ([("recipe.19", "oat-broth", "Oat Broth")] + moreDishes).map { id, slug, name in
                // Oat Broth takes any red fruit, which is what a "fruit dishes" like matches.
                let ingredients = id == "recipe.19"
                    ? #",{"label":{"eng":"Ingredients"},"value":{"eng":"Red Fruit (common) + Oats (common)"}}"# : ""
                return #"{"id":"\#(id)","slug":"\#(slug)","name":{"eng":"\#(name)"},"extra":[{"label":{"eng":"Dish type"},"value":{"eng":"Stew"}}\#(ingredients)]}"#
            }
            body = "[" + rows.joined(separator: ",") + "]"
        case "/v1/recipe/oat-broth" where keys == ["langs"]:
            body = #"""
            {"id":"recipe.19","slug":"oat-broth","name":{"eng":"Oat Broth"},"dish":{"cookware":{"eng":"Cooking Pot"},"source":{"type":"chef"},
              "slots":[{"label":{"eng":"Grain"},"qty":2,"options":[{"fits":[{"id":"material.3","name":{"eng":"Oats"}}]}]}]}}
            """#
        case "/v1/recipe/garden-broth-20" where keys == ["langs"]:
            body = #"""
            {"id":"recipe.20","slug":"garden-broth-20","name":{"eng":"Garden Broth 20"},"dish":{"cookware":{"eng":"Cooking Pot"},"source":{"type":"chef"},
              "slots":[{"label":{"eng":"Grain"},"qty":2,"grade":"rare","options":[{"partial":true,"fits":[{"id":"material.3","name":{"eng":"Oats"}}]}]}]}}
            """#
        case "/v1/recipe/garden-broth-21" where keys == ["langs"]:
            body = #"""
            {"id":"recipe.21","slug":"garden-broth-21","name":{"eng":"Garden Broth 21"},"dish":{"cookware":{"eng":"Oven"},"source":{"type":"chef"},
              "slots":[{"label":{"eng":"Barley"},"qty":1,"grade":"rare","options":[{"partial":false,"fits":[{"id":"material.4","name":{"eng":"Plump Barley"}}]}]}]}}
            """#
        default:
            guard keys == ["langs"], url.path.hasPrefix("/v1/recipe/"),
                  let (id, slug, name) = moreDishes.first(where: { $0.1 == url.lastPathComponent }) else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }
            body = #"{"id":"\#(id)","slug":"\#(slug)","name":{"eng":"\#(name)"},"dish":{"slots":[]}}"#
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class NeighborGiftRoundTests: XCTestCase {
    func testNoRosterStartsWithSpareStacksAndWhoLikesThem() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GiftRoundCatalogue.self]
        let transport = URLSession(configuration: config)
        let neighbors = NeighborGuide(session: transport)
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "7", server: "fixture"))
        let visit = try await neighbors.visit("aster")
        let empty = try await journal.read(scope)
        let oats = try XCTUnwrap(visit.favorites(in: empty).first)
        _ = try await journal.countFavorite(oats, quantity: 3, in: scope)
        _ = try await journal.planGiftVisit(visit, giftID: oats.id, in: scope)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal,
                                                      recipes: RecipeGuide(session: transport), neighbors: neighbors)
        let tools = try await session.catalogue()
        let ideas = try await tools.perform("plan_neighbor_gift_round", argumentsJSON: #"{"keep_in_bag":{"material.3":1}}"#)
        XCTAssertTrue(ideas.contains("Oats · 1 spare of 3 counted"), ideas)
        XCTAssertTrue(ideas.contains("Loved by Aster") && ideas.contains("Who lives here?"), ideas)
        XCTAssertFalse(ideas.contains("Bring "), ideas)
        let plan = try await journal.read(scope)
        let preview = try await neighbors.planGiftRound(card: nil, in: plan, recipes: RecipeGuide(session: transport),
                                                       since: nil, keeping: ["material.3": 1])
        XCTAssertEqual(preview.firstBagIdea?.item, "Oats")
        XCTAssertEqual(preview.firstBagIdea?.neighbor, "Aster")
        XCTAssertEqual(preview.firstBagIdea?.countedAt, plan.recordedIngredients.first?.observedAt)
        // Without a named stop there is no round to lay out, so the words stand alone.
        XCTAssertNil(preview.card)
        let held = try await tools.perform("plan_neighbor_gift_round", argumentsJSON: #"{"keep_in_bag":{"material.3":2}}"#)
        XCTAssertFalse(held.contains("Loved by Aster"), held)
        let after = try await journal.read(scope)
        XCTAssertEqual(after.recordedIngredients.first?.quantity, 3)
        await session.close()
    }

    func testNativeGiftCounterCanBeConfirmedAgainWithoutChangingItsCheckmark() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GiftRoundCatalogue.self]
        let transport = URLSession(configuration: config)
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "7", server: "fixture"))
        let start = Date.now.addingTimeInterval(-3600)
        let reset = start.addingTimeInterval(86400).ISO8601Format()
        let previous = start.addingTimeInterval(-300)
        let old = try DailyGuide.Checklist(adding: "Gifts for Neighbors", on: .starter, setNumber: 6, to: nil, at: previous)
        let board = try DailyGuide.Checklist(adding: "Wheel", on: .footprints, setNumber: 1, to: old, at: previous)
        try await journal.saveChecklist(board, replacing: nil, in: scope)
        let local = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal,
                                                      recipes: RecipeGuide(session: transport), neighbors: NeighborGuide(session: transport))
        let tools = try await local.catalogue()
        let id = board.taskID(for: board.entries[0])
        let stamp = start.addingTimeInterval(60).ISO8601Format()
        let check = #"{"task_id":"\#(id)","done":false,"confirmed_at":"\#(stamp)"}"#
        let first = try await tools.perform("set_saved_task_done", argumentsJSON: check)
        let retry = try await tools.perform("set_saved_task_done", argumentsJSON: check)
        let fresh = try await tools.perform("plan_neighbor_gift_round", argumentsJSON:
            #"{"candidates":["Aster"],"clock":{"next_reset_at":"\#(reset)","local_timezone":"UTC"}}"#)
        for invalid in [previous.ISO8601Format(), reset, "2026-03-01T04:55:00"] {
            do {
                _ = try await tools.perform("set_saved_task_done", argumentsJSON:
                    #"{"task_id":"\#(id)","done":true,"confirmed_at":"\#(invalid)"}"#)
                XCTFail("Accepted invalid or older confirmation")
            } catch {}
        }
        let saved = try await journal.read(scope)
        await local.close()

        XCTAssertEqual(first, retry)
        XCTAssertTrue(fresh.contains("Reported open · Starter Footprints · Gifts for Neighbors · Set 6"), fresh)
        let updated = try XCTUnwrap(saved.checklist)
        XCTAssertEqual(updated.lastReported(updated.entries[0]), PlanetReading.instant(stamp))
        XCTAssertEqual(updated.entries[1], board.entries[1])
        XCTAssertEqual(updated.completed, board.completed)
        XCTAssertEqual(updated.savedAt, board.savedAt)
    }

    func testNativeGiftRoundChecksSavedFootprintsAgainstTheGameReset() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GiftRoundCatalogue.self]
        let transport = URLSession(configuration: config)
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "7", server: "fixture"))
        let now = Date.now
        let start = now.addingTimeInterval(-3600)
        let reset = start.addingTimeInterval(86400).ISO8601Format()
        let old = try DailyGuide.Checklist(adding: "Gifts for Neighbors", on: .footprints, setNumber: 1, to: nil,
                                           observation: .screenshot(capturedAt: start.addingTimeInterval(-300)), at: now)
        try await journal.saveChecklist(old, replacing: nil, in: scope)
        let local = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal,
                                                      recipes: RecipeGuide(session: transport), neighbors: NeighborGuide(session: transport))
        let tools = try await local.catalogue()
        let arguments = #"{"candidates":["Aster"],"clock":{"next_reset_at":"\#(reset)","local_timezone":"UTC"}}"#
        let stale = try await tools.perform("plan_neighbor_gift_round", argumentsJSON: arguments)
        let open = old.changing(old.entries[0].id, done: false, at: start.addingTimeInterval(60))
        try await journal.saveChecklist(open, replacing: old, in: scope)
        let confirmed = try await tools.perform("plan_neighbor_gift_round", argumentsJSON: arguments)
        let done = open.changing(open.entries[0].id, done: true, at: start.addingTimeInterval(120))
        try await journal.saveChecklist(done, replacing: open, in: scope)
        let completed = try await tools.perform("plan_neighbor_gift_round", argumentsJSON: arguments)
        let custom = try await tools.perform("plan_neighbor_gift_round", argumentsJSON:
            #"{"candidates":["Aster"],"gifted_since":"\#(start.ISO8601Format())"}"#)
        try await journal.recordGift(.init(name: "Aster", gift: "Oats", timing: .instant(now.addingTimeInterval(-60))), in: scope, now: now)
        let given = try await tools.perform("plan_neighbor_gift_round", argumentsJSON: arguments)
        let tomorrow = try await tools.perform("plan_neighbor_gift_round", argumentsJSON:
            #"{"candidates":["Aster"],"for_tomorrow":true,"clock":{"next_reset_at":"\#(reset)","local_timezone":"UTC"}}"#)
        let saved = try await journal.read(scope)
        await local.close()

        XCTAssertTrue(given.contains("Aster · Gift already reported this round."), given)
        XCTAssertTrue(given.contains("Tomorrow’s gifts can be planned now."), given)
        XCTAssertTrue(tomorrow.contains("Planned for after the next reset."), tomorrow)
        XCTAssertFalse(tomorrow.contains("already reported") || tomorrow.contains("Footprints · Gifts"), tomorrow)
        XCTAssertTrue(stale.contains("Recheck Footprints · Gifts for Neighbors · Set 1"), stale)
        XCTAssertTrue(confirmed.contains("Reported open · Footprints · Gifts for Neighbors · Set 1"), confirmed)
        XCTAssertTrue(completed.contains("Reported done · Footprints · Gifts for Neighbors · Set 1"), completed)
        XCTAssertFalse(custom.contains("Footprints · Gifts for Neighbors"), custom)
        XCTAssertEqual(saved.checklist, done)
    }

    func testOneNeighborKeepsThePlayersReserveForReadyGiftsAndCooking() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GiftRoundCatalogue.self]
        let transport = URLSession(configuration: config)
        let neighbors = NeighborGuide(session: transport)
        let recipes = RecipeGuide(session: transport)
        let role = PlanetReading.Role(uid: "7", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let time = "2026-03-08T08:01:00Z"
        let visit = try await neighbors.visit("aster")
        let empty = try await journal.read(scope)
        let oats = try XCTUnwrap(visit.favorites(in: empty).first)
        _ = try await journal.countFavorite(oats, quantity: 3, in: scope, now: try XCTUnwrap(PlanetReading.instant(time)))
        _ = try await journal.recordRecipeBook([.init(uid: role.uid, server: role.server, recipeID: "recipe.19",
                                                     name: "Oat Broth", mark: .learned, observedAt: time)], in: scope)
        let before = try await journal.read(scope)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, recipes: recipes, neighbors: neighbors)
        let tools = try await session.catalogue()
        let name = "plan_neighbor_gift_from_journal"
        let full = try await tools.perform(name, argumentsJSON: #"{"slug":"aster","keep_in_bag":{"material.3":3}}"#)
        let promised = try await tools.perform(name, argumentsJSON: #"{"slug":"aster","keep_in_bag":{"material.3":4}}"#)
        XCTAssertTrue(promised.contains("Oats [material.3] · 3 counted · 1 short of 4 reserved"), promised)
        XCTAssertFalse(promised.contains("Check Oats first."), promised)
        let one = try await tools.perform(name, argumentsJSON: #"{"slug":"aster","keep_in_bag":{"material.3":2}}"#)
        let short = try await tools.perform(name, argumentsJSON: #"{"slug":"cook","learned_only":true,"keep_in_bag":{"material.3":2}}"#)
        let category = try await tools.perform(name, argumentsJSON: #"{"slug":"early","gift_effect":"Joyful Steam","keep_in_bag":{"material.3":2}}"#)
        let spare = try await tools.perform(name, argumentsJSON: #"{"slug":"cook","learned_only":true,"keep_in_bag":{"material.3":1}}"#)
        let offered = try await tools.perform(name, argumentsJSON: #"{"slug":"cook","keep_in_bag":{"material.3":1}}"#)
        XCTAssertTrue(offered.contains("You could cook one of these"), offered)
        XCTAssertTrue(offered.contains("Oat Broth [recipe.19] · Loved · "), offered)
        XCTAssertFalse(offered.contains("check that you know the recipe"), offered)
        XCTAssertFalse(offered.contains("any gift is a test"), offered)
        let unknown = try await tools.perform(name, argumentsJSON: #"{"slug":"quiet"}"#)
        XCTAssertTrue(unknown.contains("any gift is a test"), unknown)
        XCTAssertTrue(unknown.contains("Oat Broth [recipe.19] · reaction unknown · "), unknown)
        let held = try await tools.perform(name, argumentsJSON: #"{"slug":"quiet","keep_in_bag":{"material.3":2}}"#)
        XCTAssertFalse(held.contains("Dishes to try"), held)
        let kept = try await tools.perform(name, argumentsJSON: #"{"slug":"cook","keep_in_bag":{"material.3":2}}"#)
        XCTAssertFalse(kept.contains("You could cook"), kept)
        XCTAssertFalse(one.contains("You could cook"), "A free favorite already answers the question. " + one)
        let guidance = SproutVoice.gameplayInstructions(in: tools)
        XCTAssertTrue(guidance.contains("use plan_neighbor_gift_from_journal. Pass extra reserves in keep_in_bag"))
        for invalid in [#"{"slug":"aster","keep_in_bag":{"material.3":-1}}"#,
                        #"{"slug":"aster","keep_in_bag":{"Oats":1}}"#] {
            do {
                _ = try await tools.perform(name, argumentsJSON: invalid)
                XCTFail("Accepted an invalid reserve")
            } catch {
                XCTAssertTrue(String(describing: error).contains("nonnegative"), String(describing: error))
            }
        }
        await session.close()
        XCTAssertFalse(full.contains("Check Oats first."), full)
        XCTAssertTrue(full.contains("3 × Oats [material.3]"), full)
        XCTAssertTrue(one.contains("Check Oats first."), one)
        for answer in [short, category] {
            XCTAssertTrue(answer.contains("1 unfilled"), answer)
            XCTAssertFalse(answer.contains("Recorded counts cover 1 × Oat Broth."), answer)
        }
        XCTAssertTrue(spare.contains("Recorded counts cover 1 × Oat Broth."), spare)
        let after = try await journal.read(scope)
        XCTAssertEqual(before, after)
    }

    func testNativeRoundKeepsConfirmedNamesAndEarlierRosterWhileACardIsAhead() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GiftRoundCatalogue.self]
        let transport = URLSession(configuration: config)
        let role = PlanetReading.Role(uid: "7", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let now = Date.now
        let later = now.addingTimeInterval(90)
        let future = PlanetReading(role: role, source: "Fixture Planet Card", observedAt: later, counters: [:],
                                   roster: .init(names: ["Brook"], unnamedCount: 0, favorLevels: ["brook": 1]))
        let earlier = PlanetReading(role: role, source: "Fixture Planet Card", observedAt: now.addingTimeInterval(-90),
                                    counters: [:], roster: .init(names: ["Aster"], unnamedCount: 0, favorLevels: ["aster": 2]))
        let neighbors = NeighborGuide(session: transport)
        let recipes = RecipeGuide(session: transport)
        let plan = try await journal.read(scope)
        let waiting = try await neighbors.planGiftRound(card: future, in: plan, recipes: recipes, since: nil, at: now)
        XCTAssertTrue(waiting.stops.isEmpty)
        XCTAssertTrue(waiting.text.contains("Check the roster observation time"), waiting.text)
        let named = try await neighbors.planGiftRound(card: future, in: plan, recipes: recipes, since: nil,
                                                      candidates: ["Aster", "Brook"], lowestFavorFirst: true, at: now)
        XCTAssertEqual(named.stops.map(\.name), ["Aster", "Brook"])
        XCTAssertFalse(named.text.contains("Card favor"), named.text)
        let available = try await neighbors.planGiftRound(card: future, in: plan, recipes: recipes, since: nil, at: later)
        XCTAssertEqual(available.stops.map(\.name), ["Brook"])
        XCTAssertTrue(available.text.contains("Card favor 1"), available.text)

        let local = try await LocalPlanetSession.open(in: scope, readings: [future, earlier], goals: journal,
                                                      recipes: recipes, neighbors: neighbors)
        let tools = try await local.catalogue()
        let report = try await tools.perform("plan_neighbor_gift_round", argumentsJSON: #"{"lowest_favor_first":true}"#)
        await local.close()
        XCTAssertTrue(report.contains("Aster · Card favor 2"), report)
        XCTAssertTrue(report.contains("Check the roster observation time"), report)
        XCTAssertFalse(report.contains("Brook"), report)
    }

    func testNativeGiftRoundWaitsForALaterImportedCount() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GiftRoundCatalogue.self]
        let transport = URLSession(configuration: config)
        let neighbors = NeighborGuide(session: transport)
        let recipes = RecipeGuide(session: transport)
        let role = PlanetReading.Role(uid: "7", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let date = PlanetReading.exportTimestamp(Date.now.addingTimeInterval(90))
        let packet = Data(#"""
        {"format":"petit-player-v3","exported_at":"\#(date)","goals":[],"observations":[],
         "crop_watches":[],"markets":{},"ingredient_counts":[
            {"uid":"7","server":"fixture","item_id":"material.3","quantity":5,"observed_at":"\#(date)"}
         ]}
        """#.utf8)
        let preview = try await journal.previewPortablePlayer(packet, in: scope)
        let plan = try await journal.restore(preview.plan)
        let visits = try await neighbors.rosterVisits(for: ["Aster"])
        let aster = try XCTUnwrap(visits[ReportedVisit.nameKey("Aster")])
        let choice = try XCTUnwrap(aster.favorites(in: plan).first)
        XCTAssertFalse(choice.canSuggest)
        XCTAssertTrue(choice.detail().contains("dated after this plan"))
        _ = try await journal.recordRecipeBook([.init(uid: role.uid, server: role.server, recipeID: "recipe.19",
                                                     name: "Oat Broth", mark: .learned,
                                                     observedAt: "2026-03-01T10:00:00Z")], in: scope)
        let local = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, recipes: recipes, neighbors: neighbors)
        let tools = try await local.catalogue()
        let round = try await tools.perform("plan_neighbor_gift_round", argumentsJSON: #"{"candidates":["Aster","Cook"]}"#)
        await local.close()
        XCTAssertFalse(round.contains("Pack from the bag:"), round)
        XCTAssertFalse(round.contains("Cook 1 × Oat Broth"), round)
        XCTAssertTrue(round.contains("dated after this plan"), round)
        let unchanged = try await journal.read(scope)
        XCTAssertEqual(unchanged.ingredientBag, plan.ingredientBag)
        XCTAssertEqual(unchanged.ingredientBag.first?.quantity, 5)
    }

    func testNativeGiftRoundKeepsAStopOpenUntilAFutureGiftArrives() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GiftRoundCatalogue.self]
        let transport = URLSession(configuration: config)
        let neighbors = NeighborGuide(session: transport)
        let recipes = RecipeGuide(session: transport)
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "7", server: "fixture"))
        let journal = PlayGoalJournal()
        let now = Date.now
        let later = now.addingTimeInterval(86_400)
        let visits = try await neighbors.rosterVisits(for: ["Aster"])
        let aster = try XCTUnwrap(visits[ReportedVisit.nameKey("Aster")])
        let empty = try await journal.read(scope)
        let oats = try XCTUnwrap(aster.favorites(in: empty).first { $0.id == "material.3" })
        _ = try await journal.countFavorite(oats, quantity: 2, in: scope, now: now.addingTimeInterval(-60))
        try await journal.recordGift(.init(name: "Aster", gift: "Oats", timing: .instant(later)), in: scope, now: later)
        let plan = try await journal.read(scope)
        let cutoff = now.addingTimeInterval(-3600)
        let open = try await neighbors.planGiftRound(card: nil, in: plan, recipes: recipes, since: cutoff, candidates: ["Aster"], at: now)
        let done = try await neighbors.planGiftRound(card: nil, in: plan, recipes: recipes, since: cutoff,
                                                     candidates: ["Aster"], at: later.addingTimeInterval(1))

        XCTAssertEqual(open.stops.map(\.name), ["Aster"])
        XCTAssertEqual(open.stops.first?.suggestedGiftName, "Oats", open.text)
        XCTAssertTrue(open.alreadyReported.isEmpty)
        XCTAssertTrue(open.text.contains("Check the recorded gift time"), open.text)
        XCTAssertTrue(done.stops.isEmpty)
        XCTAssertEqual(done.alreadyReported.count, 1)
    }

    func testNativeGiftRoundWaitsForALaterRecipeMark() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GiftRoundCatalogue.self]
        let transport = URLSession(configuration: config)
        let neighbors = NeighborGuide(session: transport)
        let recipes = RecipeGuide(session: transport)
        let role = PlanetReading.Role(uid: "7", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let now = Date.now
        let later = now.addingTimeInterval(90)
        let visits = try await neighbors.rosterVisits(for: ["Aster"])
        let aster = try XCTUnwrap(visits[ReportedVisit.nameKey("Aster")])
        let empty = try await journal.read(scope)
        let oats = try XCTUnwrap(aster.favorites(in: empty).first { $0.id == "material.3" })
        _ = try await journal.countFavorite(oats, quantity: 2, in: scope, now: now)
        _ = try await journal.recordRecipeBook([.init(uid: role.uid, server: role.server, recipeID: "recipe.19",
            name: "Oat Broth", mark: .learned, observedAt: PlanetReading.exportTimestamp(later))], in: scope)
        let local = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, recipes: recipes, neighbors: neighbors)
        let tools = try await local.catalogue()
        let before = try await tools.perform("plan_neighbor_gift_round", argumentsJSON: #"{"candidates":["Cook"]}"#)
        let single = try await tools.perform("plan_neighbor_gift_from_journal", argumentsJSON: #"{"slug":"cook","learned_only":true}"#)
        await local.close()
        let plan = try await journal.read(scope)
        let after = try await neighbors.planGiftRound(card: nil, in: plan, recipes: recipes, since: nil,
                                                      candidates: ["Cook"], at: later.addingTimeInterval(1))

        XCTAssertFalse(before.contains("Cook 1 × Oat Broth"), before)
        XCTAssertFalse(before.contains("Keep 2 × Oats"), before)
        XCTAssertTrue(before.contains("dated after this plan"), before)
        XCTAssertTrue(single.contains("dated after this plan"), single)
        XCTAssertTrue(single.contains("Cooking options from listed favorites · 0 matches"), single)
        XCTAssertTrue(after.text.contains("Cook 1 × Oat Broth"), after.text)
        XCTAssertEqual(plan.recipeBookEntries.first?.mark, .learned)
    }

    func testNativeGiftRoundOffersOneRecountAfterPackingCoveredGifts() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GiftRoundCatalogue.self]
        let transport = URLSession(configuration: config)
        let recipes = RecipeGuide(session: transport)
        let neighbors = NeighborGuide(session: transport)
        let role = PlanetReading.Role(uid: "7", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let counted = try XCTUnwrap(PlanetReading.instant("2026-03-07T08:00:00Z"))
        let cutoff = try XCTUnwrap(PlanetReading.instant("2026-03-08T08:00:00Z"))
        let visits = try await neighbors.rosterVisits(for: ["Apiary", "Aster"])
        let snapshot = try await journal.read(scope)
        let favorites = visits.values.flatMap { $0.favorites(in: snapshot) }
        for id in ["material.1", "material.3", "material.9"] {
            let favorite = try XCTUnwrap(favorites.first { $0.id == id })
            _ = try await journal.countFavorite(favorite, quantity: id == "material.3" ? 2 : 1, in: scope, now: counted)
        }
        _ = try await journal.recordRecipeBook([.init(uid: role.uid, server: role.server, recipeID: "recipe.19",
                                                     name: "Oat Broth", mark: .learned, observedAt: PlanetReading.exportTimestamp(counted))], in: scope)
        try await journal.recordGift(.init(name: "Apiary", gift: "Dried Pear", timing: .instant(counted.addingTimeInterval(60))), in: scope)
        try await journal.recordGift(.init(name: "Mallow", gift: "Other gift", timing: .day(date: "2026-03-08", timeZone: "UTC")), in: scope)
        let saved = try await journal.read(scope)
        let names = ["Fern", "Linden", "Mallow", "Brook", "Late"]
        let local = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, recipes: recipes, neighbors: neighbors)
        let tools = try await local.catalogue()
        let ready = try await tools.perform("plan_neighbor_gift_round", argumentsJSON:
            #"{"gifted_since":"2026-03-08T08:00:00Z","candidates":["Fern","Linden","Mallow","Brook","Late"]}"#)
        let held = try await tools.perform("plan_neighbor_gift_round", argumentsJSON:
            #"{"gifted_since":"2026-03-08T08:00:00Z","candidates":["Fern","Linden","Mallow","Brook","Late"],"keep_in_bag":{"material.3":1}}"#)
        let lock = try CookingReport.decodeReport(["report_id": "pot-locked", "observed_at": PlanetReading.exportTimestamp(cutoff),
                                                   "locked_cookware": ["Cooking Pot"]])
        _ = try await journal.recordCooking(lock, in: scope)
        let locked = try await tools.perform("plan_neighbor_gift_round", argumentsJSON:
            #"{"gifted_since":"2026-03-08T08:00:00Z","candidates":["Fern","Linden"]}"#)
        await local.close()
        let native = try await neighbors.planGiftRound(card: nil, in: saved, recipes: recipes, since: cutoff, candidates: names)

        XCTAssertEqual(native.text, ready)
        XCTAssertTrue(ready.contains("Fern\nCook 1 × Oat Broth"), ready)
        XCTAssertTrue(ready.contains("Linden\nRecount Dried Pear [material.9]"), ready)
        XCTAssertTrue(ready.contains("Bring Shared Button"), ready)
        XCTAssertEqual(ready.components(separatedBy: "Recount Dried Pear [material.9]").count, 2, ready)
        XCTAssertFalse(ready.contains("Late\nCook"), ready)
        // Late's loved Oat Broth needs the Oats Fern's dish already uses. It is still named, with the competing stop.
        XCTAssertTrue(ready.contains("Late\nCould cook 1 × Oat Broth [recipe.19] · learned recipe · Listed loved gift."), ready)
        XCTAssertTrue(ready.contains("Competes for ingredients with the dish for Fern."), ready)
        XCTAssertNil(native.stops.first { $0.name == "Late" }?.suggestedGiftName)
        XCTAssertEqual(native.stops.first { $0.name == "Fern" }?.suggestedGiftName, "Oat Broth")
        XCTAssertNil(native.stops.first { $0.name == "Linden" }?.suggestedGiftName)
        XCTAssertEqual(native.needsGiftCheck.map(\.name), ["Mallow"])
        XCTAssertTrue(held.contains("Fern\nRecount Dried Pear [material.9]"), held)
        XCTAssertFalse(held.contains("Cook 1 × Oat Broth"), held)
        XCTAssertEqual(held.components(separatedBy: "Recount Dried Pear [material.9]").count, 2, held)
        XCTAssertTrue(locked.contains("Fern\nRecount Dried Pear [material.9]"), locked)
        XCTAssertTrue(locked.contains("Unlock the Cooking Pot before cooking."), locked)
        XCTAssertFalse(locked.contains("Cook 1 × Oat Broth"), locked)
        let after = try await journal.read(scope)
        XCTAssertEqual(after.ingredientBag, saved.ingredientBag)
        XCTAssertEqual(after.giftReports, saved.giftReports)
    }

    func testGiftRoundUsesConfirmedMemoAlongsideCatalogueAndStillPlansTheGift() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GiftRoundCatalogue.self]
        let transport = URLSession(configuration: config)
        let role = PlanetReading.Role(uid: "7", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let now = try XCTUnwrap(PlanetReading.instant("2026-03-07T08:00:00Z"))
        let card = PlanetReading(role: role, source: "Fixture Planet Card", observedAt: now, counters: [:],
                                 roster: .init(names: ["Brook"], unnamedCount: 0, favorLevels: ["brook": 2]))
        let journal = PlayGoalJournal()
        let memo = NeighborRequest(neighbor: "Brook", title: "The borrowed bell", objective: "Bring the bell back to Brook",
                                   kind: .bondMemo, status: .open, source: .playerReport)
        _ = try await journal.recordNeighborRequest(memo, goalID: UUID(), in: scope, now: now)
        try await journal.saveBond(.init(neighbor: "Brook", bondLevel: 2, source: .playerReport,
                                         observedAt: "2026-03-07T08:00:00Z"), in: scope)
        let bag = #"""
        {"format":"petit-player-v3","exported_at":"2026-03-07T08:00:00Z","goals":[],"observations":[],"markets":{},"crop_watches":[],
         "ingredient_counts":[{"uid":"7","server":"fixture","item_id":"material.1","quantity":1,"observed_at":"2026-03-07T08:00:00Z"}]}
        """#
        let preview = try await journal.previewPortablePlayer(Data(bag.utf8), in: scope)
        _ = try await journal.restore(preview.plan)
        let plan = try await journal.read(scope)
        let round = try await NeighborGuide(session: transport).planGiftRound(card: card, in: plan,
            recipes: RecipeGuide(session: transport), since: now)
        let stop = try XCTUnwrap(round.stops.first)
        XCTAssertEqual(stop.suggestedGiftName, "Shared Button")
        XCTAssertTrue(stop.lines.contains { $0.contains("Your saved Bond Memo · The borrowed bell") })
        XCTAssertTrue(stop.lines.contains { $0.contains("Next listed Bond Memo: Ring the garden bell") })
    }

    func testNativeGiftRoundSharesStockAcrossStopsAndKeepsGiftTimingSeparate() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GiftRoundCatalogue.self]
        let transport = URLSession(configuration: config)
        let role = PlanetReading.Role(uid: "7", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let counted = "2026-03-07T08:00:00Z"
        let card = PlanetReading(role: role, source: "Fixture Planet Card", observedAt: try XCTUnwrap(PlanetReading.instant(counted)),
                                 counters: [:], roster: .init(names: ["Apiary", "Brook", "Cook", "Early", "Late", "Done", "Overlap"],
                                                            unnamedCount: 1, favorLevels: ["brook": 2]))
        let journal = PlayGoalJournal()
        let bag = #"""
        {"format":"petit-player-v3","exported_at":"\#(counted)","goals":[],"observations":[],"markets":{},"crop_watches":[],
          "ingredient_counts":[
            {"uid":"7","server":"fixture","item_id":"material.1","quantity":2,"observed_at":"\#(counted)"},
            {"uid":"7","server":"fixture","item_id":"material.2","quantity":1,"observed_at":"\#(counted)"},
            {"uid":"7","server":"fixture","item_id":"material.3","quantity":3,"observed_at":"\#(counted)"},
            {"uid":"7","server":"fixture","item_id":"material.9","quantity":4,"observed_at":"\#(counted)"}
          ]}
        """#
        let preview = try await journal.previewPortablePlayer(Data(bag.utf8), in: scope)
        _ = try await journal.restore(preview.plan)
        _ = try await journal.recordRecipeBook([.init(uid: role.uid, server: role.server, recipeID: "recipe.19",
                                                     name: "Oat Broth", mark: .learned, observedAt: counted)], in: scope)
        try await journal.recordGift(.init(name: "Apiary", gift: "Dried Pear", timing: .instant(
            try XCTUnwrap(PlanetReading.instant("2026-03-07T09:00:00Z")))), in: scope)
        try await journal.recordGift(.init(name: "Done", gift: "Something else", timing: .instant(
            try XCTUnwrap(PlanetReading.instant("2026-03-08T09:00:00Z")))), in: scope)
        try await journal.recordGift(.init(name: "Overlap", gift: "Other dish",
                                          timing: .day(date: "2026-03-08", timeZone: "UTC")), in: scope)
        _ = try await journal.setVisited(true, name: "Brook", in: scope)
        let recipes = RecipeGuide(session: transport)
        let neighbors = NeighborGuide(session: transport)
        let opened = try await LocalPlanetSession.open(in: scope, readings: [card], goals: journal,
                                                       recipes: recipes, neighbors: neighbors)
        let tools = try await opened.catalogue()
        let report = try await tools.perform("plan_neighbor_gift_round", argumentsJSON:
            #"{"gifted_since":"2026-03-08T08:00:00Z","keep_in_bag":{"material.1":1,"material.3":1},"lowest_favor_first":true}"#)
        XCTAssertTrue(report.contains("Saved roster · Fixture Planet Card"), report)
        XCTAssertTrue(report.contains("The roster predates this gift round"), report)
        XCTAssertTrue(report.contains("1 entry had no name"), report)
        XCTAssertTrue(report.contains("Done · Gift already reported"), report)
        XCTAssertTrue(report.contains("Overlap\nA date-only report overlaps"), report)
        XCTAssertTrue(report.contains("Recount before using: Dried Pear"), report)
        XCTAssertTrue(report.contains("Brook · Card favor 2\nBring Shared Button"), report)
        XCTAssertFalse(report.contains("Next listed Bond Memo: Ring the garden bell"), report)
        XCTAssertFalse(report.contains("Not Brook's Memo"), report)
        XCTAssertTrue(report.contains("Bring Pocket Bell"), report)
        XCTAssertTrue(report.contains("Cook\nCook 1 × Oat Broth"), report)
        // Cook's Oat Broth uses the two Oats left after keep_in_bag. Late's loved Oat Broth is named with that competition.
        XCTAssertTrue(report.contains("Late\nCould cook 1 × Oat Broth"), report)
        XCTAssertTrue(report.contains("Competes for ingredients with the dish for Cook."), report)
        XCTAssertFalse(report.contains("2 × Shared Button"), report)
        let cutoff = try XCTUnwrap(PlanetReading.instant("2026-03-08T08:00:00Z"))
        let native = try await neighbors.planGiftRound(card: card, in: journal.read(scope), recipes: recipes, since: cutoff,
                                                       lowestFavorFirst: true, keeping: ["material.1": 1, "material.3": 1])
        XCTAssertEqual(native.text, report)
        XCTAssertTrue(native.summary.contains { $0.contains("Some bag counts predate this round") })
        XCTAssertEqual(native.stops.first?.visit?.neighbor.slug, "brook")
        XCTAssertEqual(native.stops.first?.suggestedGiftName, "Shared Button")
        XCTAssertEqual(native.alreadyReported.count, 1)
        XCTAssertEqual(native.needsGiftCheck.map(\.name), ["Overlap"])
        // The card carries the same allocation as rows. It is never read back out of the words.
        let slip = try XCTUnwrap(native.card)
        let stopRows = try XCTUnwrap(slip.sections.first { $0.heading == "Stops" }).rows
        XCTAssertEqual(stopRows.first?.title, "Brook · Card favor 2")
        XCTAssertEqual(stopRows.first?.mark, AnswerCard.Mark.ready)
        XCTAssertTrue(stopRows.first?.details.first?.text.hasPrefix("Bring Shared Button") == true, "\(stopRows)")
        let cook = try XCTUnwrap(stopRows.first { $0.title == "Cook" })
        XCTAssertEqual(cook.mark, AnswerCard.Mark.ready)
        XCTAssertTrue(cook.details.first?.text.hasPrefix("Cook 1 × Oat Broth") == true, "\(cook)")
        XCTAssertEqual(slip.sections.first { $0.heading == "Check these reports first" }?.rows.map(\.title), ["Overlap"])
        XCTAssertEqual(slip.sections.first { $0.heading == "Check these reports first" }?.rows.map(\.mark), [AnswerCard.Mark.check])
        XCTAssertEqual(slip.sections.first { $0.heading == "Already given this round" }?.rows.map(\.title), ["Done"])
        XCTAssertTrue(slip.cautions.contains { $0.contains("The roster predates this gift round") }, "\(slip.cautions)")
        XCTAssertTrue(slip.cautions.contains { $0.hasPrefix("Recount before using: Dried Pear") }, "\(slip.cautions)")
        XCTAssertEqual(slip.evidence.first, AnswerCard.Evidence("Roster · Fixture Planet Card", card.observedAt))
        XCTAssertTrue(slip.evidence.contains(AnswerCard.Evidence("Gift reports checked since", cutoff)))
        XCTAssertEqual(slip.actions, [.openGifts, .countBag])
        let reply = try await tools.reply("plan_neighbor_gift_round", argumentsJSON:
            #"{"gifted_since":"2026-03-08T08:00:00Z","keep_in_bag":{"material.1":1,"material.3":1},"lowest_favor_first":true}"#)
        XCTAssertEqual(reply.text, report)
        XCTAssertEqual(reply.cards, [slip])
        let explicit = try await tools.perform("plan_neighbor_gift_round", argumentsJSON: #"{"candidates":["Early","Cook"]}"#)
        // Early has only a category clue. Its dish keeps that caution and names the stop it competes with.
        XCTAssertTrue(explicit.contains("Early\nPossible cook after confirming the gift: 1 × Oat Broth"), explicit)
        XCTAssertTrue(explicit.contains("Category clue (stews) · individual reaction unknown.\nCompetes for ingredients with the dish for Cook."), explicit)
        XCTAssertTrue(explicit.contains("Cook\nCook 1 × Oat Broth"), explicit)
        let staff = try await tools.perform("plan_neighbor_gift_round", argumentsJSON: #"{"candidates":["Keeper"]}"#)
        XCTAssertTrue(staff.contains("Gift tastes: None in the game data."), staff)
        XCTAssertFalse(staff.contains("No individual favorites listed."), staff)
        let category = try await tools.perform("plan_neighbor_gift_round", argumentsJSON: #"{"candidates":["Early"]}"#)
        XCTAssertTrue(category.contains("Possible cook after confirming the gift: 1 × Oat Broth"), category)
        XCTAssertTrue(category.contains("Category clue (stews) · individual reaction unknown"), category)
        let fruit = try await tools.perform("plan_neighbor_gift_round", argumentsJSON: #"{"candidates":["Tika"]}"#)
        XCTAssertTrue(fruit.contains("Possible cook after confirming the gift: 1 × Oat Broth"), fruit)
        XCTAssertTrue(fruit.contains("Category clue (fruit dishes) · individual reaction unknown"), fruit)
        let after = try await journal.read(scope)
        XCTAssertEqual(after.ingredientBag.map(\.quantity).sorted(), [1, 2, 3, 4])
        XCTAssertEqual(after.giftReports.count, 3)
        XCTAssertEqual(after.visits.map(\.name), ["Brook"])
        var goal = PlayGoal(title: "Save a bowl for the order")
        goal.recipe = SavedRecipe(try await recipes.recipe("oat-broth"))
        _ = try await journal.save(goal, in: scope)
        let held = try await tools.perform("plan_neighbor_gift_round", argumentsJSON: #"{"candidates":["Cook"]}"#)
        XCTAssertTrue(held.contains("Held outside this round: 2 × material.3"), held)
        XCTAssertTrue(held.contains("Cook\nNo gift confirmed"), held)
        let oneStop = try await tools.perform("plan_neighbor_gift_from_journal", argumentsJSON:
            #"{"slug":"cook","include_cooking":true}"#)
        XCTAssertTrue(oneStop.contains("Held outside this visit: 2 × material.3"), oneStop)
        XCTAssertTrue(oneStop.contains("1 unfilled"), oneStop)
        let reserved = try await tools.perform("plan_neighbor_gift_from_journal", argumentsJSON:
            #"{"slug":"aster","keep_in_bag":{"material.3":1}}"#)
        XCTAssertFalse(reserved.contains("Check Oats first."), reserved)
        XCTAssertTrue(reserved.contains("Keep this stack for Oat Broth."), reserved)
        try await journal.recordGift(.init(name: "Apiary", gift: "Pocket Bell", timing: .instant(cutoff.addingTimeInterval(60))), in: scope)
        let updated = try await journal.read(scope)
        let replanned = try await neighbors.planGiftRound(card: card, in: updated, recipes: recipes, since: cutoff)
        XCTAssertFalse(replanned.stops.contains { $0.name == "Apiary" })
        XCTAssertTrue(replanned.alreadyReported.contains { $0.contains("Apiary · Gift already reported") })
        XCTAssertEqual(updated.visits.map(\.name), ["Brook"])
        XCTAssertEqual(updated.ingredientBag.map(\.quantity).sorted(), [1, 2, 3, 4])
        await opened.close()
    }

    func testNativeGiftChecksUseOnlyStockLeftAfterThePlannedStops() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GiftRoundCatalogue.self]
        let transport = URLSession(configuration: config)
        let neighbors = NeighborGuide(session: transport)
        let recipes = RecipeGuide(session: transport)
        let role = PlanetReading.Role(uid: "7", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let cutoff = try XCTUnwrap(PlanetReading.instant("2026-03-08T08:00:00Z"))
        let countedAt = cutoff.addingTimeInterval(60)
        let journal = PlayGoalJournal()
        _ = try await journal.recordRecipeBook([.init(uid: role.uid, server: role.server, recipeID: "recipe.19",
                                                     name: "Oat Broth", mark: .learned,
                                                     observedAt: PlanetReading.exportTimestamp(cutoff))], in: scope)
        for name in ["Aster", "Late"] {
            try await journal.recordGift(.init(name: name, gift: "A different gift",
                                              timing: .day(date: "2026-03-08", timeZone: "UTC")), in: scope)
        }
        let visits = try await neighbors.rosterVisits(for: ["Aster"])
        let aster = try XCTUnwrap(visits[ReportedVisit.nameKey("Aster")])

        let local = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, recipes: recipes, neighbors: neighbors)
        let tools = try await local.catalogue()
        for quantity in [2, 3, 5] {
            let before = try await journal.read(scope)
            let oats = try XCTUnwrap(aster.favorites(in: before).first)
            let saved = try await journal.countFavorite(oats, quantity: quantity, in: scope, now: countedAt)
            let native = try await neighbors.planGiftRound(card: nil, in: saved, recipes: recipes, since: cutoff,
                                                          candidates: ["Cook", "Aster", "Late"])
            let reply = try await tools.perform("plan_neighbor_gift_round", argumentsJSON: #"""
            {"gifted_since":"2026-03-08T08:00:00Z","candidates":["Cook","Aster","Late"]}
            """#)
            let after = try await journal.read(scope)

            XCTAssertEqual(native.stops.map(\.suggestedGiftName), ["Oat Broth"])
            XCTAssertEqual(reply, native.text)
            XCTAssertFalse(reply.contains("Pack from the bag"), reply)
            XCTAssertEqual(reply.contains("If a gift is still needed, bring Oats"), quantity >= 3, reply)
            XCTAssertEqual(reply.contains("If a gift is still needed, consider cooking 1 × Oat Broth"), quantity == 5, reply)
            XCTAssertEqual(after, saved)
        }
        await local.close()
    }

    func testNativeGiftRoundOffersAVariedChoiceAndASurplusSwap() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GiftRoundCatalogue.self]
        let transport = URLSession(configuration: config)
        let role = PlanetReading.Role(uid: "7", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let packet = #"""
        {"format":"petit-player-v3","exported_at":"2026-03-08T10:00:00Z","goals":[],"observations":[],"markets":{},"crop_watches":[],
          "ingredient_counts":[
            {"uid":"7","server":"fixture","item_id":"material.1","quantity":2,"observed_at":"2026-03-08T10:00:00Z"},
            {"uid":"7","server":"fixture","item_id":"material.2","quantity":3,"observed_at":"2026-03-08T10:00:00Z"},
            {"uid":"7","server":"fixture","item_id":"material.9","quantity":4,"observed_at":"2026-03-08T10:00:00Z"}
          ]}
        """#
        let preview = try await journal.previewPortablePlayer(Data(packet.utf8), in: scope)
        _ = try await journal.restore(preview.plan)
        try await journal.recordGift(.init(name: "Apiary", gift: "Dried Pear", timing: .instant(
            try XCTUnwrap(PlanetReading.instant("2026-03-07T09:00:00Z")))), in: scope)
        let neighbors = NeighborGuide(session: transport)
        let local = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal,
                                                      recipes: RecipeGuide(session: transport), neighbors: neighbors)
        let tools = try await local.catalogue()
        let answer = try await tools.perform("plan_neighbor_gift_round", argumentsJSON:
            #"{"candidates":["Apiary"],"gifted_since":"2026-03-08T00:00:00Z"}"#)
        XCTAssertTrue(answer.contains("Bring Pocket Bell"), answer)
        XCTAssertTrue(answer.contains("Surplus-first swap: Dried Pear · 4 usable here · possible repeat"), answer)
        XCTAssertTrue(answer.contains("Affordable spare favorite: Shared Button · listed loved · normal sale value forgone 1 Dough · 1 left after this swap."), answer)
        XCTAssertFalse(answer.contains("Recount before using"), answer)
        // The catalogue language and the language of the app's prose are separate.
        let germanCopy = PlayerPassage(identifier: "de", locale: Locale(identifier: "de_DE"))
        let saved = try await journal.read(scope)
        let translatedRound = try await neighbors.planGiftRound(
            card: nil, in: saved, recipes: RecipeGuide(session: transport),
            since: PlanetReading.instant("2026-03-08T00:00:00Z"), candidates: ["Apiary"],
            language: "deu", copy: .passage(germanCopy))
        let german = translatedRound.text
        XCTAssertTrue(german.contains("Günstiger Vorratsfavorit: Shared Button · laut Katalog: liebt es · entgangener normaler Verkaufserlös: 1 Moneten · danach noch 1 übrig."), german)
        let now = Date.now
        try await journal.recordGift(.init(name: "Apiary", gift: "Pocket Bell", timing: .instant(
            now.addingTimeInterval(-60 * 60))), in: scope)
        let reset = now.addingTimeInterval(22 * 60 * 60).ISO8601Format()
        let current = try await tools.perform("plan_neighbor_gift_round", argumentsJSON:
            #"{"candidates":["Apiary"],"clock":{"next_reset_at":"\#(reset)","local_timezone":"UTC"}}"#)
        XCTAssertTrue(current.contains("reported reset"), current)
        XCTAssertTrue(current.contains("Apiary · Gift already reported"), current)
        await local.close()
    }

    func testNativeGiftRoundKeepsGradeChecksOutOfTheSharedPackingBudget() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GiftRoundCatalogue.self]
        let transport = URLSession(configuration: config)
        let recipes = RecipeGuide(session: transport)
        let neighbors = NeighborGuide(session: transport)
        let role = PlanetReading.Role(uid: "7", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let observedAt = "2026-03-08T08:01:00Z"
        let time = try XCTUnwrap(PlanetReading.instant(observedAt))
        _ = try await journal.recordRecipeBook([
            .init(uid: role.uid, server: role.server, recipeID: "recipe.19", name: "Oat Broth", mark: .learned, observedAt: observedAt),
            .init(uid: role.uid, server: role.server, recipeID: "recipe.20", name: "Garden Broth 20", mark: .learned, observedAt: observedAt),
            .init(uid: role.uid, server: role.server, recipeID: "recipe.21", name: "Garden Broth 21", mark: .learned, observedAt: observedAt),
        ], in: scope)
        let visits = try await neighbors.rosterVisits(for: ["Aster", "Miller"])
        let aster = try XCTUnwrap(visits[ReportedVisit.nameKey("Aster")])
        let miller = try XCTUnwrap(visits[ReportedVisit.nameKey("Miller")])
        let snapshot = try await journal.read(scope)
        let oats = try XCTUnwrap(aster.favorites(in: snapshot).first { $0.id == "material.3" })
        let withOats = try await journal.countFavorite(oats, quantity: 2, in: scope, now: time)
        let barley = try XCTUnwrap(miller.favorites(in: withOats).first { $0.id == "material.4" })
        let saved = try await journal.countFavorite(barley, quantity: 1, in: scope, now: time)
        let local = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, recipes: recipes, neighbors: neighbors)
        let tools = try await local.catalogue()
        let report = try await tools.perform("plan_neighbor_gift_round", argumentsJSON:
            #"{"gifted_since":"2026-03-08T08:00:00Z","candidates":["Baker","Cook","Dyer"]}"#)
        let native = try await neighbors.planGiftRound(card: nil, in: saved, recipes: recipes, since: time.addingTimeInterval(-60),
                                                       candidates: ["Baker", "Cook", "Dyer"])
        let lock = try CookingReport.decodeReport(["report_id": "pot-lock", "observed_at": observedAt,
                                                   "locked_cookware": ["Cooking Pot"]])
        _ = try await journal.recordCooking(lock, in: scope)
        let later = try CookingReport.decodeReport(["report_id": "later-pot",
            "observed_at": PlanetReading.exportTimestamp(Date.now.addingTimeInterval(90)), "cookware": ["Cooking Pot"]])
        _ = try await journal.recordCooking(later, in: scope)
        let locked = try await tools.perform("plan_neighbor_gift_round", argumentsJSON:
            #"{"gifted_since":"2026-03-08T08:00:00Z","candidates":["Cook","Dyer"]}"#)
        let single = try await tools.perform("plan_neighbor_gift_from_journal", argumentsJSON:
            #"{"slug":"cook","learned_only":true}"#)
        let category = try await tools.perform("plan_neighbor_gift_from_journal", argumentsJSON:
            #"{"slug":"early","gift_effect":"Joyful Steam"}"#)
        let unlockTime = PlanetReading.exportTimestamp(time.addingTimeInterval(60))
        let unlock = try CookingReport.decodeReport(["report_id": "pot-unlock", "observed_at": unlockTime,
                                                     "cookware": ["Cooking Pot"]])
        _ = try await journal.recordCooking(unlock, in: scope)
        let unlocked = try await tools.perform("plan_neighbor_gift_round", argumentsJSON:
            #"{"gifted_since":"2026-03-08T08:00:00Z","candidates":["Cook","Dyer"]}"#)
        let available = try await tools.perform("plan_neighbor_gift_from_journal", argumentsJSON:
            #"{"slug":"cook","learned_only":true}"#)
        await local.close()

        XCTAssertTrue(report.contains("Check the ingredient grades before cooking Garden Broth 20"), report)
        XCTAssertTrue(report.contains("Grain · rare grade"), report)
        XCTAssertTrue(report.contains("Cook\nCook 1 × Oat Broth"), report)
        XCTAssertTrue(report.contains("Dyer\nCook 1 × Garden Broth 21"), report)
        XCTAssertTrue(report.contains("Keep 1 × Plump Barley [material.4]"), report)
        XCTAssertFalse(report.contains("Cook 1 × Garden Broth 20"), report)
        XCTAssertNil(native.stops.first { $0.name == "Baker" }?.suggestedGiftName)
        XCTAssertEqual(native.text, report)
        XCTAssertTrue(locked.contains("later-pot"), locked)
        XCTAssertTrue(locked.contains("Unlock the Cooking Pot before cooking."), locked)
        XCTAssertFalse(locked.contains("Cook 1 × Oat Broth"), locked)
        XCTAssertFalse(locked.contains("Keep 2 × Oats"), locked)
        XCTAssertTrue(locked.contains("Dyer\nCook 1 × Garden Broth 21"), locked)
        XCTAssertTrue(unlocked.contains("Cook 1 × Oat Broth"), unlocked)
        for answer in [single, category] {
            XCTAssertTrue(answer.contains("Unlock the Cooking Pot before cooking."), answer)
            XCTAssertTrue(answer.contains("pot-lock"), answer)
        }
        XCTAssertFalse(available.contains("Unlock the Cooking Pot"), available)
        XCTAssertTrue(available.contains("Oat Broth"), available)
        let after = try await journal.read(scope)
        XCTAssertEqual(after.ingredientBag, saved.ingredientBag)
        XCTAssertEqual(Set(after.cookingReports.map(\.reportID)), ["pot-lock", "later-pot", "pot-unlock"])
    }

    func testPublicWardrobeGuideDistinguishesARealGiftFromChangingAppearance() async throws {
        let guides = try await LocalPlanetSession.openGuides()
        let tools = try await guides.catalogue()
        let clothing = try await tools.perform("get_neighbor_wardrobe_guide", argumentsJSON: #"{"topic":"clothing_gifts"}"#)
        let outfit = try await tools.perform("get_neighbor_wardrobe_guide", argumentsJSON: #"{"topic":"outfit_suggestions"}"#)
        let dye = try await tools.perform("get_neighbor_wardrobe_guide", argumentsJSON: #"{"topic":"dye"}"#)
        XCTAssertTrue(clothing.contains("clothing tab in the daily gift interaction"), clothing)
        XCTAssertTrue(outfit.contains("Bond 5"), outfit)
        XCTAssertTrue(dye.contains("fixed color variants"), dye)
        XCTAssertFalse(tools.contains("plan_neighbor_gift_round"))
        await guides.close()
    }

    func testAGiftFromTheBagNamesSpareStacksWithALikedTrait() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GiftRoundCatalogue.self]
        let transport = URLSession(configuration: config)
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "7", server: "fixture"))
        _ = try await journal.recordCrops([(itemID: "forage.71", name: "Sample Root", quantity: 6),
                                           (itemID: "forage.72", name: "Sample Beet", quantity: 3)], in: scope)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal,
                                                        recipes: RecipeGuide(session: transport), neighbors: NeighborGuide(session: transport))
        let tools = try await session.catalogue()
        let gift = try await tools.perform("plan_neighbor_gift_from_journal", argumentsJSON: #"{"slug":"sunny","keep_in_bag":{"forage.71":2}}"#)
        XCTAssertTrue(gift.contains("Spare in your bag with a trait they like · reaction unknown"), gift)
        XCTAssertTrue(gift.contains("Sample Root [forage.71] · may like yellow (counts as Yellow Vegetable) · 4 spare of 6 counted"), gift)
        XCTAssertFalse(gift.contains("Sample Beet [forage.72] · may like"), gift)
        let held = try await tools.perform("plan_neighbor_gift_from_journal", argumentsJSON: #"{"slug":"sunny","keep_in_bag":{"forage.71":6}}"#)
        XCTAssertFalse(held.contains("may like yellow"), held)
        let quiet = try await tools.perform("plan_neighbor_gift_from_journal", argumentsJSON: #"{"slug":"aster"}"#)
        XCTAssertFalse(quiet.contains("with a trait they like"), quiet)
        await session.close()
    }

    func testNativeGiftCookingPagesKeepGiftedEffectsSeparateFromEating() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GiftRoundCatalogue.self]
        let transport = URLSession(configuration: config)
        let role = PlanetReading.Role(uid: "7", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let local = try await LocalPlanetSession.open(in: scope, readings: [], goals: PlayGoalJournal(),
                                                      recipes: RecipeGuide(session: transport), neighbors: NeighborGuide(session: transport))
        let tools = try await local.catalogue()
        let first = try await tools.perform("plan_neighbor_gift_from_journal", argumentsJSON: #"{"slug":"early","include_cooking":true}"#)
        XCTAssertTrue(first.contains("Category-based alternatives · 6 matches"), first)
        XCTAssertTrue(first.contains("category_cooking_offset=5"), first)
        XCTAssertFalse(first.contains("Oat Broth"), first)
        let second = try await tools.perform("plan_neighbor_gift_from_journal", argumentsJSON:
            #"{"slug":"early","include_cooking":true,"category_cooking_offset":5}"#)
        XCTAssertTrue(second.contains("Oat Broth"), second)
        XCTAssertFalse(second.contains("Next category alternatives"), second)
        let effect = try await tools.perform("plan_neighbor_gift_from_journal", argumentsJSON: #"{"slug":"early","gift_effect":"Joyful Steam"}"#)
        XCTAssertTrue(effect.contains("Category-based alternatives · 1 matches"), effect)
        XCTAssertTrue(effect.contains("Joyful Steam · When gifted"), effect)
        XCTAssertFalse(effect.contains("Garden Broth 20"), effect)
        await local.close()
    }
}
