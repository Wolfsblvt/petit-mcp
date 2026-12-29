import Foundation
@testable import PlanetCore
import PlanetTools
import XCTest

/// Refuse every request except the public tables and the fixed recipe slug. No clue or journal field belongs in a URL.
private final class KeepingUpCatalogue: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, url.host == "api.miracleparade.com" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let body: String
        switch url.path + "?" + (url.query ?? "") {
        case "/v1/search-index?lang=eng&langs=eng":
            body = #"""
            [{"id":"crop.1","kind":"crop","name":"Potato"},
             {"id":"item.2","kind":"item","name":"Strawberry"},
             {"id":"item.3","kind":"item","name":"Egg"},
             {"id":"item.4","kind":"item","name":"Pear"},
             {"id":"item.5","kind":"item","name":"Pear"}]
            """#
        case "/v1/search-index?lang=deu&langs=deu,eng":
            body = #"""
            [{"id":"item.2","kind":"item","name":"Erdbeeren"},
             {"id":"item.3","kind":"item","name":"Ei"},
             {"id":"item.4","kind":"item","name":"Birne"},
             {"id":"item.5","kind":"item","name":"Birne"},
             {"id":"item.6","kind":"item","name":"Egg"},
             {"id":"recipe.1","kind":"recipe","name":"Frühstück","slug":"breakfast"}]
            """#
        case "/v1/search-index?langs=eng":
            body = #"[{"id":"recipe.1","kind":"recipe","name":"Breakfast","slug":"breakfast"},{"id":"recipe.3","kind":"recipe","name":"Country Breakfast","slug":"country-breakfast"}]"#
        case "/v1/crop?langs=eng", "/v1/crop?langs=deu,eng":
            body = #"""
            [{"id":"crop.10","name":{"eng":"Tomato","deu":"Tomate"},"countsAs":[{"name":{"eng":"Vegetable","deu":"Gemüse"}}]},
             {"id":"crop.11","name":{"eng":"Carrot","deu":"Karotte"},"countsAs":[{"name":{"eng":"Vegetable","deu":"Gemüse"}}]}]
            """#
        case "/v1/forage?langs=eng", "/v1/forage?langs=deu,eng", "/v1/critter?langs=deu,eng":
            body = "[]"
        case "/v1/critter?langs=eng":
            body = #"""
            [{"id":"critter.1","name":{"eng":"Blue Minnow"},"extra":[{"label":{"eng":"Exhibit"},"value":{"eng":"Aquarium · Lake"}}]},
             {"id":"critter.2","name":{"eng":"Silver Minnow"},"extra":[{"label":{"eng":"Exhibit"},"value":{"eng":"Aquarium · Lake"}}]},
             {"id":"critter.3","name":{"eng":"Red Minnow"},"extra":[{"label":{"eng":"Exhibit"},"value":{"eng":"Aquarium · Sea"}}]}]
            """#
        case "/v1/datasets/cooking?langs=eng", "/v1/datasets/cooking?langs=deu,eng":
            body = #"{"sections":[{"id":"dishes","rows":[{"chef":2,"dish":[{"ref":"recipe.1","name":{"eng":"Breakfast"}},{"ref":"recipe.3","name":{"eng":"Country Breakfast"}}]}]}]}"#
        case "/v1/recipe?langs=eng", "/v1/recipe?langs=deu,eng":
            body = #"""
            [{"id":"recipe.1","slug":"breakfast","name":{"eng":"Breakfast","deu":"Frühstück"},
              "extra":[{"label":{"eng":"Ingredients"},"value":{"eng":"Egg + Vegetable","deu":"Ei + Gemüse"}},
                       {"label":{"eng":"Cooked in"},"value":{"eng":"Pan","deu":"Pfanne"}}]},
             {"id":"recipe.2","slug":"eggplant","name":{"eng":"Eggplant"},"extra":[{"label":{"eng":"Ingredients"},"value":{"eng":"Vegetable"}}]},
             {"id":"recipe.4","slug":"orchard-bread","name":{"eng":"Orchard Bread","deu":"Brot aus dem Obstgarten"}},
             {"id":"recipe.5","slug":"crab-broth","name":{"eng":"Crab Broth","deu":"Krabbenbrühe"}}]
            """#
        case "/v1/recipe/breakfast?langs=eng", "/v1/recipe/breakfast?langs=deu,eng":
            body = #"{"id":"recipe.1","slug":"breakfast","name":{"eng":"Breakfast"},"dish":{"slots":[]}}"#
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class KeepingUpTests: XCTestCase {
    private let role = PlanetReading.Role(uid: "42", server: "fixture")
    private func transport() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [KeepingUpCatalogue.self]
        return URLSession(configuration: config)
    }

    func testPublicSproutPriceMissReturnsChoicesWithoutSendingTheQuery() async throws {
        let session = try await LocalPlanetSession.openGuides(recipes: RecipeGuide(session: transport()))
        let tools = try await session.catalogue()
        for language in ["eng", "deu"] {
            let result = try await tools.perform("get_normal_sell_prices", argumentsJSON: """
                {"language":"\(language)","harvest":[{"crop":"Turnip","quantity":1}]}
                """)
            XCTAssertTrue(result.contains("Turnip · no exact match in the public item list read on"), result)
            XCTAssertTrue(result.contains("Listed options to try:"), result)
            XCTAssertTrue(result.contains(language == "deu" ? "Birne" : "Egg"), result)
        }
        await session.close()
    }

    func testOwnNamesMatchOnAnyPartAndAliasesOnWholeWords() {
        XCTAssertTrue(GameNames.finds("Erdbe", in: ["Erdbeere"], aliases: ["Strawberry"]))
        XCTAssertTrue(GameNames.finds("brot", in: ["Weizenbrot"], aliases: ["Wheat Bread"]))
        XCTAssertTrue(GameNames.finds("strawberry", in: ["Erdbeere"], aliases: ["Strawberry"]))
        XCTAssertFalse(GameNames.finds("Brot", in: ["Krabbenbrühe"], aliases: ["Crab Broth"]))
        XCTAssertFalse(GameNames.finds("", in: ["Erdbeere"]))
    }

    func testRecipeSearchReadsOnlyPublicTables() async throws {
        let recipes = RecipeGuide(session: transport())
        let german = try await recipes.search("Brot", language: "deu")
        let alias = try await recipes.search("Crab Broth", language: "deu")
        let english = try await recipes.search("Bread", language: "eng")
        let miss = try await recipes.search("Private words", language: "eng")
        XCTAssertEqual(german.map(\.slug), ["orchard-bread"])
        XCTAssertEqual(alias.map(\.slug), ["crab-broth"])
        XCTAssertEqual(english.map(\.slug), ["orchard-bread"])
        XCTAssertTrue(miss.isEmpty)
    }

    func testGameNamesAndEnglishAliasesShareOneStackAndKeepCollisionsOpen() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let transport = transport()
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal,
            recipes: RecipeGuide(session: transport), gradeReader: CatalogueReader(session: transport))
        let tools = try await session.catalogue()
        let result = try await tools.perform("record_named_bag_counts", argumentsJSON: #"""
        {"language":"deu","readings":[{"name":"Erdbeeren","quantity":4},{"name":"Strawberry","quantity":4},
          {"name":"Birne","quantity":3},{"name":"Egg","quantity":1}]}
        """#)
        XCTAssertTrue(result.contains("Erdbeeren × 4") && result.contains("item.4") && result.contains("item.6"), result)
        let plan = try await journal.read(scope)
        XCTAssertEqual(plan.recordedIngredients.map(\.itemID), ["item.2"])
        let search = try await tools.perform("search_catalogue", argumentsJSON: #"{"language":"deu","query":"Strawberry"}"#)
        XCTAssertTrue(search.contains("Erdbeeren · item · catalogue ID item.2"), search)
        let names = try await tools.perform("match_catalogue_names", argumentsJSON: #"{"language":"deu","names":["Egg","Ei"]}"#)
        XCTAssertTrue(names.contains("Egg · ambiguous") && names.contains("Ei → Ei"), names)
        let invalid = try? await tools.perform("match_catalogue_names", argumentsJSON: #"{"language":"private","names":["Ei"]}"#)
        XCTAssertNil(invalid)
        await session.close()
    }

    func testGameIngredientAndEnglishAliasFindTheSameDishLocally() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let transport = transport()
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: PlayGoalJournal(),
            recipes: RecipeGuide(session: transport), gradeReader: CatalogueReader(session: transport))
        let tools = try await session.catalogue()
        for ingredient in ["Tomate", "Tomato"] {
            let menu = try await tools.perform("plan_dish_discoveries", argumentsJSON:
                #"{"language":"deu","ingredient":"\#(ingredient)"}"#)
            XCTAssertTrue(menu.contains("Frühstück") && menu.contains("Tomate · Ingredient label only"), menu)
        }
        let query = try await tools.perform("lookup_cooking_recipe", argumentsJSON: #"{"language":"deu","query":"Breakfast"}"#)
        XCTAssertTrue(query.contains("Frühstück (slug: breakfast)"), query)
        let book = try await tools.perform("compare_recipe_book", argumentsJSON: #"{"language":"deu","marks":{"Frühstück":"learned"}}"#)
        XCTAssertTrue(book.contains("Frühstück [recipe.1]"), book)
        await session.close()
    }

    func testOneBagChangeSurvivesReopeningAndUndoRespectsANewerCount() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("plan.json")
        let journal = PlayGoalJournal(file: file)
        let count = Date(timeIntervalSince1970: 1_700_000_000)
        let packet = Data(#"""
        {"format":"petit-player-v3","exported_at":"2026-03-01T10:00:00Z","goals":[],"observations":[],
         "crop_watches":[],"markets":{},"ingredient_counts":[
            {"uid":"42","server":"fixture","item_id":"crop.1","quantity":4,"observed_at":"2023-11-14T22:13:20Z"},
            {"uid":"42","server":"fixture","item_id":"item.2","quantity":5,"observed_at":"2023-11-14T22:13:20Z"},
            {"uid":"42","server":"fixture","item_id":"item.3","quantity":1,"observed_at":"2023-11-14T22:13:20Z"}]}
        """#.utf8)
        let preview = try await journal.previewPortablePlayer(packet, in: scope)
        _ = try await journal.restore(preview.plan)
        try await journal.recordGift(.init(name: "Vale", gift: "Potato", timing: .instant(count.addingTimeInterval(60))), in: scope)
        let reader = CatalogueReader(session: transport())
        let local = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, gradeReader: reader,
                                                      displayAdviceCards: true)
        let tools = try await local.catalogue()
        let id = UUID()
        let change = #"""
        {"change_id":"\#(id.uuidString)","changes":[{"name":"potatoes","direction":"gained","quantity":3},
          {"name":"strawberries","direction":"used","quantity":2},{"name":"egg","direction":"used","quantity":2},
          {"name":"pear","direction":"gained","quantity":1},{"name":"moss","direction":"gained","quantity":1}]}
        """#
        let reply = try await tools.reply("change_bag_by_name", argumentsJSON: change)
        let first = reply.text
        XCTAssertTrue(first.contains("undo_bag_change"), first)
        XCTAssertFalse(reply.displayText.contains("undo_bag_change"), reply.displayText)
        XCTAssertTrue(reply.displayText.contains("Potato"), reply.displayText)
        XCTAssertTrue(first.contains("Potato: 4 → 7"), first)
        XCTAssertTrue(first.contains("Strawberry: 5 → 3"), first)
        XCTAssertTrue(first.contains("below zero"), first)
        XCTAssertTrue(first.contains("Which one?"), first)
        XCTAssertTrue(first.contains("No exact match"), first)
        let plan = try await journal.read(scope)
        let potato = try XCTUnwrap(plan.recordedIngredients.first { $0.itemID == "crop.1" })
        XCTAssertEqual(potato.quantity, 7)
        XCTAssertEqual(potato.observedAt, count)
        XCTAssertTrue(plan.needsRecount(potato))
        XCTAssertEqual(plan.recordedIngredients.first { $0.itemID == "item.3" }?.quantity, 1)
        let backup = try await journal.exportPlan(in: scope)
        let restored = try await journal.previewPlan(backup, in: scope)
        XCTAssertNil(restored.incoming.bagChanges)
        await local.close()

        let reopened = PlayGoalJournal(file: file)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: reopened, gradeReader: reader)
        let again = try await session.catalogue()
        let replay = try await again.perform("change_bag_by_name", argumentsJSON: change)
        XCTAssertTrue(replay.contains("Already applied"), replay)
        let collision = try await again.perform("change_bag_by_name", argumentsJSON:
            #"{"change_id":"\#(id.uuidString)","changes":[{"name":"potatoes","direction":"gained","quantity":1}]}"#)
        XCTAssertTrue(collision.contains("another change"), collision)
        _ = try await again.perform("record_named_bag_counts", argumentsJSON: #"{"readings":[{"name":"Strawberry","quantity":9}]}"#)
        let undone = try await again.perform("undo_bag_change", argumentsJSON: #"{"change_id":"\#(id.uuidString)"}"#)
        XCTAssertTrue(undone.contains("Left alone. Current count 9"), undone)
        let retry = try await again.perform("change_bag_by_name", argumentsJSON: change)
        XCTAssertTrue(retry.contains("taken back"), retry)
        let final = try await reopened.read(scope)
        XCTAssertEqual(final.recordedIngredients.first { $0.itemID == "crop.1" }?.quantity, 4)
        XCTAssertEqual(final.recordedIngredients.first { $0.itemID == "item.2" }?.quantity, 9)
        await session.close()
    }

    func testRecapUsesEventTimeAndLeavesPrivatePagesOutOfPlaceCounts() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let journal = PlayGoalJournal()
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let end = start.addingTimeInterval(3600)
        let page = try await book.save(id: UUID(), in: scope, playerText: "Old words", happenedAt: start, place: "Bridge")
        _ = try await book.revise(page, in: scope, correction: "Moved the bench", allowsRecall: true, removingPictures: [])
        _ = try await book.save(id: UUID(), in: scope, playerText: "Secret", happenedAt: start, allowsRecall: false, place: "Bridge")
        _ = try await book.save(id: UUID(), in: scope, playerText: "Outside", happenedAt: end)
        try await journal.recordGift(.init(name: "Vale", gift: "Egg", timing: .day(containing: start, in: .gmt)), in: scope)
        let readings = [start, start.addingTimeInterval(30), end].enumerated().map { index, date in
            PlanetReading(role: role, source: "fixture", observedAt: date, counters: ["profile.level": index + 1])
        }
        let session = try await LocalPlanetSession.open(in: scope, readings: readings, goals: journal, memories: book)
        let tools = try await session.catalogue()
        let recap = try await tools.perform("what_did_i_do", argumentsJSON:
            #"{"since":"\#(start.ISO8601Format())","before":"\#(end.ISO8601Format())"}"#)
        XCTAssertTrue(recap.contains("Bridge (1 page)"), recap)
        XCTAssertTrue(recap.contains("Moved the bench"), recap)
        XCTAssertTrue(recap.contains("time unknown"), recap)
        XCTAssertTrue(recap.contains("1 → 2"), recap)
        for hidden in ["Old words", "Secret", "Outside", "2 → 3"] { XCTAssertFalse(recap.contains(hidden), recap) }
        let undated = try await tools.perform("what_did_i_do", argumentsJSON: #"{"before":"\#(end.ISO8601Format())"}"#)
        XCTAssertTrue(undated.contains("Moved the bench"), undated)
        XCTAssertFalse(undated.contains("Outside"), undated)
        _ = try await journal.save(PlayGoal(title: "Earlier goal", completed: true), in: scope)
        let goal = try await journal.change(.save, title: "Gift", in: scope)
        _ = try await journal.setCompleted(true, id: goal.id, in: scope)
        let today = try await tools.perform("what_did_i_do", argumentsJSON: #"{"period":"today","section":"goals_finished"}"#)
        XCTAssertTrue(today.contains("Only written down · Marked finished · Gift"), today)
        XCTAssertTrue(today.contains("no saved finish date"), today)
        XCTAssertFalse(today.contains("Earlier goal"), today)
        await session.close()
    }

    func testASeasonIsToldFromAllItsMonths() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        // Mid-month days, so the month is the same in every time zone.
        let days = (1...9).map { "2026-09-1\($0 - 1)" } + ["2026-10-10", "2026-10-11", "2026-10-12", "2026-11-10"]
        for day in days {
            let date = try XCTUnwrap(PlanetReading.instant(day + "T12:00:00Z"))
            _ = try await book.save(id: UUID(), in: scope, playerText: "Page \(day)", happenedAt: date)
        }
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: PlayGoalJournal(), memories: book)
        let tools = try await session.catalogue()
        let window = #""since":"2026-09-01T00:00:00Z","before":"2026-12-01T00:00:00Z""#
        let season = try await tools.perform("what_did_i_do", argumentsJSON: "{\(window)}")
        for words in ["pages · 13 saved", "6 of 13, picked from across the whole stretch", "2026-09: 9, 2026-10: 3, 2026-11: 1",
                      "Page 2026-09-10", "Page 2026-11-10", "see_more · section pages, offset 0"] {
            XCTAssertTrue(season.contains(words), season)
        }
        let ordered = try await tools.perform("what_did_i_do", argumentsJSON: "{\(window),\"section\":\"pages\"}")
        XCTAssertTrue(ordered.contains("Page 2026-09-11"), ordered)
        XCTAssertFalse(ordered.contains("Page 2026-11-10"), ordered)
        XCTAssertTrue(ordered.contains("see_more · section pages, offset 10"), ordered)
        await session.close()
    }

    func testIngredientGroupsAndGalleryCountsUseSeparateEvidence() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let transport = transport()
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal,
                                                       recipes: RecipeGuide(session: transport), gradeReader: CatalogueReader(session: transport))
        let tools = try await session.catalogue()
        let dish = try await tools.perform("resolve_quest_dish", argumentsJSON:
            #"{"dish_clue":"etwas mit Ei und Tomate","ingredient_clue":["Ei","Tomate"],"language":"deu"}"#)
        XCTAssertTrue(dish.contains("Frühstück · Ei + Gemüse · Pfanne · Chef Level 2"), dish)
        let none = try await tools.perform("resolve_quest_dish", argumentsJSON:
            #"{"dish_clue":"tomato and carrot","ingredient_clue":["tomato","carrot"]}"#)
        XCTAssertTrue(none.contains("No listed dish"), none)
        // A title the player almost has stays an answer when its other words are ingredients.
        let titled = try await tools.perform("resolve_quest_dish", argumentsJSON:
            #"{"dish_clue":"country breakfast with tomato and carrot"}"#)
        XCTAssertTrue(titled.contains("No listed dish"), titled)
        XCTAssertTrue(titled.contains("Country Breakfast [recipe.3] · possible name match"), titled)
        let gallery = try await tools.perform("plan_saved_museum_donations", argumentsJSON:
            #"{"reports":[{"reports":{"critter.1":"donated","critter.2":"not_donated"}},{"reports":{"critter.2":"donated"}}]}"#)
        XCTAssertTrue(gallery.contains("Aquarium · 3 published · 1 donated · 0 not donated · 1 unmarked (unknown) · 1 conflicting"), gallery)
        XCTAssertFalse(gallery.contains("Red Minnow"), gallery)
        let named = try await tools.perform("plan_saved_museum_donations", argumentsJSON: #"{"name_unmarked":true}"#)
        XCTAssertTrue(named.contains("Red Minnow"), named)
        XCTAssertTrue(named.contains("Use find_what_to_catch for what is out now"), named)
        let plan = try await journal.read(scope)
        XCTAssertTrue(plan.museumDonations.isEmpty)
        XCTAssertTrue(plan.recipeBookEntries.isEmpty)
        await session.close()
    }
}
