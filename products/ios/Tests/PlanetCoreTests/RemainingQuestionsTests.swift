import Foundation
@testable import PlanetCore
import PlanetTools
import XCTest

/// A synthetic catalogue for the questions Sprout used to send to the servers. Any other request fails,
/// so a name the player typed can never reach the source.
private final class RemainingCatalogue: URLProtocol, @unchecked Sendable {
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
        var status = 200
        let body: String
        switch route {
        case "/v1/datasets/crop-grades?langs=eng":
            body = #"""
            {"sections":[{"id":"crops","rows":[
              {"crop":{"eng":"Sunbean"},"seed":[{"name":{"eng":"Sun seeds"}}],"stages":2,"seed_price":7,"limit":4},
              {"crop":{"eng":"Wheat"},"seed":[{"name":{"eng":"Wheat Seeds"}}],"seed_price":2,"limit":9}]}]}
            """#
        case "/v1/search-index?lang=deu&langs=deu%2Ceng", "/v1/search-index?lang=deu&langs=deu,eng", "/v1/search-index?lang=deu&langs=deu":
            body = #"""
            [{"id":"critter.4","kind":"critter","name":"Flussfisch"},
             {"id":"critter.5","kind":"critter","name":"Sonnenfisch"}]
            """#
        case "/v1/critter?langs=eng":
            body = #"""
            [{"id":"critter.4","category":"fish","name":{"eng":"River Fish"}},
             {"id":"critter.5","category":"fish","name":{"eng":"Sun Fish"}}]
            """#
        case "/v1/datasets/omnidex?langs=eng":
            body = #"{"sections":[{"id":"collection-milestones","rows":[{"category":{"eng":"Dishes"},"count":5},{"category":{"eng":"Fish"},"count":65}]}]}"#
        case "/v1/search-index?lang=eng&langs=eng":
            body = #"""
            [{"id":"item.10","kind":"item","name":"Glow Moss","slug":"glow-moss"},
             {"id":"item.11","kind":"item","name":"Fixture Bark","alt":"Bark"},
             {"id":"item.12","kind":"item","name":"Twin Reed"},
             {"id":"furniture.12","kind":"furniture","name":"Twin Reed"},
             {"id":"recipe.9","kind":"recipe","name":"Moss Tart","slug":"moss-tart"},
             {"id":"critter.4","kind":"critter","name":"River Fish"},
             {"id":"critter.5","kind":"critter","name":"Sun Fish"},
             {"id":"critter.3","kind":"critter","name":"Sample Moth","slug":"sample-moth","catalogNo":42}]
            """#
        case "/v1/recipe?langs=eng":
            body = #"[{"id":"recipe.10","slug":"berry-pie","name":{"eng":"Berry Pie"}},{"id":"recipe.11","slug":"tea","name":{"eng":"Tea"}}]"#
        case "/v1/recipe/berry-pie?langs=eng":
            body = #"""
            {"id":"recipe.10","slug":"berry-pie","name":{"eng":"Berry Pie"},"dish":{"slots":[
              {"label":{"eng":"Berries"},"qty":2,"options":[{"fits":[{"id":"item.10","name":{"eng":"Glow Moss"}}]}]}]}}
            """#
        case "/v1/recipe/tea?langs=eng":
            body = #"""
            {"id":"recipe.11","slug":"tea","name":{"eng":"Tea"},"dish":{"slots":[
              {"label":{"eng":"Bark"},"qty":1,"options":[{"fits":[{"id":"item.11","name":{"eng":"Fixture Bark"}}]}]}]}}
            """#
        case "/v1/datasets/cooking?langs=eng":
            body = #"""
            {"sections":[{"id":"chef-levels","rows":[
              {"level":4,"requirement":"Current requirement","unlocks":"Current unlock"},
              {"level":5,"requirement":"Next requirement","unlocks":"Next unlock"},
              {"level":7,"unlocks":"Later unlock"}]},
             {"id":"dishes","rows":[{"chef":1,"cookware":{"eng":"Oven"},"dish":[
              {"ref":"recipe.9","name":{"eng":"Moss Tart"}},{"ref":"recipe.10","name":{"eng":"Berry Pie"}},
              {"ref":"recipe.11","name":{"eng":"Tea"}}]}]}]}
            """#
        case "/v1/critter/sample-moth?langs=eng":
            body = #"{"id":"critter.3","kind":"critter","slug":"sample-moth","name":{"eng":"Sample Moth"},"sellPrice":{"value":12}}"#
        case "/v1/critter/gone?langs=eng":
            status = 404
            body = "{}"
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.resourceUnavailable))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

/// The same synthetic evidence as tests/test_native_remaining_parity.py.
final class RemainingQuestionsTests: XCTestCase {
    private func reader() -> CatalogueReader {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RemainingCatalogue.self]
        return CatalogueReader(session: URLSession(configuration: config))
    }

    private let planet = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "one"))

    func testDishPriorityNamesAnUnlearnedCandidate() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RemainingCatalogue.self]
        let recipes = RecipeGuide(session: URLSession(configuration: config))
        let card = PlanetReading(role: try XCTUnwrap(planet.role), source: "Fixture", observedAt: .now, counters: [
            "omnidex.categories.dishes.collected": 4, "omnidex.categories.dishes.total": 20])
        let journal = PlayGoalJournal()
        _ = try await journal.recordPage([("Moss Tart", "recipe.9")], category: .dishes, state: .discovered, in: planet)
        let session = try await LocalPlanetSession.open(in: planet, readings: [card], goals: journal, recipes: recipes, gradeReader: reader())
        let tools = try await session.catalogue()
        let move = try await tools.perform("plan_play_session", argumentsJSON: #"{"prioritize_reward":true}"#)
        XCTAssertTrue(move.contains("Berry Pie") && move.contains("Oven"), move)
        XCTAssertTrue(move.contains("Check your bag for 2 more"), move)
        XCTAssertFalse(move.contains("Moss Tart"), move)
        await session.close()
    }

    func testRewardUsesOnlyFreeStacksAndChecksGiftsAgain() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RemainingCatalogue.self]
        let recipes = RecipeGuide(session: URLSession(configuration: config))
        let card = PlanetReading(role: try XCTUnwrap(planet.role), source: "Fixture", observedAt: .now, counters: [
            "omnidex.categories.dishes.collected": 4, "omnidex.categories.dishes.total": 20])
        let journal = PlayGoalJournal()
        let session = try await LocalPlanetSession.open(in: planet, readings: [card], goals: journal, recipes: recipes, gradeReader: reader())
        let tools = try await session.catalogue()
        let request = #"{"prioritize_reward":true}"#
        _ = try await tools.perform("record_named_bag_counts", argumentsJSON:
            #"{"readings":[{"name":"Glow Moss","quantity":4},{"name":"Bark","quantity":1}]}"#)
        let free = try await tools.perform("plan_play_session", argumentsJSON: request)
        XCTAssertTrue(free.contains("Recorded counts cover 1 × Berry Pie"), free)
        let pie = SavedRecipe(try await recipes.recipe("berry-pie"))
        let batch = try await journal.change(.save, title: "Picnic", minutes: 5, recipe: pie, crafts: 2, in: planet)
        let spare = try await tools.perform("plan_play_session", argumentsJSON: request)
        XCTAssertTrue(spare.contains("Recorded counts cover 1 × Tea"), spare)
        var visit = PlayGoal(title: "Visit Rue", minutes: 5)
        visit.giftVisit = SavedGiftVisit(neighborSlug: "rue", neighborName: "Rue", giftID: "item.11",
                                        giftName: "Fixture Bark", reaction: .loved, savedAt: .now, marketIDs: [:])
        _ = try await journal.save(visit, in: planet)
        let held = try await tools.perform("plan_play_session", argumentsJSON:
            #"{"prioritize_reward":true,"skip_goal_ids":["\#(batch.id)"],"reserve_goal_ids":["\#(batch.id)"]}"#)
        XCTAssertTrue(held.contains("reserved ingredients") && held.contains("Still need 2"), held)
        let released = try await tools.perform("plan_play_session", argumentsJSON:
            #"{"prioritize_reward":true,"skip_goal_ids":["\#(batch.id)"]}"#)
        XCTAssertTrue(released.contains("Recorded counts cover 1 × Berry Pie"), released)
        try await journal.recordGift(.init(name: "Rue", gift: "Glow Moss", timing: .instant(.now)), in: planet)
        let recount = try await tools.perform("plan_play_session", argumentsJSON:
            #"{"prioritize_reward":true,"skip_goal_ids":["\#(batch.id)"]}"#)
        XCTAssertTrue(recount.contains("Recheck Glow Moss") && recount.contains("Rue"), recount)
        XCTAssertFalse(recount.contains("Recorded counts cover 1 × Berry Pie"), recount)
        let plan = try await journal.read(planet)
        XCTAssertEqual(plan.ingredientBag.first { $0.itemID == "item.10" }?.quantity, 4)
        await session.close()
    }

    func testNamedCatchesJoinByIDAndKeepLaterEditsOnUndo() async throws {
        let journal = PlayGoalJournal()
        let session = try await LocalPlanetSession.open(in: planet, readings: [], goals: journal, gradeReader: reader())
        let tools = try await session.catalogue()
        let first = try await tools.perform("record_catch", argumentsJSON:
            #"{"names":["Flussfisch","Sun Fish","Unknown"],"language":"deu"}"#)
        XCTAssertTrue(first.contains("critter.4") && first.contains("critter.5") && first.contains("Choose a match for Unknown"), first)
        let saved = try await journal.read(planet)
        XCTAssertEqual(Set(saved.collectionNotes.compactMap(\.catalogueID)), ["critter.4", "critter.5"])
        let counts = try await tools.perform("list_omnidex_counts", argumentsJSON: "{}")
        XCTAssertTrue(counts.contains("Fish · 2 named discoveries"), counts)
        _ = try await tools.perform("record_catch", argumentsJSON: #"{"names":["River Fish"]}"#)
        let retried = try await journal.read(planet)
        XCTAssertEqual(retried.collectionNotes, saved.collectionNotes)
        _ = try await tools.perform("record_collection_entry", argumentsJSON:
            #"{"name":"Flussfisch","category":"creatures","state":"discovered","note":"Still here"}"#)
        let receipt = try XCTUnwrap(first.components(separatedBy: "undo_id ").last).prefix(36)
        _ = try await tools.perform("take_back_catch", argumentsJSON: #"{"undo_id":"\#(receipt)"}"#)
        let remaining = try await journal.read(planet)
        XCTAssertEqual(remaining.collectionNotes.map(\.note), ["Still here"])
        await session.close()
    }

    func testPlayerCountAndOfficialReadingSurviveAsDistinctEvidence() async throws {
        let journal = PlayGoalJournal()
        let role = try XCTUnwrap(planet.role)
        let card = PlanetReading(role: role, source: "Card", observedAt: .now, counters: [
            "omnidex.categories.fish.collected": 63, "omnidex.categories.fish.total": 120])
        let session = try await LocalPlanetSession.open(in: planet, readings: [card], goals: journal, gradeReader: reader())
        let tools = try await session.catalogue()
        let saved = try await tools.perform("record_omnidex_count", argumentsJSON:
            #"{"track":"fish","collected":62,"total":120,"observed_at":"2025-01-03T08:00:00Z"}"#)
        XCTAssertTrue(saved.contains("62 of 120") && saved.contains("Your report"), saved)
        let comparison = try await tools.perform("plan_omnidex_rewards", argumentsJSON: "{}")
        XCTAssertTrue(comparison.contains("Fish · 63 of 65") && comparison.contains("Card"), comparison)
        let backup = try await journal.exportPortablePlayer(in: planet)
        let imported = try await PlayGoalJournal().previewPortablePlayer(backup.data, in: planet)
        XCTAssertEqual(imported.plan.incoming.omnidexCounts.first?.collected, 62)
        await session.close()
    }

    func testSeedRouteUsesDatedShelfAndCurrentBoardOnlyForShortages() async throws {
        let date = Date.now.addingTimeInterval(-60)
        let end = Int(date.timeIntervalSince1970) + 600
        let home: [String: Any] = ["kind": "shop", "source": "Starmigo", "visit": "joint", "observed_at": date.ISO8601Format(),
                                  "facts": ["crops": [["id": 41, "name": "Wheat", "unit_price": 17]],
                                            "seeds": [["id": "10", "name": "Sun seeds"]], "seed_refresh_end_unix": end] as [String: Any]]
        let board: [String: Any] = ["kind": "seed_list", "source": "Starmigo", "visit": "joint", "observed_at": date.ISO8601Format(),
                                   "facts": ["entries": [["id": "11", "name": "Wheat Seeds", "visit_code": "Vale",
                                                          "stale_period": false] as [String: Any]], "board_refresh_end_unix": end] as [String: Any]]
        let packet = try JSONSerialization.data(withJSONObject: ["format": "petit-readings-v4", "markets": ["shop": home, "seed_list": board]] as [String: Any])
        let shop = try HomeShopJournal.latestDisplay(in: packet)
        let session = try await LocalPlanetSession.open(in: planet, readings: [], goals: PlayGoalJournal(),
                                                        homeShop: shop, gradeReader: reader())
        let tools = try await session.catalogue()
        let answer = try await tools.perform("plan_seed_planting", argumentsJSON:
            #"{"targets":{"Sunbean":3,"Wheat":5,"Mystery":2},"seed_counts":{"Sunbean":1,"Wheat":4}}"#)
        XCTAssertTrue(answer.contains(date.ISO8601Format()) && answer.contains("Check home first · Sunbean"), answer)
        XCTAssertTrue(answer.contains("Visit Vale · Wheat"), answer)
        XCTAssertFalse(answer.contains("No confirmed stop · Mystery"), answer)
        let table = try await CropTable.load(using: reader())
        let stale = table.seedEstimate(["Wheat": 1], availableDough: nil, shop: shop, at: date.addingTimeInterval(600))
        XCTAssertFalse(stale.report.joined().contains("Visit Vale"))
        await session.close()
    }

    func testSeedPlanningPricesOnlyCountedShortagesAndKeepsUncountedStacksUnknown() async throws {
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), gradeReader: reader())
        let tools = try await session.catalogue()
        let plan = try await tools.perform("plan_seed_planting", argumentsJSON:
            #"{"targets":{"Sunbean":3,"Wheat":5,"Mystery":2},"seed_counts":{"sunbean":1,"Wheat":5},"available_dough":20}"#)
        XCTAssertTrue(plan.contains("Mystery · target 2 · not counted · check before buying"), plan)
        XCTAssertTrue(plan.contains("Sunbean · target 3 · counted 1 · buy 2"), plan)
        XCTAssertTrue(plan.contains("Wheat · target 5 · counted 5 · nothing to buy"), plan)
        XCTAssertTrue(plan.contains("14 Dough"), plan)
        XCTAssertFalse(plan.contains("Mystery · no match"), plan)
        XCTAssertTrue(plan.contains(SeedPlanting.coverage), plan)

        let covered = try await tools.perform("plan_seed_planting", argumentsJSON:
            #"{"targets":{"Wheat":5},"seed_counts":{"Wheat":5}}"#)
        XCTAssertTrue(covered.contains("Nothing is known to be short."), covered)
        XCTAssertFalse(covered.contains("Dough"), covered)

        for invalid in [#"{"targets":{"Wheat":1,"wheat":2},"seed_counts":{}}"#,
                        #"{"targets":{"Wheat":1},"seed_counts":{"Wheat":1,"WHEAT":2}}"#,
                        #"{"targets":{"Wheat":0},"seed_counts":{}}"#] {
            do {
                _ = try await tools.perform("plan_seed_planting", argumentsJSON: invalid)
                XCTFail("Accepted \(invalid)")
            } catch {}
        }
        await session.close()
    }

    func testTwoSuppliedBidsAreOnlyMultiplied() async throws {
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), gradeReader: reader())
        let tools = try await session.catalogue()
        let visiting = try await tools.perform("compare_crop_bids", argumentsJSON:
            #"{"crop":"Sunbean","quantity":8,"currency":"Dough","home_unit_bid":32,"visiting_unit_bid":45}"#)
        XCTAssertTrue(visiting.contains("Home shop · 32 each · 256 Dough"), visiting)
        XCTAssertTrue(visiting.contains("Visiting buyer · 45 each · 360 Dough"), visiting)
        XCTAssertTrue(visiting.contains("Selling to the visiting buyer pays 104 Dough more."), visiting)
        let home = try await tools.perform("compare_crop_bids", argumentsJSON:
            #"{"crop":"Sunbean","quantity":2,"currency":"Dough","home_unit_bid":9,"visiting_unit_bid":4}"#)
        XCTAssertTrue(home.contains("Selling at the home shop pays 10 Dough more."), home)
        let tie = try await tools.perform("compare_crop_bids", argumentsJSON:
            #"{"crop":"Sunbean","quantity":2,"currency":"Dough","home_unit_bid":5,"visiting_unit_bid":5}"#)
        XCTAssertTrue(tie.contains("The two bids pay the same."), tie)
        do {
            _ = try await tools.perform("compare_crop_bids", argumentsJSON:
                #"{"crop":"Sunbean","quantity":9223372036854775807,"currency":"Dough","home_unit_bid":2,"visiting_unit_bid":1}"#)
            XCTFail("Accepted a total that overflows")
        } catch {}
        await session.close()
    }

    func testChefProgressNeverBorrowsALaterLevelAsTheNextOne() async throws {
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), gradeReader: reader())
        let tools = try await session.catalogue()
        let four = try await tools.perform("get_chef_level_requirements", argumentsJSON: #"{"chef_level":4}"#)
        XCTAssertTrue(four.contains("Current: Chef Level 4 · Current requirement · Current unlock"), four)
        XCTAssertTrue(four.contains("Next: Chef Level 5 · Next requirement · Next unlock"), four)
        XCTAssertTrue(four.contains("Highest listed level: 7"), four)
        let five = try await tools.perform("get_chef_level_requirements", argumentsJSON: #"{"chef_level":5}"#)
        XCTAssertTrue(five.contains("Next: Chef Level 6 is not listed"), five)
        XCTAssertTrue(five.contains("Chef Level 7 · Later unlock"), five)
        await session.close()
    }

    func testOneCatalogueEntryAndAnEntryTheCatalogueNoLongerLists() async throws {
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), gradeReader: reader())
        let tools = try await session.catalogue()
        let entry = try await tools.perform("get_catalogue_entry", argumentsJSON: #"{"kind":"critter","slug":"sample-moth"}"#)
        XCTAssertTrue(entry.contains("catalogue entry critter/sample-moth"), entry)
        XCTAssertTrue(entry.contains("\"Sample Moth\""), entry)
        XCTAssertTrue(entry.contains("Community reference entry. Sell prices are static vendor references."), entry)
        let gone = try await tools.perform("get_catalogue_entry", argumentsJSON: #"{"kind":"critter","slug":"gone"}"#)
        XCTAssertTrue(gone.contains("lists no entry critter/gone"), gone)
        do {
            _ = try await tools.perform("get_catalogue_entry", argumentsJSON: #"{"kind":"critter","slug":"../x"}"#)
            XCTFail("Accepted a path that is not a catalogue slug")
        } catch {}
        await session.close()
    }

    func testTranscribedNamesResolveOnlyWhenExactlyOneEntryFits() async throws {
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), gradeReader: reader())
        let tools = try await session.catalogue()
        let matched = try await tools.perform("match_catalogue_names", argumentsJSON:
            #"{"names":["glow moss","Bark","Twin Reed","Unknown thing"]}"#)
        XCTAssertTrue(matched.contains("Matched on this device · 2 of 4 names"), matched)
        XCTAssertTrue(matched.contains("glow moss → Glow Moss · item · catalogue ID item.10 · slug glow-moss"), matched)
        XCTAssertTrue(matched.contains("Bark → Fixture Bark · item · catalogue ID item.11"), matched)
        XCTAssertTrue(matched.contains("Twin Reed · ambiguous"), matched)
        XCTAssertTrue(matched.contains("item.12") && matched.contains("furniture.12"), matched)
        XCTAssertTrue(matched.contains("Unknown thing · no exact match"), matched)
        let narrowed = try await tools.perform("match_catalogue_names", argumentsJSON:
            #"{"names":["Twin Reed"],"kind":"furniture"}"#)
        XCTAssertTrue(narrowed.contains("Twin Reed → Twin Reed · furniture · catalogue ID furniture.12"), narrowed)
        await session.close()
    }

    func testNamedBagCountsRecordOnlyUnambiguousStacksAndKeepNewerCounts() async throws {
        let journal = PlayGoalJournal()
        let session = try await LocalPlanetSession.open(in: planet, readings: [], goals: journal, gradeReader: reader())
        let tools = try await session.catalogue()
        let saved = try await tools.perform("record_named_bag_counts", argumentsJSON:
            #"{"readings":[{"name":"glow moss","quantity":4},{"name":"Bark","quantity":0},{"name":"Twin Reed","quantity":2},{"name":"Unknown thing","quantity":1}]}"#)
        XCTAssertTrue(saved.contains("2 stacks recorded for this planet"), saved)
        XCTAssertTrue(saved.contains("Glow Moss × 4 · catalogue ID item.10"), saved)
        XCTAssertTrue(saved.contains("Fixture Bark × 0 · catalogue ID item.11"), saved)
        XCTAssertTrue(saved.contains("Twin Reed · several entries match"), saved)
        XCTAssertTrue(saved.contains("Unknown thing · no exact match in the catalogue"), saved)
        var plan = try await journal.read(planet)
        XCTAssertEqual(plan.ingredientBag.first { $0.itemID == "item.10" }?.quantity, 4)
        XCTAssertEqual(plan.ingredientBag.first { $0.itemID == "item.11" }?.quantity, 0)
        XCTAssertEqual(plan.ingredientBag.count, 2)

        let conflict = try await tools.perform("record_named_bag_counts", argumentsJSON:
            #"{"readings":[{"name":"Glow Moss","quantity":4},{"name":"glow moss","quantity":5}]}"#)
        XCTAssertTrue(conflict.contains("0 stacks recorded"), conflict)
        XCTAssertTrue(conflict.contains("conflicting quantities"), conflict)

        let older = try await tools.perform("record_named_bag_counts", argumentsJSON:
            #"{"source":"screenshot","observed_at":"2020-01-01T00:00:00Z","readings":[{"name":"Glow Moss","quantity":9}]}"#)
        XCTAssertTrue(older.contains("A newer count was kept for Glow Moss"), older)
        plan = try await journal.read(planet)
        XCTAssertEqual(plan.ingredientBag.first { $0.itemID == "item.10" }?.quantity, 4)

        for invalid in [#"{"source":"screenshot","readings":[{"name":"Glow Moss","quantity":1}]}"#,
                        #"{"observed_at":"2020-01-01T00:00:00Z","readings":[{"name":"Glow Moss","quantity":1}]}"#,
                        #"{"readings":[{"name":"Glow Moss","quantity":-1}]}"#] {
            do {
                _ = try await tools.perform("record_named_bag_counts", argumentsJSON: invalid)
                XCTFail("Accepted \(invalid)")
            } catch {}
        }
        await session.close()

        let personal = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal, gradeReader: reader())
        let personalTools = try await personal.catalogue()
        XCTAssertFalse(personalTools.contains("record_named_bag_counts"))
        await personal.close()
    }

    func testDeletingAGoalNamesItAndRepeatsWhatItHeld() async throws {
        let journal = PlayGoalJournal()
        var goal = PlayGoal(title: "Long walk", minutes: 30)
        goal.setNote("Follow the river")
        goal.setBookmark("At the bridge")
        goal.completed = true
        _ = try await journal.save(goal, in: planet)
        let session = try await LocalPlanetSession.open(in: planet, readings: [], goals: journal, displayAdviceCards: true)
        let tools = try await session.catalogue()
        do {
            _ = try await tools.perform("delete_play_goal", argumentsJSON:
                #"{"goal_id":"\#(goal.id.uuidString)","title":"Short walk"}"#)
            XCTFail("Deleted a goal under another goal's title")
        } catch {
            XCTAssertTrue(String(describing: error).contains("Long walk"), String(describing: error))
        }
        var plan = try await journal.read(planet)
        XCTAssertEqual(plan.goals.count, 1)

        let reply = try await tools.reply("delete_play_goal", argumentsJSON:
            #"{"goal_id":"\#(goal.id.uuidString)","title":"long walk"}"#)
        let deleted = reply.text
        XCTAssertTrue(reply.displayText.contains("Long walk"), reply.displayText)
        XCTAssertFalse(reply.displayText.contains("undo_goal_deletion"), reply.displayText)
        XCTAssertFalse(reply.displayText.contains("undo_id"), reply.displayText)
        XCTAssertTrue(deleted.contains("Deleted “Long walk” from this play plan."), deleted)
        XCTAssertTrue(deleted.contains("Long walk"), deleted)
        plan = try await journal.read(planet)
        XCTAssertTrue(plan.goals.isEmpty)

        let repeated = try await tools.perform("delete_play_goal", argumentsJSON:
            #"{"goal_id":"\#(goal.id.uuidString)","title":"Long walk"}"#)
        XCTAssertTrue(repeated.contains("may already be gone"), repeated)
        let receipt = try XCTUnwrap(deleted.components(separatedBy: "undo_id ").last?.prefix(36))
        let args = #"{"undo_id":"\#(receipt)"}"#
        let restored = try await tools.perform("undo_goal_deletion", argumentsJSON: args)
        XCTAssertTrue(restored.contains("Long walk"), restored)
        plan = try await journal.read(planet)
        XCTAssertEqual(plan.goals, [goal])
        _ = try await tools.perform("undo_goal_deletion", argumentsJSON: args)
        plan = try await journal.read(planet)
        XCTAssertEqual(plan.goals, [goal])
        await session.close()
    }

    func testUndoSkipsWithdrawnAndReplacedPagesAndClearRemovesTheReceipt() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let journal = PlayGoalJournal()
        let page = try await book.save(id: UUID(), in: planet, playerText: "At the bridge")
        let later = try await book.save(id: UUID(), in: planet, playerText: "First light")
        let kept = try await book.save(id: UUID(), in: planet, playerText: "A new path")
        var goal = PlayGoal(title: "Long walk")
        goal.journalPageID = page.id
        goal.addSupportingJournalPage(later.id)
        goal.addSupportingJournalPage(kept.id)
        _ = try await journal.save(goal, in: planet)
        let receipt = try await journal.deleteForUndo(goal, in: planet, memories: book)
        _ = try await book.revise(page, in: planet, correction: "", allowsRecall: false)
        try await book.forget(later, in: planet)
        _ = try await book.save(id: later.id, in: planet, playerText: "A different day")
        try await book.move(kept, from: planet, to: .personal)
        let result = try await journal.undoGoalDeletion(receipt, in: planet, memories: book)
        XCTAssertEqual(result?.skipped, 2)
        XCTAssertNil(result?.goal.journalPageID)
        XCTAssertEqual(result?.goal.supportingJournalPageIDs, [kept.id])
        let restored = try XCTUnwrap(result?.goal)
        let second = try await journal.deleteForUndo(restored, in: planet, memories: book)
        let plan = try await journal.read(planet)
        let exported = try await journal.exportPlan(in: planet)
        XCTAssertFalse(String(decoding: exported, as: UTF8.self).contains("Long walk"))
        try await journal.clear(planet, matching: plan)
        let erased = try await journal.undoGoalDeletion(second, in: planet, memories: book)
        XCTAssertNil(erased)
    }

    func testForgettingACollectionNoteNamesItAndCarriesItsOwnRestoreCall() async throws {
        let journal = PlayGoalJournal()
        let original = try await journal.recordCollection("Pear Tart", category: .dishes, state: .wanted, note: "Oven",
                                               replacing: nil, in: planet)
        _ = try await journal.recordCollection("Pear Tart", category: .plants, state: .discovered, note: "Other category",
                                               replacing: nil, in: planet)
        let session = try await LocalPlanetSession.open(in: planet, readings: [], goals: journal)
        let tools = try await session.catalogue()
        let missing = try await tools.perform("forget_collection_entry", argumentsJSON:
            #"{"category":"creatures","name":"Pear Tart"}"#)
        XCTAssertTrue(missing.contains("nothing was forgotten"), missing)

        let forgotten = try await tools.perform("forget_collection_entry", argumentsJSON:
            #"{"category":"dishes","name":"pear tart"}"#)
        XCTAssertTrue(forgotten.contains("Forgot your note · Pear Tart · Dishes · wanted"), forgotten)
        XCTAssertTrue(forgotten.contains(#"record_collection_entry with {"category":"dishes","name":"Pear Tart","note":"Oven","state":"wanted"}"#),
                      forgotten)
        let plan = try await journal.read(planet)
        XCTAssertEqual(plan.collectionNotes.map(\.category), [.plants])
        let receipt = try XCTUnwrap(forgotten.components(separatedBy: "undo_id ").last?.prefix(36))
        _ = try await tools.perform("undo_collection_forget", argumentsJSON: #"{"undo_id":"\#(receipt)"}"#)
        let restored = try await journal.read(planet)
        XCTAssertEqual(restored.collectionNotes.last, original)
        let second = try await journal.forgetForUndo(original, in: planet)
        let newer = try await journal.recordCollection("Pear Tart", category: .dishes, state: .discovered,
                                                       replacing: nil, in: planet)
        let refused = try await journal.undoCollectionForget(second, in: planet)
        XCTAssertNil(refused)
        let current = try await journal.read(planet)
        XCTAssertEqual(current.collectionNotes.first, newer)
        await session.close()
    }

    func testSproutKeepsAFinishedGoalPageInItsOwnJournal() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let journal = PlayGoalJournal()
        let goal = PlayGoal(title: "Build the lantern path")
        try await journal.save(goal, in: planet)
        try await journal.save(goal, in: .personal)
        let session = try await LocalPlanetSession.open(in: planet, readings: [], goals: journal, memories: book,
                                                        displayAdviceCards: true)
        let tools = try await session.catalogue()
        let finish = try await tools.reply("change_play_goal", argumentsJSON:
            #"{"action":"finish","title":"Build the lantern path"}"#)
        let goalID = try XCTUnwrap(finish.goal?.id)
        let pageID = UUID()
        let arguments = #"{"entry_id":"\#(pageID)","goal_id":"\#(goalID)","player_text":"I finished the lantern path."}"#

        let saved = try await tools.reply("remember_journal_page", argumentsJSON: arguments)
        let retried = try await tools.reply("remember_journal_page", argumentsJSON: arguments)
        XCTAssertEqual(saved.pageIDs, [pageID])
        XCTAssertEqual(retried.pageIDs, saved.pageIDs)
        XCTAssertTrue(saved.text.contains("linked to the finished goal"), saved.text)
        XCTAssertTrue(saved.text.contains("undo_journal_save"), saved.text)
        XCTAssertFalse(saved.displayText.contains("undo_journal_save"), saved.displayText)
        XCTAssertTrue(saved.displayText.contains("I finished the lantern path."), saved.displayText)
        let pages = try await book.pages(in: planet)
        let otherPages = try await book.pages(in: .personal)
        XCTAssertEqual(pages.map(\.id), [pageID])
        XCTAssertTrue(otherPages.isEmpty)
        let plan = try await journal.read(planet)
        let otherPlan = try await journal.read(.personal)
        XCTAssertEqual(plan.goals.first?.supportingJournalPageIDs, [pageID])
        XCTAssertTrue(otherPlan.goals.first?.isOpen == true)
        XCTAssertEqual(otherPlan.goals.first?.supportingJournalPageIDs, [])
        await session.close()
    }

    func testSproutReportsAFailedPageSaveAfterFinishingTheGoal() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let journal = PlayGoalJournal()
        try await journal.save(PlayGoal(title: "Build the lantern path"), in: planet)
        let session = try await LocalPlanetSession.open(in: planet, readings: [], goals: journal, pageWriter: book)
        let tools = try await session.catalogue()
        let finish = try await tools.reply("change_play_goal", argumentsJSON:
            #"{"action":"finish","title":"Build the lantern path"}"#)
        let goalID = try XCTUnwrap(finish.goal?.id)
        let failed = try await tools.reply("remember_journal_page", argumentsJSON:
            #"{"entry_id":"\#(UUID())","goal_id":"\#(goalID)","title":"No words or pictures"}"#)

        XCTAssertTrue(failed.text.contains("goal is marked finished"), failed.text)
        XCTAssertTrue(failed.text.contains("page could not be saved"), failed.text)
        XCTAssertTrue(failed.pageIDs.isEmpty)
        let plan = try await journal.read(planet)
        let pages = try await book.pages(in: planet)
        XCTAssertTrue(plan.goals.first?.completed == true)
        XCTAssertEqual(plan.goals.first?.supportingJournalPageIDs, [])
        XCTAssertTrue(pages.isEmpty)
        await session.close()
    }

    func testPicturesStayOnTheReviewedPageAndPreventUndo() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let session = try await LocalPlanetSession.open(in: planet, readings: [], goals: PlayGoalJournal(), memories: book)
        let tools = try await session.catalogue()
        let id = UUID()
        let receipt = try await tools.reply("remember_journal_page", argumentsJSON:
            #"{"entry_id":"\#(id)","title":"Pond","agent_note":"A quiet evening."}"#)
        let pages = try await book.pages(in: planet)
        let page = try XCTUnwrap(pages.first)
        XCTAssertEqual(receipt.pageIDs, [page.id])
        XCTAssertEqual(receipt.pageSavedAt, page.recordedAt)
        let search = try await tools.reply("search_journal_pages", argumentsJSON: "{}")
        XCTAssertNil(search.pageSavedAt)
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        do {
            _ = try await book.addPictures([png, Data()], to: page, in: planet)
            XCTFail("An unreadable selection must leave the page intact")
        } catch MemoryBook.Problem.unreadableImage {}
        let withPicture = try await book.addPictures([png, png], to: page, in: planet)
        XCTAssertEqual(withPicture.pictures.count, 1)
        XCTAssertEqual(withPicture.agentNote, page.agentNote)
        let stamp = String(try XCTUnwrap(receipt.text.components(separatedBy: "expected_saved_at ").last).dropLast())
        let refused = try await tools.perform("undo_journal_save", argumentsJSON:
            #"{"entry_id":"\#(id)","expected_saved_at":"\#(stamp)"}"#)
        XCTAssertTrue(refused.contains("can’t be taken back"), refused)
        let privatePage = try await book.revise(withPicture, in: planet, correction: "", allowsRecall: false)
        do {
            _ = try await book.addPictures([png], to: withPicture, in: planet)
            XCTFail("The picker must respect a later privacy change")
        } catch MemoryBook.Problem.changed {}
        let again = try await book.addPictures([png], to: privatePage, in: planet)
        XCTAssertFalse(again.allowsRecall)
        let recalled = try await book.recall("", in: planet)
        XCTAssertTrue(recalled.isEmpty)
        let original = try await book.picture(try XCTUnwrap(again.pictures.first), on: again, in: planet, forAssistant: false)
        XCTAssertEqual(original, png)
        await session.close()
    }

    func testJournalPagesCanBeSavedCorrectedUndoneAndForgottenOnlyWhereTheRecallAllows() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let session = try await LocalPlanetSession.open(in: planet, readings: [], goals: PlayGoalJournal(), memories: book)
        let tools = try await session.catalogue()

        let first = UUID()
        let saved = try await tools.perform("remember_journal_page", argumentsJSON:
            #"{"entry_id":"\#(first.uuidString)","title":"Pond day","player_text":"We fished until dusk."}"#)
        XCTAssertTrue(saved.contains("Saved in this planet’s journal on this device."), saved)
        let stamp = String(try XCTUnwrap(saved.components(separatedBy: "expected_saved_at ").last).dropLast())
        let undone = try await tools.perform("undo_journal_save", argumentsJSON:
            #"{"entry_id":"\#(first.uuidString)","expected_saved_at":"\#(stamp)"}"#)
        XCTAssertTrue(undone.contains("Took back “Pond day”"), undone)
        var pages = try await book.pages(in: planet)
        XCTAssertTrue(pages.isEmpty)
        let retried = try await tools.perform("remember_journal_page", argumentsJSON:
            #"{"entry_id":"\#(first.uuidString)","title":"Pond day","player_text":"We fished until dusk."}"#)
        XCTAssertTrue(retried.contains("taken back in this conversation"), retried)
        pages = try await book.pages(in: planet)
        XCTAssertTrue(pages.isEmpty)

        let second = UUID()
        let kept = try await tools.perform("remember_journal_page", argumentsJSON:
            #"{"entry_id":"\#(second.uuidString)","title":"Orchard","player_text":"Pears were ready."}"#)
        let keptStamp = String(try XCTUnwrap(kept.components(separatedBy: "expected_saved_at ").last).dropLast())
        let corrected = try await tools.perform("correct_journal_page", argumentsJSON:
            #"{"entry_id":"\#(second.uuidString)","player_correction":"Apples, not pears."}"#)
        XCTAssertTrue(corrected.contains("Corrected “Orchard”"), corrected)
        pages = try await book.pages(in: planet)
        XCTAssertEqual(pages.first?.correction, "Apples, not pears.")
        XCTAssertEqual(pages.first?.playerText, "Pears were ready.")
        let refused = try await tools.perform("undo_journal_save", argumentsJSON:
            #"{"entry_id":"\#(second.uuidString)","expected_saved_at":"\#(keptStamp)"}"#)
        XCTAssertTrue(refused.contains("can’t be taken back here"), refused)
        pages = try await book.pages(in: planet)
        XCTAssertEqual(pages.count, 1)

        let withdrawn = UUID()
        try await book.save(id: withdrawn, in: planet, title: "Private", playerText: "Only for me.", allowsRecall: false)
        let hidden = try await tools.perform("forget_journal_page", argumentsJSON: #"{"entry_id":"\#(withdrawn.uuidString)"}"#)
        XCTAssertTrue(hidden.contains("nothing was removed"), hidden)
        do {
            _ = try await tools.perform("correct_journal_page", argumentsJSON:
                #"{"entry_id":"\#(withdrawn.uuidString)","player_correction":"Changed."}"#)
            XCTFail("Corrected a page withdrawn from assistant recall")
        } catch {}
        pages = try await book.pages(in: planet)
        XCTAssertEqual(pages.count, 2)

        let removed = try await tools.perform("forget_journal_page", argumentsJSON: #"{"entry_id":"\#(second.uuidString)"}"#)
        XCTAssertTrue(removed.contains("Removed “Orchard”"), removed)
        XCTAssertTrue(removed.contains("cannot be undone"), removed)
        pages = try await book.pages(in: planet)
        XCTAssertEqual(pages.map(\.id), [withdrawn])
        await session.close()
    }
}
