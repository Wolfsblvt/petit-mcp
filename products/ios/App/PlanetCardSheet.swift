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
                    PlanetCardFact(String(localized: "Registered"), value: date.formatted(), color: valueColor)
                }
                if let date = activity.lastLoginAt {
                    PlanetCardFact(String(localized: "Last login"), value: date.formatted(), color: valueColor)
                }
                if let online = activity.onlineAtObservation {
                    PlanetCardFact(String(localized: "When checked"), value: online ? String(localized: "Online") : String(localized: "Offline"), color: valueColor)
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
    private var interactive: Bool
    private var retired = false
    private var reading = false
    private var reusedDocument = false
    private var reviewPermission: OSAllocatedUnfairLock<Bool>?
    private static var retained: PlanetCardBrowser?
    private static var reviewing: PlanetCardBrowser?
    private static var automatic: AutomaticRead?
    private static var clearing = false
    private static var sessionRevision = UUID()

    /// One operation owns the retained document. The permission also reaches the journal's save actor.
    private final class AutomaticRead {
        let browser: PlanetCardBrowser
        let permission = OSAllocatedUnfairLock(initialState: true)
        init(_ browser: PlanetCardBrowser) { self.browser = browser }
    }
    static let page = URL(string: "https://act.hoyolab.com/app/hyg-game-record/index.html")!
    @Published var host = "act.hoyolab.com"
    @Published var notice: String?
    #if targetEnvironment(simulator)
    private static var qualificationFactory: ((Bool) -> PlanetCardBrowser)?
    static private(set) var qualificationStage = "setup"
    private var simulatedDocument = false
    private var fixture: String? {
        guard !simulatedDocument else { return nil }
        return ProcessInfo.processInfo.environment[interactive ? "JOURNAL_TEST_PLANET_CARD" : "JOURNAL_TEST_AUTOMATIC_PLANET_CARD"]
    }
    #endif

    convenience init(interactive: Bool = true) {
        // A detached view still needs a mobile viewport for the provider's displayed card.
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        if #available(iOS 17, *) {
            configuration.preferences.inactiveSchedulingPolicy = .throttle
        }
        self.init(interactive: interactive, configuration: configuration)
        openCard()
    }

    private init(interactive: Bool, configuration: WKWebViewConfiguration) {
        self.interactive = interactive
        view = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: configuration)
        super.init()
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = true
    }

    private static func makeBrowser(interactive: Bool) -> PlanetCardBrowser {
        #if targetEnvironment(simulator)
        if let qualificationFactory { return qualificationFactory(interactive) }
        #endif
        return PlanetCardBrowser(interactive: interactive)
    }

    func openCard() {
        guard !retired, !Self.clearing else { return }
        reusedDocument = false
        notice = nil
        #if targetEnvironment(simulator)
        if fixture != nil {
            host = "Sample Planet Card"
            return
        }
        #endif
        view.load(URLRequest(url: Self.page))
    }

    func reopenReviewCard(allowed: @Sendable () -> Bool) {
        guard allowed() else { return }
        openCard()
    }

    static func reviewBrowser() -> PlanetCardBrowser {
        sessionRevision = UUID()
        // Taking over a busy document could let its suspended script continue on a different account.
        if let automatic {
            automatic.permission.withLock { $0 = false }
            automatic.browser.retire()
            Self.automatic = nil
        }
        reviewing?.retire()
        let browser = retained ?? makeBrowser(interactive: true)
        if retained != nil { browser.reusedDocument = true }
        retained = nil
        browser.interactive = true
        browser.reviewPermission = OSAllocatedUnfairLock(initialState: !clearing)
        reviewing = browser
        if clearing { browser.retire() }
        #if targetEnvironment(simulator)
        if browser.fixture != nil { browser.host = "Sample Planet Card" }
        #endif
        return browser
    }

    func reviewAllowed() -> @Sendable () -> Bool {
        let permission = reviewPermission
        return { permission?.withLock { $0 } == true }
    }

    func finishReview(allowed: @Sendable () -> Bool) {
        guard allowed(), Self.reviewing === self else { return }
        Self.reviewing = nil
        reviewPermission?.withLock { $0 = false }
        if !retired, !Self.clearing, !reading, notice == nil, !view.isLoading, cardPage(view.url) {
            interactive = false
            Self.retained = self
        } else {
            retire()
        }
    }

    private func retire() {
        retired = true
        reviewPermission?.withLock { $0 = false }
        view.stopLoading()
        // Retire the document itself, not just the saved cookie store. Old views cannot reopen it.
        view.navigationDelegate = nil
        view.uiDelegate = nil
        view.loadHTMLString("", baseURL: nil)
    }

    static func beginClearingSession() {
        clearing = true
        sessionRevision = UUID()
        automatic?.permission.withLock { $0 = false }
        automatic?.browser.retire()
        automatic = nil
        retained?.retire()
        retained = nil
        reviewing?.retire()
        reviewing = nil
    }

    static func finishClearingSession() { clearing = false }

    private static func beginRead() throws -> AutomaticRead {
        guard !clearing, reviewing == nil, automatic == nil, !Task.isCancelled else { throw CancellationError() }
        if retained?.notice != nil { retained?.retire(); retained = nil }
        let browser = retained ?? makeBrowser(interactive: false)
        retained = nil
        let read = AutomaticRead(browser)
        automatic = read
        return read
    }

    private static func finishRead(_ read: AutomaticRead, reusable: Bool) {
        read.permission.withLock { $0 = false }
        guard automatic === read else { return }
        automatic = nil
        if reusable, !read.browser.retired { retained = read.browser }
        else { read.browser.retire() }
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
            notice = String(localized: "This way to sign in opens a page outside HoYoLAB and HoYoverse. Choose another one on the sign-in page.")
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
            notice = String(localized: "The card page couldn’t load. Check your connection and open the card again.")
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        self.webView(webView, didFailProvisionalNavigation: navigation, withError: error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        notice = String(localized: "The card page closed. Open the card again to read it.")
    }

    private func cardPage(_ url: URL?) -> Bool {
        providerPage(url) && url?.host == Self.page.host && url?.path == Self.page.path
    }

    private func response(expecting role: PlanetReading.Role?, allowed: (@Sendable () async -> Bool)?) async throws -> String {
        guard !retired, !reading else { throw CancellationError() }
        reading = true
        defer { reading = false }
        if let allowed, !(await allowed()) { throw CancellationError() }
        #if targetEnvironment(simulator)
        if let fixture { return fixture }
        #endif
        guard !view.isLoading, cardPage(view.url),
              let file = Bundle.main.url(forResource: "read-planet-card", withExtension: "js") else { throw CardError.noCard }
        let script = try String(contentsOf: file, encoding: .utf8)
        let expected = role.map { ["uid": $0.uid, "server": $0.server] as Any } ?? NSNull()
        let result = try await ReadingScript.run(script, in: view, arguments: ["expectedRole": expected,
                                                                                "retainedCard": !interactive || reusedDocument], allowed: allowed,
                                                 timeout: .seconds(22))
        if let allowed, !(await allowed()) { throw CancellationError() }
        guard !retired, !view.isLoading, cardPage(view.url) else { throw CardError.cardChanged }
        guard let json = result else { throw CardError.unavailable }
        return json
    }

    func readCheckIn(allowed: @escaping @Sendable () async -> Bool) async throws -> WebCheckInReading {
        guard !retired, !reading else { throw CancellationError() }
        reading = true
        defer { reading = false }
        let result = try await WebCheckInReading.read(from: view, allowed: allowed)
        guard !retired, await allowed() else { throw CancellationError() }
        return result
    }

    func read(expecting role: PlanetReading.Role?, allowed: (@Sendable () async -> Bool)? = nil) async throws -> PlanetReading {
        struct Reply: Decodable { let status: String; let reading: PlanetReading? }
        let json = try await response(expecting: role, allowed: allowed)
        let reply = try JSONDecoder().decode(Reply.self, from: Data(json.utf8))
        if reply.status == "interrupted" { throw CancellationError() }
        if ["no_card", "no_region"].contains(reply.status) { throw CardError.noCard }
        if reply.status == "card_changed" { throw CardError.cardChanged }
        if reply.status == "sign_in_required" { throw CardError.signIn }
        if reply.status == "different_planet" { throw CardError.differentPlanet }
        guard reply.status == "ok", let reading = reply.reading,
              !reading.counters.isEmpty || reading.emptyCategoryList || reading.roster != nil
        else { throw CardError.unavailable }
        guard role == nil || reading.role == role else { throw CardError.differentPlanet }
        return reading
    }

    static var canCheckAutomatically: Bool {
        #if targetEnvironment(simulator)
        if qualificationFactory != nil { return true }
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
                } else {
                    delay = await journal.delayUntilCardCheck(for: role, interval: interval)
                }
            } catch {
                guard !Task.isCancelled else { return }
                if error is CancellationError {
                    // A review or another source operation can temporarily own the document.
                    delay = 5
                } else { update(.failed) }
            }
            do { try await Task.sleep(for: .seconds(delay)) }
            catch { return }
        }
    }

    private static func checkAndSave(for role: PlanetReading.Role, journal: DeviceJournal, generation: UUID,
                                     allowed: @escaping @Sendable () -> Bool = { true }) async throws -> [PlanetReading]? {
        let read: AutomaticRead
        do {
            guard allowed(), !Task.isCancelled, await journal.permitsAutomaticCardRequest(for: role, generation: generation),
                  allowed() else { throw CancellationError() }
            read = try beginRead()
        }
        catch {
            await journal.finishAutomaticCardCheck(for: role, generation: generation, interrupted: true)
            throw error
        }
        let permission = read.permission
        var reusable = true
        defer { finishRead(read, reusable: reusable) }
        do {
            return try await checkAndSave(for: role, journal: journal, generation: generation,
                                          allowed: { allowed() && permission.withLock { $0 } }) { role, permit in
                try await checkAutomatically(for: role, browser: read.browser, allowed: permit)
            }
        } catch CardError.differentPlanet {
            // A different selection is a user decision, not a reason to reopen or choose a planet.
            throw CardError.differentPlanet
        } catch is CancellationError {
            // Navigation that never finished is retried rather than leaving a stalled document behind.
            reusable = !read.browser.view.isLoading && read.browser.notice == nil
            throw CancellationError()
        } catch {
            reusable = false
            throw error
        }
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
    /// Exercise the actual retained browser and connected save/refresh paths with a local synthetic provider document.
    static func qualifySessionContinuity(in journal: DeviceJournal) async throws -> String {
        qualificationStage = "setup"
        guard let role = try await journal.roles().first else { return "Missing fixture Card" }
        let scope = PlayGoalScope(journalID: try await journal.journalID(), role: role)
        let provider = SessionFixture()
        beginClearingSession()
        finishClearingSession()
        qualificationFactory = { interactive in
            provider.opens += 1
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            if #available(iOS 17, *) { config.preferences.inactiveSchedulingPolicy = .throttle }
            config.userContentController.addScriptMessageHandler(provider, contentWorld: .defaultClient, name: "sessionFixture")
            config.userContentController.addUserScript(WKUserScript(source: """
                performance.getEntriesByType = () => ['index', 'role/basicInfo'].map(section => ({name:
                  'https://sg-act-public-api.hoyolab.com/event/game_record_hyg/api/hyg/' + section + '?uid=\(role.uid)&region=\(role.server)'}));
                let observations = 0;
                globalThis.fetch = async input => {
                    const url = new URL(input);
                    const status = await window.webkit.messageHandlers.sessionFixture.postMessage(url.pathname);
                    if (status === 'signedOut') return {ok:false,status:401};
                    const data = url.pathname.endsWith('/index') ? {codex:{list:[{codex_type:3,cur:++observations,total:20}]}}
                        : url.pathname.endsWith('/info') ? {is_sign:true,total_sign_day:4}
                        : {main_land_name:'Session garden',galaxy_name:'Fixture galaxy'};
                    return {ok:true,status:200,json:async()=>({retcode:0,data})};
                };
                """, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
            if provider.opens == 1 {
                config.userContentController.addUserScript(WKUserScript(source: """
                    setTimeout(() => {document.querySelector('.record-page').hidden = false;}, 650);
                    """, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient))
            }
            let browser = PlanetCardBrowser(interactive: interactive, configuration: config)
            browser.simulatedDocument = true
            browser.view.loadSimulatedRequest(URLRequest(url: page), responseHTML: """
                <meta http-equiv="Content-Security-Policy" content="default-src 'none'">
                <main class="record-page" \(provider.opens == 1 ? "hidden" : "")><span class="uid-value">UID：\(role.uid)</span></main>
                """)
            return browser
        }
        defer {
            beginClearingSession()
            finishClearingSession()
            qualificationFactory = nil
        }

        let initial = try await journal.readings(for: role)
        qualificationStage = "initial due Card"
        guard await checkOnceIfDue(role: role, journal: journal, allowed: { true }) == .checked,
              let first = try await journal.latest(for: role), first.observedAt > initial[0].observedAt,
              let document = retained else { return "Initial due check failed" }
        guard await checkOnceIfDue(role: role, journal: journal, allowed: { true }) == nil else { return "Fresh Card checked again before due" }
        let startedRequests = provider.requests
        qualificationStage = "overlapping explicit Card and check-in"
        let explicitTask = Task { @MainActor in await refreshNow(in: scope, includeNames: true) }
        let startedDeadline = ContinuousClock.now.advanced(by: .seconds(5))
        while provider.requests == startedRequests, ContinuousClock.now < startedDeadline, !explicitTask.isCancelled {
            try await Task.sleep(for: .milliseconds(20))
        }
        guard provider.requests > startedRequests, automatic != nil else {
            _ = await explicitTask.value
            return "No overlapping explicit Card request to qualify"
        }
        let checkIn = await checkInNow()
        let explicit = await explicitTask.value
        guard let second = explicit.readings?.first, second.observedAt > first.observedAt,
              second.counters != first.counters, retained === document, provider.opens == 1 else { return "Explicit check did not reuse a fresh Card" }
        guard checkIn.text.contains("4 rewards claimed"), retained === document, provider.opens == 1 else { return "Check-in did not reuse the Card: \(checkIn.text)" }

        let beforeMismatch = try await journal.readings(for: role)
        qualificationStage = "different displayed account"
        let beforeRequests = provider.requests
        _ = try await ReadingScript.run("document.querySelector('.uid-value').textContent = 'UID:9999'; return 'changed';",
                                        in: document.view, arguments: [:], allowed: nil, timeout: .seconds(5))
        let mismatch = await refreshNow(in: scope, includeNames: true)
        guard mismatch.receipt.contains("another planet"), provider.requests == beforeRequests,
              try await journal.readings(for: role) == beforeMismatch, retained === document else { return "Wrong account was not refused" }
        _ = try await ReadingScript.run("document.querySelector('.uid-value').textContent = 'UID:\(role.uid)'; return 'changed';",
                                        in: document.view, arguments: [:], allowed: nil, timeout: .seconds(5))

        provider.signedOut = true
        qualificationStage = "provider refusal and recovery"
        _ = await refreshNow(in: scope, includeNames: true)
        guard retained == nil, try await journal.readings(for: role) == beforeMismatch else { return "Failed session replaced the saved reading" }
        provider.signedOut = false
        guard (await refreshNow(in: scope, includeNames: true)).readings != nil, provider.opens == 2,
              let recovered = retained else { return "Failed document was not reacquired" }

        qualificationStage = "checks switched off"
        let beforeSwitch = try await journal.readings(for: role)
        let requestsBeforeSwitch = provider.requests
        BackgroundReadings.setForegroundCardChecks(false)
        let declined = await refreshNow(in: scope, includeNames: true)
        guard declined.readings == nil, declined.receipt.contains("are off"), provider.requests == requestsBeforeSwitch,
              try await journal.readings(for: role) == beforeSwitch else { return "Switched-off checks still read the Card" }
        BackgroundReadings.setForegroundCardChecks(true)
        provider.onResponse = { BackgroundReadings.setForegroundCardChecks(false) }
        let stopped = await refreshNow(in: scope, includeNames: true)
        guard stopped.readings == nil, stopped.receipt.contains("are off"), provider.requests == requestsBeforeSwitch + 1,
              try await journal.readings(for: role) == beforeSwitch else { return "Switching off mid-read still saved the Card" }
        BackgroundReadings.setForegroundCardChecks(true)

        let beforeClear = try await journal.readings(for: role)
        qualificationStage = "clear during authenticated GET"
        let requestsBeforeClear = provider.requests
        provider.onResponse = {
            beginClearingSession()
            await journal.stopAutomaticCardChecks()
            finishClearingSession()
        }
        _ = await refreshNow(in: scope, includeNames: true)
        guard retained == nil, recovered.retired, provider.requests == requestsBeforeClear + 1,
              try await journal.readings(for: role) == beforeClear else { return "Clear did not retire the in-flight document" }
        _ = await refreshNow(in: scope, includeNames: true)
        guard provider.opens == 2 else { return "Retired Card reopened without review" }

        let review = reviewBrowser()
        qualificationStage = "review and reconnect"
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while review.view.isLoading || !review.cardPage(review.view.url) {
            guard ContinuousClock.now < deadline else { return "Reconnect document did not load" }
            try await Task.sleep(for: .milliseconds(50))
        }
        let permitted = review.reviewAllowed()
        let reading = try await review.read(expecting: role, allowed: { permitted() })
        _ = try await journal.refreshCard(reading, for: role, allowed: permitted)
        review.finishReview(allowed: permitted)
        guard !permitted(), (await refreshNow(in: scope, includeNames: true)).readings != nil,
              retained === review, provider.opens == 3 else { return "Reconnected review did not supply the next automatic read" }
        return "Card session reused for due, explicit and check-in reads; wrong account refused; failed document reacquired; clear retired it; reviewed reconnect reused."
    }

    @MainActor private final class SessionFixture: NSObject, WKScriptMessageHandlerWithReply {
        var opens = 0
        var requests = 0
        var signedOut = false
        var onResponse: (@MainActor () async -> Void)?

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                                   replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
            requests += 1
            let action = onResponse
            onResponse = nil
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(150))
                await action?()
                replyHandler(signedOut ? "signedOut" : "ok", nil)
            }
        }
    }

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
            let result: String?
            do { result = try await ReadingScript.run(script, in: browser, arguments: ["expectedRole": expected], allowed: permit) }
            catch is CancellationError { status = "native interruption"; throw CancellationError() }
            guard let json = result else { throw CardError.unavailable }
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
        guard requests == 1, ["interrupted", "native interruption"].contains(cancelledStatus), before == after, otherStillAdmitted, !cancelledStillAdmitted else {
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
        struct Reply: Decodable { let status: String }
        let interrupted: Bool
        do {
            let result = try await ReadingScript.run(provider + "\n" + String(contentsOf: file, encoding: .utf8), in: browser,
                                                     arguments: ["expectedRole": ["uid": role.uid, "server": role.server]], allowed: permit)
            guard let json = result else { return false }
            interrupted = try JSONDecoder().decode(Reply.self, from: Data(json.utf8)).status == "interrupted"
        } catch is CancellationError { interrupted = true }
        let retiredSave = try await journal.saveAutomaticCard(saved, for: role, generation: generation)
        let refused = try await journal.beginAutomaticCardCheck(for: role, interval: 900, force: true)
        let stillPermitted = await permit()
        let after = try await journal.readings(for: role)
        return interrupted && retirement.requests == 1 && retiredSave == nil
            && refused == nil && !stillPermitted && before == after
    }

    private static func fixtureBrowser(for role: PlanetReading.Role, retirement: CardRetirementFixture) async throws -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        if #available(iOS 17, *) { configuration.preferences.inactiveSchedulingPolicy = .throttle }
        configuration.userContentController.addScriptMessageHandler(retirement, contentWorld: .defaultClient, name: "fixtureResponse")
        let browser = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: configuration)
        browser.loadSimulatedRequest(URLRequest(url: page), responseHTML: """
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'">
            <main class="record-page"><span class="uid-value">UID：\(role.uid)</span></main>
            """)
        // Ten seconds were too short for a slow test machine now and then.
        for _ in 0..<600 {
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
            case .checked: String(localized: "Planet Card checked. See the saved reading date for its age.")
            case .differentPlanet: String(localized: "HoYoLAB showed a different planet or region. Open the Planet Card to select yours.")
            case .incomplete: String(localized: "No complete Planet Card came back. Open the Planet Card to check the connection.")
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
        guard !sample, let saved = try? await DeviceJournal.connectedCards.connectedReadings(in: scope, limit: 1),
              !saved.isEmpty else { return nil }
        return { await refreshNow(in: scope, includeNames: includeNames) }
    }

    private static func refreshNow(in scope: PlayGoalScope, includeNames: Bool) async -> LocalPlanetSession.CardRefreshResult {
        let journal = DeviceJournal.connectedCards
        guard let role = scope.role, canCheckAutomatically else {
            return .init(receipt: String(localized: "Live Card refresh is unavailable in this journal."))
        }
        // Capture the player's choice for this request. Turning checks off mid-read also refuses the save.
        let allowed = BackgroundReadings.currentVisitPermission()
        let switchedOff = String(localized: "Card checks while using Dear Planet are off. Use the saved reading or tap Refresh Planet Card to check it yourself.")
        guard allowed() else { return .init(receipt: switchedOff) }
        do {
            guard let saved = try await journal.connectedReadings(in: scope, limit: 1), !saved.isEmpty else {
                return .init(receipt: String(localized: "This Card is no longer connected to the selected journal."))
            }
            guard let generation = try await journal.beginAutomaticCardCheck(for: role, interval: 15 * 60, force: true) else {
                return .init(receipt: String(localized: "A Card check may already be running, or live checks may be off. Try again shortly or tap Refresh Planet Card to check it yourself."))
            }
            guard let updated = try await checkAndSave(for: role, journal: journal, generation: generation, allowed: allowed),
                  let latest = updated.first else {
                return .init(receipt: String(localized: "The Card connection changed during the check. Use the last saved reading or tap Refresh Planet Card to review the connection."))
            }
            let time = AdviceLanguage.player.stamp(latest.observedAt)
            return .init(receipt: String(localized: "Card checked. Latest saved reading: \(latest.observedAt.ISO8601Format()). The planet operations now use these readings.", locale: PlayerLanguage.locale),
                         readings: includeNames ? updated : updated.map(\.withoutProfileNames),
                         displayReceipt: String(localized: "Planet Card checked and saved · \(time). You can still open earlier readings."))
        } catch CardError.differentPlanet {
            return .init(receipt: String(localized: "HoYoLAB shows another planet or region. Tap Refresh Planet Card and open the planet for this journal on the game page."))
        } catch {
            guard allowed() else { return .init(receipt: switchedOff) }
            return .init(receipt: String(localized: "Couldn’t read this Card right now. Tap Refresh Planet Card to check your sign-in. You can still use the saved readings."))
        }
    }

    /// Wait for HoYoLAB to display its usual card. Account or planet selection stays visible and manual.
    private static func checkAutomatically(for role: PlanetReading.Role, browser: PlanetCardBrowser,
                                           allowed: @escaping @Sendable () async -> Bool) async throws -> PlanetReading {
        guard await allowed() else { throw CancellationError() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(60))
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
    static func checkInAction(in scope: PlayGoalScope, sample: Bool) -> (@Sendable () async -> (text: String, display: String))? {
        guard scope == .personal, !sample else { return nil }
        return { await Self.checkInNow() }
    }

    private static func checkInNow() async -> (text: String, display: String) {
        let interrupted = ("The live web check-in read was interrupted.",
                           String(localized: "The live web check-in read was interrupted."))
        #if targetEnvironment(simulator)
        if qualificationFactory == nil, ProcessInfo.processInfo.environment["JOURNAL_TEST_PLANET_CARD"] != nil {
            return ("Live check-in is unavailable for this sample Card.",
                    String(localized: "Live check-in is unavailable for this sample Card."))
        }
        #endif
        // A status request during a Card read can use the document as soon as the read finishes.
        // A review or clear during that wait retires this request instead of initiating a new sign-in.
        let revision = sessionRevision
        let waitDeadline = ContinuousClock.now.advanced(by: .seconds(30))
        while automatic != nil, reviewing == nil, !clearing, sessionRevision == revision,
              ContinuousClock.now < waitDeadline {
            do { try await Task.sleep(for: .milliseconds(250)) }
            catch { return interrupted }
        }
        guard sessionRevision == revision, let read = try? beginRead() else {
            return ("The Card is being checked, reviewed or disconnected. Try web check-in again shortly.",
                    String(localized: "The Card is being checked, reviewed or disconnected. Try web check-in again shortly."))
        }
        let browser = read.browser
        let permission = read.permission
        let allowed: @Sendable () async -> Bool = { permission.withLock { $0 } }
        var reusable = false
        defer { finishRead(read, reusable: reusable) }
        do {
            let deadline = ContinuousClock.now.advanced(by: .seconds(60))
            while browser.view.isLoading || !browser.cardPage(browser.view.url) {
                try Task.checkCancellation()
                guard await allowed() else { throw CancellationError() }
                if browser.notice != nil || ContinuousClock.now >= deadline {
                    return ("Couldn’t open the signed-in HoYoLAB Card. Open Web check-in rewards to check the connection.",
                            String(localized: "Couldn’t open the signed-in HoYoLAB Card. Open Web check-in rewards to check the connection."))
                }
                try await Task.sleep(for: .milliseconds(500))
            }
            let reading = try await withTaskCancellationHandler {
                try await browser.readCheckIn(allowed: allowed)
            } onCancel: { permission.withLock { $0 = false } }
            try Task.checkCancellation()
            guard await allowed() else { throw CancellationError() }
            reusable = true
            return ("Live status for the currently signed-in HoYoLAB account.\n" + reading.report
                    + "\nYour last reviewed saved reading is still available.",
                    String(localized: "Live status for the currently signed-in HoYoLAB account.") + "\n" + reading.playerReport
                    + "\n" + String(localized: "Your last reviewed saved reading is still available."))
        } catch WebCheckInReading.Failure.signIn {
            return ("HoYoLAB needs sign-in. Open Web check-in rewards to reconnect.",
                    String(localized: "HoYoLAB needs sign-in. Open Web check-in rewards to reconnect."))
        } catch is CancellationError {
            return interrupted
        } catch {
            return ("Couldn’t read the current web check-in. Open Web check-in rewards to check the connection.",
                    String(localized: "Couldn’t read the current web check-in. Open Web check-in rewards to check the connection."))
        }
    }
}

