import PlanetCore
import PlanetTools
import os
import SwiftUI
import WebKit

/// Names describe this observation. UID and region still identify the timeline.
struct ProfileNameRows: View {
    let reading: PlanetReading

    var body: some View {
        if let planet = reading.planetName { LabeledContent("Planet", value: planet) }
        if let galaxy = reading.galaxyName { LabeledContent("Galaxy", value: galaxy) }
    }
}

/// The review and the saved reading show the same dated facts.
struct ProfileActivitySection: View {
    let activity: PlanetReading.Activity
    var valueColor: Color = .secondary

    var body: some View {
        if !activity.isEmpty {
            Section {
                if let date = activity.registeredAt {
                    PlanetCardFact("Registered", value: date.formatted(), color: valueColor)
                }
                if let date = activity.lastLoginAt {
                    PlanetCardFact("Last login", value: date.formatted(), color: valueColor)
                }
                if let online = activity.onlineAtObservation {
                    PlanetCardFact("When checked", value: online ? "Online" : "Offline", color: valueColor)
                }
            } header: {
                Text("Profile activity")
            } footer: {
                Text("As reported on this reading. Times use your device time zone. This does not show current presence.")
            }
        }
    }
}

private struct PlanetCardFact: View {
    let title: String
    let value: String
    let color: Color

    init(_ title: String, value: String, color: Color) {
        self.title = title
        self.value = value
        self.color = color
    }

    var body: some View {
        LabeledContent {
            Text(value).foregroundStyle(color)
        } label: {
            Text(title)
        }
    }
}

