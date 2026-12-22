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
                                       timeoutMilliseconds: Int? = nil,
                                       allowed: (@MainActor @Sendable () async -> Bool)? = nil) async throws -> HomeShopReading {
        guard !browser.isLoading, isShopPage(browser.url) else { throw Failure.wrongPage }
        let script = """
            if (permissionHandler && !await window.webkit.messageHandlers[permissionHandler].postMessage(null)) return "interrupted";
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
                if (permissionHandler && !await window.webkit.messageHandlers[permissionHandler].postMessage(null)) return "interrupted";
                if (location.origin !== expectedOrigin || location.pathname !== expectedPath) return "wrong_page";
                try {
                    const board = await fetch("https://sg-act-public-api.hoyoverse.com/event/hyg_wet_market/market/list?type=" + type + "&filter_item_id=0&game_biz=hyg_global&lang=en-us", options);
                    if (board.status === 401) return "sign_in";
                    if (!board.ok) continue;
                    const listing = await board.json();
                    if (listing?.retcode === -100) return "sign_in";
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
        let raw = try await ReadingScript.run(script, in: browser, arguments: [
            "expectedOrigin": "https://act.hoyoverse.com", "expectedPath": page.path,
            "includingBoard": includingBoard, "includingSeeds": includingSeeds,
            "timeoutMilliseconds": timeoutMilliseconds ?? 0
        ], allowed: allowed, timeout: timeoutMilliseconds.map { .milliseconds($0 + 3000) })
        guard !browser.isLoading, isShopPage(browser.url) else { throw Failure.wrongPage }
        guard let value = raw else { throw Failure.unavailable }
        switch value {
        case "wrong_page": throw Failure.wrongPage
        case "sign_in": throw Failure.signIn
        case "interrupted": throw CancellationError()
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

/// Lets a reading script check its operation's current consent before each provider request.
@MainActor public final class ReadingScript: NSObject, WKScriptMessageHandlerWithReply {
    private let allowed: @MainActor @Sendable () async -> Bool
    private var completion: CheckedContinuation<String?, Error>?
    private var watchdog: Task<Void, Never>?

    public enum Failure: Error { case timedOut }

    private init(allowed: @escaping @MainActor @Sendable () async -> Bool) {
        self.allowed = allowed
    }

    public static func run(_ script: String, in browser: WKWebView, arguments: [String: Any],
                           allowed: (@MainActor @Sendable () async -> Bool)?, timeout: Duration? = nil) async throws -> String? {
        var arguments = arguments
        try Task.checkCancellation()
        let permission: @MainActor @Sendable () async -> Bool = allowed ?? { true }
        guard await permission() else { throw CancellationError() }
        let bridge = ReadingScript(allowed: permission)
        let name = "readingPermission_" + UUID().uuidString.replacingOccurrences(of: "-", with: "_")
        let controller = browser.configuration.userContentController
        if allowed != nil {
            controller.addScriptMessageHandler(bridge, contentWorld: .defaultClient, name: name)
            arguments["permissionHandler"] = name
        } else { arguments["permissionHandler"] = NSNull() }
        defer { if allowed != nil { controller.removeScriptMessageHandler(forName: name, contentWorld: .defaultClient) } }
        // Navigation or process retirement can leave a WebKit async response outstanding. The native caller
        // owns its completion and the bridge refuses later requests once the operation has settled.
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                bridge.completion = continuation
                let deadline = timeout.map { ContinuousClock.now.advanced(by: $0) }
                if allowed != nil || deadline != nil {
                    bridge.watchdog = Task { @MainActor in
                        while !Task.isCancelled {
                            do { try await Task.sleep(for: .milliseconds(250)) }
                            catch { return }
                            guard bridge.completion != nil else { return }
                            if !(await permission()) {
                                bridge.settle(.failure(CancellationError()))
                                return
                            }
                            if let deadline, ContinuousClock.now >= deadline {
                                bridge.settle(.failure(Failure.timedOut))
                                return
                            }
                        }
                    }
                }
                browser.callAsyncJavaScript(script, arguments: arguments, in: nil, in: .defaultClient) { result in
                    switch result {
                    case .success(let value): bridge.settle(.success(value as? String))
                    case .failure(let error):
                        // WebKit can report a page/bridge error as the operation is revoked. Preserve the
                        // interruption so callers don't mistake it for a failed provider session.
                        Task { @MainActor in
                            bridge.settle(.failure(await permission() ? error : CancellationError()))
                        }
                    }
                }
            }
        } onCancel: {
            Task { @MainActor in bridge.settle(.failure(CancellationError())) }
        }
    }

    private func settle(_ result: Result<String?, Error>) {
        guard let completion else { return }
        self.completion = nil
        watchdog?.cancel()
        watchdog = nil
        completion.resume(with: result)
    }

    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                                      replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
        guard message.frameInfo.isMainFrame, completion != nil else {
            replyHandler(false, nil)
            return
        }
        Task { @MainActor in
            let permitted = await allowed()
            replyHandler(permitted && completion != nil, nil)
        }
    }
}
