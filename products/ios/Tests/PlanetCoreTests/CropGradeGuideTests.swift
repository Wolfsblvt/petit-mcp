import Foundation
import PlanetCore
import PlanetTools
import XCTest

private final class FixtureCropGrades: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, url.absoluteString == "https://api.miracleparade.com/v1/datasets/crop-grades?langs=eng",
              !request.httpShouldHandleCookies else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let body = """
        {"sections":[{"rows":[{"crop":{"eng":"Wheat"}}]},{"rows":[{"item":[
          {"ref":"forage.001","name":{"eng":"Wheat"}},{"ref":"forage.002","name":{"eng":"Blue Wheat"}},
          {"ref":"forage.002","name":{"eng":"Blue Wheat"}},{"ref":"crop.7","name":{"eng":"Other Wheat"}},
          {"ref":"forage.7","name":{"eng":"Other Wheat"}},{"ref":"item.8","name":{"eng":"Wheat Seeds"}}
        ]}]}]}
        """
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class CropGradeGuideTests: XCTestCase {
    func testReadPublicGradesAndLookUpMarketIdentityOverMCP() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureCropGrades.self]
        let reader = CatalogueReader(session: URLSession(configuration: config))
        let grades = try await reader.cropGrades()
        XCTAssertEqual(CropGrade.matches(grades, query: " wheat ").map(\.itemID), ["001", "002"])
        XCTAssertEqual(CropGrade.matches(grades, query: "forage.002").map(\.name), ["Blue Wheat"])

        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), gradeReader: reader)
        let report = try await session.lookupCropGrade("Blue Wheat")
        XCTAssertTrue(report.contains("Blue Wheat · market item 002 · catalogue forage.002"))
        let missing = try await session.lookupCropGrade("Wheat Seeds")
        XCTAssertTrue(missing.contains("No matching"))
        await session.close()
    }
}
