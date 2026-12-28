import PlanetCore
import os
import SwiftUI
import WebKit

/// Keep sign-in and provider navigation inside WebKit. The journal only receives a reviewed display.
@MainActor private final class ShopBrowser: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    let view: WKWebView
    @Published var host = StarmigoShop.page.host ?? ""
    @Published var notice: String?
    private(set) var navigationFailure: StarmigoShop.Failure?
    private let interactive: Bool
    private(set) var retired = false

    convenience init(interactive: Bool = true) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        if !interactive, #available(iOS 17, *) {
            configuration.preferences.inactiveSchedulingPolicy = .throttle
        }
        self.init(interactive: interactive, configuration: configuration)
        openShop()
    }

    fileprivate init(interactive: Bool, configuration: WKWebViewConfiguration) {
        self.interactive = interactive
        view = WKWebView(frame: interactive ? .zero : CGRect(x: 0, y: 0, width: 390, height: 844), configuration: configuration)
        super.init()
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = true
    }

    func openShop() {
        guard !retired, !ForegroundMarket.shared.clearingSession else { return }
        notice = nil
        navigationFailure = nil
        #if targetEnvironment(simulator)
        // The buyer-review fixture never needs a live shop or its asynchronous layout changes.
        if ProcessInfo.processInfo.arguments.contains("-ReviewSampleBoard") {
            host = "Sample shop"
            return
        }
        #endif
        view.load(URLRequest(url: StarmigoShop.page))
    }

    private func providerPage(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", let host = url.host?.lowercased(),
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return false }
        return ["hoyoverse.com", "hoyolab.com", "mihoyo.com"].contains { host == $0 || host.hasSuffix("." + $0) }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if !interactive, action.targetFrame?.isMainFrame != false, !StarmigoShop.isShopPage(action.request.url) {
            navigationFailure = .wrongPage
            decisionHandler(.cancel)
            return
        }
        if action.targetFrame?.isMainFrame == false || providerPage(action.request.url) {
            decisionHandler(.allow)
        } else {
            notice = String(localized: "This link leaves HoYoverse. Choose a sign-in method on the provider page.")
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if interactive, action.targetFrame == nil, providerPage(action.request.url) { webView.load(action.request) }
        return nil
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        host = webView.url?.host ?? ""
        notice = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        recordLoadFailure(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        recordLoadFailure(error)
    }

    private func recordLoadFailure(_ error: Error) {
        guard (error as NSError).code != NSURLErrorCancelled else { return }
        navigationFailure = .unavailable
        notice = String(localized: "Couldn’t open Starmigo. Check the connection and reopen the shop.")
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        navigationFailure = .unavailable
        notice = String(localized: "The shop page closed. Reopen it to check prices.")
    }

    func retire() {
        retired = true
        view.stopLoading()
        view.navigationDelegate = nil
        view.uiDelegate = nil
        view.loadHTMLString("", baseURL: nil)
    }
}

/// A foreground check reuses the saved game's web session and never operates the sign-in page.
@MainActor final class ForegroundMarket: ObservableObject {
    static let shared = ForegroundMarket()
    nonisolated static let foregroundChoiceKey = "foregroundMarketChoice"
    @Published private(set) var checking = false
    @Published private(set) var saved: HomeShopReading?
    @Published private(set) var message: String?
    @Published private(set) var reviewEligibilityRevision = UUID()
    @Published private var reviews: Set<UUID> = []
    var reviewing: Bool { !reviews.isEmpty }
    private let interval: TimeInterval = 15 * 60
    private var nextRequest: Date = .distantPast
    private var lastGrant: String?
    private var checkingGrant: String?
    private var waiting: [CheckedContinuation<String, Never>] = []
    private var reviewRevision = UUID()
    private var automaticBrowser: ShopBrowser?
    private var activePermission: OSAllocatedUnfairLock<Bool>?
    private var reviewBrowsers: [UUID: ShopBrowser] = [:]
    private(set) var clearingSession = false
    #if targetEnvironment(simulator)
    private var qualificationFactory: (() -> ShopBrowser)?
    #endif

