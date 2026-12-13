import Foundation
@testable import PlanetCore
import PlanetTools
import XCTest

private final class RewardPage: URLProtocol, @unchecked Sendable {
    static let calendar = """
    {"retcode":0,"data":{"biz":"hyg","month":3,"awards":[
        {"name":"Pear","cnt":2},{"name":"Tea","cnt":1},{"name":"Pear","cnt":2}]}}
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
    func testSequencePreservesRepeatsAndNeverGuessesToday() throws {
        let calendar = try WebCheckIn.decode(Data(RewardPage.calendar.utf8), at: .now)
        XCTAssertEqual(calendar.month, 3)
        XCTAssertEqual(calendar.rewardLines, ["Claim 1 · 2 × Pear", "Claim 2 · 1 × Tea", "Claim 3 · 2 × Pear"])
        XCTAssertTrue(calendar.next(after: 0).hasSuffix("Claim 1 · 2 × Pear"))
        XCTAssertTrue(calendar.next(after: 3).contains("covers all 3"))
        XCTAssertTrue(calendar.next(after: 4).contains("0 to 3"))
        XCTAssertFalse(calendar.report(daysClaimed: nil).contains("Next in sequence"))
        XCTAssertEqual(calendar.rewardNames, ["Pear", "Tea"])
        XCTAssertEqual(calendar.next(after: nil, reward: "Pear"), "First appearance · Claim 1 · 2 × Pear")
        XCTAssertEqual(calendar.next(after: 1, reward: "pear"), "2 more check-ins · Claim 3 · 2 × Pear")
        XCTAssertEqual(calendar.next(after: 2, reward: "Pear"), "Next in sequence · Claim 3 · 2 × Pear")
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
        XCTAssertTrue(tools.contains(id))
        XCTAssertFalse(tools.questions.contains { $0.id == id })
        let list = try await tools.perform(id, argumentsJSON: "{}")
        let answer = try await tools.perform(id, argumentsJSON: #"{"days_claimed":1}"#)
        let pear = try await tools.perform(id, argumentsJSON: #"{"days_claimed":1,"reward":"Pear"}"#)
        let empty = try? await tools.perform(id, argumentsJSON: #"{"reward":" "}"#)
        let invalid = try? await tools.perform(id, argumentsJSON: #"{"days_claimed":-1}"#)
        await session.close()
        XCTAssertTrue(pear.contains("2 more check-ins · Claim 3 · 2 × Pear"), pear)
        XCTAssertNil(empty)
        XCTAssertNil(invalid)
        XCTAssertFalse(list.contains("Next in sequence"))
        XCTAssertTrue(answer.contains("Next in sequence · Claim 2 · 1 × Tea"), answer)
        XCTAssertTrue(answer.contains("Today’s claim status and in-game daily tasks are unknown."))
    }
}
