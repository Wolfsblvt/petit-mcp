import Foundation
@testable import PlanetCore
import PlanetTools
import XCTest

/// Reject every request except the seven whole tables and the selected language.
private final class OutfitAndCraftCatalogue: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, url.host == "api.miracleparade.com",
              let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              query.count == 1, query[0].name == "langs", ["eng", "deu,eng"].contains(query[0].value ?? "") else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let body: String
        switch url.path {
        case "/v1/clothing":
            body = #"""
            [{"id":"clothing.1","name":{"eng":"Lake Jeans","deu":"Seejeans"},"slot":{"value":"clothing:bottoms"},
              "colors":{"value":["color:blue"]},"styles":{"value":["style:cool"]}},
             {"id":"clothing.2","name":{"eng":"Lake Coat","deu":"Seemantel"},"slot":{"value":"clothing:top"},
              "colors":{"value":["color:blue"]},"styles":{"value":["style:cool"]}},
             {"id":"clothing.3","name":{"eng":"Snow Boots"},"slot":{"value":"clothing:footwear"},
              "colors":{"value":["color:blue"]},"styles":{"value":["style:youthful"]}},
             {"id":"clothing.4","name":{"eng":"Lake Skirt"},"slot":{"value":"clothing:bottoms"},
              "colors":{"value":["color:pink"]},"styles":{"value":["style:romantic"]}},
             {"id":"clothing.5","name":{"eng":"Berry Dress"},"slot":{"value":"clothing:one-piece"}}]
            """#
        case "/v1/datasets/outfit-sets":
            body = #"""
            {"sections":[{"rows":[{"set":{"eng":"Lake","deu":"See"},"count":4,
             "pieces":[{"ref":"clothing.1"},{"ref":"clothing.2"},{"ref":"clothing.3"},{"ref":"clothing.4"}]}]}]}
            """#
        case "/v1/datasets/shops":
            body = #"""
            {"sections":[{"id":"shop","rows":[
              {"item":[{"ref":"clothing.1"}],"price":100,"currency":{"eng":"Dough","deu":"Moneten"}},
              {"item":[{"ref":"clothing.2"}],"price":200,"currency":{"eng":"Dough","deu":"Moneten"}},
              {"item":[{"ref":"clothing.3"}],"price":150,"currency":{"eng":"Dough","deu":"Moneten"}},
              {"item":[{"ref":"clothing.4"}],"price":80,"currency":{"eng":"Dough","deu":"Moneten"}}]},
              {"id":"glenn-offers","rows":[{"item":[{"ref":"clothing.2"}],"price":20,"currency":{"eng":"Dough"}}]},
              {"id":"wardrobe","rows":[{"item":[{"ref":"clothing.2"}],"price":10,"currency":{"eng":"Token"}}]}]}
            """#
        case "/v1/furniture", "/v1/recipe", "/v1/forage", "/v1/critter":
            guard let fixture = Bundle.module.url(forResource: "craft-sale-tables", withExtension: "json", subdirectory: "Fixtures"),
                  let data = try? Data(contentsOf: fixture),
                  let tables = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let rows = tables[String(url.path.dropFirst(3))],
                  let encoded = try? JSONSerialization.data(withJSONObject: rows) else {
                client?.urlProtocol(self, didFailWithError: URLError(.cannotDecodeContentData))
                return
            }
            body = String(decoding: encoded, as: UTF8.self)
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

final class OutfitAndCraftTests: XCTestCase {
    private func reader() -> CatalogueReader {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OutfitAndCraftCatalogue.self]
        return CatalogueReader(session: URLSession(configuration: config))
    }

    func testWinterAndJeansUseSeparateSlotsAndOneBudget() async throws {
        let session = try await LocalPlanetSession.openGuides(gradeReader: reader())
        let tools = try await session.catalogue()
        let instructions = SproutVoice.gameplayInstructions(in: tools)
        XCTAssertTrue(instructions.contains("plan_outfit") && instructions.contains("find_crafts_from_my_bag"))
        let winter = try await tools.perform("plan_outfit", argumentsJSON: #"{"feel":"cool winter outfit in blue"}"#)
        XCTAssertTrue(winter.contains("Standing total · 450 Dough") && winter.contains("Standing total · 430 Dough"), winter)
        XCTAssertTrue(winter.contains("Catalogue · style youthful") && winter.contains("winter cue"), winter)
        XCTAssertTrue(winter.contains("Sprout’s mix") && !winter.contains("Token"), winter)
        let jeans = try await tools.perform("plan_outfit", argumentsJSON:
            #"{"wearing":["Lake Jeans"],"budget":{"amount":350,"currency":"Dough"}}"#)
        XCTAssertTrue(jeans.contains("shares cool style with Lake Jeans") && jeans.contains("350 Dough"), jeans)
        XCTAssertTrue(jeans.contains("Within budget") && !jeans.contains("Lake Skirt"), jeans)
        let partial = try await tools.perform("plan_outfit", argumentsJSON:
            #"{"wearing":["Lake Jeans"],"budget":{"amount":200,"currency":"Dough"}}"#)
        XCTAssertTrue(partial.contains("Open slots · footwear"), partial)
        XCTAssertTrue(partial.contains("Listed pieces subtotal · 200 Dough"), partial)
        XCTAssertFalse(partial.contains("Within budget"), partial)
        let named = try await tools.perform("plan_outfit", argumentsJSON:
            #"{"language":"deu","set_name":"See","wearing":["Seejeans"],"budget":{"amount":340,"currency":"Moneten"}}"#)
        XCTAssertTrue(named.contains("Seemantel") && named.contains("350 Moneten") && named.contains("10 Moneten short"), named)
        let unpriced = try await tools.perform("plan_outfit", argumentsJSON:
            #"{"pieces":["Berry Dress","Snow Boots"],"budget":{"amount":200,"currency":"Dough"}}"#)
        XCTAssertTrue(unpriced.contains("Unpriced for this check · Berry Dress") && !unpriced.contains("Within budget"), unpriced)
        let conflict = try await tools.perform("plan_outfit", argumentsJSON: #"{"pieces":["Berry Dress","Lake Jeans"]}"#)
        XCTAssertTrue(conflict.contains("one piece per slot"), conflict)
        await session.close()
    }

    func testSpokenCountsKeepSomeOpenAndGardenFiltersTheBed() async throws {
        let session = try await LocalPlanetSession.openGuides(gradeReader: reader())
        let tools = try await session.catalogue()
        let result = try await tools.perform("find_crafts_from_my_bag", argumentsJSON:
            #"{"place":"garden","said_counts":[{"name":"Wood","quantity":30},{"name":"Stone","quantity":null}]}"#)
        XCTAssertTrue(result.contains("Covered · 1") && result.contains("Garden Chair") && !result.contains("Bed"), result)
        XCTAssertTrue(result.contains("need 5 · have 30") && result.contains("need 4 · count and shortfall open"), result)
        XCTAssertTrue(result.contains("Mining") && result.contains("Memo reward") && result.contains("Maximum crafts open"), result)
        let bench = try await tools.perform("find_crafts_from_my_bag", argumentsJSON:
            #"{"language":"deu","item":"Gartenbank","crafts":2,"said_counts":[{"name":"Holz","quantity":9},{"name":"Stein","quantity":0}]}"#)
        XCTAssertTrue(bench.contains("need 10 · have 9 · missing 1") && bench.contains("missing 8"), bench)
        XCTAssertTrue(bench.contains("Abbauen") && bench.contains("Memo-Belohnung"), bench)
        let some = try await tools.perform("find_crafts_from_my_bag", argumentsJSON:
            #"{"said_counts":[{"name":"Wood","quantity":5},{"name":"Stone"}]}"#)
        let mayWork = try XCTUnwrap(some.range(of: "Garden Bench"), some)
        let oneShort = try XCTUnwrap(some.range(of: "Garden Chair"), some)
        XCTAssertLessThan(mayWork.lowerBound, oneShort.lowerBound, some)
        let uncertain = try await tools.perform("find_crafts_from_my_bag", argumentsJSON:
            #"{"item":"bench","said_counts":[{"name":"Wood","quantity":30},{"name":"forage.1","quantity":1},{"name":"Stone","quantity":4}]}"#)
        XCTAssertTrue(uncertain.contains("conflicting counts") && uncertain.contains("Covered · 0"), uncertain)
        let ambiguous = try await tools.perform("find_crafts_from_my_bag", argumentsJSON:
            #"{"said_counts":[{"name":"Timber","quantity":30}]}"#)
        let both = try await tools.perform("find_crafts_from_my_bag", argumentsJSON:
            #"{"said_counts":[{"name":"Wood","quantity":30},{"name":"Stone","quantity":20}]}"#)
        let bothMaterials = try XCTUnwrap(both.range(of: "Garden Bench"), both)
        let woodOnly = try XCTUnwrap(both.range(of: "Garden Chair"), both)
        XCTAssertTrue(both.contains("Covered · 3") && bothMaterials.lowerBound < woodOnly.lowerBound, both)
        XCTAssertTrue(ambiguous.contains("Confirm Timber") && ambiguous.contains("if confirmed") && ambiguous.contains("Covered · 0"), ambiguous)
        await session.close()
    }

    func testOnlyOpenPlanetCountsAndNoWriteBack() async throws {
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "one"))
        let data = Data(#"""
        {"format":"petit-player-v3","exported_at":"2026-03-01T10:00:00Z","goals":[],"observations":[],
         "crop_watches":[],"markets":{},"ingredient_counts":[
            {"uid":"42","server":"one","item_id":"forage.1","quantity":30,"observed_at":"2026-03-01T10:00:00Z"},
            {"uid":"42","server":"one","item_id":"forage.2","quantity":4,"observed_at":"2026-03-01T10:00:00Z"},
            {"uid":"42","server":"one","item_id":"clothing.1","quantity":1,"observed_at":"2026-03-01T10:00:00Z"}
         ]}
        """#.utf8)
        let preview = try await journal.previewPortablePlayer(data, in: scope)
        _ = try await journal.restore(preview.plan)
        let before = try await journal.read(scope)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, gradeReader: reader())
        let tools = try await session.catalogue()
        let saved = try await tools.perform("find_crafts_from_my_bag", argumentsJSON: #"{"item":"bench","use_saved":true}"#)
        XCTAssertTrue(saved.contains("Covered · 1") && saved.contains("2026-03-01"), saved)
        let open = try await tools.perform("find_crafts_from_my_bag", argumentsJSON:
            #"{"item":"bench","use_saved":true,"said_counts":[{"name":"Stone"}]}"#)
        XCTAssertTrue(open.contains("Covered · 0") && open.contains("count and shortfall open"), open)
        let leftovers = try await tools.perform("find_crafts_from_my_bag", argumentsJSON:
            #"{"item":"bench","said_counts":[{"name":"Wood","quantity":2}]}"#)
        XCTAssertTrue(leftovers.contains("missing 3") && !leftovers.contains("2026-03-01"), leftovers)
        let outfit = try await tools.perform("plan_outfit", argumentsJSON:
            #"{"pieces":["Lake Jeans","Lake Coat"],"use_saved":true}"#)
        XCTAssertTrue(outfit.contains("Standing total · 200 Dough") && outfit.contains("Missing · Lake Coat"), outfit)
        let after = try await journal.read(scope)
        XCTAssertEqual(before, after)
        await session.close()
    }

    func testCraftSalePricesTheSameBagAsTheServersAndKeepsUnknownCountsOpen() async throws {
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "one"))
        let data = Data(#"""
        {"format":"petit-player-v3","exported_at":"2026-03-01T10:00:00Z","goals":[],"observations":[],
         "crop_watches":[],"markets":{},"ingredient_counts":[
            {"uid":"42","server":"one","item_id":"forage.1","quantity":30,"observed_at":"2026-03-01T10:00:00Z"},
            {"uid":"42","server":"one","item_id":"forage.2","quantity":4,"observed_at":"2026-03-01T10:00:00Z"}
         ]}
        """#.utf8)
        let preview = try await journal.previewPortablePlayer(data, in: scope)
        _ = try await journal.restore(preview.plan)
        let plan = try await journal.read(scope)
        let catalogueReader = reader()
        let page = try await CraftGuide.sales(.init(), using: catalogueReader, plan: plan)
        XCTAssertEqual(page.groups[0].choices.map(\.name), ["Bed", "Garden Bench"])
        XCTAssertTrue(page.groups[0].choices[1].summary.contains("furniture 80 vs materials 22 Dough · 58 Dough more"))
        XCTAssertTrue(page.groups[2].choices[0].summary.contains("furniture 8 vs materials 12 Dough · 4 Dough less"))
        XCTAssertTrue(page.notes[0].contains("Try selling one piece"))

        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, gradeReader: catalogueReader)
        let tools = try await session.catalogue()
        let first = try await tools.perform("plan_play_session", argumentsJSON: "{}")
        XCTAssertTrue(first.contains("Counted bag saved") && first.contains("furniture is worth crafting for Dough"), first)
        let reserved = try await tools.perform("find_crafts_from_my_bag", argumentsJSON:
            #"{"use_saved":true,"for_dough":true,"keep_in_bag":{"forage.1":25},"said_counts":[{"name":"Stone"}]}"#)
        XCTAssertTrue(reserved.contains("5 crafts from free stock") && reserved.contains("25 set aside"), reserved)
        XCTAssertTrue(reserved.contains("Garden Bench · Per craft") && reserved.contains("Maximum crafts open"), reserved)
        XCTAssertTrue(reserved.contains("Garden Chair · Per craft") && reserved.contains("free stock falls short"), reserved)
        let after = try await journal.read(scope)
        XCTAssertEqual(plan, after)
        let recipes = try await catalogueReader.read([RecipeGuide.Recipe].self, path: "recipe", route: "recipe-list",
                                                     params: [], language: "eng")
        let chair = try XCTUnwrap(recipes.first { $0.slug == "fixture-chair" })
        _ = try await journal.change(.save, title: "Keep wood for my chair", recipe: SavedRecipe(chair), in: scope)
        let planned = try await tools.perform("find_crafts_from_my_bag", argumentsJSON: #"{"use_saved":true,"for_dough":true}"#)
        XCTAssertTrue(planned.contains("24 crafts from free stock") && planned.contains("6 set aside"), planned)
        await session.close()
    }
}