    fileprivate func beginReview(_ id: UUID, browser: ShopBrowser) {
        if clearingSession { browser.retire(); return }
        if reviews.insert(id).inserted {
            reviewRevision = UUID()
            activePermission?.withLock { $0 = false }
            retireBrowser()
        }
        reviewBrowsers[id] = browser
    }
    func finishReview(_ id: UUID) {
        reviews.remove(id)
        reviewBrowsers.removeValue(forKey: id)?.retire()
    }

    func beginClearingSession() {
        clearingSession = true
        if UserDefaults.standard.string(forKey: HomeShopJournal.deviceRefreshGrantKey) != nil,
           UserDefaults.standard.object(forKey: Self.foregroundChoiceKey) == nil {
            UserDefaults.standard.set(true, forKey: Self.foregroundChoiceKey)
        }
        retireLiveChecks(for: UserDefaults.standard.string(forKey: HomeShopJournal.deviceRefreshGrantKey))
        reviewRevision = UUID()
        retireBrowser()
        for browser in reviewBrowsers.values { browser.retire() }
    }

    func finishClearingSession() { clearingSession = false }

    /// A newly reviewed connection supplies the normal during-use grant. An old missing grant may be an opt-out.
    func enableAfterReview(hadSavedDisplay: Bool) {
        guard !clearingSession else { return }
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-ReviewSampleBoard"),
           ProcessInfo.processInfo.environment["JOURNAL_TEST_AUTOMATIC_SHOP_ID"] == nil { return }
        #endif
        let defaults = UserDefaults.standard
        let hasGrant = defaults.string(forKey: HomeShopJournal.deviceRefreshGrantKey) != nil
        let choice = defaults.object(forKey: Self.foregroundChoiceKey) as? Bool
        guard choice == true || (choice == nil && (hasGrant || !hadSavedDisplay)) else { return }
        defaults.set(true, forKey: Self.foregroundChoiceKey)
        if !hasGrant { defaults.set(UUID().uuidString, forKey: HomeShopJournal.deviceRefreshGrantKey) }
    }

    func retireLiveChecks(for grant: String?) {
        let current = UserDefaults.standard.string(forKey: HomeShopJournal.deviceRefreshGrantKey)
        // A newly enabled grant belongs to a later action. A disabled grant can still leave an open screen eligible.
        guard current == nil || current == grant else { return }
        reviewEligibilityRevision = UUID()
        UserDefaults.standard.removeObject(forKey: HomeShopJournal.deviceRefreshGrantKey)
        activePermission?.withLock { $0 = false }
        retireBrowser()
    }

    private func retireBrowser() {
        automaticBrowser?.retire()
        automaticBrowser = nil
    }

    static func refreshAction(sample: Bool) -> (@Sendable () async -> String)? {
        guard !sample else { return nil }
        return { await ForegroundMarket.shared.refreshNow() }
    }

    /// A chat request uses the same live session, selected boards and commit boundary as Market.
    func refreshNow() async -> String {
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-ReviewSampleBoard"),
           ProcessInfo.processInfo.environment["JOURNAL_TEST_AUTOMATIC_SHOP"] == nil, qualificationFactory == nil {
            return String(localized: "Live checks are unavailable for the sample display.")
        }
        #endif
        guard !reviewing, !clearingSession else { return String(localized: "Starmigo is being reviewed or disconnected. Try again shortly.") }
        guard let grant = UserDefaults.standard.string(forKey: HomeShopJournal.deviceRefreshGrantKey) else {
            return String(localized: "Live price checks are off. Open Market, review Starmigo and enable live price checks. The saved display remains available.")
        }
        if checking {
            guard checkingGrant == grant else { return String(localized: "The price-check permission changed. Try again after the current check finishes.") }
            return await withCheckedContinuation { waiting.append($0) }
        }
        do {
            guard let previous = try await HomeShopJournal.appDisplay.read() else {
                return String(localized: "No saved Starmigo display. Open Market to review one first.")
            }
            try Task.checkCancellation()
            guard !reviewing else { return String(localized: "Starmigo is open for review. Finish or close it before checking prices.") }
            guard UserDefaults.standard.string(forKey: HomeShopJournal.deviceRefreshGrantKey) == grant else {
                return String(localized: "Live price-check permission changed. Open Market to check it.")
            }
            if checking {
                guard checkingGrant == grant else { return String(localized: "The price-check permission changed. Try again after the current check finishes.") }
                return await withCheckedContinuation { waiting.append($0) }
            }
            return await performCheck(previous, grant: grant)
        } catch {
            return String(localized: "Couldn’t open the saved display. Open Market to check it.")
        }
    }

