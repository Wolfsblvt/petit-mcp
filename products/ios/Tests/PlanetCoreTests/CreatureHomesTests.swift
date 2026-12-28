import Foundation
import PlanetCore
import PlanetTools
import XCTest

/// The server test reads the same synthetic catalogue. A name in the request makes the test fail.
private final class CreatureHomesCatalogue: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        do {
            let url = try XCTUnwrap(request.url)
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(url.host, "api.miracleparade.com")
            XCTAssertEqual(query, [URLQueryItem(name: "langs", value: "deu,eng")])
            let fixture = try XCTUnwrap(Bundle.module.url(forResource: "creature-homes", withExtension: "json", subdirectory: "Fixtures"))
            let tables = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: fixture)) as? [String: Any])
            let table = try XCTUnwrap(tables[String(url.path.dropFirst(3))])
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: try JSONSerialization.data(withJSONObject: table))
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
}

@MainActor
final class CreatureHomesTests: XCTestCase {
    func testSproutOffersTheLocalizedHomesAndExactVignette() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CreatureHomesCatalogue.self]
        let reader = CatalogueReader(session: URLSession(configuration: config))
        let session = try await LocalPlanetSession.openGuides(gradeReader: reader)
        let tools = try await session.catalogue()
        let report = try await tools.perform("find_creature_homes", argumentsJSON: #"{"creature":"Testforelle","language":"deu"}"#)
        XCTAssertTrue(report.contains("Glasteich\nMade for fish\n1×1 tiles\nMemo-Belohnung"), report)
        XCTAssertTrue(report.contains("Kiesel"), report)
        XCTAssertTrue(report.contains("Winter · 8:00–12:00"), report)
        XCTAssertTrue(report.contains("Testteich · Testforelle"), report)
        XCTAssertFalse(report.contains("Bug House"), report)
        XCTAssertFalse(report.contains("Decorative Aquarium"), report)
        await session.close()
    }
}
