import Foundation
@testable import PlanetCore
import PlanetTools
import XCTest

private final class FixtureArbor: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, url == ArborGuide.source, !request.httpShouldHandleCookies else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let table = """
        {"sections":[{"id":"nodes","rows":[
          {"node":{"eng":"Garden"},"milestone":{"eng":"First"},"cost":[{"qty":20,"name":{"eng":"Luca"}}]},
          {"node":{"eng":"Garden"},"milestone":{"eng":"Second"},"cost":[{"qty":50,"name":{"eng":"Luca"}}]},
          {"node":{"eng":"Beach"}},
          {"node":{"eng":"Different"},"cost":[{"qty":10,"name":{"eng":"Lucasprout"}}]}]},
          {"id":"level-rewards","rows":[{"level":4,"reward":[{"qty":10,"name":{"eng":"Lucasprout"}}]}]}]}
        """
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(table.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class ArborGuideTests: XCTestCase {
    func testDatedTreeLevelAndMilestoneBudgetOnTheSelectedPlanet() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureArbor.self]
        let reader = CatalogueReader(session: URLSession(configuration: config))
        let role = PlanetReading.Role(uid: "1", server: "fixture")
        func card(_ region: String, _ seconds: Int, _ counters: [String: Int]) -> PlanetReading {
            PlanetReading(role: .init(uid: "1", server: region), source: "Test card",
                          observedAt: Date(timeIntervalSince1970: Double(seconds)), counters: counters)
        }
        let readings = [card("fixture", 1, ["profile.tree_level": 3]), card("fixture", 2, ["profile.level": 8]),
                        card("other", 3, ["profile.tree_level": 9])]
        let session = try await LocalPlanetSession.open(in: .init(journalID: UUID(), role: role), readings: readings,
                                                       goals: PlayGoalJournal(), gradeReader: reader)
        let result = try await session.client.callTool(name: "plan_luca_arbor",
                                                      arguments: ["node": .string("garden"), "available_luca": .int(30)])
        guard case .text(let report, _, _) = result.content.first else { return XCTFail("Missing Arbor answer") }
        for detail in ["Test card · 1970-01-01T00:00:01Z", "Level 4 reward: 10 × Lucasprout",
                       "within your reported Luca budget", "20 more Luca needed"] {
            XCTAssertTrue(report.contains(detail), report)
        }
        await session.close()
        let table = try await ArborGuide.load(using: reader)
        XCTAssertEqual(table.nodes, ["Garden", "Beach", "Different"])
        let open = table.report(readings: [], role: nil)
        XCTAssertTrue(open.contains("Garden: 20, 50 Luca") && open.contains("A Luca Fruit is something else"), open)
        XCTAssertFalse(open.contains("Different: "), open)
        let unknown = table.report(readings: readings, role: nil, level: 8, node: "Beach", availableLuca: 0)
        XCTAssertTrue(unknown.contains("player report"))
        XCTAssertTrue(unknown.contains("No confirmed reward listed for level 9"))
        XCTAssertTrue(unknown.contains("cost unknown"))
        let otherCurrency = table.report(readings: [], role: nil, node: "Different", availableLuca: 0)
        XCTAssertFalse(otherCurrency.contains("more Luca needed"))
        let conflicting = readings + [card("fixture", 1, ["profile.tree_level": 5])]
        XCTAssertTrue(table.report(readings: conflicting, role: role).contains("readings disagree"))
    }
}