    func keepCurrent(grant: String) async {
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-ReviewSampleBoard"),
           ProcessInfo.processInfo.environment["JOURNAL_TEST_AUTOMATIC_SHOP"] == nil { return }
        #endif
        while !Task.isCancelled, !reviewing,
              UserDefaults.standard.string(forKey: HomeShopJournal.deviceRefreshGrantKey) == grant {
            let check = await checkIfDue(grant: grant)
            do { try await Task.sleep(for: .seconds(check.delay)) }
            catch { return }
        }
    }

    /// One opportunistic background check, using the same consent and due-time calculations as active play.
    func checkOnceIfDue(allowed: @escaping @Sendable () -> Bool) async -> String? {
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-ReviewSampleBoard"),
           ProcessInfo.processInfo.environment["JOURNAL_TEST_AUTOMATIC_SHOP"] == nil { return nil }
        #endif
        guard allowed(), !Task.isCancelled,
              let grant = UserDefaults.standard.string(forKey: HomeShopJournal.deviceRefreshGrantKey) else { return nil }
        let revision = reviewRevision
        let check = await checkIfDue(grant: grant, allowed: allowed, backgroundReceipt: true)
        guard allowed(), !Task.isCancelled, reviewRevision == revision else { return nil }
        return check.result
    }

    private func checkIfDue(grant: String, allowed: @escaping @Sendable () -> Bool = { true },
                            backgroundReceipt: Bool = false)
        async -> (delay: TimeInterval, result: String?) {
        guard allowed(), !checking, !reviewing, !clearingSession else { return (interval, nil) }
        if lastGrant != grant {
            nextRequest = .distantPast
            lastGrant = grant
            message = nil
        }
        do {
            let journal = HomeShopJournal.appDisplay
            guard let previous = try await journal.read(), !Task.isCancelled else { return (interval, nil) }
            let deadlines = [previous.endsAt, previous.board?.endsAt, previous.seedBoard?.endsAt]
                + previous.shopShelves.map(\.endsAt)
            let earlyDeadline = deadlines.compactMap { $0 }.filter { $0 > previous.observedAt }.min()
            let ageLimit = previous.observedAt.addingTimeInterval(interval)
            let due = max(nextRequest, min(ageLimit, earlyDeadline ?? ageLimit))
            let delay = due.timeIntervalSinceNow
            guard delay <= 0 else { return (max(1, delay), nil) }
            guard allowed(), !checking, !reviewing,
                  UserDefaults.standard.string(forKey: HomeShopJournal.deviceRefreshGrantKey) == grant else { return (interval, nil) }
            let result = await performCheck(previous, grant: grant, allowed: allowed, backgroundReceipt: backgroundReceipt)
            return (nextRequest == .distantPast ? 1 : interval, result)
        } catch {
            guard !Task.isCancelled else { return (interval, nil) }
            let result = String(localized: "Couldn’t open the saved display.")
            message = result
            return (interval, backgroundReceipt ? "Couldn’t open the saved display." : result)
        }
    }

    private func performCheck(_ previous: HomeShopReading, grant: String,
                              allowed: @escaping @Sendable () -> Bool = { true }, backgroundReceipt: Bool = false) async -> String {
        let permission = OSAllocatedUnfairLock(initialState: true)
        activePermission = permission
        defer {
            permission.withLock { $0 = false }
            activePermission = nil
        }
        return await withTaskCancellationHandler {
            await performAdmittedCheck(previous, grant: grant, allowed: { allowed() && permission.withLock { $0 } },
                                        backgroundReceipt: backgroundReceipt)
        } onCancel: { permission.withLock { $0 = false } }
    }

