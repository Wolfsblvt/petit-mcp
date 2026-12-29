import Foundation
import WebKit
@testable import PlanetCore
import PlanetTools
import XCTest

private final class RewardPage: URLProtocol, @unchecked Sendable {
    static let calendar = """
    {"retcode":0,"data":{"biz":"hyg","month":3,"awards":[
        {"name":"Plum","cnt":2},{"name":"Tea","cnt":1},{"name":"Plum","cnt":2}]}}
    """

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, request.httpMethod == "GET",
              url.absoluteString == "https://sg-act-public-api.hoyolab.com/event/luna/hyg/os/home?act_id=e202611201450041&lang=en-us",
              request.value(forHTTPHeaderField: "x-rpc-signgame") == "hyg",
              request.value(forHTTPHeaderField: "Cookie") == nil, request.httpBody == nil else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.calendar.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class WebCheckInTests: XCTestCase {
    @MainActor private func accountPage(_ response: String, path: String = "/app/hyg-game-record/index.html") async throws -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let provider = """
            window.fetch = async (target, options) => {
                if (target !== 'https://sg-act-public-api.hoyolab.com/event/luna/hyg/os/info?act_id=e202611201450041&lang=en-us' ||
                    options.method !== 'GET' || options.body || options.credentials !== 'include' ||
                    options.headers['x-rpc-signgame'] !== 'hyg' || options.redirect !== 'error')
                    throw new Error('Unexpected request');
                return {ok:true, status:200, json:async () => (\(response))};
            };
            """
        config.userContentController.addUserScript(WKUserScript(source: provider, injectionTime: .atDocumentStart,
                                                                forMainFrameOnly: true, in: .defaultClient))
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 800), configuration: config)
        let url = try XCTUnwrap(URL(string: "https://act.hoyolab.com" + path))
        web.loadSimulatedRequest(URLRequest(url: url), responseHTML: "<main>Fixture</main>")
        for _ in 0..<200 {
            if web.url == url && !web.isLoading { return web }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw URLError(.timedOut)
    }

    func testImportPreviewsOnlyTheAccountReadingAndKeepsItsOriginalDate() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("status.json")
        let packet = directory.appendingPathComponent("readings.json")
        let journal = WebCheckInJournal(file: file)
        let original = WebCheckInReading(checkedIn: true, daysClaimed: 3, observedAt: .now)
        try await journal.save(original)
        let first = try Data(contentsOf: file)
        for version in [3, 4] {
            let json = #"""
            {"format":"petit-readings-v\#(version)","exported_at":"2026-03-12T13:00:00Z",
             "observations":[{"role":{"uid":"unrelated-player"}}],"markets":{},"home_price_history":[],
             "web_check_in":{"observed_at":"2026-03-10T11:15:00.123456+00:00","checked_in":false,"days_claimed":0}}
            """#
            try Data(json.utf8).write(to: packet)
            let preview = try await journal.previewImport(packet)
            XCTAssertEqual(try Data(contentsOf: file), first)
            XCTAssertEqual(preview.observedAt, PlanetReading.instant("2026-03-10T12:15:00.123456+01:00"))
            XCTAssertTrue(preview.fromFile)
            XCTAssertFalse(preview.checkedIn)
            XCTAssertEqual(preview.daysClaimed, 0)
            if version == 4 { try await journal.save(preview) }
        }
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("unrelated-player"))
        let reopened = WebCheckInJournal(file: file)
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), checkIn: reopened)
        let answer = try await session.answer("get_saved_web_check_in")
        let coverage = try await session.answer("get_reading_coverage")
        await session.close()
        XCTAssertTrue(answer.contains("Imported HoYoLAB web event · 2026-03-10T11:15:00Z"), answer)
        XCTAssertTrue(answer.contains("Not checked in at that reading · 0 rewards claimed"))
        XCTAssertTrue(coverage.contains("Imported from Files"))
    }

    func testInvalidCheckInFilesLeaveTheSavedStatusAlone() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("status.json")
        let packet = directory.appendingPathComponent("readings.json")
        let journal = WebCheckInJournal(file: file)
        try await journal.save(.init(checkedIn: true, daysClaimed: 2, observedAt: .now))
        let before = try Data(contentsOf: file)
        let valid = #"{"format":"petit-readings-v3","web_check_in":{"observed_at":"2026-03-10T11:00:00Z","checked_in":true,"days_claimed":1}}"#
        for bad in [#"{"format":"petit-readings-v1","observations":[]}"#,
                    valid.replacingOccurrences(of: "petit-readings-v3", with: "petit-player-v7"),
                    valid.replacingOccurrences(of: "true", with: "1"),
                    valid.replacingOccurrences(of: "2026-", with: "2999-"),
                    valid.replacingOccurrences(of: "11:00:00Z", with: "11:00:00"),
                    valid.replacingOccurrences(of: ":1}", with: ":-1}")] {
            try Data(bad.utf8).write(to: packet)
            do {
                _ = try await journal.previewImport(packet)
                XCTFail("Accepted invalid check-in: \(bad)")
            } catch is DecodingError {} catch is URLError {}
            XCTAssertEqual(try Data(contentsOf: file), before)
        }
    }

    @MainActor func testReadOnlyAccountStatusIsReviewedSavedAndForgotten() async throws {
        let web = try await accountPage("{retcode:0,data:{is_sign:false,total_sign_day:0,uid:'private-id'}}")
        let reading = try await WebCheckInReading.read(from: web)
        XCTAssertFalse(reading.checkedIn)
        XCTAssertEqual(reading.daysClaimed, 0)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("status.json")
        let journal = WebCheckInJournal(file: file)
        try await journal.save(reading)
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("private-id"))
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(),
                                                        checkIn: WebCheckInJournal(file: file))
        let answer = try await session.answer("get_saved_web_check_in")
        let coverage = try await session.answer("get_reading_coverage")
        XCTAssertTrue(coverage.contains("HoYoLAB web check-in · " + reading.observedAt.ISO8601Format()))
        XCTAssertFalse(coverage.contains("rewards claimed"))
        XCTAssertTrue(answer.contains("Not checked in at that reading · 0 rewards claimed"), answer)
        try await journal.clear()
        let empty = try await session.answer("get_saved_web_check_in")
        let cleared = try await session.answer("get_reading_coverage")
        XCTAssertTrue(cleared.contains("No saved account reading"))
        XCTAssertTrue(empty.contains("No saved account reading"), empty)
        await session.close()
        try await journal.clear()
    }

    @MainActor func testWrongPageSignedOutAndMalformedStatusLeaveNoReading() async throws {
        let signedOut = try await accountPage("{retcode:-100}")
        do {
            _ = try await WebCheckInReading.read(from: signedOut)
            XCTFail("Guest page returned account status")
        } catch WebCheckInReading.Failure.signIn { }
        let invalid = try await accountPage("{retcode:0,data:{is_sign:1,total_sign_day:2}}")
        let outside = try await accountPage("{retcode:0,data:{is_sign:true,total_sign_day:1}}", path: "/unrelated")
        for web in [invalid, outside] {
            do {
                _ = try await WebCheckInReading.read(from: web)
                XCTFail("Unsupported status produced a reading")
            } catch WebCheckInReading.Failure.unavailable { }
        }
    }

    @MainActor func testLiveAccountQuestionReturnsCurrentStatusWithoutReplacingReviewedReading() async throws {
        let web = try await accountPage("{retcode:0,data:{is_sign:true,total_sign_day:8,uid:'private-id'}}")
        let current = try await WebCheckInReading.read(from: web)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = WebCheckInJournal(file: directory.appendingPathComponent("status.json"))
        let previous = WebCheckInReading(checkedIn: false, daysClaimed: 7, observedAt: .now.addingTimeInterval(-3600))
        try await journal.save(previous)
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(),
                                                        checkIn: journal, checkInRefresh: { (current.report, current.playerReport) })
        let tools = try await session.catalogue()
        XCTAssertTrue(tools.contains("check_web_check_in_now"))
        XCTAssertFalse(tools.questions.contains { $0.id == "check_web_check_in_now" })
        let live = try await tools.perform("check_web_check_in_now", argumentsJSON: "{}")
        XCTAssertTrue(live.contains("Checked in at that reading · 8 rewards claimed"), live)
        XCTAssertFalse(live.contains("private-id"))
        let saved = try await journal.read()
        XCTAssertEqual(saved, previous)
        let historical = try await session.answer("get_saved_web_check_in")
        XCTAssertTrue(historical.contains("Not checked in at that reading · 7 rewards claimed"), historical)
        await session.close()
    }

    func testSavedCountOnlyAdvancesAMatchingCalendarAndManualCountWins() throws {
        let date = try XCTUnwrap(PlanetReading.instant("2026-03-14T12:00:00Z"))
        let calendar = try WebCheckIn.decode(Data(RewardPage.calendar.utf8), at: date)
        let saved = WebCheckInReading(checkedIn: true, daysClaimed: 1, observedAt: date.addingTimeInterval(-3600))
        let answer = calendar.report(daysClaimed: nil, saved: saved)
        XCTAssertTrue(answer.contains("Checked in at that reading"))
        XCTAssertTrue(answer.contains("Next in sequence · Claim 2 · 1 × Tea"))
        XCTAssertTrue(calendar.report(daysClaimed: 2, saved: saved).contains("Claim 3 · 2 × Plum"))
        XCTAssertFalse(calendar.report(daysClaimed: 2, saved: saved).contains("Checked in at that reading"))
        for time in ["2026-03-01T01:00:00Z", "2025-03-10T12:00:00Z", "2026-03-15T12:00:00Z"] {
            let other = WebCheckInReading(checkedIn: false, daysClaimed: 1, observedAt: try XCTUnwrap(PlanetReading.instant(time)))
            XCTAssertFalse(calendar.report(daysClaimed: nil, saved: other).contains("Next in sequence"))
        }
    }

    func testSampleAndPlanetPlansHaveNoAccountTool() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = WebCheckInJournal(file: directory.appendingPathComponent("check-in.json"))
        let checkInTime = try XCTUnwrap(PlanetReading.instant("2026-03-10T11:15:00Z"))
        try await journal.save(.init(checkedIn: true, daysClaimed: 3, observedAt: checkInTime))
        let role = PlanetReading.Role(uid: "7", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        for (plan, sample) in [(scope, false), (PlayGoalScope.personal, true)] {
            let session = try await LocalPlanetSession.open(in: plan, readings: [], goals: PlayGoalJournal(),
                                                            samplePrices: sample, checkIn: journal,
                                                            checkInRefresh: { ("Live account status", "Live account status") })
            let catalogue = try await session.catalogue()
            XCTAssertFalse(catalogue.contains("get_saved_web_check_in"))
            XCTAssertFalse(catalogue.contains("check_web_check_in_now"))
            let dates = try await session.answer("get_reading_coverage")
            XCTAssertFalse(dates.contains(checkInTime.ISO8601Format()), dates)
            XCTAssertFalse(dates.contains("HoYoLAB web check-in"), dates)
            await session.close()
        }
    }

    func testSequencePreservesRepeatsAndNeverGuessesToday() throws {
        let calendar = try WebCheckIn.decode(Data(RewardPage.calendar.utf8), at: .now)
        XCTAssertEqual(calendar.month, 3)
        XCTAssertEqual(calendar.rewardLines, ["Claim 1 · 2 × Plum", "Claim 2 · 1 × Tea", "Claim 3 · 2 × Plum"])
        XCTAssertTrue(calendar.next(after: 0).hasSuffix("Claim 1 · 2 × Plum"))
        XCTAssertTrue(calendar.next(after: 3).contains("covers all 3"))
        XCTAssertTrue(calendar.next(after: 4).contains("0 to 3"))
        XCTAssertFalse(calendar.report(daysClaimed: nil).contains("Next in sequence"))
        XCTAssertEqual(calendar.rewardNames, ["Plum", "Tea"])
        XCTAssertEqual(calendar.next(after: nil, reward: "Plum"), "First appearance · Claim 1 · 2 × Plum")
        XCTAssertEqual(calendar.next(after: 1, reward: "plum"), "2 more check-ins · Claim 3 · 2 × Plum")
        XCTAssertEqual(calendar.next(after: 2, reward: "Plum"), "Next in sequence · Claim 3 · 2 × Plum")
        XCTAssertEqual(calendar.next(after: 2, reward: "Tea"), "No more Tea in this sequence.")
        XCTAssertEqual(calendar.next(after: 0, reward: "Rice"), "No match for Rice in this sequence.")
    }

    func testInvalidRewardCannotShiftLaterClaimNumbers() {
        for (old, new) in [("hyg", "other"), (#""month":3"#, #""month":15"#),
                           (#""cnt":1"#, #""cnt":0"#), (#""retcode":0"#, #""retcode":-1"#)] {
            let broken = RewardPage.calendar.replacingOccurrences(of: old, with: new)
            XCTAssertThrowsError(try WebCheckIn.decode(Data(broken.utf8), at: .now))
        }
    }

    func testGuideChatComparesTheCountLocallyWithThePublicSequence() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RewardPage.self]
        let session = try await LocalPlanetSession.openGuides(webSession: URLSession(configuration: config))
        let tools = try await session.catalogue()
        let id = "get_web_check_in_calendar"
        XCTAssertFalse(tools.contains("get_saved_web_check_in"))
        XCTAssertFalse(tools.contains("check_web_check_in_now"))
        XCTAssertTrue(tools.contains(id))
        XCTAssertFalse(tools.questions.contains { $0.id == id })
        let list = try await tools.perform(id, argumentsJSON: "{}")
        let answer = try await tools.perform(id, argumentsJSON: #"{"days_claimed":1}"#)
        let plum = try await tools.perform(id, argumentsJSON: #"{"days_claimed":1,"reward":"Plum"}"#)
        let empty = try? await tools.perform(id, argumentsJSON: #"{"reward":" "}"#)
        let invalid = try? await tools.perform(id, argumentsJSON: #"{"days_claimed":-1}"#)
        await session.close()
        XCTAssertTrue(plum.contains("2 more check-ins · Claim 3 · 2 × Plum"), plum)
        XCTAssertNil(empty)
        XCTAssertNil(invalid)
        XCTAssertFalse(list.contains("Next in sequence"))
        XCTAssertTrue(answer.contains("Next in sequence · Claim 2 · 1 × Tea"), answer)
        XCTAssertTrue(answer.contains("Today’s claim status and in-game daily tasks are unknown."))
    }
}
