import Foundation
import PlanetCore
import PlanetTools
import WebKit
import XCTest

final class StarmigoShopTests: XCTestCase {
    @MainActor private func browser(reply: String, on page: URL = StarmigoShop.page) async throws -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let provider = """
            globalThis.fetch = async (target, options) => {
                if (target !== 'https://sg-act-public-api.hoyoverse.com/event/hyg_wet_market/shop/home' ||
                    options.method !== 'GET' || options.credentials !== 'include' || options.redirect !== 'error')
                    throw new Error('Unexpected request');
                return {ok:true, status:200, json: async () => (\(reply))};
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
            crops:[{item_id:41,name:'Wheat',price:17},{item_id:'42',name:'Pear',price:null}],
            crop_countdown:{refresh_end_time:'1797076800'}}}
          """)
        let reading = try await StarmigoShop.read(from: web)
        XCTAssertEqual(reading.bids.map(\.itemID), ["41", "42"])
        XCTAssertEqual(reading.bids.map(\.unitPrice), [17, nil])
        XCTAssertEqual(reading.endsAt?.timeIntervalSince1970, 1797076800)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("home-shop.json")
        let display = HomeShopJournal(file: file)
        let sampleFile = try XCTUnwrap(Bundle.module.url(forResource: "sample-shop", withExtension: "json", subdirectory: "Fixtures"))
        let imported = try await display.importFile(sampleFile)
        XCTAssertNotNil(imported.board)
        let beforeSave = try await display.read()
        XCTAssertEqual(beforeSave, imported)
        try await display.save(reading)
        let stored = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(stored.contains("fixture-private"))
        let reopened = try await HomeShopJournal(file: file).read()
        XCTAssertEqual(reading, reopened)
        XCTAssertNil(reopened?.board)
        let plan = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), homeShop: reopened)
        let answer = try await plan.answer("get_home_crop_bids", cropUnits: 8)
        await plan.close()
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
}