    private func performAdmittedCheck(_ previous: HomeShopReading, grant: String,
                                      allowed: @escaping @Sendable () -> Bool, backgroundReceipt: Bool) async -> String {
        guard allowed(), !Task.isCancelled else {
            return backgroundReceipt ? "The live check was interrupted. Your saved display is still available."
                : String(localized: "The live check was interrupted. Your saved display is still available.")
        }
        checking = true
        checkingGrant = grant
        lastGrant = grant
        nextRequest = .now.addingTimeInterval(interval)
        message = nil
        let result: String
        var savedResult: String? = nil
        var requiresReview = false
        let startedBeforeReview = reviewRevision
        do {
            let reading = try await readAutomatically(previous) {
                allowed() && !self.reviewing && self.reviewRevision == startedBeforeReview &&
                    UserDefaults.standard.string(forKey: HomeShopJournal.deviceRefreshGrantKey) == grant
            }
            try Task.checkCancellation()
            guard allowed(), !reviewing, reviewRevision == startedBeforeReview else { throw CancellationError() }
            let journal = HomeShopJournal.appDisplay
            if let updated = try await journal.saveAutomatic(reading, replacing: previous, grant: grant, allowed: allowed) {
                await PriceWatchAlerts.check(updated, allowed: allowed)
                saved = updated
                nextRequest = .distantPast
                let unavailable = (updated.unavailableBoards ?? []).map(\.displayTitle)
                let time = updated.observedAt.ISO8601Format()
                let now = Date.now
                let period = updated.period(at: now, language: .player)
                if backgroundReceipt {
                    let originalBoards = (updated.unavailableBoards ?? []).map(\.title)
                    savedResult = String(localized: "Saved a fresh Starmigo display at \(time). ", locale: PlayerLanguage.locale)
                        + updated.period(at: now)
                        + (originalBoards.isEmpty ? "" : ". Unavailable: " + originalBoards.joined(separator: ", "))
                        + ". Read current saved bids or seed listings for the updated results."
                }
                if unavailable.isEmpty {
                    result = String(localized: "Saved a fresh Starmigo display at \(time). \(period). Read current saved bids or seed listings for the updated results.")
                } else {
                    let boards = AdviceLanguage.player.usesLocalizedProse
                        ? AdviceLanguage.player.names(unavailable) : unavailable.joined(separator: ", ")
                    result = String(localized: "Saved a fresh Starmigo display at \(time). \(period). Unavailable: \(boards). Read current saved bids or seed listings for the updated results.")
                }
            } else {
                result = String(localized: "The display or live-check permission changed during refresh. Read the latest saved display.")
            }
        } catch is CancellationError {
            // A foreground interruption or interactive review should not delay the next eligible check.
            nextRequest = .distantPast
            result = String(localized: "The live check was interrupted. Your saved display is still available.")
        } catch StarmigoShop.Failure.signIn {
            requiresReview = true
            retireLiveChecks(for: grant)
            result = String(localized: "Live check needs sign-in. Review a new Starmigo display before enabling live checks again. Your saved display is still available.")
        } catch StarmigoShop.Failure.wrongPage {
            result = String(localized: "The shop couldn’t open directly. Open Starmigo to check your session.")
        } catch {
            result = String(localized: "Couldn’t read current prices. The saved display is still available.")
        }
        if !Task.isCancelled, nextRequest != .distantPast { message = result }
        checking = false
        checkingGrant = nil
        let recipients = waiting
        waiting.removeAll()
        let validReceipt = requiresReview || UserDefaults.standard.string(forKey: HomeShopJournal.deviceRefreshGrantKey) == grant
        let receipt = validReceipt ? result : String(localized: "Live price-check permission changed. Open Market to check it.")
        for recipient in recipients { recipient.resume(returning: receipt) }
        if backgroundReceipt {
            // The background receipt is saved as a historical snapshot. Its storage text remains stable.
            if !validReceipt { return "Live price-check permission changed. Open Market to check it." }
            return savedResult ?? result
        }
        return receipt
    }

