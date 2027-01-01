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
        case "/v1/datasets/achievements?langs=deu,eng":
            body = #"""
            {"sections":[{"rows":[
                {"name":{"eng":"Bug Wrangler"},"goal":{"eng":"Catch insects"},"tier":1,"count":25,"points":200},
                {"name":{"eng":"Furniture Color"},"goal":{"eng":"Dye furniture","deu":"Möbel färben"},"tier":2,"count":20,"points":200},
                {"name":{"eng":"Furniture Color"},"goal":{"eng":"Dye furniture","deu":"Möbel färben"},"tier":1,"count":10,"points":100},
                {"name":{"eng":"Home Decor Star"},"goal":{"eng":"Reach a Home Rating of"},"tier":1,"count":380,"points":100},
                {"name":{"eng":"Recipe Supplier"},"goal":{"eng":"Discover more recipes"},"tier":1,"count":5,"points":100}
            ]}]}
            """#
        case "/v1/datasets/omnidex?langs=deu,eng":
            body = #"""
            {"sections":[{"id":"collection-milestones","rows":[
              {"category":{"eng":"Fish"},"count":30,"reward":[{"name":{"eng":"Omni-Voucher"},"qty":10}]},
              {"category":{"eng":"Fish"},"count":60,"reward":[{"name":{"eng":"Omni-Voucher"},"qty":20}]},
              {"category":{"eng":"Insects"},"count":12,"reward":[{"name":{"eng":"Dough"},"qty":500}]}]}]}
            """#
        case "/v1/datasets/upgrades?langs=deu,eng", "/v1/datasets/upgrades?langs=eng":
            body = #"""
            {"sections":[{"id":"my-house","rows":[
              {"house":{"eng":"Small Cottage"},"unlock":{"eng":"No Home Rating needed"},"days":1,"cost":[{"name":{"eng":"Dough"},"qty":1200}]},
              {"house":{"eng":"Cozy Villa","deu":"Gemütliche Villa"},"unlock":{"eng":"Reach a Home Rating of 1,000"},"days":1,"storage":300,
               "cost":[{"name":{"eng":"Dough","deu":"Teig"},"qty":150000}]}]}]}
            """#
        case "/v1/news?langs=deu,eng&limit=20":
            body = #"""
            [{"officialId":"10","date":"2026-03-08","title":{"eng":"Garden","deu":"Garten"}},
             {"officialId":"11","date":"2026-02-01","title":{"eng":"Old notice"}},
             {"officialId":"12","date":"2026-04-01","title":{"eng":"Future notice"}}]
            """#
        case "/v1/datasets/events?langs=deu,eng":
            body = #"""
            {"sections":[{"rows":[
              {"id":"a","name":{"eng":"Festival","deu":"Fest"},"start":"2026-02-20","end":"2026-03-04"},
              {"id":"b","name":{"eng":"Market","deu":"Markt"},"start":"2026-03-01","end":"2026-03-15"},
              {"id":"c","name":{"eng":"Open"},"start":"2026-03-01","untilClaimed":"yes"},
              {"id":"d","name":{"eng":"Future event"},"start":"2026-03-11","end":"2026-03-12"}]}]}
            """#
        case "/v1/datasets/redeem-codes?langs=eng":
            body = #"{"sections":[{"id":"codes","rows":[{"code":"TRYME"},{"code":"COINS","reward":{"eng":"Stone ×10, Dough ×100"}},{"code":"CLOSED","reward":{"eng":"Dough ×50"},"state":"expired"}]}]}"#
        case "/v1/search-index?lang=deu&langs=deu,eng":
            body = #"[{"id":"crop.1","kind":"crop","name":"Birne"},{"id":"forage.50000","kind":"forage","name":"Unkraut"},{"id":"forage.9","kind":"forage","name":"Veilchen"}]"#
        case "/v1/search-index?lang=eng&langs=eng":
            body = #"[{"id":"crop.1","kind":"crop","name":"Pear"},{"id":"recipe.77","kind":"recipe","name":"Oven-Baked Potato"},{"id":"critter.2","kind":"critter","name":"Summer bug"}]"#
        case "/v1/crop?langs=deu,eng":
            body = #"[{"id":"crop.1","name":{"eng":"Pear","deu":"Birne"},"sellPrice":{"value":5}}]"#
        case "/v1/neighbor?langs=deu,eng":
            body = #"""
            [{"id":"neighbor.1","slug":"fern","kind":"neighbor","name":{"eng":"Fern","deu":"Farn"},"lovedGifts":[{"id":"crop.1"}]},
             {"id":"neighbor.2","slug":"cove","kind":"neighbor","name":{"eng":"Cove"},"likedGifts":[{"id":"crop.1"}],
              "birthday":{"value":{"month":3,"day":5}}}]
            """#
        case "/v1/recipe?langs=deu,eng":
            body = #"""
            [{"id":"recipe.1","slug":"pie","name":{"eng":"Pie","deu":"Kuchen"},
              "extra":[{"label":{"eng":"Ingredients"},"value":{"eng":"Pear + Pear"}}]},
             {"id":"recipe.2","slug":"drink","name":{"eng":"Juice","deu":"Saft"},
              "extra":[{"label":{"eng":"Ingredients"},"value":{"eng":"Pear"}}]}]
            """#
        case "/v1/datasets/cooking?langs=deu,eng":
            body = #"{"sections":[{"id":"dishes","rows":[{"dish":[{"ref":"recipe.1","name":{"eng":"Pie","deu":"Kuchen"}}],"priceLow":18,"priceHigh":30}]},{"id":"proficiency","rows":[{"level":1,"from":0,"price":0},{"level":2,"from":10,"price":10},{"level":3,"from":50,"price":15},{"level":4,"from":100,"price":20}]}]}"#
        case "/v1/critter?langs=deu,eng":
            body = #"""
            [{"id":"critter.1","kind":"critter","category":"fish","name":{"eng":"Eel","deu":"Aal"},"habitat":"Sea",
              "sellPrice":{"value":90},"spawn":[{"seasons":["winter"],"hours":[[20,24]]}]},
             {"id":"critter.2","kind":"critter","category":"bug","name":{"eng":"Summer bug"},"rarity":{"game":3,"value":3},"habitat":"Trees",
              "description":{"eng":"A glowing bug with striped wings."},
              "sellPrice":{"value":120},"spawn":[{"seasons":["summer"]}]}]
            """#
        case "/v1/forage?langs=deu,eng":
            body = #"""
            [{"id":"forage.5","name":{"eng":"Ore","deu":"Erz"},"sellPrice":{"value":40},"extra":[{"label":{"eng":"Dropped by"},"value":{"eng":"Rock"}}]},
             {"id":"forage.9","name":{"eng":"Violet","deu":"Veilchen"},"description":{"eng":"A small purple bloom."},"extra":[{"label":{"eng":"Type"},"value":{"eng":"Flower"}}]},
             {"id":"forage.50000","name":{"eng":"Wildgrass","deu":"Unkraut"}}]
            """#
        case "/v1/item?langs=deu,eng":
            body = "[]"
        case "/v1/clothing?langs=eng", "/v1/clothing?langs=deu,eng":
            body = #"[{"id":"clothing.5","name":{"eng":"Berry Hat"},"category":"hat"}]"#
        case "/v1/furniture?langs=eng", "/v1/furniture?langs=deu,eng":
            body = #"""
            [{"id":"furniture.1","kind":"furniture","name":{"eng":"Sample Bench","deu":"Musterbank"},"buyPrice":{"value":21},
              "setTheme":{"value":"Hearthside"},"subCategory":"Seating","footprint":{"value":{"w":2,"h":1}},
              "colors":{"value":["color:brown"]},"materials":{"value":["material:wood"]},
              "extra":[{"label":{"eng":"Obtained from"},"value":{"eng":"Town shop"}}]},
             {"id":"furniture.2","kind":"furniture","name":{"eng":"Sample Seat"}},
             {"id":"furniture.3","kind":"furniture","name":{"eng":"Sample Seat"}},
             {"id":"furniture.7","kind":"furniture","name":{"eng":"Sample Arch"},"buyPrice":{"value":900},
              "extra":[{"label":{"eng":"Obtained from"},"value":{"eng":"Redeemed at Giftarium"}}]},
             {"id":"furniture.8","kind":"furniture","name":{"eng":"Sample Lamp"},"setTheme":{"value":"Hearthside"},
              "subCategory":"Lighting","colors":{"value":["color:brown"]},"materials":{"value":["material:wood"]},
              "extra":[{"label":{"eng":"Type","deu":"Typ"},"value":{"eng":"Lighting","deu":"Beleuchtung"}},
                       {"label":{"eng":"How to get"},"value":{"eng":"Glenn's Goods"}}]},
             {"id":"furniture.9","name":{"eng":"Hearthside Bed"},"subCategory":"Beds","footprint":{"value":{"w":3,"h":2}},
              "setTheme":{"value":"Hearthside"},"colors":{"value":["color:brown"]},"materials":{"value":["material:wood"]}},
             {"id":"furniture.10","name":{"eng":"Wicker Chair"},"recipe":{"id":"recipe.53"},"materials":{"value":["material:natural-fiber"]}},
             {"id":"furniture.11","name":{"eng":"Garden Pond"},"category":"outdoor","setTheme":{"value":"Hearthside"}}]
            """#
        case "/v1/datasets/furniture-dyeing?langs=eng":
            body = #"{"sections":[{"id":"how-it-works","rows":[{"rule":{"eng":"Pick Dye at the DIY Bench."}},{"rule":{"eng":"It costs Color Cans."}}]},{"id":"dyeable","rows":[{"set":{"eng":"Sample Lane"},"pieces":[{"ref":"furniture.1","name":{"eng":"Sample Bench"}}]}]}]}"#
        case "/v1/furniture/sample-bench?langs=eng":
            body = #"{"id":"furniture.1","buyPrice":{"value":21},"name":{"eng":"Sample Bench"}}"#
        case "/v1/datasets/home-rating?langs=eng":
            body = #"""
            {"sections":[{"id":"criteria","rows":[
              {"criterion":{"eng":"Pieces from one set"},"check":{"eng":"2 or more pieces"},"points":20,"cap":80},
              {"criterion":{"eng":"Pieces from one set"},"check":{"eng":"3 or more pieces"},"points":50,"cap":80},
              {"criterion":{"eng":"Variety of sets"},"check":{"eng":"Use furniture from 2 or more different sets."},"points":25},
              {"criterion":{"eng":"Matching style"},"check":{"eng":"2 or more pieces"},"points":35}]},
              {"id":"star-levels","rows":[{"rank":{"eng":"Decor ★2"},"score":350,"unlocks":{"eng":"Bigger houses"}}]}]}
            """#
        case "/v1/entities?ids=material.10&langs=eng":
            body = #"[{"id":"material.10","name":{"eng":"Fixture wood"}}]"#
        case "/v1/recipe?langs=eng":
            body = #"""
            [{"id":"recipe.50","slug":"bench","name":{"eng":"Bench"},"output":{"id":"furniture.1"},"outputQty":2,
              "materials":[{"qty":3,"item":{"id":"material.10","name":{"eng":"Fixture wood"}}}]},
             {"id":"recipe.51","slug":"lookalike","name":{"eng":"Lookalike"},"output":{"id":"furniture.4"},"outputQty":1},
             {"id":"recipe.52","slug":"stool","name":{"eng":"Stool"},"output":{"id":"furniture.5"},"outputQty":1},
             {"id":"recipe.53","slug":"wicker-chair","name":{"eng":"Wicker Chair"},"output":{"id":"furniture.10"},"outputQty":1,
              "materials":[{"qty":2,"item":{"id":"forage.5","name":{"eng":"Ore"}}},{"qty":4,"item":{"id":"forage.9","name":{"eng":"Violet"}}}]}]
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
        case "/v1/datasets/neighbor-services?langs=eng", "/v1/datasets/neighbor-services?langs=deu,eng":
            body = #"""
            {"sections":[{"id":"giftarium","columns":[],"rows":[
              {"item":[{"ref":"furniture.2"}],"price":[{"qty":6,"name":{"eng":"Omni-Voucher"}}],"stand":{"eng":"Rotates daily"}},
              {"item":[{"ref":"furniture.7"}],"price":[{"qty":15,"name":{"eng":"Omni-Voucher"}}]}]}]}
            """#
        case "/v1/retrieve?lang=eng&langs=eng&limit=4&q=Omni-Voucher shop redemption prices",
             "/v1/retrieve?lang=eng&langs=eng&limit=4&q=Footprint shop redemption prices":
            body = #"{"chunks":[{"title":"Public guide","path":"/guides/fixture","text":"Check the rotating shelves in game."}]}"#
        case "/v1/currency?langs=eng":
            body = #"[{"id":"currency.200003","name":{"eng":"Footprint"}}]"#
        case "/v1/datasets/quests?langs=deu,eng":
            body = #"""
            {"sections":[{"id":"planet-memos","rows":[
              {"memo":{"eng":"More New Kitchen Appliances","deu":"Neue Geräte"},
               "unlock":{"eng":"Visit the workshop.","deu":"Besuche die Werkstatt."}}]}]}
            """#
        case "/v1/datasets/quests?langs=eng":
            body = #"""
            {"sections":[{"id":"neighbor-memos","rows":[
              {"memo":{"eng":"More New Kitchen Appliances"},"description":{"eng":"Visit the workshop."}}]}]}
            """#
        case "/v1/datasets/crop-grades?langs=eng", "/v1/datasets/crop-grades?langs=deu,eng", "/v1/datasets/crop-grades?langs=fra,eng":
            body = #"""
            {"sections":[{"id":"crops","rows":[
              {"crop":{"eng":"Wheat","deu":"Weizen"},"seed":[{"name":{"eng":"Wheat Seeds","deu":"Weizensamen"}}],"stages":1,"seed_price":2,"limit":20},
              {"crop":{"eng":"Tomato","deu":"Tomate"},"stages":2,"seed_price":2},
              {"crop":{"eng":"Moonberry","deu":"Mondbeere"},"seed":[{"name":{"eng":"Moonberry Seeds"}}],"stages":2},
              {"crop":{"eng":"Sunbean"},"stages":"unknown"}]},
              {"id":"wheat","title":{"eng":"Wheat"},"rows":[
                {"grade":{"eng":"Regular"},"sell":10,"market_low":5,"market_high":20},
                {"grade":{"eng":"Dreamcrown"},"sell":100}]},
              {"id":"tomato","title":{"eng":"Tomato"},"rows":[
                {"grade":{"eng":"Stunted"},"sell":1},{"grade":{"eng":"Regular"},"sell":20},
                {"grade":{"eng":"Dreamcrown"},"sell":200}]},
              {"id":"moonberry","title":{"eng":"Moonberry"},"rows":[{"grade":{"eng":"Regular"},"sell":20}]}]}
            """#
        case "/v1/datasets/calendar?langs=deu,eng":
            body = #"""
            {"market":[{"start":"2999-03-08T06:00:00","end":"2999-03-15T05:59:59","groups":[{"crops":[{"eng":"Moonberry"}]}]}]}
            """#
        case "/v1/datasets/calendar?langs=eng":
            body = #"""
            {"seasons":[{"start":"2000-01-01T06:00:00","end":"2100-01-01T05:59:59","season":"winter"}],"market":[
              {"start":"2026-03-01T06:00:00","end":"2026-03-08T05:59:59","groups":[{"crops":[{"eng":"Tomato"}]}]},
              {"start":"2026-03-08T06:00:00","end":"2026-03-15T05:59:59","groups":[{"crops":[{"eng":"Wheat"}]}]},
              {"start":"2026-05-01T06:00:00","end":"2026-05-08T05:59:59","groups":[{"crops":[{"eng":"Tomato"}]}]}]}
            """#
        case "/v1/datasets/shops?langs=eng", "/v1/datasets/shops?langs=deu,eng":
            body = #"""
            {"sections":[{"id":"glenn-furniture","title":{"eng":"Glenn’s Goods"},"rows":[
              {"item":[{"ref":"furniture.1"}],"price":300,"currency":{"eng":"Dough"}},
              {"item":[{"ref":"furniture.8"}],"price":50,"currency":{"eng":"Dough"}},
              {"item":[{"ref":"furniture.9"}],"price":900,"currency":{"eng":"Dough"}},
              {"item":[{"ref":"furniture.1"}],"price":13},
              {"item":[{"ref":"furniture.1"}],"price":17,"currency":{"eng":" "}}]},
              {"id":"loomix","title":{"eng":"Loomix Mart"},"rows":[
              {"item":[{"ref":"furniture.10"}],"price":700,"currency":{"eng":"Footprint"}}]},
              {"id":"loomix-hairstyles","title":{"eng":"Loomix Mart: Hairstyles"},"rows":[
              {"item":[{"name":{"eng":"Lake Curls","deu":"Seelocken"}}],"price":400,"currency":{"eng":"Footprint","deu":"Spuren"},"limit":1},
              {"item":[{"name":{"eng":"Cloud Fringe"}}],"price":500,"currency":{"eng":"Footprint"}},
              {"item":[{"name":{"eng":"No Currency"}}],"price":1}]},
              {"id":"loomix-event","title":{"eng":"Loomix Mart: Festival"},"rows":[
              {"item":[{"ref":"clothing.5","name":{"eng":"Berry Hat"}}],"price":150,"currency":{"eng":"Footprint"},"restocks":{"eng":"Limited time"}}]},
              {"id":"glenn-crop-seeds","title":{"eng":"Glenn’s Goods: Crop seeds"},"rows":[
              {"item":[{"name":{"eng":"Wheat Seeds"}}],"price":2,"currency":{"eng":"Dough"},"restocks":{"eng":"Always in stock once unlocked"}}]},
              {"id":"box-contents","rows":[{"item":[{"name":{"eng":"Surprise"}}],"price":0,"currency":{"eng":"Footprint"}}]},
              {"id":"glenn-offers","rows":[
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

/// A phone with no connection. Only a copy already on the device can answer.
private final class NoConnection: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
}

final class NativeToolParityTests: XCTestCase {
    private func guide() -> RecipeGuide {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ParityCatalogue.self]
        return RecipeGuide(session: URLSession(configuration: config))
    }

    private func reader() -> CatalogueReader {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ParityCatalogue.self]
        return CatalogueReader(session: URLSession(configuration: config))
    }

    private func neighbors() -> NeighborGuide {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ParityCatalogue.self]
        return NeighborGuide(session: URLSession(configuration: config))
    }

    func testSpendingGuideAddsPricesOrShelfSummariesWithoutSendingTheQuestion() async throws {
        let session = try await LocalPlanetSession.openGuides(gradeReader: reader())
        let tools = try await session.catalogue()
        let vouchers = try await tools.perform("search_game_guides",
            argumentsJSON: #"{"query":"What should I spend my 38 Omni-Vouchers on after Fern's private picnic?"}"#)
        XCTAssertTrue(vouchers.contains("6 Omni-Voucher") && vouchers.contains("15 Omni-Voucher"), vouchers)
        XCTAssertTrue(vouchers.contains("Rotates daily"), vouchers)
        XCTAssertTrue(vouchers.contains("Check today’s stock"), vouchers)
        XCTAssertTrue(vouchers.contains("https://miracleparade.com/guides/fixture"), vouchers)
        XCTAssertFalse(vouchers.contains("private picnic"), vouchers)

        let footprints = try await tools.perform("search_game_guides",
            argumentsJSON: #"{"query":"What can I buy with Footprints?"}"#)
        XCTAssertTrue(footprints.contains("loomix-hairstyles") && footprints.contains("loomix-event"), footprints)
        XCTAssertTrue(footprints.contains("Cheapest"), footprints)
        XCTAssertFalse(footprints.contains("Cloud Fringe"), footprints)
        await session.close()
    }

    func testGameGuideSearchReturnsRebellaStoneAnswerInSelectedGerman() async throws {
        let defaults = UserDefaults.standard
        let previousLanguage = defaults.string(forKey: GameLanguage.preferenceKey)
        defaults.set("deu", forKey: GameLanguage.preferenceKey)
        defer {
            if let previousLanguage { defaults.set(previousLanguage, forKey: GameLanguage.preferenceKey) }
            else { defaults.removeObject(forKey: GameLanguage.preferenceKey) }
        }

        let session = try await LocalPlanetSession.openGuides(gradeReader: reader())
        let tools = try await session.catalogue()
        let answer = try await tools.perform("search_game_guides",
            argumentsJSON: #"{"query":"Welche Steine kann Rebella heute öffnen?"}"#)
        XCTAssertTrue(answer.contains("Rebella kann pro Tag drei Steine öffnen"), answer)
        XCTAssertTrue(answer.contains("keine Garantie"), answer)
        XCTAssertTrue(answer.contains("https://tooltip.gg/petit-planet/tutorials/how-do-i-have-rebella-guess-the-quality-of-stones-and-crack-them-open/"), answer)
        XCTAssertFalse(answer.contains("Miracle Parade returned no matching guide passages"), answer)
        await session.close()
    }

    func testAchievementsUseDatedCountsAndOneCallReports() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "one"))
        let journal = PlayGoalJournal()
        let mark = RecipeBookEntry(uid: "42", server: "one", recipeID: "recipe.1", name: "Pie",
                                   mark: .learned, observedAt: "2026-01-01T00:00:00Z")
        try await journal.recordRecipeBook([mark], in: scope)
        let card = PlanetReading(role: try XCTUnwrap(scope.role), source: "Card", observedAt: .now,
                                 counters: ["record_card.home_rating": 379, "omnidex.recent_achievement_score": 25])
        let session = try await LocalPlanetSession.open(in: scope, readings: [card], goals: journal, gradeReader: reader())
        let tools = try await session.catalogue()
        XCTAssertTrue(tools.selectionIndex.contains("plan_achievements · Close or easy achievements tonight"))
        XCTAssertTrue(SproutVoice.gameplayInstructions(in: tools).contains("For easy achievements tonight"))
        let shortlist = try await tools.perform("plan_achievements", argumentsJSON: #"{"language":"deu"}"#)
        let achievements = try await AchievementGuide.shortlist(query: "", count: nil, language: "deu",
            readings: [card], plan: journal.read(scope), reader: reader())
        XCTAssertEqual(achievements.text, shortlist)
        XCTAssertEqual(achievements.rows.map(\.rank), [.measured, .bounded, .unknown, .unknown])
        XCTAssertTrue(achievements.rows[0].details.contains("1 left"))
        XCTAssertTrue(achievements.rows[1].details.contains("at most 4 left"))
        XCTAssertTrue(shortlist.hasPrefix("Home Decor Star"), shortlist)
        XCTAssertTrue(shortlist.contains("1 left"))
        XCTAssertTrue(shortlist.contains("At least 1"))
        XCTAssertTrue(shortlist.contains("at most 4 left"))
        let ideas = shortlist.components(separatedBy: "\n").filter { $0.contains("Gap unknown") }
        XCTAssertEqual(ideas.map { String($0.prefix(while: { $0 != " " })) }, ["Furniture", "Bug"])
        let dyed = try await tools.perform("plan_achievements", argumentsJSON: #"{"query":"Möbel färben","count":12,"language":"deu"}"#)
        XCTAssertTrue(dyed.contains("Next tier 2 · 20 · 200 points · 8 left"), dyed)
        let repeatQuery = try await tools.perform("plan_achievements", argumentsJSON: #"{"query":"Dye furniture","language":"deu"}"#)
        XCTAssertTrue(repeatQuery.contains("First tier 1 · 10 · 100 points · Then tier 2 · 20 · 200 points · Gap unknown"), repeatQuery)
        await session.close()

        let guides = try await LocalPlanetSession.openGuides(gradeReader: reader())
        let publicTools = try await guides.catalogue()
        let bugs = try await publicTools.perform("plan_achievements", argumentsJSON: #"{"query":"Bug Wrangler","language":"deu"}"#)
        XCTAssertTrue(bugs.contains("First tier 1 · 25 · 200 points · Gap unknown"), bugs)
        XCTAssertTrue(bugs.contains("Miracle Parade"))
        await guides.close()
    }

    func testReturningWithoutReadingsFiltersPublicPagesLocally() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "one"))
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: PlayGoalJournal(), gradeReader: reader())
        let tools = try await session.catalogue()
        let name = "get_returning_player_brief"
        let answer = try await tools.perform(name, argumentsJSON:
            #"{"since":"2026-03-01T10:00:00+02:00","game_date":"2026-03-10","language":"deu","include_game":true}"#)
        XCTAssertTrue(answer.hasPrefix("First check · Check Markt"), answer)
        for expected in ["Fest", "Garten", "Ended since", "Until claimed", "TRYME", "Your changes"] {
            XCTAssertTrue(answer.contains(expected), answer)
        }
        for excluded in ["Old notice", "Future", "CLOSED"] { XCTAssertFalse(answer.contains(excluded), answer) }
        let saved = try await tools.perform(name, argumentsJSON: "{}")
        XCTAssertFalse(saved.contains("First check"), saved)
        let recent = try await tools.perform(name, argumentsJSON: #"{"away_days":14,"language":"deu"}"#)
        XCTAssertTrue(recent.contains("TRYME") && recent.contains("Your changes"), recent)
        await session.close()
    }

    func testPublicRecapKeepsCodesWhenTheOtherTablesFail() async throws {
        let session = try await LocalPlanetSession.openGuides(gradeReader: reader())
        let tools = try await session.catalogue()
        let answer = try await tools.perform("get_returning_player_brief", argumentsJSON: #"{"away_days":14}"#)
        XCTAssertTrue(answer.contains("TRYME") && answer.contains("Events unavailable"), answer)
        XCTAssertTrue(answer.contains("Notices unavailable"), answer)
        XCTAssertFalse(answer.contains("Your changes"), answer)
        let plain = try await tools.perform("get_returning_player_brief", argumentsJSON: "{}")
        XCTAssertTrue(plain.contains("TRYME"), plain)
        await session.close()
    }

    func testDoughKeepsMissingPricesDistinctFromNoMatches() async throws {
        let reader = CatalogueReader(sampleTables: ["forage": Data("[]".utf8)])
        let plan = try await reader.doughPlan(plan: nil, question: .init(hour: 22), shop: nil, priceTime: .now)
        XCTAssertEqual(plan.unavailable, ["critter"])
        XCTAssertTrue(plan.checks.contains { $0.contains("Unavailable tables") })
        XCTAssertEqual(plan.gathering, ["No priced gathering clues matched."])
    }

    func testDoughUsesOneBagForTheEveningAndLeavesItUnsaved() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "one"))
        let journal = PlayGoalJournal()
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, gradeReader: reader())
        let tools = try await session.catalogue()
        let name = "plan_earn_dough"
        XCTAssertTrue(tools.selectionIndex.contains("plan_earn_dough · Earn the most Dough tonight"))
        XCTAssertTrue(SproutVoice.gameplayInstructions(in: tools, selected: [name]).contains("what sells best right now"))
        let reply = try await tools.reply(name, argumentsJSON:
            #"{"minutes":45,"language":"deu","season":"winter","planet_hour":"tonight","said_counts":[{"name":"Birne","quantity":4}],"keep_in_bag":{"crop.1":1}}"#)
        let answer = reply.text
        let earningsCard = try XCTUnwrap(reply.cards.first)
        XCTAssertEqual(earningsCard.kind, .dough)
        guard case .choice(let comparison)? = earningsCard.picture else { return XCTFail("Missing earnings comparison") }
        XCTAssertEqual(comparison.options.count, 4)
        XCTAssertTrue(comparison.options.allSatisfy { $0.badge == nil })
        XCTAssertEqual(earningsCard.actions, [.openDoughGuide])
        var question = CatchGuide.Question(season: .winter, hour: 22)
        question.language = "deu"
        let plan = try await reader().doughPlan(plan: journal.read(scope), said: [.init(crop: "Birne", quantity: 4)],
            keep: ["crop.1": 1], question: question, minutes: 45, shop: nil, priceTime: .now)
        // The two independent checks can stamp a held stack on opposite sides of a second.
        let stamp = #"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z"#
        XCTAssertEqual(plan.text.replacingOccurrences(of: stamp, with: "", options: .regularExpression),
                       answer.replacingOccurrences(of: stamp, with: "", options: .regularExpression))
        XCTAssertTrue(plan.holds.contains { $0.contains("1 for your reserve") })
        XCTAssertTrue(plan.sales.contains { $0.contains("3 spare Birne") })
        XCTAssertTrue(plan.catches.contains { $0.contains("Aal") })
        XCTAssertTrue(plan.gathering.contains { $0.contains("Erz") })
        XCTAssertTrue(plan.cooking.contains { $0.contains("Kuchen") })
        for expected in ["45 min", "Miracle Parade", "Sell 3 spare Birne", "unsaved", "Catch Aal", "90 Moneten",
                         "Gather Erz", "Compare cooking · Kuchen", "Raw · 10 Moneten", "Cooked ≈ 10–12 Moneten",
                         "Difference ≈ 0 to +2 Moneten", "check card", "weather"] {
            XCTAssertTrue(answer.contains(expected), answer)
        }
        XCTAssertFalse(answer.contains("Summer bug"), answer)
        let report = try CookingReport.decodeReport([
            "report_id": "pie-cookbook", "observed_at": "2026-03-01T10:00:00Z",
            "dishes": ["recipe.1": ["proficiency_tier": 4]]
        ])
        _ = try await journal.recordCooking(report, in: scope)
        let known = try await tools.perform(name, argumentsJSON:
            #"{"language":"deu","said_counts":[{"name":"Birne","quantity":4}],"keep_in_bag":{"crop.1":1}}"#)
        XCTAssertTrue(known.contains("Cook instead · Kuchen"), known)
        XCTAssertTrue(known.contains("Codes to try · up to 100 Moneten in all · COINS 100"), known)
        XCTAssertFalse(known.contains("TRYME") || known.contains("CLOSED"), known)
        let empty = try await tools.perform(name, argumentsJSON: #"{"language":"deu","said_counts":[{"name":"Birne"}]}"#)
        XCTAssertTrue(empty.contains("With an empty bag, start with the codes"), empty)
        XCTAssertTrue(empty.contains("No saved count for Birne. Ask how many they have."), empty)
        XCTAssertTrue(known.contains("Cooked ≈ 12 Moneten · Difference ≈ +2 Moneten"), known)
        let saved = try await journal.read(scope)
        XCTAssertTrue(saved.ingredientBag.isEmpty)
        let next = try await tools.perform(name, argumentsJSON: #"{"language":"deu"}"#)
        XCTAssertTrue(next.contains("No counts yet"), next)
        XCTAssertTrue(next.contains("Assumed winter"), next)
        XCTAssertFalse(next.contains("Summer bug"), next)
        let year = try await tools.perform(name, argumentsJSON: #"{"language":"deu","season":"year"}"#)
        XCTAssertTrue(year.contains("Whole year") && year.contains("Summer bug"), year)
        XCTAssertTrue(next.contains("unlocked places"), next)
        XCTAssertFalse(next.contains("Sell 3 spare"), next)
        await session.close()
    }

    func testAVisitUsesSpareStacksAndOnlyThePagesSproutMayRead() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "one"))
        let journal = PlayGoalJournal()
        let dock = UUID()
        _ = try await book.save(id: UUID(), in: scope, title: "First lanterns", playerText: "Lanterns.",
                                happenedAt: Date(timeIntervalSince1970: 1_735_725_600), place: "Old Dock")
        _ = try await book.save(id: dock, in: scope, title: "A bench", playerText: "Now with a bench.", place: "Old Dock")
        _ = try await book.save(id: UUID(), in: scope, title: "Hidden", playerText: "My secret cove.", allowsRecall: false)
        try await journal.recordMoveIn(nil, galaxy: MoveInGalaxy(name: "Hexia"), in: scope)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, gradeReader: reader(), memories: book)
        let tools = try await session.catalogue()

        let special = try await tools.reply("find_what_is_special", argumentsJSON: "{}")
        XCTAssertTrue(special.text.contains("Old Dock · 2 pages since 2025-01-01 · you wrote “Now with a bench.”"), special.text)
        XCTAssertFalse(special.text.contains("secret"), special.text)
        XCTAssertEqual(special.pageIDs, [dock])
        XCTAssertTrue(tools.questions.contains { $0.id == "find_what_is_special" })

        let name = "plan_friend_visit"
        XCTAssertTrue(tools.selectionIndex.contains("plan_friend_visit · A friend is coming over"))
        XCTAssertTrue(SproutVoice.gameplayInstructions(in: tools, selected: [name]).contains("Never guess what the friend needs"))
        let host = try await tools.perform(name, argumentsJSON:
            #"{"language":"deu","said_counts":[{"name":"Birne","quantity":4},{"name":"Unkraut","quantity":11},{"name":"Veilchen","quantity":3}],"keep_in_bag":{"crop.1":1}}"#)
        for expected in ["Show · Old Dock", "check counts · Unkraut 11 of 5, Broken Seashell ? of 2", "Trading Rack · Birne ×3 (said now, unsaved)",
                         "Flowers to give · Veilchen ×3", "Keep for your plans · Birne ×1", "Catch together · Sea", "Aal",
                         "Hexia · saved from you", "Planetmaker", "Welcome Gift Stand", "Same server · Both players need the same one"] {
            XCTAssertTrue(host.contains(expected), host)
        }
        XCTAssertFalse(host.contains("secret"), host)

        let away = try await tools.perform(name, argumentsJSON:
            #"{"part":"visiting","language":"deu","said_counts":[{"name":"Birne","quantity":4},{"name":"Unkraut","quantity":2}]}"#)
        for expected in ["· short ·", "Greenmarket · Birne ×4", "friend’s galaxy is unknown", "Its number is unknown", "Enter theirs"] {
            XCTAssertTrue(away.contains(expected), away)
        }
        for absent in ["Old Dock", "saved from you", "Planetmaker"] { XCTAssertFalse(away.contains(absent), away) }
        let saved = try await journal.read(scope)
        XCTAssertTrue(saved.ingredientBag.isEmpty)
        await session.close()
    }

    func testTheVisitPageExplainsVisitsAndLeavesOutWhatOnlyFitsAChat() async throws {
        let going = FriendVisitGuide.steps(hosting: false)
        XCTAssertTrue(going.contains { $0.contains("Multiplayer Settings") }, going.joined(separator: "\n"))
        XCTAssertTrue(going.contains { $0.contains("Water your host’s flowers") }, going.joined(separator: "\n"))
        XCTAssertTrue(going.contains { $0.contains("Any flower you own") }, going.joined(separator: "\n"))
        XCTAssertTrue(going.contains { $0.contains("Specific gifts") && $0.contains("random") }, going.joined(separator: "\n"))
        XCTAssertTrue(going.contains { $0.contains("No Gift Table?") && $0.contains("For a Brand-New Planet Station") }, going.joined(separator: "\n"))
        XCTAssertTrue(going.contains { $0.contains("Welcome Gift Stand") && $0.contains("your own guests") }, going.joined(separator: "\n"))
        XCTAssertTrue(going.contains { $0.contains("Agree what you may gather and where") }, going.joined(separator: "\n"))
        let hosting = FriendVisitGuide.steps(hosting: true).joined(separator: "\n")
        XCTAssertTrue(hosting.contains("guest can water yours"), hosting)
        XCTAssertTrue(hosting.contains("Gift Table") && hosting.contains("box contents are random"), hosting)
        XCTAssertTrue(hosting.contains("Agree what they may gather and where"), hosting)
        XCTAssertFalse((going + FriendVisitGuide.steps(hosting: true)).contains { $0.contains("https://") })

        let german = PlayerPassage.render(identifier: "de", locale: Locale(identifier: "de")) { passage in
            FriendVisit.steps(hosting: false, copy: .passage(passage)).joined(separator: "\n")
        }
        XCTAssertTrue(german?.contains("Rucksack") == true, german ?? "Missing German passage")
        XCTAssertTrue(german?.contains("Gieße die Blumen") == true, german ?? "Missing German passage")
        XCTAssertTrue(german?.contains("Vereinbart") == true, german ?? "Missing German passage")

        let lines = try await reader().friendVisitPage(hosting: false, plan: nil, question: CatchGuide.Question())
        XCTAssertTrue(lines.contains { $0.hasPrefix("Friendship Surprise Box") }, lines.joined(separator: "\n"))
        for chatOnly in ["You visit a friend’s planet", "I know no counts", "Multiplayer Settings"] {
            XCTAssertFalse(lines.contains { $0.contains(chatOnly) }, lines.joined(separator: "\n"))
        }
    }

    func testTheVisitPageNamesPlansItCannotCountYet() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "one"))
        let journal = PlayGoalJournal()
        var soup = PlayGoal(title: "Cook a picnic soup")
        soup.recipe = try JSONDecoder().decode(SavedRecipe.self, from: Data(#"""
        {"slug":"picnic-soup","title":"Picnic Soup","ingredients":[],"hasIngredientSlots":false,"savedAt":0}
        """#.utf8))
        _ = try await journal.save(soup, in: scope)
        var plan = try await journal.read(scope)
        plan.reportedIngredients = [BagCrop(itemID: "forage.9", name: "Veilchen", quantity: 3, observedAt: .now)]
        var question = CatchGuide.Question()
        question.language = "deu"
        let lines = try await reader().friendVisitPage(hosting: false, plan: plan, question: question)
        XCTAssertTrue(lines.contains { $0.hasPrefix("Flowers to give") }, lines.joined(separator: "\n"))
        XCTAssertTrue(lines.contains { $0.hasPrefix("Not everything is known yet for Cook a picnic soup.") }, lines.joined(separator: "\n"))
    }

    func testDaysOffSplitTheNextHouseAndPutTheOwnGoalFirst() async throws {
        let role = PlanetReading.Role(uid: "42", server: "one")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        try await journal.save(PlayGoal(title: "Rebuild the pond garden", minutes: 240), in: scope)
        try await journal.save(PlayGoal(title: "Finish the path", minutes: 15), in: scope)
        let card = PlanetReading(role: role, source: "Card", observedAt: .now.addingTimeInterval(-3_600),
                                 counters: ["record_card.home_rating": 850])
        let session = try await LocalPlanetSession.open(in: scope, readings: [card], goals: journal, gradeReader: reader())
        let tools = try await session.catalogue()
        let name = "plan_bigger_project"
        XCTAssertTrue(tools.selectionIndex.contains("plan_bigger_project · Days off"))
        XCTAssertTrue(tools.selectionIndex.contains("What do I unlock next on my planet?"))
        XCTAssertTrue(SproutVoice.gameplayInstructions(in: tools, selected: [name]).contains("never a promise"))

        let answer = try await tools.perform(name, argumentsJSON:
            #"{"days":3,"starting":"2026-03-03","likes":"home","minutes_per_day":60,"language":"deu","said":{"fish":27,"insects":11}}"#)

        for expected in ["1 · Rebuild the pond garden · You saved this goal · 240 min · about 80 min a day · 4 days at 60 min",
                         "2 · Gemütliche Villa · Home Rating 850 of 1000 · 150 points to go",
                         "2026-03-03: 75 · 2026-03-04: 75", "150000 Moneten", "Order by 2026-03-04",
                         "3 · Fish · 27 of 30 · 3 to go", "2026-03-05: 1", "Fits beside it · Finish the path · 15 min; Insects · 11 of 12",
                         "Ends soon · Fest (2026-03-04)"] {
            XCTAssertTrue(answer.contains(expected), "\(expected)\n\n\(answer)")
        }
        let saved = try await journal.read(scope)
        XCTAssertTrue(saved.omnidexCounts.isEmpty)
        await session.close()
    }

    func testDaysOffWithoutEvidenceAskForOneNumberAndThenUseIt() async throws {
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(),
                                                        gradeReader: reader())
        let tools = try await session.catalogue()

        let first = try await tools.perform("plan_bigger_project", argumentsJSON: #"{"likes":"cooking","starting":"2026-03-03","language":"deu"}"#)
        XCTAssertTrue(first.contains("1 · More recipes · How many recipes have you learned?"), first)

        let told = try await tools.perform("plan_bigger_project", argumentsJSON:
            #"{"likes":"cooking","starting":"2026-03-03","language":"deu","said":{"recipes":1}}"#)
        XCTAssertTrue(told.contains("1 · Recipe Supplier · Discover more recipes · 1 (Player report for this answer)"), told)
        XCTAssertTrue(told.contains("2026-03-03: 2 · 2026-03-04: 1 · 2026-03-05: 1"), told)
        await session.close()
    }

    func testTheWeekIsAListWhoseTicksComeBack() async throws {
        let role = PlanetReading.Role(uid: "42", server: "one")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        try await journal.save(PlayGoal(title: "Rebuild the pond garden", minutes: 240), in: scope)
        let card = PlanetReading(role: role, source: "Card", observedAt: .now.addingTimeInterval(-3_600), counters: [:],
                                 roster: .init(names: ["Cove", "Fern"], unnamedCount: 0))
        let session = try await LocalPlanetSession.open(in: scope, readings: [card], goals: journal, neighbors: neighbors(),
                                                        gradeReader: reader())
        let tools = try await session.catalogue()
        let name = "plan_my_week"
        XCTAssertTrue(tools.selectionIndex.contains(name + " · A checklist for this week"))
        XCTAssertTrue(SproutVoice.gameplayInstructions(in: tools, selected: [name]).contains("exact title including the date"))

        let week = try await tools.perform(name, argumentsJSON: #"{"starting":"2026-03-03","language":"deu"}"#)
        for expected in ["Your week from 2026-03-03 to 2026-03-09", "[ ] Fest · 2026-03-04 · Ends", "[ ] Cove · 2026-03-05 · Birthday",
                         "[ ] Open · Until claimed", "[ ] Rebuild the pond garden · Your goal · 240 min", "Runs longer · Markt (2026-03-15)",
                         "Fern · birthday unknown"] {
            XCTAssertTrue(week.contains(expected), "\(expected)\n\n\(week)")
        }
        XCTAssertFalse(week.contains("Future event"), week)

        for title in ["Fest · 2026-03-04", "Cove · 2026-03-05"] {
            _ = try await tools.perform("change_play_goal", argumentsJSON: #"{"action":"save","title":"\#(title)"}"#)
        }
        _ = try await tools.perform("change_play_goal", argumentsJSON: #"{"action":"finish","title":"Fest · 2026-03-04"}"#)
        let ticked = try await tools.perform(name, argumentsJSON: #"{"starting":"2026-03-03","language":"deu"}"#)
        XCTAssertTrue(ticked.contains("[x] Fest · 2026-03-04 · Ends · kept"), ticked)
        XCTAssertTrue(ticked.contains("[ ] Cove · 2026-03-05 · Birthday · plan_resident_birthdays · kept"), ticked)

        let later = try await tools.perform(name, argumentsJSON: #"{"starting":"2026-03-06","language":"deu"}"#)
        XCTAssertTrue(later.contains("Day has passed · [x] Fest · 2026-03-04; [ ] Cove · 2026-03-05"), later)
        XCTAssertFalse(later.contains("[ ] Cove · 2026-03-05 · Your goal"), later)
        await session.close()
    }

    func testLooksNameWhatThePlayerFound() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "one"))
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: PlayGoalJournal(), gradeReader: reader())
        let tools = try await session.catalogue()
        let name = "identify_what_i_found"
        XCTAssertTrue(tools.selectionIndex.contains(name + " · What is this thing I found?"))
        XCTAssertTrue(SproutVoice.gameplayInstructions(in: tools, selected: [name]).contains("ask for one detail"))

        let flower = try await tools.perform(name, argumentsJSON: #"{"looks":["purple","flowers"],"kind":"flower","language":"deu"}"#)
        XCTAssertTrue(flower.contains("1 · Veilchen · matches purple, flowers · plant\nA small purple bloom."), flower)
        XCTAssertFalse(flower.contains("2 · "), flower)

        // Stripes and striped agree. A place rules out creatures living elsewhere.
        let bug = try await tools.perform(name, argumentsJSON: #"{"looks":["stripes","glow"],"habitat":"trees","language":"deu"}"#)
        XCTAssertTrue(bug.contains("1 · Summer bug · matches stripes, glow · bug · Trees · rare"), bug)
        XCTAssertTrue(bug.contains("you: unknown · sells for 120 Moneten"), bug)

        let nothing = try await tools.perform(name, argumentsJSON: #"{"looks":["turquoise"],"language":"deu"}"#)
        XCTAssertTrue(nothing.contains("Nothing matches these words."), nothing)
        await session.close()
    }

    func testNothingSavedAsksWhatThePlayerLoves() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let role = PlanetReading.Role(uid: "42", server: "one")
        let card = PlanetReading(role: role, source: "Card", observedAt: .now.addingTimeInterval(-3_600), counters: [:],
                                 roster: .init(names: ["Fern", "Cove"], unnamedCount: 0, favorLevels: ["fern": 6, "cove": 2]))
        let session = try await LocalPlanetSession.open(in: .init(journalID: UUID(), role: role), readings: [card], goals: PlayGoalJournal(),
                                                        gradeReader: reader(), memories: MemoryBook(directory: directory))
        let answer = try await session.catalogue().perform("find_what_is_special", argumentsJSON: "{}")
        XCTAssertTrue(answer.hasPrefix("Nothing you wrote is saved"), answer)
        XCTAssertTrue(answer.contains("Reading only · highest favor 6 · Fern"), answer)
        await session.close()
    }

    func testBagSharesOneAllocationAndDoesNotSaveSpokenCounts() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "one"))
        let journal = PlayGoalJournal()
        let mark = RecipeBookEntry(uid: "42", server: "one", recipeID: "recipe.1", name: "Pie",
                                   mark: .learned, observedAt: "2026-01-01T00:00:00Z")
        try await journal.recordRecipeBook([mark], in: scope)
        let card = PlanetReading(role: try XCTUnwrap(scope.role), source: "Card", observedAt: .now,
                                 counters: [:], roster: .init(names: ["Fern"], unnamedCount: 0))
        let session = try await LocalPlanetSession.open(in: scope, readings: [card], goals: journal, gradeReader: reader())
        let tools = try await session.catalogue()
        let name = "review_bag_space"
        let answer = try await tools.perform(name, argumentsJSON:
            #"{"language":"deu","said_counts":[{"name":"Birne","quantity":6}],"keep_in_bag":{"crop.1":1}}"#)
        for expected in ["keep 2 for Kuchen", "keep 1 for your reserve", "3 spare", "5 Moneten each, 15 total", "Saft", "unsaved", "Gift Farn",
                         "More room · Each larger house raises Storage", "Gemütliche Villa · Home Rating 1000 · Storage 300"] {
            XCTAssertTrue(answer.contains(expected), answer)
        }
        XCTAssertFalse(answer.contains("Cove"), answer)
        let plan = try await journal.read(scope)
        XCTAssertTrue(plan.ingredientBag.isEmpty)
        let conflicted = try await tools.perform(name, argumentsJSON:
            #"{"language":"deu","said_counts":[{"name":"Birne","quantity":6},{"name":"Pear","quantity":2}]}"#)
        XCTAssertTrue(conflicted.contains("Ask which count"), conflicted)
        // House prices may follow. The item with two counts has no value of its own.
        XCTAssertFalse(conflicted.contains("Moneten each"), conflicted)
        await session.close()
    }

    func testReviewCountsAMarkedBatchOnceAndExcludesLaterGifts() async throws {
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "one"))
        let stool = SavedRecipe(try await guide().recipe("stool"))
        let goal = try await journal.change(.save, title: "Craft Stool", recipe: stool, crafts: 2, in: scope)
        _ = try await journal.countIngredient(goalID: goal.id, itemID: "material.10", quantity: 7, in: scope)
        let mark = RecipeBookEntry(uid: "42", server: "one", recipeID: "recipe.52", name: "Stool",
                                   mark: .learned, observedAt: "2026-01-01T00:00:00Z")
        try await journal.recordRecipeBook([mark], in: scope)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, gradeReader: reader())
        let tools = try await session.catalogue()
        let answer = try await tools.perform("review_bag_space", argumentsJSON: "{}")
        XCTAssertTrue(answer.contains("keep 4 for Craft Stool") && answer.contains("3 spare"), answer)
        let gift = ReportedGift(name: "Fern", gift: "material.10", timing: .instant(.now))
        try await journal.recordGift(gift, in: scope)
        let after = try await tools.perform("review_bag_space", argumentsJSON: "{}")
        XCTAssertTrue(after.contains("Recount"), after)
        XCTAssertFalse(after.contains("3 spare"), after)
        await session.close()
    }

    func testBagRarityAndValueUseCountedItemsEvenWhenReserved() async throws {
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "one"))
        let counted = Date(timeIntervalSince1970: 1)
        _ = try await journal.recordCrop(itemID: "critter.2", name: "Summer bug", quantity: 1, in: scope, now: counted)
        _ = try await journal.recordCrop(itemID: "critter.1", name: "Eel", quantity: 1, in: scope, now: counted)
        _ = try await journal.recordCrop(itemID: "crop.1", name: "Pear", quantity: 99, in: scope, now: counted)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, gradeReader: reader(),
                                                       displayAdviceCards: true)
        let tools = try await session.catalogue()
        XCTAssertTrue(tools.selectionIndex.contains("what’s my rarest thing"))
        let args = #"{"language":"deu","keep_in_bag":{"critter.2":1}}"#
        let first = try await tools.reply("review_bag_space", argumentsJSON: args)
        XCTAssertTrue(first.text.contains("Summer bug · 120 Moneten each"), first.text)
        XCTAssertTrue(first.text.contains("rare · Summer bug"), first.text)
        XCTAssertTrue(first.text.contains("0 spare · Listed normal price"), first.text)
        XCTAssertFalse(first.displayText.contains("critter.2"), first.displayText)
        try await journal.recordGift(.init(name: "Fern", gift: "critter.2", timing: .instant(.now)), in: scope)
        let after = try await tools.reply("review_bag_space", argumentsJSON: args)
        XCTAssertTrue(after.text.contains("Aal · 90 Moneten each"), after.text)
        XCTAssertTrue(after.text.contains("Listed normal price · 120 Moneten each"), after.text)
        XCTAssertTrue(after.text.contains("No counted creature with a usable count has a listed rarity"), after.text)
        XCTAssertFalse(after.text.contains("rare · Summer bug"), after.text)
        await session.close()
    }

    func testBagAdviceUsesDatedGalleryMarksWithoutChangingSpare() async throws {
        let journal = PlayGoalJournal()
        let role = PlanetReading.Role(uid: "42", server: "one")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        _ = try await journal.recordCrop(itemID: "critter.2", name: "Summer bug", quantity: 2,
                                         in: scope, now: Date(timeIntervalSince1970: 1))
        let creature = try JSONDecoder().decode(CreatureGuide.Creature.self,
            from: Data(#"{"id":"critter.2","name":{"eng":"Summer bug"}}"#.utf8))
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, gradeReader: reader(),
                                                       displayAdviceCards: true)
        let tools = try await session.catalogue()

        let unknown = try await tools.perform("review_bag_space", argumentsJSON: "{}")
        XCTAssertTrue(unknown.contains("Donation status is unknown"), unknown)
        XCTAssertTrue(unknown.contains("keep_in_bag {\"critter.2\":1}"), unknown)
        let keepOther = #"{"keep_in_bag":{"critter.9":3}}"#
        let unknownWithReserve = try await tools.perform("review_bag_space", argumentsJSON: keepOther)
        XCTAssertTrue(unknownWithReserve.contains(#"keep_in_bag {"critter.2":1,"critter.9":3}"#), unknownWithReserve)

        _ = try await journal.recordMuseumDonations([
            MuseumDonation(role: role, creature: creature, mark: .notDonated, source: .playerReport,
                           at: Date(timeIntervalSince1970: 2))
        ], in: scope)
        let missing = try await tools.reply("review_bag_space", argumentsJSON: "{}")
        XCTAssertTrue(missing.text.contains("Omni-Gallery · marked not donated"), missing.text)
        XCTAssertTrue(missing.text.contains("keep_in_bag {\"critter.2\":1}"), missing.text)
        XCTAssertTrue(missing.text.contains("2 spare"), missing.text)
        let missingWithReserve = try await tools.perform("review_bag_space", argumentsJSON: keepOther)
        XCTAssertTrue(missingWithReserve.contains(#"keep_in_bag {"critter.2":1,"critter.9":3}"#), missingWithReserve)
        XCTAssertFalse(missing.displayText.contains("keep_in_bag"), missing.displayText)
        let protected = try await tools.perform("review_bag_space", argumentsJSON: #"{"keep_in_bag":{"critter.2":1}}"#)
        XCTAssertTrue(protected.contains("1 spare"), protected)
        XCTAssertTrue(protected.contains("marked not donated"), protected)
        XCTAssertFalse(protected.contains("keep_in_bag"), protected)
        XCTAssertFalse(missing.displayText.contains("critter.2"), missing.displayText)
        XCTAssertTrue(missing.displayText.contains("ask Sprout to set one aside"), missing.displayText)

        _ = try await journal.recordMuseumDonations([
            MuseumDonation(role: role, creature: creature, mark: .donated, source: .screenshot,
                           at: Date(timeIntervalSince1970: 3))
        ], in: scope)
        let donated = try await tools.perform("review_bag_space", argumentsJSON: "{}")
        XCTAssertTrue(donated.contains("Omni-Gallery · marked donated"), donated)
        XCTAssertTrue(donated.contains("compare its stars or Radiant quality with the exhibit in game"), donated)
        XCTAssertTrue(donated.contains("2 spare"), donated)
        await session.close()

        let otherScope = PlayGoalScope(journalID: UUID(), role: .init(uid: "43", server: "one"))
        _ = try await journal.recordCrop(itemID: "critter.2", name: "Summer bug", quantity: 1,
                                         in: otherScope, now: Date(timeIntervalSince1970: 4))
        let otherPlanet = try await LocalPlanetSession.open(in: otherScope, readings: [], goals: journal, gradeReader: reader())
        let otherTools = try await otherPlanet.catalogue()
        let otherAnswer = try await otherTools.perform("review_bag_space", argumentsJSON: "{}")
        XCTAssertTrue(otherAnswer.contains("Donation status is unknown"), otherAnswer)
        await otherPlanet.close()

        let noPlanet = try await LocalPlanetSession.openGuides(gradeReader: reader())
        let noPlanetTools = try await noPlanet.catalogue()
        let noPlanetAnswer = try await noPlanetTools.perform("review_bag_space", argumentsJSON:
            #"{"said_counts":[{"name":"Summer bug","quantity":1}]}"#)
        XCTAssertTrue(noPlanetAnswer.contains("Donation status is unknown"), noPlanetAnswer)
        await noPlanet.close()
    }

    func testWhatToPlantUsesTheGameLanguageAndKeepsReportsOnThePhone() async throws {
        let session = try await LocalPlanetSession.openGuides(gradeReader: reader())
        let tools = try await session.catalogue()
        let name = "compare_crops_to_plant"
        XCTAssertTrue(tools.contains(name))
        let instructions = SproutVoice.gameplayInstructions(in: tools)
        XCTAssertTrue(instructions.contains(name) && instructions.contains("Moneten") && instructions.contains("Sous"))
        let answer = try await tools.perform(name, argumentsJSON:
            #"{"language":"deu","game_server":"europe","seed_counts":{"Weizen":0,"Private crop":3},"planted":["Tomate"]}"#)
        let comparison = try await reader().plantingComparison(language: "deu", server: .europe)
        let page = comparison.reporting(seedCounts: ["Weizen": 0, "Private crop": 3], planted: ["Tomate"])
        XCTAssertEqual(page.text, answer)
        XCTAssertEqual(page.rows.map(\.english), ["Moonberry", "Tomato", "Wheat", "Sunbean"])
        let wheat = try XCTUnwrap(page.rows.first { $0.english == "Wheat" })
        XCTAssertEqual(wheat.reports, ["You counted 0 seeds"])
        XCTAssertTrue(wheat.facts.contains("Greenmarket 5–20 Moneten"))
        XCTAssertTrue(wheat.facts.contains("Dreamcrown 100 Moneten"))
        XCTAssertEqual(page.rows.first { $0.name == "Tomate" }?.reports, ["You reported planting this"])
        XCTAssertTrue(comparison.rows.allSatisfy { $0.reports.isEmpty })
        let crops = answer.components(separatedBy: "\n").filter { $0.contains(" · Seed ") }
        XCTAssertEqual(crops.map { String($0.prefix(while: { $0 != " " })) }, ["Mondbeere", "Tomate", "Weizen", "Sunbean"])
        XCTAssertTrue(answer.contains("Europe game time") && answer.contains("No public source gives growing hours"), answer)
        XCTAssertTrue(answer.contains("Seed unlisted") && answer.contains("Seedling stages unknown"), answer)
        XCTAssertTrue(answer.contains("Next featured · 2999-03-08T06:00:00 to 2999-03-15T05:59:59"), answer)
        XCTAssertTrue(answer.contains("Tomate (Tomato) · Seed 2 Moneten") && answer.contains("You reported planting this"), answer)
        XCTAssertTrue(answer.contains("Weizen (Wheat) · Seed 2 Moneten · listed limit 20 · Seedling stages 1"), answer)
        XCTAssertTrue(answer.contains("Regular 10 Moneten · Greenmarket 5–20 Moneten · Dreamcrown 100 Moneten"), answer)
        XCTAssertTrue(answer.contains("You counted 0 seeds") && answer.contains("Private crop"), answer)
        XCTAssertFalse(answer.contains("Dough"), answer)

        let seeds = try await tools.perform("plan_seed_shopping", argumentsJSON:
            #"{"language":"deu","crops":{"Weizen":2,"Mondbeere":1}}"#)
        XCTAssertTrue(seeds.contains("Sold at · Glenn’s Goods: Crop seeds · Always in stock once unlocked · Weizen"), seeds)
        XCTAssertTrue(seeds.contains("On no published shelf · Mondbeere"), seeds)

        let french = try await tools.perform(name, argumentsJSON: #"{"language":"fra"}"#)
        XCTAssertTrue(french.contains("Regular 10 Sous") && french.contains("near a changeover. A featured week"), french)
        XCTAssertFalse(french.contains("Private crop") || french.contains("You counted") || french.contains("You reported"), french)
        for invalid in [#"{"language":"Private crop"}"#, #"{"seed_counts":{"Wheat":-1}}"#,
                        #"{"planted":[" "]}"#, #"{"game_server":"somewhere"}"#, #"{"query":"Wheat"}"#] {
            do {
                _ = try await tools.perform(name, argumentsJSON: invalid)
                XCTFail("Accepted \(invalid)")
            } catch {}
        }
        await session.close()
    }

    func testPlantingKeepsTheNextWeekWhenACropIsAlreadyFeatured() async throws {
        let now = try XCTUnwrap(PlanetReading.instant("2026-03-08T05:30:00Z"))
        let crops = try await reader().plantingComparison(server: .america, at: now)
        let featured = try XCTUnwrap(crops.rows.first { $0.featuredThrough == "2026-03-08T05:59:59" })
        XCTAssertTrue(featured.nextWeek?.start.hasPrefix("2026-05-01") == true)
        let america = try await reader().compareCropsToPlant(server: .america, at: now)
        XCTAssertTrue(america.contains("Featured now · through 2026-03-08T05:59:59 · Next featured · 2026-05-01"), america)
        let europe = try await reader().compareCropsToPlant(server: .europe, at: now)
        XCTAssertFalse(europe.contains("through 2026-03-08T05:59:59"), europe)
        XCTAssertTrue(europe.contains("Featured now · through 2026-03-15T05:59:59"), europe)
    }

    func testPlantingShowsWhatWasInTheBedApartFromWhatIJustCounted() async throws {
        let comparison = try await reader().plantingComparison()
        let field = CropFieldReport(tiles: [
            .init(position: .init(row: 0, column: 0), state: .growing, crop: "Tomato"),
            .init(position: .init(row: 0, column: 1), state: .unknown)
        ], source: .playerReport, observedAt: "2026-03-02T10:00:00Z", seedsOnHand: 3)
        let bed = CropFieldReport.Saved(name: "West bed", crop: "Wheat", target: .dreamcrown, field: field)
        let page = comparison.reporting(seedCounts: ["Wheat": 0], planted: [], fields: [bed])
        let wheat = try XCTUnwrap(page.rows.first { $0.english == "Wheat" })
        XCTAssertEqual(wheat.reports, ["You counted 0 seeds"])
        XCTAssertEqual(wheat.savedFields, ["3 seeds counted · West bed · Player report · 2026-03-02T10:00:00Z"])
        let tomato = try XCTUnwrap(page.rows.first { $0.english == "Tomato" })
        XCTAssertEqual(tomato.savedFields, ["Planted · West bed · Player report · 2026-03-02T10:00:00Z"])
        XCTAssertTrue(tomato.reports.isEmpty)
        XCTAssertTrue(page.unmatched.isEmpty)
    }

    func testShopAndDecoratingNamesUseTheGameLanguage() async throws {
        let session = try await LocalPlanetSession.openGuides(gradeReader: reader())
        let tools = try await session.catalogue()
        let shop = try await tools.perform("browse_shops", argumentsJSON:
            #"{"language":"deu","item":"Lake Curls","currency":"Spuren","budget":400}"#)
        XCTAssertTrue(shop.contains("Seelocken") && shop.contains("400 Spuren each"), shop)
        XCTAssertTrue(shop.contains("Giftarium · https://miracleparade.com/data/neighbor-services"), shop)
        for (kind, language, piece) in [("Seating", "eng", "furniture.1"), ("bed", "eng", "furniture.9"),
                                        ("lamps", "eng", "furniture.8"), ("Beleuchtung", "deu", "furniture.8")] {
            let sold = try await tools.perform("browse_shops", argumentsJSON:
                #"{"language":"\#(language)","kind":"\#(kind)","currency":"Dough"}"#)
            let others = ["furniture.1", "furniture.8", "furniture.9"].filter { $0 != piece }
            XCTAssertTrue(sold.contains(piece) && !others.contains(where: sold.contains), sold)
        }
        for (kind, name) in [("lamps", "Sample Lamp"), ("Beleuchtung", "Sample Lamp"), ("sofa", "Musterbank")] {
            let ideas = try await tools.perform("plan_decorating", argumentsJSON:
                #"{"language":"deu","kinds":["\#(kind)"]}"#)
            XCTAssertTrue(ideas.contains(name) && !ideas.contains("No kind named"), ideas)
        }
        let named = try await tools.perform("plan_decorating", argumentsJSON: #"{"kinds":["reading chair","tree","pond"]}"#)
        XCTAssertTrue(named.contains("Wicker Chair [furniture.10]") && named.contains("its name has “chair”"), named)
        XCTAssertTrue(named.contains("includes Sample Bench, Garden Pond") && named.contains("No kind named “tree”"), named)
        let hats = try await tools.perform("browse_shops", argumentsJSON: #"{"kind":"headwear"}"#)
        XCTAssertTrue(hats.contains("1 matching offers") && hats.contains("Berry Hat"), hats)
        let byType = try await tools.perform("browse_shops", argumentsJSON: #"{"item":"headwear"}"#)
        XCTAssertTrue(byType.contains("1 matching offers") && byType.contains("Berry Hat"), byType)
        let look = try await tools.perform("plan_decorating", argumentsJSON:
            #"{"language":"deu","pieces":["Musterbank"],"have":["Sample Bench"]}"#)
        XCTAssertTrue(look.contains("Musterbank [furniture.1]"), look)
        await session.close()
    }

    func testAFurnitureWordFindsPiecesByTypeOrName() throws {
        let rows = try JSONDecoder().decode([CatalogueValue].self, from: Data(#"""
        [{"id":"furniture.1","name":{"eng":"Sample Sign"},"subCategory":"Street Decor"},
         {"id":"furniture.2","name":{"eng":"Mossy Lantern"},"subCategory":"Street Decor"},
         {"id":"furniture.3","name":{"eng":"Lantern Shelf"},"subCategory":"Racks & Shelves"},
         {"id":"furniture.4","name":{"eng":"Sample Lamp"},"subCategory":"Lighting"},
         {"id":"furniture.5","name":{"eng":"Iron Fence","deu":"Eisenzaun"},"subCategory":"Building Elements"}]
        """#.utf8))
        let pieces = rows.compactMap { FurniturePiece($0, prices: [:], language: "deu") }
        XCTAssertEqual(pieces.count, 5)
        XCTAssertEqual(ItemKind.pieces("tree", in: pieces), [])
        XCTAssertEqual(ItemKind.pieces("lantern", in: pieces), ["furniture.2", "furniture.4"])
        XCTAssertEqual(ItemKind.pieces("small bookshelf", in: pieces), ["furniture.3"])
        XCTAssertEqual(ItemKind.pieces("fence", in: pieces), ["furniture.5"])
        XCTAssertEqual(ItemKind.pieces("Zaun", in: pieces), ["furniture.5"])
        XCTAssertEqual(ItemKind.pieces("decor", in: pieces), ["furniture.1", "furniture.2"])
    }

    func testTheGiftariumIsRecognisedInEveryGameLanguage() throws {
        let rows = try JSONDecoder().decode([CatalogueValue].self, from: Data(#"""
        [{"id":"furniture.1","name":{"eng":"Sample Arch"},"extra":[{"label":{"eng":"Obtained from"},
          "value":{"eng":"Redeemed at Giftarium","deu":"Im Geschenkepavillon eingetauscht"}}]},
         {"id":"furniture.2","name":{"eng":"Sample Bench"},"extra":[{"label":{"eng":"How to get"},
          "value":{"eng":"Memo reward","deu":"Memo-Belohnung"}}]}]
        """#.utf8))
        for language in ["eng", "deu"] {
            let pieces = rows.compactMap { FurniturePiece($0, prices: [:], language: language) }
            XCTAssertEqual(pieces.map(\.giftarium), [true, false], language)
        }
        XCTAssertEqual(FurniturePiece(rows[0], prices: [:], language: "deu")?.sources, ["Im Geschenkepavillon eingetauscht"])
    }

    func testShopQuestionsStayLocalAndUseOnlyTheOpenPlanetBalance() async throws {
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "one"))
        let data = Data(#"""
        {"format":"petit-player-v3","exported_at":"2026-03-01T10:00:00Z","goals":[],"observations":[],
         "crop_watches":[],"markets":{},"ingredient_counts":[
            {"uid":"42","server":"one","item_id":"currency.200003","quantity":400,"observed_at":"2026-03-01T10:00:00Z"}
         ]}
        """#.utf8)
        let preview = try await journal.previewPortablePlayer(data, in: scope)
        _ = try await journal.restore(preview.plan)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, gradeReader: reader())
        let tools = try await session.catalogue()
        let shelves = try await tools.perform("browse_shops", argumentsJSON: #"{"shop":"Loomix"}"#)
        XCTAssertTrue(shelves.contains("loomix-hairstyles") && shelves.contains("Cheapest · Lake Curls · 400 Footprint"), shelves)
        XCTAssertFalse(shelves.contains("higher shop level"), shelves)
        let glenn = try await tools.perform("browse_shops", argumentsJSON: #"{"shop":"Glenn’s Goods"}"#)
        XCTAssertTrue(glenn.contains("Shop level 2 · 1 more item · Glenn’s Goods 1"), glenn)
        XCTAssertTrue(glenn.contains("No table gives the cost of a level"), glenn)
        let price = try await tools.perform("browse_shops", argumentsJSON: #"{"item":"Lake Curls"}"#)
        XCTAssertTrue(price.contains("400 Footprint each") && price.contains("up to 1 per purchase"), price)
        let unsold = try await tools.perform("browse_shops", argumentsJSON: #"{"item":"pear"}"#)
        XCTAssertTrue(unsold.contains("Pear [crop.1] exists, but no published shop lists it"), unsold)
        let part = try await tools.perform("browse_shops", argumentsJSON: #"{"item":"Potato"}"#)
        XCTAssertTrue(part.contains("Is it one of these? Oven-Baked Potato"), part)
        let invented = try await tools.perform("browse_shops", argumentsJSON: #"{"item":"Moon Pumpkin Seeds"}"#)
        XCTAssertTrue(invented.contains("No published item is called Moon Pumpkin Seeds"), invented)
        let elsewhere = try await tools.perform("browse_shops", argumentsJSON: #"{"item":"Lake Curls","shop":"loomix-trendy-picks"}"#)
        XCTAssertTrue(elsewhere.contains("This shop does not list Lake Curls"), elsewhere)
        let budgetReply = try await tools.reply("browse_shops", argumentsJSON: #"{"budget":500,"currency":"Footprints"}"#)
        let budget = budgetReply.text
        let card = try XCTUnwrap(budgetReply.cards.first)
        XCTAssertEqual(card.kind, .shopping)
        XCTAssertEqual(card.actions, [.openShopGuide])
        let hat = try XCTUnwrap(card.sections.last?.rows.first { $0.title == "Berry Hat" })
        XCTAssertEqual(hat.mark, .check)
        XCTAssertNil(hat.deadline)
        XCTAssertNil(card.expires)
        XCTAssertTrue(budget.contains("Lake Curls") && budget.contains("Cloud Fringe"), budget)
        XCTAssertTrue(budget.contains("Temporary or introductory offers") && budget.contains("Berry Hat"), budget)
        XCTAssertFalse(budget.contains("700 Footprint") || budget.contains("No Currency") || budget.contains("Surprise"), budget)
        let savedReply = try await tools.reply("browse_shops", argumentsJSON: #"{"currency":"Footprints","affordable":true}"#)
        let saved = savedReply.text
        XCTAssertTrue(savedReply.cards.first?.evidence.contains {
            $0.date == PlanetReading.instant("2026-03-01T10:00:00Z")
        } == true)
        XCTAssertTrue(saved.contains("400 Footprint") && saved.contains("2026-03-01T10:00:00Z"), saved)
        XCTAssertFalse(saved.contains("Cloud Fringe"), saved)
        let page = try await tools.perform("browse_shops", argumentsJSON: #"{"shop":"loomix-hairstyles","limit":1,"offset":1}"#)
        XCTAssertTrue(page.contains("Cloud Fringe") && !page.contains("Lake Curls"), page)
        let kinds = try await tools.perform("browse_shops", argumentsJSON: #"{"kind":"furniture","limit":1}"#)
        XCTAssertTrue(kinds.contains("· 50 Dough\n") && kinds.contains("· 700 Footprint\n"), kinds)
        XCTAssertTrue(kinds.contains("· 6 Omni-Voucher\nPass one currency"), kinds)
        let vouchers = try await tools.perform("browse_shops", argumentsJSON: #"{"currency":"vouchers"}"#)
        XCTAssertTrue(vouchers.contains("2 matching offers") && vouchers.contains("15 Omni-Voucher each"), vouchers)
        let gallery = try await tools.perform("browse_shops", argumentsJSON: #"{"shop":"Omni-Gallery","budget":5}"#)
        XCTAssertTrue(gallery.contains("No matching offers within that amount."), gallery)
        let dough = try await tools.perform("browse_shops", argumentsJSON: #"{"kind":"furniture","currency":"Dough"}"#)
        XCTAssertFalse(dough.contains("Cheapest"), dough)
        let mixed = try await tools.perform("browse_shops", argumentsJSON: #"{"budget":500}"#)
        XCTAssertTrue(mixed.contains("Which currency?"), mixed)
        let zero = try await tools.perform("browse_shops", argumentsJSON: #"{"currency":"Footprints","budget":0,"affordable":true}"#)
        XCTAssertTrue(zero.contains("No matching offers within that amount."), zero)
        let instructions = SproutVoice.gameplayInstructions(in: tools)
        XCTAssertTrue(instructions.contains("browse_shops") && instructions.contains("get_greenmarket_weeks"), instructions)
        await session.close()

        let guides = try await LocalPlanetSession.openGuides(gradeReader: reader())
        let publicTools = try await guides.catalogue()
        let unknown = try await publicTools.perform("browse_shops", argumentsJSON: #"{"currency":"Footprints","affordable":true}"#)
        XCTAssertTrue(unknown.contains("No confirmed Footprint balance"), unknown)
        await guides.close()
    }

    func testMixerQuestionUsesThePublicMemoAndItsGameTitle() async throws {
        let guide = try await MemoGuide.load(using: reader(), language: "deu")
        for question in ["What does the Mixer Memo need?", "Wo bekomme ich den Entsafter?"] {
            let result = try XCTUnwrap(guide.search(question).first)
            XCTAssertEqual(result.title, "Neue Geräte")
            XCTAssertTrue(result.details.contains("Besuche die Werkstatt."))
            XCTAssertTrue(guide.applianceClues(in: question).first?.contains("Neue Geräte") == true)
        }
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(),
                                                        gradeReader: reader())
        let tools = try await session.catalogue()
        for tool in ["plan_memo", "search_game_guides", "search_catalogue"] {
            let answer = try await tools.perform(tool, argumentsJSON: #"{"query":"What does the Mixer Memo need?"}"#)
            XCTAssertTrue(answer.contains("Mobai") && answer.contains("Visit the workshop"), answer)
        }
        let house = try await tools.perform("search_catalogue", argumentsJSON: #"{"query":"What does the Cozy Villa cost?"}"#)
        XCTAssertTrue(house.contains("Cozy Villa · Home Rating 1000") && house.contains("150000 Dough"), house)
        // An oven also bakes: the Memo joins the dishes the player may have meant.
        let dishes = try await tools.perform("search_catalogue", argumentsJSON: #"{"query":"oven"}"#)
        XCTAssertTrue(dishes.contains("Mobai") && dishes.contains("Oven-Baked Potato"), dishes)
        await session.close()
    }

    func testDisplayNamesSurviveAColdReaderWithoutAResponseCache() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ParityCatalogue.self]
        let online = CatalogueReader(session: URLSession(configuration: config), nameDirectory: folder)
        let names = try await online.gameNames(.deu)
        XCTAssertEqual(names.market("1", fallback: "Pear"), "Birne")
        let reopened = CatalogueReader(session: URLSession(configuration: .ephemeral), nameDirectory: folder)
        let saved = await reopened.savedNames(.deu)
        XCTAssertEqual(saved?.market("1", fallback: "Pear"), "Birne")
        XCTAssertTrue(saved?.matches("crop.1", query: "Pear") == true)
        let other = await reopened.savedNames(.fra)
        XCTAssertNil(other)
    }

    func testFeaturedWeeksUseServerClockAndApplianceQuestionsUseMemos() async throws {
        let reader = reader()
        let now = try XCTUnwrap(PlanetReading.instant("2026-03-08T05:30:00Z"))
        let america = try await reader.greenmarketWeeks(for: ["Plump Tomatoes"], server: .america, at: now)
        XCTAssertTrue(america.contains("Featured now · through 2026-03-08T05:59:59"), america)
        XCTAssertTrue(america.contains("Next featured · 2026-05-01"), america)
        XCTAssertTrue(america.contains("Crop prices change at 12:00 and 20:00 server time"), america)
        XCTAssertFalse(america.contains("Europe"), america)
        // 00:30 in America, 06:30 in Europe and 13:30 in Asia.
        let changes = BeforeResetGuide.priceChanges(server: nil, at: now, localZone: TimeZone(secondsFromGMT: 0)!)
        XCTAssertTrue(changes.contains("America Sun 17:00 · Europe Sun 11:00 · Asia, TW / HK / MO, Heart of Luca Sun 12:00"), changes)
        let europe = try await reader.greenmarketWeeks(for: ["Tomatoes"], server: .europe, at: now)
        XCTAssertFalse(europe.contains("Featured now"), europe)
        XCTAssertTrue(europe.contains("Next featured · 2026-05-01") && europe.contains("compare bids"), europe)
        let shop = HomeShopReading(observedAt: now, endsAt: now.addingTimeInterval(3600),
                                   bids: [.init(itemID: "41", name: "Tomato", unitPrice: 7)])
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(),
                                                        homeShop: shop, gradeReader: reader)
        let tools = try await session.catalogue()
        let sale = try await tools.perform("get_home_crop_bids", argumentsJSON:
            #"{"harvest":[{"crop":"41","quantity":2}],"include_weeks":true}"#)
        XCTAssertTrue(sale.contains("Greenmarket · Featured weeks") && sale.contains("Tomato"), sale)
        let timing = try await tools.perform("get_greenmarket_weeks", argumentsJSON: #"{"crop":"Tomatoes","game_server":"america"}"#)
        XCTAssertTrue(timing.contains("America game time") && timing.contains("compare bids"), timing)
        let memo = try await tools.perform("plan_memo", argumentsJSON: #"{"query":"blender"}"#)
        XCTAssertTrue(memo.contains("Mobai") && memo.contains("More New Kitchen Appliances") && memo.contains("Visit the workshop"), memo)
        let guide = try await tools.perform("search_game_guides", argumentsJSON: #"{"query":"How do I unlock the oven?"}"#)
        XCTAssertTrue(guide.contains("Try Out New Kitchen Appliances") && guide.contains("Mobai"), guide)
        XCTAssertFalse(guide.contains("Same server"), guide)
        XCTAssertFalse(guide.contains("can be dyed"), guide)
        XCTAssertFalse(DyeingGuide.asked("Which flowers dye my hair blue?"))
        let sofa = try await tools.perform("search_game_guides", argumentsJSON: #"{"query":"dye furniture color"}"#)
        XCTAssertTrue(sofa.contains("Only these 1 pieces can be dyed") && sofa.contains("Sample Lane: Sample Bench"), sofa)
        XCTAssertTrue(try XCTUnwrap(ServerQuestion.answer("Can my friend on another server visit me?")).contains("Both players need the same one"))
        XCTAssertNil(ServerQuestion.answer("When does the server day reset?"))
        await session.close()
    }

    func testFurnitureUsesCurrencyBearingShopRowsInsteadOfBuyValue() async throws {
        let planet = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "one"))
        let session = try await LocalPlanetSession.open(in: planet, readings: [], goals: PlayGoalJournal(), recipes: guide())
        let tools = try await session.catalogue()
        XCTAssertTrue(tools.contains("plan_furniture"))

        let bench = try await tools.perform("plan_furniture", argumentsJSON: #"{"item":"sample bench","quantity":3}"#)
        XCTAssertTrue(bench.contains("Sample Bench [furniture.1] · 3 wanted"), bench)
        XCTAssertTrue(bench.contains("Catalogue clues: Town shop"), bench)
        XCTAssertTrue(bench.contains("300 Dough each · 900 Dough for 3"), bench)
        XCTAssertFalse(bench.contains("21") || bench.contains("13") || bench.contains("17"), bench)
        XCTAssertTrue(bench.contains("Bench [bench] · 2 per craft · 2 crafts for 3"), bench)
        XCTAssertFalse(bench.contains("lookalike"), bench)
        XCTAssertTrue(bench.contains("Materials for 2 × Bench · makes 4"), bench)
        XCTAssertTrue(bench.contains("6 × Fixture wood [material.10]"), bench)
        XCTAssertTrue(bench.contains("plan_crafting_session with bench: 2"), bench)
        XCTAssertFalse(bench.contains("Giftarium"), bench)
        XCTAssertTrue(bench.contains("Dyeing: possible for Sample Bench.") && bench.contains("Color Cans"), bench)

        let ambiguous = try await tools.perform("plan_furniture", argumentsJSON: #"{"item":"Sample Seat"}"#)
        XCTAssertTrue(ambiguous.contains("Several furniture pieces are named “Sample Seat”"), ambiguous)
        XCTAssertTrue(ambiguous.contains("[furniture.2]") && ambiguous.contains("[furniture.3]"), ambiguous)
        let unknown = try await tools.perform("plan_furniture", argumentsJSON: #"{"item":"Sample Throne"}"#)
        XCTAssertTrue(unknown.contains("No furniture piece in the public catalogue is named exactly"), unknown)
        XCTAssertFalse(unknown.contains("Dyeing"), unknown)
        let part = try await tools.perform("plan_furniture", argumentsJSON: #"{"item":"seat"}"#)
        XCTAssertTrue(part.contains("Pieces with that word: Sample Seat [furniture.2], Sample Seat [furniture.3]"), part)
        XCTAssertTrue(part.contains("Dyeing: not possible") && part.contains("Sample Lane (1)"), part)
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
        XCTAssertFalse(arch.contains("900"), arch)
        XCTAssertTrue(arch.contains("No published recipe makes this piece. Other sources remain possible."), arch)
        XCTAssertTrue(arch.contains("Giftarium · 15 Omni-Vouchers each · 45 Omni-Vouchers for 3 · https://miracleparade.com/data/neighbor-services"), arch)

        let lamp = try await catalogue.furniture("furniture.8", quantity: 12).report
        XCTAssertTrue(lamp.contains("50 Dough each · 600 Dough for 12"), lamp)
        XCTAssertTrue(lamp.contains("25 Dough each · temporary offer, check in game · 300 Dough for 12"), lamp)
        XCTAssertTrue(lamp.contains("Shop level 2 · up to 10 per purchase"), lamp)
    }

    func testDecoratingUsesWholeTablesAndKeepsOwnershipAndCurrenciesSeparate() async throws {
        let session = try await LocalPlanetSession.openGuides(gradeReader: guide().reader)
        let tools = try await session.catalogue()
        XCTAssertTrue(tools.contains("plan_decorating"))
        XCTAssertTrue(SproutVoice.gameplayInstructions(in: tools).contains("plan_decorating"))
        let ideas = try await tools.perform("plan_decorating", argumentsJSON: #"{"feel":"cozy cottage","place":"room"}"#)
        XCTAssertTrue(ideas.contains("Set · Hearthside · 3 of 4 pieces fit"), ideas)
        XCTAssertTrue(ideas.contains("Why I suggest it · 3 of 4 pieces are brown"), ideas)
        XCTAssertTrue(ideas.contains("700 Footprint each"), ideas)
        XCTAssertFalse(ideas.contains("Home Rating"), ideas)
        let rules = try await tools.perform("plan_decorating", argumentsJSON: #"{"feel":"How do I get more stars?","home_rating":true}"#)
        XCTAssertTrue(rules.contains("Pieces from one set · up to 80 points"), rules)
        XCTAssertTrue(rules.contains("Decor ★2 · 350 points · Bigger houses"), rules)
        XCTAssertTrue(rules.contains("Small Cottage · no Home Rating needed · 1200 Dough\nCozy Villa · Home Rating 1000 · Storage 300 · 150000 Dough"), rules)
        let indoors = try await tools.perform("plan_decorating", argumentsJSON: #"{"feel":"cozy cottage","home_rating":true}"#)
        XCTAssertTrue(indoors.contains("3 of 4 pieces suit a room"), indoors)
        XCTAssertFalse(indoors.contains("Garden Pond"), indoors)
        let pond = try await tools.perform("plan_decorating", argumentsJSON: #"{"pieces":["Sample Bench","Garden Pond"],"home_rating":true}"#)
        XCTAssertTrue(pond.contains("Garden pieces not counted · 1"), pond)

        let cheap = try await tools.perform("plan_decorating", argumentsJSON: #"{"budget":{"amount":800,"currency":"Footprint"}}"#)
        XCTAssertTrue(cheap.contains("700 Footprint each"), cheap)
        XCTAssertFalse(cheap.contains("How should the room"), cheap)

        let look = try await tools.perform("plan_decorating", argumentsJSON: #"""
        {"set_name":"hearthside","pieces":["Wicker Chair"],"have":["Sample Bench","Sample Seat"],"place":"room",
         "max_size":"1x2","budget":{"amount":40,"currency":"Dough"},"home_rating":true}
        """#)
        XCTAssertTrue(look.contains("Which piece did you mean by “Sample Seat”"), look)
        XCTAssertTrue(look.contains("Have\nSample Bench"), look)
        XCTAssertTrue(look.contains("Left out · Hearthside Bed · too big"), look)
        XCTAssertTrue(look.contains("Left out · Garden Pond · suits a garden"), look)
        XCTAssertTrue(look.contains("Missing · 2 of 3 fitting pieces"), look)
        XCTAssertTrue(look.contains("Standing shop total · 50 Dough"), look)
        XCTAssertTrue(look.contains("Standing shop total · 700 Footprint"), look)
        XCTAssertTrue(look.contains("Budget covers 0 of 2"), look)
        XCTAssertTrue(look.contains("craft from 4 Violet, 2 Ore"), look)
        XCTAssertTrue(look.contains("Materials to craft one of each missing piece · 4 Violet, 2 Ore"), look)
        XCTAssertTrue(look.contains("Pieces from one set · 2 in this look · 20 points"), look)
        XCTAssertTrue(look.contains("Variety of sets · ") && look.contains("25 points"), look)
        XCTAssertFalse(look.contains("35 points"), look)
        XCTAssertTrue(look.contains("Decor ★2 · 350 points · Bigger houses"), look)

        let entry = try await tools.perform("get_catalogue_entry", argumentsJSON: #"{"kind":"furniture","slug":"sample-bench"}"#)
        XCTAssertTrue(entry.contains("Sample Bench"), entry)
        XCTAssertFalse(entry.contains("buyPrice") || entry.contains("21"), entry)
        for invalid in [#"{"budget":{"amount":12}}"#, #"{"max_size":"2x0"}"#, #"{"place":"attic"}"#] {
            do {
                _ = try await tools.perform("plan_decorating", argumentsJSON: invalid)
                XCTFail("Accepted \(invalid)")
            } catch {}
        }
        await session.close()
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

    func testAnswerPagesGetTheRowsSproutSays() async throws {
        let reader = reader()
        let shelves = try await reader.shopAnswer(shop: "Loomix", item: nil, kind: nil, currency: nil, budget: nil,
                                                  affordable: false, plan: nil, limit: 20, offset: 0)
        guard case .shelves(let rows) = shelves.kind else { return XCTFail(shelves.text) }
        XCTAssertEqual(rows.map(\.id), ["loomix", "loomix-event", "loomix-hairstyles"])
        let hair = try XCTUnwrap(rows.first { $0.id == "loomix-hairstyles" })
        XCTAssertEqual(hair.listings, 2)
        XCTAssertEqual(hair.cheapest.map(\.name), ["Lake Curls"])
        XCTAssertEqual(hair.cheapest.map(\.amount), [400])
        XCTAssertEqual(shelves.currencies, ["Footprint"])
        XCTAssertTrue(shelves.text.contains("Cheapest · Lake Curls · 400 Footprint"), shelves.text)

        let offers = try await reader.shopAnswer(shop: nil, item: nil, kind: nil, currency: "Footprints", budget: 500,
                                                 affordable: false, plan: nil, limit: 20, offset: 0)
        guard case .offers = offers.kind else { return XCTFail(offers.text) }
        XCTAssertEqual(offers.standing.map(\.name), ["Lake Curls", "Cloud Fringe"])
        XCTAssertEqual(offers.conditional.map(\.name), ["Berry Hat"])
        XCTAssertEqual(offers.standing.first?.price.terms, ["up to 1 per purchase"])
        XCTAssertEqual(offers.budget?.amount, 500)
        XCTAssertNil(offers.notice)
        for offer in offers.standing + offers.conditional { XCTAssertTrue(offers.text.contains(offer.name), offers.text) }
        let mixed = try await reader.shopAnswer(shop: nil, item: nil, kind: nil, currency: nil, budget: 500,
                                                affordable: false, plan: nil, limit: 20, offset: 0)
        guard case .chooseCurrency(let options) = mixed.kind else { return XCTFail(mixed.text) }
        XCTAssertEqual(options, ["Dough", "Footprint", "Omni-Voucher"])
        var unread = ShopAnswer(.noListing)
        unread.giftariumRead = false
        XCTAssertTrue(unread.text.contains(ShopAnswer.giftariumMissing), unread.text)

        var look = DecoratingGuide.Question()
        look.setName = "hearthside"
        look.pieces = ["Wicker Chair"]
        look.have = ["Sample Bench"]
        look.place = "room"
        look.maxSize = .init(text: "1x2")
        look.budget = .init(amount: 40, currency: "Dough")
        let opened = try await DecoratingGuide.answer(look, using: reader)
        let set = try XCTUnwrap(opened.look, opened.text)
        XCTAssertEqual(set.set, "Hearthside")
        XCTAssertEqual([set.setPieces, set.fitting, set.missing], [4, 3, 2])
        let leftOut = set.entries.compactMap { entry -> String? in
            if case .leftOut(_, let name, let reason) = entry { return "\(name) · \(reason)" }
            return nil
        }
        XCTAssertEqual(leftOut, ["Hearthside Bed · too big", "Garden Pond · suits a garden"])
        let owned = set.entries.compactMap { entry -> String? in
            if case .piece(let piece, true) = entry { return piece.id }
            return nil
        }
        XCTAssertEqual(owned, ["furniture.1"])
        XCTAssertEqual(set.costs?.totals.map { "\($0.amount) \($0.currency)" }, ["50 Dough", "700 Footprint"])
        XCTAssertEqual(set.costs?.coverage?.covered, [])
        XCTAssertEqual(set.costs?.coverage?.beyond, ["Sample Lamp"])
        for line in set.costs?.lines ?? [] { XCTAssertTrue(opened.text.contains(line), opened.text) }

        let catalogue = guide()
        guard case .found(let bench) = try await catalogue.furniture("furniture.1", quantity: 3) else {
            return XCTFail("The bench has one furniture ID")
        }
        XCTAssertEqual(bench.prices.map(\.amount), [300])
        XCTAssertEqual(bench.prices.first?.total(for: 3), 900)
        XCTAssertEqual(bench.craftingOptions?.map { $0.yieldNote(quantity: 3) }, ["2 per craft · 2 crafts for 3"])
        XCTAssertEqual(bench.materials?.slots.map(\.amount), [6])
        XCTAssertEqual(bench.materials?.slots.map(\.label), ["Fixture wood"])
        XCTAssertNil(bench.notice)
        let names = try await catalogue.furnitureNames()
        XCTAssertEqual(names.names.filter { $0.matches("sample be") }.map(\.id), ["furniture.1"])
        XCTAssertEqual(names.names.first { $0.id == "furniture.1" }?.set, "Hearthside")

        // The practice planet's creature rows name no kind. They still count as creatures.
        let practice = try JSONDecoder().decode([CatalogueValue].self, from: Data(
            #"[{"id":"critter.1","name":{"eng":"Blue fin"},"habitat":"InlandRiver"}]"#.utf8))
        let unmarked = CatchGuide.answer(.init(), table: practice, plan: nil, skipOnesIHave: false, limit: 20, offset: 0, notice: nil)
        XCTAssertTrue(unmarked.rows.isEmpty)
        let listed = CatchGuide.answer(.init(), table: practice.map(CatchGuide.asCreature), plan: nil, skipOnesIHave: false,
                                       limit: 20, offset: 0, notice: nil)
        XCTAssertEqual(listed.rows.map(\.name), ["Blue fin"])
    }

    func testSavedTablesAnswerThePagesOffline() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NoConnection.self]
        let cache = URLCache(memoryCapacity: 1_000_000, diskCapacity: 0, directory: nil)
        config.urlCache = cache
        let headers = ["Cache-Control": "public, max-age=60", "Date": "Mon, 02 Mar 2026 10:00:00 GMT"]
        let tables = [
            "datasets/shops": #"""
            {"sections":[{"id":"corner-shop","title":{"eng":"Corner Shop"},"rows":[
              {"item":[{"ref":"furniture.1"}],"price":300,"currency":{"eng":"Dough"}},
              {"item":[{"ref":"furniture.2"}],"price":80,"currency":{"eng":"Dough"}}]},
              {"id":"trail-stand","title":{"eng":"Trail Stand"},"rows":[
              {"item":[{"ref":"furniture.2"}],"price":40,"currency":{"eng":"Footprint"}}]}]}
            """#,
            "furniture": #"""
            [{"id":"furniture.1","name":{"eng":"Sample Bench"},"setTheme":{"value":"Hearthside"},"subCategory":"Seating",
              "colors":{"value":["color:brown"]},"materials":{"value":["material:wood"]}},
             {"id":"furniture.2","name":{"eng":"Sample Lamp"},"setTheme":{"value":"Hearthside"},"subCategory":"Lighting",
              "colors":{"value":["color:brown"]},"materials":{"value":["material:wood"]}}]
            """#,
            "recipe": #"""
            [{"id":"recipe.50","slug":"bench","name":{"eng":"Bench"},"output":{"id":"furniture.1","kind":"furniture"},"outputQty":1,
              "materials":[{"qty":3,"item":{"id":"forage.1","name":{"eng":"Wood"}}}]}]
            """#,
            "forage": #"[{"id":"forage.1","name":{"eng":"Wood"}}]"#,
            "critter": #"[{"id":"critter.1","name":{"eng":"Pond Beetle"}}]"#,
            "datasets/crop-grades": #"{"sections":[{"id":"crops","rows":[{"crop":{"eng":"Wheat"},"seed_price":2}]}]}"#,
            "neighbor": #"[{"id":"neighbor.1","kind":"neighbor","name":{"eng":"Aster"},"likedGifts":[{"id":"crop.1"}]}]"#,
            "crop": #"[{"id":"crop.1","kind":"crop","name":{"eng":"Wheat"}}]"#,
            "search-index": #"[{"id":"crop.1","kind":"crop","name":"Wheat"}]"#
        ]
        for (path, body) in tables {
            let query = path == "search-index" ? "lang=eng&langs=eng" : "langs=eng"
            let url = try XCTUnwrap(URL(string: "https://api.miracleparade.com/v1/\(path)?\(query)"))
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers))
            cache.storeCachedResponse(CachedURLResponse(response: response, data: Data(body.utf8)), for: URLRequest(url: url))
        }
        let session = URLSession(configuration: config)
        let reader = CatalogueReader(session: session)
        let stamp = "Saved reference from 2026-03-02T10:00:00Z"

        let crops = try await reader.plantingComparison()
        XCTAssertEqual(crops.rows.first?.facts.first, "Seed 2 Dough")
        XCTAssertEqual(crops.notice, "Crops and Greenmarket · \(stamp). Check prices and featured weeks in game.")
        XCTAssertTrue(crops.text.contains("Greenmarket calendar unavailable"))
        let gift = try await GiftFinder.lookup("Wheat", using: reader, planet: nil)
        XCTAssertEqual(gift.notice, "Gift guide · \(stamp). Check preferences in game.")
        guard case .matches(let result) = gift.outcome else { return XCTFail(gift.text) }
        XCTAssertEqual(result.others.first?.reaction, .liked)

        // The German table was never saved. The older English copy still answers, and says how old it is.
        let shelves = try await reader.shopAnswer(shop: nil, item: nil, kind: nil, currency: nil, budget: nil,
                                                  affordable: false, plan: nil, limit: 20, offset: 0, language: "deu")
        guard case .shelves(let rows) = shelves.kind else { return XCTFail(shelves.text) }
        XCTAssertEqual(rows.map(\.shop), ["Corner Shop", "Trail Stand"])
        XCTAssertEqual(shelves.notice, "Shops · \(stamp). Check prices and stock in game.")
        XCTAssertTrue(shelves.text.contains(stamp), shelves.text)

        var cozy = DecoratingGuide.Question()
        cozy.feel = "cozy cottage"
        let ideas = try await DecoratingGuide.answer(cozy, using: reader)
        XCTAssertEqual(ideas.sets.map(\.name), ["Hearthside"])
        XCTAssertEqual(ideas.notice, "Furniture and shops · \(stamp). Check prices and shelves in game.")

        var wood = CraftGuide.Question()
        wood.said = [("Wood", 4)]
        let crafts = try await CraftGuide.answer(wood, using: reader, plan: nil)
        XCTAssertEqual(crafts.covered.map(\.name), ["Sample Bench"])
        XCTAssertEqual(crafts.covered.first?.materials.map(\.have), [4])
        XCTAssertEqual(crafts.covered.first?.maximum, 1)
        XCTAssertEqual(crafts.notice, "Designs and materials · \(stamp). Check your Inspo Cards in game.")
        XCTAssertTrue(crafts.text.contains("Covered · 1") && crafts.text.contains(stamp), crafts.text)

        guard case .found(let lamp) = try await RecipeGuide(session: session).furniture("furniture.2", quantity: 2) else {
            return XCTFail("The lamp has one furniture ID")
        }
        XCTAssertEqual(lamp.prices.map(\.amount).sorted(), [40, 80])
        XCTAssertEqual(lamp.craftingOptions?.count, 0)
        XCTAssertTrue(lamp.notice?.contains(stamp) == true, lamp.report)

        // Nothing saved, nothing invented: a table this phone never read stays an error.
        do {
            _ = try await OutfitGuide.answer(.init(), using: reader, plan: nil)
            XCTFail("No clothing table was saved")
        } catch {}
    }
}
