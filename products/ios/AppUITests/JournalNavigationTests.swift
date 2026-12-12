import XCTest

final class JournalNavigationTests: XCTestCase {
    func testMoveAPlanetAndItsPlayPlanThroughFiles() {
        let app = XCUIApplication()
        // A separate imported journal keeps the restored fixture out of other simulator journeys.
        app.launchArguments = ["-importedPlanetJournal", UUID().uuidString]
        app.launch()
        func openPlan() {
            let plan = app.buttons["Plan this planet visit"]
            for _ in 0..<4 where !plan.isHittable { app.swipeUp() }
            plan.tap()
        }
        func export(_ button: String) -> String {
            let action = app.buttons[button]
            if !action.isHittable { app.swipeUp() }
            action.tap()
            let save = app.buttons["Save"]
            XCTAssertTrue(save.waitForExistence(timeout: 15), app.debugDescription)
            save.tap()
            let feedback = app.staticTexts["plan-file-feedback"]
            XCTAssertTrue(feedback.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(feedback.label.hasPrefix("Exported "), feedback.label)
            let name = String(feedback.label.dropFirst("Exported ".count))
            return (name as NSString).deletingPathExtension
        }
        func chooseFile(_ basename: String) {
            let file = app.cells.matching(NSPredicate(format: "label BEGINSWITH %@", basename)).firstMatch
            if !file.waitForExistence(timeout: 2) {
                let browse = app.tabBars.buttons["Browse"]
                if browse.waitForExistence(timeout: 5) { browse.tap() }
                let local = app.staticTexts["On My iPhone"].firstMatch
                if !file.waitForExistence(timeout: 2), local.exists && local.isHittable { local.tap() }
                let downloads = app.staticTexts["Downloads"].firstMatch
                if !file.waitForExistence(timeout: 2), downloads.exists && downloads.isHittable { downloads.tap() }
                let search = app.searchFields["Search"].firstMatch
                if !file.waitForExistence(timeout: 2), search.exists && search.isHittable {
                    search.tap()
                    search.typeText(basename + "\n")
                }
            }
            guard file.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
            // Files exposes the thumbnail as a decorative image. Tap that part of its document cell.
            file.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.24)).tap()
            let picker = app.navigationBars["FullDocumentManagerViewControllerNavigationBar"]
            let open = picker.buttons["Open"]
            if open.exists && open.isHittable { open.tap() }
            if !picker.waitForNonExistence(timeout: 3) {
                file.press(forDuration: 1)
                let openDocument = app.buttons["Open"].firstMatch
                if openDocument.waitForExistence(timeout: 2), openDocument.isHittable { openDocument.tap() }
            }
            if !picker.waitForNonExistence(timeout: 5) {
                let attachment = XCTAttachment(screenshot: app.screenshot())
                attachment.name = "Files actions for the exported document"
                attachment.lifetime = .keepAlways
                add(attachment)
                XCTFail("Document enabled: \(file.isEnabled), hittable: \(file.isHittable). " + app.debugDescription)
            }
        }
        app.buttons["Explore a sample planet"].tap()
        openPlan()
        app.buttons["Add goal"].tap()
        app.textFields["Goal title"].tap()
        app.textFields["Goal title"].typeText("Visit the test orchard")
        app.buttons["Save"].tap()
        app.buttons["Transfer play plan"].tap()
        let planFile = export("Export this plan to Files")
        let readingsFile = export("Export this planet’s readings to Files")
        app.terminate()
        app.launch()
        app.buttons["Import progress readings"].tap()
        chooseFile(readingsFile)
        let planet = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@", "Planet 1", "fixture")).firstMatch
        XCTAssertTrue(planet.waitForExistence(timeout: 10), app.debugDescription)
        planet.tap()
        XCTAssertTrue(app.staticTexts["Open Dishes in your Omnidex"].waitForExistence(timeout: 5))
        openPlan()
        XCTAssertTrue(app.staticTexts["Add something you want to do next time you play."].waitForExistence(timeout: 5))
        app.buttons["Transfer play plan"].tap()
        app.buttons["Import a plan from Files"].tap()
        chooseFile(planFile)
        XCTAssertTrue(app.buttons["Restore this plan"].waitForExistence(timeout: 10))
        app.buttons["Restore this plan"].tap()
        XCTAssertTrue(app.staticTexts["plan-file-feedback"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["plan-file-feedback"].label, "Play plan restored.")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Visit the test orchard")).firstMatch.waitForExistence(timeout: 5))
    }