    private func readAutomatically(_ previous: HomeShopReading,
                                   allowed: @escaping @MainActor @Sendable () -> Bool) async throws -> HomeShopReading {
        try Task.checkCancellation()
        guard allowed() else { throw CancellationError() }
        #if targetEnvironment(simulator)
        if qualificationFactory == nil, let fixture = ProcessInfo.processInfo.environment["JOURNAL_TEST_AUTOMATIC_SHOP"] {
            return try JSONDecoder().decode(HomeShopReading.self, from: Data(fixture.utf8))
        }
        #endif
        if automaticBrowser?.navigationFailure != nil { retireBrowser() }
        #if targetEnvironment(simulator)
        let browser = automaticBrowser ?? qualificationFactory?() ?? ShopBrowser(interactive: false)
        #else
        let browser = automaticBrowser ?? ShopBrowser(interactive: false)
        #endif
        automaticBrowser = browser
        var reusable = false
        defer { if !reusable, automaticBrowser === browser { retireBrowser() } }
        let timeout = ContinuousClock.now.advanced(by: .seconds(15))
        while true {
            try Task.checkCancellation()
            guard allowed() else { throw CancellationError() }
            if let failure = browser.navigationFailure { throw failure }
            if StarmigoShop.isShopPage(browser.view.url), !browser.view.isLoading { break }
            guard ContinuousClock.now < timeout else { throw StarmigoShop.Failure.unavailable }
            try await Task.sleep(for: .milliseconds(250))
        }
        try Task.checkCancellation()
        guard allowed() else { throw CancellationError() }
        let unavailable = previous.unavailableBoards ?? []
        let reading = try await StarmigoShop.read(from: browser.view,
                                          includingBoard: previous.board != nil || unavailable.contains(.crops),
                                          includingSeeds: previous.seedBoard != nil || unavailable.contains(.seeds),
                                          timeoutMilliseconds: 12_000, allowed: { allowed() })
        try Task.checkCancellation()
        guard allowed() else { throw CancellationError() }
        reusable = true
        return reading
    }

    #if targetEnvironment(simulator)
    /// Exercise the actual Market refresh/save path with a fresh response from a retained synthetic document.
    func qualifySessionContinuity() async throws -> String {
        let journal = HomeShopJournal.appDisplay
        let provider = MarketSessionFixture()
        qualificationFactory = {
            provider.opens += 1
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            config.userContentController.addScriptMessageHandler(provider, contentWorld: .defaultClient, name: "marketFixture")
            config.userContentController.addUserScript(WKUserScript(source: """
                globalThis.fetch = async () => {
                    const price = await window.webkit.messageHandlers.marketFixture.postMessage(null);
                    return {ok: true, json: async () => ({retcode: price < 0 ? -1 : 0,
                        data: {crops: [{item_id: 'fixture-wheat', name: 'Fixture wheat', price}]}})};
                };
                """, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
            let browser = ShopBrowser(interactive: false, configuration: config)
            browser.view.loadSimulatedRequest(URLRequest(url: StarmigoShop.page), responseHTML: """
                <meta http-equiv="Content-Security-Policy" content="default-src 'none'"><main>Fixture shop</main>
                """)
            return browser
        }
        defer { retireBrowser(); qualificationFactory = nil }
        let initial = try JSONDecoder().decode(HomeShopReading.self, from: Data("""
            {"observedAt":\(Date.now.addingTimeInterval(-3600).timeIntervalSinceReferenceDate),"bids":[]}
            """.utf8))
        _ = try await journal.save(initial)
        UserDefaults.standard.set(true, forKey: Self.foregroundChoiceKey)
        enableAfterReview(hadSavedDisplay: false)
        _ = await refreshNow()
        guard let first = try await journal.read(), let document = automaticBrowser,
              first.observedAt > initial.observedAt, first.bids.first?.unitPrice == 31 else { return "Market initial read failed" }
        _ = await refreshNow()
        guard let second = try await journal.read(), second.observedAt > first.observedAt,
              second.bids.first?.unitPrice == 32, automaticBrowser === document, provider.opens == 1 else { return "Market document did not supply a fresh second read" }
        provider.failed = true
        _ = await refreshNow()
        guard try await journal.read() == second, automaticBrowser == nil else { return "Failed market replaced a saved display" }
        provider.failed = false
        _ = await refreshNow()
        guard provider.opens == 2, let recovered = try await journal.read(), recovered.observedAt > second.observedAt else { return "Market document did not recover" }
        provider.onResponse = {
            self.beginClearingSession()
            self.finishClearingSession()
        }
        _ = await refreshNow()
        guard automaticBrowser == nil, try await journal.read() == recovered else { return "Market clear lost the saved display" }
        return "Market document reused, failed read preserved the display, reacquisition and clear worked."
    }

    @MainActor private final class MarketSessionFixture: NSObject, WKScriptMessageHandlerWithReply {
        var opens = 0
        var price = 30
        var failed = false
        var onResponse: (@MainActor () -> Void)?

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                                   replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
            price += 1
            let action = onResponse
            onResponse = nil
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(150))
                action?()
                replyHandler(failed ? -1 : price, nil)
            }
        }
    }
    #endif
}

