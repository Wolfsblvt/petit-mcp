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
        {"sections":[{"rows":[{"crop":{"eng":"Wheat"}}]},{"rows":[{"sell":10,"market_low":7,"market_high":20,"item":[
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
        XCTAssertTrue(report.contains("Blue Wheat · market item 002 · catalogue forage.002 · normal price 10 Dough, Greenmarket range 7–20"), report)
        XCTAssertTrue(report.contains("Crop prices change at 12:00 and 20:00 server time"), report)
        let missing = try await session.lookupCropGrade("Wheat Seeds")
        XCTAssertTrue(missing.contains("No matching"))
        await session.close()
    }

    func testNativeHomeBidAssessmentUsesExactGradesAndKeepsUnknownPricesVisible() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureCropGrades.self]
        let reader = CatalogueReader(session: URLSession(configuration: config))
        let date = Date.now.addingTimeInterval(-60).timeIntervalSinceReferenceDate
        let data = Data("""
        {"observedAt":\(date),"endsAt":\(date + 3600),"bids":[
          {"itemID":"001","name":"Wheat","unitPrice":17},
          {"itemID":"002","name":"Blue Wheat","unitPrice":14},
          {"itemID":"002","name":"Blue Wheat","unitPrice":16},
          {"itemID":"7","name":"Other Wheat","unitPrice":9},
          {"itemID":"1","name":"Wheat","unitPrice":11}
        ]}
        """.utf8)
        let display = try JSONDecoder().decode(HomeShopReading.self, from: data)
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(),
                                                         homeShop: display, gradeReader: reader)
        let reply = try await session.reply("assess_home_crop_bids")
        for expected in ["Within recorded price period", "Wheat [001] · 17 Dough per unit · Base 10 Dough · Published range 7–20",
                         "3 below the published maximum", "Blue Wheat [002] · Conflicting or incomplete bids",
                         "Other Wheat [7] · 9 Dough per unit · Ambiguous catalogue grade",
                         "Wheat [1] · 11 Dough per unit · No catalogue grade for this ID"] {
            XCTAssertTrue(reply.text.contains(expected), reply.text)
        }
        await session.close()
    }
}
