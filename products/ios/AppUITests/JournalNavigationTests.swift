import XCTest

final class JournalNavigationTests: XCTestCase {
    func testOpenASampleReadingWithoutCreatingPersonalHistory() {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.staticTexts["No readings saved on this device."].waitForExistence(timeout: 10))
        app.buttons["Explore a sample planet"].tap()
        XCTAssertTrue(app.navigationBars["Sample planet"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Open Dishes in your Omnidex"].exists)
        let entry = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Synthetic Chronicle")).firstMatch
        XCTAssertTrue(entry.exists)
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Sample planet progress"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        entry.tap()
        XCTAssertTrue(app.navigationBars["Synthetic Chronicle"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.staticTexts["No readings saved on this device."].exists)
    }
}