/// Keep sign-in inside the provider's page. The native app receives only the fields available for review.
@MainActor
final class PlanetCardBrowser: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    let view: WKWebView
    private let interactive: Bool
    static let page = URL(string: "https://act.hoyolab.com/app/hyg-game-record/index.html")!
    @Published var host = "act.hoyolab.com"
    @Published var notice: String?
    #if targetEnvironment(simulator)
    private let fixture: String?
    #endif

    init(interactive: Bool = true) {
        self.interactive = interactive
        // A detached view still needs a mobile viewport for the provider's displayed card.
        let configuration = WKWebViewConfiguration()
        if !interactive, #available(iOS 17, *) {
            configuration.preferences.inactiveSchedulingPolicy = .throttle
        }
        view = WKWebView(frame: interactive ? .zero : CGRect(x: 0, y: 0, width: 390, height: 844),
                         configuration: configuration)
        #if targetEnvironment(simulator)
        let fixtures = ProcessInfo.processInfo.environment
        fixture = fixtures[interactive ? "JOURNAL_TEST_PLANET_CARD" : "JOURNAL_TEST_AUTOMATIC_PLANET_CARD"]
        #endif
        super.init()
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = true
        openCard()
    }

    func openCard() {
        notice = nil
        #if targetEnvironment(simulator)
        if fixture != nil {
            host = "Sample Planet Card"
            return
        }
        #endif
        view.load(URLRequest(url: Self.page))
    }

    private func providerPage(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", let host = url.host?.lowercased(),
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return false }
        return ["hoyolab.com", "hoyoverse.com", "mihoyo.com"].contains { host == $0 || host.hasSuffix("." + $0) }
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if action.targetFrame?.isMainFrame == false || (interactive ? providerPage(action.request.url) : cardPage(action.request.url)) {
            decisionHandler(.allow)
        } else {
            notice = "This sign-in page opens outside HoYoLAB or HoYoverse. Choose another sign-in method on the provider page."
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
        if (error as NSError).code != NSURLErrorCancelled {
            notice = "The provider page couldn’t load. Check your connection and reopen the card."
        }
    }

    private func cardPage(_ url: URL?) -> Bool {
        providerPage(url) && url?.host == Self.page.host && url?.path == Self.page.path
    }

    private func response(expecting role: PlanetReading.Role?, allowed: (@Sendable () async -> Bool)?) async throws -> String {
        #if targetEnvironment(simulator)
        if let fixture { return fixture }
        #endif
        guard !view.isLoading, cardPage(view.url),
              let file = Bundle.main.url(forResource: "read-planet-card", withExtension: "js") else { throw CardError.noCard }
        let script = try String(contentsOf: file, encoding: .utf8)
        let expected = role.map { ["uid": $0.uid, "server": $0.server] as Any } ?? NSNull()
        let result = try await ReadingScript.run(script, in: view, arguments: ["expectedRole": expected], allowed: allowed)
        guard let json = result as? String else { throw CardError.unavailable }
        return json
    }

    func read(expecting role: PlanetReading.Role?, allowed: (@Sendable () async -> Bool)? = nil) async throws -> PlanetReading {
        struct Reply: Decodable { let status: String; let reading: PlanetReading? }
        let json = try await response(expecting: role, allowed: allowed)
        let reply = try JSONDecoder().decode(Reply.self, from: Data(json.utf8))
        if reply.status == "interrupted" { throw CancellationError() }
        if ["no_card", "no_region"].contains(reply.status) { throw CardError.noCard }
        if reply.status == "card_changed" { throw CardError.cardChanged }
        if reply.status == "different_planet" { throw CardError.differentPlanet }
        guard reply.status == "ok", let reading = reply.reading,
              !reading.counters.isEmpty || reading.emptyCategoryList || reading.roster != nil
        else { throw CardError.unavailable }
        guard role == nil || reading.role == role else { throw CardError.differentPlanet }
        return reading
    }

    static var canCheckAutomatically: Bool {
        #if targetEnvironment(simulator)
        let environment = ProcessInfo.processInfo.environment
        if environment["JOURNAL_TEST_PLANET_CARD"] != nil {
            return environment["JOURNAL_TEST_AUTOMATIC_PLANET_CARD"] != nil
        }
        #endif
        return true
    }

    enum Update {
        case readings([PlanetReading])
        case checking
        case finished
        case failed
    }

    /// Check the selected saved Card while the app or its connected view is active, using the journal's shared interval.
    static func keepCurrent(in scope: PlayGoalScope, journal: DeviceJournal,
                            allowed: @escaping @Sendable () -> Bool = { true }, update: (Update) -> Void) async {
        guard let role = scope.role else { return }
        let interval: TimeInterval = 15 * 60
        while !Task.isCancelled, allowed() {
            var delay = interval
            do {
                guard let cards = try await journal.connectedReadings(in: scope), let latest = cards.first else { return }
                try Task.checkCancellation()
                update(.readings(cards))
                guard allowed(), canCheckAutomatically else { return }
                let untilDue = latest.observedAt.addingTimeInterval(interval).timeIntervalSinceNow
                if untilDue > 0 {
                    delay = min(interval, max(1, untilDue))
                } else if let generation = try await journal.beginAutomaticCardCheck(for: role, interval: interval) {
                    update(.checking)
                    defer { update(.finished) }
                    if let updated = try await checkAndSave(for: role, journal: journal, generation: generation, allowed: allowed),
                       !Task.isCancelled {
                        update(.readings(updated))
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                update(.failed)
            }
            do { try await Task.sleep(for: .seconds(delay)) }
            catch { return }
        }
    }

    private static func checkAndSave(for role: PlanetReading.Role, journal: DeviceJournal, generation: UUID,
                                     allowed: @escaping @Sendable () -> Bool = { true }) async throws -> [PlanetReading]? {
        try await checkAndSave(for: role, journal: journal, generation: generation, allowed: allowed,
                               readCard: checkAutomatically)
    }

    private static func checkAndSave(for role: PlanetReading.Role, journal: DeviceJournal, generation: UUID,
                                     allowed: @escaping @Sendable () -> Bool,
                                     readCard: @MainActor (PlanetReading.Role, @escaping @Sendable () async -> Bool) async throws -> PlanetReading) async throws -> [PlanetReading]? {
        // The WebKit reply runs in its own task, so it cannot observe the owning
        // view/chat task's cancellation through Task.isCancelled.
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let operationAllowed: @Sendable () -> Bool = {
            allowed() && !cancelled.withLock { $0 }
        }
        let permit = admittedCardPermission(for: role, journal: journal, generation: generation, allowed: operationAllowed)
        return try await withTaskCancellationHandler {
            do {
                try Task.checkCancellation()
                guard await permit() else { throw CancellationError() }
                let card = try await readCard(role, permit)
                let updated = try await journal.saveAutomaticCard(card, for: role, generation: generation, allowed: operationAllowed)
                if updated == nil { throw CancellationError() }
                await journal.finishAutomaticCardCheck(for: role, generation: generation)
                return updated
            } catch {
                await journal.finishAutomaticCardCheck(for: role, generation: generation,
                                                       interrupted: Task.isCancelled || error is CancellationError)
                throw error
            }
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
    }

    /// Recheck both the caller's lifetime and the journal's admitted operation for every provider request.
    private static func admittedCardPermission(for role: PlanetReading.Role, journal: DeviceJournal, generation: UUID,
                                               allowed: @escaping @Sendable () -> Bool) -> @Sendable () async -> Bool {
        {
            guard allowed() else { return false }
            let current = await journal.permitsAutomaticCardRequest(for: role, generation: generation)
            return current && allowed()
        }
    }

    #if targetEnvironment(simulator)
    /// Cancel the same task that owns the actual automatic check while its first response is suspended.
    static func qualifyCancelledCardCheck(in journal: DeviceJournal) async throws -> String {
        guard let role = try await journal.roles().first,
              let file = Bundle.main.url(forResource: "read-planet-card", withExtension: "js") else { return "Missing fixture Card" }
        let before = try await journal.readings(for: role)
        let unrelatedRole = PlanetReading.Role(uid: "100000199", server: "test_region")
        let unrelated = try JSONDecoder().decode(PlanetReading.self, from: Data("""
            {"role":{"uid":"100000199","server":"test_region"},"source":"HoYoLAB Planet Card",
             "observed_at":"2026-01-01T00:00:00Z","facts":{"profile":{"planet":"Second garden"}}}
            """.utf8))
        _ = try await journal.save(unrelated)
        guard let unrelatedGeneration = try await journal.beginAutomaticCardCheck(for: unrelatedRole, interval: 900, force: true),
              let generation = try await journal.beginAutomaticCardCheck(for: role, interval: 900, force: true) else {
            return "Could not admit both fixture checks"
        }
        let retirement = CardRetirementFixture()
        let browser = try await fixtureBrowser(for: role, retirement: retirement)
        let reader = try String(contentsOf: file, encoding: .utf8)
        let script = fixtureProvider(for: role) + "\n" + reader
        let expected = ["uid": role.uid, "server": role.server]
        var status = "missing response"
        @MainActor func readCard(_ role: PlanetReading.Role, _ permit: @escaping @Sendable () async -> Bool) async throws -> PlanetReading {
            struct Reply: Decodable { let status: String; let reading: PlanetReading? }
            let result = try await ReadingScript.run(script, in: browser, arguments: ["expectedRole": expected], allowed: permit)
            guard let json = result as? String else { throw CardError.unavailable }
            let reply = try JSONDecoder().decode(Reply.self, from: Data(json.utf8))
            status = reply.status
            if reply.status == "interrupted" { throw CancellationError() }
            guard reply.status == "ok", let reading = reply.reading else { throw CardError.unavailable }
            return reading
        }
        let owner = Task { @MainActor in
            try await checkAndSave(for: role, journal: journal, generation: generation, allowed: { true }, readCard: readCard)
        }
        retirement.onFirstResponse = { owner.cancel() }
        do {
            _ = try await owner.value
            return "Cancelled owner unexpectedly saved"
        } catch is CancellationError {
            // The final save must be refused even if the script finishes before cancellation is observed.
        }
        let requests = retirement.requests
        let cancelledStatus = status
        let after = try await journal.readings(for: role)
        let otherStillAdmitted = await journal.permitsAutomaticCardRequest(for: unrelatedRole, generation: unrelatedGeneration)
        let cancelledStillAdmitted = await journal.permitsAutomaticCardRequest(for: role, generation: generation)
        guard requests == 1, cancelledStatus == "interrupted", before == after, otherStillAdmitted, !cancelledStillAdmitted else {
            return "Cancelled Card: \(requests) GETs, \(cancelledStatus), history unchanged \(before == after), other admitted \(otherStillAdmitted), old admitted \(cancelledStillAdmitted)"
        }
        guard let later = try await journal.beginAutomaticCardCheck(for: role, interval: 900, force: true) else { return "Later check refused" }
        let resumed = try await checkAndSave(for: role, journal: journal, generation: later, allowed: { true }, readCard: readCard)
        let otherSurvived = await journal.permitsAutomaticCardRequest(for: unrelatedRole, generation: unrelatedGeneration)
        await journal.finishAutomaticCardCheck(for: unrelatedRole, generation: unrelatedGeneration)
        guard retirement.requests == 3, status == "ok", let resumed, resumed.count > before.count, otherSurvived else {
            return "Later check failed: \(retirement.requests) GETs, \(status), other admitted \(otherSurvived)"
        }
        return "Cancelled Card denied the second GET; saved history intact; later check worked; unrelated check survived."
    }

    /// Exercise the connected journal and bundled reader together, with only the provider transport simulated.
    static func qualifyRetiredCardCheck(in journal: DeviceJournal) async throws -> Bool {
        guard let role = try await journal.roles().first,
              let saved = try await journal.latest(for: role),
              let completed = try await journal.beginAutomaticCardCheck(for: role, interval: 900, force: true),
              let file = Bundle.main.url(forResource: "read-planet-card", withExtension: "js") else { return false }
        await journal.finishAutomaticCardCheck(for: role, generation: completed)
        guard let generation = try await journal.beginAutomaticCardCheck(for: role, interval: 900, force: true),
              !(await journal.permitsAutomaticCardRequest(for: role, generation: completed)) else { return false }
        let completedSave = try await journal.saveAutomaticCard(saved, for: role, generation: completed)
        guard completedSave == nil else { return false }
        let before = try await journal.readings(for: role)
        let retirement = CardRetirementFixture()
        retirement.onFirstResponse = { await journal.stopAutomaticCardChecks() }
        let browser = try await fixtureBrowser(for: role, retirement: retirement)
        let provider = fixtureProvider(for: role)
        let permit = admittedCardPermission(for: role, journal: journal, generation: generation, allowed: { true })
        let result = try await ReadingScript.run(provider + "\n" + String(contentsOf: file, encoding: .utf8), in: browser,
                                                 arguments: ["expectedRole": ["uid": role.uid, "server": role.server]], allowed: permit)
        struct Reply: Decodable { let status: String }
        guard let json = result as? String else { return false }
        let reply = try JSONDecoder().decode(Reply.self, from: Data(json.utf8))
        let retiredSave = try await journal.saveAutomaticCard(saved, for: role, generation: generation)
        let refused = try await journal.beginAutomaticCardCheck(for: role, interval: 900, force: true)
        let stillPermitted = await permit()
        let after = try await journal.readings(for: role)
        return reply.status == "interrupted" && retirement.requests == 1 && retiredSave == nil
            && refused == nil && !stillPermitted && before == after
    }

    private static func fixtureBrowser(for role: PlanetReading.Role, retirement: CardRetirementFixture) async throws -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.addScriptMessageHandler(retirement, contentWorld: .defaultClient, name: "fixtureResponse")
        let browser = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: configuration)
        browser.loadSimulatedRequest(URLRequest(url: page), responseHTML: """
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'">
            <main class="record-page"><span class="uid-value">UID：\(role.uid)</span></main>
            """)
        for _ in 0..<200 {
            if browser.url == page && !browser.isLoading { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard browser.url == page, !browser.isLoading else { throw CardError.noCard }
        return browser
    }

    private static func fixtureProvider(for role: PlanetReading.Role) -> String {
        """
        const performance = {getEntriesByType: () => ['index', 'role/basicInfo'].map(section => ({name:
          'https://sg-act-public-api.hoyolab.com/event/game_record_hyg/api/hyg/' + section + '?uid=\(role.uid)&region=\(role.server)'}))};
        const fetch = async url => {
            await window.webkit.messageHandlers.fixtureResponse.postMessage(null);
            return {ok: true, json: async () => ({retcode: 0, data: url.pathname.endsWith('/index')
                ? {codex: {list: [{codex_type: 3, cur: 7, total: 8}]}}
                : {main_land_name: 'Fixture garden', galaxy_name: 'Fixture galaxy'}})};
        };
        """
    }

    @MainActor private final class CardRetirementFixture: NSObject, WKScriptMessageHandlerWithReply {
        var onFirstResponse: (@MainActor () async -> Void)?
        private(set) var requests = 0

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                                   replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
            requests += 1
            let action = onFirstResponse
            onFirstResponse = nil
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(150))
                await action?()
                replyHandler(true, nil)
            }
        }
    }
    #endif

    enum BackgroundCheck: String, Codable {
        case checked, differentPlanet, incomplete

        var message: String {
            switch self {
            case .checked: "Planet Card checked. See the saved reading date for its age."
            case .differentPlanet: "HoYoLAB showed a different planet or region. Open the Planet Card to select yours."
            case .incomplete: "No complete Planet Card came back. Open the Planet Card to check the connection."
            }
        }
    }

    /// Return a receipt only for an attempted check, using the same role and permission boundary as active play.
    static func checkOnceIfDue(role: PlanetReading.Role, journal: DeviceJournal,
                               allowed: @escaping @Sendable () -> Bool) async -> BackgroundCheck? {
        guard allowed(), canCheckAutomatically, !Task.isCancelled else { return nil }
        do {
            guard let generation = try await journal.beginAutomaticCardCheck(for: role, interval: 15 * 60) else { return nil }
            let updated = try await checkAndSave(for: role, journal: journal, generation: generation, allowed: allowed)
            guard updated != nil else { return nil }
            return .checked
        } catch CardError.differentPlanet {
            return allowed() && !Task.isCancelled ? .differentPlanet : nil
        } catch is CancellationError {
            return nil
        } catch {
            return allowed() && !Task.isCancelled ? .incomplete : nil
        }
    }

    /// Offer live refresh only for the connected journal, never an imported planet with the same UID.
    static func refreshAction(in scope: PlayGoalScope, includeNames: Bool, sample: Bool) async -> (@Sendable () async -> LocalPlanetSession.CardRefreshResult)? {
        guard !sample, let saved = try? await DeviceJournal.connectedCards.connectedReadings(in: scope), !saved.isEmpty else { return nil }
        return { await refreshNow(in: scope, includeNames: includeNames) }
    }

    private static func refreshNow(in scope: PlayGoalScope, includeNames: Bool) async -> LocalPlanetSession.CardRefreshResult {
        let journal = DeviceJournal.connectedCards
        guard let role = scope.role, canCheckAutomatically else {
            return .init(receipt: "Live Card refresh is unavailable in this journal.")
        }
        do {
            guard let saved = try await journal.connectedReadings(in: scope), !saved.isEmpty else {
                return .init(receipt: "This Card is no longer connected to the selected journal.")
            }
            guard let generation = try await journal.beginAutomaticCardCheck(for: role, interval: 15 * 60, force: true) else {
                return .init(receipt: "A Card check may already be running, or live checks may be off. Try again shortly or tap Refresh Planet Card to check it yourself.")
            }
            guard let updated = try await checkAndSave(for: role, journal: journal, generation: generation),
                  let latest = updated.first else {
                return .init(receipt: "The Card connection changed during the check. Use the last saved reading or tap Refresh Planet Card to review the connection.")
            }
            return .init(receipt: "Card checked. Latest saved reading: \(latest.observedAt.ISO8601Format()). The planet operations now use these readings.",
                         readings: includeNames ? updated : updated.map(\.withoutProfileNames))
        } catch CardError.differentPlanet {
            return .init(receipt: "HoYoLAB shows another planet or region. Tap Refresh Planet Card and open the planet for this journal on the game page.")
        } catch {
            return .init(receipt: "Couldn’t read this Card right now. Tap Refresh Planet Card to check your sign-in. You can still use the saved readings.")
        }
    }

    /// Wait for HoYoLAB to display its usual card. Account or planet selection stays visible and manual.
    private static func checkAutomatically(for role: PlanetReading.Role, allowed: @escaping @Sendable () async -> Bool) async throws -> PlanetReading {
        guard await allowed() else { throw CancellationError() }
        let browser = PlanetCardBrowser(interactive: false)
        defer { browser.view.stopLoading() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while true {
            try Task.checkCancellation()
            guard await allowed() else { throw CancellationError() }
            if browser.notice != nil { throw CardError.noCard }
            do { return try await browser.read(expecting: role, allowed: allowed) }
            catch CardError.noCard where ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    /// A transient account-level read. It leaves the previously reviewed check-in alone.
    static func checkInAction(in scope: PlayGoalScope, sample: Bool) -> (@Sendable () async -> String)? {
        guard scope == .personal, !sample else { return nil }
        return { await Self.checkInNow() }
    }

    private static func checkInNow() async -> String {
        #if targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["JOURNAL_TEST_PLANET_CARD"] != nil {
            return "Live check-in is unavailable for this synthetic Card."
        }
        #endif
        let browser = PlanetCardBrowser(interactive: false)
        defer { browser.view.stopLoading() }
        do {
            let deadline = ContinuousClock.now.advanced(by: .seconds(15))
            while browser.view.isLoading || !browser.cardPage(browser.view.url) {
                try Task.checkCancellation()
                if browser.notice != nil || ContinuousClock.now >= deadline {
                    return "Couldn’t open the signed-in HoYoLAB Card. Open Web check-in rewards to check the connection."
                }
                try await Task.sleep(for: .milliseconds(500))
            }
            let reading = try await WebCheckInReading.read(from: browser.view)
            try Task.checkCancellation()
            return "Live status for the currently signed-in HoYoLAB account.\n" + reading.report
                + "\nYour last reviewed saved reading is still available."
        } catch WebCheckInReading.Failure.signIn {
            return "HoYoLAB needs sign-in. Open Web check-in rewards to reconnect."
        } catch is CancellationError {
            return "The live web check-in read was interrupted."
        } catch {
            return "Couldn’t read the current web check-in. Open Web check-in rewards to check the connection."
        }
    }
}

private enum CardError: Error { case noCard, differentPlanet, unavailable, cardChanged }

struct ProviderPage: UIViewRepresentable {
    let browser: PlanetCardBrowser
    func makeUIView(context: Context) -> WKWebView { browser.view }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

/// Refresh one saved Card and let the open view use the committed timeline.
struct RefreshPlanetCardButton: View {
    let journal: DeviceJournal
    let role: PlanetReading.Role
    let changed: ([PlanetReading]) -> Void
    @State private var presenting = false

    var body: some View {
        Button("Refresh Planet Card") { presenting = true }
            .sheet(isPresented: $presenting) {
                PlanetCardSheet(expectedRole: role) { reading in
                    let readings = try await journal.refreshCard(reading, for: role)
                    changed(readings)
                }
            }
    }
}

struct PlanetCardSheet: View {
    var expectedRole: PlanetReading.Role? = nil
    var endBookReading: (() -> Void)? = nil
    let save: (PlanetReading) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var browser = PlanetCardBrowser()
    @State private var reviewed: PlanetReading?
    @State private var busy = false
    @State private var message: String?
    @Environment(\.colorScheme) private var providerScheme
    private var inBook: Bool { endBookReading != nil }
    private let midnight = Color(red: 20 / 255, green: 26 / 255, blue: 72 / 255)

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                stages.padding(.horizontal).padding(.bottom, 12)
                if inBook {
                    HStack(spacing: 0) {
                        providerPane
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                        if let reviewed {
                            reviewPane(reviewed)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Find your planet")
                                    .font(.system(.title2, design: .serif, weight: .semibold))
                                    .accessibilityAddTraits(.isHeader)
                                    .padding(.horizontal)
                                readControls
                                Spacer(minLength: 0)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        }
                    }
                } else if let reviewed {
                    reviewPane(reviewed)
                } else {
                    providerPane
                    readControls
                }
            }
            .background { midnight.ignoresSafeArea(edges: inBook ? [] : .all) }
            .environment(\.colorScheme, .dark)
            .navigationTitle("HoYoLAB Planet Card").navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(midnight, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", action: close) } }
            .alert("Planet Card", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK") { message = nil }
            } message: { Text(message ?? "") }
        }
    }

    private func reviewPane(_ reading: PlanetReading) -> some View {
        // The wide book can sit inside a light UIKit environment. Use the review surface's own value color.
        let valueColor = Color.white.opacity(0.88)
        return VStack(spacing: 0) {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("From the game · Planet Card")
                            .font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                        Text(reading.planetName ?? "Planet \(reading.role.uid)")
                            .font(.system(.title, design: .serif, weight: .semibold))
                            .accessibilityAddTraits(.isHeader)
                    }
                    .padding(.vertical, 6)
                    if let galaxy = reading.galaxyName { PlanetCardFact("Galaxy", value: galaxy, color: valueColor) }
                    PlanetCardFact("Planet UID", value: reading.role.uid, color: valueColor)
                    PlanetCardFact("Region", value: reading.role.server, color: valueColor)
                    PlanetCardFact("Observed", value: reading.observedAt.formatted(), color: valueColor)
                } footer: {
                    Text("This reading is for the planet that was open on the game’s page.")
                }
                .listRowBackground(Color.white.opacity(0.06))
                ProfileActivitySection(activity: reading.activity, valueColor: valueColor)
                    .listRowBackground(Color.white.opacity(0.06))
                if let roster = reading.roster {
                    Section("Residents on this card") {
                        ForEach(roster.names, id: \.self) { name in Text(roster.label(for: name)) }
                    }
                    .listRowBackground(Color.white.opacity(0.06))
                }
                if !reading.counters.isEmpty || reading.emptyCategoryList {
                    Section("Progress on this card") {
                        if reading.emptyCategoryList { Text(OmnidexProgress.emptyListNotice) }
                        ForEach(reading.counters.keys.sorted(), id: \.self) { key in
                            PlanetCardFact(PlanetReading.counterLabel(key),
                                           value: String(reading.counters[key, default: 0]), color: valueColor)
                        }
                    }
                    .listRowBackground(Color.white.opacity(0.06))
                }
            }
            .scrollContentBackground(.hidden)
            footer("Here is what I read. Nothing is kept yet.") {
                Button("Back to card") { reviewed = nil }
                    .buttonStyle(.bordered).tint(.white)
                let keepTitle = inBook ? "Keep on this device" : "Keep on this iPhone"
                Button(busy ? "Keeping…" : keepTitle) {
                    busy = true
                    Task { @MainActor in
                        defer { busy = false }
                        do { try await save(reading); close() }
                        catch DeviceJournal.RefreshError.missingPlanet { message = "This planet was removed while you were reviewing. Close the card and reopen it from the journal home screen." }
                        catch { message = "Couldn’t save the reading. Your card is still open." }
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(OrbitPalette.honey)
                .foregroundStyle(OrbitPalette.honeyInk)
                .accessibilityIdentifier("Save to this device")
            }
        }
        .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 18))
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(.white.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 18))
        .padding(.horizontal, inBook ? 0 : 12)
    }

    private var readControls: some View {
        footer(browser.notice ?? "This is the game’s own page. Sign in there if asked, then open the planet you want to read.") {
            Button("Reopen card") { browser.openCard() }
            Button(busy ? "Reading…" : "Read this card") {
                busy = true
                Task { @MainActor in
                    defer { busy = false }
                    do { reviewed = try await browser.read(expecting: expectedRole) }
                    catch CardError.differentPlanet { message = "This card shows another planet or region. Open the saved planet shown above to refresh it." }
                    catch CardError.noCard { message = "Open the planet you want to save and wait for its card to finish loading." }
                    catch CardError.cardChanged { message = "The open card changed while reading. Review the planet again." }
                    catch { message = "The provider didn’t return progress for this card. Check your sign-in and try again." }
                }
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("Review this card")
        }
    }

    private var providerPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            Label(browser.host, systemImage: "lock")
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
            if let expectedRole {
                Text("Refreshing planet \(expectedRole.uid) · \(expectedRole.server)")
                    .font(.subheadline).padding(8)
            }
            ProviderPage(browser: browser)
                .environment(\.colorScheme, providerScheme)
                .allowsHitTesting(reviewed == nil)
                .accessibilityHidden(reviewed != nil)
        }
        .padding(.horizontal)
    }

    private func close() {
        if let endBookReading { endBookReading() } else { dismiss() }
    }

    private var stages: some View {
        HStack(alignment: .top, spacing: 8) {
            stage("Open your planet", current: reviewed == nil, complete: reviewed != nil)
            stage("Check the reading", current: reviewed != nil, complete: false)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(reviewed == nil ? "Step 1 of 2. Open your planet" : "Step 2 of 2. Check the reading")
    }

    private func stage(_ title: String, current: Bool, complete: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Capsule().fill(current ? OrbitPalette.honey : complete ? Color.green : Color.secondary.opacity(0.3))
                .frame(height: 3)
            Text(title).font(.footnote.weight(current ? .bold : .medium))
                .foregroundStyle(current ? .primary : .secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func footer<Actions: View>(_ guidance: String, @ViewBuilder actions: () -> Actions) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(guidance).font(.footnote).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack { actions() }
                VStack(alignment: .leading) { actions() }
            }
            .controlSize(.large).disabled(busy)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal).padding(.vertical, 12)
        .background(.regularMaterial)
    }
}