private struct ShopWebPage: UIViewRepresentable {
    let browser: ShopBrowser
    func makeUIView(context: Context) -> WKWebView { browser.view }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

/// The review and the saved shop both show the original rows, including unpriced and duplicate offers.
struct BuyerListings: View {
    @Environment(\.gameNames) private var gameNames
    let board: CropBoard

    var body: some View {
        if board.offers.isEmpty { Text("No buyer codes to keep.") }
        ForEach(Array(board.offers.enumerated()), id: \.offset) { _, offer in
            VStack(alignment: .leading, spacing: 4) {
                Text(offer.code).font(.headline).textSelection(.enabled)
                Text(gameNames.market(offer.itemID, fallback: offer.name ?? String(localized: "Item")) + " · " + offer.itemID)
                    .font(.subheadline)
                Text(offer.unitPrice.map { String(localized: "\($0) Dough per unit") } ?? String(localized: "Price unknown"))
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
    }
}

struct SeedListings: View {
    @Environment(\.gameNames) private var gameNames
    let board: SeedBoard
    var query = ""

    var body: some View {
        let rows = board.offers.filter { $0.matches(query.trimmingCharacters(in: .whitespacesAndNewlines), names: gameNames) }
        Text("\(board.rowsSeen) rows in one display · \(board.observedAt.formatted())").font(.footnote)
        if let end = board.endsAt { LabeledContent("Board refresh", value: end.formatted()) }
        TimelineView(.explicit([Date.now, board.observedAt, board.endsAt].compactMap { $0 }.sorted())) { context in
            Text(board.inPeriod(at: context.date) ? String(localized: "Check stock in game before traveling.") :
                 String(localized: "Historical listings. Read the seed board again before traveling.")).font(.footnote)
        }
        if rows.isEmpty { Text("No matching seed codes in this display.") }
        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
            LabeledContent(row.label(names: gameNames), value: row.code).textSelection(.enabled)
        }
    }
}

/// Open the provider's market review and save to the same journal all market answers use.
struct ReadStarmigoButton: View {
    var title = String(localized: "Read current Starmigo prices")
    var beforeOpening: () -> Void = {}
    var saved: () -> Void = {}
    @State private var presenting = false
    @State private var opening = false
    @State private var previous: HomeShopReading?

    var body: some View {
        Button(title) {
            beforeOpening()
            opening = true
            Task { @MainActor in
                defer { opening = false }
                previous = try? await HomeShopJournal.appDisplay.read()
                presenting = true
            }
        }
        .disabled(opening)
        .sheet(isPresented: $presenting) {
            StarmigoShopSheet(previous: previous) { display in
                try await HomeShopJournal.appDisplay.save(display)
                saved()
            }
        }
    }
}

struct StarmigoShopSheet: View {
    @Environment(\.gameNames) private var gameNames
    @State private var reviewID = UUID()
    let save: (HomeShopReading) async throws -> Void
    @StateObject private var browser = ShopBrowser()
    @Environment(\.dismiss) private var dismiss
    @State private var reviewed: HomeShopReading?
    @State private var includingBoard = false
    @State private var includingSeeds = false
    @State private var busy = false
    @State private var message: String?
    #if targetEnvironment(simulator)
    @State private var testSignInFailure = false
    #endif

