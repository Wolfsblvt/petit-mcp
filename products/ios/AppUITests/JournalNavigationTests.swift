import XCTest

final class JournalNavigationTests: XCTestCase {
    func testOpenOnDeviceChatAndSeeItsAvailability() {
        let app = XCUIApplication()
        app.launch()
        app.buttons["Explore a sample planet"].tap()
        let chat = app.buttons["Chat on this device"]
        if !chat.isHittable { app.swipeUp() }
        chat.tap()
        XCTAssertTrue(app.navigationBars["Planet chat"].waitForExistence(timeout: 10))
        let available = app.staticTexts["Apple Intelligence · On this device"]
        let unavailable = app.buttons["Check availability again"]
        let settled = NSPredicate { _, _ in available.exists || unavailable.exists }
        let availability = XCTNSPredicateExpectation(predicate: settled, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [availability], timeout: 15), .completed)
    }

    func testAskForTheNextActivityFromLocalTools() {
        let app = XCUIApplication()
        app.launch()
        app.buttons["Explore a sample planet"].tap()
        let questions = app.buttons["Ask about this planet"]
        if !questions.isHittable { app.swipeUp() }
        questions.tap()
        let next = app.buttons["What should I do next?"]
        XCTAssertTrue(next.waitForExistence(timeout: 10))
        next.tap()
        let answer = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "7 of 8 discoveries")).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 10))
        app.buttons["What’s in my latest planet reading?"].tap()
        let level = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Profile · Level: 5")).firstMatch
        XCTAssertTrue(level.waitForExistence(timeout: 10))
    }

    func testClosePlanetCardWithoutSavingAReading() {
        let app = XCUIApplication()
        app.launch()
        app.buttons["Open HoYoLAB Planet Card"].tap()
        XCTAssertTrue(app.navigationBars["HoYoLAB Planet Card"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Review this card"].exists)
        app.buttons["Close"].tap()
        XCTAssertTrue(app.staticTexts["No readings saved on this device."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Planet 1'")).firstMatch.exists)
    }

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