private enum CardError: Error { case noCard, differentPlanet, unavailable, cardChanged, signIn }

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
                PlanetCardSheet(expectedRole: role) { reading, allowed in
                    let readings = try await journal.refreshCard(reading, for: role, allowed: allowed)
                    changed(readings)
                }
            }
    }
}

struct PlanetCardSheet: View {
    var expectedRole: PlanetReading.Role? = nil
    var endBookReading: (() -> Void)? = nil
    let save: (PlanetReading, @Sendable () -> Bool) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var browser = PlanetCardBrowser.reviewBrowser()
    @State private var permission: (@Sendable () -> Bool)?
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
            .barStays()
            .toolbarBackground(midnight, for: .navigationBar)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", action: close) } }
            .alert("Planet Card", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK") { message = nil }
            } message: { Text(message ?? "") }
        }
        .onAppear { if permission == nil { permission = browser.reviewAllowed() } }
        .onDisappear { if let permission { browser.finishReview(allowed: permission) } }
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
                        Text(reading.planetName ?? String(localized: "Planet \(reading.role.uid)", locale: PlayerLanguage.locale))
                            .font(.system(.title, design: .serif, weight: .semibold))
                            .accessibilityAddTraits(.isHeader)
                    }
                    .padding(.vertical, 6)
                    if let galaxy = reading.galaxyName { PlanetCardFact(String(localized: "Galaxy"), value: galaxy, color: valueColor) }
                    PlanetCardFact(String(localized: "Planet UID"), value: reading.role.uid, color: valueColor)
                    PlanetCardFact(String(localized: "Region"), value: reading.role.serverTitle, color: valueColor)
                    PlanetCardFact(String(localized: "Observed"), value: reading.observedAt.formatted(), color: valueColor)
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
                        if reading.emptyCategoryList { Text(String(localized: "This reading returned an empty category list. Check the Omnidex in game before choosing a collection.")) }
                        ForEach(reading.counters.keys.sorted(), id: \.self) { key in
                            PlanetCardFact(PlanetReading.displayCounterLabel(key),
                                           value: String(reading.counters[key, default: 0]), color: valueColor)
                        }
                    }
                    .listRowBackground(Color.white.opacity(0.06))
                }
            }
            .scrollContentBackground(.hidden)
            footer(String(localized: "Here is what I read. Nothing is kept yet. A newly connected Card stays current during use. Change this in Reading refresh settings; background checks are separate.")) {
                Button("Back to card") { reviewed = nil }
                    .buttonStyle(.bordered).tint(.white)
                let keepTitle = inBook ? String(localized: "Keep on this device") : String(localized: "Keep on this iPhone")
                Button(busy ? String(localized: "Keeping…") : keepTitle) {
                    busy = true
                    Task { @MainActor in
                        defer { busy = false }
                        do {
                            guard let permission else { throw CancellationError() }
                            try await save(reading, permission)
                            guard permission() else { throw CancellationError() }
                            BackgroundReadings.enableForegroundCardAfterReview()
                            close()
                        }
                        catch is CancellationError { message = String(localized: "This connection changed. Close the card and reopen it to read again.") }
                        catch DeviceJournal.RefreshError.missingPlanet { message = String(localized: "This planet was removed while you were reviewing. Close the card and reopen it from the journal home screen.") }
                        catch { message = String(localized: "Couldn’t save the reading. Your card is still open.") }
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
        footer(browser.notice ?? String(localized: "This is the game’s own page. Sign in there if asked, then open the planet you want to read.")) {
            Button("Reopen card") { if let permission { browser.reopenReviewCard(allowed: permission) } }
            Button(busy ? String(localized: "Reading…") : String(localized: "Read this card")) {
                busy = true
                Task { @MainActor in
                    defer { busy = false }
                    do {
                        guard let permission else { throw CancellationError() }
                        reviewed = try await browser.read(expecting: expectedRole, allowed: { permission() })
                    }
                    catch is CancellationError { message = String(localized: "This connection changed. Close the card and reopen it to read again.") }
                    catch CardError.differentPlanet { message = String(localized: "This card shows another planet or region. Open the saved planet shown above to refresh it.") }
                    catch CardError.noCard { message = String(localized: "Open the planet you want to save and wait for its card to finish loading.") }
                    catch CardError.cardChanged { message = String(localized: "The open card changed while reading. Review the planet again.") }
                    catch { message = String(localized: "The card page didn’t show any progress. Check your sign-in and try again.") }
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
                Text("Refreshing planet \(expectedRole.uid) · \(expectedRole.serverTitle)")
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
            stage(String(localized: "Open your planet"), current: reviewed == nil, complete: reviewed != nil)
            stage(String(localized: "Check the reading"), current: reviewed != nil, complete: false)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(reviewed == nil ? String(localized: "Step 1 of 2. Open your planet") : String(localized: "Step 2 of 2. Check the reading"))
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