    init(previous: HomeShopReading? = nil, save: @escaping (HomeShopReading) async throws -> Void) {
        self.save = save
        let unavailable = previous?.unavailableBoards ?? []
        _includingBoard = State(initialValue: previous?.board != nil || unavailable.contains(.crops))
        _includingSeeds = State(initialValue: previous?.seedBoard != nil || unavailable.contains(.seeds))
        #if targetEnvironment(simulator)
        _testSignInFailure = State(initialValue: previous != nil &&
            ProcessInfo.processInfo.environment["JOURNAL_TEST_REVIEW_SHOP_SIGN_IN"] != nil)
        #endif
    }

    var body: some View {
        NavigationStack {
            Group {
                if let reviewed {
                    List {
                        Section("Display to save") {
                            LabeledContent("Observed", value: reviewed.observedAt.formatted())
                            if let end = reviewed.endsAt { LabeledContent("Period ends", value: end.formatted()) }
                            Text(reviewed.period(at: .now, language: .player))
                            if let board = reviewed.board { LabeledContent("Crop board", value: String(localized: "\(board.rowsSeen) listings", locale: PlayerLanguage.locale)) }
                        }
                        if let unavailable = reviewed.unavailableBoards, !unavailable.isEmpty {
                            Section("Listings unavailable") {
                                ForEach(unavailable, id: \.self) { board in Text("\(board.displayTitle) didn’t return a reading.") }
                                Text("Save the readings shown here or try the shop and boards together again before choosing a trip.")
                                    .font(.footnote).foregroundStyle(.secondary)
                                Button(busy ? String(localized: "Reading…") : String(localized: "Read this display again")) { review() }.disabled(busy)
                            }
                        }
                        ForEach(reviewed.shelfChanges(since: nil, names: gameNames)) { shelf in
                            if shelf.observedAt != nil {
                                DisclosureGroup("\(shelf.id) to save (\(shelf.listed.count))") {
                                    if let end = shelf.endsAt { LabeledContent("Shelf refresh", value: end.formatted()) }
                                    ForEach(Array(shelf.listed.enumerated()), id: \.offset) { _, item in
                                        Text(item)
                                    }
                                    if shelf.listed.isEmpty { Text("No items listed.") }
                                }
                            }
                        }
                        Section("Crop bids") {
                            if reviewed.bids.isEmpty { Text("No crops were listed in this display.") }
                            ForEach(Array(reviewed.bids.enumerated()), id: \.offset) { _, bid in
                                LabeledContent(gameNames.bid(bid), value: reviewed.price(for: bid, language: .player))
                                if let comparison = reviewed.boardComparison(for: bid, units: nil, at: .now) {
                                    Text(comparison).font(.footnote)
                                }
                            }
                        }
                        if let seeds = reviewed.seedBoard {
                            Section("Seed listings to save (\(seeds.offers.count))") { SeedListings(board: seeds) }
                        }
                        if let board = reviewed.board {
                            Section {
                                BuyerListings(board: board)
                            } header: {
                                Text("Buyer listings to save (\(board.offers.count))")
                            } footer: {
                                if let end = board.endsAt { Text("Board ends \(end.formatted())") }
                                Text("Observed \(board.observedAt.formatted()). Conflicting or incomplete bids stay in the display and are excluded from sale estimates.")
                            }
                        }
                        Section {
                            Button("Save this display") {
                                busy = true
                                Task { @MainActor in
                                    defer { busy = false }
                                    do {
                                        guard !browser.retired else { throw CancellationError() }
                                        let hadSavedDisplay: Bool
                                        do { hadSavedDisplay = try await HomeShopJournal.appDisplay.read() != nil }
                                        catch { hadSavedDisplay = true }
                                        try await save(reviewed)
                                        await PriceWatchAlerts.check(reviewed)
                                        guard !browser.retired else { throw CancellationError() }
                                        ForegroundMarket.shared.enableAfterReview(hadSavedDisplay: hadSavedDisplay)
                                        dismiss()
                                    }
                                    catch { message = String(localized: "Couldn’t save the display. Your reviewed bids are still here.") }
                                }
                            }
                            Text("On a new connection, Dear Planet checks prices during use. Change live price checks in Market; background checks are a separate choice.")
                                .font(.footnote)
                            Button("Back to shop") { self.reviewed = nil }
                        } footer: {
                            Text("Saving keeps dated home bids, seeds and goods on this device. Both previous boards are replaced. Only the buyer and seed codes shown here will be saved.")
                        }
                        .disabled(busy)
                    }
                } else {
                    VStack(alignment: .leading) {
                        Text(browser.host).font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
                        ShopWebPage(browser: browser).allowsHitTesting(!busy)
                        // Keep the opt-in still while the browser adds or removes a notice.
                        if let notice = browser.notice { Text(notice).font(.footnote).padding(.horizontal) }
                        // Keep the switch target independent of line wrapping in the caption.
                        let boardLabel: LocalizedStringKey = "Include crop board and listed buyer codes"
                        HStack {
                            Text(boardLabel).accessibilityHidden(true)
                            Spacer()
                            Toggle(boardLabel, isOn: $includingBoard)
                                .labelsHidden().fixedSize().disabled(busy)
                        }.font(.subheadline).padding(.horizontal)
                        Toggle("Include seed board and listed visit codes", isOn: $includingSeeds)
                            .font(.subheadline).padding(.horizontal).disabled(busy)
                        HStack {
                            Button("Reopen shop") { browser.openShop() }
                            Spacer()
                            Button(busy ? String(localized: "Reading…") : String(localized: "Review crop bids")) { review() }
                                .buttonStyle(.borderedProminent)
                        }.padding(.horizontal).disabled(busy)
                    }
                }
            }
            .navigationTitle("Starmigo").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .alert("Starmigo", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK") { message = nil }
            } message: { Text(message ?? "") }
        }
        .onAppear { ForegroundMarket.shared.beginReview(reviewID, browser: browser) }
        .onDisappear { ForegroundMarket.shared.finishReview(reviewID) }
    }

