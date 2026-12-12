import Foundation
import PlanetCore
import PlanetTools
import XCTest

private final class FixtureMemos: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, url == MemoGuide.source, !request.httpShouldHandleCookies,
              let file = Bundle.module.url(forResource: "sample-memos", withExtension: "json", subdirectory: "Fixtures"),
              let data = try? Data(contentsOf: file) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class MemoGuideTests: XCTestCase {
    func testLookupAndSaveAnUnlockWithSeveralCandidateMemos() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureMemos.self]
        let reader = CatalogueReader(session: URLSession(configuration: config))
        let guide = try await MemoGuide.load(using: reader)
        XCTAssertEqual(guide.search().map(\.title), ["Orchard ferry", "Lantern stall"])
        let ferry = try XCTUnwrap(guide.search("ferry").first)
        XCTAssertTrue(ferry.details.contains("Several Memos"))
        XCTAssertTrue(ferry.details.contains("Open the orchard gate"))
        XCTAssertTrue(ferry.details.contains("Meet Pip"))
        let matches = guide.search("Pip’s Crossing")
        XCTAssertEqual(Set(matches.map(\.id)).count, 2)
        XCTAssertEqual(guide.search(neighbor: "neighbor.7").count, 2)
        XCTAssertEqual(guide.search("Pip’s Crossing", neighbor: "pip").count, 1)
        XCTAssertFalse(try XCTUnwrap(guide.search("Lantern").first).details.contains("Pip"))
        let journal = PlayGoalJournal()
        let plan = try await journal.save(ferry.goal(sample: true), in: .personal)
        XCTAssertTrue(try XCTUnwrap(plan.goals.first?.note).contains("Meet Pip"))
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal, gradeReader: reader)
        let result = try await session.client.callTool(name: "plan_memo",
            arguments: ["neighbor": .string("Pip"), "limit": .int(1)])
        guard case .text(let report, _, _) = result.content.first else { return XCTFail("Missing Memo answer") }
        XCTAssertTrue(report.contains("Unlocks: Orchard ferry"))
        XCTAssertTrue(report.contains("offset 1"))
        XCTAssertFalse(report.contains("A late boat"))
        let saved = try await session.answer("list_play_goals")
        XCTAssertTrue(saved.contains("Unlock Orchard ferry"))
        await session.close()
    }
}