    func testSaveIngredientCountAndPriceSurplusForCookingGoal() {
        let app = XCUIApplication()
        app.launch()
        app.buttons["Explore a sample planet"].tap()
        let guide = app.buttons["Recipe guide for this planet"]
        for _ in 0..<4 where !guide.isHittable { app.swipeUp() }
        guide.tap()
        app.buttons["Try a sample cooking goal"].tap()
        let item = app.buttons["ingredient-crop.1"]
        if !item.isHittable { app.swipeUp() }
        item.tap()
        let units = app.textFields["Units counted"]
        units.tap()
        units.typeText("10")
        app.buttons["Save"].tap()
        let price = app.buttons["Price the remaining harvest"]
        if !price.isHittable { app.swipeDown() }
        price.tap()
        let total = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Total: 126 Dough", "Keep 4 × Wheat")).firstMatch
        XCTAssertTrue(total.waitForExistence(timeout: 5))
        let batch = app.buttons["Use largest counted batch (2)"]
        if !batch.isHittable { app.swipeDown() }
        batch.tap()
        price.tap()
        let twoLoaves = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Total: 42 Dough", "Keep 8 × Wheat")).firstMatch
        XCTAssertTrue(twoLoaves.waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let ingredients = app.buttons["Check ingredients for Sample Garden Loaf"]
        for _ in 0..<4 where !ingredients.isHittable { app.swipeDown() }
        XCTAssertTrue(ingredients.waitForExistence(timeout: 5))
        let advice = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Recorded counts cover 1 × Sample Garden Loaf")).firstMatch
        XCTAssertTrue(advice.waitForExistence(timeout: 5))
        ingredients.tap()
        XCTAssertTrue(app.buttons["ingredient-crop.1"].waitForExistence(timeout: 5))
    }

    func testCountACropAndKeepPartForCooking() {
        let app = XCUIApplication()
        app.launch()
        app.buttons["Explore a sample planet"].tap()
        let bag = app.buttons["Crop bag"]
        if !bag.isHittable { app.swipeUp() }
        bag.tap()
        app.buttons["Record a crop count"].tap()
        app.buttons["Choose from shop"].tap()
        app.buttons["shop-grade-sample-wheat"].tap()
        let units = app.textFields["Units counted"]
        units.tap()
        units.typeText("10")
        app.buttons["Save"].tap()
        app.buttons["Compare bag at home shop"].tap()
        let keep = app.textFields["Keep Wheat"]
        keep.tap()
        keep.typeText("4")
        app.buttons["Done"].tap()
        let estimate = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
            "Total: 126 Dough", "10 counted · keep 4 · 6 available")).firstMatch
        XCTAssertTrue(estimate.waitForExistence(timeout: 5))
    }

    func testCompareTwoStacksAtOneBuyer() {
        let app = XCUIApplication()
        app.launch()
        app.buttons["Home crop bids"].tap()
        app.buttons["Explore a sample shop"].tap()
        app.buttons["Compare my harvest"].tap()
        let wheat = app.textFields["Units of Wheat"]
        XCTAssertTrue(wheat.waitForExistence(timeout: 5))
        wheat.tap()
        wheat.typeText("2")
        app.buttons["Done"].tap()
        let turnip = app.textFields["Units of Turnip"]
        turnip.tap()
        turnip.typeText("8")
        app.buttons["Done"].tap()
        let result = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
            "Check buyer Sample Hill", "Total: 130 Dough")).firstMatch
        if !result.exists { app.swipeUp() }
        XCTAssertTrue(result.waitForExistence(timeout: 5))
    }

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
        app.buttons["Explore a sample shop"].tap()
        let units = app.textFields["Units of one crop (optional)"]
        XCTAssertTrue(units.waitForExistence(timeout: 5))
        units.tap()
        units.typeText("8")
        let value = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "136 Dough for 8", "136 Dough for 8")).firstMatch
        XCTAssertTrue(value.waitForExistence(timeout: 5))
        let visit = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "32 more than home")).firstMatch
        XCTAssertTrue(visit.waitForExistence(timeout: 5))
        let turnips = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
            "Sample Hill", "96 Dough for 8")).firstMatch
        let list = app.collectionViews.firstMatch
        for _ in 0..<3 where !turnips.exists { list.swipeUp() }
        XCTAssertTrue(turnips.exists)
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
        app.buttons["What should I do first?"].tap()
        let next = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "1. Water my seedlings")).firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["5 min left in your session."].exists)
        let visit = app.textFields["Minutes for this visit"]
        visit.tap()
        visit.typeText("4")
        XCTAssertTrue(app.staticTexts["Choose a shorter goal or allow more time for this visit."].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["My play plan"].tap()
        XCTAssertTrue(app.staticTexts["10 min planned · 5 min free"].waitForExistence(timeout: 5))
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

    func testReadNamedAndUnnamedResidentsFromTheDatedSampleCard() {
        let app = XCUIApplication()
        app.launch()
        app.buttons["Explore a sample planet"].tap()
        let roster = app.buttons["Resident roster"]
        if !roster.isHittable { app.swipeUp() }
        roster.tap()
        XCTAssertTrue(app.navigationBars["Resident roster"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Orchard Friend"].exists)
        XCTAssertTrue(app.buttons["Cove Friend"].exists)
        XCTAssertTrue(app.staticTexts["1 entry had no name."].exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Synthetic Planet Card")).firstMatch.exists)
        app.buttons["Cove Friend"].tap()
        XCTAssertTrue(app.navigationBars["Neighbor gift guide"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["Neighbor name"].value as? String, "Cove Friend")
        XCTAssertTrue(app.buttons["Find Neighbor"].isEnabled)
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["Plan Neighbor visits"].tap()
        XCTAssertTrue(app.staticTexts["Next visit: Cove Friend"].waitForExistence(timeout: 5))
        app.buttons["Mark Cove Friend visited today"].tap()
        XCTAssertTrue(app.staticTexts["Next visit: Orchard Friend"].waitForExistence(timeout: 5))
        app.buttons["Undo today’s visit to Cove Friend"].tap()
        XCTAssertTrue(app.staticTexts["Next visit: Cove Friend"].waitForExistence(timeout: 5))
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