    private func review() {
        guard !browser.retired else { message = String(localized: "This connection changed. Close the shop and reopen it to read again."); return }
        let grant = UserDefaults.standard.string(forKey: HomeShopJournal.deviceRefreshGrantKey)
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-ReviewSampleBoard") {
            if testSignInFailure {
                testSignInFailure = false
                signInNeeded(grant: grant)
                return
            }
            if let fixture = ProcessInfo.processInfo.environment["JOURNAL_TEST_REVIEW_SHOP"] {
                do { reviewed = try JSONDecoder().decode(HomeShopReading.self, from: Data(fixture.utf8)) }
                catch { message = String(localized: "Couldn’t open the test shop.") }
                return
            }
            guard includingBoard else { message = String(localized: "Turn on the sample buyer list to review the board."); return }
            do { reviewed = try HomeShopReading.bundledSample() }
            catch { message = "Couldn’t open the sample shop." }
            return
        }
        #endif
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let display = try await StarmigoShop.read(from: browser.view, includingBoard: includingBoard,
                                                         includingSeeds: includingSeeds, allowed: { !browser.retired })
                guard !browser.retired else { throw CancellationError() }
                reviewed = display
            }
            catch StarmigoShop.Failure.signIn { signInNeeded(grant: grant) }
            catch StarmigoShop.Failure.wrongPage { message = String(localized: "Open your Starmigo shop and wait for the page to finish loading.") }
            catch { message = String(localized: "Starmigo didn’t return a crop display. Check your connection and try again.") }
        }
    }

    private func signInNeeded(grant: String?) {
        ForegroundMarket.shared.retireLiveChecks(for: grant)
        message = String(localized: "Sign in on the official Starmigo page, open your home shop and try again.")
    }
}
