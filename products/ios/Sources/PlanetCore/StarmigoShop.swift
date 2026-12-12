import Foundation
import WebKit

/// Read a home crop display within the official event's current web session.
/// Only prices, crop labels, item IDs and the price-period deadline cross into the app.
public enum StarmigoShop {
    public static let page = URL(string: "https://act.hoyoverse.com/planet/event/e20261204market-r3pqf8/index.html?game_biz=hyg_global&lang=en-us")!

    public enum Failure: Error { case wrongPage, signIn, unavailable }

    public static func isShopPage(_ url: URL?) -> Bool {
        guard let url else { return false }
        return url.scheme == "https" && url.host == page.host && url.path == page.path &&
            url.user == nil && url.password == nil && (url.port == nil || url.port == 443)
    }

    @MainActor public static func read(from browser: WKWebView) async throws -> HomeShopReading {
        guard !browser.isLoading, isShopPage(browser.url) else { throw Failure.wrongPage }
        let script = """
            if (location.origin !== expectedOrigin || location.pathname !== expectedPath) return "wrong_page";
            const response = await fetch("https://sg-act-public-api.hoyoverse.com/event/hyg_wet_market/shop/home", {
                method: "GET", credentials: "include", cache: "no-store", redirect: "error", referrerPolicy: "origin"
            });
            if (response.status === 401) return "sign_in";
            if (!response.ok) return "unavailable";
            const envelope = await response.json();
            if (envelope.retcode === -100) return "sign_in";
            if (envelope.retcode !== 0 || !Array.isArray(envelope.data?.crops)) return "unavailable";
            const bids = envelope.data.crops.map(row => ({
                itemID: typeof row?.item_id === "string" || Number.isSafeInteger(row?.item_id) ? String(row.item_id) : null,
                name: typeof row?.name === "string" ? row.name : null,
                unitPrice: Number.isSafeInteger(row?.price) && row.price >= 0 ? row.price : null
            }));
            const raw = envelope.data.crop_countdown?.refresh_end_time;
            const deadline = typeof raw === "string" && /^[0-9]+$/.test(raw) ? Number(raw) : raw;
            return JSON.stringify({ bids, deadline: Number.isSafeInteger(deadline) && deadline > 0 ? deadline : null });
            """
        let raw = try await browser.callAsyncJavaScript(script, arguments: [
            "expectedOrigin": "https://act.hoyoverse.com", "expectedPath": page.path
        ], in: nil, contentWorld: .defaultClient)
        guard !browser.isLoading, isShopPage(browser.url) else { throw Failure.wrongPage }
        guard let value = raw as? String else { throw Failure.unavailable }
        switch value {
        case "wrong_page": throw Failure.wrongPage
        case "sign_in": throw Failure.signIn
        case "unavailable": throw Failure.unavailable
        default:
            struct Display: Decodable { let bids: [HomeShopReading.Bid]; let deadline: Int? }
            let display = try JSONDecoder().decode(Display.self, from: Data(value.utf8))
            return HomeShopReading(observedAt: Date(), endsAt: display.deadline.map { Date(timeIntervalSince1970: Double($0)) },
                                   bids: display.bids)
        }
    }
}
