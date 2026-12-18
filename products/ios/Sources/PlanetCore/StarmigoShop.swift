import Foundation
import WebKit

/// Read a home crop display within the official event's current web session.
/// A player can include each board's listed codes independently during the visit.
public enum StarmigoShop {
    public static let page = URL(string: "https://act.hoyoverse.com/planet/event/e20261204market-r3pqf8/index.html?game_biz=hyg_global&lang=en-us")!

    public enum Failure: Error { case wrongPage, signIn, unavailable }

    public static func isShopPage(_ url: URL?) -> Bool {
        guard let url else { return false }
        return url.scheme == "https" && url.host == page.host && url.path == page.path &&
            url.user == nil && url.password == nil && (url.port == nil || url.port == 443)
    }

    @MainActor public static func read(from browser: WKWebView, includingBoard: Bool = false,
                                       includingSeeds: Bool = false,
                                       timeoutMilliseconds: Int? = nil) async throws -> HomeShopReading {
        guard !browser.isLoading, isShopPage(browser.url) else { throw Failure.wrongPage }
        let script = """
            if (location.origin !== expectedOrigin || location.pathname !== expectedPath) return "wrong_page";
            const controller = new AbortController();
            if (timeoutMilliseconds > 0) setTimeout(() => controller.abort(), timeoutMilliseconds);
            const options = {
                method: "GET", credentials: "include", cache: "no-store", redirect: "error", referrerPolicy: "origin",
                signal: controller.signal
            };
            const response = await fetch("https://sg-act-public-api.hoyoverse.com/event/hyg_wet_market/shop/home", options);
            if (response.status === 401) return "sign_in";
            if (!response.ok) return "unavailable";
            const envelope = await response.json();
            if (envelope.retcode === -100) return "sign_in";
            if (envelope.retcode !== 0 || !Array.isArray(envelope.data?.crops)) return "unavailable";
            const itemID = id => typeof id === "string" || Number.isSafeInteger(id) ? String(id) : null;
            const price = value => Number.isSafeInteger(value) && value >= 0 ? value : null;
            const bids = envelope.data.crops.map(row => ({
                itemID: itemID(row?.item_id),
                name: typeof row?.name === "string" ? row.name : null,
                unitPrice: price(row?.price)
            }));
            const deadline = raw => {
                const seconds = typeof raw === "string" && /^[0-9]+$/.test(raw) ? Number(raw) : raw;
                return Number.isSafeInteger(seconds) && seconds > 0 && seconds <= 253402300799 ? seconds : null;
            };
            const shelf = rows => Array.isArray(rows) ? rows.map(row => ({
                id: itemID(row?.item_id), name: typeof row?.name === "string" ? row.name : null
            })) : null;
            const display = {
                observedAt: Date.now(), bids, deadline: deadline(envelope.data.crop_countdown?.refresh_end_time),
                seedEnd: deadline(envelope.data.seed_countdown?.refresh_end_time),
                goodsEnd: deadline(envelope.data.goods_countdown?.refresh_end_time),
                seeds: shelf(envelope.data.seeds), goods: shelf(envelope.data.goods)
            };
            for (const type of ["Crop", "Seed"]) {
                const seed = type === "Seed";
                if (!(seed ? includingSeeds : includingBoard)) continue;
                if (location.origin !== expectedOrigin || location.pathname !== expectedPath) return "wrong_page";
                try {
                    const board = await fetch("https://sg-act-public-api.hoyoverse.com/event/hyg_wet_market/market/list?type=" + type + "&filter_item_id=0&game_biz=hyg_global&lang=en-us", options);
                    if (!board.ok) continue;
                    const listing = await board.json();
                    if (listing?.retcode !== 0 || !Array.isArray(listing.data?.entries)) continue;
                    const offers = [];
                    for (const row of listing.data.entries) {
                        const id = itemID(row?.item?.item_id)?.trim();
                        const code = typeof row?.visit_code === "string" ? row.visit_code.trim() : "";
                        if (row?.stale_period === false && id && code) {
                            offers.push({itemID: id, code, unitPrice: seed ? undefined : price(row.item.price),
                                         name: typeof row.item.name === "string" ? row.item.name.trim() : null});
                        }
                    }
                    display[seed ? "seedBoard" : "board"] = {
                        observedAt: Date.now(), rowsSeen: listing.data.entries.length, offers,
                        deadline: deadline(listing.data.cur_refresh_end_time)
                    };
                } catch { /* Let Swift identify missing requested boards without losing the home display. */ }
            }
            return JSON.stringify(display);
            """
        let raw = try await browser.callAsyncJavaScript(script, arguments: [
            "expectedOrigin": "https://act.hoyoverse.com", "expectedPath": page.path,
            "includingBoard": includingBoard, "includingSeeds": includingSeeds,
            "timeoutMilliseconds": timeoutMilliseconds ?? 0
        ], in: nil, contentWorld: .defaultClient)
        guard !browser.isLoading, isShopPage(browser.url) else { throw Failure.wrongPage }
        guard let value = raw as? String else { throw Failure.unavailable }
        switch value {
        case "wrong_page": throw Failure.wrongPage
        case "sign_in": throw Failure.signIn
        case "unavailable": throw Failure.unavailable
        default:
            struct Display: Decodable {
                struct Board<Row: Decodable>: Decodable {
                    let observedAt: Date
                    let rowsSeen: Int
                    let offers: [Row]
                    let deadline: Int?
                }
                let observedAt: Date
                let bids: [HomeShopReading.Bid]
                let seeds: [ShopShelf.Item]?
                let goods: [ShopShelf.Item]?
                let deadline: Int?
                let seedEnd, goodsEnd: Int?
                let board: Board<CropBoard.Offer>?
                let seedBoard: Board<SeedBoard.Listing>?
            }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .millisecondsSince1970
            let display = try decoder.decode(Display.self, from: Data(value.utf8))
            var reading = HomeShopReading(observedAt: display.observedAt, endsAt: display.deadline.map { Date(timeIntervalSince1970: Double($0)) },
                                          bids: display.bids, board: display.board.map { board in
                CropBoard(observedAt: board.observedAt, rowsSeen: board.rowsSeen, offers: board.offers,
                          endsAt: board.deadline.map { Date(timeIntervalSince1970: Double($0)) })
            })
            if let seeds = display.seedBoard {
                reading.seedBoard = SeedBoard(observedAt: seeds.observedAt, rowsSeen: seeds.rowsSeen, offers: seeds.offers,
                                              endsAt: seeds.deadline.map { Date(timeIntervalSince1970: Double($0)) })
            }
            var unavailable: [HomeShopReading.BoardKind] = []
            if includingBoard, reading.board == nil { unavailable.append(.crops) }
            if includingSeeds, reading.seedBoard == nil { unavailable.append(.seeds) }
            reading.unavailableBoards = unavailable.isEmpty ? nil : unavailable
            reading.shelves = try ShopShelf.merged(ShopShelf.readings(at: display.observedAt, seeds: display.seeds, goods: display.goods,
                seedEnd: display.seedEnd.map { Date(timeIntervalSince1970: Double($0)) },
                goodsEnd: display.goodsEnd.map { Date(timeIntervalSince1970: Double($0)) }))
            return reading
        }
    }
}
