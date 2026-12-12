import XCTest

final class JournalNavigationTests: XCTestCase {
    func testPlayerCanFindNeighborGuideBeforeSigningIn() {
        let app = XCUIApplication()
        app.launch()
        app.buttons["Neighbor gift guide"].firstMatch.tap()
        XCTAssertTrue(app.textFields["Neighbor name"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Find Neighbor"].isEnabled)
    }

    func testOpenHomeShopBeforeConnectingAPlanet() {
        let app = XCUIApplication()
        app.launch()
        app.buttons["Home crop bids"].tap()
        XCTAssertTrue(app.navigationBars["Home crop bids"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Open shop reading from Files"].exists)
        app.buttons["Open Starmigo shop"].tap()
        XCTAssertTrue(app.navigationBars["Starmigo"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Review crop bids"].exists)
        let board = app.switches["Include crop board and listed buyer codes"]
        XCTAssertEqual(board.value as? String, "0")
        board.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(board.value as? String, "1")
        app.buttons["Close"].tap()
        app.buttons["Explore a sample shop"].tap()
        let units = app.textFields["Units of one crop (optional)"]
        XCTAssertTrue(units.waitForExistence(timeout: 5))
        units.tap()
        units.typeText("8")
        let value = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "136 Dough for 8", "136 Dough for 8")).firstMatch
        XCTAssertTrue(value.waitForExistence(timeout: 5))
        let visit = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "32 more than home")).firstMatch
        XCTAssertTrue(visit.waitForExistence(timeout: 5))
        app.terminate()
        app.launch()
        app.buttons["Home crop bids"].tap()
        XCTAssertTrue(app.buttons["Explore a sample shop"].waitForExistence(timeout: 5))
    }

    func testPlanFifteenMinutesAndRecoverTheSavedGoal() {
        let app = XCUIApplication()
        app.launch()
        app.buttons["My play plan"].tap()
        app.buttons["Add goal"].tap()
        app.textFields["Goal title"].tap()
        app.textFields["Goal title"].typeText("Water my seedlings")
        app.textFields["Estimated minutes (optional)"].tap()
        app.textFields["Estimated minutes (optional)"].typeText("10")
        app.buttons["Save"].tap()
        app.buttons["play-budget"].tap()
        app.textFields["Minutes available"].tap()
        app.textFields["Minutes available"].typeText("15")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts["10 min planned · 5 min free"].waitForExistence(timeout: 10))
        app.terminate()
        app.launch()
        app.buttons["My play plan"].tap()
        let goal = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Water my seedlings")).firstMatch
        XCTAssertTrue(goal.waitForExistence(timeout: 10))
        goal.tap()
        let completed = app.switches["Completed"]
        XCTAssertEqual(completed.value as? String, "0")
        // SwiftUI exposes the whole form row as the switch. Tap its trailing control.
        completed.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        XCTAssertEqual(completed.value as? String, "1")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts["0 min planned · 15 min free"].waitForExistence(timeout: 10))
        goal.tap()
        app.buttons["Delete goal"].tap()
        app.buttons["Delete"].tap()
        XCTAssertTrue(app.staticTexts["Add something you want to do next time you play."].waitForExistence(timeout: 10))
        app.buttons["play-budget"].tap()
        app.textFields["Minutes available"].tap()
        app.textFields["Minutes available"].typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 2))
        app.buttons["Save"].tap()
    }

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
        app.buttons["View Omnidex progress"].tap()
        XCTAssertTrue(app.navigationBars["Omnidex progress"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "4 of unknown")).firstMatch.exists)
        app.navigationBars.buttons.element(boundBy: 0).tap()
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
