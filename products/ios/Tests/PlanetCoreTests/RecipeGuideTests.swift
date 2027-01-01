import Foundation
@testable import PlanetCore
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
        if url.path == "/v1/datasets/cooking", fields == ["langs": "eng"] || fields == ["langs": "deu,eng"] {
            body = """
            {"sections":[{"id":"dishes","rows":[
                {"dish":[{"ref":"recipe.1","name":{"eng":"Orchard Soup"}}]},
                {"chef":1,"cookware":{"eng":"Oven"},"dish":[{"ref":"recipe.9"}]},
                {"chef":2,"cookware":{"eng":"Oven"},"dish":[{"ref":"recipe.11"}]},
                {"chef":1,"cookware":{"eng":"Blender"},"dish":[{"ref":"recipe.12"}]},
                {"dish":[{"ref":"recipe.20"},{"ref":"recipe.21"},{"ref":"recipe.22"},{"ref":"recipe.23"}]}
            ]},{"id":"meal-effects","rows":[
                {"effect":{"eng":"Sample Joy"},"what":{"eng":"Recovers Strength."},"length":{"eng":"+30 Strength"}},
                {"effect":{"eng":"Sample Cast","deu":"Musterwurf"},"what":{"eng":"Helps with fishing.","deu":"Hilft beim Angeln."}}
            ]},{"id":"dish-effects","rows":[
                {"dish":[{"ref":"recipe.9"}],"gift":{"eng":"Sample Joy"},"gift_chance":50},
                {"dish":[{"ref":"recipe.1"}],"effect":{"eng":"Sample Cast","deu":"Musterwurf"},"chance":40}
            ]}]}
            """
            status = 200
        } else if url.path == "/v1/recipe", fields == ["langs": "eng"] {
            body = """
            [{"id":"recipe.1","slug":"orchard-soup","name":{"eng":"Orchard Soup"},"extra":[{"label":{"eng":"Ingredients"},"value":{"eng":"Eggplant"}}]},
             {"id":"recipe.9","slug":"fruit-tart","name":{"eng":"Fruit Tart"},
              "extra":[{"label":{"eng":"Ingredients"},"value":{"eng":"Fruit + Pear"}}]}]
            """
            status = 200
        } else if url.path == "/v1/crop", fields == ["langs": "eng"] {
            body = #"[{"id":"crop.001","name":{"eng":"Pear"},"countsAs":[{"name":{"eng":"Fruit"}}],"extra":[{"label":{"eng":"Grows on"},"value":{"eng":"Sample Pear Tree"}}]}]"#
            status = 200
        } else if url.path == "/v1/critter", fields == ["langs": "eng"] {
            body = #"[{"id":"critter.1","name":{"eng":"Silver Trout"},"creatureClass":{"eng":"Freshwater Fish"},"cooksInto":[{"id":"recipe.1"}]},{"id":"critter.2","name":{"eng":"Sample Ice Fish"},"category":"fish","spawn":[{"seasons":["winter"]}]},{"id":"critter.3","name":{"eng":"Sample Spring Bug"},"category":"bug","spawn":[{"seasons":["winter"]},{"seasons":["spring"]}]}]"#
            status = 200
        } else if url.path == "/v1/forage", fields == ["langs": "eng"] {
            body = """
            [{"id":"forage.77","name":{"eng":"Berry"},"countsAs":[{"name":{"eng":"Fruit"}}],
              "cooksInto":[{"id":"recipe.1"}]},
             {"id":"forage.78","name":{"eng":"Egg"}},
             {"id":"forage.80","name":{"eng":"Fig"}},{"id":"forage.81","name":{"eng":"FIG"}}]
            """
            status = 200
        } else if url.path == "/v1/recipe/orchard-soup", fields == ["langs": "eng"] {
            body = recipe; status = 200
        } else if url.path == "/v1/neighbor/orchard-friend", fields == ["langs": "eng"] {
            body = #"{"id":"neighbor.1","kind":"neighbor","slug":"orchard-friend","name":{"eng":"Orchard Friend"},"lovedGifts":[{"id":"crop.001"}]}"#
            status = 200
        } else if url.path == "/v1/neighbor/tart-friend", fields == ["langs": "eng"] {
            body = #"{"id":"neighbor.2","kind":"neighbor","slug":"tart-friend","name":{"eng":"Tart Friend"},"lovedGifts":[{"id":"recipe.9"}]}"#
            status = 200
        } else if url.path == "/v1/entities", fields == ["langs": "eng", "ids": "recipe.9"] {
            body = #"[{"id":"recipe.9","name":{"eng":"Fruit Tart"}}]"#
            status = 200
        } else if url.path == "/v1/search-index", fields == ["langs": "eng", "lang": "eng"] {
            body = #"""
            [{"id":"recipe.9","kind":"recipe","slug":"fruit-tart","name":"Pear Tart"},
             {"id":"crop.001","kind":"crop","slug":"pear","name":"Pear"},
             {"id":"forage.77","kind":"forage","slug":"pear-share","name":"Pear"},
             {"id":"material.2","kind":"material","slug":"reeds","name":"Reeds"}]
            """#
            status = 200
        } else if url.path == "/v1/entities", fields == ["langs": "eng", "ids": "material.2"] {
            body = #"[{"id":"material.2","icon":"https://cdn.miracleparade.com/icons/reeds.png"}]"#
            status = 200
        } else if url.path == "/v1/retrieve", fields == ["langs": "eng", "lang": "eng", "q": "how to earn Dough", "limit": "4"] {
            body = #"{"chunks":[{"title":"Sample sale guide","path":"/guides/how-to-earn-dough","text":"Compare today's offers."}]}"#
            status = 200
        } else if url.path == "/v1/retrieve", fields == ["langs": "eng", "lang": "eng", "q": "bond", "limit": "4"] {
            body = ##"{"chunks":[{"title":"Sample Bond guide","path":"/guides/sample-bond","text":"Complete the sample Memo."},{"title":"Sample Bond levels","path":"/guides/sample-bond#levels","text":"Each level lists its Memo."},{"title":"Elsewhere","path":"//example.test/page","text":"Not a guide page."}]}"##
            status = 200
        } else if url.path == "/v1/datasets/upgrades", fields.count == 1 && fields["langs"] != nil {
            body = #"{"sections":[{"id":"starboat","rows":[{"step":1,"upgrade":{"eng":"Sample Battery Pack"},"result":{"eng":"4 cells"},"cost":[{"qty":3,"name":{"eng":"Wandering Star"}}]}]},{"id":"vibe-beacon","rows":[{"stage":2,"motif":{"eng":"Moon"}},{"stage":1,"motif":{"eng":"Star"},"popularity":50}]}]}"#
            status = 200
        } else if url.path == "/v1/datasets/calendar", fields == ["langs": "eng"] {
            body = #"{"seasons":[{"start":"2026-12-01T06:00:00","end":"2027-01-01T05:59:59","season":"winter"}],"market":[{"start":"2026-12-08T06:00:00","end":"2026-12-15T05:59:59","groups":[{"crops":[{"eng":"Wheat"}]}]},{"start":"2026-12-15T06:00:00","end":"2026-12-22T05:59:59","groups":[{"crops":[{"eng":"Rice"}]}]}]}"#
            status = 200
        } else if url.path == "/v1/datasets/events", fields == ["langs": "eng"] {
            body = """
            {"sections":[{"rows":[
                {"id":"ongoing","name":{"eng":"Until claimed reward"},"start":"2026-12-04","untilClaimed":"yes"},
                {"id":"unknown","name":{"eng":"Unknown ending"},"start":"2026-12-06"},
                {"id":"future","name":{"eng":"Future event"},"start":"2026-12-20","end":"2027-01-01"},
                {"id":"closed","name":{"eng":"Closed event"},"start":"2026-12-04","end":"2026-12-14"},
                {"id":"long","name":{"eng":"Long-running event"},"start":"2026-12-04","end":"2026-12-22"},
                {"id":"short","name":{"eng":"Short weekend event"},"start":"2026-12-18","end":"2026-12-19"},
                {"id":"deadline","name":{"eng":"Sample deadline"},"start":"2026-12-04","end":"2026-12-15T05:59:59+08:00",
                 "href":"https://planet.hoyoverse.com/en-us/news?detail=123",
                 "when":{"eng":"Available after daily reset"},"rewards":{"eng":"Sample gifts"}},
                {"id":"date-only","name":{"eng":"Date only event"},"start":"2026-12-04","end":"2026-12-17",
                 "when":{"eng":"From 2026-12-04 to 2026-12-17"},"href":"https://example.test/unsupported"}
            ]}]}
            """
            status = 200
        } else if url.path == "/v1/news", fields == ["langs": "eng", "limit": "8", "since": "2026-12-04"] {
            body = #"[{"date":"2026-12-04","officialId":"123","officialTitles":{"eng":"Sample event"},"summary":{"eng":"Sample community summary"}}]"#
            status = 200
        } else if url.path == "/v1/datasets", fields == ["langs": "eng"] {
            body = #"[{"key":"bond-levels","title":{"eng":"Bond Levels"},"intro":{"eng":"Neighbor requirements"}}]"#
            status = 200
        } else if url.path == "/v1/datasets/bond-levels", fields == ["langs": "eng"] {
            body = #"{"title":{"eng":"Bond Levels"},"sections":[{"id":"bond-memos","columns":[{"key":"neighbor","label":{"eng":"Neighbor"}},{"key":"level","label":{"eng":"Reaches Bond level"}},{"key":"memo","label":{"eng":"What to complete"}}],"rows":[{"neighbor":[{"ref":"neighbor.1","name":{"eng":"Sample Friend"}}],"level":3,"memo":{"eng":"Sample Memo"}},{"neighbor":[{"ref":"neighbor.2","name":{"eng":"Other Friend"}}],"level":4,"memo":{"eng":"Other Memo"}},{"neighbor":[{"ref":"neighbor.1","name":{"eng":"Sample Friend"}}],"level":5,"memo":{"eng":"Next Memo"}}]}]}"#
            status = 200
        } else if url.path == "/v1/datasets/vignettes", fields == ["langs": "eng"] {
            body = #"""
            {"title":{"eng":"Vignettes"},"sections":[{"id":"more","columns":[
              {"key":"name","label":{"eng":"Vignette"}},{"key":"size","label":{"eng":"Setup area"}},
              {"key":"items","label":{"eng":"Specific items"}},{"key":"other","label":{"eng":"Other"}}],"rows":[
              {"name":{"eng":"Sample Garden"},"size":{"eng":"4 x 4"},"items":[{"ref":"crop.001","name":{"eng":"Pear"},"qty":5},
                {"ref":"forage.77","name":{"eng":"Pear"},"qty":4}],"other":{"eng":"Flower Plant x4"}},
              {"name":{"eng":"Sample Courtyard"},"items":[{"ref":"furniture.1","name":{"eng":"Sample Gate"},"qty":3},
                {"ref":"furniture.2","name":{"eng":"Sample Planter"},"qty":1},
                {"ref":"furniture.3","name":{"eng":"Sample Bench"},"qty":2}]}]}]}
            """#
            status = 200
        } else if url.path == "/v1/entities", fields == ["langs": "eng", "ids": "furniture.1,furniture.2,furniture.3"] {
            body = #"""
            [{"id":"furniture.1","name":{"eng":"Sample Gate"},"extra":[{"label":{"eng":"Obtained from"},"value":{"eng":"Redeemed at Giftarium"}}]},
             {"id":"furniture.2","name":{"eng":"Sample Planter"},"extra":[{"label":{"eng":"Obtained from"},"value":{"eng":"Redeemed at Giftarium"}}]},
             {"id":"furniture.3","name":{"eng":"Sample Bench"},"extra":[{"label":{"eng":"Obtained from"},"value":{"eng":"Glenn's Goods"}}]}]
            """#
            status = 200
        } else if url.path == "/v1/datasets/neighbor-services", fields == ["langs": "eng"] {
            body = #"""
            {"sections":[{"id":"giftarium","columns":[],"rows":[
              {"item":[{"ref":"furniture.1"}],"price":[{"qty":12,"name":{"eng":"Omni-Voucher"}}]},
              {"item":[{"ref":"furniture.2"}],"price":[{"qty":15,"name":{"eng":"Omni-Voucher"}}]},
              {"item":[{"ref":"furniture.4"}],"price":[{"qty":1,"name":{"eng":"Omni-Voucher"}}]}]}]}
            """#
            status = 200
        } else if url.path == "/v1/datasets/shops", fields == ["langs": "eng"] {
            body = #"""
            {"sections":[{"id":"glenn-offers","columns":[],"rows":[
              {"item":[{"ref":"furniture.3"}],"price":25,"currency":{"eng":"Dough"},"level":2,"limit":10}]}]}
            """#
            status = 200
        } else if url.path == "/v1/entities", fields == ["langs": "eng", "ids": "crop.001"] {
            body = #"[{"id":"crop.001","name":{"eng":"Prize Pear"}}]"#
            status = 200
        } else if url.path == "/v1/entities", fields == ["langs": "eng", "ids": "crop.001,forage.77"] {
            body = """
            [{"id":"crop.001","locations":[{"id":"planetoid.orchard"},{"id":"planetoid.orchard"}]},
             {"id":"forage.77","locations":[{"id":"planetoid.orchard"},{"id":"planetoid.lake"}]},
             {"id":"crop.999","locations":[{"id":"planetoid.outside"}]}]
            """
            status = 200
        } else if url.path == "/v1/entities", fields == ["langs": "eng", "ids": "planetoid.lake,planetoid.orchard"] {
            body = #"[{"id":"planetoid.lake","name":{"eng":"Lake"}},{"id":"planetoid.orchard","name":{"eng":"Orchard"}}]"#
            status = 200
        } else if url.path == "/v1/entities", fields == ["langs": "eng", "ids": "forage.31,forage.32"] {
            body = """
            [{"id":"forage.31","name":{"eng":"Egg"},"sellPrice":90,"extra":[
              {"label":{"eng":"How to get"},"value":{"eng":"Glenn's Goods: 10 Dough"}}]},
             {"id":"forage.32","name":{"eng":"Milk"},"extra":[
              {"label":{"eng":"How to get"},"value":{"eng":"Glenn's Goods: 10 Dough"}},
              {"label":{"eng":"How to get"},"value":{"eng":"Glenn's Goods: 8 Dough"}}]}]
            """
            status = 200
        } else if url.path == "/v1/entities", fields == ["langs": "eng", "ids": "forage.77"] {
            body = """
            [{"id":"forage.77","name":{"eng":"Berry"},"countsAs":[{"name":{"eng":"Fruit"}}],
            "cooksInto":[{"id":"recipe.1"}],"extra":[{"label":{"eng":"Picked from"},"value":{"eng":"Berry bush"}},
            {"label":{"eng":"How to get"},"value":{"eng":"Corner shop · 10 Dough"}}]}]
            """
            status = 200
        } else if url.path == "/v1/forage/forage.77/backlinks", fields == ["langs": "eng"] {
            body = #"[{"relation":"lovedBy","entities":[{"id":"neighbor.1","name":{"eng":"Orchard Friend"},"slug":"orchard-friend"}]},{"relation":"usedIn","entities":[{"id":"recipe.4"},{"id":"recipe.5"}]}]"#
            status = 200
        } else if url.path == "/v1/forage/forage.78/backlinks", fields == ["langs": "eng"] {
            body = #"[{"relation":"lovedBy","entities":[{"id":"neighbor.1","name":{"eng":"Orchard Friend"}}]}]"#
            status = 200
        } else if url.path == "/v1/recipe/fruit-tart", fields == ["langs": "eng"] {
            body = """
            {"id":"recipe.9","slug":"fruit-tart","name":{"eng":"Fruit Tart"},"dish":{"slots":[
              {"label":{"eng":"Fruit"},"qty":2,"options":[{"fits":[
                {"id":"crop.001","name":{"eng":"Pear"}},{"id":"forage.77","name":{"eng":"Berry"}}]}]},
              {"label":{"eng":"Pear"},"qty":2,"options":[{"fits":[{"id":"crop.001","name":{"eng":"Pear"}}]}]}
            ]}}
            """
            status = 200
        } else if url.path == "/v1/recipe/garden-bench", fields == ["langs": "eng"] {
            body = """
            {"id":"recipe.10","slug":"garden-bench","name":{"eng":"Garden Bench"},"materials":[
                {"qty":2,"item":{"id":"forage.77"}},{"qty":1,"item":{"id":"material.2"}}]}
            """
            status = 200
        } else if url.path == "/v1/entities", fields == ["langs": "eng", "ids": "forage.77,material.2"] {
            body = #"[{"id":"forage.77","name":{"eng":"Reeds"}}]"#
            status = 200
        } else if url.path == "/v1/datasets/crop-grades", fields == ["langs": "eng"] {
            body = #"{"sections":[{"rows":[{"item":[{"ref":"crop.001","name":{"eng":"Pear"}}]}]}]}"#
            status = 200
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

private final class AmbiguousCookingFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, url.host == "api.miracleparade.com" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let body: String
        switch url.path {
        case "/v1/datasets/cooking":
            body = #"{"sections":[{"id":"dishes","rows":[{"chef":1,"cookware":{"eng":"Cooking Pot"},"dish":[{"ref":"recipe.1","name":{"eng":"Tea"}}]},{"chef":2,"cookware":{"eng":"Blender"},"dish":[{"ref":"recipe.2","name":{"eng":"TEA"}}]}]}]}"#
        case "/v1/recipe":
            body = #"[{"id":"recipe.1","slug":"tea","name":{"eng":"Tea"}},{"id":"recipe.2","slug":"iced-tea","name":{"eng":"TEA"}}]"#
        case "/v1/recipe/tea":
            body = #"{"id":"recipe.1","slug":"tea","name":{"eng":"Tea"},"dish":{"slots":[]}}"#
        case "/v1/recipe/iced-tea":
            body = #"{"id":"recipe.2","slug":"iced-tea","name":{"eng":"TEA"},"dish":{"slots":[]}}"#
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

final class RecipeGuideTests: XCTestCase {
    func testNativeVignetteUsesShopOffersWithOnePlanetsDatedCounts() async throws {
        let guide = guide()
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "fixture", server: "one"))
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, recipes: guide, gradeReader: guide.reader)
        let tools = try await session.catalogue()
        let arguments = #"{"name":"Sample Courtyard"}"#
        let match = try JSONDecoder().decode(CatalogueReader.SearchMatch.self,
            from: Data(#"{"id":"furniture.1","kind":"furniture","slug":"sample-gate","name":"Sample Gate"}"#.utf8))
        let identified = try await guide.reader.backpackItem(match)
        let slot = BackpackSlot(sample: Data(repeating: 100, count: 240), quantity: 1, confident: true)
        _ = try await journal.identifySlot(slot, name: "", grade: nil, catalogueItem: identified,
                                           quantity: 1, replacing: nil, in: scope, takenAt: Date(timeIntervalSince1970: 3600))
        let report = try await tools.perform("plan_vignette", argumentsJSON: arguments)
        XCTAssertTrue(report.contains("24 Omni-Vouchers for recorded shortages"), report)
        XCTAssertTrue(report.contains("39 Omni-Vouchers if the unchecked pieces are missing"), report)
        XCTAssertTrue(report.contains("25 Dough each if the offer is open · Shop level 2 · 10 per purchase"), report)
        XCTAssertFalse(report.contains("furniture.4"), report)
        await session.close()

        let personalSession = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal,
                                                               recipes: guide, gradeReader: guide.reader)
        let personalTools = try await personalSession.catalogue()
        let personalReport = try await personalTools.perform("plan_vignette", argumentsJSON: arguments)
        XCTAssertTrue(personalReport.contains("Sample Gate [furniture.1] · target 3 · No saved count"), personalReport)
        XCTAssertTrue(personalReport.contains("51 Omni-Vouchers if the unchecked pieces are missing"), personalReport)
        XCTAssertTrue(personalReport.contains("25 Dough each if the offer is open"), personalReport)
        XCTAssertFalse(personalReport.contains("for recorded shortages"), personalReport)
        await personalSession.close()
    }

    func testRecipeKeepsItsTeacherAndCookwareMemoAsSeparateClues() throws {
        let payload = #"""
        {"id":"recipe.72","slug":"sample-tart","name":{"eng":"Sample Tart"},
         "dish":{"cookware":{"eng":"Oven"},"source":{"type":"neighbor","neighbor":{"name":{"eng":"Sample Teacher"}}}}}
        """#
        let recipe = try JSONDecoder().decode(RecipeGuide.Recipe.self, from: Data(payload.utf8))
        XCTAssertEqual(recipe.station, "Oven")
        XCTAssertEqual(recipe.cookwareMemo, "Try Out New Kitchen Appliances")
        XCTAssertEqual(recipe.neighborTeacher, "Sample Teacher")
    }

    func testShoppingCombinesOnlyExactGapsAfterSavingAndPacking() async throws {
        let egg = #"{"id":"forage.31","name":{"eng":"Egg"}}"#
        let milk = #"{"id":"forage.32","name":{"eng":"Milk"}}"#
        let recipe = try JSONDecoder().decode(RecipeGuide.Recipe.self, from: Data("""
            {"id":"recipe.25","slug":"cake","name":{"eng":"Cake"},"dish":{"slots":[
              {"label":{"eng":"Batter"},"qty":2,"options":[{"fits":[\(egg)]}]},
              {"label":{"eng":"Topping"},"qty":1,"options":[{"fits":[\(egg)]}]},
              {"label":{"eng":"Glaze"},"grade":"Rare","qty":1,"options":[{"fits":[\(egg)]}]},
              {"label":{"eng":"Either"},"qty":1,"options":[{"fits":[\(egg),\(milk)]}]},
              {"label":{"eng":"Other"},"qty":1,"options":[{"partial":true,"fits":[\(egg)]}]},
              {"label":{"eng":"Milk"},"qty":1,"options":[{"fits":[\(milk)]}]}
            ]}}
            """.utf8))
        let saved = try JSONDecoder().decode(SavedRecipe.self, from: JSONEncoder().encode(SavedRecipe(recipe)))
        let empty = try await PlayGoalJournal().read(.personal)
        let packing = saved.packing(in: empty, crafts: 2)
        XCTAssertTrue(packing.report.contains("Check the required grades"), packing.report)
        let places = try await guide().gathering(for: packing)
        XCTAssertEqual(places.shopping?.subtotal, 60)
        XCTAssertEqual(places.shopping?.lines, ["6 × Egg at 10 Dough each · 60 Dough"])
        XCTAssertEqual(places.otherClues.count, 4)
        XCTAssertTrue(places.report.contains("Glaze · Rare grade"), places.report)
        XCTAssertTrue(places.report.contains("Glenn’s Goods · 60 Dough estimate"), places.report)
        XCTAssertFalse(places.report.contains("Batter"))
    }

    func testGatheringUsesUnfilledSlotsAndCountsAlternativeItemsOnlyOncePerPlace() async throws {
        let guide = guide()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "fixture", server: "one"))
        let book = PlayGoalJournal()
        let tart = SavedRecipe(try await guide.recipe("fruit-tart"))
        let goal = try await book.change(.save, title: "Make tart", recipe: tart, in: scope)
        let before = try await book.read(scope)
        let packing = tart.packing(in: before)
        let places = try await guide.gathering(for: packing)
        XCTAssertEqual(places.stops.map(\.name), ["Orchard", "Lake"])
        XCTAssertEqual(places.stops.map { $0.options.count }, [2, 1])
        XCTAssertTrue(places.stops.first?.options.first?.contains("Pear or Berry") == true, places.report)
        let shop = HomeShopReading(observedAt: .now, endsAt: Date(timeIntervalSinceNow: 3600),
                                   bids: [.init(itemID: "001", name: "Pear", unitPrice: 17)], board: nil)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: book, recipes: guide, homeShop: shop)
        let saved = try await session.lookupRecipe(savedGoalID: goal.id.uuidString)
        XCTAssertFalse(saved.contains(places.source))
        let trip = try await session.lookupRecipe(savedGoalID: goal.id.uuidString, findStops: true)
        XCTAssertTrue(trip.contains(places.report), trip)
        let preview = try await session.recipeReply(slug: "fruit-tart", crafts: 1, findStops: true)
        XCTAssertTrue(preview.text.contains(places.report), preview.text)
        XCTAssertNil(preview.priceCheck)
        let priced = try await session.recipeReply(savedGoalID: goal.id.uuidString, priceSurplus: true, findStops: true)
        XCTAssertTrue(priced.text.contains(places.report), priced.text)
        let tools = try await session.catalogue()
        let check = try XCTUnwrap(priced.priceCheck)
        let local = try await tools.recheck(check)
        let expected = try await session.recipeReply(savedGoalID: goal.id.uuidString, priceSurplus: true)
        XCTAssertEqual(local, expected)
        XCTAssertFalse(local.text.contains(places.report))
        let otherScope = PlayGoalScope(journalID: UUID(), role: try XCTUnwrap(scope.role))
        let other = try await LocalPlanetSession.open(in: otherScope, readings: [], goals: book, recipes: guide, homeShop: shop)
        let otherTools = try await other.catalogue()
        do {
            _ = try await otherTools.recheck(check)
            XCTFail("Do not price a saved recipe against another journal")
        } catch { }
        await other.close()
        let after = try await book.read(scope)
        XCTAssertEqual(after, before)
        _ = try await book.recordCrop(itemID: "001", name: "Pear", quantity: 4, in: scope)
        let covered = try await session.lookupRecipe(savedGoalID: goal.id.uuidString, findStops: true)
        XCTAssertTrue(covered.contains("Recorded counts cover"), covered)
        XCTAssertFalse(covered.contains(places.source))
        await session.close()
    }

    func testRecipeCardShowsWhatTheCountsCoverAndWhatIsMissing() async throws {
        let guide = guide()
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "fixture", server: "one"))
        let recipe = SavedRecipe(try await guide.recipe("fruit-tart"))
        let goal = try await journal.change(.save, title: "Make tart", recipe: recipe, in: scope)
        let counted = Date(timeIntervalSince1970: 3600)
        try await journal.countIngredient(goalID: goal.id, itemID: "crop.001", quantity: 2, in: scope, now: counted)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, recipes: guide)

        // Two Pears fill one slot. Berry was never counted, so the other slot is a prompt to look, not a shortage.
        let unsure = try await session.recipeReply(savedGoalID: goal.id.uuidString)
        let card = try XCTUnwrap(unsure.cards.first)
        XCTAssertEqual(card.kind, .recipe)
        XCTAssertFalse(unsure.text.contains("Bag check"), unsure.text)
        let rows = card.sections.flatMap(\.rows)
        XCTAssertEqual(rows.map(\.title).sorted(), ["Fruit", "Pear"])
        XCTAssertEqual(Set(rows.map(\.mark)), [.ready, .check])
        XCTAssertTrue(rows.flatMap(\.details).contains { $0.counted == counted }, "\(rows)")
        XCTAssertEqual(card.evidence.first, AnswerCard.Evidence("Oldest count used", counted))
        XCTAssertEqual(card.actions, [.checkGoalBag(goal.id), .openRecipes])
        XCTAssertEqual(card.recipeName, recipe.title)

        // A reported zero is a count. The gap becomes a known shortage.
        let short = try await session.recipeReply(savedGoalID: goal.id.uuidString, countsForThisCheck: ["forage.77": 0])
        let shortRows = try XCTUnwrap(short.cards.first).sections.flatMap(\.rows)
        XCTAssertEqual(Set(shortRows.map(\.mark)), [.ready, .short])

        let enough = try await session.recipeReply(savedGoalID: goal.id.uuidString,
                                                   countsForThisCheck: ["crop.001": 4, "forage.77": 0])
        let covered = try XCTUnwrap(enough.cards.first)
        XCTAssertEqual(covered.sections.flatMap(\.rows).map(\.mark), [.ready, .ready])
        XCTAssertEqual(covered.figure, "Enough for 1")
        XCTAssertTrue(covered.summary.contains { $0.hasPrefix("Counts for this check only, not saved") }, "\(covered.summary)")

        // Reading a recipe lists its ingredients. A name search is still a choice to make, so it has no card.
        let read = try await session.recipeReply(slug: "fruit-tart")
        XCTAssertEqual(read.cards.first?.headline, "Fruit Tart")
        XCTAssertEqual(read.cards.first?.sections.first?.rows.count, 2)
        let search = try await session.recipeReply(query: "Soup & fruit")
        XCTAssertTrue(search.cards.isEmpty)
        await session.close()
    }

    func testPlanGatheringTripUsesOnlyDatedCountsOnTheOpenPlanet() async throws {
        let guide = guide()
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "fixture", server: "one"))
        let recipe = SavedRecipe(try await guide.recipe("fruit-tart"))
        let goal = try await journal.change(.save, title: "Make tart", recipe: recipe, in: scope)
        try await journal.countIngredient(goalID: goal.id, itemID: "crop.001", quantity: 2, in: scope,
                                          now: Date(timeIntervalSince1970: 3600))
        let before = try await journal.read(scope)
        let date = try XCTUnwrap((before.ingredientBag + before.cropBag).first).observedAt.ISO8601Format()
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, recipes: guide, gradeReader: guide.reader)
        let tools = try await session.catalogue()
        let matches = try await tools.perform("search_catalogue", argumentsJSON: #"{"query":"Pear","limit":2}"#)
        XCTAssertTrue(matches.contains("Pear · crop · catalogue ID crop.001"), matches)
        XCTAssertTrue(matches.contains("Pear · forage · catalogue ID forage.77"), matches)
        XCTAssertFalse(matches.contains("Pear Tart"), matches)
        let passages = try await tools.perform("search_game_guides", argumentsJSON: #"{"query":"sample bond"}"#)
        XCTAssertTrue(passages.contains("https://miracleparade.com/guides/sample-bond"), passages)
        XCTAssertTrue(passages.contains("Complete the sample Memo."), passages)
        XCTAssertTrue(passages.contains("https://miracleparade.com/guides/sample-bond#levels"), passages)
        XCTAssertFalse(passages.contains("Elsewhere"), passages)
        let calendar = try await tools.perform("get_game_calendar", argumentsJSON: #"{"starting":"2026-12-15","windows":2}"#)
        XCTAssertTrue(calendar.contains("Featured crops: Wheat"), calendar)
        XCTAssertTrue(calendar.contains("Featured crops: Rice"), calendar)
        XCTAssertTrue(calendar.contains("2026-12-15T05:59:59"), calendar)
        XCTAssertTrue(calendar.contains("1 creature leaves when winter ends\nFish · Sample Ice Fish"), calendar)
        XCTAssertFalse(calendar.contains("Silver Trout"), calendar)
        let events = try await guide.reader.eventCalendar(starting: "2026-12-15")
        XCTAssertTrue(events.events.allSatisfy { $0.parentEvent == nil })
        let announced = try await guide.reader.eventCalendar(starting: "2026-12-31")
        let activityIDs = announced.events.filter { $0.parentEvent != nil }.map(\.id)
        XCTAssertEqual(Set(activityIDs), Set([
            "new-year-2027/dear-future-me", "new-year-2027/fireworks-with-neighbors",
            "new-year-2027/bazaar-fireworks-show", "new-year-2027/jumpstart-the-new-year",
        ]))
        let bazaar = try XCTUnwrap(announced.events.first { $0.id == "new-year-2027/bazaar-fireworks-show" })
        XCTAssertTrue(bazaar.timing?.contains("23:58") == true)
        XCTAssertTrue(bazaar.timing?.contains("Server Time") == true)
        XCTAssertTrue(bazaar.playerAction(copy: .tool)?.contains("Invite your Friends") == true)
        XCTAssertTrue(bazaar.playerTitle(in: .fra).contains("Bazaar Fireworks Show"))
        XCTAssertNil(bazaar.reminder)
        let historicActivities = try await guide.reader.eventCalendar(starting: "2027-01-03")
        XCTAssertEqual(historicActivities.events.filter { $0.parentEvent != nil }.map(\.id), ["new-year-2027/dear-future-me"])
        let beforeAnnouncement = try await guide.reader.eventCalendar(starting: "2026-12-30")
        XCTAssertTrue(beforeAnnouncement.events.allSatisfy { $0.parentEvent == nil })
        let afterActivities = try await guide.reader.eventCalendar(starting: "2027-01-05")
        XCTAssertTrue(afterActivities.events.allSatisfy { $0.parentEvent == nil })
        let oneEntry = try await guide.reader.eventCalendar(starting: "2026-12-31", limit: 1)
        XCTAssertEqual(oneEntry.events.count, 1)
        XCTAssertGreaterThanOrEqual(oneEntry.weekDeadlineCount, 4)
        XCTAssertEqual(events.events.map(\.title), [
            "Sample deadline", "Date only event", "Short weekend event", "Long-running event",
            "Until claimed reward", "Unknown ending", "Future event",
        ])
        let limitedEvents = try await guide.reader.eventCalendar(starting: "2026-12-15", limit: 1)
        XCTAssertEqual(limitedEvents.weekDeadlineCount, 3)
        XCTAssertEqual(limitedEvents.events.map(\.title), ["Sample deadline"])
        XCTAssertEqual(events.events.first?.end, "2026-12-15T05:59:59+08:00")
        XCTAssertEqual(events.events.first?.supplementalTiming, "Available after daily reset")
        XCTAssertNil(events.events[1].supplementalTiming)
        XCTAssertEqual(events.events[1].timing, "From 2026-12-04 to 2026-12-17")
        XCTAssertNil(events.events[1].announcementURL)
        let eventReport = try await tools.perform("get_event_calendar", argumentsJSON: #"{"starting":"2026-12-15"}"#)
        XCTAssertTrue(eventReport.contains("Published deadlines in the next 7 game days: 3"), eventReport)
        XCTAssertTrue(eventReport.contains("2026-12-15 05:59:59+08:00"), eventReport)
        XCTAssertTrue(eventReport.contains("Published timing: Available after daily reset"), eventReport)
        XCTAssertTrue(eventReport.contains("Until claimed · check eligibility"), eventReport)
        XCTAssertTrue(eventReport.contains("Unknown ending · End unknown"), eventReport)
        XCTAssertTrue(eventReport.contains("https://planet.hoyoverse.com/en-us/news?detail=123"), eventReport)
        XCTAssertFalse(eventReport.contains("Closed event"), eventReport)
        let activityReport = try await tools.perform("get_event_calendar", argumentsJSON: #"{"starting":"2026-12-31"}"#)
        XCTAssertTrue(activityReport.contains("New Year Fireworks · Bazaar Fireworks Show · Time not checked"), activityReport)
        XCTAssertTrue(activityReport.contains("2026/12/31 23:58 – 2027/01/01 01:00 (Server Time)"), activityReport)
        XCTAssertTrue(activityReport.contains("https://www.hoyolab.com/article/47991532"), activityReport)
        let activityReminders = try await guide.reader.publishedEventReminders(language: .deu)
        let bazaarReminder = try XCTUnwrap(activityReminders.first { $0.occasion.key.sourceID == "new-year-2027/bazaar-fireworks-show" })
        XCTAssertEqual(bazaarReminder.name, "Feuerwerk auf dem Basar")
        XCTAssertEqual(bazaarReminder.occasion.published, "2027-01-01")
        let news = try await tools.perform("get_game_news", argumentsJSON: #"{"since":"2026-12-04"}"#)
        XCTAssertTrue(news.contains("https://planet.hoyoverse.com/en-us/news?detail=123"), news)
        XCTAssertTrue(news.contains("Community summary: Sample community summary"), news)
        let tableIndex = try await tools.perform("lookup_game_reference", argumentsJSON: #"{"query":"bond"}"#)
        XCTAssertTrue(tableIndex.contains("bond-levels · Bond Levels"), tableIndex)
        let missed = try await tools.perform("lookup_game_reference", argumentsJSON: #"{"query":"Sample Voucher"}"#)
        XCTAssertTrue(missed.contains("Their rows were not searched.") && missed.contains("bond-levels"), missed)
        let table = try await tools.perform("lookup_game_reference", argumentsJSON: #"{"table":"bond-levels","query":"Sample Friend","limit":1}"#)
        XCTAssertTrue(table.contains("Sample Friend [neighbor.1]"), table)
        XCTAssertTrue(table.contains("Reaches Bond level: 3"), table)
        XCTAssertFalse(table.contains("Other Friend"), table)
        XCTAssertTrue(table.contains("More matches: offset 1"), table)
        let next = try await tools.perform("lookup_game_reference", argumentsJSON: #"{"table":"bond-levels","query":"Sample Friend","limit":1,"offset":1}"#)
        XCTAssertTrue(next.contains("Next Memo"), next)
        let vignette = try await tools.perform("plan_vignette", argumentsJSON: #"{"name":"Sample Garden"}"#)
        XCTAssertTrue(vignette.contains("Flower Plant x4"), vignette)
        XCTAssertTrue(vignette.contains("Setup area: 4 x 4"), vignette)
        XCTAssertTrue(vignette.contains("Gather 3"), vignette)
        let request = #"{"targets":{"crop.001":5,"forage.77":4}}"#
        let report = try await tools.perform("plan_gathering_trip", argumentsJSON: request)
        XCTAssertTrue(report.contains("2 counted · player count · \(date) · gather 3"), report)
        XCTAssertTrue(report.contains("target 4 · No saved count. Check bag first."), report)
        XCTAssertTrue(report.contains("Orchard\nGather 3"), report)
        XCTAssertTrue(report.contains("Lake\nCheck bag first"), report)
        XCTAssertFalse(report.contains("planetoid.outside"), report)
        let covered = try await tools.perform("plan_gathering_trip", argumentsJSON: #"{"targets":{"crop.001":2}}"#)
        XCTAssertTrue(covered.contains("covered by saved count"), covered)
        XCTAssertFalse(covered.contains("Possible stops"), covered)
        let invalid = try? await tools.perform("plan_gathering_trip", argumentsJSON: #"{"targets":{"personal.001":1}}"#)
        XCTAssertNil(invalid)
        let after = try await journal.read(scope)
        XCTAssertEqual(before, after)
        _ = try await journal.change(.finish, title: goal.title, id: goal.id, in: scope)
        let possiblySpent = try await tools.perform("plan_gathering_trip", argumentsJSON: request)
        XCTAssertTrue(possiblySpent.contains("Recount after finishing a recipe or gift."), possiblySpent)
        XCTAssertFalse(possiblySpent.contains("Gather 3"), possiblySpent)
        let saved = try await tools.reply("save_vignette_goal", argumentsJSON: #"{"name":"Sample Garden"}"#)
        let savedPlan = try await journal.read(scope)
        let vignetteGoal = try XCTUnwrap(savedPlan.goals.first(where: { $0.title == "Sample Garden" }))
        XCTAssertEqual(vignetteGoal.setup?.referenceName, "Sample Garden")
        XCTAssertEqual(vignetteGoal.setup?.gatheringTargets, ["crop.001": 5, "forage.77": 4])
        XCTAssertTrue(saved.text.contains("Saved in this play plan"), saved.text)
        XCTAssertEqual(saved.goal?.id, vignetteGoal.id)
        _ = try await tools.perform("save_vignette_goal", argumentsJSON: #"{"name":"Sample Garden"}"#)
        let afterRetry = try await journal.read(scope)
        XCTAssertEqual(afterRetry, savedPlan)
        let conflict = try? await tools.perform("save_vignette_goal", argumentsJSON: #"{"name":"Sample Garden","title":"Make tart"}"#)
        XCTAssertNil(conflict)
        let afterConflict = try await journal.read(scope)
        XCTAssertEqual(afterConflict, savedPlan)
        await session.close()

        let otherScope = PlayGoalScope(journalID: UUID(), role: try XCTUnwrap(scope.role))
        let other = try await LocalPlanetSession.open(in: otherScope, readings: [], goals: journal, recipes: guide)
        let otherTools = try await other.catalogue()
        let unknown = try await otherTools.perform("plan_gathering_trip", argumentsJSON: request)
        XCTAssertTrue(unknown.contains("target 5 · No saved count. Check bag first."), unknown)
        XCTAssertFalse(unknown.contains("Gather 3"), unknown)
        await other.close()
    }

    func testItemUsesDistinguishesCookingLinksFromLabelLeads() async throws {
        let guide = guide()
        let session = try await LocalPlanetSession.openGuides(gradeReader: guide.reader)
        let tools = try await session.catalogue()
        let first = try await tools.perform("find_item_uses", argumentsJSON: #"{"item_id":"forage.77","limit":1}"#)
        XCTAssertTrue(first.contains("Orchard Friend"), first)
        XCTAssertTrue(first.contains("More usedIn: offset 1"), first)
        XCTAssertTrue(first.contains("recipe.1"), first)
        XCTAssertFalse(first.contains("ingredient label only"), first)
        let second = try await tools.perform("find_item_uses", argumentsJSON: #"{"item_id":"forage.77","relation":"cooksInto","limit":1,"offset":1}"#)
        XCTAssertTrue(second.contains("Fruit Tart"), second)
        XCTAssertTrue(second.contains("ingredient label only"), second)
        XCTAssertFalse(second.contains("Orchard Friend"), second)
        let partial = try await tools.perform("find_item_uses", argumentsJSON: #"{"item_id":"forage.78"}"#)
        XCTAssertTrue(partial.contains("Orchard Friend"), partial)
        XCTAssertTrue(partial.contains("Cooking links:"), partial)
        let invalid = try? await tools.perform("find_item_uses", argumentsJSON: #"{"item_id":"local.77"}"#)
        XCTAssertNil(invalid)
        await session.close()
    }

    func testPickingCluesSurviveWithoutAStopAndPrivateIDsStayLocal() async throws {
        let recipe = try JSONDecoder().decode(RecipeGuide.Recipe.self, from: Data("""
            {"id":"recipe.24","slug":"tart","name":{"eng":"Tart"},"dish":{"slots":[
              {"label":{"eng":"Fruit"},"qty":1,"options":[{"fits":[
                {"id":"forage.77","name":{"eng":"Berry"}},{"id":"local.secret","name":{"eng":"My fruit"}}]}]}
            ]}}
            """.utf8))
        let empty = try await PlayGoalJournal().read(.personal)
        let packing = SavedRecipe(recipe).packing(in: empty)
        let places = try await guide().gathering(for: packing)
        XCTAssertTrue(places.stops.isEmpty)
        XCTAssertTrue(places.report.contains("1 × Fruit"), places.report)
        XCTAssertTrue(places.report.contains("Picked from Berry bush"), places.report)
        XCTAssertTrue(places.report.contains("Corner shop · 10 Dough"), places.report)
        XCTAssertFalse(places.report.contains("local.secret"))
    }

    func testDishDiscoveryMatchesOnlyThisPlanAndKeepsUnconfirmedIdeas() async throws {
        let guide = guide()
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "fixture", server: "one"))
        let tart = try await journal.recordCollection("fruit tart", category: .dishes, state: .wanted,
                                                      note: "Take pears", replacing: nil, in: scope)
        _ = try await journal.recordCollection("Orchard Soup", category: .plants, state: .discovered,
                                               replacing: nil, in: scope)
        let plan = try await journal.read(scope)
        let table = try await guide.dishGuide()
        let choices = table.ideas(in: plan, chefLevel: 1, cookware: "oven")
        XCTAssertEqual(choices.map(\.title), ["Fruit Tart", "Orchard Soup"])
        XCTAssertTrue(choices[1].conditionsUnknown)
        XCTAssertNil(choices[1].entry)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, recipes: guide)
        let tools = try await session.catalogue()
        let filters = #"{"chef_level":1,"cookware":"Oven"}"#
        let first = try await tools.perform("plan_dish_discoveries", argumentsJSON: filters)
        XCTAssertTrue(first.contains("Fruit Tart · Wanted"), first)
        XCTAssertTrue(first.contains("slug: fruit-tart"), first)
        XCTAssertTrue(first.contains("Take pears"), first)
        XCTAssertTrue(first.contains("filter unconfirmed"), first)
        let fruit = try await tools.perform("plan_dish_discoveries", argumentsJSON: #"{"ingredient":"fruit"}"#)
        XCTAssertTrue(fruit.contains("Fruit Tart") && fruit.contains("Sample Pear Tree"), fruit)
        XCTAssertFalse(fruit.contains("Orchard Soup"), fruit)
        let unchanged = try await journal.read(scope)
        XCTAssertEqual(plan, unchanged)
        let found = try await journal.recordCollection("Fruit Tart", category: .dishes, state: .discovered,
                                                       replacing: tart, in: scope)
        XCTAssertEqual(found.note, "Take pears")
        let updated = try await tools.perform("plan_dish_discoveries", argumentsJSON: filters)
        XCTAssertFalse(updated.contains("Fruit Tart"), updated)
        XCTAssertTrue(updated.contains("Orchard Soup · Unrecorded"), updated)
        let learned = try await tools.perform("find_dishes_from_my_bag", argumentsJSON: #"{"browse":true,"learned_only":true,"meal_effect":"Sample Joy"}"#)
        XCTAssertTrue(learned.contains("Fruit Tart"), learned)
        let later = try await tools.perform("plan_dish_discoveries", argumentsJSON:
            #"{"chef_level":1,"cookware":"Oven","offset":1}"#)
        XCTAssertTrue(later.contains("No dish ideas on this page."), later)
        await session.close()
    }

    func testBoatGuideReadsTheFixedUpgradeTable() async throws {
        let session = try await LocalPlanetSession.openGuides(gradeReader: guide().reader)
        let tools = try await session.catalogue()
        let answer = try await tools.perform("search_game_guides", argumentsJSON:
            #"{"query":"How do I get the boat to go further from my island, Sample Harbor?"}"#)
        XCTAssertTrue(answer.contains("4 cells · 3 × Wandering Star"), answer)
        XCTAssertTrue(answer.contains("En Root Signs"), answer)
        XCTAssertTrue(answer.contains("https://miracleparade.com/data/upgrades"), answer)
        let beacon = try await tools.perform("search_game_guides", argumentsJSON: #"{"query":"How do I get more visitors?"}"#)
        XCTAssertTrue(beacon.contains("Stage 1 · Star · 50 Popularity to the next stage\nStage 2 · Moon · the last one listed"), beacon)
        XCTAssertFalse(PopularityGuide.asked("Which Neighbor visits today?"))
        await session.close()
    }

    func testDishNamesSharedAcrossStationsCannotDecideDiscovery() async throws {
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "fixture", server: "one"))
        _ = try await journal.recordCollection("Tea", category: .dishes, state: .discovered, replacing: nil, in: scope)
        _ = try await journal.recordCollection("Tart", category: .dishes, state: .wanted, replacing: nil, in: scope)
        let plan = try await journal.read(scope)
        let guide = DishGuide(dishes: [
            .init(id: "recipe.1", name: "Tea", slug: "tea", level: 1, cookware: "Cooking Pot"),
            .init(id: "recipe.2", name: "TEA", slug: "iced-tea", level: 1, cookware: "Blender"),
            .init(id: "recipe.3", name: "Tart", slug: "tart", level: 2, cookware: "Cooking Pot")
        ])
        let ideas = guide.ideas(in: plan, chefLevel: 2, cookware: "Cooking Pot")
        XCTAssertEqual(ideas.map(\.id), ["recipe.3", "recipe.1"])
        XCTAssertTrue(ideas[1].ambiguous)
        XCTAssertNil(ideas[1].entry)
    }

    func testAmbiguousLegacyNameDoesNotQualifyCookingOnlineOrOffline() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AmbiguousCookingFixture.self]
        let recipes = RecipeGuide(session: URLSession(configuration: config))
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "1", server: "fixture"))
        let journal = PlayGoalJournal()
        _ = try await journal.recordCollection("Tea", category: .dishes, state: .discovered, replacing: nil, in: scope)
        let first = SavedRecipe(try await recipes.recipe("tea"))
        _ = try await journal.change(.save, title: "Make Tea", recipe: first, in: scope)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, recipes: recipes)
        let tools = try await session.catalogue()
        let offline = #"{"learned_only":true}"#
        let browse = #"{"browse":true,"chef_level":1,"learned_only":true}"#
        for arguments in [offline, browse] {
            let report = try await tools.perform("find_dishes_from_my_bag", argumentsJSON: arguments)
            XCTAssertTrue(report.contains("No dishes on this page have uncontradicted learned evidence."), report)
        }
        let table = try await recipes.dishGuide()
        let legacy = try await journal.exportPortablePlayer(in: scope, dishGuide: table)
        XCTAssertTrue(legacy.omitted.contains { $0.contains("Tea") && $0.contains("which recipe it is") })
        _ = try await journal.recordRecipeBook([.init(uid: "1", server: "fixture", recipeID: "recipe.1",
            name: "Tea", mark: .learned, observedAt: "2026-01-01T10:00:00Z")], in: scope)
        for arguments in [offline, browse] {
            let report = try await tools.perform("find_dishes_from_my_bag", argumentsJSON: arguments)
            XCTAssertTrue(report.contains("Recipe book: learned"), report)
        }
        let plan = try await journal.read(scope)
        XCTAssertEqual(table.ideas(in: plan, chefLevel: nil, cookware: nil).map(\.id), ["recipe.2"])
        await session.close()
    }

    func testNamedGiftOnlyWithholdsMatchingCountWhenPublicNamesAreAvailable() async throws {
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "1", server: "fixture"))
        let packet = Data(#"{"format":"petit-player-v9","exported_at":"2026-01-02T00:00:00Z","goals":[],"observations":[],"markets":{},"crop_watches":[],"home_price_history":[],"collection_entries":[],"play_preferences":{},"home_stock_history":[],"ingredient_counts":[{"uid":"1","server":"fixture","item_id":"forage.77","quantity":2,"observed_at":"2026-01-01T10:00:00Z"},{"uid":"1","server":"fixture","item_id":"forage.78","quantity":3,"observed_at":"2026-01-01T10:00:00Z"}],"neighbor_visits":[{"uid":"1","server":"fixture","name":"Friend","visited_at":"2026-01-01T11:00:00Z","gift":"Berry"}]}"#.utf8)
        let offline = try await journal.previewPortablePlayer(packet, in: scope)
        XCTAssertTrue(offline.plan.incoming.ingredientBag.isEmpty)
        let preview = try await journal.previewPortablePlayer(packet, in: scope, catalogue: guide())
        XCTAssertEqual(preview.plan.incoming.ingredientBag.map(\.itemID), ["forage.78"])
        XCTAssertTrue(preview.skipped.contains { $0.contains("forage.77") && $0.contains("Berry") && $0.contains("recount") })
        XCTAssertFalse(preview.skipped.contains { $0.contains("forage.78") && $0.contains("recount") })
    }

    func testEqualTimeLockAndDiscoveryRemainConflictingInCookingTools() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "1", server: "fixture"))
        let journal = PlayGoalJournal()
        let recipes = guide()
        let table = try await recipes.dishGuide()
        let date = try XCTUnwrap(PlanetReading.instant("2026-01-01T12:00:00Z"))
        _ = try await journal.confirmLearnedDishes(table.recipeBookMatches(["Fruit Tart"]), capturedAt: date, in: scope)
        _ = try await journal.recordRecipeBook([.init(uid: "1", server: "fixture", recipeID: "recipe.9",
            name: "Fruit Tart", mark: .locked, observedAt: "2026-01-01T13:00:00+01:00")], in: scope)
        let plan = try await journal.read(scope)
        let idea = try XCTUnwrap(table.ideas(in: plan, chefLevel: nil, cookware: nil).first { $0.id == "recipe.9" })
        XCTAssertTrue(idea.status.contains("Conflicting"), idea.status)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureRecipes.self]
        let neighbors = NeighborGuide(session: URLSession(configuration: config))
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, recipes: recipes, neighbors: neighbors)
        let tools = try await session.catalogue()
        let general = try await tools.perform("find_dishes_from_my_bag", argumentsJSON: #"{"browse":true,"meal_effect":"Sample Joy"}"#)
        XCTAssertTrue(general.contains("Conflicting recipe book and collection reports"), general)
        let learned = try await tools.perform("find_dishes_from_my_bag", argumentsJSON: #"{"browse":true,"meal_effect":"Sample Joy","learned_only":true}"#)
        XCTAssertFalse(learned.contains("Fruit Tart"), learned)
        XCTAssertTrue(learned.contains("No dishes on this page have uncontradicted learned evidence."), learned)
        let gifts = try await tools.perform("plan_neighbor_gift_from_journal", argumentsJSON: #"{"slug":"tart-friend","include_cooking":true}"#)
        XCTAssertTrue(gifts.contains("conflicting reports; check in game"), gifts)
        let learnedGifts = try await tools.perform("plan_neighbor_gift_from_journal", argumentsJSON: #"{"slug":"tart-friend","learned_only":true}"#)
        XCTAssertFalse(learnedGifts.contains("recipe recipe.9"), learnedGifts)
        await session.close()
    }

    func testEarningsStartWithTheOpenBagAndOnlySearchAPublicTopic() async throws {
        let guide = guide()
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "fixture", server: "one"))
        let saved = try await journal.recordCrop(itemID: "001", name: "Private Pear", quantity: 7, in: scope)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, recipes: guide, gradeReader: guide.reader)
        let tools = try await session.catalogue()
        let answer = try await tools.reply("search_game_guides", argumentsJSON: #"{"query":"How do I get Dough with my 7 Private Pears?"}"#)
        let bag = try XCTUnwrap(answer.text.range(of: "Private Pear [001] · 7 counted"))
        let tip = try XCTUnwrap(answer.text.range(of: "Compare today's offers."))
        XCTAssertLessThan(bag.lowerBound, tip.lowerBound)
        XCTAssertTrue(answer.text.contains("https://miracleparade.com/guides/how-to-earn-dough"))
        XCTAssertTrue(tools.selectionIndex.contains("search_game_guides"))
        XCTAssertTrue(tools.selectionIndex.contains("find_dishes_from_my_bag"))
        XCTAssertTrue(tools.selectionIndex.contains("plan_neighbor_gift_round"))
        let many = (1...40).map { ("\($0 + 100)", "Pear \($0)" as String?, 2) }
        _ = try await journal.recordCrops(many, in: scope)
        let long = try await tools.reply("search_game_guides", argumentsJSON: #"{"query":"Dough"}"#)
        XCTAssertGreaterThan(long.text.utf8.count, 1800)
        let excerpt = try XCTUnwrap(OnDeviceChatContext.excerpt(of: long.text, operation: long.operation, allowance: 400))
        XCTAssertLessThanOrEqual(OnDeviceChatContext.estimatedTokens(excerpt), 400)
        XCTAssertTrue(excerpt.contains("counted") && excerpt.contains("Compare today's offers."), excerpt)
        XCTAssertTrue(excerpt.contains("https://miracleparade.com/guides/how-to-earn-dough"), excerpt)
        XCTAssertTrue(excerpt.contains("Excerpt · ") && excerpt.hasSuffix("Check them before acting."), excerpt)
        let after = try await journal.read(scope)
        XCTAssertEqual(after.cropBag.first(where: { $0.itemID == "001" }), saved.cropBag.first)
        await session.close()
    }

    func testMealEffectFiltersDiscoveryAndBagWithoutSendingTheQueryToTheCatalogue() async throws {
        let recipeGuide = guide()
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "fixture", server: "one"))
        let plan = try await journal.read(scope)
        let table = try await recipeGuide.dishGuide()
        let matches = table.ideas(in: plan, chefLevel: nil, cookware: nil, mealEffect: "  sample joy  ")
        XCTAssertEqual(matches.map(\.id), ["recipe.9"])
        let gift = try XCTUnwrap(matches.first?.dish.mealEffects.first)
        XCTAssertTrue(gift.whenGifted)
        XCTAssertEqual(gift.chancePercent, 50)
        XCTAssertEqual(gift.durationOrGain, "+30 Strength")

        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, recipes: recipeGuide)
        let tools = try await session.catalogue()
        let discovery = try await tools.perform("plan_dish_discoveries", argumentsJSON: #"{"meal_effect":"Sample Joy"}"#)
        XCTAssertTrue(discovery.contains("Fruit Tart"), discovery)
        XCTAssertTrue(discovery.contains("Sample Joy · When gifted · 50% chance"), discovery)
        XCTAssertFalse(discovery.contains("Orchard Soup"), discovery)
        let fromBag = try await tools.perform("find_dishes_from_my_bag", argumentsJSON: #"{"browse":true,"meal_effect":"Sample Cast"}"#)
        XCTAssertTrue(fromBag.contains("Orchard Soup"), fromBag)
        XCTAssertTrue(fromBag.contains("Sample Cast · When eaten · 40% chance"), fromBag)
        XCTAssertFalse(fromBag.contains("Fruit Tart"), fromBag)
        let activity = try await tools.perform("find_dishes_from_my_bag", argumentsJSON: #"{"meal_effect":"fishing","language":"eng"}"#)
        XCTAssertTrue(activity.contains("Orchard Soup") && activity.contains("Sample Cast · When eaten · 40% chance"), activity)
        let german = try await tools.perform("find_dishes_from_my_bag", argumentsJSON: #"{"meal_effect":"Angeln","language":"deu"}"#)
        XCTAssertTrue(german.contains("Musterwurf") && german.contains("Hilft beim Angeln."), german)
        let choices = try await tools.perform("plan_dish_discoveries", argumentsJSON: #"{"meal_effect":"catching fish","language":"eng"}"#)
        XCTAssertTrue(choices.contains("Sample Cast") && choices.contains("Helps with fishing."), choices)
        XCTAssertFalse(choices.contains("Sample Joy"), choices)
        XCTAssertFalse(choices.contains("No dish ideas"), choices)
        for code in CatalogueReader.languageCodes {
            let answer = try await tools.perform("plan_dish_discoveries", argumentsJSON:
                #"{"meal_effect":"fishing","language":"\#(code)"}"#)
            XCTAssertTrue(answer.contains("Orchard Soup") && answer.contains("When eaten"), "\(code) · \(answer)")
        }
        await session.close()
    }

    func testIngredientLinksAndClassLabelsAreLeadsUntilTheExactChoiceIsListed() async throws {
        let guide = guide()
        let book = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "fixture", server: "one"))
        let plan = try await book.read(scope)
        let ingredients = try await guide.cookingIngredients()
        let berry = try XCTUnwrap(CookingIngredient.resolve(" berry ", among: ingredients))
        let egg = try XCTUnwrap(CookingIngredient.resolve("forage.78", among: ingredients))
        XCTAssertNil(CookingIngredient.resolve("Fig", among: ingredients))
        XCTAssertEqual(CookingIngredient.resolve("forage.81", among: ingredients)?.name, "FIG")
        let table = try await guide.dishGuide()
        XCTAssertTrue(table.ideas(in: plan, chefLevel: nil, cookware: nil, ingredient: egg).isEmpty)
        let menu = try await guide.menu(chefLevel: nil, cookware: nil, offset: 0, ingredient: berry)
        XCTAssertEqual(menu.total, 2)
        XCTAssertNil(menu.nextOffset)
        let ranked = menu.choices(in: plan)
        XCTAssertEqual(ranked.map(\.id), ["recipe.9", "recipe.1"])
        XCTAssertEqual(ranked.compactMap(\.dish.ingredientEvidence),
                       ["Berry · Listed ingredient option", "Berry · Check this ingredient in game"])
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: book, recipes: guide)
        let tools = try await session.catalogue()
        let ideas = try await tools.perform("plan_dish_discoveries", argumentsJSON: #"{"ingredient":"Berry"}"#)
        XCTAssertTrue(ideas.contains("Berry · Cooking link"), ideas)
        XCTAssertTrue(ideas.contains("Berry · Ingredient label only"), ideas)
        let result = try await tools.perform("find_dishes_from_my_bag", argumentsJSON:
            #"{"browse":true,"ingredient":"forage.77"}"#)
        XCTAssertTrue(result.contains("Berry · Listed ingredient option"), result)
        XCTAssertTrue(result.contains("Berry · Check this ingredient in game"), result)
        let pears = try await tools.perform("find_dishes_from_my_bag", argumentsJSON:
            #"{"browse":true,"ingredient":"pears"}"#)
        XCTAssertTrue(pears.contains("Pear · Listed ingredient option"), pears)
        let fish = try await tools.perform("plan_dish_discoveries", argumentsJSON: #"{"ingredient":"Silver Trout"}"#)
        XCTAssertTrue(fish.contains("Silver Trout · Cooking link"), fish)
        let ambiguous = try await tools.perform("plan_dish_discoveries", argumentsJSON: #"{"ingredient":"Fig"}"#)
        XCTAssertTrue(ambiguous.contains("forage.80") && ambiguous.contains("forage.81"), ambiguous)
        let named = try await tools.perform("find_dishes_from_my_bag", argumentsJSON: #"{"ingredient":"Berry"}"#)
        XCTAssertTrue(named.contains("Berry · Listed ingredient option"), named)
        let after = try await book.read(scope)
        XCTAssertEqual(after, plan)
        await session.close()
    }

    func testPantryComparesEachDishSeparatelyAndKeepsUnknownUnlocks() async throws {
        let guide = guide()
        let book = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "fixture", server: "one"))
        let tart = SavedRecipe(try await guide.recipe("fruit-tart"))
        let goal = try await book.change(.save, title: "Cook tart", recipe: tart, in: scope)
        try await book.countIngredient(goalID: goal.id, itemID: "crop.001", quantity: 4, in: scope)
        let bench = SavedRecipe(try await guide.recipe("garden-bench"))
        _ = try await book.change(.save, title: "Build bench", recipe: bench, in: scope)
        let plan = try await book.read(scope)
        let menu = try await guide.menu(chefLevel: 1, cookware: "oven", offset: 0)
        XCTAssertEqual(menu.total, 6)
        XCTAssertEqual(menu.nextOffset, 5)
        XCTAssertEqual(menu.unavailable, ["recipe.20", "recipe.21", "recipe.22"])
        XCTAssertEqual(menu.choices(in: plan).map(\.id), ["recipe.9", "recipe.1"])
        let last = try await guide.menu(chefLevel: 1, cookware: "oven", offset: 5)
        XCTAssertEqual(last.unavailable, ["recipe.23"])
        XCTAssertNil(last.nextOffset)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: book, recipes: guide)
        let tools = try await session.catalogue()
        let online = try await tools.perform("find_dishes_from_my_bag", argumentsJSON:
            #"{"browse":true,"chef_level":1,"cookware":"Oven"}"#)
        XCTAssertTrue(online.contains("Recorded counts cover 1 × Fruit Tart"), online)
        XCTAssertTrue(online.contains("Next offset: 5"), online)
        XCTAssertTrue(online.contains("Orchard Soup"), online)
        do { _ = try await guide.recipe("busy"); XCTFail("Expected provider backoff") }
        catch RecipeGuide.Failure.rateLimited { }
        let saved = try await tools.perform("find_dishes_from_my_bag", argumentsJSON: "{}")
        XCTAssertTrue(saved.contains(goal.id.uuidString), saved)
        XCTAssertFalse(saved.contains("Garden Bench"), saved)
        let after = try await book.read(scope)
        XCTAssertEqual(after, plan)
        await session.close()
    }

    func testScreenshotCountsRespectMarketGradesAndNewerIngredientCorrections() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "fixture", server: "one"))
        let book = PlayGoalJournal()
        let recipe = SavedRecipe(try await guide().recipe("fruit-tart"))
        let goal = try await book.change(.save, title: "Cook tart", recipe: recipe, in: scope)
        let captured = Date(timeIntervalSince1970: 1_000)
        let later = captured.addingTimeInterval(30)
        try await book.countIngredients([(goal.id, "crop.001", 2), (goal.id, "forage.77", 2)], in: scope,
                                        now: later, screenshotTakenAt: captured)
        let counted = try await book.read(scope)
        XCTAssertEqual(counted.cropBag.map(\.itemID), ["001"])
        XCTAssertEqual(counted.ingredientBag.map(\.itemID), ["forage.77"])
        for row in counted.cropBag + counted.ingredientBag {
            XCTAssertEqual(row.observedAt, captured)
            XCTAssertEqual(row.origin, .screenshot)
        }
        XCTAssertTrue(recipe.packing(in: counted).report.contains("confirmed screenshot"))
        XCTAssertEqual(recipe.largestCountedBatch(in: counted), 1)

        try await book.countIngredient(goalID: goal.id, itemID: "forage.77", quantity: 0, in: scope, now: later)
        do {
            try await book.countIngredients([(goal.id, "crop.001", 9), (goal.id, "forage.77", 1)], in: scope,
                                            now: later, screenshotTakenAt: captured)
            XCTFail("A stale second count must stop the whole save")
        } catch PlayGoalJournal.InputError.supersededCount { }
        let unchanged = try await book.read(scope)
        XCTAssertEqual(unchanged.cropBag, counted.cropBag)
        XCTAssertEqual(unchanged.ingredientBag.first?.quantity, 0)
        let partial = try await book.countIngredients([(goal.id, "crop.001", 9)], in: scope,
                                                      now: later, screenshotTakenAt: captured)
        XCTAssertEqual(partial.cropBag.first?.quantity, 9)
        XCTAssertEqual(partial.ingredientBag, unchanged.ingredientBag)
        try await book.recordCrop(itemID: "001", name: "Pear", quantity: 1, in: scope, now: later)
        for id in ["crop.001", "forage.77"] {
            do {
                try await book.countIngredient(goalID: goal.id, itemID: id, quantity: 3, in: scope,
                                               now: later, screenshotTakenAt: captured)
                XCTFail("An older image replaced the current count")
            } catch PlayGoalJournal.InputError.supersededCount { }
        }
        let corrected = try await book.read(scope)
        XCTAssertEqual(corrected.cropBag.first?.quantity, 1)
        XCTAssertEqual(corrected.ingredientBag.first?.quantity, 0)
        XCTAssertFalse(recipe.packing(in: corrected).covered)
    }

    func testOfferAPearOnlyWhenTheTartCanSpareIt() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "fixture", server: "one"))
        let book = PlayGoalJournal()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureRecipes.self]
        let neighbor = NeighborGuide(session: URLSession(configuration: config))
        let visit = try await neighbor.visit("orchard-friend")
        let tart = SavedRecipe(try await guide().recipe("fruit-tart"))
        let food = try await book.change(.save, title: tart.defaultGoalTitle, recipe: tart, in: scope)
        let plan = try await book.countIngredient(goalID: food.id, itemID: "crop.001", quantity: 4, in: scope)
        let choice = try XCTUnwrap(visit.favorites(in: plan).first)
        XCTAssertFalse(choice.canSuggest)
        XCTAssertEqual(choice.neededForRecipe, "Fruit Tart")
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: book, neighbors: neighbor)
        let tools = try await session.catalogue()
        let args = #"{"slug":"orchard-friend"}"#
        let held = try await tools.perform("plan_neighbor_gift_from_journal", argumentsJSON: args)
        XCTAssertTrue(held.contains("Keep this stack for Fruit Tart."), held)
        XCTAssertFalse(held.contains("Check Prize Pear first."), held)

        // The default allocation uses all four pears, but a berry can replace one in the fruit slot.
        let flexible = try await book.countIngredient(goalID: food.id, itemID: "forage.77", quantity: 1, in: scope)
        XCTAssertEqual(tart.packing(in: flexible).marketReserves["001"], 4)
        let spare = try await tools.perform("plan_neighbor_gift_from_journal", argumentsJSON: args)
        XCTAssertTrue(spare.contains("Check Prize Pear first."), spare)
        let unchanged = try await book.read(scope)
        XCTAssertEqual(unchanged, flexible)
        let gift = try await book.planGiftVisit(visit, giftID: choice.id, in: scope)
        let saved = try await book.read(scope)
        XCTAssertTrue(saved.packRecipes([(food.id, 1)], giftGoals: [gift.id]).covered)
        XCTAssertTrue(try XCTUnwrap(visit.favorites(in: saved).first).canSuggest)
        let fewer = try await book.countIngredient(goalID: food.id, itemID: "crop.001", quantity: 3, in: scope)
        XCTAssertFalse(try XCTUnwrap(visit.favorites(in: fewer).first).canSuggest)
        await session.close()
    }

    func testGiftAndTartShareTheSamePearsBeforePricing() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "fixture", server: "one"))
        let book = PlayGoalJournal()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureRecipes.self]
        let neighbor = NeighborGuide(session: URLSession(configuration: config))
        let visit = try await neighbor.visit("orchard-friend")
        let gift = try await book.planGiftVisit(visit, giftID: "crop.001", in: scope)
        let tart = SavedRecipe(try await guide().recipe("fruit-tart"))
        let food = try await book.change(.save, title: tart.defaultGoalTitle, recipe: tart, in: scope)
        let now = Date()
        let board = CropBoard(observedAt: now, rowsSeen: 1, offers: [.init(itemID: "001", code: "Hill", unitPrice: 21, name: "Pear")])
        let shop = HomeShopReading(observedAt: now, endsAt: now.addingTimeInterval(3600),
                                   bids: [.init(itemID: "001", name: "Pear", unitPrice: 17)], board: board)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: book, recipes: guide(), homeShop: shop)
        _ = try await session.changeBag(action: "record", itemID: "crop.001", quantity: 2, recipeGoalID: gift.id.uuidString)
        let short = try await book.countIngredient(goalID: food.id, itemID: "forage.77", quantity: 2, in: scope)
        XCTAssertTrue(tart.packing(in: short).covered)
        XCTAssertTrue(short.packRecipes([], giftGoals: [gift.id]).covered)
        XCTAssertTrue(short.packRecipes([(food.id, 3)], giftGoals: [gift.id]).smallerBatches.isEmpty)
        let both = short.packRecipes([(food.id, 1)], giftGoals: [gift.id])
        XCTAssertFalse(both.covered)
        XCTAssertTrue(both.nextAction.contains("1 unfilled"), both.report)
        let giftPreview = short.previewRecipe(tart, crafts: 1, replacing: food.id, extraIDs: [gift.id, food.id])
        XCTAssertEqual(giftPreview.choices.map(\.id), [gift.id])
        XCTAssertEqual(giftPreview.packing.report, both.report)
        let trial = try await session.lookupRecipe(slug: "fruit-tart", crafts: 1, giftGoals: [gift.id.uuidString])
        XCTAssertTrue(trial.contains(both.report), trial)
        let shared = try await session.reply("list_play_goals", goalQuery: "crop.001")
        XCTAssertNil(shared.goal)
        let bag = try XCTUnwrap(shared.matchingBag)
        XCTAssertEqual(bag.targets[gift.id], gift.packingTarget)
        XCTAssertEqual(bag.targets[food.id], food.packingTarget)
        XCTAssertTrue(short.matchesPackingTargets(bag.targets))
        let byGrade = try await session.reply("list_play_goals", marketID: "001")
        XCTAssertEqual(byGrade.matchingBag?.targets, bag.targets)
        XCTAssertTrue(byGrade.text.contains("2 counted"), byGrade.text)
        XCTAssertTrue(byGrade.text.contains("1 unfilled"), byGrade.text)
        XCTAssertFalse(byGrade.text.contains("unallocated"))
        XCTAssertTrue(byGrade.text.contains("Pear [crop.001] as an option for 2 × Fruit"), byGrade.text)
        XCTAssertFalse(byGrade.text.contains("Berry [forage.77]"))
        let differentGrade = try await session.reply("list_play_goals", marketID: "1")
        XCTAssertNil(differentGrade.matchingBag)
        XCTAssertNil(differentGrade.goal)
        XCTAssertTrue(differentGrade.text.contains("No count recorded"), differentGrade.text)
        XCTAssertTrue(differentGrade.text.contains("No open recipe or gift"), differentGrade.text)
        XCTAssertFalse(differentGrade.text.contains(food.title))
        XCTAssertNil(food.savedPlanDetail)
        var renamed = gift
        renamed.title = "Tea at dawn"
        XCTAssertEqual(renamed.savedPlanDetail, "Gift for Orchard Friend · Prize Pear [crop.001]")
        XCTAssertTrue(shared.text.contains("One bag for 2 matching goals"), shared.text)
        XCTAssertTrue(shared.text.contains("1 unfilled"), shared.text)
        XCTAssertTrue(shared.text.contains("Pear [crop.001] as an option for 2 × Fruit"), shared.text)
        XCTAssertTrue(shared.text.contains("Pear [crop.001] · 2 × Pear"), shared.text)
        let unfiltered = try await session.answer("list_play_goals")
        XCTAssertFalse(unfiltered.contains("One bag for"))
        let heldGift = try await session.answer("plan_play_session", skipGoalIDs: [gift.id.uuidString],
                                               reserveGoalIDs: [gift.id.uuidString])
        XCTAssertTrue(heldGift.contains("Keeping supplies for later: " + gift.title), heldGift)
        XCTAssertTrue(heldGift.contains("1 unfilled"), heldGift)
        XCTAssertTrue(heldGift.contains("1. " + food.title), heldGift)
        XCTAssertFalse(both.sale(in: short, using: nil).contains("available"))
        let blocked = try await session.answer("plan_bag_sale")
        XCTAssertTrue(blocked.contains("Check the ingredients"), blocked)
        XCTAssertFalse(blocked.contains("Total:"))
        XCTAssertFalse(short.packRecipes([], giftGoals: [gift.id, gift.id]).covered)

        // Two berries cover the flexible slot. Only the fixed pair and the gift use pears.
        _ = try await book.recordCrop(itemID: "001", name: "Pear", quantity: 3, in: scope)
        let substituted = try await session.reply("list_play_goals", marketID: "001")
        XCTAssertTrue(substituted.text.contains("2 for Fruit Tart · 1 for Orchard Friend’s gift · 0 unallocated"), substituted.text)

        // The flexible fruit slot must also use pears once there are no berries.
        _ = try await book.countIngredient(goalID: food.id, itemID: "forage.77", quantity: 0, in: scope)
        let ready = try await book.recordCrop(itemID: "001", name: "Pear", quantity: 6, in: scope, now: now)
        let allPears = try await session.reply("list_play_goals", marketID: "001")
        XCTAssertTrue(allPears.text.contains("4 for Fruit Tart · 1 for Orchard Friend’s gift · 1 unallocated"), allPears.text)
        let lower = ready.packRecipes([(food.id, 3)], giftGoals: [gift.id])
        XCTAssertFalse(lower.covered)
        XCTAssertEqual(lower.smallerBatches.map(\.goalID), [food.id])
        XCTAssertEqual(lower.smallerBatches.map(\.crafts), [1])
        let smaller = try await session.lookupRecipe(savedGoalID: food.id.uuidString, crafts: 3, priceSurplus: true,
                                                    giftGoals: [gift.id.uuidString])
        XCTAssertTrue(smaller.contains("\(food.title) [\(food.id)]: try 1 instead."), smaller)
        XCTAssertFalse(smaller.contains("Total:"))
        let answer = try await session.lookupRecipe(savedGoalID: food.id.uuidString, priceSurplus: true,
                                                   giftGoals: [gift.id.uuidString])
        XCTAssertTrue(answer.contains("1 × Prize Pear for Orchard Friend"), answer)
        XCTAssertTrue(answer.contains("keep 5 · 1 available"), answer)
        XCTAssertFalse(answer.contains("Largest batch"))
        let automatic = try await session.answer("plan_bag_sale", keep: ["001": 3])
        XCTAssertTrue(automatic.contains("keep 5 · 1 available"), automatic)
        XCTAssertTrue(automatic.contains("4 for Fruit Tart · 1 for Orchard Friend’s gift · Already covers your minimum of 3"), automatic)
        XCTAssertTrue(automatic.contains("Total: 21 Dough"), automatic)
        XCTAssertEqual(ready.bagSaleAdvice(using: shop).visitCode, "Hill")
        let skip = [gift.id.uuidString]
        let shortfall = try await session.answer("plan_bag_sale", targetDough: 30)
        XCTAssertTrue(shortfall.contains("keep 5 · 1 available"), shortfall)
        XCTAssertTrue(shortfall.contains("still short by 9"), shortfall)
        let reached = try await session.answer("plan_bag_sale", targetDough: 30, skipGoalIDs: skip)
        XCTAssertTrue(reached.contains("keep 4 · 2 available"), reached)
        XCTAssertTrue(reached.contains("Total: 34 Dough"), reached)
        XCTAssertTrue(reached.contains("Target 30 Dough · 2 units"), reached)
        let invalidTarget = try? await session.answer("plan_bag_sale", targetDough: 0)
        XCTAssertNil(invalidTarget)
        let withoutGift = try await session.answer("plan_bag_sale", skipGoalIDs: skip)
        XCTAssertTrue(withoutGift.contains("excluded from this estimate: 1"), withoutGift)
        XCTAssertTrue(withoutGift.contains("Not packed · \(gift.title) · Can use Pear [001]"), withoutGift)
        XCTAssertFalse(withoutGift.contains("Not packed · \(food.title)"))
        XCTAssertTrue(gift.canUseCrop("001"))
        XCTAssertTrue(food.canUseCrop("001"))
        XCTAssertFalse(food.canUseCrop("1"))
        XCTAssertFalse(gift.canUseCrop("1"))
        let pearGoals = try await session.reply("list_play_goals", goalQuery: "crop.001")
        XCTAssertNil(pearGoals.goal)
        XCTAssertTrue(pearGoals.text.contains(food.title), pearGoals.text)
        XCTAssertTrue(pearGoals.text.contains(gift.title), pearGoals.text)
        XCTAssertTrue(pearGoals.text.contains("Recipe options · Pear [crop.001]"), pearGoals.text)
        XCTAssertTrue(pearGoals.text.contains("together."), pearGoals.text)
        let berry = try await session.reply("list_play_goals", goalQuery: "berry")
        XCTAssertEqual(berry.goal?.id, food.id)
        XCTAssertTrue(berry.text.contains("Recipe options · Berry [forage.77]"), berry.text)
        XCTAssertTrue(withoutGift.contains("keep 4 · 2 available"), withoutGift)
        let plan = try await session.answer("plan_play_session", skipGoalIDs: skip)
        XCTAssertTrue(plan.contains("Skipped this visit: " + gift.title), plan)
        XCTAssertTrue(plan.contains("1. " + food.title), plan)
        let invalid = try? await session.answer("plan_bag_sale", skipGoalIDs: [UUID().uuidString])
        XCTAssertNil(invalid, "An unknown goal must not produce an estimate.")
        let allKept = try await session.answer("plan_bag_sale", keep: ["001": 6])
        XCTAssertTrue(allKept.contains("No recorded surplus"), allKept)
        XCTAssertTrue(allKept.contains("4 for Fruit Tart · 1 for Orchard Friend’s gift · 1 extra to reach your minimum of 6"), allKept)
        let shortMinimum = ready.bagSale(using: nil, keep: ["001": 8])
        XCTAssertTrue(shortMinimum.contains("1 extra kept · 2 short of your minimum of 8"), shortMinimum)
        let manual = try await session.answer("plan_bag_sale", keep: ["001": 3], reserveVisit: false)
        XCTAssertTrue(manual.contains("Your minimum of 3"), manual)
        XCTAssertFalse(manual.contains("4 for Fruit Tart"), manual)
        XCTAssertTrue(manual.contains("excluded from this estimate: 2"), manual)
        XCTAssertTrue(manual.contains("Total: 63 Dough"), manual)
        let lines = LocalPlanetSession.firstMoves(plan: ready, agenda: ready.agenda(), progress: nil)
        XCTAssertTrue(lines[0].contains("Fruit Tart") && lines[0].contains("Prize Pear"), lines[0])

        // Only one goal fits. Changing which goes first must change the pears held back for it.
        let times = [food.id.uuidString: 10, gift.id.uuidString: 8]
        for (choice, free, kept) in [(food, 5, 4), (gift, 7, 1)] {
            let first = choice.id.uuidString
            let moves = try await session.answer("plan_play_session", availableMinutes: 15,
                                                 visitEstimates: times, firstGoalID: first)
            XCTAssertTrue(moves.contains("1. " + choice.title), moves)
            XCTAssertTrue(moves.contains("\(free) min left"), moves)
            let other = choice.id == food.id ? gift : food
            XCTAssertTrue(moves.contains("“\(other.title)” would replace “\(choice.title)”"), moves)
            let surplus = try await session.answer("plan_bag_sale", availableMinutes: 15,
                                                   visitEstimates: times, firstGoalID: first)
            XCTAssertTrue(surplus.contains("keep \(kept) · \(6 - kept) available"), surplus)
            let sale = try await session.answer("plan_bag_sale", availableMinutes: 15, targetDough: 50,
                                                visitEstimates: times, firstGoalID: first)
            if choice.id == food.id {
                XCTAssertTrue(sale.contains("still short by 8"), sale)
            } else {
                XCTAssertTrue(sale.contains("Target 50 Dough · 3 units"), sale)
                XCTAssertTrue(sale.contains("Total: 51 Dough"), sale)
            }
        }
        let deferred = try await session.answer("plan_play_session", availableMinutes: 15, skipGoalIDs: skip,
                                                visitEstimates: times, firstGoalID: gift.id.uuidString)
        XCTAssertTrue(deferred.contains("is skipped") && deferred.contains("1. " + food.title), deferred)
        let tooLong = try await session.answer("plan_bag_sale", availableMinutes: 9,
                                              visitEstimates: times, firstGoalID: food.id.uuidString)
        XCTAssertTrue(tooLong.contains("needs more time") && tooLong.contains("keep 1 · 5 available"), tooLong)
        let later = try await session.answer("plan_bag_sale", availableMinutes: 9, targetDough: 30,
                                             keep: ["001": 3], visitEstimates: times,
                                             reserveGoalIDs: [food.id.uuidString, gift.id.uuidString, food.id.uuidString])
        XCTAssertTrue(later.contains("Also packing for: " + food.title), later)
        XCTAssertTrue(later.contains("keep 5 · 1 available"), later)
        XCTAssertTrue(later.contains("still short by 9"), later)
        let skippedButPacked = try await session.answer("plan_bag_sale", skipGoalIDs: skip, reserveGoalIDs: skip)
        XCTAssertTrue(skippedButPacked.contains("keep 5 · 1 available"), skippedButPacked)
        let allSkipped = [gift.id.uuidString, food.id.uuidString]
        let heldOnly = try await session.answer("plan_play_session", availableMinutes: 15, skipGoalIDs: allSkipped,
                                                reserveGoalIDs: [food.id.uuidString])
        XCTAssertTrue(heldOnly.contains("Keeping supplies for later: " + food.title), heldOnly)
        XCTAssertTrue(heldOnly.contains("Recorded counts cover 1 × Fruit Tart"), heldOnly)
        XCTAssertTrue(heldOnly.contains("15 min left after planned goals."), heldOnly)
        let back = ready.agenda(reserveGoalIDs: [gift.id, food.id])
        XCTAssertTrue(back.keptForLater.isEmpty)
        XCTAssertEqual(back.recipeOrders.map { $0.goalID }, [food.id])
        XCTAssertEqual(back.giftGoals, [gift.id])
        let sold = try await session.answer("plan_bag_sale", reserveGoalIDs: allSkipped)
        XCTAssertTrue(sold.contains("keep 5 · 1 available"), sold)
        let badPlan = try? await session.answer("plan_play_session", reserveGoalIDs: [UUID().uuidString])
        XCTAssertNil(badPlan)
        let justGift = try await session.answer("plan_bag_sale", reserveVisit: false, reserveGoalIDs: skip)
        XCTAssertTrue(justGift.contains("keep 1 · 5 available"), justGift)
        let badReserve = try? await session.answer("plan_bag_sale", reserveGoalIDs: [UUID().uuidString])
        XCTAssertNil(badReserve)
        let unknown = try await session.answer("plan_play_session", availableMinutes: 15, firstGoalID: food.id.uuidString)
        XCTAssertTrue(unknown.contains("needs a time estimate"), unknown)
        for tool in ["plan_play_session", "plan_bag_sale"] {
            let stale = try? await session.answer(tool, firstGoalID: UUID().uuidString)
            XCTAssertNil(stale)
        }
        let original = try await book.read(scope)
        XCTAssertEqual(original, ready)
        let beforeGift = Date.now
        let finished = try await book.setCompleted(true, id: gift.id, in: scope)
        let oldGift = try? await session.answer("plan_bag_sale", reserveGoalIDs: skip)
        XCTAssertNil(oldGift)
        XCTAssertTrue(finished.agenda().giftGoals.isEmpty)
        XCTAssertFalse(finished.packRecipes([], giftGoals: [gift.id]).covered)
        let afterVisit = try await session.answer("plan_bag_sale")
        XCTAssertTrue(afterVisit.contains("Recheck before selling: Pear"), afterVisit)
        let lastCount = try await session.answer("get_crop_bag")
        XCTAssertTrue(lastCount.contains("Pear [001] · 6 counted"), lastCount)
        XCTAssertTrue(lastCount.contains("Recount after finishing a recipe or gift"), lastCount)
        let remaining = try await session.reply("list_play_goals", marketID: "001")
        XCTAssertEqual(remaining.goal?.id, food.id)
        XCTAssertNil(remaining.matchingBag)
        XCTAssertFalse(remaining.text.contains(gift.title))
        XCTAssertTrue(remaining.text.contains("Recount after finishing a recipe or gift"), remaining.text)
        XCTAssertFalse(remaining.text.contains("unallocated"), remaining.text)
        XCTAssertTrue(finished.packRecipes([(food.id, 1)]).nextAction.contains("Recheck"))
        let restored = try JSONDecoder().decode(PlayGoals.self, from: JSONEncoder().encode(finished))
        XCTAssertTrue(restored.bagSale(using: shop).contains("Recheck before selling: Pear"))
        XCTAssertTrue(afterVisit.contains("keep 4 · 2 available"), afterVisit)
        let noEstimate = try await book.setMinutes(15, in: scope)
        let outside = noEstimate.bagSale(using: shop)
        XCTAssertTrue(outside.contains("excluded from this estimate: 1"), outside)
        XCTAssertTrue(outside.contains("keep 0 · 6 available"), outside)
        _ = try await book.change(.save, title: food.title, id: food.id, minutes: 20, in: scope)
        let extended = try await session.answer("plan_bag_sale", availableMinutes: 20)
        XCTAssertTrue(extended.contains("keep 4 · 2 available"), extended)
        let usual = try await session.answer("plan_bag_sale")
        XCTAssertTrue(usual.contains("keep 0 · 6 available"), usual)
        let quick = [food.id.uuidString: 8]
        let tonight = try await session.answer("plan_play_session", visitEstimates: quick)
        XCTAssertTrue(tonight.contains("1. " + food.title), tonight)
        XCTAssertTrue(tonight.contains("7 min left"), tonight)
        let withTart = try await session.answer("plan_bag_sale", visitEstimates: quick)
        XCTAssertTrue(withTart.contains("keep 4 · 2 available"), withTart)
        let skippedTart = try await session.answer("plan_bag_sale", skipGoalIDs: [food.id.uuidString], visitEstimates: quick)
        XCTAssertTrue(skippedTart.contains("keep 0 · 6 available"), skippedTart)
        for invalid in [[gift.id.uuidString: 1], [food.id.uuidString: 0], [food.id.uuidString: 1441]] {
            let result = try? await session.answer("plan_play_session", visitEstimates: invalid)
            XCTAssertNil(result)
        }
        let unchanged = try await session.answer("plan_bag_sale")
        XCTAssertEqual(unchanged, usual)
        let reopened = try await book.setCompleted(false, id: gift.id, in: scope)
        XCTAssertFalse(reopened.bagSale(using: shop).contains("Recheck before selling"))
        XCTAssertFalse(reopened.bagReport.contains("Recount"))
        _ = try await book.change(.finish, title: gift.title, id: gift.id, in: scope)
        let oldPhoto = try await book.recordCrop(itemID: "001", name: "Pear", quantity: 6, in: scope,
                                                 screenshotTakenAt: beforeGift)
        XCTAssertTrue(oldPhoto.bagSale(using: shop).contains("Recheck before selling: Pear"))
        XCTAssertTrue(oldPhoto.bagReport.contains("Recount"))
        let recounted = try await book.recordCrop(itemID: "001", name: "Pear", quantity: 5, in: scope)
        let updatedCount = try await session.answer("get_crop_bag")
        XCTAssertTrue(updatedCount.contains("Pear [001] · 5 counted"), updatedCount)
        XCTAssertFalse(updatedCount.contains("Recount"), updatedCount)
        XCTAssertFalse(recounted.bagSale(using: shop).contains("Recheck before selling"))
        XCTAssertTrue(recounted.bagSale(using: shop, availableMinutes: 20).contains("keep 4 · 1 available"))
        await session.close()
    }

    func testPackingFollowsTheFirstRecipeThatFitsAfterAnOrdinaryGoal() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "fixture", server: "one"))
        let book = PlayGoalJournal()
        let water = try await book.change(.save, title: "Water trees", priority: 5, minutes: 3, in: scope)
        let tart = SavedRecipe(try await guide().recipe("fruit-tart"))
        let food = try await book.change(.save, title: "Bake", minutes: 5, recipe: tart, in: scope)
        let plan = try await book.read(scope)
        let visit = plan.agenda(availableMinutes: 8)
        XCTAssertEqual(visit.selected.map(\.id), [water.id, food.id])
        XCTAssertEqual(visit.packingGoals.map(\.id), [food.id])
        let advice = LocalPlanetSession.firstMoves(plan: plan, agenda: visit, progress: nil)
        let packing = plan.packRecipes(visit.recipeOrders).nextAction
        XCTAssertFalse(advice[0].contains(packing))
        XCTAssertTrue(advice[1].contains(packing), advice[1])
        let short = plan.agenda(availableMinutes: 7)
        XCTAssertTrue(short.packingGoals.isEmpty)
        XCTAssertFalse(LocalPlanetSession.firstMoves(plan: plan, agenda: short, progress: nil).contains { $0.contains(packing) })
    }

    func testCataloguePreviewChecksOnlyTheOpenPlanetAndNeverCreatesAGoal() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "fixture", server: "one"))
        let book = PlayGoalJournal()
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: book, recipes: guide())
        let tools = try await session.catalogue()
        let plain = try await session.lookupRecipe(slug: "garden-bench")
        XCTAssertFalse(plain.contains("allocated"))
        let report = try await tools.perform("lookup_cooking_recipe", argumentsJSON: #"{"slug":"garden-bench","crafts":2}"#)
        XCTAssertTrue(report.contains("Preview only."), report)
        XCTAssertTrue(report.contains("Reeds: 0 of 4 allocated."), report)
        XCTAssertTrue(report.contains("material.2: 0 of 2 allocated."), report)
        let invalid = try? await session.lookupRecipe(slug: "garden-bench", crafts: 0)
        XCTAssertNil(invalid)
        let sale = try? await session.lookupRecipe(slug: "garden-bench", crafts: 1, priceSurplus: true)
        XCTAssertNil(sale)
        let unchanged = try await book.read(scope)
        XCTAssertTrue(unchanged.goals.isEmpty)
        await session.close()

        let personal = try await LocalPlanetSession.open(in: .personal, readings: [], goals: book, recipes: guide())
        let outside = try? await personal.lookupRecipe(slug: "garden-bench", crafts: 2)
        XCTAssertNil(outside)
        await personal.close()
    }

    func testCatalogueLinkedIconUpdatesAGatheringTargetWithoutASavedGoal() async throws {
        let guide = guide()
        let matches = try await guide.reader.searchEntries("Reeds")
        XCTAssertNotNil(matches.first?.iconURL)
        let item = try await guide.reader.backpackItem(XCTUnwrap(matches.first))
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "fixture", server: "one"))
        let journal = PlayGoalJournal()
        let time = Date(timeIntervalSince1970: 3600)
        let icon = BackpackSlot(sample: Data(repeating: 100, count: 240), quantity: 3, confident: true)
        let unlinked = try await journal.identifySlot(icon, name: "Yellow stems", grade: nil,
                                                     quantity: 3, replacing: nil, in: scope, takenAt: time)
        let label = try XCTUnwrap(unlinked.namedStacks.first)
        do {
            _ = try await journal.identifySlot(icon, name: "", grade: nil, catalogueItem: item, quantity: 2,
                                               replacing: label, in: scope, takenAt: time.addingTimeInterval(-60))
            XCTFail("An older picture replaced the current personal count")
        } catch PlayGoalJournal.InputError.supersededCount { }
        let afterOlderPicture = try await journal.read(scope)
        XCTAssertEqual(afterOlderPicture, unlinked)
        let linked = try await journal.identifySlot(icon, name: "", grade: nil, catalogueItem: item,
                                                   quantity: 3, replacing: label, in: scope, takenAt: time)
        XCTAssertTrue(linked.namedStacks.isEmpty)
        XCTAssertEqual(linked.recordedIngredients.first?.itemID, "material.2")
        XCTAssertEqual(linked.recordedIngredients.first?.observedAt, time)
        let newer = BackpackSlot(sample: icon.sample, quantity: 5, confident: true)
        _ = try await journal.applySlots([newer], takenAt: time.addingTimeInterval(60), in: scope)
        let updated = try await journal.read(scope)
        XCTAssertTrue(updated.goals.isEmpty)
        XCTAssertEqual(updated.recordedIngredients.first?.quantity, 5)
        let report = try await guide.gathering(targets: [item.id: 5], in: updated)
        XCTAssertTrue(report.contains("Reeds [material.2]"), report)
        XCTAssertTrue(report.contains("covered by saved count"), report)
    }

    func testConfirmedCropLinkSurvivesScreenshotRecountAndPlanTransfer() async throws {
        let role = PlanetReading.Role(uid: "fixture", server: "one")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let time = Date(timeIntervalSince1970: 3600)
        let icon = BackpackSlot(sample: Data(repeating: 100, count: 240), quantity: 3, confident: true)
        let grade = CropGrade(id: "crop.555", itemID: "555", name: "Garden pear")
        _ = try await journal.identifySlot(icon, name: "", grade: grade, quantity: 3,
                                           replacing: nil, in: scope, takenAt: time)
        let newer = BackpackSlot(sample: icon.sample, quantity: 5, confident: true)
        _ = try await journal.applySlots([newer], takenAt: time.addingTimeInterval(60), in: scope)
        let oldPlan = try await journal.exportPlan(in: scope)
        let restoredJournal = PlayGoalJournal()
        let restoredScope = PlayGoalScope(journalID: UUID(), role: role)
        let preview = try await restoredJournal.previewPlan(oldPlan, in: restoredScope)
        let restored = try await restoredJournal.restore(preview)
        XCTAssertEqual(restored.cropBag.first?.catalogueItemID, grade.id)
        XCTAssertTrue(restored.backpackReport.contains("catalogue crop.555"))

        // The fixture's grade list omits this item. Only the player's confirmed link can establish the count.
        let report = try await guide().gathering(targets: [grade.id: 5], in: restored)
        XCTAssertTrue(report.contains("Garden pear [crop.555]"), report)
        XCTAssertTrue(report.contains("5 counted"), report)
        XCTAssertTrue(report.contains("covered by saved count"), report)
    }

    func testLearnedScreenshotIngredientUpdatesTheSavedRecipeAndCanBeUndone() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "fixture", server: "one"))
        let journal = PlayGoalJournal()
        let recipe = SavedRecipe(try await guide().recipe("garden-bench"))
        let goal = try await journal.change(.save, title: recipe.defaultGoalTitle, recipe: recipe, in: scope)
        let plan = try await journal.read(scope)
        let material = try XCTUnwrap(plan.screenshotIngredients.first { $0.id == "material.2" })
        let old = Date(timeIntervalSince1970: 3600)
        let icon = BackpackSlot(sample: Data(repeating: 100, count: 240), quantity: 1, confident: true)
        let learned = try await journal.identifySlot(icon, name: "", grade: nil, ingredient: material,
                                                      quantity: 1, replacing: nil, in: scope, takenAt: old)
        XCTAssertEqual(learned.recordedIngredients.first?.itemID, material.id)
        XCTAssertTrue(learned.cropBag.isEmpty)
        let visible = BackpackSlot(sample: icon.sample, quantity: 3, confident: true)
        let result = try await journal.applySlots([visible], takenAt: old.addingTimeInterval(60), in: scope)
        let update = try XCTUnwrap(result)
        XCTAssertEqual(update.applied.first?.quantity, 3)
        let updated = try await journal.read(scope)
        XCTAssertEqual(updated.recordedIngredients.first?.quantity, 3)
        XCTAssertTrue(updated.cropBag.isEmpty)
        let packing = updated.packRecipes([(goal.id, 1)]).report
        XCTAssertTrue(packing.contains("\(material.name): 1 of 1 allocated."), packing)
        try await journal.undoScreenshot(update)
        let restored = try await journal.read(scope)
        XCTAssertEqual(restored.recordedIngredients, learned.recordedIngredients)
        let stack = try XCTUnwrap(restored.recordedIngredients.first)
        let cleared = try await journal.forgetBackpackIcon(stack, in: scope)
        let savedCount = try XCTUnwrap(cleared.recordedIngredients.first)
        XCTAssertNil(savedCount.iconSample)
        XCTAssertEqual(savedCount.quantity, stack.quantity)
        XCTAssertEqual(savedCount.observedAt, stack.observedAt)
        XCTAssertEqual(savedCount.origin, stack.origin)
        let unlearned = try await journal.applySlots([visible], takenAt: old.addingTimeInterval(120), in: scope)
        XCTAssertNil(unlearned)
    }

    func testSharedBagReassignsFlexibleFruitBeforePricingTheSurplus() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "fixture", server: "one"))
        let book = PlayGoalJournal()
        let tart = SavedRecipe(try await guide().recipe("fruit-tart"))
        let bench = SavedRecipe(try await guide().recipe("garden-bench"))
        let food = try await book.change(.save, title: tart.defaultGoalTitle, recipe: tart, in: scope)
        let seat = try await book.change(.save, title: bench.defaultGoalTitle, recipe: bench, in: scope)
        // The two fixture recipes use different labels for the same forage ID.
        _ = try await book.countIngredient(goalID: seat.id, itemID: "forage.77", quantity: 4, in: scope)
        _ = try await book.countIngredient(goalID: seat.id, itemID: "material.2", quantity: 2, in: scope)
        let short = try await book.recordCrop(itemID: "001", name: "Pear", quantity: 2, in: scope)
        XCTAssertTrue(tart.packing(in: short).covered)
        XCTAssertTrue(bench.packing(in: short, crafts: 2).covered)
        let orders = [(food.id, 1), (seat.id, 2)]
        let shared = short.packRecipes(orders)
        XCTAssertFalse(shared.covered)
        XCTAssertEqual(shared.smallerBatches.map(\.goalID), [seat.id])
        XCTAssertEqual(shared.smallerBatches.map(\.crafts), [1])
        XCTAssertTrue(short.packRecipes([(food.id, 1), (seat.id, 1)]).covered)
        XCTAssertEqual(short.packRecipes(Array(orders.reversed())).smallerBatches.map(\.goalID), [seat.id])
        XCTAssertTrue(short.packRecipes([(food.id, 2), (seat.id, 2)]).smallerBatches.isEmpty)
        XCTAssertTrue(shared.report.contains("2 × Garden Bench"))
        let draft = short.previewRecipe(bench, crafts: 2, replacing: seat.id, includeVisit: true, extraIDs: [food.id])
        XCTAssertTrue(draft.hasVisit)
        XCTAssertTrue(draft.choices.isEmpty)
        XCTAssertEqual(draft.included.map(\.id), [food.id])
        XCTAssertEqual(draft.packing.report, shared.report)
        XCTAssertEqual(draft.packing.smallerPreview, 1)
        XCTAssertTrue(short.previewRecipe(bench, crafts: 1, replacing: seat.id, includeVisit: true).packing.covered)
        XCTAssertFalse(shared.sale(in: short, using: nil).contains("available"))

        let preview = try await LocalPlanetSession.open(in: scope, readings: [], goals: book, recipes: guide())
        let alone = try await preview.lookupRecipe(slug: "garden-bench", crafts: 2)
        XCTAssertTrue(alone.contains("Recorded counts cover 2 × Garden Bench."), alone)
        let withTart = try await preview.lookupRecipe(slug: "garden-bench", crafts: 2, alsoMake: [(food.id.uuidString, 1)])
        XCTAssertTrue(withTart.contains(shared.report), withTart)
        XCTAssertTrue(withTart.contains("Preview Garden Bench: try 1 instead."), withTart)
        let afterPreview = try await book.read(scope)
        XCTAssertEqual(afterPreview, short)
        await preview.close()

        let ready = try await book.recordCrop(itemID: "001", name: "Pear", quantity: 5, in: scope)
        let packed = ready.packRecipes(orders)
        XCTAssertTrue(packed.covered, packed.report)
        XCTAssertTrue(packed.smallerBatches.isEmpty)
        XCTAssertEqual(packed.marketReserves, ["001": 4])
        let advice = LocalPlanetSession.firstMoves(plan: ready, agenda: ready.agenda(), progress: nil, rosterCard: nil)
        XCTAssertTrue(advice[0].contains("1 × Fruit Tart") && advice[0].contains("1 × Garden Bench"))
        XCTAssertEqual(ready.packRecipes(Array(orders.reversed())).marketReserves, packed.marketReserves)
        XCTAssertFalse(ready.packRecipes([(seat.id, 1), (seat.id, 1)]).covered)
        XCTAssertFalse(ready.packRecipes([(food.id, 1), (UUID(), 1)]).covered)
        XCTAssertFalse(ready.packRecipes([(food.id, 1), (seat.id, Int.max)]).covered)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: book)
        let tools = try await session.catalogue()
        let result = try await tools.perform("lookup_cooking_recipe", argumentsJSON: """
            {"saved_goal_id":"\(food.id)", "price_surplus":true,
             "also_make":[{"saved_goal_id":"\(seat.id)", "crafts":2}]}
            """)
        XCTAssertTrue(result.contains("Recorded counts cover these 2 recipes together."), result)
        XCTAssertTrue(result.contains("keep 4 · 1 available"), result)
        XCTAssertFalse(result.contains("Largest batch"))
        let chat = try await session.lookupRecipe(savedGoalID: food.id.uuidString, priceSurplus: true,
                                                  alsoMake: [(seat.id.uuidString, 2)])
        XCTAssertEqual(chat, result)
        let unchanged = try await book.read(scope)
        XCTAssertEqual(unchanged, ready)
        let material = try XCTUnwrap(ready.recordedIngredients.first { $0.itemID == "material.2" })
        let count = "[material.2] · 2 counted · \(material.observedAt.ISO8601Format())"
        let backpack = try await session.answer("get_crop_bag")
        XCTAssertTrue(backpack.contains(count), backpack)
        XCTAssertFalse(ready.bagReport.contains("material.2"))
        _ = try await book.change(.finish, title: seat.title, id: seat.id, in: scope)
        let finished = try await book.read(scope)
        XCTAssertEqual(finished.agenda().recipeOrders.map { $0.goalID }, [food.id])
        let afterCraft = try await session.answer("get_crop_bag")
        let materialLine = try XCTUnwrap(afterCraft.split(separator: "\n").first { $0.contains(count) })
        XCTAssertTrue(materialLine.contains("The remaining quantity is unknown."), afterCraft)
        await session.close()
    }

    func testSavedDishAllocatesSharedIngredientsAgainstOnePlanetBagOffline() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "fixture", server: "one"))
        let book = PlayGoalJournal(file: file)
        let recipe = SavedRecipe(try await guide().recipe("fruit-tart"))
        let goal = try await book.change(.save, title: "Cook tart", recipe: recipe, in: scope)
        _ = try await book.recordCrop(itemID: "001", name: "Pear", quantity: 2, in: scope)
        _ = try await book.recordCrop(itemID: "77", name: "Berry", quantity: 100, in: scope)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: book)
        let id = goal.id.uuidString
        let initial = try await session.lookupRecipe(savedGoalID: id)
        let next = try await session.answer("plan_play_session")
        XCTAssertTrue(next.contains("Check your bag for Pear"), next)
        XCTAssertTrue(next.contains("leave 2 unfilled"), next)
        XCTAssertTrue(initial.contains("Check the ingredients"))
        XCTAssertTrue(initial.contains("uncounted"))
        _ = try await session.changeBag(action: "record", itemID: "forage.77", quantity: 2, recipeGoalID: id)
        let loaded = try await PlayGoalJournal(file: file).read(scope)
        let saved = try XCTUnwrap(loaded.goals.first?.recipe)
        let ready = saved.packing(in: loaded)
        XCTAssertEqual(saved.largestCountedBatch(in: loaded), 1)
        let afterCounting = try await session.answer("plan_play_session")
        XCTAssertTrue(afterCounting.contains("Recorded counts cover 1 × Fruit Tart"), afterCounting)
        XCTAssertTrue(afterCounting.contains("Oldest count used:"), afterCounting)
        XCTAssertTrue(ready.covered, ready.report)
        XCTAssertEqual(ready.marketReserves, ["001": 2])
        XCTAssertTrue(ready.report.contains("Keep 2 × Berry [forage.77]"))
        // The unlinked market stack numbered 77 cannot be silently sold under a recipe reserve.
        XCTAssertTrue(ready.sale(in: loaded, using: nil).contains("Confirm the market grade"))
        _ = try await book.forgetCrop(itemID: "77", in: scope)
        let sale = try await session.lookupRecipe(savedGoalID: id, priceSurplus: true)
        XCTAssertTrue(sale.contains("No recorded surplus"), sale)
        let double = try await session.lookupRecipe(savedGoalID: id, crafts: 2)
        XCTAssertTrue(double.contains("Check the ingredients"))
        XCTAssertTrue(double.contains("Largest batch from the recorded counts: 1."))
        _ = try await session.changeBag(action: "record", itemID: "crop.001", quantity: 5, recipeGoalID: id)
        let overlapping = try await book.read(scope)
        // Seven fruit can fill one four-fruit tart. Each slot would allow more if counted separately.
        XCTAssertEqual(saved.largestCountedBatch(in: overlapping), 1)
        _ = try await session.changeBag(action: "record", itemID: "crop.001", quantity: 0, recipeGoalID: id)
        let zero = try await book.read(scope)
        XCTAssertEqual(saved.largestCountedBatch(in: zero), 0)
        XCTAssertEqual(zero.cropBag.first?.quantity, 0)
        _ = try await session.changeBag(action: "forget", itemID: "forage.77", recipeGoalID: id)
        let forgotten = try await book.read(scope)
        XCTAssertTrue(forgotten.ingredientBag.isEmpty)
        let other = try await book.read(.init(journalID: UUID(), role: scope.role!))
        XCTAssertTrue(other.cropBag.isEmpty && other.ingredientBag.isEmpty)
        await session.close()
    }

    private func guide() -> RecipeGuide {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureRecipes.self]
        return RecipeGuide(session: URLSession(configuration: config))
    }

    func testReturnToABookmarkedIdeaWithItsRecipeAndCurrentBag() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "fixture", server: "one"))
        let journal = PlayGoalJournal(file: file)
        let idea = try await journal.change(.save, title: "Reading corner", priority: 2, minutes: 7,
                                            note: "By the pond", bookmark: "Make the seat", in: scope)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, recipes: guide())
        _ = try await session.changeGoal(action: "save", title: idea.title, id: idea.id.uuidString, recipeSlug: "garden-bench")
        await session.close()

        let reopened = PlayGoalJournal(file: file)
        let plan = try await reopened.read(scope)
        XCTAssertEqual(plan.goals.count, 1)
        var saved = try XCTUnwrap(plan.latestOpenBookmark)
        XCTAssertEqual(saved.recipe?.title, "Garden Bench")
        XCTAssertEqual(plan.findGoals("pond seat bench").first?.savedPlanDetail, "Recipe · Garden Bench")
        saved.recipe = nil
        XCTAssertNil(saved.savedPlanDetail)
        XCTAssertEqual(saved, idea)
        let offline = try await LocalPlanetSession.open(in: scope, readings: [], goals: reopened)
        let hit = try await offline.reply("list_play_goals", goalQuery: "pond seat bench")
        XCTAssertEqual(hit.goal?.id, idea.id)
        XCTAssertTrue(hit.text.contains("For this goal alone: Check your bag for Reeds."), hit.text)
        let ingredient = try await offline.reply("list_play_goals", goalQuery: "pond reeds")
        XCTAssertEqual(ingredient.goal?.id, idea.id)
        XCTAssertTrue(ingredient.text.contains("Recipe options · Reeds [forage.77]"), ingredient.text)
        XCTAssertEqual(plan.findGoals("forage.77").map(\.id), [idea.id])
        XCTAssertTrue(plan.findGoals("forage.7").isEmpty)
        try await reopened.countIngredient(goalID: idea.id, itemID: "forage.77", quantity: 2, in: scope)
        try await reopened.countIngredient(goalID: idea.id, itemID: "material.2", quantity: 1, in: scope)
        let ready = try await offline.reply("list_play_goals", goalQuery: "seat")
        XCTAssertTrue(ready.text.contains("Recorded counts cover 1 × Garden Bench."), ready.text)
        let beforePause = try await reopened.read(scope)
        let tools = try await offline.catalogue()
        let result = try await tools.reply("change_play_goal", argumentsJSON:
            #"{"action":"pause","title":"Reading corner"}"#)
        XCTAssertTrue(result.text.contains("put away"), result.text)
        let paused = try await reopened.read(scope)
        XCTAssertTrue(paused.openPackingGoals.isEmpty)
        XCTAssertTrue(paused.agenda(reserveGoalIDs: [idea.id]).keptForLater.isEmpty)
        XCTAssertEqual(paused.ingredientBag, beforePause.ingredientBag)
        let recalled = try await offline.reply("list_play_goals", goalQuery: "pond reeds")
        XCTAssertEqual(recalled.goal?.id, idea.id)
        XCTAssertTrue(recalled.text.contains("Make the seat"))
        XCTAssertFalse(recalled.text.contains("For this goal alone"))
        let visit = try await offline.answer("plan_play_session")
        XCTAssertFalse(visit.contains("Reading corner"), visit)
        _ = try await offline.changeGoal(action: "reopen", title: idea.title)
        let back = try await reopened.read(scope)
        XCTAssertEqual(back, beforePause)
        XCTAssertTrue(back.packRecipes([(idea.id, 1)]).covered)
        let second = try await reopened.change(.save, title: "A seat for the beach", in: scope)
        let attached = try await reopened.change(.save, title: second.title, recipe: plan.latestOpenBookmark?.recipe, in: scope)
        XCTAssertEqual(attached.id, second.id)
        XCTAssertEqual(attached.recipe?.title, "Garden Bench")
        let both = try await reopened.read(scope)
        XCTAssertEqual(both.latestOpenBookmark, plan.latestOpenBookmark)
        XCTAssertFalse(both.packRecipes([(idea.id, 1), (second.id, 1)]).covered)
        let multiple = try await offline.reply("list_play_goals", goalQuery: "seat")
        XCTAssertNil(multiple.goal)
        XCTAssertFalse(multiple.text.contains("For this goal alone"))
        XCTAssertTrue(multiple.text.contains("One bag for 2 matching goals"), multiple.text)
        XCTAssertTrue(multiple.text.contains("unfilled"), multiple.text)
        let completed = try await reopened.setCompleted(true, id: idea.id, in: scope)
        let linked = try XCTUnwrap(multiple.matchingBag)
        XCTAssertTrue(both.matchesPackingTargets(linked.targets))
        XCTAssertFalse(completed.matchesPackingTargets(linked.targets))
        XCTAssertNil(completed.packingForMatches(completed.findGoals("seat")))
        let remaining = try await offline.reply("list_play_goals", goalQuery: "seat")
        XCTAssertNil(remaining.goal)
        XCTAssertTrue(remaining.text.contains("Only open match · “A seat for the beach”\nRecheck"), remaining.text)
        XCTAssertNil(completed.packingStep(for: idea.id))
        XCTAssertTrue(completed.packingStep(for: second.id)?.contains("Recheck") == true)
        let detached = try await reopened.save(saved, in: scope)
        XCTAssertNil(detached.packingStep(for: idea.id))
        XCTAssertEqual(detached.findGoals("reeds").map(\.id), [second.id])
        XCTAssertEqual(detached.ingredientBag, completed.ingredientBag)
        XCTAssertEqual(detached.latestOpenBookmark, idea)
        await offline.close()
    }

    func testCraftingMaterialsSurviveOfflineAndUseOnePlanetsRecordedCounts() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "fixture", server: "one"))
        let journal = PlayGoalJournal(file: file)
        let recipe = SavedRecipe(try await guide().recipe("garden-bench"))
        XCTAssertEqual(recipe.defaultGoalTitle, "Craft Garden Bench")
        XCTAssertEqual(recipe.ingredients, ["2 × Reeds", "1 × material.2"])
        let goal = try await journal.change(.save, title: recipe.defaultGoalTitle, recipe: recipe, in: scope)
        _ = try await journal.change(.save, title: "Seat by the pond", id: goal.id, in: scope)
        let savedAgain = try await journal.change(.save, title: recipe.defaultGoalTitle, recipe: recipe, in: scope)
        XCTAssertEqual(savedAgain.title, "Seat by the pond")
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: PlayGoalJournal(file: file))
        let id = goal.id.uuidString
        _ = try await session.changeBag(action: "record", itemID: "forage.77", quantity: 4, recipeGoalID: id)
        let short = try await session.lookupRecipe(savedGoalID: id, crafts: 2)
        XCTAssertTrue(short.contains("material.2: 0 of 2 allocated."), short)
        _ = try await session.changeBag(action: "record", itemID: "material.2", quantity: 2, recipeGoalID: id)
        let ready = try await session.lookupRecipe(savedGoalID: id, crafts: 2)
        XCTAssertTrue(ready.contains("Recorded counts cover 2 × Garden Bench."), ready)
        XCTAssertTrue(ready.contains("Largest batch from the recorded counts: 2."), ready)
        XCTAssertTrue(ready.contains("Keep 4 × Reeds [forage.77]"), ready)
        let next = try await session.answer("plan_play_session")
        XCTAssertTrue(next.contains("Seat by the pond"), next)
        XCTAssertTrue(next.contains("Recorded counts cover 1 × Garden Bench."), next)
        await session.close()
    }

    func testSearchAndReadCookingRequirementsOverLocalMCP() async throws {
        let session = try await LocalPlanetSession.open(for: .init(uid: "private-role", server: "private-region"),
                                                        readings: [], recipes: guide())
        let matches = try await session.lookupRecipe(query: "Orchard Soup")
        XCTAssertTrue(matches.contains("Orchard Soup (slug: orchard-soup)"))
        let recipe = try await session.lookupRecipe(slug: "orchard-soup")
        XCTAssertTrue(recipe.contains("Cooked in: Cooking Pot"))
        XCTAssertTrue(recipe.contains("Cook it at a Cooking Counter"), recipe)
        XCTAssertTrue(SavedRecipe.cookingPlace(copy: .player).contains("Cooking Counter"))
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
        let matches = try await catalogue.search("Soup")
        XCTAssertEqual(matches.map(\.title), ["Orchard Soup"])
    }
}
