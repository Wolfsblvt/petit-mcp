import Foundation
import PlanetCore
import PlanetTools
import WebKit
import XCTest

final class StarmigoShopTests: XCTestCase {
    @MainActor private func browser(reply: String, boardReply: String = "null", seedReply: String = "null",
                                    on page: URL = StarmigoShop.page) async throws -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let provider = """
            globalThis.fetch = async (target, options) => {
                if (options.method !== 'GET' || options.credentials !== 'include' || options.redirect !== 'error')
                    throw new Error('Unexpected request');
                if (target === 'https://sg-act-public-api.hoyoverse.com/event/hyg_wet_market/shop/home')
                    return {ok:true, status:200, json: async () => (\(reply))};
                if (target === 'https://sg-act-public-api.hoyoverse.com/event/hyg_wet_market/market/list?type=Crop&filter_item_id=0&game_biz=hyg_global&lang=en-us')
                    return {ok:true, status:200, json: async () => (\(boardReply))};
                if (target === 'https://sg-act-public-api.hoyoverse.com/event/hyg_wet_market/market/list?type=Seed&filter_item_id=0&game_biz=hyg_global&lang=en-us')
                    return {ok:true, status:200, json: async () => (\(seedReply))};
                throw new Error('Unexpected URL');
            };
            """
        config.userContentController.addUserScript(WKUserScript(source: provider, injectionTime: .atDocumentStart,
                                                                forMainFrameOnly: true, in: .defaultClient))
        let web = WKWebView(frame: .init(x: 0, y: 0, width: 390, height: 800), configuration: config)
        web.loadSimulatedRequest(URLRequest(url: page), responseHTML: "<main>Fixture shop</main>")
        for _ in 0..<200 {
            if web.url == page && !web.isLoading { return web }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw URLError(.timedOut)
    }

