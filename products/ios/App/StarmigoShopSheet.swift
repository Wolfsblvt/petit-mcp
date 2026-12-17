import PlanetCore
import SwiftUI
import WebKit

/// Keep sign-in and provider navigation inside WebKit. The journal only receives a reviewed display.
@MainActor private final class ShopBrowser: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    let view = WKWebView()
    @Published var host = StarmigoShop.page.host ?? ""
    @Published var notice: String?
    private(set) var navigationFailure: StarmigoShop.Failure?
    private let interactive: Bool

    init(interactive: Bool = true) {
        self.interactive = interactive
        super.init()
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = true
        openShop()
    }

    func openShop() {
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
            notice = "This link leaves HoYoverse. Choose a sign-in method on the provider page."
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
        notice = "Couldn’t open Starmigo. Check the connection and reopen the shop."
    }
}

/// A foreground check reuses the saved game's web session and never operates the sign-in page.
@MainActor final class ForegroundMarket: ObservableObject {
    static let shared = ForegroundMarket()
    @Published private(set) var checking = false
    @Published private(set) var saved: HomeShopReading?
    @Published private(set) var message: String?
    private let interval: TimeInterval = 15 * 60
    private var nextRequest: Date = .distantPast
    private var lastGrant: String?

    func keepCurrent(grant: String) async {
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-ReviewSampleBoard") { return }
        #endif
        while !Task.isCancelled, UserDefaults.standard.string(forKey: HomeShopJournal.deviceRefreshGrantKey) == grant {
            let delay = await checkIfDue(grant: grant)
            do { try await Task.sleep(for: .seconds(delay)) }
            catch { return }
        }
    }

    private func checkIfDue(grant: String) async -> TimeInterval {
        if lastGrant != grant {
            nextRequest = .distantPast
            lastGrant = grant
            message = nil
        }
        guard !checking else { return interval }
        do {
            let journal = HomeShopJournal.appDisplay
            guard let previous = try await journal.read(), !Task.isCancelled else { return interval }
            let deadlines = [previous.endsAt, previous.board?.endsAt, previous.seedBoard?.endsAt]
                + previous.shopShelves.map(\.endsAt)
            let earlyDeadline = deadlines.compactMap { $0 }.filter { $0 > previous.observedAt }.min()
            let ageLimit = previous.observedAt.addingTimeInterval(interval)
            let due = max(nextRequest, min(ageLimit, earlyDeadline ?? ageLimit))
            let delay = due.timeIntervalSinceNow
            guard delay <= 0 else { return max(1, delay) }
            guard !checking, UserDefaults.standard.string(forKey: HomeShopJournal.deviceRefreshGrantKey) == grant else { return interval }
            checking = true
            message = nil
            nextRequest = .now.addingTimeInterval(interval)
            defer { checking = false }
            let read = try await readAutomatically(previous)
            if let updated = try await journal.saveAutomatic(read, replacing: previous, grant: grant) {
                saved = updated
                nextRequest = .distantPast
                return 1
            }
        } catch StarmigoShop.Failure.signIn {
            if !Task.isCancelled { message = "Automatic check needs sign-in. Open Starmigo to reconnect." }
        } catch StarmigoShop.Failure.wrongPage {
            if !Task.isCancelled { message = "The shop couldn’t open directly. Open Starmigo to check your session." }
        } catch {
            if !Task.isCancelled { message = "Couldn’t read current prices. The saved display is still available." }
        }
        return interval
    }

    private func readAutomatically(_ previous: HomeShopReading) async throws -> HomeShopReading {
        let browser = ShopBrowser(interactive: false)
        defer { browser.view.stopLoading() }
        let timeout = ContinuousClock.now.advanced(by: .seconds(15))
        while true {
            try Task.checkCancellation()
            if let failure = browser.navigationFailure { throw failure }
            if StarmigoShop.isShopPage(browser.view.url), !browser.view.isLoading { break }
            guard ContinuousClock.now < timeout else { throw StarmigoShop.Failure.unavailable }
            try await Task.sleep(for: .milliseconds(250))
        }
        try Task.checkCancellation()
        let unavailable = previous.unavailableBoards ?? []
        return try await StarmigoShop.read(from: browser.view,
                                          includingBoard: previous.board != nil || unavailable.contains(.crops),
                                          includingSeeds: previous.seedBoard != nil || unavailable.contains(.seeds),
                                          timeoutMilliseconds: 12_000)
    }
}

private struct ShopWebPage: UIViewRepresentable {
    let browser: ShopBrowser
    func makeUIView(context: Context) -> WKWebView { browser.view }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

/// The review and the saved shop both show the original rows, including unpriced and duplicate offers.
struct BuyerListings: View {
    let board: CropBoard

