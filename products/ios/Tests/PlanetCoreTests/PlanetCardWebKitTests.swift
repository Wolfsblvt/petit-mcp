import Foundation
import WebKit
import XCTest
import PlanetCore
import PlanetTools

final class PlanetCardWebKitTests: XCTestCase {
    @MainActor
    func testUnansweredWebKitReadSettlesOnRevocationAndTimeout() async throws {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let browser = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 800), configuration: config)
        let address = try XCTUnwrap(URL(string: "https://act.hoyolab.com/app/hyg-game-record/index.html"))
        browser.loadSimulatedRequest(URLRequest(url: address), responseHTML: "<main>Fixture</main>")
        for _ in 0..<200 {
            if browser.url == address && !browser.isLoading { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(browser.url, address)
        XCTAssertFalse(browser.isLoading)
        let permit = ReadPermit()
        let pending = Task { @MainActor in
            try await ReadingScript.run("globalThis.pendingRead = new Promise(() => {}); return await globalThis.pendingRead;", in: browser, arguments: [:],
                                        allowed: { permit.allowed }, timeout: .seconds(3))
        }
        try await Task.sleep(for: .milliseconds(350))
        permit.allowed = false
        do {
            _ = try await pending.value
            XCTFail("Revoked read unexpectedly returned")
        } catch is CancellationError { }
        do {
            _ = try await ReadingScript.run("globalThis.pendingRead = new Promise(() => {}); return await globalThis.pendingRead;", in: browser, arguments: [:],
                                            allowed: nil, timeout: .milliseconds(500))
            XCTFail("Unanswered read did not time out")
        } catch ReadingScript.Failure.timedOut { }
        let next = try await ReadingScript.run("return 'next reading';", in: browser, arguments: [:], allowed: nil,
                                               timeout: .seconds(2))
        XCTAssertEqual(next, "next reading")
    }

    @MainActor private final class ReadPermit { var allowed = true }

    /// Exercise the bundled reader in WebKit's isolated world, then save exactly what came across the bridge.
    @MainActor
    func testReviewedCardSurvivesReopeningTheJournal() async throws {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let browser = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 800), configuration: config)
        let address = try XCTUnwrap(URL(string: "https://act.hoyolab.com/app/hyg-game-record/index.html"))
        browser.loadSimulatedRequest(URLRequest(url: address), responseHTML: """
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'">
            <main class="record-page"><span class="uid-value">UID：100000001</span></main>
            """)
        for _ in 0..<200 {
            if browser.url == address && !browser.isLoading { break }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(browser.url, address)
        XCTAssertFalse(browser.isLoading)

        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let reader = try String(contentsOf: root.appendingPathComponent("App/read-planet-card.js"), encoding: .utf8)
        // Only the provider transport is simulated. The DOM, origin, content world, bridge and storage are real.
        let provider = """
            const performance = {getEntriesByType: () => ['index', 'role/basicInfo'].map(section => ({name:
              'https://sg-act-public-api.hoyolab.com/event/game_record_hyg/api/hyg/' + section + '?uid=100000001&region=test_region'}))};
            const fetch = async url => ({ok: true, json: async () => ({retcode: 0,
              data: url.pathname.endsWith('/index') ? {codex: {list: [{codex_type: 3, cur: 7, total: 8}]}}
                : {main_land_name: 'Pebble', galaxy_name: 'Little Dipper', register_time: 1700000000, last_login_time: '1700000300', is_online: false}})});

            """
        struct Reply: Decodable { let status: String; let reading: PlanetReading? }
        @MainActor
        func read(expecting expected: Any, allowed: (@Sendable () async -> Bool)? = nil) async throws -> Reply {
            let raw = try await ReadingScript.run(provider + reader, in: browser, arguments: ["expectedRole": expected],
                                                  allowed: allowed)
            let text = try XCTUnwrap(raw)
            return try JSONDecoder().decode(Reply.self, from: Data(text.utf8))
        }
        let initial = try await read(expecting: NSNull())
        XCTAssertEqual(initial.status, "ok")
        let rejected = try await read(expecting: ["uid": "100000001", "server": "another_region"])
        XCTAssertEqual(rejected.status, "different_planet")
        XCTAssertNil(rejected.reading)
        let reply = try await read(expecting: ["uid": "100000001", "server": "test_region"], allowed: { true })
        XCTAssertEqual(reply.status, "ok")
        let reading = try XCTUnwrap(reply.reading)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let account = UUID()
        try PlanetHistory(accountID: account, directory: directory).remember(reading)
        let reopened = try PlanetHistory(accountID: account, directory: directory)
        let role = PlanetReading.Role(uid: "100000001", server: "test_region")
        let saved = try reopened.readings(for: role)
        XCTAssertEqual(saved.first?.activity.onlineAtObservation, false)
        XCTAssertEqual(saved.first?.planetName, "Pebble")
        XCTAssertEqual(saved.first?.galaxyName, "Little Dipper")
        XCTAssertEqual(saved.first?.activity.registeredAt, Date(timeIntervalSince1970: 1700000000))
        XCTAssertEqual(saved.first?.activity.lastLoginAt, Date(timeIntervalSince1970: 1700000300))
        XCTAssertEqual(saved.first?.counters, ["omnidex.categories.dishes.collected": 7, "omnidex.categories.dishes.total": 8])

        let goals = PlayGoalJournal()
        try await goals.save(PlayGoal(title: "Water seedlings", minutes: 10), in: .init(journalID: reopened.accountID, role: role))
        try await goals.save(PlayGoal(title: "Device-only errand"), in: .personal)
        let session = try await LocalPlanetSession.open(for: role, readings: saved, goals: goals, journalID: reopened.accountID)
        let answer = try await session.answer("plan_play_session", availableMinutes: 15)
        let profile = try await session.answer("latest_planet_reading")
        await session.close()
        XCTAssertTrue(profile.contains("Planet: Pebble"))
        XCTAssertTrue(profile.contains("Galaxy: Little Dipper"))
        let filtered = try await LocalPlanetSession.open(for: role, readings: saved.map(\.withoutProfileNames),
                                                         goals: goals, journalID: reopened.accountID)
        let redacted = try await filtered.answer("latest_planet_reading")
        await filtered.close()
        XCTAssertFalse(redacted.contains("Pebble"))
        XCTAssertFalse(redacted.contains("Little Dipper"))
        XCTAssertTrue(redacted.contains("Last login reported"))
        XCTAssertTrue(profile.contains("Last login reported: 2023-11-14T22:18:20Z"), profile)
        XCTAssertTrue(profile.contains("At observation only: offline. Current status unknown."))
        XCTAssertFalse(answer.contains("Last login"))
        XCTAssertTrue(answer.contains("Water seedlings"))
        XCTAssertTrue(answer.contains("5 min left"))
        XCTAssertTrue(answer.contains("7 of 8"))
        XCTAssertFalse(answer.contains("Device-only errand"))
    }
}