    @MainActor func testReviewedDisplaySavesAndReopensOverMCP() async throws {
        let web = try await browser(reply: """
          {retcode:0, data:{player:{avatar_url:'fixture-private-profile'},visit_code:'fixture-private-code',
            seeds:[{item_id:42,name:'Rice Seeds',seller:'fixture-private-merchant'}],
            seed_countdown:{refresh_end_time:'1797073200'},
            crops:[{item_id:41,name:'Wheat',price:17},{item_id:'42',name:'Plum',price:null}],
            crop_countdown:{refresh_end_time:'1797076800'}}}
          """)
        let reading = try await StarmigoShop.read(from: web)
        XCTAssertEqual(reading.bids.map(\.itemID), ["41", "42"])
        XCTAssertEqual(reading.bids.map(\.unitPrice), [17, nil])
        XCTAssertEqual(reading.endsAt?.timeIntervalSince1970, 1797076800)
        XCTAssertEqual(reading.shopShelves.first?.endsAt?.timeIntervalSince1970, 1797073200)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("home-shop.json")
        let display = HomeShopJournal(file: file)
        let sampleFile = try XCTUnwrap(Bundle.module.url(forResource: "sample-shop", withExtension: "json", subdirectory: "Fixtures"))
        let imported = try await display.importFile(sampleFile)
        XCTAssertNotNil(imported.board)
        let beforeSave = try await display.read()
        XCTAssertEqual(beforeSave, imported)
        let saved = try await display.save(reading)
        let stored = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(stored.contains("fixture-private"))
        XCTAssertFalse(stored.contains("Sample Garden"))
        let reopened = try await HomeShopJournal(file: file).read()
        XCTAssertEqual(saved, reopened)
        XCTAssertEqual(reading.bids, saved.bids)
        XCTAssertEqual(reading.observedAt, saved.observedAt)
        XCTAssertEqual(reading.endsAt, saved.endsAt)
        XCTAssertEqual(saved.priceHistory(itemID: "sample-wheat").map(\.price),
                       ["13 Dough per unit", "17 Dough per unit", "Not listed"])
        XCTAssertNil(reopened?.board)
        let plan = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), homeShop: reopened)
        let answer = try await plan.answer("get_home_crop_bids", cropUnits: 8)
        let shelves = try await plan.answer("get_shop_stock_changes")
        await plan.close()
        XCTAssertTrue(shelves.contains("No longer listed · Wheat Seeds [41]"), shelves)
        XCTAssertTrue(shelves.contains("No longer listed · Blue Cup [51]"), shelves)
        XCTAssertFalse(shelves.contains("Sample Garden"))
        XCTAssertTrue(answer.contains("136 Dough for 8"))
        XCTAssertTrue(answer.contains("No crop board from the same visit"))
        XCTAssertFalse(answer.contains("Sample Garden"))
    }

    @MainActor func testSignInMissingSectionAndEmptyShopAreDistinct() async throws {
        let signedOut = try await browser(reply: "{retcode:-100}")
        do { _ = try await StarmigoShop.read(from: signedOut); XCTFail("Expected sign-in") }
        catch StarmigoShop.Failure.signIn { }
        let partial = try await browser(reply: "{retcode:0,data:{goods:[]}}")
        do { _ = try await StarmigoShop.read(from: partial); XCTFail("Expected unavailable crop data") }
        catch StarmigoShop.Failure.unavailable { }
        let empty = try await browser(reply: "{retcode:0,data:{crops:[]}}")
        let reading = try await StarmigoShop.read(from: empty)
        XCTAssertTrue(reading.bids.isEmpty)
        XCTAssertNil(reading.endsAt)
        let outside = try await browser(reply: "{retcode:0,data:{crops:[]}}", on: URL(string: "https://example.test/shop")!)
        do { _ = try await StarmigoShop.read(from: outside); XCTFail("Expected official event page") }
        catch StarmigoShop.Failure.wrongPage { }
    }

    @MainActor func testSeedBoardOptInReopensInPersonalChatAndExpiresIndependently() async throws {
        let home = "{retcode:0,data:{crops:[],seeds:[{item_id:17,name:'Rice Seeds'}]}}"
        let web = try await browser(reply: home, seedReply: """
          {retcode:0,data:{cur_refresh_end_time:'4102444200',entries:[
            {stale_period:false,visit_code:'Orchard',player:{name:'private-name'},item:{item_id:42,name:'Plum Seeds',price:98765}},
            {stale_period:true,visit_code:'Old',item:{item_id:42}},
            {visit_code:'Uncertain',item:{item_id:42}},
            {stale_period:false,visit_code:'  ',item:{item_id:42}}
          ]}}
          """)
        let plain = try await StarmigoShop.read(from: web)
        XCTAssertNil(plain.seedBoard)
        let display = try await StarmigoShop.read(from: web, includingSeeds: true)
        XCTAssertNil(display.board)
        XCTAssertEqual(display.seedBoard?.rowsSeen, 4)
        XCTAssertEqual(display.seedBoard?.offers.map(\.code), ["Orchard"])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("shop.json")
        let journal = HomeShopJournal(file: file)
        try await journal.save(display)
        let contents = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(contents.contains("private-name"))
        XCTAssertFalse(contents.contains("unitPrice"))
        let reopened = try await journal.read()
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), homeShop: reopened)
        let catalogue = try await session.catalogue()
        let reply = try await catalogue.reply("find_seed_listings", argumentsJSON: #"{"query":"plum"}"#)
        let result = reply.text
        let card = try XCTUnwrap(reply.cards.first)
        let board = try XCTUnwrap(card.sections.last)
        let ends = try XCTUnwrap(reopened?.seedBoard?.endsAt)
        XCTAssertEqual(card.kind, .shopping)
        XCTAssertEqual(board.rows.first?.deadline, ends)
        XCTAssertTrue(board.rows.contains { $0.title.contains("Plum Seeds") })
        XCTAssertTrue(card.plainText(at: ends).contains("Deadline passed"))
        XCTAssertFalse(card.plainText(at: ends).contains("Orchard"))
        XCTAssertTrue(result.contains("Plum Seeds [42] · listed code Orchard"), result)
        XCTAssertTrue(result.contains("No match on this shelf."), result)
        XCTAssertFalse(result.contains("Rice Seeds"))
        let all = try await session.answer("find_seed_listings")
        XCTAssertTrue(all.contains("Rice Seeds [17]"), all)
        await session.close()
        let expired = display.seedReport(query: "42", at: Date(timeIntervalSince1970: 4102444200))
        XCTAssertTrue(expired.contains("Plum Seeds"))
        XCTAssertFalse(expired.contains("Orchard"))
        try await journal.save(plain)
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("Orchard"))
    }

    @MainActor func testLiveBoardCanBeSavedWithHomeAndUsedByPersonalMCP() async throws {
        let home = "{retcode:0,data:{crops:[{item_id:41,name:'Wheat',price:17}],crop_countdown:{refresh_end_time:4102444800}}}"
        let web = try await browser(reply: home, boardReply: """
          {retcode:0, data:{cur_refresh_end_time:'4102444200',entries:[
            {stale_period:false,visit_code:'Garden',player:{name:'unrequested-profile'},item:{item_id:41,price:21}},
            {stale_period:false,visit_code:'Brook',item:{item_id:41,price:18}},
            {stale_period:false,visit_code:'Hill',item:{item_id:42,price:12,name:'Potato'}},
            {stale_period:false,visit_code:'Grove',item:{item_id:41,price:80}},
            {stale_period:false,visit_code:'Grove',item:{item_id:41,price:88}},
            {stale_period:false,visit_code:'Pond',item:{item_id:41}},
            {stale_period:true,visit_code:'stale-buyer',item:{item_id:41,price:100}},
            {stale_period:false,visit_code:'',item:{item_id:41,price:200}}
          ]}}
          """)
        let shop = try await StarmigoShop.read(from: web, includingBoard: true)
        let board = try XCTUnwrap(shop.board)
        XCTAssertEqual(board.rowsSeen, 8)
        XCTAssertEqual(board.offers.map(\.code), ["Garden", "Brook", "Hill", "Grove", "Grove", "Pond"])
        XCTAssertEqual(board.offers.map(\.unitPrice), [21, 18, 12, 80, 88, nil])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("saved.json")
        try await HomeShopJournal(file: file).save(shop)
        let contents = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(contents.contains("unrequested-profile"))
        XCTAssertFalse(contents.contains("stale-buyer"))
        let reopened = try await HomeShopJournal(file: file).read()
        XCTAssertEqual(reopened?.board?.offers, board.offers)
        XCTAssertEqual(reopened?.comparisonEnd, Date(timeIntervalSince1970: 4102444200))
        XCTAssertEqual(reopened?.boardOnlyCrops.first?.label, "Potato")
        let plan = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), homeShop: reopened)
        let answer = try await plan.answer("get_home_crop_bids", cropUnits: 8)
        await plan.close()
        for expected in ["Garden", "168 Dough for 8", "32 more than home"] { XCTAssertTrue(answer.contains(expected), expected) }
        let empty = try await browser(reply: home, boardReply: "{retcode:0,data:{entries:[]}}")
        let emptyBoard = try await StarmigoShop.read(from: empty, includingBoard: true)
        XCTAssertEqual(emptyBoard.board?.rowsSeen, 0)
        XCTAssertNil(emptyBoard.unavailableBoards)
    }

    @MainActor func testPartialMarketReadKeepsHomeBidsAndNeverReusesOldBuyerCodes() async throws {
        let home = "{retcode:0,data:{crops:[{item_id:41,name:'Wheat',price:17}],crop_countdown:{refresh_end_time:4102444800}}}"
        let web = try await browser(reply: home, boardReply: "{retcode:0,data:{}}", seedReply: """
          {retcode:0,data:{cur_refresh_end_time:4102444200,entries:[
            {stale_period:false,visit_code:'Orchard',item:{item_id:42,name:'Plum Seeds'}}
          ]}}
          """)
        let homeOnly = try await StarmigoShop.read(from: web)
        XCTAssertNil(homeOnly.board)
        XCTAssertNil(homeOnly.unavailableBoards)
        let partial = try await StarmigoShop.read(from: web, includingBoard: true, includingSeeds: true)
        XCTAssertEqual(partial.bids.map(\.unitPrice), [17])
        XCTAssertNil(partial.board)
        XCTAssertEqual(partial.seedBoard?.offers.map(\.code), ["Orchard"])
        XCTAssertEqual(partial.unavailableBoards, [.crops])

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("shop.json")
        let journal = HomeShopJournal(file: file)
        let original = try XCTUnwrap(Bundle.module.url(forResource: "sample-shop", withExtension: "json", subdirectory: "Fixtures"))
        _ = try await journal.importFile(original)
        _ = try await journal.save(partial)
        let saved = try await HomeShopJournal(file: file).read()
        XCTAssertEqual(saved?.unavailableBoards, [.crops])
        let plan = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), homeShop: saved)
        let bids = try await plan.answer("get_home_crop_bids", cropUnits: 8)
        let coverage = try await plan.answer("get_reading_coverage")
        await plan.close()
        XCTAssertTrue(bids.contains("136 Dough for 8"), bids)
        XCTAssertFalse(bids.contains("Sample Garden"), bids)
        XCTAssertTrue(coverage.contains("Crop board was unavailable during this read."), coverage)
    }

    @MainActor func testDatedSectionsKeepTheirOwnObservationTimesWithinOneVisit() async throws {
        let home = "{retcode:0,data:{crops:[],seeds:[],goods:[]}}"
        let board = "{retcode:0,data:{entries:[]}}"
        let web = try await browser(reply: home, boardReply: board, seedReply: board)
        _ = try await web.callAsyncJavaScript("""
            let millis = 1800000000000;
            Date.now = () => { const time = millis; millis += 1500; return time; };
            return true;
            """, arguments: [:], in: nil, contentWorld: .defaultClient)

        let display = try await StarmigoShop.read(from: web, includingBoard: true, includingSeeds: true)
        XCTAssertEqual(display.observedAt, Date(timeIntervalSince1970: 1800000000))
        XCTAssertEqual(display.board?.observedAt, Date(timeIntervalSince1970: 1800000001.5))
        XCTAssertEqual(display.seedBoard?.observedAt, Date(timeIntervalSince1970: 1800000003))
        XCTAssertEqual(display.shopShelves.map(\.observedAt), [display.observedAt, display.observedAt])
    }
}
