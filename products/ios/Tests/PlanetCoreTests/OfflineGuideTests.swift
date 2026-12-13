import Foundation
import PlanetCore
import PlanetTools
import XCTest

private final class OfflineCatalogue: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
}

final class OfflineGuideTests: XCTestCase {
    private func reader(policy: String = "public, max-age=60") throws -> CatalogueReader {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OfflineCatalogue.self]
        let cache = URLCache(memoryCapacity: 1_000_000, diskCapacity: 0, directory: nil)
        config.urlCache = cache
        let headers = ["Cache-Control": policy, "Date": "Mon, 02 Mar 2026 10:00:00 GMT"]
        for (url, name) in [(DailyGuide.source, "sample-daily"), (SnowfallGuide.source, "sample-snowfall"),
                            (OmnidexRewards.source, "sample-omnidex")] {
            let file = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers))
            cache.storeCachedResponse(CachedURLResponse(response: response, data: try Data(contentsOf: file)),
                                      for: URLRequest(url: url))
        }
        return CatalogueReader(session: URLSession(configuration: config))
    }

    func testDatedPublicTablesReachLocalToolsAndTheSavedChecklist() async throws {
        let reader = try reader()
        let table = try await DailyGuide.load(using: reader)
        let entry = try XCTUnwrap(table.entries.first)
        let list = DailyGuide.Checklist(guide: table, openIDs: [entry.id])
        let restored = try JSONDecoder().decode(DailyGuide.Checklist.self, from: JSONEncoder().encode(list))
        let date = "Saved reference from 2026-03-02T10:00:00Z"
        XCTAssertTrue(restored.report.contains(date))
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), gradeReader: reader)
        let tools = try await session.catalogue()
        let matches = try await tools.perform("search_daily_tasks", argumentsJSON: #"{"query":"pear"}"#)
        XCTAssertTrue(matches.contains("Garden day"))
        XCTAssertTrue(matches.contains(date))
        let rewards = try await tools.perform("plan_omnidex_rewards", argumentsJSON: #"{"subgroup_counts":{"flowers":5}}"#)
        XCTAssertTrue(rewards.contains("Check Flowers"))
        XCTAssertTrue(rewards.contains(date))
        let keepsake = try await tools.perform("plan_snowfall_keepsake", argumentsJSON:
            #"{"neighbor":"Heyu","reward":"sail","open":[{"board":"footprints","title":"Water the pear trees"}]}"#)
        XCTAssertTrue(keepsake.contains("Snowfall Keepsakes · " + date))
        XCTAssertTrue(keepsake.contains("Daily tasks · " + date))
        await session.close()
    }

    func testTableRequiringRevalidationRemainsUnavailableOffline() async throws {
        let reader = try reader(policy: "public, max-age=0, must-revalidate")
        do {
            _ = try await DailyGuide.load(using: reader)
            XCTFail("Could not verify this table while offline.")
        } catch let error as URLError {
            XCTAssertEqual(error.code, .notConnectedToInternet)
        }
    }
}