    var body: some View {
        if board.offers.isEmpty { Text("No buyer codes to keep.") }
        ForEach(Array(board.offers.enumerated()), id: \.offset) { _, offer in
            VStack(alignment: .leading, spacing: 4) {
                Text(offer.code).font(.headline).textSelection(.enabled)
                Text([offer.name, "Item " + offer.itemID].compactMap { $0 }.joined(separator: " · "))
                    .font(.subheadline)
                Text(offer.unitPrice.map { "\($0) Dough per unit" } ?? "Price unknown")
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
    }
}

struct SeedListings: View {
    let board: SeedBoard
    var query = ""

    var body: some View {
        let rows = board.offers.filter { $0.matches(query.trimmingCharacters(in: .whitespacesAndNewlines)) }
        Text("\(board.rowsSeen) rows in one display · \(board.observedAt.formatted())").font(.footnote)
        if let end = board.endsAt { LabeledContent("Board refresh", value: end.formatted()) }
        TimelineView(.explicit([Date.now, board.observedAt, board.endsAt].compactMap { $0 }.sorted())) { context in
            Text(board.inPeriod(at: context.date) ? "Check stock in game before traveling." :
                 "Historical listings. Read the seed board again before traveling.").font(.footnote)
        }
        if rows.isEmpty { Text("No matching seed codes in this display.") }
        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
            LabeledContent(row.label, value: row.code).textSelection(.enabled)
        }
    }
}

/// Open the provider's market review and save to the same journal all market answers use.
struct ReadStarmigoButton: View {
    var title = "Read current Starmigo prices"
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
    let save: (HomeShopReading) async throws -> Void
    @StateObject private var browser = ShopBrowser()
    @Environment(\.dismiss) private var dismiss
    @State private var reviewed: HomeShopReading?
    @State private var includingBoard = false
    @State private var includingSeeds = false
    @State private var busy = false
    @State private var message: String?

    init(previous: HomeShopReading? = nil, save: @escaping (HomeShopReading) async throws -> Void) {
        self.save = save
        let unavailable = previous?.unavailableBoards ?? []
        _includingBoard = State(initialValue: previous?.board != nil || unavailable.contains(.crops))
        _includingSeeds = State(initialValue: previous?.seedBoard != nil || unavailable.contains(.seeds))
    }

    var body: some View {
        NavigationStack {
            Group {
                if let reviewed {
                    List {
                        Section("Display to save") {
                            LabeledContent("Observed", value: reviewed.observedAt.formatted())
                            if let end = reviewed.endsAt { LabeledContent("Period ends", value: end.formatted()) }
                            Text(reviewed.period(at: .now))
                            if let board = reviewed.board { LabeledContent("Crop board", value: "\(board.rowsSeen) listings") }
                        }
                        if let unavailable = reviewed.unavailableBoards, !unavailable.isEmpty {
                            Section("Listings unavailable") {
                                ForEach(unavailable, id: \.self) { board in Text(board.title + " didn’t return a reading.") }
                                Text("Save the readings shown here or try the shop and boards together again before choosing a trip.")
                                    .font(.footnote).foregroundStyle(.secondary)
                                Button(busy ? "Reading…" : "Read this display again") { review() }.disabled(busy)
                            }
                        }
                        ForEach(reviewed.shopShelves) { shelf in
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
                                LabeledContent(bid.label, value: reviewed.price(for: bid))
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
                                if let end = board.endsAt { Text("Board ends " + end.formatted()) }
                                Text("Observed \(board.observedAt.formatted()). Conflicting or incomplete bids stay in the display and are excluded from sale estimates.")
                            }
                        }
                        Section {
                            Button("Save this display") {
                                busy = true
                                Task { @MainActor in
                                    defer { busy = false }
                                    do { try await save(reviewed); dismiss() }
                                    catch { message = "Couldn’t save the display. Your reviewed bids are still here." }
                                }
                            }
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
                            Button(busy ? "Reading…" : "Review crop bids") { review() }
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
    }

    private func review() {
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-ReviewSampleBoard") {
            if let fixture = ProcessInfo.processInfo.environment["JOURNAL_TEST_REVIEW_SHOP"] {
                do { reviewed = try JSONDecoder().decode(HomeShopReading.self, from: Data(fixture.utf8)) }
                catch { message = "Couldn’t open the test shop." }
                return
            }
            guard includingBoard else { message = "Turn on the sample buyer list to review the board."; return }
            do { reviewed = try HomeShopReading.bundledSample() }
            catch { message = "Couldn’t open the sample shop." }
            return
        }
        #endif
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do { reviewed = try await StarmigoShop.read(from: browser.view, includingBoard: includingBoard,
                                                        includingSeeds: includingSeeds) }
            catch StarmigoShop.Failure.signIn { message = "Sign in on the official Starmigo page, open your home shop and try again." }
            catch StarmigoShop.Failure.wrongPage { message = "Open your Starmigo shop and wait for the page to finish loading." }
            catch { message = "Starmigo didn’t return a crop display. Check your connection and try again." }
        }
    }
}
