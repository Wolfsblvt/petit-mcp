import Foundation
import XCTest
@testable import PlanetCore
@testable import PlanetTools

final class LaunchRewardGuideTests: XCTestCase {
    func testOpeningTheLaunchLetterAfterItsWindowPointsToPuffPost() throws {
        let guide = try LaunchRewardGuide.load()
        let letter = try XCTUnwrap(guide.events.first { $0.id == "launch-letter" })
        let deadline = try XCTUnwrap(letter.endsExclusive)
        XCTAssertTrue(letter.nextStep(at: deadline.addingTimeInterval(-1)).contains("Event Center"))
        XCTAssertTrue(letter.nextStep(at: deadline).contains("PuffPost Box"))
        let report = try DailyLookup.launchRewardReport(at: deadline)
        XCTAssertTrue(report.contains("Seven Cups of Tea Beneath the Boughs"))
        XCTAssertTrue(report.contains("HoYoLAB web check-in is separate."))
        XCTAssertTrue(report.contains("https://planet.hoyoverse.com/en-us/news/167634"))
    }
}
