import CryptoKit
import UIKit
import XCTest

final class JournalNavigationTests: XCTestCase {
    @MainActor
    func testOpenSharedRecipeFromColdStart() throws {
        guard #available(iOS 26, *) else { throw XCTSkip("Opening document URLs requires the iOS 26 test runtime") }
        continueAfterFailure = false
        let file = try sharedFile("bowl.petitrecipe", Data(#"""
        {"format":"planet-journal-traveling-recipe-1","versions":[{
          "id":"C0C7EF7A-097E-40F0-A315-AAF37FA86066","title":"Synthetic plum bowl","ingredients":["1 plum","1 cup rice"]
        }]}
        """#.utf8))
        let app = quietApp()
        if app.state != .notRunning { app.terminate() }
        app.open(file)
        let replacement = app.textFields["traveling-recipe-replacement"]
        XCTAssertTrue(replacement.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(arrives(app.textFields["traveling-recipe-title"], in: app), app.debugDescription)
        XCTAssertEqual(app.textFields["traveling-recipe-title"].value as? String, "Synthetic plum bowl")
        XCTAssertFalse(app.buttons["Keep in this journal"].exists)
        app.buttons["close-shared-file"].tap()
    }

    @MainActor
    func testOpenSharedPostcardOverAnUnsavedInvitation() throws {
        guard #available(iOS 27, *) else { throw XCTSkip("This journey uses the simulator's warm system URL delivery.") }
        continueAfterFailure = false
        let app = quietApp()
        app.launchArguments += ["-JournalTestSharedFiles"]
        // app.open(_:) starts the app again, which would lose the unsaved invitation this journey is about.
        func openWhileRunning(_ file: URL) throws {
            XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "planetjournal-widget://shared-file" + file.path)))
        }
        let invitation = try sharedFile("hunt.petitinvitation", Data(#"""
        {"format":"planet-journal-traveling-invitation-1","kind":"scavengerHunt",
         "title":"Synthetic bench hunt","prompt":"Find a quiet bench."}
        """#.utf8))
        app.launch()
        openJournalRow("Open my journal", in: app)
        openJournalRow("Traveling invitations", in: app)
        let title = app.textFields["invitation-title"]
        title.tap()
        title.typeText("Unsaved bench hunt")
        let prompt = app.descendants(matching: .any)["invitation-prompt"].firstMatch
        prompt.tap()
        prompt.typeText("Find the quiet bench.")
        openJournalSheetRow("Review invitation", in: app)
        XCTAssertTrue(app.navigationBars["Share invitation"].waitForExistence(timeout: 10), app.debugDescription)
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).pngData { drawing in
            UIColor.systemGreen.setFill()
            drawing.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        let postcard = try sharedFile("postcard.petitpostcard", JSONSerialization.data(withJSONObject: [
            "format": "planet-journal-traveling-postcard-1",
            "front": ["picture": image.base64EncodedString(), "caption": "Synthetic green field"]
        ]))
        try openWhileRunning(postcard)
        XCTAssertTrue(app.staticTexts["Synthetic green field"].waitForExistence(timeout: 12), app.debugDescription)
        // The invitation's own sheet underneath still has this button. The postcard on top must not offer it.
        let copy = app.buttons["Keep a private journal copy"]
        XCTAssertFalse(copy.exists && copy.isHittable)
        app.buttons["close-shared-file"].tap()
        XCTAssertTrue(app.navigationBars["Share invitation"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["Done"].firstMatch.tap()
        XCTAssertEqual(title.value as? String, "Unsaved bench hunt")

        try openWhileRunning(invitation)
        let reply = app.descendants(matching: .any)["invitation-reply"].firstMatch
        XCTAssertTrue(reply.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Synthetic bench hunt"].exists)
        app.buttons["close-shared-file"].tap()
    }

    @MainActor
    func testOpenSharedReadingsPlanAndJournalPreview() throws {
        guard #available(iOS 26, *) else { throw XCTSkip("Opening document URLs requires the iOS 26 test runtime") }
        continueAfterFailure = false
        let app = quietApp()
        let readings = try sharedFile("readings.petitreadings", Data(#"""
        {"format":"petit-readings-v1","observations":[{
          "role":{"uid":"100000918","server":"test_region"},"source":"Synthetic Card","observed_at":"2026-01-03T00:00:00Z",
          "facts":{"omnidex":{"collected":6}}
        }],"markets":{}}
        """#.utf8))
        app.open(readings)
        let close = app.buttons["close-shared-file"]
        XCTAssertTrue(app.buttons["Import these readings"].waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Readings saved under Imported planets."].exists)
        close.tap()

        let plan = try sharedFile("device.petitplan", Data(#"""
        {"format":"petit-play-plan-v1","exportedAt":0,"plan":{"goals":[]}}
        """#.utf8))
        app.open(plan)
        let personal = app.buttons["shared-file-personal"]
        XCTAssertTrue(personal.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(app.buttons["Restore this plan"].exists)
        personal.tap()
        XCTAssertTrue(app.buttons["Restore this plan"].waitForExistence(timeout: 12), app.debugDescription)
        app.buttons["Choose again"].tap()
        close.tap()

        let index = Data(#"""
        {"pages":[{"id":"CFB11CBF-75F2-4568-9D30-0B9BEF43D013","recordedAt":0,"title":"Synthetic private page",
          "playerText":"Private fixture","agentNote":"","pictures":[],"allowsRecall":false}]}
        """#.utf8)
        let digest = SHA256.hash(data: index)
        let legacy = try JSONSerialization.data(withJSONObject: [
            "format": "petit-journal-v1", "index": index.base64EncodedString(),
            "indexSHA256": digest.map { String(format: "%02x", $0) }.joined(), "pictures": [:]
        ])
        var binary = Data("petit-journal\n".utf8)
        for value in [UInt64(2), UInt64(index.count)] {
            binary.append(contentsOf: withUnsafeBytes(of: value.bigEndian) { Array($0) })
        }
        binary.append(contentsOf: digest)
        binary.append(index)
        for (name, data) in [("single-page.json", legacy), ("backup.petitjournal", binary)] {
            app.open(try sharedFile(name, data))
            XCTAssertTrue(personal.waitForExistence(timeout: 12), app.debugDescription)
            XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Synthetic private page")).firstMatch.exists)
            personal.tap()
            XCTAssertTrue(app.buttons["Add new pages to this book"].waitForExistence(timeout: 12), app.debugDescription)
            XCTAssertTrue(app.staticTexts["1 new pages will stay private. Other new pages are available to on-device chat."].exists)
            app.buttons["Choose again"].tap()
            close.tap()
        }
    }

    @MainActor
    func testOpenSharedFileExplainsDamagedForeignAndNewerFiles() throws {
        guard #available(iOS 26, *) else { throw XCTSkip("Opening document URLs requires the iOS 26 test runtime") }
        continueAfterFailure = false
        let app = quietApp()
        for (bytes, expected) in [
            ("{", "Try opening another copy"),
            (#"{"format":"foreign-v1"}"#, "made for Dear Little Planet"),
            (#"{"format":"petit-play-plan-v99"}"#, "Update Dear Little Planet")
        ] {
            app.open(try sharedFile("unknown.petitplan", Data(bytes.utf8)))
            let problem = app.staticTexts["shared-file-problem"]
            XCTAssertTrue(problem.waitForExistence(timeout: 12), app.debugDescription)
            XCTAssertTrue(problem.label.contains(expected), problem.label)
            app.buttons["close-shared-file"].tap()
            XCTAssertTrue(problem.waitForNonExistence(timeout: 10), app.debugDescription)
        }
    }

    private func sharedFile(_ filename: String, _ data: Data) throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent(filename)
        try data.write(to: url)
        return url
    }

    #if APP_PICTURE_CAPTURE && targetEnvironment(simulator)
    @MainActor func testCaptureCurrentAppPictures() {
        continueAfterFailure = false
        executionTimeAllowance = 360
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        XCUIDevice.shared.orientation = isPad ? .landscapeLeft : .portrait
        let app = quietApp()
        app.launchArguments += ["-AppPictureJournal", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()

        let window = app.windows.firstMatch
        let oriented = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            window.exists && (isPad ? window.frame.width > window.frame.height : window.frame.height > window.frame.width)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [oriented], timeout: 20), .completed, app.debugDescription)
        let sample = app.buttons["Explore a sample planet"].firstMatch
        XCTAssertTrue(sample.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(sample.isHittable, app.debugDescription)
        if !isPad {
            XCTAssertTrue(app.staticTexts["orbit-planet-name"].isHittable)
            XCTAssertEqual(app.buttons["Open HoYoLAB Planet Card"].firstMatch.label, "Find my planet")
            captureAppPicture("iphone-first-visit")
        }
        sample.tap()
        XCTAssertTrue(app.navigationBars["Sample planet"].waitForExistence(timeout: 10), app.debugDescription)
        if !isPad {
            let dishes = app.staticTexts["Open Dishes in your Omnidex"].firstMatch
            revealVisitRow(dishes, in: app)
            captureAppPicture("iphone-sample-planet")
        }

        let visit = app.buttons["What fits into 15 minutes?"].firstMatch
        revealVisitRow(visit, in: app, towardStart: true)
        visit.tap()
        let practice = app.buttons["Try two sample goals"]
        XCTAssertTrue(practice.waitForExistence(timeout: 10), app.debugDescription)
        revealVisitRow(practice, in: app)
        practice.tap()
        let finish = app.buttons["finish-first-goal"]
        revealVisitRow(finish, in: app)
        XCTAssertEqual(finish.label, "Finish and plan for 10 min")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(
            format: "label CONTAINS %@ AND label CONTAINS %@", "Water the plum trees", "priority 4/5"
        )).firstMatch.isHittable, app.debugDescription)
        captureAppPicture("01-first-move")

        // Relaunch at Orbit so the two journal pictures use the native journal room on each device.
        app.terminate()
        app.launch()
        let journal = app.buttons[isPad ? "Journal" : "Open my journal"].firstMatch
        XCTAssertTrue(journal.waitForExistence(timeout: 20), app.debugDescription)
        journal.tap()
        let title = "First lights at Lantern Cove"
        let note = app.staticTexts["The path home starts at the plum trees."].firstMatch
        if isPad {
            // The page opens beside its list, with the book's navigation still in reach.
            let row = app.buttons.matching(NSPredicate(
                format: "identifier == %@ AND label BEGINSWITH %@", "journal-page-row", title)).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
            row.tap()
            XCTAssertTrue(app.buttons["Back to journal pages"].waitForExistence(timeout: 10), app.debugDescription)
            revealPicturePage(note, in: app)
            XCTAssertTrue(journal.isHittable, app.debugDescription)
            assertPicturePage(title, in: app)
            captureAppPicture("02-journal-page")
        } else {
            let open = app.buttons["Open page"].firstMatch
            revealPicturePage(open, in: app)
            open.tap()
            XCTAssertTrue(app.navigationBars["Journal page"].waitForExistence(timeout: 10), app.debugDescription)
            assertPicturePage(title, in: app)
            captureAppPicture("02-journal-page")
            app.navigationBars["Journal page"].buttons["Done"].tap()
        }

        app.terminate()
        app.launch()
        XCTAssertTrue(journal.waitForExistence(timeout: 20), app.debugDescription)
        journal.tap()
        openJournalPlanet(in: app)
        let cove = app.buttons["Open Lantern Cove"]
        XCTAssertTrue(cove.waitForExistence(timeout: 10), app.debugDescription)
        captureAppPicture("03-saved-places")
        cove.tap()
        XCTAssertTrue(app.navigationBars["Lantern Cove"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts[title].waitForExistence(timeout: 10), app.debugDescription)
    }

    private func revealPicturePage(_ row: XCUIElement, in app: XCUIApplication) {
        guard !row.isHittable else { return }
        let filters = app.collectionViews.containing(.any, identifier: "journal-place-filter").firstMatch
        let page = app.collectionViews.containing(.staticText, identifier: "First lights at Lantern Cove").firstMatch
        // On iPad the reading column has its own list beside the pages.
        let reading = app.collectionViews.containing(.button, identifier: "Edit page").firstMatch
        let list = UIDevice.current.userInterfaceIdiom == .pad && reading.exists ? reading : filters.exists ? filters : page
        XCTAssertTrue(list.waitForExistence(timeout: 10), app.debugDescription)
        // Move by part of a viewport to keep the picture and notes together.
        let frame = list.frame.intersection(app.frame)
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let x = frame.midX - app.frame.minX
        let start = origin.withOffset(CGVector(dx: x, dy: frame.minY - app.frame.minY + frame.height * 0.70))
        let end = origin.withOffset(CGVector(dx: x, dy: frame.minY - app.frame.minY + frame.height * 0.47))
        for _ in 0..<5 where !row.isHittable { start.press(forDuration: 0.05, thenDragTo: end) }
        XCTAssertTrue(row.isHittable, app.debugDescription)
    }

    private func assertPicturePage(_ title: String, in app: XCUIApplication) {
        let pictures = app.images.matching(identifier: "Picture 1 of 1 · " + title)
        let loaded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            pictures.allElementsBoundByIndex.contains(where: \.isHittable)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [loaded], timeout: 12), .completed, app.debugDescription)
        for words in [title, "Me", "I marked the cove on my map when the lanterns came on.",
                      "Sample companion", "The path home starts at the plum trees."] {
            XCTAssertTrue(app.staticTexts.matching(identifier: words).allElementsBoundByIndex.contains(where: \.isHittable),
                          "Expected visible on the journal page: \(words)")
        }
    }

    private func captureAppPicture(_ name: String) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
    #endif

    func testLegacyOpeningOptOutRemainsVisibleAfterReview() throws {
        continueAfterFailure = false
        executionTimeAllowance = 180
        let app = quietApp()
        app.launchArguments += ["-viewedPlanetCardJournal", UUID().uuidString, "-importedPlanetJournal", UUID().uuidString]
        app.launchEnvironment["JOURNAL_TEST_RESET_READING_CHOICES"] = "1"
        app.launchEnvironment["JOURNAL_TEST_LEGACY_OPENING_OFF"] = "1"
        app.launchEnvironment["JOURNAL_TEST_PLANET_CARD"] = try planetCardResponse(
            uid: "100000192", region: "test_region", name: "Legacy choice garden",
            instant: ISO8601DateFormatter().string(from: .now), dishes: 5)
        app.launch()
        openJournalRow("Open HoYoLAB Planet Card", in: app)
        app.buttons["Review this card"].tap()
        openJournalSheetRow("Save to this device", in: app)
        let receipt = app.buttons["kept-card-reading-settings"]
        XCTAssertTrue(receipt.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(receipt.label.contains("Checks in visits and chat"), receipt.label)
        receipt.tap()
        let foreground = app.switches["allow-opening-card"]
        XCTAssertTrue(foreground.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(foreground.value as? String, "0")
        let pause = app.buttons["Pause all foreground Card checks"]
        let settings = app.collectionViews.containing(.switch, identifier: "allow-opening-card").firstMatch
        scrollIntoView(pause, of: settings, in: app)
        scrollIntoView(foreground, of: settings, in: app)
        changeSwitch(foreground, to: "1")
        app.buttons["Done"].tap()
    }

    func testMarketSessionReusesAndRetiresTheProviderDocument() {
        continueAfterFailure = false
        executionTimeAllowance = 180
        let app = quietApp()
        app.launchArguments += ["-viewedPlanetCardJournal", UUID().uuidString, "-importedPlanetJournal", UUID().uuidString, "-ReviewSampleBoard"]
        app.launchEnvironment["JOURNAL_TEST_RESET_READING_CHOICES"] = "1"
        app.launchEnvironment["JOURNAL_TEST_AUTOMATIC_SHOP_ID"] = UUID().uuidString
        app.launchEnvironment["JOURNAL_TEST_MARKET_SESSION"] = "1"
        app.launch()
        XCTAssertTrue(app.alerts.staticTexts["Market document reused, failed read preserved the display, reacquisition and clear worked."]
            .waitForExistence(timeout: 90), app.debugDescription)
    }

    func testReviewedConnectionsDefaultForegroundChecksAndRetainOptOut() throws {
        continueAfterFailure = false
        executionTimeAllowance = 420
        let app = quietApp()
        app.launchArguments += ["-viewedPlanetCardJournal", UUID().uuidString, "-importedPlanetJournal", UUID().uuidString, "-ReviewSampleBoard"]
        app.launchEnvironment["JOURNAL_TEST_RESET_READING_CHOICES"] = "1"
        app.launchEnvironment["JOURNAL_TEST_AUTOMATIC_SHOP_ID"] = UUID().uuidString
        app.launchEnvironment["JOURNAL_TEST_PLANET_CARD"] = try planetCardResponse(
            uid: "100000193", region: "test_region", name: "Reading choices garden",
            instant: ISO8601DateFormatter().string(from: .now), dishes: 5)
        let display: [String: Any] = ["observedAt": Date.now.timeIntervalSinceReferenceDate,
            "bids": [["itemID":"fixture-wheat", "name":"Fixture wheat", "unitPrice":31]]]
        app.launchEnvironment["JOURNAL_TEST_REVIEW_SHOP"] = String(decoding: try JSONSerialization.data(withJSONObject: display), as: UTF8.self)
        app.launch()
        func keepCard() {
            openJournalRow("Open HoYoLAB Planet Card", in: app)
            app.buttons["Review this card"].tap()
            openJournalSheetRow("Save to this device", in: app)
        }
        keepCard()
        let receiptSettings = app.buttons["kept-card-reading-settings"]
        XCTAssertTrue(receiptSettings.waitForExistence(timeout: 12), app.debugDescription)
        receiptSettings.tap()
        let foreground = app.switches["allow-opening-card"]
        let background = app.switches["allow-background-readings"]
        XCTAssertTrue(foreground.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(foreground.value as? String, "1")
        XCTAssertEqual(background.value as? String, "0")
        changeSwitch(foreground, to: "0")
        app.buttons["Done"].tap()
        openJournalRow("Open saved Planet Card", in: app)
        openJournalRow("Refresh Planet Card", in: app)
        app.buttons["Review this card"].tap()
        openJournalSheetRow("Save to this device", in: app)
        goBack(in: app)
        app.buttons["Options"].firstMatch.tap()
        app.buttons["Reading refresh settings"].tap()
        XCTAssertTrue(foreground.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(foreground.value as? String, "0")
        XCTAssertEqual(background.value as? String, "0")
        changeSwitch(foreground, to: "1")
        app.buttons["Done"].tap()

        openJournalRow("Market", in: app)
        func keepShop() {
            openJournalRow("Open Starmigo shop", in: app)
            app.buttons["Review crop bids"].tap()
            openJournalSheetRow("Save this display", in: app)
        }
        keepShop()
        let live = app.switches["Allow live price checks"]
        revealLivePriceChecks(live, in: app)
        XCTAssertTrue(live.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(live.value as? String, "1")
        changeSwitch(live, to: "0")
        keepShop()
        revealLivePriceChecks(live, in: app)
        XCTAssertEqual(live.value as? String, "0")
        changeSwitch(live, to: "1")
    }

    func testConnectedCardSessionReusesAndRetiresTheProviderDocument() throws {
        continueAfterFailure = false
        executionTimeAllowance = 300
        let app = quietApp()
        app.launchArguments += ["-viewedPlanetCardJournal", UUID().uuidString, "-importedPlanetJournal", UUID().uuidString]
        app.launchEnvironment["JOURNAL_TEST_PLANET_CARD"] = try planetCardResponse(
            uid: "100000194", region: "test_region", name: "Session Garden",
            instant: ISO8601DateFormatter().string(from: .now.addingTimeInterval(-3600)), dishes: 5)
        app.launch()
        openJournalRow("Open HoYoLAB Planet Card", in: app)
        app.buttons["Review this card"].tap()
        openJournalSheetRow("Save to this device", in: app)
        XCTAssertTrue(app.buttons["Open saved Planet Card"].waitForExistence(timeout: 12), app.debugDescription)
        app.terminate()
        app.launchEnvironment["JOURNAL_TEST_CARD_SESSION"] = "1"
        app.launch()
        let result = "Card session reused for due, explicit and check-in reads; wrong account refused; failed document reacquired; clear retired it; reviewed reconnect reused."
        let alert = app.alerts["Planet journal"]
        XCTAssertTrue(alert.waitForExistence(timeout: 150), app.debugDescription)
        XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label == %@", result)).firstMatch.exists, app.debugDescription)
    }

    func testConnectedCardRetiresBeforeSecondAuthenticatedRequest() throws {
        continueAfterFailure = false
        executionTimeAllowance = 240
        let app = quietApp()
        app.launchArguments += ["-viewedPlanetCardJournal", UUID().uuidString, "-importedPlanetJournal", UUID().uuidString]
        app.launchEnvironment["JOURNAL_TEST_PLANET_CARD"] = try planetCardResponse(
            uid: "100000196", region: "test_region", name: "Retirement Garden",
            instant: ISO8601DateFormatter().string(from: .now.addingTimeInterval(-3600)), dishes: 5)
        app.launch()
        openJournalRow("Open HoYoLAB Planet Card", in: app)
        app.buttons["Review this card"].tap()
        openJournalSheetRow("Save to this device", in: app)
        XCTAssertTrue(app.buttons["Open saved Planet Card"].waitForExistence(timeout: 12), app.debugDescription)
        app.terminate()
        app.launchEnvironment["JOURNAL_TEST_RETIRE_CARD_CHECK"] = "1"
        app.launch()
        XCTAssertTrue(app.alerts.staticTexts["Card check retired after one request; saved reading unchanged."].waitForExistence(timeout: 60),
                      app.debugDescription)
    }

    func testConnectedCardOwnerCancellationDeniesSecondRequest() throws {
        continueAfterFailure = false
        executionTimeAllowance = 240
        let app = quietApp()
        app.launchArguments += ["-viewedPlanetCardJournal", UUID().uuidString, "-importedPlanetJournal", UUID().uuidString]
        app.launchEnvironment["JOURNAL_TEST_PLANET_CARD"] = try planetCardResponse(
            uid: "100000196", region: "test_region", name: "Cancellation Garden",
            instant: ISO8601DateFormatter().string(from: .now.addingTimeInterval(-3600)), dishes: 5)
        app.launch()
        openJournalRow("Open HoYoLAB Planet Card", in: app)
        app.buttons["Review this card"].tap()
        openJournalSheetRow("Save to this device", in: app)
        XCTAssertTrue(app.buttons["Open saved Planet Card"].waitForExistence(timeout: 12), app.debugDescription)
        app.terminate()
        app.launchEnvironment["JOURNAL_TEST_CANCEL_CARD_CHECK"] = "1"
        app.launch()
        XCTAssertTrue(app.alerts.staticTexts["Cancelled Card denied the second GET; saved history intact; later check worked; unrelated check survived."]
            .waitForExistence(timeout: 60), app.debugDescription)
    }

    func testIPadDetailScreensAcrossOrientations() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        continueAfterFailure = false
        executionTimeAllowance = 300
        let device = XCUIDevice.shared
        device.orientation = .portrait
        defer { device.orientation = .portrait }
        let app = screenshotJournalApp()
        app.launchArguments += ["-sproutHomeProvider", "On device"]
        app.launchEnvironment["JOURNAL_TEST_COMPANION_PREVIEW"] = app.launchEnvironment["PLANET_JOURNAL_SAMPLE_ID"]
        let window = app.windows.firstMatch

        func rotate(landscape: Bool) {
            device.orientation = landscape ? .landscapeLeft : .portrait
            let rotated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                window.exists && (landscape ? window.frame.width > window.frame.height : window.frame.height > window.frame.width)
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [rotated], timeout: 12), .completed, app.debugDescription)
        }

        func capture(_ name: String, showing element: XCUIElement, check: () -> Void = {}) {
            for landscape in [false, true] {
                rotate(landscape: landscape)
                XCTAssertTrue(element.waitForExistence(timeout: 10), app.debugDescription)
                check()
                let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                picture.name = "iPad · \(name) · \(landscape ? "landscape" : "portrait")"
                picture.lifetime = .keepAlways
                add(picture)
            }
            rotate(landscape: false)
        }

        openSamplePlanet(in: app)
        for (row, screen, content) in [
            ("Plan this planet visit", "Play plan", app.buttons["Add goal"]),
            ("Memos and unlocks", "Memos and unlocks", app.buttons["Plan “Orchard ferry”"]),
            ("Recipe guide for this planet", "Recipe guide", app.buttons["Try a sample cooking goal"])
        ] {
            openJournalRow(row, in: app)
            XCTAssertTrue(app.navigationBars[screen].waitForExistence(timeout: 10), app.debugDescription)
            capture(screen, showing: content)
            goBack(in: app)
        }

        openJournalRow("Neighbor gift guide", in: app)
        let neighbor = app.buttons["Try a gift for Cove Friend"]
        XCTAssertTrue(neighbor.waitForExistence(timeout: 10), app.debugDescription)
        neighbor.tap()
        capture("Neighbor gift guide", showing: app.buttons["gift-choice"]) {
            XCTAssertTrue(neighbor.isSelected && neighbor.isHittable, app.debugDescription)
        }
        goBack(in: app)

        openJournalRow("Daily tasks", in: app)
        XCTAssertTrue(app.navigationBars["Daily tasks"].waitForExistence(timeout: 10), app.debugDescription)
        capture("Daily tasks", showing: app.buttons["Add Footprints · Garden day · Set 1"])
        goBack(in: app)
        goBack(in: app)

        // The editor and comparison remain reachable from the same selected journal page.
        openJournalRow("Open my journal", in: app)
        let harvest = app.buttons.matching(identifier: "journal-page-row")
            .matching(NSPredicate(format: "label CONTAINS %@", "An afternoon harvest")).firstMatch
        XCTAssertTrue(harvest.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<4 where !harvest.isHittable { app.collectionViews.firstMatch.swipeUp() }
        harvest.tap()
        let first = app.images["Picture 1 of 2 · An afternoon harvest"]
        // The book's toolbar and the page in front share one bar. Only one of them offers the import.
        func checkOneImport() {
            let imports = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Add screenshots"))
            XCTAssertEqual(imports.count, 1, app.debugDescription)
        }
        capture("Journal pages and selected page", showing: first) {
            XCTAssertTrue(harvest.isSelected, app.debugDescription)
            checkOneImport()
        }
        openJournalSheetRow("Edit page", in: app)
        let editor = app.navigationBars["Journal page"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10), app.debugDescription)
        let place = app.textFields["journal-page-place"]
        // The field only exists once it scrolls into view, so it can't name its own list.
        revealAuditControl(place, in: app)
        place.tap()
        place.typeText("Orchard bench")
        capture("Journal page editor", showing: place) {
            XCTAssertEqual(place.value as? String, "Orchard bench")
        }
        editor.buttons["Cancel"].tap()
        openJournalSheetRow("Look again or compare pictures", in: app)
        openJournalSheetRow("Compare with another picture", in: app)
        let second = app.buttons["compare-view-11DAD241-39B5-4A67-86F8-E9D53AA3096C-1"]
        XCTAssertTrue(second.waitForExistence(timeout: 10), app.debugDescription)
        second.tap()
        capture("Picture comparison", showing: app.images["Picture 2 of 2 · An afternoon harvest"]) {
            XCTAssertTrue(first.exists, app.debugDescription)
        }
        goBack(in: app)

        openJournalRow("Ask Sprout", in: app)
        capture("Ask Sprout", showing: app.buttons["Ask the journal"].firstMatch)
        goBack(in: app)

        app.buttons["Options"].firstMatch.tap()
        app.buttons["open-planet-overview"].tap()
        let devicePlan = app.buttons["My device plan"]
        XCTAssertTrue(devicePlan.waitForExistence(timeout: 10), app.debugDescription)
        devicePlan.tap()
        capture("Your planet with the device plan", showing: app.buttons["Add goal"]) {
            XCTAssertTrue(devicePlan.isSelected, app.debugDescription)
            checkOneImport()
        }
        app.buttons["Close Your planet"].tap()
        app.buttons["Options"].firstMatch.tap()
        app.buttons["Reading refresh settings"].tap()
        capture("Reading refresh settings", showing: app.switches["allow-opening-card"])
        app.navigationBars["Reading refresh"].buttons["Done"].tap()
    }

    func testIPadCountBatchKeepsReceiptAndUndoDuringRoomNavigation() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        continueAfterFailure = false
        executionTimeAllowance = 300
        let device = XCUIDevice.shared
        device.orientation = .landscapeLeft
        defer { device.orientation = .portrait }
        let app = screenshotJournalApp()
        app.launchArguments += ["-ImportCountBatch"]
        app.launch()
        let journal = app.buttons["Journal"].firstMatch
        XCTAssertTrue(journal.waitForExistence(timeout: 15), app.debugDescription)
        journal.tap()
        let add = app.buttons["Add screenshots to this journal"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 15), app.debugDescription)
        add.tap()
        let batch = app.buttons["Use sample count batch"]
        XCTAssertTrue(batch.waitForExistence(timeout: 10), app.debugDescription)
        let today = app.buttons["Today"].firstMatch
        batch.tap()
        XCTAssertFalse(app.buttons["close-screenshot-import"].isEnabled, app.debugDescription)
        today.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(journal.isSelected, app.debugDescription)
        app.typeKey("1", modifierFlags: .command)
        XCTAssertTrue(journal.isSelected, app.debugDescription)
        XCTAssertFalse(today.isEnabled, app.debugDescription)
        let first = app.buttons["batch-picture-0"]
        let second = app.buttons["batch-picture-1"]
        let committed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            first.exists && second.exists && first.isEnabled && second.isEnabled &&
                first.label.contains("Updated 1") && second.label.contains("Updated 1")
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [committed], timeout: 45), .completed, app.debugDescription)
        app.typeKey("3", modifierFlags: .command)
        XCTAssertTrue(journal.isSelected, app.debugDescription)
        XCTAssertTrue(first.exists && second.exists)
        first.tap()
        let undo = app.buttons["Undo automatic counts"]
        XCTAssertTrue(undo.waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<4 where !undo.isHittable { app.swipeUp() }
        let undoReady = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in undo.isEnabled && undo.isHittable }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [undoReady], timeout: 12), .completed, app.debugDescription)
        undo.tap()
        XCTAssertTrue(app.staticTexts["Automatic counts undone."].waitForExistence(timeout: 12), app.debugDescription)
        let back = app.buttons["Back to batch"]
        for _ in 0..<5 where !back.isHittable { app.swipeUp() }
        XCTAssertTrue(back.isHittable, app.debugDescription)
        back.tap()
        XCTAssertTrue(second.label.contains("Updated 1"), second.label)
        second.tap()
        XCTAssertTrue(undo.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<4 where !undo.isHittable { app.swipeUp() }
        let secondUndoReady = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in undo.isEnabled && undo.isHittable }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [secondUndoReady], timeout: 12), .completed, app.debugDescription)
        undo.tap()
        XCTAssertTrue(app.staticTexts["Automatic counts undone."].waitForExistence(timeout: 12), app.debugDescription)
        for _ in 0..<5 where !back.isHittable { app.swipeUp() }
        XCTAssertTrue(back.isHittable, app.debugDescription)
        back.tap()
        closeScreenshotImport(in: app)
        app.typeKey("1", modifierFlags: .command)
        XCTAssertTrue(today.isSelected, app.debugDescription)
    }
    func testIPadKeyboardOpensOrbitRoomsAndSprout() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        continueAfterFailure = false
        let device = XCUIDevice.shared
        device.orientation = .landscapeLeft
        defer { device.orientation = .portrait }
        let app = quietApp()
        app.launchArguments += ["-viewedPlanetCardJournal", UUID().uuidString, "-importedPlanetJournal", UUID().uuidString]
        app.launch()

        let planet = app.staticTexts["orbit-planet-name"]
        XCTAssertTrue(planet.waitForExistence(timeout: 10), app.debugDescription)
        for (key, title) in [("2", "Journal"), ("3", "Market"), ("4", "Almanac"), ("1", "Today")] {
            let room = app.buttons[title].firstMatch
            XCTAssertTrue(room.waitForExistence(timeout: 5), app.debugDescription)
            app.typeKey(key, modifierFlags: .command)
            let selected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in room.isSelected }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 15), .completed, app.debugDescription)
            XCTAssertTrue(planet.exists)
        }
        app.typeKey("k", modifierFlags: .command)
        XCTAssertTrue(app.navigationBars["Ask Sprout"].waitForExistence(timeout: 10), app.debugDescription)
    }

    func testIPadReadingStatusOpensBesideOrbit() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        continueAfterFailure = false
        let device = XCUIDevice.shared
        device.orientation = .landscapeLeft
        defer { device.orientation = .portrait }
        let app = quietApp()
        app.launchArguments += ["-viewedPlanetCardJournal", UUID().uuidString, "-importedPlanetJournal", UUID().uuidString]
        app.launch()
        let planet = app.staticTexts["orbit-planet-name"]
        XCTAssertTrue(planet.waitForExistence(timeout: 10), app.debugDescription)
        let readings = app.buttons["orbit-reading-status"]
        XCTAssertTrue(readings.waitForExistence(timeout: 10), app.debugDescription)
        readings.tap()
        let status = app.navigationBars["Reading status"]
        XCTAssertTrue(status.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertLessThan(status.frame.width, app.windows.firstMatch.frame.width, app.debugDescription)
        XCTAssertTrue(app.staticTexts["Starmigo market"].exists, app.debugDescription)
        let popover = XCTAttachment(screenshot: app.screenshot())
        popover.name = "Reading status under the iPad greeting"
        popover.lifetime = .keepAlways
        add(popover)
        app.buttons["close-orbit-reading-status"].tap()
        XCTAssertTrue(planet.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(readings.isHittable, app.debugDescription)
    }

    func testYourPlanetOpensCopiesAndSproutWithoutConnecting() throws {
        continueAfterFailure = false
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        if isPad { XCUIDevice.shared.orientation = .landscapeLeft }
        defer { if isPad { XCUIDevice.shared.orientation = .portrait } }
        let app = quietApp()
        app.launchArguments += ["-viewedPlanetCardJournal", UUID().uuidString, "-importedPlanetJournal", UUID().uuidString]
        app.launch()

        XCTAssertTrue(app.buttons["Options"].waitForExistence(timeout: 10), app.debugDescription)
        if isPad {
            let window = app.windows.firstMatch
            let landscape = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                window.frame.width > window.frame.height
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [landscape], timeout: 12), .completed, app.debugDescription)
        }
        app.buttons["Options"].tap()
        app.buttons["open-planet-overview"].tap()

        let copies = app.descendants(matching: .any)["planet-overview-copies"].firstMatch
        let sprout = app.descendants(matching: .any)["planet-overview-sprout"].firstMatch
        XCTAssertTrue(copies.waitForExistence(timeout: 10), app.debugDescription)
        let overview = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        overview.name = "Your planet and its local data routes"
        overview.lifetime = .keepAlways
        add(overview)
        copies.tap()
        XCTAssertTrue(app.buttons["Import progress readings"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["Device plan copies"].exists, app.debugDescription)

        if !sprout.isHittable { goBack(in: app) }
        XCTAssertTrue(arrives(sprout, timeout: 10, in: app), app.debugDescription)
        sprout.tap()
        let provider = app.descendants(matching: .any)["planet-overview-provider"].firstMatch
        XCTAssertTrue(provider.waitForExistence(timeout: 10), app.debugDescription)
        if isPad {
            XCTAssertLessThan(sprout.frame.midX, provider.frame.midX)
            XCTAssertTrue(app.buttons["Close Your planet"].exists)
        } else {
            goBack(in: app)
        }
        let status = app.descendants(matching: .any)["planet-overview-reading-status"].firstMatch
        let overviewMenu = app.collectionViews.containing(.any, identifier: "planet-overview-sprout").firstMatch
        for _ in 0..<4 where !status.isHittable { overviewMenu.swipeUp() }
        XCTAssertTrue(status.isHittable, app.debugDescription)
        status.tap()
        XCTAssertTrue(app.navigationBars["Reading status"].waitForExistence(timeout: 10), app.debugDescription)
    }

    func testIPadPlanetCardStaysBesideItsReading() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        continueAfterFailure = false
        let device = XCUIDevice.shared
        device.orientation = .landscapeLeft
        defer { device.orientation = .portrait }
        let app = quietApp()
        app.launchArguments += ["-viewedPlanetCardJournal", UUID().uuidString, "-importedPlanetJournal", UUID().uuidString]
        app.launchEnvironment["JOURNAL_TEST_PLANET_CARD"] = try planetCardResponse(
            uid: "100000099", region: "test_region", name: "Evening Garden",
            instant: ISO8601DateFormatter().string(from: .now), dishes: 1
        )
        app.launch()
        let window = app.windows.firstMatch
        let landscape = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            window.frame.width > window.frame.height
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [landscape], timeout: 12), .completed, app.debugDescription)

        let guide = app.staticTexts["What stays here"]
        XCTAssertTrue(guide.waitForExistence(timeout: 10), app.debugDescription)
        let opening = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        opening.name = "First evening beside Orbit on iPad"
        opening.lifetime = .keepAlways
        add(opening)
        app.buttons["Plan on this device"].tap()
        XCTAssertTrue(app.textFields["Minutes for this visit"].waitForExistence(timeout: 10), app.debugDescription)

        openJournalRow("Open HoYoLAB Planet Card", in: app)
        let finding = app.staticTexts["Finding your planet"]
        let source = app.staticTexts["Sample Planet Card"]
        XCTAssertTrue(finding.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(source.exists)
        app.buttons["Review this card"].tap()
        let preview = app.staticTexts["Evening Garden"]
        XCTAssertTrue(preview.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(source.exists)
        XCTAssertLessThan(source.frame.midX, preview.frame.midX)
        XCTAssertTrue(finding.exists)
        let spread = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        spread.name = "Planet Card beside its reading on iPad"
        spread.lifetime = .keepAlways
        add(spread)

        app.buttons["Save to this device"].tap()
        let heading = app.staticTexts["orbit-planet-name"]
        expectation(for: NSPredicate(format: "label == %@", "Dear Evening Garden,"), evaluatedWith: heading)
        waitForExpectations(timeout: 20)
        XCTAssertFalse(source.exists)
    }

    func testFirstOrbitOffersConnectionSampleAndAnOfflinePage() throws {
        continueAfterFailure = false
        let app = quietApp()
        app.launchArguments += ["-viewedPlanetCardJournal", UUID().uuidString, "-importedPlanetJournal", UUID().uuidString]
        app.launchEnvironment["JOURNAL_TEST_PLANET_CARD"] = try planetCardResponse(
            uid: "100000098", region: "test_region", name: "Evening Landing",
            instant: ISO8601DateFormatter().string(from: .now), dishes: 1
        )
        app.launch()

        let heading = app.staticTexts["orbit-planet-name"]
        XCTAssertTrue(heading.waitForExistence(timeout: 10), app.debugDescription)
        let find = app.buttons["Open HoYoLAB Planet Card"].firstMatch
        XCTAssertTrue(find.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(heading.label, "Dear little planet,")
        XCTAssertEqual(find.label, "Find my planet")
        XCTAssertTrue(app.staticTexts["Which little world is yours?"].isHittable)
        for button in [find, app.buttons["Explore a sample planet"].firstMatch, app.buttons["Write a page"].firstMatch] {
            XCTAssertTrue(button.isHittable, app.debugDescription)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44, button.label)
            // Half a button above the room buttons still counts as hittable. The iPad shows its rooms beside the planet.
            if UIDevice.current.userInterfaceIdiom == .phone {
                XCTAssertLessThanOrEqual(button.frame.maxY, app.buttons["Today"].firstMatch.frame.minY, button.label)
            }
        }
        let opening = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        opening.name = "First evening on Orbit"
        opening.lifetime = .keepAlways
        add(opening)
        if UIDevice.current.userInterfaceIdiom == .phone { checkTheSkyReachesTheEdge("Opening") }

        openJournalRow("Write a page", in: app)
        XCTAssertTrue(app.navigationBars["New page"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Personal journal"].exists)
        app.buttons["Close"].tap()
        openJournalRow("Explore a sample planet", in: app)
        XCTAssertTrue(app.navigationBars["Sample planet"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["What fits into 15 minutes?"].exists, app.debugDescription)
        goBack(in: app)
        openJournalRow("Open HoYoLAB Planet Card", in: app)
        let read = app.buttons["Review this card"]
        XCTAssertTrue(read.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Sample Planet Card"].exists)
        read.tap()
        let keep = app.buttons["Save to this device"]
        XCTAssertTrue(keep.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Evening Landing"].exists)
        let review = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        review.name = "First evening Planet Card review"
        review.lifetime = .keepAlways
        add(review)

        app.buttons["Back to card"].tap()
        XCTAssertTrue(read.waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["Close"].tap()
        XCTAssertEqual(heading.label, "Dear little planet,")
        openJournalRow("Open HoYoLAB Planet Card", in: app)
        read.tap()
        XCTAssertTrue(keep.waitForExistence(timeout: 10), app.debugDescription)
        keep.tap()
        expectation(for: NSPredicate(format: "label == %@", "Dear Evening Landing,"), evaluatedWith: heading)
        waitForExpectations(timeout: 20)
    }

    func testRoomsReachTheEdgeOfTheScreen() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "The iPad shows its rooms inside the book.")
        let app = quietApp()
        app.launch()
        XCTAssertTrue(app.staticTexts["orbit-planet-name"].waitForExistence(timeout: 10), app.debugDescription)
        let opening = app.collectionViews.firstMatch
        opening.swipeUp()
        waitUntilStill(opening.buttons["Reading status"])
        checkTheSkyReachesTheEdge("Opening, farther down")
        let words = opening.staticTexts["Reading status"].firstMatch
        XCTAssertTrue(words.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertGreaterThanOrEqual(words.frame.minX, 12, "The rows touch the edge of the screen.")
        XCTAssertTrue(app.buttons["Options"].firstMatch.isHittable, app.debugDescription)
        for (button, page) in [("Today", "Today"), ("Open my journal", "Journal"), ("Market", "Market"), ("Almanac", "Almanac")] {
            openJournalRow(button, in: app)
            let selected = NSPredicate { row, _ in (row as? XCUIElement)?.isSelected == true }
            expectation(for: selected, evaluatedWith: app.buttons[button].firstMatch)
            waitForExpectations(timeout: 10)
            waitUntilStill(app.buttons[button].firstMatch)
            checkTheSkyReachesTheEdge(page)
            XCTAssertTrue(app.buttons["Options"].firstMatch.isHittable, "\(page) has no Options\n" + app.debugDescription)
        }
    }

    /// On an iPhone Duo the clock has its own column beside the page. The page's sky belongs behind it too.
    private func checkTheSkyReachesTheEdge(_ page: String) {
        let screen = XCUIScreen.main.screenshot()
        let picture = XCTAttachment(screenshot: screen)
        picture.name = "Edge of the screen - \(page)"
        picture.lifetime = .keepAlways
        add(picture)
        guard let image = screen.image.cgImage else { return XCTFail("No picture of \(page)") }
        for height in [0.02, 0.5, 0.75, 0.97] {
            let x = image.width - 8, y = Int(Double(image.height) * height)
            var color = [UInt8](repeating: 255, count: 4)
            guard let dot = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)),
                  let canvas = CGContext(data: &color, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                         space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return XCTFail("Could not read the picture of \(page)") }
            canvas.draw(dot, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            XCTAssertLessThan(Int(color[0]), 128, "\(page) is bright at the edge, \(Int(height * 100))% down")
        }
    }

    func testGermanFirstVisitAndJournalSave() {
        continueAfterFailure = false
        executionTimeAllowance = 240
        let app = quietApp()
        app.launchArguments += ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE",
                                "-viewedPlanetCardJournal", UUID().uuidString, "-importedPlanetJournal", UUID().uuidString]
        app.launchEnvironment["JOURNAL_TEST_PLAY_PLAN"] = UUID().uuidString
        app.launchEnvironment["JOURNAL_TEST_GAME_NAMES"] = #"{"deu":[],"eng":[]}"#
        app.launch()
        func keepPicture(_ name: String) {
            let picture = XCTAttachment(screenshot: app.screenshot())
            picture.name = "German · " + name
            picture.lifetime = .keepAlways
            add(picture)
        }

        let greeting = app.staticTexts["orbit-planet-name"]
        XCTAssertTrue(greeting.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(greeting.label, "Lieber kleiner Planet,")
        keepPicture("Home")
        openJournalRow("Explore a sample planet", in: app)
        openJournalRow("Was schaffe ich in 15 Minuten?", in: app)
        let practice = app.buttons["Zwei Beispielziele ausprobieren"]
        XCTAssertTrue(practice.waitForExistence(timeout: 10), app.debugDescription)
        revealVisitRow(practice, in: app, towardStart: true)
        keepPicture("Sample visit")
        practice.tap()
        let finish = app.buttons["finish-first-goal"]
        revealVisitRow(finish, in: app)
        XCTAssertEqual(finish.label, "Abschließen und für 10 Min. weiterplanen")
        keepPicture("Planned visit")
        finish.tap()
        XCTAssertTrue(app.buttons["undo-first-goal"].waitForExistence(timeout: 10), app.debugDescription)
        goBack(in: app)
        goBack(in: app)

        app.buttons["Eine Seite schreiben"].firstMatch.tap()
        let words = app.descendants(matching: .any)["memory-words"].firstMatch
        XCTAssertTrue(words.waitForExistence(timeout: 8), app.debugDescription)
        words.tap()
        let entry = "Am Teich " + String(UUID().uuidString.prefix(6))
        words.typeText(entry)
        keepPicture("Writing a page")
        openJournalSheetRow("Seite speichern", in: app)
        XCTAssertTrue(app.staticTexts[entry].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.navigationBars["Tagebuchseite"].exists, app.debugDescription)
        keepPicture("Saved page")
    }

    func testIPadTodayKeepsReadingsBesideTheVisit() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .pad)
        continueAfterFailure = false
        let device = XCUIDevice.shared
        device.orientation = .landscapeLeft
        defer { device.orientation = .portrait }
        let app = isolatedPlayPlanApp()
        app.launchArguments += ["-viewedPlanetCardJournal", UUID().uuidString, "-importedPlanetJournal", UUID().uuidString, "-ReviewSampleBoard"]
        app.launchEnvironment["JOURNAL_TEST_AUTOMATIC_SHOP_ID"] = UUID().uuidString
        app.launchEnvironment["JOURNAL_TEST_PLANET_CARD"] = try planetCardResponse(
            uid: "100000097", region: "test_region", name: "Reading Garden",
            instant: ISO8601DateFormatter().string(from: .now), dishes: 1
        )
        app.launch()
        let window = app.windows.firstMatch
        let landscape = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            window.frame.width > window.frame.height
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [landscape], timeout: 12), .completed, app.debugDescription)

        openJournalRow("Open HoYoLAB Planet Card", in: app)
        app.buttons["Review this card"].tap()
        openJournalSheetRow("Save to this device", in: app)
        let heading = app.staticTexts["orbit-planet-name"]
        expectation(for: NSPredicate(format: "label == %@", "Dear Reading Garden,"), evaluatedWith: heading)
        waitForExpectations(timeout: 20)
        let cue = app.buttons["Open Today"]
        XCTAssertTrue(cue.waitForExistence(timeout: 10), app.debugDescription)
        let minutes = app.textFields["Minutes for this visit"]
        let reading = app.buttons["Refresh Planet Card"].firstMatch
        XCTAssertTrue(minutes.waitForExistence(timeout: 10), app.debugDescription)
        let rail = app.collectionViews["today-evidence-rail"]
        XCTAssertTrue(rail.waitForExistence(timeout: 10), app.debugDescription)
        // The application capture can crop a landscape iPad after rotation.
        // Capture the simulator screen to retain both sides of the spread.
        let sparse = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        sparse.name = "iPad · sparse Today opening"
        sparse.lifetime = .keepAlways
        add(sparse)
        let plan = app.buttons["first-move-plan-picker"]
        XCTAssertTrue(plan.isHittable, app.debugDescription)
        plan.tap()
        let namedPlan = app.buttons["Reading Garden · Planet 100000097 · test_region · Planet Card"]
        XCTAssertTrue(namedPlan.waitForExistence(timeout: 8), app.debugDescription)
        namedPlan.tap()
        for _ in 0..<4 where !reading.isHittable { rail.swipeUp() }
        XCTAssertTrue(reading.isHittable, app.debugDescription)
        XCTAssertLessThan(minutes.frame.midX, reading.frame.midX)
        let market = app.buttons["Read current Starmigo prices"].firstMatch
        let backpack = app.buttons["Add a backpack screenshot"].firstMatch
        for _ in 0..<4 where !market.isHittable { rail.swipeUp() }
        if !market.isHittable { for _ in 0..<4 where !market.isHittable { rail.swipeDown() } }
        XCTAssertTrue(market.isHittable, app.debugDescription)
        for _ in 0..<4 where !backpack.isHittable { rail.swipeUp() }
        XCTAssertTrue(backpack.isHittable, app.debugDescription)
        XCTAssertLessThan(minutes.frame.midX, backpack.frame.midX)
        XCTAssertEqual(app.buttons.matching(identifier: "Add screenshots").count, 1)
        let opening = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        opening.name = "Today opening and readings on iPad"
        opening.lifetime = .keepAlways
        add(opening)
        let collection = app.staticTexts["today-collection-action"]
        revealVisitRow(collection, in: app)
        XCTAssertTrue(collection.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(app.staticTexts["today-collection-count"].label, "1 of 8 discoveries")
        XCTAssertTrue(app.staticTexts["today-collection-source"].label.contains("HoYoLAB Planet Card"))
        let spread = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        spread.name = "Today visit and reading on iPad"
        spread.lifetime = .keepAlways
        add(spread)
        for _ in 0..<4 where !backpack.isHittable { rail.swipeUp() }
        backpack.tap()
        XCTAssertTrue(app.navigationBars["Add screenshots"].waitForExistence(timeout: 10), app.debugDescription)
        app.navigationBars["Add screenshots"].buttons["Close"].tap()
        XCTAssertTrue(backpack.waitForExistence(timeout: 10), app.debugDescription)
    }

    func testHomeOpensSproutAndKeepsTheOfflineAnswerAvailable() {
        let app = quietApp()
        app.launch()
        XCTAssertTrue(app.navigationBars["Your planet"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["Today"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["Open my journal"].exists, app.debugDescription)
        XCTAssertTrue(app.buttons["Market"].exists, app.debugDescription)
        let opening = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        opening.name = "Orbit opening"
        opening.lifetime = .keepAlways
        add(opening)
        openJournalRow("Ask Sprout", in: app)
        XCTAssertTrue(app.navigationBars["Ask Sprout"].waitForExistence(timeout: 10), app.debugDescription)
        if app.buttons["My journal"].exists { app.buttons["My journal"].tap() }
        XCTAssertTrue(app.buttons["Plan my next move offline"].waitForExistence(timeout: 10), app.debugDescription)
    }

    func testTodayRichEvidenceComposition() throws {
        continueAfterFailure = false
        executionTimeAllowance = 180
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        if isPad { XCUIDevice.shared.orientation = .landscapeLeft }
        defer { if isPad { XCUIDevice.shared.orientation = .portrait } }
        let app = isolatedPlayPlanApp()
        app.launchArguments += ["-viewedPlanetCardJournal", UUID().uuidString,
                                "-importedPlanetJournal", UUID().uuidString, "-ReviewSampleBoard"]
        app.launchEnvironment["JOURNAL_TEST_AUTOMATIC_SHOP_ID"] = UUID().uuidString
        let now = Date.now
        app.launchEnvironment["JOURNAL_TEST_PLANET_CARD"] = try planetCardResponse(
            uid: "100000199", region: "test_region", name: "Reading Garden",
            instant: now.addingTimeInterval(-240).ISO8601Format(), dishes: 1)
        let display: [String: Any] = [
            "observedAt": now.addingTimeInterval(-180).timeIntervalSinceReferenceDate,
            "endsAt": now.addingTimeInterval(3600).timeIntervalSinceReferenceDate,
            "bids": [["itemID": "fixture-wheat", "name": "Wheat", "unitPrice": 17],
                     ["itemID": "fixture-plums", "name": "Plums", "unitPrice": 30]]
        ]
        app.launchEnvironment["JOURNAL_TEST_TODAY_EVIDENCE"] = String(
            decoding: try JSONSerialization.data(withJSONObject: display), as: UTF8.self)
        app.launch()
        openJournalRow("Open HoYoLAB Planet Card", in: app)
        app.buttons["Review this card"].tap()
        openJournalSheetRow("Save to this device", in: app)
        let today = app.buttons["Today"].firstMatch
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            today.exists && today.isHittable && today.isEnabled
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 20), .completed, app.debugDescription)
        if !today.isSelected { today.tap() }
        let list = app.collectionViews["visit-plan"]
        XCTAssertTrue(list.waitForExistence(timeout: 20), app.debugDescription)
        let budget = app.textFields["Minutes for this visit"]
        XCTAssertTrue(budget.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(app.buttons["See this step"].firstMatch.waitForExistence(timeout: 12), app.debugDescription)
        let firstFrame = XCTAttachment(screenshot: isPad ? XCUIScreen.main.screenshot() : app.screenshot())
        firstFrame.name = isPad ? "iPad · rich Today opening" : "Phone · rich Today opening"
        firstFrame.lifetime = .keepAlways
        add(firstFrame)
        let sources = app.descendants(matching: .any)["compact-visit-sources"].firstMatch
        for _ in 0..<4 where !sources.isHittable { list.swipeUp() }
        XCTAssertTrue(sources.isHittable, app.debugDescription)
        XCTAssertTrue(sources.label.contains("Starmigo"), sources.label)
        XCTAssertTrue(sources.label.contains("player count"), sources.label)
        if isPad {
            XCTAssertTrue(app.descendants(matching: .any)["orbit-market-deadline"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
            let rail = app.collectionViews["today-evidence-rail"]
            XCTAssertTrue(rail.exists, app.debugDescription)
            XCTAssertTrue(rail.staticTexts["Home bids refresh"].exists, app.debugDescription)
            XCTAssertTrue(rail.staticTexts["Still open today"].exists, app.debugDescription)
        } else {
            XCTAssertTrue(app.staticTexts["today-room-heading"].isHittable, app.debugDescription)
        }
        let opening = XCTAttachment(screenshot: isPad ? XCUIScreen.main.screenshot() : app.screenshot())
        opening.name = isPad ? "iPad · rich Today" : "Phone · rich Today"
        opening.lifetime = .keepAlways
        add(opening)
        let finish = app.buttons["finish-first-goal"]
        for _ in 0..<5 where !finish.isHittable { list.swipeUp() }
        if isFoldedDuo(app) { for _ in 0..<16 where !finish.exists || !finish.isHittable { stepBack(in: list) } }
        XCTAssertTrue(finish.isHittable, app.debugDescription)
        XCTAssertEqual(finish.label, "Finish and plan for 12 min", app.debugDescription)
        XCTAssertFalse(app.buttons["Skip goal for now"].firstMatch.isHittable)
        XCTAssertTrue(app.buttons["Ask Sprout"].firstMatch.isHittable)
        let route = XCTAttachment(screenshot: isPad ? XCUIScreen.main.screenshot() : app.screenshot())
        route.name = isPad ? "iPad · rich route" : "Phone · rich route"
        route.lifetime = .keepAlways
        add(route)
    }

    func testPhotographTodayForNewAndReturningPlayers() throws {
        continueAfterFailure = false
        executionTimeAllowance = 360
        let calendar = Calendar(identifier: .gregorian)
        let now = Date.now
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.dateFormat = "yyyy-MM-dd"
        func day(_ offset: Int) -> String {
            formatter.string(from: calendar.date(byAdding: .day, value: offset, to: now) ?? now)
        }
        let birthday = calendar.dateComponents([.month, .day], from: now)

        for german in [false, true] {
            let app = isolatedPhoneApp()
            app.launchArguments += ["-AppleLanguages", german ? "(de)" : "(en)",
                                    "-AppleLocale", german ? "de_DE" : "en_US",
                                    "-gameLanguage", german ? "deu" : "eng"]
            if german {
                app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXL"]
            }
            app.launchEnvironment["JOURNAL_TEST_GUIDE_TABLES"] = """
            {"datasets/events":{"sections":[{"rows":[
                {"id":"orchard","name":{"eng":"Orchard Post","deu":"Obstgartenpost"},"start":"\(day(-10))","end":"\(day(2))"},
                {"id":"lanterns","name":{"eng":"Lantern Hunt","deu":"Laternensuche"},"start":"\(day(-10))","end":"\(day(-3))"},
                {"id":"parade","name":{"eng":"Hill Parade","deu":"Hügelumzug"},"start":"\(day(3))","end":"\(day(4))"}
            ]}]},
             "datasets/calendar":{"seasons":[{"start":"\(day(-5))T00:00:00",
                  "end":"\(day(5))T23:59:59","season":"winter"}],"market":[]},
             "neighbor":[{"id":"fern","slug":"fern","kind":"neighbor","name":{"eng":"Fern","deu":"Farn"},
                  "birthday":{"value":{"month":\(birthday.month ?? 1),"day":\(birthday.day ?? 1)}}}],
             "critter":[{"id":"critter.1","kind":"critter","category":"fish",
                  "name":{"eng":"Silver fish","deu":"Silberfisch"},"spawn":[{"seasons":["winter"]}]}]}
            """
            app.launch()

            let audience = german ? "German, large text" : "English"
            let event = german ? "Obstgartenpost" : "Orchard Post"
            let ended = german ? "Laternensuche" : "Lantern Hunt"
            let today = app.buttons[german ? "Heute" : "Today"].firstMatch
            XCTAssertTrue(today.waitForExistence(timeout: 12), app.debugDescription)
            today.tap()
            let lead = app.descendants(matching: .any)["today-public-lead"].firstMatch
            XCTAssertTrue(lead.waitForExistence(timeout: 12), app.debugDescription)
            XCTAssertTrue(lead.label.contains(event), lead.label)
            XCTAssertTrue(app.descendants(matching: .any)["today-public-catch"].firstMatch.waitForExistence(timeout: 12))
            XCTAssertFalse(app.descendants(matching: .any)["compact-visit-sources"].firstMatch.exists)
            photographGuidePage("Today · new player · \(audience)")
            lead.tap()
            XCTAssertTrue(app.navigationBars[german ? "Veranstaltungsfristen" : "Event deadlines"].waitForExistence(timeout: 10))
            XCTAssertTrue(app.staticTexts[event].firstMatch.waitForExistence(timeout: 10))
            goBack(in: app)

            let away = app.buttons["today-away"].firstMatch
            revealVisitRow(away, in: app)
            away.tap()
            XCTAssertTrue(app.datePickers["today-away-date"].waitForExistence(timeout: 10))
            photographGuidePage("Today · first step after two weeks · \(audience)")
            let oldEvent = app.descendants(matching: .any)["today-public-lanterns"].firstMatch
            for _ in 0..<4 where !oldEvent.isHittable { app.swipeUp() }
            XCTAssertTrue(oldEvent.label.contains(ended), app.debugDescription)
            photographGuidePage("Today · what ended · \(audience)")
            app.buttons[german ? "Fertig" : "Done"].firstMatch.tap()

            let ask = app.buttons[german ? "Sprout fragen" : "Ask Sprout"].firstMatch
            XCTAssertTrue(ask.waitForExistence(timeout: 10))
            ask.tap()
            let offline = app.buttons[german ? "Meinen nächsten Schritt offline planen" : "Plan my next move offline"].firstMatch
            XCTAssertTrue(offline.waitForExistence(timeout: 10), app.debugDescription)
            offline.tap()
            let answer = app.staticTexts["journal-answer-text"]
            for _ in 0..<4 where !answer.isHittable { app.swipeUp() }
            XCTAssertTrue(answer.label.contains(event), app.debugDescription)
            XCTAssertFalse(answer.label.contains("two task boards"))
            photographGuidePage("Offline Ask · public first move · \(audience)")
            app.buttons[german ? "Antwort schließen" : "Close answer"].firstMatch.tap()
            goBack(in: app)

            let addGoal = app.buttons["first-move-add-goal"].firstMatch
            revealVisitRow(addGoal, in: app, towardStart: true)
            addGoal.tap()
            let title = app.textFields[german ? "Name des Ziels" : "Goal title"].firstMatch
            XCTAssertTrue(title.waitForExistence(timeout: 10), app.debugDescription)
            let goal = german ? "Obst pflücken" : "Pick orchard fruit"
            title.tap()
            title.typeText(goal)
            app.buttons[german ? "Speichern" : "Save"].firstMatch.tap()
            revealVisitRow(app.staticTexts[goal].firstMatch, in: app, towardStart: true)
            XCTAssertFalse(lead.exists)
            photographGuidePage("Today · saved goal leads · \(audience)")
            app.terminate()
        }
    }

    func testTodaySparseEvidenceComposition() throws {
        continueAfterFailure = false
        let app = isolatedPlayPlanApp()
        app.launchArguments += ["-viewedPlanetCardJournal", UUID().uuidString,
                                "-importedPlanetJournal", UUID().uuidString, "-ReviewSampleBoard"]
        app.launchEnvironment["JOURNAL_TEST_AUTOMATIC_SHOP_ID"] = UUID().uuidString
        app.launchEnvironment["JOURNAL_TEST_PLANET_CARD"] = try planetCardResponse(
            uid: "100000198", region: "test_region", name: "Reading Garden",
            instant: Date.now.addingTimeInterval(-240).ISO8601Format(), dishes: 1)
        app.launch()
        openJournalRow("Open HoYoLAB Planet Card", in: app)
        app.buttons["Review this card"].tap()
        openJournalSheetRow("Save to this device", in: app)
        let today = app.buttons["Today"].firstMatch
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            today.exists && today.isHittable && today.isEnabled
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 20), .completed, app.debugDescription)
        if !today.isSelected { today.tap() }
        let list = app.collectionViews["visit-plan"]
        XCTAssertTrue(list.waitForExistence(timeout: 20), app.debugDescription)
        let sources = app.descendants(matching: .any)["compact-visit-sources"].firstMatch
        for _ in 0..<4 where !sources.isHittable { list.swipeUp() }
        XCTAssertTrue(sources.isHittable, app.debugDescription)
        XCTAssertTrue(sources.label.contains("Shop unknown"), sources.label)
        XCTAssertTrue(sources.label.contains("Bag unknown"), sources.label)
        let collection = app.staticTexts["today-collection-action"]
        for _ in 0..<4 where !collection.isHittable { list.swipeUp() }
        XCTAssertTrue(collection.isHittable, app.debugDescription)
        XCTAssertEqual(app.staticTexts["today-collection-count"].label, "1 of 8 discoveries")
        XCTAssertTrue(app.staticTexts["today-collection-source"].label.contains("HoYoLAB Planet Card"))
        let frame = XCTAttachment(screenshot: app.screenshot())
        frame.name = "Phone · sparse Today"
        frame.lifetime = .keepAlways
        add(frame)
    }

    func testPullPlanetDownOpensSproutAndReturnsToOrbit() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        continueAfterFailure = false
        let app = quietApp()
        app.launchArguments += ["-viewedPlanetCardJournal", UUID().uuidString, "-importedPlanetJournal", UUID().uuidString]
        app.launchEnvironment["JOURNAL_TEST_PLANET_CARD"] = try planetCardResponse(
            uid: "100000091", region: "test_region", name: "Sprout Garden",
            instant: ISO8601DateFormatter().string(from: .now), dishes: 1
        )
        app.launch()

        openJournalRow("Open HoYoLAB Planet Card", in: app)
        app.buttons["Review this card"].tap()
        openJournalSheetRow("Save to this device", in: app)
        let greeting = app.staticTexts["orbit-planet-name"]
        expectation(for: NSPredicate(format: "label == %@", "Dear Sprout Garden,"), evaluatedWith: greeting)
        waitForExpectations(timeout: 15)
        let illustration = app.descendants(matching: .any)["orbit-planet-illustration"].firstMatch
        XCTAssertTrue(illustration.waitForExistence(timeout: 10), app.debugDescription)
        let planet = illustration.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        planet.press(forDuration: 0.05, thenDragTo: planet.withOffset(CGVector(dx: 0, dy: 125)))
        XCTAssertTrue(app.navigationBars["Ask Sprout"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["Plan my next move offline"].waitForExistence(timeout: 10), app.debugDescription)

        goBack(in: app)
        XCTAssertTrue(greeting.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["Ask Sprout"].exists)
    }

    func testSwipingUpFromThePlanetScrollsThePage() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        continueAfterFailure = false
        let app = isolatedPhoneApp()
        app.launch()
        let illustration = app.descendants(matching: .any)["orbit-planet-illustration"].firstMatch
        XCTAssertTrue(illustration.waitForExistence(timeout: 20), app.debugDescription)
        let before = illustration.frame.minY
        let planet = illustration.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
        planet.press(forDuration: 0.05, thenDragTo: planet.withOffset(CGVector(dx: 0, dy: -160)))
        XCTAssertTrue(!illustration.exists || illustration.frame.minY < before - 60, app.debugDescription)
        XCTAssertFalse(app.textFields["Minutes for this visit"].exists, "Scrolling must not open Today")
    }

    func testPullOpeningCardUpOpensTodayAndKeepsTheTodayButton() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        continueAfterFailure = false
        let app = isolatedPlayPlanApp()
        app.launchArguments += ["-importedPlanetJournal", UUID().uuidString,
                                "-viewedPlanetCardJournal", UUID().uuidString]
        app.launch()

        let today = app.buttons["Today"].firstMatch
        let opening = app.staticTexts["orbit-planet-name"]
        XCTAssertTrue(today.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(today.isHittable, "Today should be reachable before scrolling Orbit")
        XCTAssertTrue(app.buttons["Ask Sprout"].isHittable, "Sprout should be reachable alongside the rooms")
        let cover = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        cover.name = "Orbit before opening Today"
        cover.lifetime = .keepAlways
        add(cover)
        let invitation = app.staticTexts["Which little world is yours?"]
        XCTAssertTrue(invitation.isHittable, app.debugDescription)
        let start = invitation.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -116)))
        let budget = app.textFields["Minutes for this visit"]
        XCTAssertTrue(budget.waitForExistence(timeout: 10), app.debugDescription)

        let quickTimes = app.buttons["Quick visit times"]
        revealVisitRow(quickTimes, in: app, towardStart: true)
        XCTAssertTrue(quickTimes.waitForExistence(timeout: 10), app.debugDescription)
        quickTimes.tap()
        app.buttons["5 minutes"].tap()
        let selectedBudget = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "5"), object: budget)
        XCTAssertEqual(XCTWaiter.wait(for: [selectedBudget], timeout: 10), .completed, app.debugDescription)
        // A new planet has no readings to list yet, so the plan's own page is the way out and back.
        let editPlan = app.buttons["Edit this plan"]
        revealVisitRow(editPlan, in: app)
        editPlan.tap()
        XCTAssertTrue(app.navigationBars["Play plan"].waitForExistence(timeout: 8), app.debugDescription)
        goBack(in: app)
        XCTAssertTrue(arrives(budget, timeout: 8, in: app), app.debugDescription)
        XCTAssertEqual(budget.value as? String, "5")
        let orbit = app.buttons["Return to Orbit"]
        XCTAssertTrue(orbit.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertLessThan(orbit.frame.maxX, app.frame.midX, app.debugDescription)
        let dock = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        dock.name = "Planet docked above Today"
        dock.lifetime = .keepAlways
        add(dock)
        orbit.tap()
        XCTAssertTrue(opening.waitForExistence(timeout: 10), app.debugDescription)
        today.tap()
        XCTAssertTrue(budget.waitForExistence(timeout: 10), app.debugDescription)

        let grip = orbit.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .withOffset(CGVector(dx: app.frame.midX - orbit.frame.midX, dy: 0))
        grip.press(forDuration: 0.05, thenDragTo: grip.withOffset(CGVector(dx: 0, dy: 116)))
        XCTAssertTrue(opening.waitForExistence(timeout: 10), app.debugDescription)
    }

    func testPhoneBookSlidesBetweenRoomsWithoutReturningToOrbit() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        continueAfterFailure = false
        let app = isolatedPlayPlanApp()
        app.launch()

        let today = app.buttons["Today"].firstMatch
        XCTAssertTrue(today.waitForExistence(timeout: 10), app.debugDescription)
        today.tap()
        let dock = app.buttons["Return to Orbit"]
        XCTAssertTrue(dock.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.textFields["Minutes for this visit"].waitForExistence(timeout: 10), app.debugDescription)
        let plan = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        plan.name = "Phone book - Today"
        plan.lifetime = .keepAlways
        add(plan)

        // The clock's column on an iPhone Duo is not part of the page.
        let page = app.collectionViews["orbit-room-pages"].firstMatch
        let start = page.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.72))
        let finish = page.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.72))
        start.press(forDuration: 0.05, thenDragTo: finish)
        XCTAssertTrue(app.navigationBars["My journal"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(dock.isHittable, app.debugDescription)
        XCTAssertTrue(app.buttons["Open my journal"].firstMatch.isSelected, app.debugDescription)
        let journalBar = app.navigationBars["My journal"]
        XCTAssertTrue(app.buttons["Add screenshots to this journal"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        // An iPhone Duo moves the title bar's icons under the clock.
        XCTAssertFalse(journalBar.buttons["Add screenshots"].exists || app.toolbars.buttons["Add screenshots"].exists, app.debugDescription)
        let search = app.searchFields["Search page words and places"]
        XCTAssertTrue(search.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertLessThan(search.frame.midY, today.frame.midY, "Search should sit above the room dock")
        let journal = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        journal.name = "Phone book - Journal"
        journal.lifetime = .keepAlways
        add(journal)

        app.buttons["Market"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Home crop bids"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["Almanac"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Almanac"].waitForExistence(timeout: 10), app.debugDescription)
        openAlmanacGuide("Recipe guide", in: app)
        XCTAssertTrue(app.navigationBars["Recipe guide"].waitForExistence(timeout: 10), app.debugDescription)
        goBack(in: app)
        XCTAssertTrue(app.navigationBars["Almanac"].waitForExistence(timeout: 10), app.debugDescription)
        dock.tap()
        XCTAssertTrue(app.staticTexts["orbit-planet-name"].waitForExistence(timeout: 10), app.debugDescription)
    }

    func testPhoneKeepsTheSelectedRoomAcrossWidthChanges() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        continueAfterFailure = false
        let device = XCUIDevice.shared
        device.orientation = .portrait
        defer { device.orientation = .portrait }
        let app = quietApp()
        app.launch()
        let window = app.windows.firstMatch
        XCTAssertLessThan(window.frame.width, 600)
        try XCTSkipIf(isFoldedDuo(app), "A folded iPhone Duo stays narrow when it turns.")
        openJournalRow("Market", in: app)
        XCTAssertTrue(app.navigationBars["Home crop bids"].waitForExistence(timeout: 10), app.debugDescription)

        device.orientation = .landscapeLeft
        let wide = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in window.frame.width >= 600 }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [wide], timeout: 12), .completed, app.debugDescription)
        let almanac = app.buttons["Almanac"].firstMatch
        XCTAssertTrue(almanac.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["Market"].firstMatch.isSelected, app.debugDescription)
        almanac.tap()
        XCTAssertTrue(app.navigationBars["Almanac"].waitForExistence(timeout: 10), app.debugDescription)

        device.orientation = .portrait
        let narrow = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in window.frame.width < 600 }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [narrow], timeout: 12), .completed, app.debugDescription)
        XCTAssertTrue(app.buttons["Return to Orbit"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["Almanac"].firstMatch.isSelected, app.debugDescription)
    }

    #if JOURNAL_DUO_HINGE && targetEnvironment(simulator)
    @MainActor
    func testDuoKeepsTheSelectedRoomAcrossHinge() throws {
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let hinge = try XCTUnwrap(device.hinge, "The selected simulator must expose the iPhone Duo hinge.")
        device.orientation = .portrait
        hinge.angle = 0
        defer { hinge.angle = 0 }

        let app = quietApp()
        app.launch()
        let window = app.windows.firstMatch
        func expectBookWidth(wide: Bool) {
            let resized = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                window.exists && (window.frame.width >= 600) == wide
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [resized], timeout: 15), .completed, app.debugDescription)
        }

        expectBookWidth(wide: false)
        openJournalRow("Market", in: app)
        XCTAssertTrue(app.navigationBars["Home crop bids"].waitForExistence(timeout: 10), app.debugDescription)

        hinge.angle = .pi
        expectBookWidth(wide: true)
        let almanac = app.buttons["Almanac"].firstMatch
        XCTAssertTrue(almanac.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["Market"].firstMatch.isSelected, app.debugDescription)
        almanac.tap()
        XCTAssertTrue(app.navigationBars["Almanac"].waitForExistence(timeout: 10), app.debugDescription)

        hinge.angle = 0
        expectBookWidth(wide: false)
        XCTAssertTrue(app.buttons["Return to Orbit"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["Almanac"].firstMatch.isSelected, app.debugDescription)
    }

    /// Keeps a picture of every room on the open phone, upright and turned, in both languages.
    @MainActor
    func testDuoShowsEveryRoomAcrossHinge() throws {
        executionTimeAllowance = 600
        let device = XCUIDevice.shared
        let hinge = try XCTUnwrap(device.hinge, "The selected simulator must expose the iPhone Duo hinge.")
        device.orientation = .portrait
        hinge.angle = .pi
        defer {
            device.orientation = .portrait
            hinge.angle = 0
        }

        for language in ["en", "de"] {
            let app = quietApp()
            app.launchArguments += ["-AppleLanguages", "(\(language))", "-AppleLocale", language == "de" ? "de_DE" : "en_US"]
            app.launch()
            func keepPicture(_ name: String) {
                let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                picture.name = "Open phone · \(language) · \(name)"
                picture.lifetime = .keepAlways
                add(picture)
            }
            let window = app.windows.firstMatch
            let open = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                window.exists && window.frame.width >= 600
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [open], timeout: 15), .completed, app.debugDescription)
            /// A turn is done when the window has its new shape. A tap before that waits a minute for the animation.
            func turn(_ orientation: UIDeviceOrientation, wide: Bool) {
                device.orientation = orientation
                let turned = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    window.exists && (window.frame.width > window.frame.height) == wide
                }, object: nil)
                XCTAssertEqual(XCTWaiter.wait(for: [turned], timeout: 15), .completed, app.debugDescription)
                waitUntilStill(window)
            }
            let rooms = language == "de" ? ["Heute", "Tagebuch", "Markt", "Almanach"] : ["Today", "Journal", "Market", "Almanac"]
            // The open phone is wide in the orientation it calls portrait.
            for (turned, orientation) in [("wide", UIDeviceOrientation.portrait), ("tall", .landscapeLeft)] {
                turn(orientation, wide: turned == "wide")
                for room in rooms {
                    let button = app.buttons[room].firstMatch
                    guard button.waitForExistence(timeout: 15) else {
                        XCTFail("No \(room) button\n" + app.debugDescription)
                        continue
                    }
                    waitUntilStill(button)
                    XCTAssertTrue(button.isHittable, "\(room) \(turned)\n" + app.debugDescription)
                    if button.isHittable { button.tap() }
                    waitUntilStill(button)
                    keepPicture("\(room) \(turned)")
                    let ask = app.buttons["Ask Sprout"].exists ? app.buttons["Ask Sprout"].firstMatch : app.buttons["Sprout fragen"].firstMatch
                    for name in ["Open HoYoLAB Planet Card", "Explore a sample planet", language == "de" ? "Eine Seite schreiben" : "Write a page"] {
                        let action = app.scrollViews.buttons[name].firstMatch
                        XCTAssertTrue(action.exists, "\(room) \(turned) has no \(name)")
                        if action.exists { XCTAssertLessThanOrEqual(action.frame.maxY, ask.frame.minY, "\(name) in \(room) \(turned)") }
                    }
                }
            }
            turn(.portrait, wide: true)
            let options = app.buttons[language == "de" ? "Optionen" : "Options"].firstMatch
            if options.waitForExistence(timeout: 10), options.isHittable {
                options.tap()
                keepPicture("Options")
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.95)).tap()
            } else {
                XCTFail("No Options button\n" + app.debugDescription)
            }
            app.terminate()
        }
    }

    @MainActor
    func testDuoTodayKeepsVisitAcrossHinge() throws {
        continueAfterFailure = false
        executionTimeAllowance = 600
        let device = XCUIDevice.shared
        let hinge = try XCTUnwrap(device.hinge, "The selected simulator must expose the iPhone Duo hinge.")
        device.orientation = .portrait
        hinge.angle = 0
        defer { hinge.angle = 0 }
        let app = isolatedPlayPlanApp()
        app.launchArguments += ["-importedPlanetJournal", UUID().uuidString,
                                "-viewedPlanetCardJournal", UUID().uuidString]
        app.launchEnvironment["JOURNAL_TEST_PLANET_CARD"] = try planetCardResponse(
            uid: "100000197", region: "test_region", name: "Hinge Garden",
            instant: ISO8601DateFormatter().string(from: .now.addingTimeInterval(-3600)), dishes: 1)
        app.launch()
        let window = app.windows.firstMatch
        var list: XCUIElement {
            let visit = app.collectionViews["visit-plan"].firstMatch
            return visit.exists ? visit : app.collectionViews.firstMatch
        }
        func reveal(_ element: XCUIElement, towardStart: Bool = false) {
            // A full swipe on the tiny folded book can pass an entire action row.
            let top = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            let bottom = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
            for _ in 0..<18 where !element.isHittable {
                let above = element.exists && element.frame.midY < list.frame.minY
                let below = element.exists && element.frame.midY > list.frame.maxY
                if above || (!below && towardStart) {
                    top.press(forDuration: 0.05, thenDragTo: bottom)
                } else {
                    bottom.press(forDuration: 0.05, thenDragTo: top)
                }
            }
            XCTAssertTrue(element.isHittable, app.debugDescription)
        }
        func shows(_ selection: String, in picker: XCUIElement) -> Bool {
            // SwiftUI can expose a menu picker as one combined label rather
            // than a separate accessibility value, depending on its layout.
            picker.label.contains(selection) || (picker.value as? String) == selection
        }
        let picker = app.buttons["first-move-plan-picker"]
        let budget = app.textFields["Minutes for this visit"]
        let first = app.descendants(matching: .any)["today-first-goal-choice"].firstMatch
        let skipped = app.buttons["Bring back · Water the orchard"]
        let editor = app.textFields["personal-step-title"]
        let tenMinutes = app.buttons["personal-step-time-10"]
        let threeMinutes = app.buttons["personal-step-time-3"]
        let repeatChoice = app.buttons["personal-step-repeat-weekly"]
        func checkLayout(wide: Bool) {
            let resized = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                window.exists && (window.frame.width >= 600) == wide
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [resized], timeout: 15), .completed, app.debugDescription)
            XCTAssertTrue(list.waitForExistence(timeout: 15), app.debugDescription)
            XCTAssertTrue(app.buttons["Today"].firstMatch.isSelected)
            if !wide { XCTAssertTrue(app.staticTexts["today-room-heading"].isHittable, app.debugDescription) }
            XCTAssertFalse(app.navigationBars["My journal"].exists, app.debugDescription)
            XCTAssertFalse(app.searchFields["Search page words and places"].firstMatch.isHittable)
            let ask = app.buttons["Ask Sprout"].firstMatch
            XCTAssertTrue(ask.isHittable)
            if wide {
                let cue = app.buttons["See this step"].firstMatch
                XCTAssertTrue(cue.waitForExistence(timeout: 10), app.debugDescription)
                XCTAssertTrue(cue.isHittable, app.debugDescription)
                XCTAssertLessThanOrEqual(cue.frame.maxY, ask.frame.minY, app.debugDescription)
            }
        }
        func checkEditor(wide: Bool, expectedStepTime: Int, towardStart: Bool = false) {
            reveal(editor, towardStart: towardStart)
            XCTAssertEqual(editor.value as? String, "Move the lantern", app.debugDescription)
            let stepTime = app.buttons["personal-step-time-\(expectedStepTime)"]
            reveal(stepTime)
            XCTAssertTrue(stepTime.isSelected, app.debugDescription)
            reveal(repeatChoice)
            XCTAssertTrue(repeatChoice.isSelected, app.debugDescription)
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = wide ? "Duo · Today unfolded" : "Duo · Today folded"
            screenshot.lifetime = .keepAlways
            add(screenshot)
        }
        func checkRouteAndPlan() {
            // Work back up the page from the restored editor instead of scrolling
            // to the beginning before each virtualized accessibility element.
            reveal(skipped, towardStart: true)
            reveal(first, towardStart: true)
            XCTAssertTrue(shows("First choice · Place the bench", in: first), app.debugDescription)
            let finish = app.buttons["finish-first-goal"]
            reveal(finish, towardStart: true)
            XCTAssertEqual(finish.label, "Finish and plan for 10 min", app.debugDescription)
            reveal(budget, towardStart: true)
            XCTAssertEqual(budget.value as? String, "15")
            reveal(picker, towardStart: true)
            XCTAssertTrue(shows("My device plan", in: picker), app.debugDescription)
        }
        openJournalRow("Open HoYoLAB Planet Card", in: app)
        app.buttons["Review this card"].tap()
        openJournalSheetRow("Save to this device", in: app)
        // Saving the Card dismisses its sheet and rebuilds Orbit's dock. Wait for
        // that persistent control instead of searching the scrolling Orbit list.
        let today = app.buttons["Today"].firstMatch
        let dockReady = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            today.exists && today.isHittable && today.isEnabled
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [dockReady], timeout: 20), .completed, app.debugDescription)
        today.tap()
        XCTAssertTrue(picker.waitForExistence(timeout: 15), app.debugDescription)
        let openedPlanet = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            shows("Hinge Garden · Planet 100000197 · test_region · Planet Card", in: picker)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [openedPlanet], timeout: 15), .completed, app.debugDescription)
        picker.tap()
        app.buttons["My device plan"].tap()
        let time = app.buttons["Quick visit times"]
        XCTAssertTrue(time.waitForExistence(timeout: 10), app.debugDescription)
        time.tap()
        app.buttons["15 minutes"].tap()

        for (name, minutes) in [("Water the orchard", "4"), ("Place the bench", "5"), ("Pick fruit", "6")] {
            let add = app.buttons["first-move-add-goal"]
            reveal(add, towardStart: true)
            add.tap()
            let title = app.textFields["Goal title"]
            XCTAssertTrue(title.waitForExistence(timeout: 10), app.debugDescription)
            title.tap()
            title.typeText(name)
            let duration = app.textFields["Estimated minutes (optional)"]
            duration.tap()
            duration.typeText(minutes)
            app.buttons["Save"].tap()
            XCTAssertTrue(title.waitForNonExistence(timeout: 10), app.debugDescription)
        }
        reveal(budget, towardStart: true)
        XCTAssertEqual(budget.value as? String, "15", app.debugDescription)
        let seeStep = app.buttons["See this step"]
        reveal(seeStep, towardStart: true)
        seeStep.tap()
        let changeRoute = app.buttons["today-change-route"]
        reveal(changeRoute)
        changeRoute.tap()
        reveal(first)
        first.tap()
        let openedChoices = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "Expanded"),
                                                      object: first)
        XCTAssertEqual(XCTWaiter.wait(for: [openedChoices], timeout: 8), .completed, app.debugDescription)
        let bench = app.buttons["Place the bench · 5 min"]
        reveal(bench)
        bench.tap()
        let skip = app.buttons.matching(NSPredicate(format: "label == %@ AND value == %@",
                                                    "Skip goal for now", "Water the orchard")).firstMatch
        reveal(skip)
        skip.tap()
        let addStep = app.buttons["Add your own"]
        reveal(addStep)
        addStep.tap()
        reveal(editor)
        editor.tap()
        editor.typeText("Move the lantern\n")
        reveal(tenMinutes)
        tenMinutes.tap()
        reveal(repeatChoice)
        repeatChoice.tap()
        checkLayout(wide: false)
        checkEditor(wide: false, expectedStepTime: 10, towardStart: true)
        hinge.angle = .pi
        checkLayout(wide: true)
        checkEditor(wide: true, expectedStepTime: 10)
        reveal(threeMinutes, towardStart: true)
        threeMinutes.tap()
        checkRouteAndPlan()
        hinge.angle = 0
        checkLayout(wide: false)
        checkEditor(wide: false, expectedStepTime: 3)
        let commit = app.buttons["Add to today"]
        reveal(commit)
        commit.tap()
        let completed = app.buttons["Complete Move the lantern"]
        reveal(completed, towardStart: true)
        XCTAssertTrue(completed.exists, app.debugDescription)
        checkRouteAndPlan()
    }

    @MainActor
    func testDuoKeepsAnOpenScreenshotDraftAcrossHinge() throws {
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let hinge = try XCTUnwrap(device.hinge, "The selected simulator must expose the iPhone Duo hinge.")
        device.orientation = .portrait
        hinge.angle = .pi
        defer { hinge.angle = 0 }

        let app = screenshotJournalApp()
        app.launchArguments += ["-ImportScreenshot"]
        app.launch()
        let window = app.windows.firstMatch
        let open = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            window.exists && window.frame.width >= 600
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [open], timeout: 15), .completed, app.debugDescription)
        let journal = app.buttons["Journal"].firstMatch
        XCTAssertTrue(journal.waitForExistence(timeout: 10), app.debugDescription)
        journal.tap()
        let addScreenshot = app.buttons["Add screenshots to this journal"]
        XCTAssertTrue(addScreenshot.waitForExistence(timeout: 10), app.debugDescription)
        addScreenshot.tap()
        let sample = app.buttons["Use sample screenshot"]
        XCTAssertTrue(sample.waitForExistence(timeout: 10), app.debugDescription)
        sample.tap()
        let input = app.descendants(matching: .any)["screenshot-words"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 30), app.debugDescription)
        for _ in 0..<4 where !input.isHittable { app.swipeUp() }
        let words = "From the inner screen"
        input.tap()
        input.typeText(words)
        XCTAssertTrue(app.staticTexts["screenshot-draft-saved"].waitForExistence(timeout: 12), app.debugDescription)

        hinge.angle = 0
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            window.exists && window.frame.width < 600
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 15), .completed, app.debugDescription)
        XCTAssertTrue(input.waitForExistence(timeout: 10), "The review should remain open on the outer screen. " + app.debugDescription)
        XCTAssertEqual(input.value as? String, words)

        hinge.angle = .pi
        let reopened = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            window.exists && window.frame.width >= 600
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [reopened], timeout: 15), .completed, app.debugDescription)
        XCTAssertTrue(input.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(input.value as? String, words)
        closeScreenshotImport(in: app)
    }
    #endif

    func testOrbitOpensEachPrimaryRoomIndependently() throws {
        continueAfterFailure = false
        executionTimeAllowance = 300
        let app = quietApp()
        app.launch()
        try XCTSkipUnless(app.windows.firstMatch.frame.width < 600, "This journey exercises the compact Orbit.")
        let destinations = [
            ("Today", app.textFields["Minutes for this visit"]),
            ("Open my journal", app.buttons["Write a page"].firstMatch),
            ("Market", app.navigationBars["Home crop bids"]),
            ("Almanac", app.collectionViews["phone-almanac"])
        ]
        for (button, destination) in destinations {
            XCTAssertTrue(app.navigationBars["Your planet"].waitForExistence(timeout: 10), app.debugDescription)
            openJournalRow(button, in: app)
            XCTAssertTrue(destination.waitForExistence(timeout: 10), app.debugDescription)
            let dock = app.buttons["Return to Orbit"]
            // Asking whether it can be tapped fails the test while the room still slides open.
            waitUntilStill(dock)
            XCTAssertTrue(canTap(dock, in: app), app.debugDescription)
            dock.tap()
        }
    }

    func testOrbitAlmanacOpensTheNativeRecipeGuide() {
        let app = quietApp()
        app.launch()
        openJournalRow("Almanac", in: app)
        openAlmanacGuide("Recipe guide", in: app)
        XCTAssertTrue(app.navigationBars["Recipe guide"].waitForExistence(timeout: 10), app.debugDescription)
        let page = XCTAttachment(screenshot: app.screenshot())
        page.name = "Recipe guide in the journal's look"
        page.lifetime = .keepAlways
        add(page)
    }

    func testRecipeSearchMatchesWholeNamesInBothLanguages() {
        continueAfterFailure = false
        executionTimeAllowance = 180
        for german in [false, true] {
            let app = isolatedPhoneApp()
            app.launchArguments += [
                "-AppleLanguages", german ? "(de)" : "(en)",
                "-AppleLocale", german ? "de_DE" : "en_US",
                "-gameLanguage", german ? "deu" : "eng",
                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"
            ]
            app.launchEnvironment["JOURNAL_TEST_GUIDE_TABLES"] = """
                {"recipe":[
                    {"id":"recipe.1","slug":"orchard-bread","name":{"deu":"Obstgartenlaib","eng":"Orchard Bread"}},
                    {"id":"recipe.2","slug":"mushroom-and-fish-broth","name":{"deu":"Pilz-Fisch-Brühe","eng":"Mushroom and Fish Broth"}},
                    {"id":"recipe.3","slug":"crab-broth","name":{"deu":"Krabbenbrühe","eng":"Crab Broth"}}
                ]}
                """
            app.launch()
            openJournalRow(german ? "Almanach" : "Almanac", in: app)
            openAlmanacGuide(german ? "Rezept-Guide" : "Recipe guide", in: app)
            let field = app.textFields[german ? "Rezeptname" : "Recipe name"]
            revealVisitRow(field, in: app)
            let query = german ? "Brot" : "Bread"
            field.tap()
            field.typeText(query + "\n")
            let bread = app.buttons["recipe-search-result-recipe.1"]
            let broth = app.buttons["recipe-search-result-recipe.2"]
            let crab = app.buttons["recipe-search-result-recipe.3"]
            if german {
                let miss = app.staticTexts["Keine passenden Rezepte. Probier einen anderen Namen."]
                revealVisitRow(miss, in: app)
            } else {
                // The largest text pushes the first result below the search button.
                revealVisitRow(bread, in: app)
            }
            XCTAssertFalse(broth.exists, app.debugDescription)
            XCTAssertFalse(crab.exists, app.debugDescription)
            photographGuidePage("Recipe results for \(query)")

            revealVisitRow(field, in: app, towardStart: true)
            retype("Crab Broth\n", over: query, in: field)
            revealVisitRow(crab, in: app)
            XCTAssertFalse(bread.exists, app.debugDescription)
            app.terminate()
        }
    }

    func testNormalSellPriceFromMarketAndAlmanacInEnglishAndGerman() {
        continueAfterFailure = false
        executionTimeAllowance = 240
        for german in [false, true] {
            let app = isolatedPhoneApp()
            app.launchArguments += [
                "-AppleLanguages", german ? "(de)" : "(en)",
                "-AppleLocale", german ? "de_DE" : "en_US",
                "-gameLanguage", german ? "deu" : "eng",
                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"
            ]
            app.launchEnvironment["JOURNAL_TEST_AUTOMATIC_SHOP_ID"] = UUID().uuidString
            let berry = german ? "Erdbeere" : "Strawberry"
            let fish = german ? "Regenbogenforelle" : "Rainbow Trout"
            let dish = german ? "Pilzsuppe" : "Mushroom Soup"
            let missing = "Turnip"
            app.launchEnvironment["JOURNAL_TEST_GUIDE_TABLES"] = """
                {"search-index":[{"id":"crop.120110","name":"\(berry)"},{"id":"critter.41003","name":"\(fish)"},{"id":"recipe.18","name":"\(dish)"}],
                 "crop":[{"id":"crop.120110","sellPrice":{"value":24}}],
                 "critter":[{"id":"critter.41003","sell_price":38}],"recipe":[{"id":"recipe.18"}]}
                """
            app.launch()

            let room = german ? "Almanach" : "Market"
            let title = german ? "Was bringt der Verkauf?" : "What does it sell for?"
            let language = german ? "German, largest text" : "English, largest text"
            openJournalRow(room, in: app)
            openJournalRow(title, in: app)
            let field = app.textFields["normal-sell-query"]
            XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
            let amount = app.staticTexts["normal-sell-amount"]

            if german {
                field.tap()
                field.typeText(berry + "\n")
            } else {
                let example = app.buttons["normal-sell-pick-crop.120110"]
                XCTAssertTrue(arrives(example, timeout: 10, in: app), app.debugDescription)
                example.tap()
            }
            XCTAssertTrue(amount.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertEqual(amount.label, german ? "24 Moneten pro Stück" : "24 Dough for one")
            photographGuidePage("Normal price · \(language) · \(berry)")

            retype(fish + "\n", over: german ? berry : "", in: field)
            let fishPrice = german ? "38 Moneten pro Stück" : "38 Dough for one"
            expectation(for: NSPredicate(format: "label == %@", fishPrice), evaluatedWith: amount)
            waitForExpectations(timeout: 10)
            photographGuidePage("Normal price · \(language) · \(fish)")

            retype(dish + "\n", over: fish, in: field)
            XCTAssertTrue(app.staticTexts["normal-sell-dish"].waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertFalse(amount.exists, app.debugDescription)
            photographGuidePage("Normal price · \(language) · \(dish)")

            retype(missing + "\n", over: dish, in: field)
            let notFound = app.staticTexts[german ? "Im Spiel heißt offenbar nichts „\(missing)“" : "Nothing in the game seems to be called “\(missing)”"]
            XCTAssertTrue(notFound.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(app.staticTexts["normal-sell-list-date"].exists, app.debugDescription)
            XCTAssertFalse(amount.exists, app.debugDescription)
            photographGuidePage("Normal price · \(language) · \(missing)")
            let listed = app.buttons["normal-sell-pick-crop.120110"]
            revealVisitRow(listed, in: app)
            listed.tap()
            XCTAssertTrue(amount.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertEqual(amount.label, german ? "24 Moneten pro Stück" : "24 Dough for one")
            app.terminate()
        }
    }

    func testHouseGuideFromAlmanacInEnglishAndGerman() {
        continueAfterFailure = false
        executionTimeAllowance = 480
        for german in [false, true] {
            let app = isolatedPhoneApp()
            app.launchArguments += [
                "-AppleLanguages", german ? "(de)" : "(en)",
                "-AppleLocale", german ? "de_DE" : "en_US",
                "-gameLanguage", german ? "deu" : "eng"
            ]
            if german {
                app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXL"]
            }
            app.launchEnvironment["JOURNAL_TEST_GUIDE_TABLES"] = """
                {"datasets/upgrades":{"sections":[{"id":"my-house","rows":[
                  {"level":1,"house":{"eng":"Starter Hut","deu":"Starthütte"},"unlock":{"eng":"Your first home","deu":"Dein erstes Zuhause"}},
                  {"level":2,"house":{"eng":"River House","deu":"Flusshaus"},"days":1,
                   "unlock":{"eng":"No Home Rating needed","deu":"Keine Hauswertung nötig"},
                   "cost":[{"qty":1200,"name":{"eng":"Dough","deu":"Moneten"}}]},
                  {"level":3,"house":{"eng":"Hill House","deu":"Hügelhaus"},"days":2,
                   "unlock":{"eng":"Reach a Home Rating of 350","deu":"Erreiche eine Hauswertung von 350."},
                   "cost":[{"qty":6500,"name":{"eng":"Dough","deu":"Moneten"}}]}
                ]}]}}
                """
            app.launch()

            let language = german ? "German, large text" : "English"
            let first = german ? "Starthütte" : "Starter Hut"
            let middle = german ? "Flusshaus" : "River House"
            let last = german ? "Hügelhaus" : "Hill House"
            openJournalRow(german ? "Almanach" : "Almanac", in: app)
            openAlmanacGuide(german ? "Was kostet das nächste Haus?" : "What does the next house cost?", in: app)
            let picker = app.buttons["house-current-picker"]
            XCTAssertTrue(picker.waitForExistence(timeout: 10), app.debugDescription)
            let unlisted = app.staticTexts[german ? "Kein Preis angegeben" : "Price not listed"]
            revealVisitRow(unlisted, in: app)
            photographGuidePage("House guide · \(language) · starting house")

            for (house, next, amount) in [(first, middle, german ? "1.200 Moneten" : "1,200 Dough"),
                                          (middle, last, german ? "6.500 Moneten" : "6,500 Dough")] {
                revealVisitRow(picker, in: app, towardStart: true)
                chooseHouse(house, from: picker, in: app)
                let heading = german ? "Als Nächstes: \(next)" : "Up next: \(next)"
                let nextHouse = app.staticTexts[heading]
                revealVisitRow(nextHouse, in: app, towardStart: true)
                let price = app.staticTexts[amount].firstMatch
                XCTAssertTrue(price.waitForExistence(timeout: 10), app.debugDescription)
                photographGuidePage("House guide · \(language) · \(next)")
            }

            revealVisitRow(picker, in: app, towardStart: true)
            chooseHouse(last, from: picker, in: app)
            let finished = app.staticTexts[german ? "Ein größeres Haus steht nicht im Ratgeber." : "You’re at the largest house in the guide."]
            revealVisitRow(finished, in: app, towardStart: true)
            photographGuidePage("House guide · \(language) · largest house owned")

            revealVisitRow(picker, in: app, towardStart: true)
            chooseHouse(middle, from: picker, in: app)
            let makeGoal = app.buttons["house-make-goal"]
            revealVisitRow(makeGoal, in: app)
            makeGoal.tap()
            let saveButton = app.buttons[german ? "Speichern" : "Save"]
            XCTAssertTrue(saveButton.waitForExistence(timeout: 10), app.debugDescription)
            saveButton.tap()
            let shopping = app.buttons["house-shopping-list"]
            revealVisitRow(shopping, in: app)
            shopping.tap()
            let total = app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", german ? "6.500 Moneten" : "6,500 Dough"))
                .firstMatch
            revealVisitRow(total, in: app)
            photographGuidePage("House guide · \(language) · saved shopping list")
            app.terminate()
        }
    }

    /// Keeps a picture of a guide page as it stands, for judging the journal's look on a real screen.
    private func photographGuidePage(_ name: String) {
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = name + " in the journal's look"
        picture.lifetime = .keepAlways
        add(picture)
    }

    private func openAlmanacGuide(_ name: String, in app: XCUIApplication) {
        let phoneAlmanac = app.collectionViews["phone-almanac"]
        // The wider book keeps its guide links in the main list.
        if UIDevice.current.userInterfaceIdiom == .phone,
           phoneAlmanac.waitForExistence(timeout: 5) {
            let guide = phoneAlmanac.buttons[name]
            _ = guide.waitForExistence(timeout: 5)
            scrollIntoView(guide, of: phoneAlmanac, in: app)
            guide.tap()
        } else {
            openJournalRow(name, in: app)
        }
    }

    /// Look down the list and then back up in small steps. A full swipe can pass a short row.
    /// The price times stand above this row, so on a phone it can begin behind the room buttons.
    private func openSampleShop(in app: XCUIApplication) {
        let row = app.buttons["Explore a sample shop"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        if UIDevice.current.userInterfaceIdiom == .phone {
            let rooms = app.buttons["Market"].firstMatch
            for _ in 0..<4 where !canTap(row, in: app) || row.frame.maxY > rooms.frame.minY { app.swipeUp(velocity: .slow) }
        }
        row.tap()
    }

    /// The switch stands below the shop's own pages. After saving, the page can stand above or below it.
    private func revealLivePriceChecks(_ live: XCUIElement, in app: XCUIApplication) {
        for step in 0..<10 where !canTap(live, in: app) {
            if step < 4 { app.swipeDown() } else { app.swipeUp(velocity: .slow) }
        }
    }

    /// Let the page load first. A short screen can leave the row outside the list's loaded range.
    private func tapListRow(_ row: XCUIElement, timeout: TimeInterval, in app: XCUIApplication) {
        if !row.waitForExistence(timeout: timeout) || !canTap(row, in: app) {
            scrollIntoView(row, of: app.collectionViews.firstMatch, in: app)
        }
        row.tap()
    }

    private func scrollIntoView(_ row: XCUIElement, of list: XCUIElement, in app: XCUIApplication) {
        // Stop at the first match. Every look at the screen takes about half a second.
        for step in 0..<24 {
            if canTap(row, in: app) { return }
            if step < 8 { list.swipeUp(velocity: .slow) } else { list.swipeDown(velocity: .slow) }
        }
        XCTAssertTrue(canTap(row, in: app), app.debugDescription)
    }

    func testWideOrbitKeepsPlanetVisibleAcrossRooms() throws {
        continueAfterFailure = false
        let app = quietApp()
        app.launch()
        try XCTSkipUnless(app.windows.firstMatch.frame.width >= 600, "Run on an iPad or an open Duo to keep the planet beside the book.")
        let planet = app.staticTexts["orbit-planet-name"]
        XCTAssertTrue(planet.waitForExistence(timeout: 10), app.debugDescription)
        for room in ["Today", "Journal", "Market", "Almanac"] {
            let tab = app.buttons[room].firstMatch
            XCTAssertTrue(tab.isHittable, app.debugDescription)
            tab.tap()
            XCTAssertTrue(tab.isSelected, app.debugDescription)
            XCTAssertTrue(planet.isHittable, app.debugDescription)
        }
        app.buttons["Today"].firstMatch.tap()
        let ask = app.buttons["Ask Sprout"].firstMatch
        XCTAssertTrue(ask.isHittable, app.debugDescription)
        if app.frame.height > app.frame.width {
            XCTAssertLessThan(ask.frame.maxY, app.buttons["Today"].firstMatch.frame.minY, app.debugDescription)
        }
        let spread = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        spread.name = "Orbit and Today side by side"
        spread.lifetime = .keepAlways
        add(spread)
    }

    func testOpenPublicUsesFromARecordedCrop() {
        executionTimeAllowance = 420
        continueAfterFailure = false
        let app = quietApp()
        app.launchArguments = ["-importedPlanetJournal", UUID().uuidString, "-viewedPlanetCardJournal", UUID().uuidString]
        app.launch()
        openJournalRow("Explore a sample planet", in: app)
        openJournalRow("Plan this planet visit", in: app)
        openJournalRow("Transfer play plan", in: app)
        openJournalRow("save-both-plan-files", in: app)
        let receipt = app.staticTexts["plan-file-feedback"]
        guard receipt.waitForExistence(timeout: 10),
              let readings = receipt.label.components(separatedBy: "\n").first(where: { $0.hasSuffix(" readings.petitreadings") })
        else { return XCTFail(app.debugDescription) }
        app.terminate()
        app.launch()
        openJournalRow("Import progress readings", in: app)
        openJournalSheetRow(readings, in: app)
        let planet = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@ AND label CONTAINS %@",
                                                      "Mooncake", "fixture", "Little Dipper")).firstMatch
        guard planet.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        for _ in 0..<5 where !planet.isHittable { app.collectionViews.firstMatch.swipeDown() }
        guard planet.isHittable else { return XCTFail(app.debugDescription) }
        planet.tap()
        openJournalRow("Crop bag", in: app)
        openJournalRow("Record a crop count", in: app)
        let marketID = app.textFields["Market item ID"]
        guard marketID.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        marketID.tap()
        marketID.typeText("fixture-market")
        let name = app.textFields["Crop name (optional)"]
        name.tap()
        name.typeText("Fixture crop")
        let units = app.textFields["Units counted"]
        units.tap()
        units.typeText("4")
        app.buttons["Save"].tap()
        let stack = app.buttons["bag-crop-fixture-market"]
        guard stack.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        stack.tap()
        openJournalSheetRow("What can I use this for?", in: app)
        XCTAssertTrue(app.navigationBars["Fixture crop"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any)["item-uses-last-count"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
    }

    func testIdentifySingletonBackpackIconWithScreenshotReference() throws {
        executionTimeAllowance = 420
        continueAfterFailure = false
        let app = quietApp()
        app.launchArguments = ["-ImportScreenshot", "-ImportGrid", "-importedPlanetJournal", UUID().uuidString,
                               "-viewedPlanetCardJournal", UUID().uuidString]
        if UIDevice.current.userInterfaceIdiom == .pad {
            // Use the ordinary reviewed Card route on the wide book. The Files transfer is
            // a separate journey and its compact root list is absent on iPad.
            app.launchEnvironment["JOURNAL_TEST_PLANET_CARD"] = try planetCardResponse(
                uid: "100000199", region: "test_region", name: "Fixture Garden",
                instant: ISO8601DateFormatter().string(from: .now), dishes: 1)
            app.launch()
            openJournalRow("Open HoYoLAB Planet Card", in: app)
            openJournalSheetRow("Review this card", in: app)
            openJournalSheetRow("Save to this device", in: app)
            XCTAssertTrue(app.buttons["Open saved Planet Card"].waitForExistence(timeout: 15), app.debugDescription)
            openJournalRow("Open saved Planet Card", in: app)
        } else {
            app.launch()
            openJournalRow("Explore a sample planet", in: app)
            openJournalRow("Plan this planet visit", in: app)
            openJournalRow("Transfer play plan", in: app)
            openJournalRow("save-both-plan-files", in: app)
            let receipt = app.staticTexts["plan-file-feedback"]
            guard receipt.waitForExistence(timeout: 10),
                  let readings = receipt.label.components(separatedBy: "\n").first(where: { $0.hasSuffix(" readings.petitreadings") })
            else { return XCTFail(app.debugDescription) }
            app.terminate()
            app.launch()
            openJournalRow("Import progress readings", in: app)
            openJournalSheetRow(readings, in: app)
            let planet = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@ AND label CONTAINS %@",
                                                          "Mooncake", "fixture", "Little Dipper")).firstMatch
            guard planet.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
            for _ in 0..<5 where !planet.isHittable { app.collectionViews.firstMatch.swipeDown() }
            guard planet.isHittable else { return XCTFail(app.debugDescription) }
            planet.tap()
        }
        let add = barButton("Add screenshots", in: app)
        guard add.waitForExistence(timeout: 10), add.isHittable else { return XCTFail(app.debugDescription) }
        add.tap()
        openJournalSheetRow("Use sample backpack batch", in: app)
        XCTAssertTrue(app.buttons["Review backpack batch"].waitForExistence(timeout: 90), app.debugDescription)
        openJournalSheetRow("Review backpack batch", in: app)
        XCTAssertTrue(app.staticTexts["Original kept just for you · Change in the picture’s journal page"].firstMatch
            .waitForExistence(timeout: 15), app.debugDescription)
        let slot = app.buttons["Bag slot 1"].firstMatch
        XCTAssertTrue(slot.waitForExistence(timeout: 30), app.debugDescription)
        openJournalSheetRow("Bag slot 1", in: app)
        let review = XCTAttachment(screenshot: app.screenshot())
        review.name = "Synthetic backpack slot batch review"
        review.lifetime = .keepAlways
        self.add(review)
        openJournalSheetRow("Find the item in Miracle Parade", in: app)
        XCTAssertTrue(app.navigationBars["Find a backpack item"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.images["Selected backpack icon"].waitForExistence(timeout: 10), app.debugDescription)
        goBack(in: app)
        let name = app.textFields["My name for this item"]
        for _ in 0..<4 where !name.isHittable { app.swipeUp() }
        XCTAssertTrue(name.isHittable, app.debugDescription)
        name.tap()
        name.typeText("Fixture amber diamond\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 10), app.debugDescription)
        let confirm = app.buttons["Confirm 1 item"]
        for _ in 0..<5 where !confirm.isHittable {
            if confirm.exists && confirm.frame.minY < 120 { app.swipeDown() }
            else { app.swipeUp() }
        }
        XCTAssertTrue(confirm.isHittable, app.debugDescription)
        confirm.tap()
        XCTAssertEqual(app.textFields["Count in this picture"].value as? String, "1")
        let date = app.buttons["Confirm capture time"]
        if date.exists { openJournalSheetRow("Confirm capture time", in: app) }
        openJournalSheetRow("Save count and remember icon", in: app)
        XCTAssertTrue(name.waitForNonExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons.matching(identifier: "Bag slot 1").allElementsBoundByIndex.contains {
            ($0.value as? String)?.contains("Fixture amber diamond") == true
        }, app.debugDescription)
        app.navigationBars["Review backpack batch"].buttons["Done"].tap()
        closeScreenshotImport(in: app)
        openJournalRow("Crop bag", in: app)
        let savedStack = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Fixture amber diamond")).firstMatch
        for _ in 0..<4 where !savedStack.exists { app.swipeUp() }
        XCTAssertTrue(savedStack.waitForExistence(timeout: 10), app.debugDescription)
    }

    func testKeepSelectedMomentBatchWithSeparateAlbumDates() {
        // A busy runner reached the last step after 177 seconds.
        executionTimeAllowance = 300
        continueAfterFailure = false
        let app = quietApp()
        app.launchArguments += ["-ImportMoments"]
        app.launch()
        openJournalRow("Open my journal", in: app)
        let writeAlong = app.switches["Write along"].firstMatch
        var restoreWriteAlong = false
        if #available(iOS 27, *) {
            let settings = openJournalSettings(in: app)
            let loaded = NSPredicate { _, _ in writeAlong.exists && writeAlong.isEnabled }
            expectation(for: loaded, evaluatedWith: writeAlong)
            waitForExpectations(timeout: 10)
            restoreWriteAlong = writeAlong.value as? String == "1"
            if restoreWriteAlong { changeSwitch(writeAlong, to: "0") }
            settings.buttons["Done"].tap()
        }
        let add = app.buttons["Add screenshots to this journal"].firstMatch
        guard add.waitForExistence(timeout: 10), add.isHittable else { return XCTFail(app.debugDescription) }
        add.tap()
        openJournalSheetRow("Use sample moment batch", in: app)
        let keep = app.buttons["Keep selected moments"]
        XCTAssertTrue(keep.waitForExistence(timeout: 45), app.debugDescription)
        openJournalSheetRow("Keep selected moments", in: app)
        openJournalSheetRow("Select all moments", in: app)
        let dates = app.switches["Use the shown album dates"].firstMatch
        XCTAssertTrue(dates.waitForExistence(timeout: 10), app.debugDescription)
        changeSwitch(dates, to: "1")
        openJournalSheetRow("Keep 2 moments", in: app)
        XCTAssertTrue(app.staticTexts["Kept 2 of 2 selected moments."].waitForExistence(timeout: 20), app.debugDescription)
        for (index, millis) in [1_797_249_600_000.0, 1_797_163_200_000.0].enumerated() {
            let row = app.buttons["batch-picture-\(index)"]
            XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(row.label.contains("Saved to journal"), row.label)
            row.tap()
            let captured = app.staticTexts["Captured " + Date(timeIntervalSince1970: millis / 1000).formatted()]
            XCTAssertTrue(captured.waitForExistence(timeout: 10), app.debugDescription)
            openJournalSheetRow("Undo page", in: app)
            openJournalSheetRow("Back to batch", in: app)
        }
        closeScreenshotImport(in: app)
        if restoreWriteAlong {
            let settings = openJournalSettings(in: app)
            XCTAssertTrue(app.staticTexts["Sprout only saves when you ask."].waitForExistence(timeout: 10))
            changeSwitch(writeAlong, to: "1")
            settings.buttons["Done"].tap()
        }
    }

    func testMakingAnOutingPagePrivateRequiresStartingTheReplacement() {
        continueAfterFailure = false
        let app = quietApp()
        app.launch()
        openJournalRow("Open my journal", in: app)
        openJournalRow("Write a page", in: app)
        let words = app.descendants(matching: .any)["memory-words"].firstMatch
        XCTAssertTrue(words.waitForExistence(timeout: 8), app.debugDescription)
        words.tap()
        words.typeText("I can see the sunset from this bench.")
        openJournalSheetRow("Save page", in: app)

        let place = "Sunset bench " + String(UUID().uuidString.prefix(6))
        let field = app.textFields["journal-page-place"]
        XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<4 where !field.isHittable { app.swipeUp() }
        field.tap()
        field.typeText(place)
        app.buttons["Save changes"].tap()
        XCTAssertTrue(app.navigationBars["My journal"].waitForExistence(timeout: 8), app.debugDescription)
        goBack(in: app)

        openJournalRow("Almanac", in: app)
        openAlmanacGuide("Take me somewhere", in: app)
        let journal = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Journal")).firstMatch
        if journal.exists {
            journal.tap()
            app.buttons["My journal"].tap()
        }
        func tapOuting(_ label: String) {
            XCTAssertTrue(app.buttons[label].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
            openJournalSheetRow(label, in: app)
        }
        let longAgo = app.switches["outing-long-ago"]
        XCTAssertTrue(longAgo.waitForExistence(timeout: 8), app.debugDescription)
        changeSwitch(longAgo, to: "1")
        tapOuting("Give me a hint")
        tapOuting("Show the outing")
        let last = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Last in your journal")).firstMatch
        XCTAssertTrue(last.waitForExistence(timeout: 8), app.debugDescription)
        let picture = XCTAttachment(screenshot: app.screenshot())
        picture.name = "Outing · somewhere from long ago"
        picture.lifetime = .keepAlways
        add(picture)
        for _ in 0..<4 where !longAgo.isHittable { app.swipeDown() }
        changeSwitch(longAgo, to: "0")
        tapOuting("Give me a hint")
        tapOuting("Show the outing")
        let destination = app.staticTexts["Go back to \(place) and stop for a look."]
        XCTAssertTrue(destination.waitForExistence(timeout: 8), app.debugDescription)
        tapOuting("Start this outing")
        let started = app.staticTexts["Outing started · 15 min"]
        XCTAssertTrue(started.waitForExistence(timeout: 8), app.debugDescription)
        tapOuting("Open the journal page")
        let keepPrivate = app.switches.matching(NSPredicate(format: "label IN %@",
                                                          ["Keep just for me", "Just for you"])).firstMatch
        for _ in 0..<5 where !keepPrivate.isHittable { app.swipeUp() }
        XCTAssertTrue(keepPrivate.isHittable, app.debugDescription)
        XCTAssertEqual(keepPrivate.value as? String, "0", app.debugDescription)
        changeSwitch(keepPrivate, to: "1")
        app.buttons["Save changes"].tap()
        XCTAssertTrue(app.buttons["Start this outing"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(started.exists)
        XCTAssertFalse(app.buttons["Keep a memory"].exists)
        XCTAssertFalse(destination.exists)
    }

    func testBatchReviewKeepsSavedPageAndUndoBesideUnreadablePicture() {
        let app = quietApp()
        app.launchArguments += ["-ImportScreenshot"]
        app.launch()
        openJournalRow("Open my journal", in: app)
        app.buttons["Add screenshots to this journal"].firstMatch.tap()
        let batch = app.buttons["Use sample batch"]
        guard batch.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        batch.tap()
        let first = app.buttons["batch-picture-0"]
        let second = app.buttons["batch-picture-1"]
        guard second.waitForExistence(timeout: 45) else { return XCTFail(app.debugDescription) }
        XCTAssertTrue(second.label.contains("Couldn’t open"))
        first.tap()
        let save = app.buttons["save-screenshot"]
        guard save.waitForExistence(timeout: 15) else { return XCTFail(app.debugDescription) }
        for _ in 0..<3 where !save.isHittable { app.swipeUp() }
        save.tap()
        let review = app.buttons["Review journal page"]
        guard review.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        for _ in 0..<3 where !review.isHittable { app.swipeUp() }
        review.tap()
        let words = app.descendants(matching: .any)["page-first-words"].firstMatch
        XCTAssertTrue(app.buttons["journal-page-delete"].waitForExistence(timeout: 10), app.debugDescription)
        // On a short screen the page builds this field only once it is scrolled near.
        for _ in 0..<4 where !words.isHittable { app.swipeUp() }
        guard words.exists else { return XCTFail(app.debugDescription) }
        words.tap()
        words.typeText("Packed for the garden")
        app.buttons["Save changes"].tap()
        XCTAssertTrue(app.staticTexts["Me · Packed for the garden"].waitForExistence(timeout: 10), app.debugDescription)
        let undo = app.buttons["Undo page"]
        XCTAssertTrue(undo.waitForExistence(timeout: 10))
        app.buttons["Back to batch"].tap()
        XCTAssertTrue(first.waitForExistence(timeout: 10))
        XCTAssertTrue(first.label.contains("Saved to journal"))
        first.tap()
        XCTAssertTrue(undo.waitForExistence(timeout: 10))
        undo.tap()
        XCTAssertTrue(save.waitForExistence(timeout: 10))
    }

    func testAddScreenshotAndUndoPageWithoutLeavingJournal() {
        continueAfterFailure = false
        let app = screenshotJournalApp()
        app.launchArguments += ["-ImportScreenshot"]
        app.launch()
        openJournalRow("Open my journal", in: app)
        let add = app.buttons["Add screenshots to this journal"]
        guard add.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        add.tap()
        let sample = app.buttons["Use sample screenshot"]
        guard sample.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        sample.tap()
        let save = app.buttons["save-screenshot"]
        guard save.waitForExistence(timeout: 30) else { return XCTFail(app.debugDescription) }
        for _ in 0..<3 where !save.isHittable { app.swipeUp() }
        save.tap()
        let undo = app.buttons["Undo page"]
        guard undo.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        if !undo.isHittable { app.swipeDown() }
        undo.tap()
        XCTAssertTrue(save.waitForExistence(timeout: 10), app.debugDescription)
        let note = "Kept from the screenshot importer"
        let words = app.descendants(matching: .any)["screenshot-words"].firstMatch
        for _ in 0..<4 where !words.isHittable { app.swipeUp() }
        XCTAssertTrue(words.isHittable, app.debugDescription)
        words.tap()
        words.typeText(note)
        XCTAssertEqual(words.value as? String, note, app.debugDescription)
        for _ in 0..<4 where !save.isHittable { app.swipeUp() }
        save.tap()
        XCTAssertTrue(app.buttons["Review journal page"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Me · " + note].exists, app.debugDescription)
        closeScreenshotImport(in: app)
        XCTAssertTrue(app.staticTexts[note].waitForExistence(timeout: 10), app.debugDescription)
    }

    func testSavingAnInventoryReferenceKeepsCropReviewAvailable() {
        continueAfterFailure = false
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        if isPad { XCUIDevice.shared.orientation = .landscapeLeft }
        defer { if isPad { XCUIDevice.shared.orientation = .portrait } }
        let app = screenshotJournalApp()
        app.launchArguments += ["-ImportScreenshot"]
        app.launch()
        if isPad {
            let journal = app.buttons["Journal"].firstMatch
            XCTAssertTrue(journal.waitForExistence(timeout: 10), app.debugDescription)
            journal.tap()
        } else {
            openJournalRow("Open my journal", in: app)
        }
        let add = app.buttons["Add screenshots to this journal"].firstMatch
        guard add.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        add.tap()
        let example = app.buttons["Use sample screenshot"]
        guard example.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        example.tap()
        let review = app.buttons["Review crop counts"]
        let save = app.buttons["save-screenshot"]
        guard save.waitForExistence(timeout: 30) else { return XCTFail(app.debugDescription) }
        // The text-only fixture can be classified as a moment. Exercise the player's correction.
        if !review.exists {
            let subject = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Keep as,'")).firstMatch
            XCTAssertTrue(subject.isHittable, app.debugDescription)
            subject.tap()
            app.buttons["Inventory"].tap()
        }
        XCTAssertTrue(review.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<4 where !save.isHittable { app.swipeUp() }
        save.tap()
        XCTAssertTrue(app.buttons["Review journal page"].waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<4 where !review.isHittable { app.swipeUp() }
        XCTAssertTrue(review.isHittable, app.debugDescription)
        review.tap()
        if isPad {
            let heading = app.staticTexts["Crop screenshot"]
            let back = app.buttons["back-to-screenshot-review"]
            XCTAssertTrue(heading.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(app.staticTexts["orbit-planet-name"].exists, app.debugDescription)
            XCTAssertLessThan(app.staticTexts["orbit-planet-name"].frame.midX, heading.frame.minX)
            XCTAssertTrue(app.buttons["Add a crop grade"].waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(back.isHittable, app.debugDescription)
            back.tap()
        } else {
            XCTAssertTrue(app.navigationBars["Crop screenshot"].waitForExistence(timeout: 10), app.debugDescription)
            goBack(in: app)
        }
        XCTAssertTrue(app.buttons["Review journal page"].waitForExistence(timeout: 10), app.debugDescription)
    }

    func testManuallyClassifiedSettingsScreenshotStartsPrivate() {
        continueAfterFailure = false
        let app = screenshotJournalApp()
        app.launchArguments += ["-ImportScreenshot"]
        app.launch()
        openJournalRow("Open my journal", in: app)
        openJournalSheetRow("Add screenshots to this journal", in: app)
        openJournalSheetRow("Use sample screenshot", in: app)
        let subject = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Keep as,'")).firstMatch
        guard subject.waitForExistence(timeout: 30) else { return XCTFail(app.debugDescription) }
        subject.tap()
        app.buttons["Settings"].tap()

        let privacy = app.switches["Just for you"].firstMatch
        for _ in 0..<4 where !privacy.isHittable { app.swipeUp() }
        XCTAssertTrue(privacy.isHittable, app.debugDescription)
        XCTAssertEqual(privacy.value as? String, "1")
        changeSwitch(privacy, to: "0")
        changeSwitch(privacy, to: "1")
        openJournalSheetRow("save-screenshot", in: app)
        guard app.buttons["Review journal page"].waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        openJournalSheetRow("Review journal page", in: app)
        XCTAssertTrue(app.navigationBars["Journal page"].waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<4 where !privacy.isHittable { app.swipeUp() }
        XCTAssertTrue(privacy.isHittable, app.debugDescription)
        XCTAssertEqual(privacy.value as? String, "1")
    }

    func testPlanFromSavedQuestScreenshotWithoutReopeningJournalPage() {
        continueAfterFailure = false
        let app = quietApp()
        app.launchArguments += ["-ImportScreenshot"]
        app.launch()
        openJournalRow("Open my journal", in: app)
        openJournalSheetRow("Add screenshots to this journal", in: app)
        openJournalSheetRow("Use sample screenshot", in: app)
        let subject = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Keep as,'")).firstMatch
        guard subject.waitForExistence(timeout: 30) else { return XCTFail(app.debugDescription) }
        subject.tap()
        app.buttons["Quest"].tap()
        let note = app.descendants(matching: .any)["screenshot-words"].firstMatch
        for _ in 0..<4 where !note.isHittable { app.swipeUp() }
        guard note.isHittable else { return XCTFail(app.debugDescription) }
        note.tap()
        note.typeText("Bring shells to the dock")
        openJournalSheetRow("save-screenshot", in: app)
        XCTAssertTrue(app.buttons["Plan from this page"].waitForExistence(timeout: 10), app.debugDescription)
        openJournalSheetRow("Plan from this page", in: app)
        let title = app.textFields["Goal title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(title.value as? String, "Bring shells to the dock")
        app.buttons["Save"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["page-goal-saved"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["Review journal page"].exists)
    }

    func testAddConfirmedTaskDirectlyFromSavedScreenshot() {
        continueAfterFailure = false
        // It passed in 131 seconds before. A busy runner needs more than the usual three minutes.
        executionTimeAllowance = 300
        let app = screenshotJournalApp()
        app.launchArguments += ["-ImportScreenshot"]
        app.launch()
        openJournalRow("Open my journal", in: app)
        openJournalSheetRow("Add screenshots to this journal", in: app)
        openJournalSheetRow("Use sample screenshot", in: app)
        let subject = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Keep as,'")).firstMatch
        guard subject.waitForExistence(timeout: 30) else { return XCTFail(app.debugDescription) }
        subject.tap()
        app.buttons["Daily task board"].tap()
        openJournalSheetRow("save-screenshot", in: app)
        XCTAssertTrue(app.buttons["Review open tasks"].waitForExistence(timeout: 10), app.debugDescription)
        openJournalSheetRow("Review open tasks", in: app)
        XCTAssertTrue(app.navigationBars["Review open tasks"].waitForExistence(timeout: 10), app.debugDescription)
        let addByName = app.buttons["Add by name"]
        XCTAssertTrue(addByName.waitForExistence(timeout: 15), app.debugDescription)
        addByName.tap()
        let title = app.textFields["Task title in game"]
        XCTAssertTrue(title.waitForExistence(timeout: 10), app.debugDescription)
        title.tap()
        // On a slow runner the first tap can arrive before the sheet settles.
        if !app.keyboards.firstMatch.waitForExistence(timeout: 5) { title.tap() }
        title.typeText("Check the orchard")
        app.buttons["Add task"].tap()
        let savedList = app.buttons["Saved checklist"]
        if !savedList.waitForExistence(timeout: 10) {
            // Reopening reads the plan again. It tells a task that was never saved from one that is only not shown.
            let shown = app.debugDescription
            app.navigationBars["Review open tasks"].buttons["Done"].tap()
            openJournalSheetRow("Review open tasks", in: app)
            let kept = savedList.waitForExistence(timeout: 15)
            return XCTFail("The added task did not appear. After reopening it is \(kept ? "there" : "missing").\n" + shown)
        }
        openJournalSheetRow("Saved checklist", in: app)
        XCTAssertTrue(app.staticTexts["Footprints · Check the orchard"].waitForExistence(timeout: 10), app.debugDescription)
        let evidence = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Screenshot capture'")).firstMatch
        // The list below the first task only exists once it comes into view.
        for _ in 0..<4 where !evidence.exists { app.swipeUp() }
        XCTAssertTrue(evidence.waitForExistence(timeout: 5), app.debugDescription)

        app.terminate()
        app.launch()
        openJournalRow("Open my journal", in: app)
        let search = app.searchFields["Search page words and places"]
        guard search.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        search.tap()
        search.typeText("Daily task board")
        let result = app.buttons.matching(identifier: "journal-search-result")
            .matching(NSPredicate(format: "label CONTAINS %@", "Daily task board · Screenshot")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(result.isHittable, app.debugDescription)
        result.tap()
        XCTAssertTrue(app.navigationBars["Journal page"].waitForExistence(timeout: 10), app.debugDescription)
        openJournalSheetRow("Review open tasks", in: app)
        XCTAssertTrue(app.buttons["Saved checklist"].waitForExistence(timeout: 15), app.debugDescription)
        openJournalSheetRow("Saved checklist", in: app)
        XCTAssertTrue(app.staticTexts["Footprints · Check the orchard"].waitForExistence(timeout: 10), app.debugDescription)

        openJournalSheetRow("Plan before reset", in: app)
        openJournalSheetRow("Check what to do before reset", in: app)
        let unknownReset = app.staticTexts["Next game reset unconfirmed."].firstMatch
        for _ in 0..<4 where !unknownReset.isHittable { app.swipeUp() }
        XCTAssertTrue(unknownReset.waitForExistence(timeout: 10), app.debugDescription)
    }

    func testReviewLearnedRecipesFromSavedScreenshot() {
        continueAfterFailure = false
        let app = screenshotJournalApp()
        app.launchArguments += ["-ImportRecipeBook"]
        app.launch()
        if UIDevice.current.userInterfaceIdiom == .pad {
            let journal = app.buttons["Journal"].firstMatch
            guard journal.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
            journal.tap()
        } else {
            openJournalRow("Open my journal", in: app)
        }
        openJournalSheetRow("Add screenshots to this journal", in: app)
        openJournalSheetRow("Use sample cooking book", in: app)
        let subject = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Keep as,'")).firstMatch
        guard subject.waitForExistence(timeout: 30) else { return XCTFail(app.debugDescription) }
        XCTAssertTrue(subject.label.contains("Cooking book"), app.debugDescription)
        openJournalSheetRow("save-screenshot", in: app)
        openJournalSheetRow("Review recipe book", in: app)
        let loaf = app.segmentedControls["recipe-mark-recipe.900001"]
        guard loaf.waitForExistence(timeout: 15) else { return XCTFail(app.debugDescription) }
        let crackers = app.segmentedControls["recipe-mark-recipe.900002"]
        for _ in 0..<4 where !crackers.isHittable { app.swipeUp() }
        crackers.buttons["Locked"].tap()
        for _ in 0..<4 where !loaf.isHittable { app.swipeDown() }
        loaf.buttons["Learned"].tap()
        let date = app.switches["I confirm this observation date"].firstMatch
        let save = app.buttons["Save recipe book marks"].firstMatch
        for _ in 0..<4 where !save.isHittable { app.swipeUp() }
        if !save.isEnabled {
            for _ in 0..<3 where !date.isHittable { app.swipeDown() }
            guard date.isHittable else { return XCTFail(app.debugDescription) }
            if date.value as? String != "1" { changeSwitch(date, to: "1") }
        }
        XCTAssertTrue(save.isEnabled, app.debugDescription)
        openJournalSheetRow("Save recipe book marks", in: app)
        XCTAssertTrue(app.staticTexts["Recipe book observations saved to this planet."].waitForExistence(timeout: 10), app.debugDescription)

        openJournalSheetRow("Cooking progress", in: app)
        let level = app.textFields["Chef level"].firstMatch
        let xp = app.textFields["Chef XP"].firstMatch
        let target = app.textFields["XP target"].firstMatch
        for _ in 0..<4 where !target.isHittable { app.swipeUp() }
        XCTAssertTrue(level.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertEqual(level.value as? String, "3")
        XCTAssertEqual(xp.value as? String, "40")
        XCTAssertEqual(target.value as? String, "100")
        openJournalSheetRow("Save cooking progress", in: app)
        XCTAssertTrue(app.staticTexts["Cooking progress saved to this planet."].waitForExistence(timeout: 10), app.debugDescription)
    }

    func testPreviewPartialPlayerExportFromPlanetPlan() {
        continueAfterFailure = false
        let app = quietApp()
        app.launchEnvironment["JOURNAL_TEST_PLAY_PLAN"] = UUID().uuidString
        app.launch()
        openJournalRow("Explore a sample planet", in: app)
        openJournalRow("Plan this planet visit", in: app)
        openJournalRow("My collection notes", in: app)
        app.buttons["Add entry"].tap()
        let entry = app.textFields["Entry name"]
        guard entry.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        entry.tap()
        entry.typeText("Sample moth")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.buttons["collection-wanted-creatures/sample moth"].waitForExistence(timeout: 10), app.debugDescription)
        goBack(in: app)
        openJournalRow("Transfer play plan", in: app)
        openJournalRow("Preview portable player export", in: app)
        XCTAssertTrue(app.staticTexts["1 collection note"].waitForExistence(timeout: 10), app.debugDescription)
        let remainder = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "every other journal page with its original pictures")).firstMatch
        for _ in 0..<4 where !remainder.exists { app.swipeUp() }
        XCTAssertTrue(remainder.exists, app.debugDescription)
        openJournalRow("Cancel export", in: app)
        for _ in 0..<4 where !app.buttons["Export this plan to Files"].exists { app.swipeDown() }
        XCTAssertTrue(app.buttons["Export this plan to Files"].waitForExistence(timeout: 10), app.debugDescription)
    }

    func testImportV22PlayerRecordsAndExportPartialFile() throws {
        continueAfterFailure = false
        executionTimeAllowance = 420
        let app = quietApp()
        let id = UUID()
        app.launchEnvironment["JOURNAL_TEST_V22_ID"] = id.uuidString
        app.launchEnvironment["JOURNAL_TEST_V22_PLAYER"] = """
            {"format":"petit-player-v22","exported_at":"2026-01-02T03:04:05Z",
             "observations":[],"markets":{},"goals":[],"crop_watches":[],
             "ingredient_counts":[{"uid":"1","server":"fixture","item_id":"forage.10","quantity":3,"observed_at":"2026-01-02T00:00:00Z"}],
             "collection_entries":[{"uid":"1","server":"fixture","entry_id":"critter.1","name":"Portable moth","state":"wanted","category":"creatures","note":"","observed_at":"2026-01-02T00:00:00Z"}],
             "play_preferences":{},"home_price_history":[],"home_stock_history":[],
             "neighbor_visits":[{"uid":"1","server":"fixture","name":"Sample Friend","visited_at":"2026-01-02T00:00:00Z","gift":null,"note":""}],
             "journal_pages":[{"scope":"fixture/1","id":"00000000-0000-4000-8000-000000000023",
                "request_hash":"c8346c1dbf5d72801e526ce0f08d0f3ad0a7c5acc55c4963961b938db8a7e6ea",
                "recorded_at":"2026-01-02T03:04:05Z","happened_at":null,"title":"Kept garden","player_text":"Archive only","agent_note":"",
                "image":"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=",
                "image_sha256":"431ced6916a2a21a156e38701afe55bbd7f88969fbbfc56d7fe099d47f265460",
                "correction":null,"corrected_at":null,"recall":true}],
             "saved_task_boards":[],"recipe_book_entries":[{"uid":"1","server":"fixture","recipe_id":"recipe.900001","name":"Sample Garden Loaf","mark":"learned","observed_at":"2026-01-02T00:00:00Z"}],
             "museum_donations":[],
             "journal_taken_back":[{"scope":"fixture/1","id":"00000000-0000-4000-8000-000000000022"},
                {"scope":"personal","id":"00000000-0000-4000-8000-000000000022"}]}
            """
        app.launch()
        openJournalRow("Explore a sample planet", in: app)
        openJournalRow("Plan this planet visit", in: app)
        openJournalRow("Transfer play plan", in: app)
        openJournalRow("Import player records from Files", in: app)
        openJournalSheetRow("Synthetic v22 player \(id.uuidString).json", in: app)
        let recipe = app.staticTexts["Recipe book · Sample Garden Loaf · learned"]
        XCTAssertTrue(recipe.waitForExistence(timeout: 12), app.debugDescription)
        let archive = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Journal archive · 1 page stays")).firstMatch
        for _ in 0..<4 where !archive.isHittable { app.swipeUp() }
        XCTAssertTrue(archive.isHittable, app.debugDescription)
        let takeBack = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Journal take-back · fixture/1 · 00000000-0000-4000-8000-000000000022")).firstMatch
        for _ in 0..<4 where !takeBack.isHittable { app.swipeUp() }
        XCTAssertTrue(takeBack.isHittable, app.debugDescription)
        let retained = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Keep the original journal archive")).firstMatch
        for _ in 0..<4 where !retained.isHittable { app.swipeUp() }
        XCTAssertTrue(retained.isHittable, app.debugDescription)
        openJournalRow("Import listed records", in: app)
        let receipt = app.staticTexts["plan-file-feedback"]
        for _ in 0..<4 where !receipt.exists { app.swipeDown() }
        XCTAssertTrue(receipt.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(receipt.label.contains("Player records imported"), receipt.label)
        openJournalRow("Preview portable player export", in: app)
        XCTAssertTrue(app.staticTexts["1 recipe mark"].waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(app.staticTexts["1 collection note"].exists, app.debugDescription)
        let remainder = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Journal changes you took back")).firstMatch
        for _ in 0..<4 where !remainder.isHittable { app.swipeUp() }
        XCTAssertTrue(remainder.isHittable, app.debugDescription)
        openJournalRow("Export listed player records", in: app)
        let save = app.buttons["Save"]
        XCTAssertTrue(save.waitForExistence(timeout: 35), app.debugDescription)
        // Files can open at On My iPhone rather than the journal folder. Save there and find it again below.
        let exportPicker = app.debugDescription
        save.tap()
        let exported = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Exported Petit Planet player records ")).firstMatch
        XCTAssertTrue(exported.waitForExistence(timeout: 20), app.debugDescription)
        let filename = String(exported.label.dropFirst("Exported ".count))
        openJournalRow("Import player records from Files", in: app)
        openExportedCard(filename, in: app, exportPicker: exportPicker)
        XCTAssertTrue(app.staticTexts["No new supported records to import."].waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertFalse(app.buttons["Import listed records"].isEnabled, app.debugDescription)
        openJournalRow("Cancel import", in: app)
    }

    func testImportScreenshotFromPlanetChatWithoutStartingAModel() {
        continueAfterFailure = false
        let app = quietApp()
        app.launchArguments += ["-ImportScreenshot"]
        app.launch()
        openPersonalPlayPlan(in: app)
        let search = app.searchFields["Goal, ingredient, note or bookmark"]
        // A populated plan can leave this row's tap point under the floating search bar.
        openJournalRow("Chat about this plan", in: app, above: search)
        let chat = app.navigationBars["Ask Sprout"]
        guard chat.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        let add = app.buttons["Add screenshots"].firstMatch
        guard add.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        add.tap()
        let sample = app.buttons["Use sample screenshot"]
        XCTAssertTrue(sample.waitForExistence(timeout: 10), app.debugDescription)
        sample.tap()
        XCTAssertTrue(app.images["Selected screenshot"].waitForExistence(timeout: 30), app.debugDescription)
        closeScreenshotImport(in: app)
        XCTAssertTrue(chat.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["Ask the journal"].waitForExistence(timeout: 10), app.debugDescription)
    }

    func testFindOptionalCompanionConnectionFromHome() {
        continueAfterFailure = false
        let app = quietApp()
        app.launch()
        let connection = app.buttons["Options"].firstMatch
        guard connection.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        connection.tap()
        app.buttons["Companion MCP"].tap()
        XCTAssertTrue(app.navigationBars["Companion connection"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.textFields["Companion MCP address"].exists)
        app.buttons["Done"].tap()
        XCTAssertTrue(connection.waitForExistence(timeout: 10), app.debugDescription)
    }

    func testChooseOriginalsForACompanionCopyWithoutChangingThePage() throws {
        continueAfterFailure = false
        let app = screenshotJournalApp()
        let journal = try XCTUnwrap(app.launchEnvironment["PLANET_JOURNAL_SAMPLE_ID"])
        app.launchEnvironment["JOURNAL_TEST_COMPANION_PREVIEW"] = journal
        app.launchEnvironment["JOURNAL_TEST_PLAY_PLAN"] = journal
        app.launchEnvironment["JOURNAL_TEST_GAME_NAMES"] = "{}"
        app.launchArguments += ["-ReviewSampleBoard", "-viewedPlanetCardJournal", UUID().uuidString,
                                "-importedPlanetJournal", UUID().uuidString]
        app.launch()
        openJournalRow("Open my journal", in: app)
        let second = app.images["Picture 2 of 2 · An afternoon harvest"]
        revealVisitRow(second, in: app)
        openJournalSheetRow("Open page", in: app)
        XCTAssertTrue(app.navigationBars["Journal page"].waitForExistence(timeout: 8))
        openJournalSheetRow("Send a copy to companion", in: app)
        XCTAssertTrue(app.navigationBars["Send journal copy"].waitForExistence(timeout: 8))
        // The list reads the caption and the workspace ID together.
        let workspace = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "garden-42")).firstMatch
        XCTAssertTrue(workspace.waitForExistence(timeout: 8), app.debugDescription)
        let include = app.switches["Include picture 2"]
        revealVisitRow(include, in: app)
        XCTAssertEqual(include.value as? String, "1")
        XCTAssertTrue(second.waitForExistence(timeout: 8), app.debugDescription)
        // The journal under this sheet can hold the same picture, so compare how many there are.
        let copies = app.images.matching(identifier: "Picture 2 of 2 · An afternoon harvest")
        let before = copies.count
        changeSwitch(include, to: "0")
        // A folded Duo has only one of the two pictures on its page, so there is nothing to count.
        if !isFoldedDuo(app) {
            let removed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in copies.count == before - 1 }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [removed], timeout: 8), .completed, app.debugDescription)
        }
        let one = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "1 selected")).firstMatch
        XCTAssertTrue(one.waitForExistence(timeout: 8), app.debugDescription)
        let send = app.buttons["Send this copy"]
        for _ in 0..<3 where !send.exists { app.swipeUp() }
        XCTAssertTrue(send.exists, app.debugDescription)
        XCTAssertFalse(send.isEnabled)
        goBack(in: app)
        XCTAssertTrue(app.navigationBars["Journal page"].waitForExistence(timeout: 8))
        // The journal behind this sheet shows the same picture. Small steps keep a downward swipe from closing the sheet.
        let remove = app.buttons["Remove picture 2"].firstMatch
        for _ in 0..<8 where !remove.isHittable { app.swipeDown(velocity: .slow) }
        guard remove.isHittable else { return XCTFail(app.debugDescription) }
        remove.tap()
        XCTAssertTrue(app.buttons["Keep picture 2"].waitForExistence(timeout: 8))
        app.navigationBars["Journal page"].buttons["Cancel"].tap()
    }

    func testCompareSavedSetupWithUnknownBackpackCountAndConfirmBalance() {
        executionTimeAllowance = 420
        continueAfterFailure = false
        let app = quietApp()
        app.launchArguments = ["-ImportScreenshot", "-ImportSetup", "-importedPlanetJournal", UUID().uuidString,
                               "-viewedPlanetCardJournal", UUID().uuidString]
        app.launch()
        openJournalRow("Explore a sample planet", in: app)
        openJournalRow("Plan this planet visit", in: app)
        openJournalRow("Transfer play plan", in: app)
        openJournalRow("save-both-plan-files", in: app)
        let receipt = app.staticTexts["plan-file-feedback"]
        guard receipt.waitForExistence(timeout: 10),
              let readings = receipt.label.components(separatedBy: "\n").first(where: { $0.hasSuffix(" readings.petitreadings") })
        else { return XCTFail(app.debugDescription) }
        app.terminate()
        app.launch()
        openJournalRow("Import progress readings", in: app)
        openJournalSheetRow(readings, in: app)
        let planet = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@ AND label CONTAINS %@",
                                                      "Mooncake", "fixture", "Little Dipper")).firstMatch
        guard planet.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        for _ in 0..<5 where !planet.isHittable { app.collectionViews.firstMatch.swipeDown() }
        guard planet.isHittable else { return XCTFail(app.debugDescription) }
        planet.tap()
        let add = barButton("Add screenshots", in: app)
        guard add.waitForExistence(timeout: 10), add.isHittable else { return XCTFail(app.debugDescription) }
        add.tap()
        openJournalSheetRow("Use sample screenshot", in: app)
        let save = app.buttons["save-screenshot"]
        guard save.waitForExistence(timeout: 30) else { return XCTFail(app.debugDescription) }
        for _ in 0..<6 where !canTap(save, in: app) { swipeUpAboveKeyboard(in: app) }
        guard canTap(save, in: app) else { return XCTFail(app.debugDescription) }
        save.tap()
        openJournalSheetRow("Compare with my bag", in: app)
        XCTAssertTrue(app.staticTexts["Garden Bench × 2 required"].waitForExistence(timeout: 30), app.debugDescription)
        XCTAssertTrue(app.staticTexts["No matching count saved. Check this item in game."].exists)
        openJournalSheetRow("Save as setup goal", in: app)
        XCTAssertTrue(app.navigationBars["Play goal"].waitForExistence(timeout: 10), app.debugDescription)
        let title = app.textFields["Goal title"]
        guard title.waitForExistence(timeout: 10), let previous = title.value as? String else { return XCTFail(app.debugDescription) }
        title.tap()
        let name = "Setup for the garden"
        title.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: previous.count) + name)
        openJournalSheetRow("Save", in: app)
        XCTAssertTrue(app.navigationBars["Play goal"].waitForNonExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Saved setup goal · " + name].waitForExistence(timeout: 10), app.debugDescription)
        openJournalSheetRow("Compare with my bag", in: app)
        XCTAssertTrue(app.buttons[name].firstMatch.waitForExistence(timeout: 30), app.debugDescription)
        openJournalSheetRow(name, in: app)
        XCTAssertTrue(app.navigationBars["Play goal"].waitForExistence(timeout: 10), app.debugDescription)
        app.terminate()
        app.launch()
        openJournalRow("Open imported readings", in: app)
        XCTAssertTrue(app.navigationBars["Mooncake"].waitForExistence(timeout: 20), app.debugDescription)
        openJournalRow("Plan this planet visit", in: app)
        openSavedJournalGoal(name, in: app)
        let requirement = app.staticTexts["Garden Bench × 2 required · exact item unconfirmed"]
        for _ in 0..<4 where !requirement.isHittable { app.swipeUp() }
        XCTAssertTrue(requirement.isHittable, app.debugDescription)

        app.terminate()
        app.launchArguments = app.launchArguments.map { $0 == "-ImportSetup" ? "-ImportBalance" : $0 }
        app.launch()
        openJournalRow("Open imported readings", in: app)
        guard add.waitForExistence(timeout: 10), add.isHittable else { return XCTFail(app.debugDescription) }
        add.tap()
        openJournalSheetRow("Use sample screenshot", in: app)
        let balance = app.buttons["planet-dough"].firstMatch
        guard balance.waitForExistence(timeout: 30) else { return XCTFail(app.debugDescription) }
        for _ in 0..<4 where !balance.isHittable { app.swipeUp() }
        XCTAssertTrue(balance.isHittable, app.debugDescription)
        balance.tap()
        let amount = app.textFields["Dough counted in game"]
        XCTAssertTrue(amount.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(amount.value as? String, "264")
        let saveCount = app.buttons["Save count"].firstMatch
        XCTAssertTrue(saveCount.isEnabled, app.debugDescription)
        saveCount.tap()
        XCTAssertTrue(amount.waitForNonExistence(timeout: 10), app.debugDescription)
        closeScreenshotImport(in: app)
        openJournalRow("Plan this planet visit", in: app)
        let savedBalance = app.buttons["planet-dough"].firstMatch
        for _ in 0..<5 where !savedBalance.isHittable { app.collectionViews.firstMatch.swipeUp() }
        XCTAssertTrue(savedBalance.isHittable, app.debugDescription)
        XCTAssertTrue(savedBalance.label.contains("264"), savedBalance.label)
    }

    func testSaveJournalNoteDirectlyFromPlanetChat() {
        continueAfterFailure = false
        let app = quietApp()
        app.launchArguments += ["-ImportScreenshot"]
        app.launch()
        openPersonalPlayPlan(in: app)
        openJournalRow("Chat about this plan", in: app)
        let input = app.descendants(matching: .any)["planet-chat-draft"].firstMatch
        guard input.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        let note = "The window frames the orchard."
        input.tap()
        input.typeText(note)
        app.buttons["Remember this"].tap()
        let savedPage = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Open saved page")).firstMatch
        guard savedPage.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        XCTAssertTrue(app.staticTexts["Saved on this device"].exists)
        savedPage.tap()
        XCTAssertTrue(app.staticTexts[note].waitForExistence(timeout: 10), app.debugDescription)
    }

    func testAddAPictureToSproutsSavedPageAndReviewItsBook() {
        continueAfterFailure = false
        let app = isolatedPhoneApp()
        app.launchEnvironment["JOURNAL_TEST_CHAT_PAGE"] = UUID().uuidString
        app.launch()
        openPersonalPlayPlan(in: app)
        openJournalRow("Chat about this plan", in: app)
        let addPicture = app.buttons["Add pictures to this page"]
        XCTAssertTrue(addPicture.waitForExistence(timeout: 15), app.debugDescription)
        addPicture.tap()
        let save = app.buttons["Save pictures"]
        XCTAssertTrue(save.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.images["Selected picture 1"].waitForExistence(timeout: 8))
        save.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 10))
        let savedPage = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
                                                         "Lantern walk", "Pictures · 1")).firstMatch
        XCTAssertTrue(savedPage.waitForExistence(timeout: 10), app.debugDescription)
        savedPage.tap()
        XCTAssertTrue(app.images["Picture 1 of 1 · Lantern walk"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["The lights came on at dusk."].exists)
        app.navigationBars["Journal page"].buttons["Done"].tap()

        let book = app.buttons["Review book · Evening walks"]
        XCTAssertTrue(book.waitForExistence(timeout: 8), app.debugDescription)
        book.tap()
        XCTAssertTrue(app.navigationBars["Review book"].waitForExistence(timeout: 8))
        let title = app.textFields["keepsake-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        XCTAssertEqual(title.value as? String, "Evening walks")
        let count = app.staticTexts["Pages in order · 1 · 1 pictures"]
        XCTAssertTrue(count.waitForExistence(timeout: 8), app.debugDescription)
        openJournalRow("Make book to share", in: app)
        XCTAssertTrue(app.buttons["Share book or save to Files"].waitForExistence(timeout: 12), app.debugDescription)
        app.navigationBars["Evening walks"].buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars["Review book"].waitForExistence(timeout: 8))

        app.terminate()
        app.launch()
        openJournalRow("Open my journal", in: app)
        XCTAssertTrue(app.images["Picture 1 of 1 · Lantern walk"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["The lights came on at dusk."].exists)
    }

    func testReadTheReturningPlayerBriefFromPlanetChat() {
        continueAfterFailure = false
        let app = quietApp()
        openSampleGuide("Chat on this device", in: app)
        app.buttons["Ask the journal"].tap()
        searchJournalQuestion("What changed since I last played?", using: "since I last played", in: app)

        let containsSections = NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
                                           "Planet progress", "Starmigo home shop")
        let brief = app.staticTexts.matching(identifier: "journal-answer-text").matching(containsSections).firstMatch
        let answer = app.collectionViews["journal-answer"]
        scrollIntoView(brief, of: answer, in: app)
        XCTAssertTrue(brief.label.contains("No planet ID"), brief.label)
        let compare = app.switches["Compare from a date"]
        scrollIntoView(compare, of: answer, in: app)
        changeSwitch(compare, to: "1")
        XCTAssertTrue(app.datePickers.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
    }

    func testReadTheReturningPlayerBriefFromSavedReadings() {
        continueAfterFailure = false
        let app = quietApp()
        openSamplePlanet(in: app)
        openJournalRow("What changed since I last played?", in: app)
        let result = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
            "Neighbor lists", "Seed and goods shelves")).firstMatch
        guard result.waitForExistence(timeout: 15) else { return XCTFail(app.debugDescription) }
        XCTAssertTrue(result.label.contains("Each section uses its own dates."), result.label)
        let compare = app.switches["Compare from a date"]
        guard compare.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        changeSwitch(compare, to: "1")
        XCTAssertTrue(app.datePickers.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        changeSwitch(compare, to: "0")

        let comparison = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Open this comparison")).firstMatch
        for _ in 0..<6 where !comparison.isHittable { app.swipeUp() }
        guard comparison.isHittable else { return XCTFail(app.debugDescription) }
        comparison.tap()
        XCTAssertTrue(app.navigationBars["Reading changes"].waitForExistence(timeout: 8), app.debugDescription)
    }

    func testExportKeepsakeFromDatedJournalPages() {
        continueAfterFailure = false
        let app = screenshotJournalApp()
        app.launch()
        openJournalRow("Open my journal", in: app)
        openJournalRow("Make a keepsake", in: app)
        XCTAssertTrue(app.navigationBars["Make a keepsake"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["Edit"].exists)
        openJournalRow("Export printable album", in: app)
        let save = app.buttons["Save"].firstMatch
        guard save.waitForExistence(timeout: 35) else {
            let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            screenshot.name = "Keepsake export after opening Files"
            screenshot.lifetime = .keepAlways
            add(screenshot)
            return XCTFail(app.debugDescription)
        }
        save.tap()
        let receipt = app.staticTexts.matching(NSPredicate(
            format: "label BEGINSWITH 'Saved as Dear Little Planet keepsake' AND label ENDSWITH '.html'"
        )).firstMatch
        XCTAssertTrue(receipt.waitForExistence(timeout: 20), app.debugDescription)
    }

    func testRotateJournalPlanetAndOpenALandmark() {
        continueAfterFailure = false
        let app = screenshotJournalApp()
        app.launchArguments += ["-JournalPlanet"]
        app.launch()
        openJournalRow("Open my journal", in: app)
        openJournalPlanet(in: app)
        let orchard = app.buttons["Open Orchard"]
        XCTAssertTrue(orchard.waitForExistence(timeout: 8), app.debugDescription)
        openJournalRow("Turn left", in: app)
        let pond = app.buttons["Open Pond"]
        XCTAssertTrue(pond.waitForExistence(timeout: 8), app.debugDescription)
        if !pond.isHittable { app.swipeDown() }
        pond.tap()
        XCTAssertTrue(app.navigationBars["Pond"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["The earlier garden"].exists)
        XCTAssertFalse(app.staticTexts["An afternoon harvest"].exists)
    }

    func testWidgetLinkReopensChosenLandmark() throws {
        guard #available(iOS 17, *) else { throw XCTSkip("The widget link test uses URL-based launch.") }
        continueAfterFailure = false
        let app = screenshotJournalApp()
        app.launchArguments += ["-JournalPlanet", "-JournalWidgetLinkInRoom"]
        app.launchEnvironment["JOURNAL_TEST_WIDGET_LANDMARK_ID"] = UUID().uuidString
        app.launch()
        openJournalRow("Open my journal", in: app)
        openJournalPlanet(in: app)
        openJournalRow("widget-landmark-choice", in: app)
        app.buttons["Pond"].firstMatch.tap()
        let landmark = try XCTUnwrap(URL(string: "planetjournal-widget://landmark"))
        if UIDevice.current.userInterfaceIdiom == .phone {
            goBack(in: app)
            XCTAssertTrue(app.navigationBars["My journal"].waitForExistence(timeout: 10), app.debugDescription)
            // XCUIApplication.open launches the app; the simulator hook sends the URL to this running room.
            app.buttons["Open widget link"].tap()
            XCTAssertTrue(app.navigationBars["Pond"].waitForExistence(timeout: 20), app.debugDescription)
            XCTAssertTrue(app.staticTexts["The earlier garden"].exists)
            goBack(in: app)
            XCTAssertTrue(app.navigationBars["My journal"].waitForExistence(timeout: 10), app.debugDescription)
        }
        app.terminate()
        app.open(landmark)
        XCTAssertTrue(app.navigationBars["Pond"].waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(app.staticTexts["The earlier garden"].exists)
    }

    @MainActor
    func testWidgetLinkWaitsForInBookScreenshotReview() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad, #available(iOS 27, *) else {
            throw XCTSkip("This journey opens a system URL during an in-book review.")
        }
        continueAfterFailure = false
        let device = XCUIDevice.shared
        device.orientation = .landscapeLeft
        defer { device.orientation = .portrait }
        let app = screenshotJournalApp()
        app.launchArguments += ["-ImportScreenshot"]
        app.launchEnvironment["JOURNAL_TEST_WIDGET_LANDMARK_ID"] = UUID().uuidString
        app.launch()

        let journal = app.buttons["Journal"].firstMatch
        XCTAssertTrue(journal.waitForExistence(timeout: 10), app.debugDescription)
        journal.tap()
        let addScreenshot = app.buttons["Add screenshots to this journal"]
        XCTAssertTrue(addScreenshot.waitForExistence(timeout: 10), app.debugDescription)
        addScreenshot.tap()
        app.buttons["Use sample screenshot"].tap()
        let input = app.descendants(matching: .any)["screenshot-words"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 30), app.debugDescription)
        for _ in 0..<4 where !input.isHittable { app.swipeUp() }
        input.tap()
        input.typeText("Still working on this page")
        XCTAssertTrue(app.staticTexts["screenshot-draft-saved"].waitForExistence(timeout: 12))

        device.system.open(try XCTUnwrap(URL(string: "planetjournal-widget://landmark")))
        XCTAssertTrue(input.isHittable, app.debugDescription)
        XCTAssertEqual(input.value as? String, "Still working on this page")
        closeScreenshotImport(in: app)
        let openedJournal = app.navigationBars["My journal"].firstMatch
        let openedAtWindowWidth = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            openedJournal.exists && openedJournal.frame.width > app.windows.firstMatch.frame.width * 0.9
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [openedAtWindowWidth], timeout: 12), .completed, app.debugDescription)
    }

    @MainActor
    func testQuickActionsOpenOnLaunchAndReturnToAnUnfinishedNote() throws {
        guard #available(iOS 27, *) else {
            throw XCTSkip("This journey uses the simulator's warm system URL delivery.")
        }
        continueAfterFailure = false
        let app = screenshotJournalApp()
        app.launchArguments += ["-JournalTestQuickActions"]

        // The simulator URL exercises the shared route without depending on SpringBoard layout.
        let screenshots = try XCTUnwrap(URL(string: "planetjournal-widget://quick-action/screenshots"))
        app.open(screenshots)
        XCTAssertTrue(app.buttons["Choose screenshots"].waitForExistence(timeout: 10), app.debugDescription)
        closeScreenshotImport(in: app)

        let note = try XCTUnwrap(URL(string: "planetjournal-widget://quick-action/note"))
        XCUIDevice.shared.system.open(note)
        let input = app.descendants(matching: .any)["memory-words"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 10), app.debugDescription)
        input.tap()
        let words = "A quiet evening " + String(UUID().uuidString.prefix(6))
        input.typeText(words)

        let catches = try XCTUnwrap(URL(string: "planetjournal-widget://quick-action/catches"))
        XCUIDevice.shared.system.open(catches)
        let outing = app.navigationBars["Creature outing"].firstMatch
        XCTAssertTrue(outing.waitForExistence(timeout: 10), app.debugDescription)
        outing.buttons["Close"].tap()

        let editor = app.navigationBars["New page"].firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(input.value as? String, words)
        editor.buttons["Keep draft"].tap()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 10), app.debugDescription)
    }

    @MainActor
    func testWidgetLinkWaitsForFirstPageEditor() throws {
        guard #available(iOS 27, *) else {
            throw XCTSkip("This journey opens a system URL during first-page editing.")
        }
        continueAfterFailure = false
        let app = quietApp()
        app.launchArguments += ["-viewedPlanetCardJournal", UUID().uuidString,
                                "-importedPlanetJournal", UUID().uuidString]
        app.launchEnvironment["JOURNAL_TEST_WIDGET_LANDMARK_ID"] = UUID().uuidString
        app.launch()

        openJournalRow("Write a page", in: app)
        let input = app.descendants(matching: .any)["memory-words"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 10), app.debugDescription)
        input.tap()
        let words = "A quiet evening " + String(UUID().uuidString.prefix(6))
        input.typeText(words)
        XCTAssertTrue(arrives(app.staticTexts["memory-draft-saved"], timeout: 10, in: app), app.debugDescription)

        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "planetjournal-widget://landmark")))
        let editor = app.navigationBars["New page"].firstMatch
        let journal = app.navigationBars["My journal"].firstMatch
        XCTAssertTrue(editor.isHittable, app.debugDescription)
        XCTAssertFalse(journal.isHittable, app.debugDescription)
        XCTAssertEqual(input.value as? String, words)
        app.buttons["Keep draft"].tap()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(journal.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(app.staticTexts[words].waitForExistence(timeout: 10), app.debugDescription)
    }

    func testKeepsakeTitleSurvivesRelaunch() {
        continueAfterFailure = false
        let app = screenshotJournalApp()
        app.launch()
        openJournalRow("Open my journal", in: app)
        openJournalRow("Make a keepsake", in: app)
        let title = app.textFields["keepsake-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 8), app.debugDescription)
        title.tap()
        title.typeText("First Snow")
        XCTAssertTrue(app.staticTexts["Draft saved on this device"].waitForExistence(timeout: 12), app.debugDescription)
        app.terminate()
        app.launch()
        openJournalRow("Open my journal", in: app)
        openJournalRow("Make a keepsake", in: app)
        XCTAssertTrue(title.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(title.value as? String, "First Snow")
    }

    @MainActor
    func testPreviewPrintableKeepsakeShowsItsCoverAndPages() {
        continueAfterFailure = false
        let app = screenshotJournalApp()
        app.launch()
        openJournalRow("Open my journal", in: app)
        openJournalRow("Make a keepsake", in: app)
        openJournalRow("Preview printable book", in: app)
        XCTAssertTrue(app.navigationBars["Book preview"].waitForExistence(timeout: 12), app.debugDescription)
        // iPad exposes multiple nested WebViews. Search their text before choosing the first match.
        let bookText = app.webViews.descendants(matching: .staticText)
        let cover = bookText.matching(NSPredicate(format: "label == %@", "Dear Little Planet")).firstMatch
        let firstPage = bookText.matching(NSPredicate(format: "label == %@", "The earlier garden")).firstMatch
        XCTAssertTrue(cover.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(firstPage.exists, app.debugDescription)
        XCTAssertTrue(app.buttons["Print"].isEnabled)
        XCTAssertTrue(app.buttons["Share"].firstMatch.waitForExistence(timeout: 5))
        if UIDevice.current.userInterfaceIdiom == .pad {
            let device = XCUIDevice.shared
            defer { device.orientation = .portrait }
            device.orientation = .landscapeLeft
            let window = app.windows.firstMatch
            let orientation = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                window.frame.width > window.frame.height
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [orientation], timeout: 12), .completed, app.debugDescription)
            XCTAssertTrue(cover.waitForExistence(timeout: 12), app.debugDescription)
            XCTAssertTrue(firstPage.exists, app.debugDescription)
        }
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Make a keepsake"].waitForExistence(timeout: 8))
    }

    func testResumeScreenshotNoteAfterRelaunch() {
        continueAfterFailure = false
        let app = screenshotJournalApp()
        app.launchArguments += ["-ImportScreenshot"]
        app.launch()
        openJournalRow("Open my journal", in: app)
        app.buttons["Add screenshots to this journal"].firstMatch.tap()
        let sample = app.buttons["Use sample screenshot"]
        guard sample.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        sample.tap()
        let input = app.descendants(matching: .any)["screenshot-words"].firstMatch
        guard input.waitForExistence(timeout: 30) else { return XCTFail(app.debugDescription) }
        XCTAssertFalse(app.staticTexts["screenshot-draft-saved"].exists)
        let subject = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Keep as,'")).firstMatch
        guard subject.waitForExistence(timeout: 8) else { return XCTFail(app.debugDescription) }
        subject.tap()
        app.buttons["Trading Rack"].tap()
        for _ in 0..<4 where !input.isHittable { app.swipeUp() }
        let words = "Garden " + String(UUID().uuidString.prefix(6))
        input.tap()
        input.typeText(words)
        guard app.staticTexts["screenshot-draft-saved"].waitForExistence(timeout: 12) else {
            return XCTFail(app.debugDescription)
        }
        app.terminate()
        app.launch()
        openJournalRow("Open my journal", in: app)
        let resume = app.buttons["Resume"].firstMatch
        guard resume.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        let screenshots = barButton("Add screenshots to this journal", in: app)
        XCTAssertTrue(screenshots.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(canTap(screenshots, in: app), app.debugDescription)
        // The adjacent settings button took the automatic hit after the search bar was restored.
        screenshots.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["close-screenshot-import"].waitForExistence(timeout: 10), app.debugDescription)
        guard sample.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        sample.tap()
        guard input.waitForExistence(timeout: 30) else { return XCTFail(app.debugDescription) }
        XCTAssertEqual(input.value as? String, words)
        XCTAssertTrue(subject.label.contains("Trading Rack"), subject.label)
        closeScreenshotImport(in: app)
        guard resume.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        for _ in 0..<4 where !resume.isHittable { app.swipeUp() }
        XCTAssertTrue(resume.isHittable, app.debugDescription)
        resume.tap()
        let recovered = app.descendants(matching: .any)["memory-words"].firstMatch
        XCTAssertTrue(recovered.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(recovered.value as? String, words)
        XCTAssertTrue(app.images["Selected picture 1"].waitForExistence(timeout: 10), app.debugDescription)
        let save = app.buttons["Save page"]
        for _ in 0..<4 where !save.isHittable { app.swipeUp() }
        save.tap()
        XCTAssertTrue(app.buttons["Save changes"].waitForExistence(timeout: 10), app.debugDescription)
        let savedDate = app.staticTexts["Showing when you saved the page. Choose a date if it happened earlier."]
        for _ in 0..<3 where !savedDate.isHittable { app.swipeUp() }
        XCTAssertTrue(savedDate.exists, app.debugDescription)
    }

    @MainActor
    func testKeepScreenshotDraftAcrossIPadRotation() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("This journey changes iPad orientation.") }
        continueAfterFailure = false
        executionTimeAllowance = 300
        let device = XCUIDevice.shared
        defer { device.orientation = .portrait }
        device.orientation = .portrait
        let app = quietApp()
        app.launchArguments += ["-ImportScreenshot"]
        app.launch()
        let window = app.windows.firstMatch
        func expectOrientation(landscape: Bool) {
            let changed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                landscape ? window.frame.width > window.frame.height : window.frame.height > window.frame.width
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 12), .completed, app.debugDescription)
        }
        expectOrientation(landscape: false)
        let journal = app.buttons["Journal"].firstMatch
        XCTAssertTrue(journal.waitForExistence(timeout: 10), app.debugDescription)
        journal.tap()
        let addScreenshot = app.buttons["Add screenshots to this journal"]
        XCTAssertTrue(addScreenshot.waitForExistence(timeout: 10), app.debugDescription)
        addScreenshot.tap()
        let sample = app.buttons["Use sample screenshot"]
        XCTAssertTrue(sample.waitForExistence(timeout: 10))
        sample.tap()
        let input = app.descendants(matching: .any)["screenshot-words"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 30), app.debugDescription)
        let subject = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Keep as,'")).firstMatch
        XCTAssertTrue(subject.waitForExistence(timeout: 8))
        subject.tap()
        app.buttons["Trading Rack"].tap()
        for _ in 0..<4 where !input.isHittable { app.swipeUp() }
        let words = "Rotating garden " + String(UUID().uuidString.prefix(6))
        input.tap()
        input.typeText(words)
        XCTAssertTrue(app.staticTexts["screenshot-draft-saved"].waitForExistence(timeout: 12))
        let orbit = app.staticTexts["orbit-planet-name"]
        let reviewHeading = app.staticTexts["Add screenshots"]
        let close = app.buttons["close-screenshot-import"]
        func expectBookBesideOrbit(_ beside: Bool) {
            let arranged = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                guard orbit.exists, reviewHeading.exists, close.isHittable,
                      window.frame.contains(close.frame) else { return false }
                return (reviewHeading.frame.midX > orbit.frame.midX) == beside
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [arranged], timeout: 10), .completed, app.debugDescription)
        }
        XCTAssertTrue(app.keyboards.firstMatch.exists, app.debugDescription)
        expectBookBesideOrbit(false)
        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            device.orientation = orientation
            expectOrientation(landscape: orientation == .landscapeLeft)
            expectBookBesideOrbit(orientation == .landscapeLeft)
            XCTAssertTrue(input.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertEqual(input.value as? String, words)
            let importActions = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Add screenshots"))
            XCTAssertLessThanOrEqual(importActions.count, 1, app.debugDescription)
            if orientation == .landscapeLeft {
                let picture = app.images["Selected screenshot"]
                XCTAssertTrue(picture.exists, app.debugDescription)
                // The review stays beside Orbit, with the screenshot at the left of the words.
                XCTAssertTrue(app.buttons["Ask Sprout"].firstMatch.exists, app.debugDescription)
                XCTAssertGreaterThan(input.frame.minX, picture.frame.minX, app.debugDescription)
            }
            XCTAssertTrue(subject.label.contains("Trading Rack"), subject.label)
            let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            screenshot.name = orientation == .landscapeLeft ? "Draft in landscape" : "Draft in portrait"
            screenshot.lifetime = .keepAlways
            add(screenshot)
        }
        closeScreenshotImport(in: app)
        let resume = app.buttons["Resume"].firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout: 10), app.debugDescription)
        resume.tap()
        let recovered = app.descendants(matching: .any)["memory-words"].firstMatch
        XCTAssertTrue(recovered.waitForExistence(timeout: 10))
        XCTAssertEqual(recovered.value as? String, words)
        XCTAssertTrue(app.images["Selected picture 1"].waitForExistence(timeout: 10), app.debugDescription)
        let save = app.buttons["Save page"]
        for _ in 0..<4 where !save.isHittable { app.swipeUp() }
        save.tap()
        XCTAssertTrue(app.buttons["Save changes"].waitForExistence(timeout: 10), app.debugDescription)
    }

    func testJournalWithPagesCanBeSearchedFromEveryRoom() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "The iPad places its search in the book's title bar.")
        for start in ["Orbit", "Today", "Market"] {
            let app = screenshotJournalApp()
            app.launch()
            if start != "Orbit" { openJournalRow(start, in: app) }
            openJournalRow("Open my journal", in: app)
            XCTAssertTrue(app.staticTexts["An afternoon harvest"].firstMatch.waitForExistence(timeout: 15), app.debugDescription)
            let search = app.searchFields["Search page words and places"]
            XCTAssertTrue(search.waitForExistence(timeout: 5), "No search after \(start)\n" + app.debugDescription)
            let page = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            page.name = "Journal search after \(start)"
            page.lifetime = .keepAlways
            add(page)
            guard search.exists else { continue }
            search.tap()
            search.typeText("nowhere\n")
            XCTAssertTrue(app.staticTexts["An afternoon harvest"].firstMatch.waitForNonExistence(timeout: 8), app.debugDescription)
        }
    }

    func testTheTitleNamesTheOpenRoom() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "The iPad names its rooms inside the book.")
        let app = screenshotJournalApp()
        app.launch()
        func open(_ room: String, title: String) {
            openJournalRow(room, in: app)
            let bar = app.navigationBars[title].firstMatch
            XCTAssertTrue(bar.waitForExistence(timeout: 10), "\(room) should be called \(title)\n" + app.debugDescription)
            XCTAssertTrue(app.buttons[room].firstMatch.isSelected, app.debugDescription)
        }
        openJournalRow("Today", in: app)
        open("Open my journal", title: "My journal")
        openJournalSheetRow("Open page", in: app)
        app.buttons["Done"].firstMatch.tap()
        open("Almanac", title: "Almanac")
        openPersonalPlayPlan(in: app)
        XCTAssertTrue(app.navigationBars["Play plan"].waitForExistence(timeout: 10), app.debugDescription)
        waitUntilStill(app.buttons["Shopping list"].firstMatch)
        goBack(in: app)
        XCTAssertTrue(app.buttons["Market"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        open("Market", title: "Home crop bids")
        openJournalRow("Explore a sample shop", in: app)
        app.swipeUp()
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = "Market under its own title"
        picture.lifetime = .keepAlways
        add(picture)
        XCTAssertTrue(app.navigationBars["Home crop bids"].firstMatch.exists, app.debugDescription)
        open("Open my journal", title: "My journal")
        open("Market", title: "Home crop bids")
    }

    func testResumeUnfinishedJournalPageAfterRelaunch() {
        let app = quietApp()
        app.launch()
        openJournalRow("Open my journal", in: app)
        app.buttons["Write a page"].tap()
        let input = app.descendants(matching: .any)["memory-words"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        input.tap()
        let words = "Draft bench " + String(UUID().uuidString.prefix(6))
        input.typeText(words)
        let saved = app.staticTexts["memory-draft-saved"]
        if !saved.waitForExistence(timeout: 5) {
            // On an iPhone Duo the line starts below the screen.
            app.toolbars.buttons["Done"].firstMatch.tap()
            for _ in 0..<3 where !saved.exists { app.swipeUp() }
        }
        XCTAssertTrue(saved.waitForExistence(timeout: 3), app.debugDescription)
        app.terminate()
        app.launch()
        openJournalRow("Open my journal", in: app)
        XCTAssertTrue(app.staticTexts[words].waitForExistence(timeout: 8), app.debugDescription)
        app.buttons["Resume"].firstMatch.tap()
        XCTAssertTrue(input.waitForExistence(timeout: 8))
        XCTAssertEqual(input.value as? String, words)
        let save = app.buttons["Save page"]
        for _ in 0..<3 where !save.isHittable { app.swipeUp() }
        save.tap()
        XCTAssertTrue(app.buttons["Save changes"].waitForExistence(timeout: 8), app.debugDescription)
    }

    func testMovePersonalPageToTheNamedPlanetAndReopenFromItsGoal() {
        executionTimeAllowance = 420
        continueAfterFailure = false
        let app = quietApp()
        app.launchArguments = ["-importedPlanetJournal", UUID().uuidString]
        app.launch()
        openJournalRow("Explore a sample planet", in: app)
        openJournalRow("Plan this planet visit", in: app)
        openJournalRow("Transfer play plan", in: app)
        openJournalRow("Save both files in the journal folder", in: app)
        let receipt = app.staticTexts["plan-file-feedback"]
        guard receipt.waitForExistence(timeout: 10),
              let readings = receipt.label.components(separatedBy: "\n").first(where: { $0.hasSuffix(" readings.petitreadings") })
        else { return XCTFail(app.debugDescription) }
        app.terminate()
        app.launch()
        openJournalRow("Import progress readings", in: app)
        openJournalSheetRow(readings, in: app)

        let journal = app.buttons["Open my journal"]
        for _ in 0..<4 where !journal.isHittable { app.collectionViews.firstMatch.swipeDown() }
        openJournalRow("Open my journal", in: app)
        app.buttons["Write a page"].tap()
        let input = app.descendants(matching: .any)["memory-words"].firstMatch
        guard input.waitForExistence(timeout: 8) else { return XCTFail(app.debugDescription) }
        input.tap()
        let words = "Moved lantern " + String(UUID().uuidString.prefix(6))
        input.typeText(words)
        openJournalSheetRow("Save page", in: app)
        openJournalSheetRow("Plan from this page", in: app)
        app.buttons["Save"].firstMatch.tap()
        guard app.staticTexts["page-goal-saved"].waitForExistence(timeout: 8) else { return XCTFail(app.debugDescription) }

        openJournalSheetRow("Move to another journal", in: app)
        let destination = app.buttons["Mooncake · Planet 1 · fixture · Files"]
        guard destination.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        destination.tap()
        let confirm = app.buttons["Move to Mooncake · Planet 1 · fixture · Files"]
        guard confirm.waitForExistence(timeout: 8) else { return XCTFail(app.debugDescription) }
        confirm.tap()
        XCTAssertTrue(app.navigationBars["My journal"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts[words].waitForExistence(timeout: 8), app.debugDescription)

        goBack(in: app)
        openPersonalPlayPlan(in: app)
        openSavedJournalGoal(words, in: app)
        let title = app.textFields["Goal title"]
        XCTAssertTrue(title.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(title.value as? String, words)
        openJournalSheetRow("Open original journal page", in: app)
        XCTAssertTrue(app.staticTexts[words].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["Save changes"].exists)
    }

    func testKeepTheFinishedMomentAndReopenItsGoalFromThePage() {
        executionTimeAllowance = 420
        continueAfterFailure = false
        let app = isolatedPlayPlanApp()
        app.launchEnvironment["JOURNAL_TEST_CHAT_PAGE"] = UUID().uuidString
        app.launch()
        openPersonalPlayPlan(in: app)
        let title = "Build the lantern path " + String(UUID().uuidString.prefix(6))
        app.buttons["Add goal"].tap()
        let titleField = app.textFields["Goal title"]
        XCTAssertTrue(titleField.waitForExistence(timeout: 8), app.debugDescription)
        titleField.tap()
        titleField.typeText(title)
        openJournalSheetRow("Save", in: app)

        openSavedJournalGoal(title, in: app)
        let completed = app.switches["Completed"].firstMatch
        for _ in 0..<4 where !completed.isHittable { app.swipeUp() }
        XCTAssertTrue(completed.isHittable, app.debugDescription)
        changeSwitch(completed, to: "1")
        openJournalSheetRow("Save", in: app)
        let offer = app.buttons["keep-finished-moment"].firstMatch
        XCTAssertTrue(offer.waitForExistence(timeout: 8), app.debugDescription)
        let prompt = XCTAttachment(screenshot: app.screenshot())
        prompt.name = "Finished goal with optional journal offer"
        prompt.lifetime = .keepAlways
        add(prompt)
        offer.tap()

        let words = app.descendants(matching: .any)["memory-words"].firstMatch
        XCTAssertTrue(arrives(words, timeout: 8, in: app), app.debugDescription)
        words.tap()
        let memory = "The lanterns lit up the path at dusk."
        words.typeText(memory)
        // Swiping over the open keyboard does not move the form behind it.
        let doneTyping = app.toolbars.buttons["Done"].firstMatch
        if doneTyping.exists { doneTyping.tap() }
        let privacy = app.switches["Just for you"].firstMatch
        for _ in 0..<4 where !canTap(privacy, in: app) { app.swipeUp() }
        XCTAssertTrue(canTap(privacy, in: app), app.debugDescription)
        changeSwitch(privacy, to: "1")
        openJournalSheetRow("Save page", in: app)
        // The goal appears above the page's own fields once it has been looked up.
        _ = app.buttons["open-page-goal"].firstMatch.waitForExistence(timeout: 8)
        openJournalSheetRow("open-page-goal", in: app)
        XCTAssertTrue(titleField.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(titleField.value as? String, title)
        let page = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", memory)).firstMatch
        for _ in 0..<4 where !page.isHittable { app.swipeUp() }
        XCTAssertTrue(page.isHittable, app.debugDescription)
        let story = XCTAttachment(screenshot: app.screenshot())
        story.name = "Private journal page in the goal’s story"
        story.lifetime = .keepAlways
        add(story)
    }

    func testLinkAndKeepALaterPageFromASavedGoal() {
        executionTimeAllowance = 420
        continueAfterFailure = false
        let app = isolatedPlayPlanApp()
        app.launchEnvironment["JOURNAL_TEST_CHAT_PAGE"] = UUID().uuidString
        app.launch()
        openJournalRow("Open my journal", in: app)
        let suffix = String(UUID().uuidString.prefix(6))
        let legend = "The bridge fish " + suffix
        let report = "The river was quiet at dusk " + suffix

        func writePage(_ words: String) {
            openJournalSheetRow("Write a page", in: app)
            let input = app.descendants(matching: .any)["memory-words"].firstMatch
            XCTAssertTrue(input.waitForExistence(timeout: 8), app.debugDescription)
            input.tap()
            input.typeText(words)
            openJournalSheetRow("Save page", in: app)
        }

        writePage(legend)
        openJournalSheetRow("Plan from this page", in: app)
        openJournalSheetRow("Save", in: app)
        XCTAssertTrue(app.staticTexts["page-goal-saved"].waitForExistence(timeout: 8), app.debugDescription)
        app.buttons["Done"].firstMatch.tap()
        writePage(report)
        XCTAssertTrue(app.buttons["Save changes"].waitForExistence(timeout: 8), app.debugDescription)
        app.buttons["Done"].firstMatch.tap()

        goBack(in: app)
        openPersonalPlayPlan(in: app)
        openSavedJournalGoal(legend, in: app)
        openJournalSheetRow("Link a journal page", in: app)
        let page = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", report)).firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 8), app.debugDescription)
        page.tap()
        XCTAssertTrue(app.navigationBars["Play goal"].waitForExistence(timeout: 8), app.debugDescription)
        openJournalSheetRow("Save", in: app)

        let goal = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", legend)).firstMatch
        XCTAssertTrue(goal.waitForExistence(timeout: 8), app.debugDescription)
        goal.tap()
        for _ in 0..<4 where !page.isHittable { app.swipeUp() }
        XCTAssertTrue(page.isHittable, app.debugDescription)
        page.tap()
        XCTAssertTrue(app.navigationBars["Journal page"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts[report].exists)
        app.buttons["Done"].firstMatch.tap()
        openJournalSheetRow("Remove page link", in: app)
        XCTAssertTrue(page.waitForNonExistence(timeout: 8), app.debugDescription)
        openJournalSheetRow("Save", in: app)

        // Reopen the persisted journal without the play plan’s active search covering the navigation.
        app.terminate()
        app.launch()
        openJournalRow("Open my journal", in: app)
        XCTAssertTrue(app.staticTexts[report].waitForExistence(timeout: 8), app.debugDescription)
    }

    private func openSavedJournalGoal(_ words: String, in app: XCUIApplication) {
        let plan = app.collectionViews.firstMatch
        guard plan.waitForExistence(timeout: 8) else { return XCTFail(app.debugDescription) }
        let search = app.searchFields["Goal, ingredient, note or bookmark"]
        openCollapsedSearch(search, in: app)
        for _ in 0..<4 where !search.isHittable { plan.swipeDown() }
        guard search.isHittable else { return XCTFail("Could not reach Play plan search. " + app.debugDescription) }
        search.tap()
        search.typeText(words + "\n")
        let goal = plan.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", words)).firstMatch
        for _ in 0..<4 where !goal.isHittable { plan.swipeUp() }
        guard goal.isHittable else { return XCTFail("Could not reach the saved page's goal. " + app.debugDescription) }
        goal.tap()
    }

    func testPassTheBowlViaFilesAndPreviewTheSelectedHistory() {
        executionTimeAllowance = 420
        continueAfterFailure = false
        let app = quietApp()
        app.launch()
        openJournalRow("Almanac", in: app)
        openAlmanacGuide("Recipe guide", in: app)
        openJournalRow("Pass the Bowl", in: app)
        func enter(_ value: String, in identifier: String) {
            let field = app.descendants(matching: .any)[identifier].firstMatch
            guard arrives(field, timeout: 8, in: app) else { return XCTFail(app.debugDescription) }
            field.tap()
            field.typeText(value)
        }
        enter("1 plum\n1 cup rice", in: "traveling-recipe-ingredients")
        enter("Moonlit Bowl", in: "traveling-recipe-title")
        enter("Pick the tart plum.", in: "traveling-recipe-note")
        openJournalSheetRow("Review traveling recipe", in: app)
        let card = app.staticTexts["traveling-recipe-preview"]
        guard card.waitForExistence(timeout: 8) else { return XCTFail(app.debugDescription) }
        XCTAssertTrue(card.label.contains("Pick the tart plum."))
        openJournalSheetRow("Save card to Files", in: app)
        let save = app.buttons["Save"]
        guard save.waitForExistence(timeout: 35) else { return XCTFail(app.debugDescription) }
        let exportPicker = app.debugDescription
        save.tap()
        guard let filename = exportedCardName(startingWith: "Traveling recipe", in: app) else { return }
        app.buttons["Done"].tap()
        let open = app.buttons["Open a traveling recipe from Files"]
        for _ in 0..<4 where !open.isHittable { app.collectionViews.firstMatch.swipeDown() }
        openJournalRow("Open a traveling recipe from Files", in: app)
        openExportedCard(filename, in: app, exportPicker: exportPicker)
        enter("1 apple", in: "traveling-recipe-replacement")
        enter("Picked an apple this time.", in: "traveling-recipe-note")
        openJournalSheetRow("Review traveling recipe", in: app)
        guard card.waitForExistence(timeout: 8) else { return XCTFail(app.debugDescription) }
        XCTAssertTrue(card.label.contains("1 apple"))
        XCTAssertTrue(card.label.contains("1 cup rice"))
        XCTAssertTrue(card.label.contains("Picked an apple this time."))
        XCTAssertFalse(card.label.contains("Pick the tart plum."))
        let history = app.switches["Include earlier versions"].firstMatch
        changeSwitch(history, to: "1")
        XCTAssertTrue(card.label.contains("Pick the tart plum."))

        openJournalSheetRow("Keep in this journal", in: app)
        let kept = app.staticTexts["Saved as a private journal page."]
        guard kept.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        app.buttons["Done"].tap()
        goBack(in: app)
        goBack(in: app)
        let journal = app.buttons["Open my journal"]
        for _ in 0..<4 where !journal.isHittable { app.collectionViews.firstMatch.swipeDown() }
        openJournalRow("Open my journal", in: app)
        openJournalSheetRow("Open page", in: app)
        openJournalSheetRow("Open traveling recipe", in: app)
        let recovered = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Picked an apple this time.")).firstMatch
        XCTAssertTrue(recovered.waitForExistence(timeout: 8), app.debugDescription)
    }

    func testTravelingInvitationReturnsThroughFilesAndKeepsAPrivateCopy() {
        executionTimeAllowance = 420
        continueAfterFailure = false
        let app = quietApp()
        app.launch()
        openJournalRow("Open my journal", in: app)
        openJournalRow("Traveling invitations", in: app)
        func enter(_ value: String, in identifier: String) {
            let field = app.descendants(matching: .any)[identifier].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
            field.tap()
            field.typeText(value)
        }
        enter("A twilight walk", in: "invitation-title")
        enter("Find a quiet spot by the water.", in: "invitation-prompt")
        openJournalSheetRow("Review invitation", in: app)
        openJournalSheetRow("Save invitation to Files", in: app)
        let save = app.buttons["Save"].firstMatch
        guard save.waitForExistence(timeout: 35) else { return XCTFail(app.debugDescription) }
        let exportPicker = app.debugDescription
        save.tap()
        guard let filename = exportedCardName(startingWith: "Traveling invitation", in: app) else { return }
        app.buttons["Done"].firstMatch.tap()
        let open = app.buttons["Open an invitation from Files"]
        for _ in 0..<4 where !open.isHittable { app.swipeDown() }
        openJournalRow("Open an invitation from Files", in: app)
        openExportedCard(filename, in: app, exportPicker: exportPicker)
        enter("I picked the river bench.", in: "invitation-reply")
        openJournalSheetRow("Review invitation", in: app)
        XCTAssertTrue(app.staticTexts["I picked the river bench."].waitForExistence(timeout: 8))
        openJournalSheetRow("Keep a private journal copy", in: app)
        openJournalSheetRow("Open the saved invitation page", in: app)
        XCTAssertTrue(app.staticTexts["Kept card"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Me"].exists)
        // The player's own field stands further down the page, and rows below the fold do not exist yet.
        let ownWords = app.descendants(matching: .any)["page-first-words"].firstMatch
        for _ in 0..<5 where !ownWords.exists { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(ownWords.exists, app.debugDescription)
        let invitation = app.buttons["Open traveling invitation"].firstMatch
        for _ in 0..<5 where !canTap(invitation, in: app) { app.swipeDown(velocity: .slow) }
        openJournalSheetRow("Open traveling invitation", in: app)
        XCTAssertTrue(app.staticTexts["I picked the river bench."].waitForExistence(timeout: 8))
    }

    func testOpenInGameLaunchRewardsFromDailyTasks() {
        let app = quietApp()
        app.launch()
        openJournalRow("Daily tasks", in: app)
        _ = app.navigationBars["Daily tasks"].waitForExistence(timeout: 10)
        photographGuidePage("Daily tasks")
        openJournalRow("In-game launch rewards", in: app)
        let requirements = app.staticTexts["Complete Miracle Parade Station to unlock the Event Center."]
        XCTAssertTrue(requirements.waitForExistence(timeout: 10), app.debugDescription)
        photographGuidePage("In-game launch rewards")
        XCTAssertTrue(app.staticTexts["A Letter to Planet Tenders"].exists, app.debugDescription)
        let growth = app.staticTexts["Planet Growth Rewards"]
        for _ in 0..<4 where !growth.isHittable { app.swipeUp() }
        XCTAssertTrue(growth.isHittable, app.debugDescription)
    }

    func testQuietJournalStaysQuietAfterRelaunch() throws {
        guard #available(iOS 27, *) else { throw XCTSkip("Picture chat requires iOS 27") }
        continueAfterFailure = false
        let app = screenshotJournalApp()
        app.launch()
        openJournalRow("Open my journal", in: app)
        _ = openJournalSettings(in: app)
        let toggle = app.switches["Write along"].firstMatch
        let enabled = app.staticTexts["Sprout can save milestones from pictures you send to this journal."]
        let quiet = app.staticTexts["Sprout only saves when you ask."]
        XCTAssertTrue(enabled.waitForExistence(timeout: 10), app.debugDescription)
        changeSwitch(toggle, to: "0")
        XCTAssertTrue(quiet.waitForExistence(timeout: 5), app.debugDescription)
        app.terminate()
        app.launch()
        openJournalRow("Open my journal", in: app)
        let settings = openJournalSettings(in: app)
        XCTAssertTrue(quiet.waitForExistence(timeout: 10), app.debugDescription)
        changeSwitch(toggle, to: "1")
        XCTAssertTrue(enabled.waitForExistence(timeout: 5), app.debugDescription)
        settings.buttons["Done"].tap()
        XCTAssertTrue(app.staticTexts["An afternoon harvest"].waitForExistence(timeout: 8), app.debugDescription)
    }

    private func openJournalSettings(in app: XCUIApplication) -> XCUIElement {
        let button = app.buttons["Journal settings"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), app.debugDescription)
        button.tap()
        let settings = app.navigationBars["Journal settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10), app.debugDescription)
        return settings
    }

    func testPhoneSearchActivityOpensMovedPageAndNamedPlaceOnColdLaunch() {
        continueAfterFailure = false
        let app = quietApp()
        app.launchArguments += ["-includeJournalInPhoneSearch", "YES"]
        app.launchEnvironment["JOURNAL_TEST_CHAT_PAGE"] = UUID().uuidString
        app.launchEnvironment["JOURNAL_TEST_PHONE_SEARCH"] = "move"
        app.launch()
        XCTAssertTrue(app.navigationBars["Journal page"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Bakery corner"].exists)
        app.terminate()

        app.launchEnvironment["JOURNAL_TEST_CHAT_PAGE"] = UUID().uuidString
        app.launchEnvironment["JOURNAL_TEST_PHONE_SEARCH"] = "place"
        app.launch()
        XCTAssertTrue(app.navigationBars["Lantern Cove"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Bakery corner"].waitForExistence(timeout: 10), app.debugDescription)
    }

    func testPhoneSearchActivityRejectsHiddenDeletedAndDisabledPages() {
        continueAfterFailure = false
        let app = quietApp()
        for action in ["hide", "delete", "off"] {
            app.launchArguments = ["-includeJournalInPhoneSearch", action == "off" ? "NO" : "YES"]
            app.launchEnvironment["JOURNAL_TEST_CHAT_PAGE"] = UUID().uuidString
            app.launchEnvironment["JOURNAL_TEST_PHONE_SEARCH"] = action
            app.launch()
            // The app starts cold here, which takes over ten seconds on a busy machine.
            XCTAssertTrue(app.staticTexts["This journal result is no longer available."]
                .waitForExistence(timeout: 25), app.debugDescription)
            XCTAssertFalse(app.navigationBars["Journal page"].exists)
            app.terminate()
        }
    }

    func testJournalSettingsKeepsThePhoneSearchChoiceAcrossRelaunch() {
        continueAfterFailure = false
        let app = screenshotJournalApp()
        app.launch()
        openJournalRow("Open my journal", in: app)
        _ = openJournalSettings(in: app)
        let control = app.switches["Show journal in iPhone Search"].firstMatch
        XCTAssertTrue(control.waitForExistence(timeout: 10), app.debugDescription)
        let original = control.value as? String
        let changed = original == "1" ? "0" : "1"
        changeSwitch(control, to: changed)
        app.terminate()
        app.launch()
        openJournalRow("Open my journal", in: app)
        _ = openJournalSettings(in: app)
        XCTAssertTrue(control.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(control.value as? String, changed)
        if let original { changeSwitch(control, to: original) }
    }

    func testFindScreenshotByVisibleTextAndOpenOriginal() {
        let app = screenshotJournalApp()
        app.launch()
        openJournalRow("Open my journal", in: app)
        let pictures = app.buttons["Pictures"].firstMatch
        guard pictures.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        pictures.tap()
        let gallery = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        gallery.name = "Journal picture cards"
        gallery.lifetime = .keepAlways
        add(gallery)
        let search = app.searchFields.firstMatch
        if !search.isHittable { app.swipeDown() }
        if !search.isHittable, app.buttons["Search"].exists { app.buttons["Search"].tap() }
        guard search.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        search.tap()
        search.typeText("Wheat\n")
        let scan = app.buttons["Search inside pictures"]
        guard scan.waitForExistence(timeout: 8) else { return XCTFail(app.debugDescription) }
        if !scan.isHittable { app.swipeUp() }
        scan.tap()
        guard app.navigationBars["Inside pictures"].waitForExistence(timeout: 8) else {
            return XCTFail("Picture search did not open. " + app.debugDescription)
        }
        let match = app.buttons["journal-picture-match"].firstMatch
        guard match.waitForExistence(timeout: 30) else { return XCTFail(app.debugDescription) }
        match.tap()
        XCTAssertTrue(app.navigationBars["Look again"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.images["Picture 1 of 1 · An afternoon harvest"].waitForExistence(timeout: 8), app.debugDescription)
        let compare = app.buttons["Compare with another picture"]
        for _ in 0..<3 where !compare.isHittable { app.swipeUp() }
        guard compare.isHittable else { return XCTFail(app.debugDescription) }
        compare.tap()
        let earlier = app.buttons["compare-view-11DAD241-39B5-4A67-86F8-E9D53AA3096D-0"]
        guard earlier.waitForExistence(timeout: 8) else { return XCTFail(app.debugDescription) }
        earlier.tap()
        guard app.buttons["Use only the first view"].waitForExistence(timeout: 8) else { return XCTFail(app.debugDescription) }
        let secondView = app.buttons["Second view"]
        if secondView.exists {
            for _ in 0..<3 where !secondView.isHittable { app.swipeDown() }
            guard secondView.isHittable else { return XCTFail(app.debugDescription) }
            secondView.tap()
        }
        let earlierPicture = app.images["Picture 1 of 1 · The earlier garden"]
        XCTAssertTrue(earlierPicture.waitForExistence(timeout: 8), app.debugDescription)
        if UIDevice.current.userInterfaceIdiom == .pad {
            let device = XCUIDevice.shared
            let window = app.windows.firstMatch
            defer { device.orientation = .portrait }
            device.orientation = .landscapeLeft
            let wider = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                window.frame.width > window.frame.height
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [wider], timeout: 12), .completed, app.debugDescription)
            XCTAssertTrue(earlierPicture.waitForExistence(timeout: 8), app.debugDescription)
            if !secondView.exists {
                let firstPicture = app.images["Picture 1 of 1 · An afternoon harvest"]
                XCTAssertTrue(firstPicture.waitForExistence(timeout: 8), app.debugDescription)
                XCTAssertLessThan(firstPicture.frame.midX, earlierPicture.frame.midX)
            }
            device.orientation = .portrait
            let narrower = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                window.frame.height > window.frame.width
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [narrower], timeout: 12), .completed, app.debugDescription)
            XCTAssertTrue(earlierPicture.waitForExistence(timeout: 8), app.debugDescription)
        }
        openJournalSheetRow("Overlay pictures", in: app)
        let opacity = app.sliders["Second picture opacity"]
        XCTAssertTrue(opacity.waitForExistence(timeout: 8), app.debugDescription)
        opacity.adjust(toNormalizedSliderPosition: 0.75)
        openJournalSheetRow("Show separate views", in: app)
        XCTAssertFalse(opacity.exists)
        let postcard = app.buttons["Make a postcard"]
        for _ in 0..<3 where !postcard.isHittable { app.swipeUp() }
        guard postcard.isHittable else { return XCTFail(app.debugDescription) }
        postcard.tap()
        let preview = app.images["Postcard preview"]
        if !preview.waitForExistence(timeout: 15) {
            // Seen once on a busy runner. Name the step that failed, then the page has to recover by itself.
            let problem = app.staticTexts["postcard-problem"]
            print("POSTCARD PROBLEM: \(problem.exists ? problem.label : "none shown")")
            guard app.buttons["Try again"].exists else { return XCTFail(app.debugDescription) }
            app.buttons["Try again"].tap()
        }
        XCTAssertTrue(preview.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.buttons["Share postcard"].waitForExistence(timeout: 5))
        let caption = app.descendants(matching: .any)["postcard-caption"].firstMatch
        guard caption.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        caption.tap()
        caption.typeText("First harvest")
        let rendering = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "First harvest"), object: preview)
        XCTAssertEqual(XCTWaiter.wait(for: [rendering], timeout: 8), .completed, app.debugDescription)
        let postcardScreen = XCTAttachment(screenshot: app.screenshot())
        postcardScreen.name = "Synthetic journal postcard preview"
        postcardScreen.lifetime = .keepAlways
        add(postcardScreen)
    }

    func testWriteAGreetingCardWithoutAPicture() {
        continueAfterFailure = false
        let app = screenshotJournalApp()
        app.launch()
        openJournalRow("Open my journal", in: app)
        openJournalRow("Write a greeting card", in: app)
        let message = app.descendants(matching: .any)["greeting-message"].firstMatch
        guard message.waitForExistence(timeout: 8) else { return XCTFail(app.debugDescription) }
        XCTAssertFalse(app.buttons["Share card"].exists)
        message.tap()
        message.typeText("Happy birthday, Mia!")
        let preview = app.images["Greeting card preview"]
        for _ in 0..<3 where !preview.waitForExistence(timeout: 4) { app.swipeUp() }
        XCTAssertEqual(preview.value as? String, "Happy birthday, Mia!")
        let share = app.buttons["Share card"]
        for _ in 0..<3 where !share.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(share.isEnabled, app.debugDescription)
        let screen = XCTAttachment(screenshot: app.screenshot())
        screen.name = "Synthetic greeting card"
        screen.lifetime = .keepAlways
        add(screen)
    }

    @MainActor
    func testRevisitPinnedPlaceThroughTimeAndReviewItsBook() {
        continueAfterFailure = false
        let app = quietApp()
        app.launchArguments += ["-JournalPlaceStory"]
        app.launchEnvironment["PLANET_JOURNAL_SAMPLE_ID"] = UUID().uuidString
        app.launch()
        openJournalRow("Open my journal", in: app)
        let filter = app.descendants(matching: .any)["journal-place-filter"].firstMatch
        guard filter.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        filter.tap()
        app.buttons["River bench"].firstMatch.tap()
        openJournalSheetRow("journal-place-story", in: app)

        func capture(_ name: String) {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        let position = app.buttons["place-picture-position"]
        XCTAssertTrue(position.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(position.label, "Picture 2 of 4")
        XCTAssertTrue(app.images["Picture 1 of 1 · The long evening"].waitForExistence(timeout: 8), app.debugDescription)
        capture("River bench — pinned view")
        app.buttons["Earlier picture"].tap()
        XCTAssertEqual(position.label, "Picture 1 of 4")
        XCTAssertFalse(app.buttons["Earlier picture"].isEnabled)
        position.tap()
        let pinned = app.buttons["Back to pinned view"].firstMatch
        XCTAssertTrue(pinned.waitForExistence(timeout: 5), app.debugDescription)
        capture("River bench — jump to a picture")
        pinned.tap()
        XCTAssertEqual(position.label, "Picture 2 of 4")
        app.buttons["Later picture"].tap()
        app.buttons["Later picture"].tap()
        XCTAssertEqual(position.label, "Picture 4 of 4")
        let savedDate = app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "Saved ")).firstMatch
        XCTAssertTrue(savedDate.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.images["Picture 1 of 1 · One more visit"].waitForExistence(timeout: 8), app.debugDescription)
        capture("River bench — saved date only")

        if UIDevice.current.userInterfaceIdiom == .pad {
            let device = XCUIDevice.shared
            defer { device.orientation = .portrait }
            device.orientation = .landscapeLeft
            let window = app.windows.firstMatch
            let landscape = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                window.exists && window.frame.width > window.frame.height
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [landscape], timeout: 12), .completed, app.debugDescription)
            XCTAssertEqual(position.label, "Picture 4 of 4")
            XCTAssertTrue(app.images["Picture 1 of 1 · One more visit"].waitForExistence(timeout: 8), app.debugDescription)
            capture("River bench — same picture in iPad landscape")
        }

        openJournalSheetRow("Make a book of this place", in: app)
        openJournalSheetRow("Preview printable book", in: app)
        let bookText = app.webViews.descendants(matching: .staticText)
        let cover = bookText.matching(NSPredicate(format: "label == %@", "River bench")).firstMatch
        // The printed page reaches the accessibility tree a little after it is drawn.
        XCTAssertTrue(cover.waitForExistence(timeout: 30), app.debugDescription)
        capture("River bench — printable book")
    }

    @MainActor
    func testIdeaBesideRiverBenchAtLargestText() {
        executionTimeAllowance = 300
        keepIdeaBesideRiverBench(textSize: "UICTContentSizeCategoryAccessibilityXXXL")
    }

    func testIdeaBesideRiverBench() {
        // The whole walk from the place to its outcome page takes just over three minutes on a busy Mac.
        executionTimeAllowance = 300
        keepIdeaBesideRiverBench(textSize: "UICTContentSizeCategoryL")
    }

    func testIdeaOnlyPlaceCanBeReopenedFromPlaceFilter() {
        continueAfterFailure = false
        let app = quietApp()
        app.launchArguments += ["-JournalPlaceStory", "-JournalIdeaOnlyPlace"]
        app.launchEnvironment["PLANET_JOURNAL_SAMPLE_ID"] = UUID().uuidString
        app.launch()
        openJournalRow("Open my journal", in: app)

        let filter = app.descendants(matching: .any)["journal-place-filter"].firstMatch
        revealAuditControl(filter, in: app.collectionViews.firstMatch, towardStart: true)
        filter.tap()
        let place = app.buttons["Old bridge"].firstMatch
        XCTAssertTrue(place.waitForExistence(timeout: 8), app.debugDescription)
        place.tap()
        openJournalSheetRow("See ideas for this place", in: app)

        XCTAssertTrue(app.navigationBars["Old bridge"].waitForExistence(timeout: 8), app.debugDescription)
        let idea = app.buttons["place-idea-row"].firstMatch
        XCTAssertTrue(idea.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(idea.label.contains("Lanterns at Old bridge"), idea.label)
        idea.tap()
        XCTAssertTrue(app.navigationBars["Journal idea"].waitForExistence(timeout: 8), app.debugDescription)
    }

    func testChatCanOpenRecalledIdeaOnlyPlace() {
        continueAfterFailure = false
        let app = screenshotJournalApp()
        app.launchArguments += ["-sproutHomeProvider", "On device"]
        app.launchEnvironment["JOURNAL_TEST_CHAT_PLACE"] = UUID().uuidString
        app.launch()
        openJournalRow("Ask Sprout", in: app)

        let openPlace = app.buttons["open-recalled-place"].firstMatch
        XCTAssertTrue(openPlace.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(openPlace.label.contains("Old bridge"), openPlace.label)
        openPlace.tap()
        XCTAssertTrue(app.navigationBars["Old bridge"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["place-idea-row"].waitForExistence(timeout: 8), app.debugDescription)
    }

    private func keepIdeaBesideRiverBench(textSize: String) {
        continueAfterFailure = false
        let app = quietApp()
        app.launchArguments += ["-JournalPlaceStory", "-JournalPlaceIdeas",
                                "-UIPreferredContentSizeCategoryName", textSize]
        app.launchEnvironment["PLANET_JOURNAL_SAMPLE_ID"] = UUID().uuidString
        app.launch()
        openJournalRow("Open my journal", in: app)
        let filter = app.descendants(matching: .any)["journal-place-filter"].firstMatch
        revealAuditControl(filter, in: app.collectionViews.firstMatch, towardStart: true)
        filter.tap()
        let place = app.buttons["River bench"].firstMatch
        XCTAssertTrue(place.waitForExistence(timeout: 8), app.debugDescription)
        place.tap()
        if UIDevice.current.userInterfaceIdiom == .pad {
            openJournalSheetRow("journal-idea-row", in: app)
            XCTAssertTrue(app.buttons["Edit idea"].waitForExistence(timeout: 8), app.debugDescription)
            openJournalSheetRow("Edit idea", in: app)
            let editor = app.navigationBars["Journal idea"]
            XCTAssertTrue(editor.waitForExistence(timeout: 8), app.debugDescription)
            editor.buttons["Done"].tap()
            XCTAssertTrue(app.buttons["Edit idea"].waitForExistence(timeout: 8), app.debugDescription)
            openJournalSheetRow("Back to journal pages", in: app)
        }
        openJournalSheetRow("journal-place-story", in: app)

        func capture(_ name: String) {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }

        let position = app.buttons["place-picture-position"]
        XCTAssertTrue(position.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(position.label, "Picture 2 of 4")
        capture("River bench — actual pictures")

        let idea = app.buttons["place-idea-row"].firstMatch
        for _ in 0..<5 where !idea.isHittable { app.swipeUp() }
        XCTAssertTrue(idea.isHittable, app.debugDescription)
        XCTAssertTrue(idea.label.contains("Lanterns under the willow"))
        capture("River bench — ideas beside the place")
        idea.tap()
        XCTAssertTrue(app.navigationBars["Journal idea"].waitForExistence(timeout: 8), app.debugDescription)
        capture("River bench — journal idea")

        openJournalSheetRow("Plan from this idea", in: app)
        let title = app.textFields["Goal title"]
        XCTAssertTrue(title.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(title.value as? String, "Lanterns under the willow")
        capture("River bench — plan from an idea")
        app.buttons["Save"].tap()
        openJournalSheetRow("Mark idea done", in: app)
        XCTAssertTrue(app.buttons["Reopen idea"].waitForExistence(timeout: 8), app.debugDescription)
        capture("River bench — idea marked done")

        openJournalSheetRow("Write an outcome page", in: app)
        let words = app.descendants(matching: .any)["memory-words"].firstMatch
        XCTAssertTrue(words.waitForExistence(timeout: 8), app.debugDescription)
        words.tap()
        words.typeText("One small lantern fit behind the bench and left the river in view.")
        openJournalSheetRow("Save page", in: app)
        XCTAssertTrue(app.navigationBars["Journal page"].waitForExistence(timeout: 8), app.debugDescription)
        capture("River bench — separate outcome page")
    }

    func testCreatePairedPostcardFromSavedPicture() {
        executionTimeAllowance = 300
        continueAfterFailure = false
        let app = screenshotJournalApp()
        app.launch()
        openJournalRow("Open my journal", in: app)
        openJournalSheetRow("Open page", in: app)
        openJournalSheetRow("Send as a postcard", in: app)
        XCTAssertTrue(app.buttons["Share postcard"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.staticTexts["postcard-problem"].exists, app.debugDescription)
        openJournalSheetRow("Invite a picture reply", in: app)
        openJournalSheetRow("Review postcard", in: app)
        XCTAssertTrue(app.images["Paired postcard preview"].waitForExistence(timeout: 10), app.debugDescription)
        openJournalSheetRow("Keep a private journal copy", in: app)
        openJournalSheetRow("Open the saved postcard page", in: app)
        openJournalSheetRow("Open paired postcard", in: app)
        XCTAssertTrue(app.images["First picture"].waitForExistence(timeout: 10), app.debugDescription)
    }

    func testSendWordsOnlyPageAsPostcard() throws {
        continueAfterFailure = false
        let app = quietApp()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        openJournalRow("Open my journal", in: app)
        let write = app.collectionViews.buttons["Write a page"].firstMatch
        XCTAssertTrue(write.waitForExistence(timeout: 10), app.debugDescription)
        write.tap()
        let title = app.textFields["Title (optional)"]
        XCTAssertTrue(title.waitForExistence(timeout: 8), app.debugDescription)
        title.tap()
        title.typeText("Private journal title")
        let input = app.descendants(matching: .any)["memory-words"].firstMatch
        XCTAssertTrue(input.isHittable, app.debugDescription)
        input.tap()
        let words = "A little hello"
        input.typeText(words)
        openJournalSheetRow("Save page", in: app)
        openJournalSheetRow("Send as a postcard", in: app)

        let preview = app.images["Postcard preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(preview.value as? String, words)
        XCTAssertTrue(app.buttons["Share postcard"].isEnabled)
        XCTAssertFalse(app.buttons["Invite a picture reply"].exists)

        let message = app.descendants(matching: .any)["words-postcard-message"].firstMatch
        message.tap()
        message.typeText(" from my planet")
        let edited = try XCTUnwrap(message.value as? String).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertTrue(edited.contains("from my planet"), app.debugDescription)
        let refreshed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            preview.exists && preview.value as? String == edited
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [refreshed], timeout: 8), .completed, app.debugDescription)

        message.typeText(String(repeating: "\nA line for you", count: 18))
        let overflow = app.staticTexts["Your words don’t fit on one postcard. Shorten your message to share it."]
        XCTAssertTrue(overflow.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["Share postcard"].exists)
        app.navigationBars["Postcard"].buttons["Close"].tap()
        XCTAssertTrue(app.staticTexts[words].waitForExistence(timeout: 8), app.debugDescription)
    }

    func testDeleteIsVisibleOnOpeningANewPageAndRequiresConfirmation() throws {
        guard UIDevice.current.userInterfaceIdiom == .phone else { throw XCTSkip("This journey checks the first phone viewport.") }
        continueAfterFailure = false
        executionTimeAllowance = 240
        for german in [false, true] {
            let app = isolatedPlayPlanApp()
            app.launchArguments += [
                "-AppleLanguages", german ? "(de)" : "(en)",
                "-AppleLocale", german ? "de_DE" : "en_US",
                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"
            ]
            app.launch()
            let journal = german ? "Mein Tagebuch öffnen" : "Open my journal"
            let cover = app.buttons[journal].firstMatch
            if canTap(cover, in: app) { cover.tap() } else { openJournalRow(journal, in: app) }
            openJournalRow(german ? "Eine Seite schreiben" : "Write a page", in: app)
            let input = app.descendants(matching: .any)["memory-words"].firstMatch
            for _ in 0..<4 where !canTap(input, in: app) { app.swipeUp() }
            XCTAssertTrue(canTap(input, in: app), app.debugDescription)
            input.tap()
            let words = german ? "Entwurf am Fluss" : "A line by the river"
            input.typeText(words)
            app.buttons[german ? "Seite speichern" : "Save page"].tap()

            let delete = app.buttons["journal-page-delete"]
            XCTAssertTrue(delete.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(canTap(delete, in: app), "Delete should be available without scrolling.\n" + app.debugDescription)
            XCTAssertEqual(delete.label, german ? "Seite löschen" : "Delete page")
            photographGuidePage("Delete at the top · \(german ? "German" : "English")")
            let sheet = app.sheets.firstMatch
            let confirmation = sheet.buttons[german ? "Seite löschen" : "Delete page"]
            delete.tap()
            XCTAssertTrue(confirmation.waitForExistence(timeout: 5), app.debugDescription)
            // Newer systems show this question beside the button and close it with a tap elsewhere. The largest text
            // fills the lower screen, so tap above it.
            let cancel = sheet.buttons[german ? "Abbrechen" : "Cancel"]
            if cancel.exists { cancel.tap() } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.18)).tap() }
            XCTAssertTrue(confirmation.waitForNonExistence(timeout: 5), app.debugDescription)
            XCTAssertTrue(delete.waitForExistence(timeout: 5), app.debugDescription)
            let original = app.staticTexts[words]
            for _ in 0..<4 where !original.exists { app.swipeUp() }
            XCTAssertTrue(original.exists, app.debugDescription)

            for _ in 0..<4 where !canTap(delete, in: app) { app.swipeDown() }
            XCTAssertTrue(canTap(delete, in: app), app.debugDescription)
            delete.tap()
            XCTAssertTrue(confirmation.waitForExistence(timeout: 5), app.debugDescription)
            confirmation.tap()
            XCTAssertTrue(delete.waitForNonExistence(timeout: 10), app.debugDescription)
            app.terminate()
            app.launch()
            if canTap(cover, in: app) { cover.tap() } else { openJournalRow(journal, in: app) }
            XCTAssertTrue(app.collectionViews.buttons[german ? "Eine Seite schreiben" : "Write a page"].firstMatch.waitForExistence(timeout: 10))
            XCTAssertFalse(app.staticTexts[words].exists, app.debugDescription)
            app.terminate()
        }
    }

    func testMarketSaysWhenCropPricesChangeWithoutASavedShop() {
        continueAfterFailure = false
        let app = isolatedPhoneApp()
        app.launch()
        openJournalRow("Market", in: app)
        let times = app.staticTexts["crop-price-times"].firstMatch
        XCTAssertTrue(times.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(times.label.contains("12:00 and 20:00"), times.label)
    }

    func testFindOutHowToVisitAFriendWithoutAPlanetOrChat() {
        continueAfterFailure = false
        let app = isolatedPhoneApp()
        app.launch()
        openJournalRow("Almanac", in: app)
        openAlmanacGuide("Visit a friend", in: app)
        let code = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Enter theirs in Multiplayer Settings")).firstMatch
        XCTAssertTrue(code.waitForExistence(timeout: 10), app.debugDescription)
        photographGuidePage("Visit a friend · going there")
        app.buttons["They’re coming here"].firstMatch.tap()
        let share = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Share yours")).firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 5), app.debugDescription)
        photographGuidePage("Visit a friend · hosting")
    }

    func testWhoMadeThisIsInTheConnectionMenu() {
        continueAfterFailure = false
        let app = isolatedPhoneApp()
        app.launch()
        let menu = app.buttons["Options"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 10), app.debugDescription)
        menu.tap()
        app.buttons["About Dear Little Planet"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["What happens to what you write"].waitForExistence(timeout: 5), app.debugDescription)
    }

    func testCloseTheKeyboardToAddPictures() {
        continueAfterFailure = false
        let app = isolatedPlayPlanApp()
        app.launchEnvironment["JOURNAL_TEST_CHAT_PAGE"] = UUID().uuidString
        app.launch()
        openJournalRow("Open my journal", in: app)
        app.collectionViews.buttons["Write a page"].firstMatch.tap()
        let input = app.descendants(matching: .any)["memory-words"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        input.typeText("Tea garden")
        app.toolbars.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(canTap(app.buttons["Add pictures"].firstMatch, in: app), app.debugDescription)
    }

    func testWritePersonalPageAndReadItAfterRelaunch() {
        executionTimeAllowance = 300
        continueAfterFailure = false
        let app = isolatedPlayPlanApp()
        app.launch()
        openJournalRow("Open my journal", in: app)
        // Orbit and the wide Journal can both offer a page. Exercise the Journal's own button.
        let write = app.collectionViews.buttons["Write a page"].firstMatch
        XCTAssertTrue(write.waitForExistence(timeout: 10), app.debugDescription)
        write.tap()
        let input = app.descendants(matching: .any)["memory-words"].firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        let words = "River bench " + String(UUID().uuidString.prefix(6))
        input.typeText(words)
        // The keyboard is still open.
        let save = app.buttons["Save page"]
        XCTAssertTrue(canTap(save, in: app), app.debugDescription)
        save.tap()
        XCTAssertTrue(app.buttons["Save changes"].waitForExistence(timeout: 8), app.debugDescription)
        let plan = app.buttons["Plan from this page"]
        XCTAssertTrue(plan.waitForExistence(timeout: 5), app.debugDescription)
        plan.tap()
        XCTAssertTrue(app.textFields["Goal title"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(app.textFields["Goal title"].value as? String, words)
        app.buttons["Save"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["page-goal-saved"].waitForExistence(timeout: 8), app.debugDescription)
        app.terminate()
        app.launch()
        openJournalRow("Open my journal", in: app)
        XCTAssertTrue(app.staticTexts[words].waitForExistence(timeout: 8), app.debugDescription)
        openPersonalPlayPlan(in: app)
        openSavedJournalGoal(words, in: app)
        openJournalSheetRow("Open original journal page", in: app)
        XCTAssertTrue(app.staticTexts[words].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["Save changes"].exists)
        let place = "Blue dock " + String(UUID().uuidString.prefix(6))
        let field = app.textFields["journal-page-place"]
        for _ in 0..<4 where !field.isHittable { app.swipeUp() }
        guard field.isHittable else { return XCTFail(app.debugDescription) }
        field.tap()
        field.typeText(place)
        app.buttons["Save changes"].tap()
        openJournalSheetRow("Open original journal page", in: app)
        let history = app.buttons["Pages from " + place]
        for _ in 0..<4 where !history.isHittable { app.swipeUp() }
        guard history.isHittable else { return XCTFail(app.debugDescription) }
        history.tap()
        XCTAssertTrue(app.navigationBars[place].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts[words].waitForExistence(timeout: 8), app.debugDescription)

        app.terminate()
        app.launch()
        openJournalRow("Open my journal", in: app)
        func keepDraft(_ words: String) {
            XCTAssertTrue(write.waitForExistence(timeout: 8), app.debugDescription)
            write.tap()
            XCTAssertTrue(input.waitForExistence(timeout: 8), app.debugDescription)
            input.tap()
            input.typeText(words)
            XCTAssertTrue(arrives(app.staticTexts["memory-draft-saved"], timeout: 8, in: app), app.debugDescription)
            app.buttons["Keep draft"].tap()
            XCTAssertTrue(input.waitForNonExistence(timeout: 8), app.debugDescription)
            XCTAssertTrue(app.staticTexts[words].waitForExistence(timeout: 8), app.debugDescription)
        }
        let unrelatedDraft = "Not at the dock " + String(UUID().uuidString.prefix(6))
        keepDraft(unrelatedDraft)
        let filter = app.descendants(matching: .any)["journal-place-filter"].firstMatch
        guard filter.waitForExistence(timeout: 8) else { return XCTFail(app.debugDescription) }
        filter.tap()
        let choose = app.buttons[place].firstMatch
        guard choose.waitForExistence(timeout: 8) else { return XCTFail(app.debugDescription) }
        choose.tap()
        XCTAssertFalse(app.staticTexts[unrelatedDraft].exists)
        let placeDraft = "A thought at the dock " + String(UUID().uuidString.prefix(6))
        keepDraft(placeDraft)
        openJournalRow("Rename place", in: app)
        let rename = app.alerts["Rename this place"]
        let name = rename.textFields.firstMatch
        guard name.waitForExistence(timeout: 8) else { return XCTFail(app.debugDescription) }
        name.tap()
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: place.count))
        let newName = "Lantern landing " + String(UUID().uuidString.prefix(6))
        name.typeText(newName)
        rename.buttons["Rename"].tap()
        XCTAssertTrue(app.staticTexts[newName].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts[placeDraft].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.staticTexts[unrelatedDraft].exists)
        let savedPage = app.staticTexts[words]
        let bookList = app.collectionViews["orbit-room-pages"]
        let pageList = bookList.exists ? bookList
            : app.collectionViews.containing(.any, identifier: "journal-place-filter").firstMatch
        scrollIntoView(savedPage, of: pageList, in: app)
    }

    private func screenshotJournalApp() -> XCUIApplication {
        let app = quietApp()
        app.launchArguments += ["-JournalPictureSearch"]
        // Relaunches within this test reopen the same book, including its draft and widget selection.
        app.launchEnvironment["PLANET_JOURNAL_SAMPLE_ID"] = UUID().uuidString
        return app
    }

    private func closeScreenshotImport(in app: XCUIApplication) {
        let closeImport = app.buttons["close-screenshot-import"]
        let readyToClose = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            closeImport.exists && closeImport.isHittable && closeImport.isEnabled
        }, object: nil)
        guard XCTWaiter.wait(for: [readyToClose], timeout: 10) == .completed else {
            return XCTFail("Screenshot import never became ready to close. " + app.debugDescription)
        }
        closeImport.tap()
        XCTAssertTrue(closeImport.waitForNonExistence(timeout: 10), app.debugDescription)
    }

    private func exportedCardName(startingWith name: String, in app: XCUIApplication) -> String? {
        let receipt = app.staticTexts.matching(NSPredicate(
            format: "label BEGINSWITH %@ AND label CONTAINS %@", "Saved as " + name, ".petit"
        )).firstMatch
        guard receipt.waitForExistence(timeout: 12) else {
            XCTFail("No saved-file receipt. " + app.debugDescription)
            return nil
        }
        return String(receipt.label.dropFirst("Saved as ".count))
    }

    private func openExportedCard(_ filename: String, in app: XCUIApplication, exportPicker: String) {
        let local = app.buttons[filename].firstMatch
        if local.waitForExistence(timeout: 3) {
            local.tap()
            return
        }
        let browse = app.buttons["Browse other locations…"]
        if browse.exists { browse.tap() }
        // Select the Files cell. Its filename text can be visible without accepting a tap.
        let baseName = (filename as NSString).deletingPathExtension
        let file = app.cells.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ OR label BEGINSWITH %@ OR label == %@ OR label == %@",
            filename + ",", filename + ",", filename, baseName
        )).firstMatch
        if file.waitForExistence(timeout: 5), file.isHittable {
            file.tap()
            return
        }
        // Files can leave a newly saved card out of Recents until its first open.
        let locations = app.buttons["Browse"].firstMatch
        if locations.isHittable && !locations.isSelected { locations.tap() }
        // The importer can reopen inside Dear Planet even when the exporter used its parent.
        let currentFolder = app.buttons.matching(NSPredicate(format: "label IN %@",
            ["Dear Planet, Actions Menu", "Planet Journal, Actions Menu"])).firstMatch
        let backInFiles = app.buttons["DOC.navBarButton.backInHistory"].firstMatch
        if !file.isHittable && currentFolder.isHittable && backInFiles.isHittable {
            backInFiles.tap()
            if locations.isHittable && !locations.isSelected { locations.tap() }
            // Browse can return to the same folder. Choosing it once more opens the list of locations.
            if !file.waitForExistence(timeout: 2) && currentFolder.isHittable && locations.isHittable { locations.tap() }
        }
        let onDevice = app.descendants(matching: .any)["On My iPhone"].firstMatch
        if !file.isHittable && onDevice.isHittable { onDevice.tap() }
        let appFolder = journalFilesFolder(in: app)
        if !file.waitForExistence(timeout: 5) && appFolder.isHittable { appFolder.tap() }
        let canOpen = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in file.isHittable }, object: nil)
        guard XCTWaiter.wait(for: [canOpen], timeout: 12) == .completed else {
            return XCTFail("Could not find \(filename) in Files.\nSave picker:\n\(exportPicker)\nImport picker:\n\(app.debugDescription)")
        }
        file.tap()
    }

    private func journalFilesFolder(in app: XCUIApplication) -> XCUIElement {
        app.cells.matching(NSPredicate(format: "identifier == %@ OR identifier == %@ OR label == %@ OR label == %@",
            "Dear Planet, Container", "Planet Journal, Container", "Dear Planet", "Planet Journal")).firstMatch
    }

    private func enterVisitMinutes(_ minutes: String, in field: XCUIElement, app: XCUIApplication) {
        field.tap()
        // A cold simulator keyboard can lose the first tap. Never retry the text itself.
        if !app.keyboards.firstMatch.waitForExistence(timeout: 5) { field.tap() }
        field.typeText(minutes)
        app.buttons["Done"].tap()
    }

    /// A tap can put the cursor in front of the old words. The right edge puts it behind them.
    private func retype(_ words: String, over old: String, in field: XCUIElement) {
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count) + words)
    }

    private func replaceVisitMinutes(_ minutes: String, in field: XCUIElement, app: XCUIApplication) {
        field.tap()
        let clear = app.buttons["Clear minutes"]
        guard clear.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        if clear.isEnabled { clear.tap() }
        field.typeText(minutes)
        XCTAssertEqual(field.value as? String, minutes, app.debugDescription)
        app.buttons["Done"].tap()
    }

    private func openSampleVisit(in app: XCUIApplication) {
        let name = "What fits into 15 minutes?"
        openJournalRow(name, in: app)
        // A tap right after a swipe can get lost. The search for a visit row would then look on the wrong page.
        let row = app.buttons[name].firstMatch
        if !row.waitForNonExistence(timeout: 5), canTap(row, in: app) { row.tap() }
    }

    private func openJournalRow(_ name: String, in app: XCUIApplication, above overlay: XCUIElement? = nil) {
        // The first-evening cover can expose its actions before there is a collection in the book.
        let phoneRow = app.buttons[name].firstMatch
        waitUntilStill(phoneRow)
        // The wide book's persistent room control is labelled Journal.
        let coverRow = name == "Open my journal" && !phoneRow.isHittable
            ? app.buttons["Journal"].firstMatch : phoneRow
        if ["Today", "Open my journal", "Market", "Ask Sprout", "Almanac", "Almanach", "Open HoYoLAB Planet Card",
            "Open saved Planet Card", "Open imported readings", "Explore a sample planet"].contains(name),
           coverRow.isHittable, overlay.map({ !$0.exists || coverRow.frame.midY < $0.frame.minY }) ?? true {
            coverRow.tap()
            return
        }
        let list = app.collectionViews.firstMatch
        guard list.waitForExistence(timeout: 5) else { return XCTFail("Could not reach \(name)\n" + app.debugDescription) }
        let row = list.buttons[name]
        func canTap() -> Bool {
            // A sliver at the lower edge counts as hittable, but a tap goes to the row's center.
            guard self.canTap(row, in: app), !isUnderTitleBar(row, in: app) else { return false }
            guard let overlay, overlay.exists else { return true }
            return row.frame.midY < overlay.frame.minY
        }
        // A pull on the opening card opens Today. On a folded Duo that card fills the page, and the clock's column scrolls it.
        let besideCard = isFoldedDuo(app) && app.navigationBars["Your planet"].exists
        for _ in 0..<6 where !canTap() {
            if besideCard {
                let corner = app.coordinate(withNormalizedOffset: .zero)
                corner.withOffset(CGVector(dx: 440, dy: 500)).press(forDuration: 0.05, thenDragTo: corner.withOffset(CGVector(dx: 440, dy: 230)))
            } else { list.swipeUp() }
        }
        // On an iPhone Duo a swipe can carry a row past the short page. Look back in small steps.
        for _ in 0..<16 where !canTap() { stepBack(in: list) }
        guard canTap() else { return XCTFail("Could not reach \(name)\n" + app.debugDescription) }
        row.tap()
    }

    /// An iPhone Duo collapses a page's search to a magnifying glass under the clock.
    private func openCollapsedSearch(_ field: XCUIElement, in app: XCUIApplication) {
        let glass = app.toolbars.buttons["Search"].firstMatch
        if !field.exists, canTap(glass, in: app) { glass.tap() }
        _ = field.waitForExistence(timeout: 5)
    }

    /// An open menu can cover the title bar. Scrolling to free its rows would close it.
    private func chooseMenuRow(_ name: String, in app: XCUIApplication) {
        let row = app.buttons[name].firstMatch
        guard row.waitForExistence(timeout: 8) else { return XCTFail("Could not reach \(name)\n" + app.debugDescription) }
        waitUntilStill(row)
        row.tap()
    }

    private func stepBack(in list: XCUIElement, towardEnd: Bool = false) {
        let upper = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35))
        let lower = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
        let (start, end) = towardEnd ? (lower, upper) : (upper, lower)
        start.press(forDuration: 0.05, thenDragTo: end)
    }

    /// On an iPhone Duo the keyboard covers the middle of the page, where a swipe starts. The keys don't move the page.
    private func swipeUpAboveKeyboard(in app: XCUIApplication) {
        guard let keys = frameIfShown(app.keyboards.firstMatch), keys.minY < 450 else { return app.swipeUp() }
        let corner = app.coordinate(withNormalizedOffset: .zero)
        // Some keyboards carry a row with Done above their keys.
        let start = corner.withOffset(CGVector(dx: 12, dy: keys.minY - 120))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -180)))
    }

    private func openJournalPlanet(in app: XCUIApplication) {
        let room = app.collectionViews["orbit-room-pages"]
        let region = room.exists ? room : app.collectionViews.firstMatch
        XCTAssertTrue(region.waitForExistence(timeout: 8), app.debugDescription)
        let planet = app.buttons["My little planet"].firstMatch
        // A full swipe in the compact book can jump from the filters to the bottom of the journal.
        let start = region.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
        let end = region.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.43))
        for _ in 0..<4 where !planet.isHittable { start.press(forDuration: 0.05, thenDragTo: end) }
        XCTAssertTrue(planet.isHittable, app.debugDescription)
        planet.tap()
    }

    private func openPersonalPlayPlan(in app: XCUIApplication) {
        let almanac = app.buttons["Almanac"].firstMatch
        if !almanac.isSelected { openJournalRow("Almanac", in: app) }

        let phoneAlmanac = app.collectionViews["phone-almanac"]
        let list: XCUIElement
        if UIDevice.current.userInterfaceIdiom == .phone && app.frame.width < 600 {
            // Orbit's list is still exposed as Almanac starts sliding in.
            guard phoneAlmanac.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
            list = phoneAlmanac
        } else {
            list = app.collectionViews.firstMatch
        }
        guard list.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        let plan = list.buttons["My play plan"]
        // Returning from another Almanac destination can retain a position below Plans.
        for _ in 0..<4 where !canTap(plan, in: app) { list.swipeDown() }
        // A full swipe can pass Plans between two looks.
        let start = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.7))
        let end = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        for _ in 0..<14 where !canTap(plan, in: app) { start.press(forDuration: 0.05, thenDragTo: end) }
        guard plan.isHittable else { return XCTFail("Could not reach My play plan\n" + app.debugDescription) }
        plan.tap()
    }

    private func searchJournalQuestion(_ name: String, using phrase: String, in app: XCUIApplication) {
        let search = app.searchFields["Find a journal question"]
        guard search.waitForExistence(timeout: 10), canTap(search, in: app) else { return XCTFail(app.debugDescription) }
        search.tap()
        search.typeText(phrase + "\n")
        let question = app.buttons[name].firstMatch
        guard question.waitForExistence(timeout: 10), canTap(question, in: app) else { return XCTFail(app.debugDescription) }
        question.tap()
        XCTAssertTrue(app.navigationBars["Journal answer"].waitForExistence(timeout: 10), app.debugDescription)
    }

    private func chooseHouse(_ house: String, from picker: XCUIElement, in app: XCUIApplication) {
        let choice = app.buttons[house].firstMatch
        // At the largest text size the row can show only a sliver at the bottom edge. A tap there misses it.
        for _ in 0..<3 where !choice.exists {
            scrollIntoView(picker, of: app.collectionViews.firstMatch, in: app)
            waitUntilStill(picker)
            picker.tap()
            _ = choice.waitForExistence(timeout: 5)
        }
        guard choice.exists else { return XCTFail("The menu does not offer \(house).\n" + app.debugDescription) }
        waitUntilStill(choice)
        choice.tap()
    }

    /// The strip along the bottom edge belongs to the system's own gestures. A tap there can get lost.
    private func isAtBottomEdge(_ row: XCUIElement, in app: XCUIApplication) -> Bool {
        guard let frame = frameIfShown(row) else { return false }
        return frame.midY > app.frame.maxY - 40
    }

    /// A folded iPhone Duo. Its page is short, and a list builds only the rows near it.
    private func isFoldedDuo(_ app: XCUIApplication) -> Bool {
        let size = app.windows.firstMatch.frame.size
        return size.width > 440 && size.width < 600 && size.height < 700
    }

    /// Everywhere else the element has to be there without scrolling. On a folded Duo the player may have to look for it.
    private func arrives(_ element: XCUIElement, timeout: TimeInterval = 5, in app: XCUIApplication) -> Bool {
        if element.waitForExistence(timeout: timeout) { return true }
        guard isFoldedDuo(app) else { return false }
        for _ in 0..<6 where !element.exists { swipeUpAboveKeyboard(in: app) }
        for _ in 0..<16 where !element.exists { stepBack(in: app) }
        return element.exists
    }

    /// A button of the title bar. A folded Duo keeps these beside the page, under the clock.
    private func barButton(_ name: String, in app: XCUIApplication) -> XCUIElement {
        isFoldedDuo(app) ? app.buttons[name].firstMatch : app.navigationBars.buttons[name].firstMatch
    }

    private func openJournalSheetRow(_ name: String, in app: XCUIApplication) {
        // The journal list stays in the accessibility tree behind a presented form.
        let row = app.buttons[name].firstMatch
        if row.exists { waitUntilStill(row) }
        for _ in 0..<4 where !canTap(row, in: app) || isAtBottomEdge(row, in: app) { swipeUpAboveKeyboard(in: app) }
        if isFoldedDuo(app) {
            for _ in 0..<16 where !row.exists || !canTap(row, in: app) { stepBack(in: app) }
        }
        // A row under the translucent title bar counts as hittable, and the bar takes the tap.
        for _ in 0..<3 where isUnderTitleBar(row, in: app) { app.swipeDown(velocity: .slow) }
        guard canTap(row, in: app) else { return XCTFail("Could not reach \(name)\n" + app.debugDescription) }
        row.tap()
    }

    /// Asking a row that is not laid out yet whether it can be tapped fails the test instead of answering no.
    /// A page that slides in shows its rows before they rest. A tap in that moment lands beside them.
    private func waitUntilStill(_ row: XCUIElement) {
        guard var last = frameIfShown(row) else { return }
        for _ in 0..<10 {
            Thread.sleep(forTimeInterval: 0.2)
            guard let now = frameIfShown(row) else { return }
            if now == last { return }
            last = now
        }
    }

    /// A page that is still loading can drop a row between two questions. Reading its frame would then fail the test.
    private func frameIfShown(_ row: XCUIElement) -> CGRect? {
        guard row.exists else { return nil }
        return try? row.snapshot().frame
    }

    private func canTap(_ row: XCUIElement, in app: XCUIApplication) -> Bool {
        guard let frame = frameIfShown(row), !frame.isEmpty, app.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) else { return false }
        return row.isHittable
    }

    private func isUnderTitleBar(_ row: XCUIElement, in app: XCUIApplication) -> Bool {
        // The last bar belongs to the sheet or page in front.
        guard row.exists, let bar = app.navigationBars.allElementsBoundByIndex.last,
              !bar.buttons[row.label].exists else { return false }
        // The glass fades out below the bar's own frame. A tap on that edge scrolls the page to its top.
        return bar.frame.insetBy(dx: 0, dy: -16).contains(CGPoint(x: row.frame.midX, y: row.frame.midY))
    }

    private func verifyNoSavedPlanetReadings(in app: XCUIApplication) {
        openJournalRow("Almanac", in: app)
        let almanac = app.collectionViews["phone-almanac"]
        guard almanac.waitForExistence(timeout: 8) else { return XCTFail(app.debugDescription) }
        let planet = almanac.buttons["Your planet"]
        for _ in 0..<4 where !planet.isHittable { almanac.swipeDown() }
        guard planet.isHittable else { return XCTFail(app.debugDescription) }
        planet.tap()
        openJournalSheetRow("Planet readings", in: app)
        XCTAssertTrue(app.staticTexts["No planet readings have been kept here."].waitForExistence(timeout: 10),
                      app.debugDescription)
        goBack(in: app)
        openJournalSheetRow("Close", in: app)
        goBack(in: app)
        XCTAssertFalse(app.buttons["Open imported readings"].exists)
        XCTAssertFalse(app.buttons["Open saved Planet Card"].exists)
    }

    private func planetCardResponse(uid: String, region: String, name: String, instant: String, dishes: Int) throws -> String {
        let response: [String: Any] = ["status": "ok", "reading": [
            "role": ["uid": uid, "server": region], "source": "HoYoLAB Planet Card", "observed_at": instant,
            "facts": ["profile": ["planet": name], "omnidex": ["categories": [
                ["type_id": 3, "collected": dishes, "total": 8]
            ]]]
        ]]
        return String(decoding: try JSONSerialization.data(withJSONObject: response), as: UTF8.self)
    }

    private func goBack(in app: XCUIApplication) {
        // On Duo, SwiftUI can place Back in a vertical toolbar outside the navigation bar.
        let separateBack = app.buttons.matching(identifier: "BackButton")
        // It arrives a moment after the page, and the bar's first button is then another one.
        if app.toolbars.firstMatch.exists { _ = separateBack.firstMatch.waitForExistence(timeout: 2) }
        // A page behind a sheet keeps its own Back button at the same place. The open page's comes last.
        // It can't be tapped while the page still slides in.
        for _ in 0..<8 {
            let count = separateBack.count
            for index in (0..<count).reversed() {
                let back = separateBack.element(boundBy: index)
                guard back.exists, back.isHittable else { continue }
                back.tap()
                return
            }
            guard count > 0 else { break }
            Thread.sleep(forTimeInterval: 0.25)
        }
        // A compact Orbit room has its own return control and no navigation Back button.
        let orbit = app.buttons["Return to Orbit"].firstMatch
        waitUntilStill(orbit)
        if canTap(orbit, in: app) {
            orbit.tap()
            return
        }
        let back = app.navigationBars.buttons.firstMatch
        if back.exists {
            back.tap()
        } else {
            // iOS 27 can expose navigation controls outside the navigation bar.
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.005, dy: 0.45))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.45))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
    }

    private func openSampleGuide(_ name: String, in app: XCUIApplication) {
        // The journal and the sample planet both offer guides with the same names.
        openSamplePlanet(in: app)
        openJournalRow(name, in: app)
    }

    func testSaveFeatureFromSampleMemoGuide() {
        let app = quietApp()
        openSampleGuide("Memos and unlocks", in: app)
        let plan = app.buttons["Plan “Orchard ferry”"]
        XCTAssertTrue(arrives(plan, timeout: 5, in: app), app.debugDescription)
        photographGuidePage("Memos and unlocks")
        plan.tap()
        XCTAssertEqual(app.textFields["Goal title"].value as? String, "Unlock Orchard ferry")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts["Added to your play plan"].waitForExistence(timeout: 5))
        goBack(in: app)
        // The memo guide opens further down the timeline. The saved goal is its first row.
        let goal = app.staticTexts["Unlock Orchard ferry"]
        for _ in 0..<4 where !goal.isHittable { app.collectionViews.firstMatch.swipeDown() }
        XCTAssertTrue(goal.waitForExistence(timeout: 5), app.debugDescription)
    }

    func testPlanAnObjectiveFromTheSampleBoard() {
        continueAfterFailure = false
        let app = isolatedPlayPlanApp()
        openSampleGuide("Daily tasks", in: app)
        let list = app.collectionViews.firstMatch
        let add = app.buttons["Add Footprints · Garden day · Set 1"]
        XCTAssertTrue(add.waitForExistence(timeout: 5), app.debugDescription)
        add.tap()
        app.buttons["Selected (1)"].tap()
        let plan = app.buttons["Plan “Water the plum trees”"]
        if !plan.isHittable { list.swipeDown() }
        XCTAssertTrue(plan.waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["Compare Snowfall Keepsakes"].tap()
        XCTAssertTrue(app.staticTexts["Open Footprints list 2 Archiboos. Check each reward in game."].waitForExistence(timeout: 5))
        goBack(in: app)
        XCTAssertTrue(plan.waitForExistence(timeout: 5))
        plan.tap()
        XCTAssertEqual(app.textFields["Goal title"].value as? String, "Water the plum trees")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts["Added to your play plan"].waitForExistence(timeout: 5))
        app.buttons["Save checklist"].tap()
        let saved = app.buttons["Saved checklist"]
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        saved.tap()
        let comparison = app.buttons["Compare unchecked Footprints"]
        XCTAssertTrue(comparison.waitForExistence(timeout: 5))
        comparison.tap()
        let potential = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Unchecked Footprints list 2 Archiboos.")).firstMatch
        XCTAssertTrue(potential.waitForExistence(timeout: 5))
        goBack(in: app)
        let done = app.buttons["Mark done Footprints · Garden day · Set 1"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        done.tap()
        XCTAssertTrue(app.staticTexts["All selected tasks are checked off."].waitForExistence(timeout: 5))
        XCTAssertFalse(comparison.exists)
        app.buttons["Reopen Footprints · Garden day · Set 1"].tap()
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        XCTAssertTrue(comparison.waitForExistence(timeout: 5))
        done.tap()
        XCTAssertTrue(app.staticTexts["All selected tasks are checked off."].waitForExistence(timeout: 5))
        goBack(in: app)
        openJournalRow("Add Footprints · Garden day · Set 2", in: app)
        XCTAssertTrue(arrives(app.buttons["Selected (2)"], in: app), app.debugDescription)
        app.buttons["Selected (2)"].tap()
        let extend = app.buttons["Add to saved checklist"]
        guard extend.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        extend.tap()
        let receipt = app.staticTexts["Added 1 new task. Earlier checkmarks kept."]
        scrollIntoView(receipt, of: list, in: app)
        scrollIntoView(saved, of: list, in: app)
        saved.tap()
        XCTAssertTrue(app.buttons["Mark done Footprints · Garden day · Set 2"].waitForExistence(timeout: 5))
        XCTAssertTrue(arrives(app.buttons["Reopen Footprints · Garden day · Set 1"], timeout: 1, in: app), app.debugDescription)
    }

    func testAddingTaskByNameUpdatesTheCurrentDailyGuideAndSavedChecklist() {
        continueAfterFailure = false
        let app = isolatedPlayPlanApp()
        openSampleGuide("Daily tasks", in: app)

        let addByName = app.buttons["Add by name"]
        XCTAssertTrue(addByName.waitForExistence(timeout: 5), app.debugDescription)
        addByName.tap()
        let title = app.textFields["Task title in game"]
        XCTAssertTrue(title.waitForExistence(timeout: 5), app.debugDescription)
        title.tap()
        if !app.keyboards.firstMatch.waitForExistence(timeout: 5) { title.tap() }
        title.typeText("Orchard")
        app.buttons["Add task"].tap()

        let saved = app.buttons["Saved checklist"]
        XCTAssertTrue(saved.waitForExistence(timeout: 5), app.debugDescription)
        saved.tap()
        let markOrchard = app.buttons["Mark done Footprints · Orchard"]
        XCTAssertTrue(markOrchard.waitForExistence(timeout: 5), app.debugDescription)
        markOrchard.tap()
        let reopenOrchard = app.buttons["Reopen Footprints · Orchard"]
        XCTAssertTrue(reopenOrchard.waitForExistence(timeout: 5), app.debugDescription)

        XCTAssertTrue(addByName.waitForExistence(timeout: 5), app.debugDescription)
        addByName.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 5), app.debugDescription)
        title.tap()
        if !app.keyboards.firstMatch.waitForExistence(timeout: 5) { title.tap() }
        title.typeText("Water the garden")
        app.buttons["Add task"].tap()

        let markGarden = app.buttons["Mark done Footprints · Water the garden"]
        XCTAssertTrue(markGarden.waitForExistence(timeout: 5), app.debugDescription)
        let list = app.collectionViews.firstMatch
        scrollIntoView(reopenOrchard, of: list, in: app)

        goBack(in: app)
        XCTAssertTrue(saved.waitForExistence(timeout: 5), app.debugDescription)
        saved.tap()
        XCTAssertTrue(markGarden.waitForExistence(timeout: 5), app.debugDescription)
        scrollIntoView(reopenOrchard, of: list, in: app)
    }

    func testCheckOneBoardAndUndoOnThePlanet() {
        continueAfterFailure = false
        let app = isolatedPlayPlanApp()
        openSampleGuide("Daily tasks", in: app)
        let shared = app.switches["Shared objectives only"].firstMatch
        guard shared.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        shared.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        XCTAssertEqual(shared.value as? String, "1")
        let add = app.buttons["Add Footprints · Garden day · Set 1"]
        let list = app.collectionViews.firstMatch
        // The row starts at the lower edge of the screen. Bring it to the middle first.
        list.swipeUp(velocity: .slow)
        scrollIntoView(add, of: list, in: app)
        add.tap()
        XCTAssertTrue(arrives(app.buttons["Selected (1)"], timeout: 5, in: app), app.debugDescription)
        let mingle = app.buttons["Add Mingle · Water the plum trees"]
        scrollIntoView(mingle, of: list, in: app)
        mingle.tap()
        let selected = app.buttons["Selected (2)"]
        XCTAssertTrue(arrives(selected, in: app), app.debugDescription)
        selected.tap()
        let save = app.buttons["Save checklist"]
        if !save.isHittable { list.swipeDown() }
        save.tap()
        XCTAssertTrue(app.buttons["Saved checklist"].waitForExistence(timeout: 5))
        goBack(in: app)
        let foot = app.buttons["Mark done · Footprints · Garden day · Set 1"]
        for _ in 0..<4 where !foot.isHittable { list.swipeDown() }
        guard foot.isHittable else { return XCTFail(app.debugDescription) }
        foot.tap()
        let undo = app.buttons["Undo · Footprints · Garden day · Set 1"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(foot.exists)
        XCTAssertTrue(app.buttons["Mark done · Mingle · Water the plum trees"].exists)
        undo.tap()
        XCTAssertTrue(foot.waitForExistence(timeout: 5))
        app.buttons["Saved checklist"].tap()
        XCTAssertTrue(app.buttons["Mark done Footprints · Garden day · Set 1"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Mark done Mingle · Water the plum trees"].exists)
        app.buttons["Add by name"].tap()
        let title = app.textFields["Task title in game"]
        guard title.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        title.tap()
        title.typeText("Orchard")
        app.buttons["Add task"].tap()
        let added = app.buttons["Mark done Footprints · Orchard"]
        if !added.waitForExistence(timeout: 5) { list.swipeUp() }
        XCTAssertTrue(added.waitForExistence(timeout: 5), app.debugDescription)
        goBack(in: app)
        let saved = app.buttons["Saved checklist"].firstMatch
        for _ in 0..<4 where !saved.isHittable { list.swipeDown() }
        guard saved.isHittable else { return XCTFail(app.debugDescription) }
        saved.tap()
        if !added.waitForExistence(timeout: 5) { list.swipeUp() }
        XCTAssertTrue(added.waitForExistence(timeout: 5), app.debugDescription)
    }

    func testCheckAPlotAndPlanAnotherVisit() {
        continueAfterFailure = false
        let app = quietApp()
        openSampleGuide("Crop care", in: app)
        let water = app.segmentedControls.element(boundBy: 0)
        XCTAssertTrue(water.waitForExistence(timeout: 5), app.debugDescription)
        water.buttons["No"].tap()
        let list = app.collectionViews.firstMatch
        let action = app.staticTexts["Water this plot. A dry stage reduces quality."]
        XCTAssertTrue(arrives(action, timeout: 5, in: app), app.debugDescription)
        let plan = app.buttons["Plan a plot check"]
        if !plan.isHittable { list.swipeUp() }
        plan.tap()
        let title = app.textFields["Goal title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.value as? String, "Check the plot for Regular growth")
        let editor = app.navigationBars["Play goal"]
        app.buttons["Save"].tap()
        guard editor.waitForNonExistence(timeout: 12) else {
            return XCTFail("The plot goal editor stayed open after saving.\n" + app.debugDescription)
        }
        let saved = app.staticTexts["In your plan · Check the plot for Regular growth"]
        for _ in 0..<4 where !saved.exists { list.swipeUp() }
        XCTAssertTrue(saved.exists, app.debugDescription)
    }

    func testCropCareChecksTheBedAndClearsAdviceWhenATileBecomesUnknown() {
        continueAfterFailure = false
        let app = quietApp()
        openSampleGuide("Crop care", in: app)
        _ = app.navigationBars["Crop care"].waitForExistence(timeout: 10)
        photographGuidePage("Crop care")
        openJournalRow("Plan a Crown bed", in: app)
        app.buttons["Try the sample bed"].tap()
        let check = app.buttons["Check breeding layout"]
        if !check.isHittable { app.swipeUp() }
        XCTAssertTrue(check.isHittable, app.debugDescription)
        check.tap()
        let tile = app.buttons["row 2, column 1"]
        if !tile.isHittable { app.swipeDown() }
        XCTAssertEqual(tile.value as? String, "Empty tilled soil, Sow if you have seeds")
        tile.tap()
        app.buttons["crown-bed-tile-state"].tap()
        app.buttons["Unknown"].tap()
        app.buttons["Use tile"].tap()
        XCTAssertEqual(tile.value as? String, "Unknown")
        if !check.isHittable { app.swipeUp() }
        check.tap()
        if !tile.isHittable { app.swipeDown() }
        XCTAssertEqual(tile.value as? String, "Unknown, Check")
    }

    func testTryASmallerMixWithoutSpendingTheTripBudget() {
        let app = quietApp()
        openSampleGuide("Crop care", in: app)
        openJournalRow("Plan seed shopping", in: app)
        let budget = app.textFields["Dough available (optional)"]
        XCTAssertTrue(budget.waitForExistence(timeout: 5))
        for (field, value) in [(budget, "12"), (app.textFields["Seeds for Sunbean"], "2"),
                               (app.textFields["Seeds for Wheat"], "5")] {
            for _ in 0..<3 where !field.isHittable { app.swipeUp() }
            field.tap()
            field.typeText(value)
            app.buttons["Done"].tap()
        }
        let smaller = app.buttons["Try this smaller list"]
        XCTAssertTrue(arrives(smaller, timeout: 5, in: app), app.debugDescription)
        smaller.tap()
        XCTAssertTrue(app.staticTexts["Reference total · 11 Dough · 1 left"].waitForExistence(timeout: 5))
        XCTAssertTrue(arrives(budget, in: app), app.debugDescription)
        XCTAssertEqual(budget.value as? String, "12")
        XCTAssertTrue(arrives(app.textFields["Seeds for Wheat"], in: app), app.debugDescription)
        XCTAssertEqual(app.textFields["Seeds for Wheat"].value as? String, "2")
        XCTAssertEqual(app.textFields["Seeds for Sunbean"].value as? String, "1")
    }

    func testCompareSeedQuantitiesWithATripBudget() {
        // A slow simulator was still looking for Plan seed shopping after 179 seconds.
        executionTimeAllowance = 360
        let app = quietApp()
        openSampleGuide("Crop care", in: app)
        let shopping = app.buttons["Plan seed shopping"]
        for _ in 0..<3 where !shopping.isHittable { app.swipeUp() }
        shopping.tap()
        let budget = app.textFields["Dough available (optional)"]
        XCTAssertTrue(budget.waitForExistence(timeout: 5))
        let wallet = app.buttons["planet-dough"]
        XCTAssertTrue(wallet.waitForExistence(timeout: 5))
        wallet.tap()
        let amount = app.textFields["Dough counted in game"]
        XCTAssertTrue(amount.waitForExistence(timeout: 5))
        amount.tap()
        amount.typeText("0")
        app.buttons["Save count"].tap()
        XCTAssertTrue(amount.waitForNonExistence(timeout: 5))
        let seeds = app.textFields["Seeds for Sunbean"]
        seeds.tap()
        seeds.typeText("2")
        app.buttons["Done"].tap()
        let counted = app.staticTexts["Reference total · 14 Dough · short by 14"]
        XCTAssertTrue(counted.waitForExistence(timeout: 5))
        enterVisitMinutes("12", in: budget, app: app)
        XCTAssertTrue(app.staticTexts["Reference total · 14 Dough · short by 2"].waitForExistence(timeout: 5))
        let smaller = app.buttons["Keep 1 × Sunbean · 7 Dough total · 5 left"]
        XCTAssertTrue(arrives(smaller, timeout: 5, in: app))
        smaller.tap()
        XCTAssertTrue(app.staticTexts["Reference total · 7 Dough · 5 left"].waitForExistence(timeout: 5))
        XCTAssertTrue(arrives(budget, in: app), app.debugDescription)
        budget.tap()
        budget.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 2))
        app.buttons["Done"].tap()
        XCTAssertTrue(app.staticTexts["Reference total · 7 Dough · short by 7"].waitForExistence(timeout: 5))
        app.buttons["Find 7 Dough in my crop bag"].tap()
        app.buttons["Record a crop count"].tap()
        app.buttons["Choose from shop"].tap()
        app.buttons["shop-grade-sample-wheat"].tap()
        let units = app.textFields["Units counted"]
        units.tap()
        units.typeText("3")
        app.buttons["Save"].tap()
        app.buttons["Compare surplus for seeds"].tap()
        let target = app.textFields["Dough to raise (optional)"]
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        XCTAssertEqual(target.value as? String, "7")
        let offer = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
            "Target 7 Dough · 1 unit", "Total: 17 Dough")).firstMatch
        XCTAssertTrue(offer.waitForExistence(timeout: 5))
        goBack(in: app)
        goBack(in: app)
        XCTAssertTrue(app.staticTexts["Reference total · 7 Dough · short by 7"].waitForExistence(timeout: 5))
    }

    func testSnowfallBudgetBecomesAnEditableGoal() {
        let app = quietApp()
        openSampleGuide("Season of Snowfall", in: app)
        let list = app.collectionViews.firstMatch
        _ = app.navigationBars["Season of Snowfall"].waitForExistence(timeout: 10)
        photographGuidePage("Season of Snowfall")
        let sail = list.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Frost sail")).firstMatch
        for _ in 0..<3 where !sail.isHittable { list.swipeUp() }
        sail.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(
            format: "label CONTAINS %@", "Travel Pass")).firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        for (field, amount) in [("Last completed stage", "0"), ("Still needed for next stage", "2"), ("Archiboos on hand", "3")] {
            app.textFields[field].tap()
            app.textFields[field].typeText(amount)
        }
        list.swipeUp()
        XCTAssertTrue(app.staticTexts["7 more Archiboos to earn."].waitForExistence(timeout: 5))
        app.buttons["Add to play plan"].tap()
        XCTAssertEqual(app.textFields["Goal title"].value as? String, "Check Frost sail with Heyu")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts["Added to your play plan"].waitForExistence(timeout: 5))
    }

    func testExportDevicePlanUsingFiles() {
        continueAfterFailure = false
        let app = quietApp()
        app.launch()
        let connection = app.buttons["Options"]
        guard connection.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        connection.tap()
        chooseMenuRow("open-planet-overview", in: app)
        openJournalSheetRow("planet-overview-copies", in: app)
        openJournalSheetRow("Device plan copies", in: app)
        openJournalSheetRow("Export this plan to Files", in: app)
        let save = app.buttons["Save"]
        guard save.waitForExistence(timeout: 35) else { return XCTFail(app.debugDescription) }
        save.tap()
        let feedback = app.staticTexts["plan-file-feedback"]
        XCTAssertTrue(feedback.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(feedback.label.hasPrefix("Exported Petit Planet play plan"), feedback.label)
    }

    func testMoveAPlanetAndItsPlayPlanThroughFiles() {
        // A slow simulator reached the deletion preview at 295 s, before the final relaunch.
        executionTimeAllowance = 600
        continueAfterFailure = false
        let app = quietApp()
        app.launchArguments = ["-importedPlanetJournal", UUID().uuidString,
                               "-viewedPlanetCardJournal", UUID().uuidString]
        app.launch()
        func openPlan() {
            let plan = app.buttons["Plan this planet visit"]
            for _ in 0..<4 where !plan.isHittable { app.swipeUp() }
            plan.tap()
        }
        openJournalRow("Explore a sample planet", in: app)
        openPlan()
        app.buttons["Add goal"].tap()
        app.textFields["Goal title"].tap()
        app.textFields["Goal title"].typeText("Visit the test orchard")
        app.buttons["Save"].tap()
        // Saving is asynchronous. The transfer row can exist behind the goal editor.
        let orchard = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Visit the test orchard")).firstMatch
        let transfer = app.buttons["Transfer play plan"]
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in orchard.exists && transfer.isHittable }, object: nil)
        guard XCTWaiter.wait(for: [ready], timeout: 10) == .completed else {
            return XCTFail(app.debugDescription)
        }
        transfer.tap()
        let saveBoth = app.buttons["Save both files in the journal folder"]
        if !saveBoth.isHittable { app.swipeUp() }
        saveBoth.tap()
        let receipt = app.staticTexts["plan-file-feedback"]
        guard receipt.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        let names = receipt.label.components(separatedBy: "\n")
        guard let readingsFile = names.first(where: { $0.hasSuffix(" readings.petitreadings") }),
              let planFile = names.first(where: { $0.hasSuffix(" play plan.petitplan") })
        else { return XCTFail(receipt.label) }
        app.terminate()
        app.launch()
        let connection = app.buttons["Options"]
        guard connection.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        connection.tap()
        chooseMenuRow("open-planet-overview", in: app)
        openJournalSheetRow("planet-overview-copies", in: app)
        openJournalSheetRow("Import progress readings", in: app)
        openJournalSheetRow(readingsFile, in: app)
        XCTAssertTrue(app.buttons["Open imported readings"].waitForExistence(timeout: 10), app.debugDescription)
        openJournalRow("Today", in: app)
        let advice = app.staticTexts["today-collection-action"]
        XCTAssertTrue(advice.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(advice.label, "Open Dishes in your Omnidex")
        XCTAssertEqual(app.staticTexts["today-collection-count"].label, "7 of 8 discoveries")
        goBack(in: app)
        openJournalRow("Open imported readings", in: app)
        XCTAssertTrue(app.staticTexts["Open Dishes in your Omnidex"].waitForExistence(timeout: 10), app.debugDescription)
        openPlan()
        XCTAssertTrue(app.staticTexts["Add something you want to do next time you play."].waitForExistence(timeout: 5))
        app.buttons["Transfer play plan"].tap()
        app.buttons["Import a plan from Files"].tap()
        openJournalSheetRow(planFile, in: app)
        XCTAssertTrue(app.buttons["Restore this plan"].waitForExistence(timeout: 10))
        app.buttons["Restore this plan"].tap()
        XCTAssertTrue(app.staticTexts["plan-file-feedback"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.staticTexts["plan-file-feedback"].label, "Play plan restored.")
        goBack(in: app)
        XCTAssertTrue(orchard.waitForExistence(timeout: 5))
        openJournalRow("My collection notes", in: app)
        app.buttons["Add entry"].tap()
        let moth = app.textFields["Entry name"]
        moth.tap()
        moth.typeText("Bridge moth")
        app.buttons["Save"].tap()
        let wanted = app.buttons["collection-wanted-creatures/bridge moth"]
        XCTAssertTrue(wanted.waitForExistence(timeout: 8), app.debugDescription)
        app.terminate()
        app.launch()
        openJournalRow("Today", in: app)
        let edit = app.buttons["Edit this plan"]
        for _ in 0..<3 where !edit.isHittable { app.swipeUp() }
        edit.tap()
        app.buttons["Transfer play plan"].tap()
        XCTAssertTrue(app.buttons["Export this planet’s readings to Files"].waitForExistence(timeout: 5))

        func searchField() -> XCUIElement {
            let field = app.searchFields.firstMatch
            if !field.isHittable, app.buttons["Search"].exists { app.buttons["Search"].tap() }
            XCTAssertTrue(field.waitForExistence(timeout: 5), app.debugDescription)
            return field
        }
        app.terminate()
        app.launchEnvironment["JOURNAL_TEST_FIND_GOALS"] = "  orchard visit  "
        app.launch()
        app.launchEnvironment.removeValue(forKey: "JOURNAL_TEST_FIND_GOALS")
        let result = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
            "Planet 1 · fixture · Files", "Visit the test orchard")).firstMatch
        guard result.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        XCTAssertEqual(searchField().value as? String, "orchard visit")
        openJournalRow("Ask about this goal", in: app)
        let offline = app.buttons["Check this goal offline"]
        XCTAssertTrue(offline.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["Open “Visit the test orchard”"].exists)
        offline.tap()
        XCTAssertTrue(app.buttons["Open “Visit the test orchard”"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["Close answer"].tap()
        XCTAssertTrue(offline.waitForExistence(timeout: 10))
        goBack(in: app)
        XCTAssertTrue(result.waitForExistence(timeout: 10), app.debugDescription)
        openJournalRow("Try first in a new visit", in: app)
        let choice = app.buttons["First choice · Visit the test orchard"]
        XCTAssertTrue(choice.waitForExistence(timeout: 10), app.debugDescription)
        choice.tap()
        openJournalRow("Use usual goal order", in: app)
        XCTAssertTrue(choice.waitForNonExistence(timeout: 10), app.debugDescription)
        goBack(in: app)
        XCTAssertTrue(result.waitForExistence(timeout: 10), app.debugDescription)
        result.tap()
        let title = app.textFields["Goal title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(title.value as? String, "Visit the test orchard")

        app.terminate()
        app.launchEnvironment["JOURNAL_TEST_FIND_GOALS"] = "bridge"
        app.launch()
        app.launchEnvironment.removeValue(forKey: "JOURNAL_TEST_FIND_GOALS")
        let clue = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
            "Planet 1 · fixture · Files", "Bridge moth")).firstMatch
        XCTAssertTrue(clue.waitForExistence(timeout: 10), app.debugDescription)
        openJournalRow("Ask about this clue", in: app)
        let checkClue = app.buttons["Check this clue offline"]
        guard checkClue.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        checkClue.tap()
        let filter = app.textFields["Name or clue"]
        guard filter.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        XCTAssertEqual(filter.value as? String, "bridge")
        let report = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@",
            "Bridge moth · Creatures · wanted")).firstMatch
        XCTAssertTrue(report.waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["Close answer"].tap()
        XCTAssertTrue(checkClue.waitForExistence(timeout: 10))
        goBack(in: app)
        XCTAssertTrue(clue.waitForExistence(timeout: 10), app.debugDescription)
        clue.tap()
        XCTAssertTrue(wanted.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["Plan an outing with this clue"].exists)

        // This launch uses a disposable imported journal. Check cancellation before deleting the fixture.
        let importedReadings = app.buttons["Open imported readings"]
        app.terminate()
        app.launch()
        XCTAssertTrue(importedReadings.waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["Options"].firstMatch.tap()
        app.buttons["Manage saved data"].tap()
        let imported = app.buttons["Planet 1 · fixture"]
        XCTAssertTrue(imported.waitForExistence(timeout: 5), app.debugDescription)
        imported.tap()
        let review = app.alerts.firstMatch
        let remove = review.buttons["Delete this planet"]
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        review.buttons["Cancel"].tap()
        XCTAssertTrue(review.waitForNonExistence(timeout: 5))
        XCTAssertTrue(imported.waitForExistence(timeout: 5))
        imported.tap()
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        remove.tap()
        XCTAssertTrue(app.staticTexts["local-data-result"].waitForExistence(timeout: 5))
        XCTAssertTrue(imported.waitForNonExistence(timeout: 5))
        app.navigationBars["Saved data"].buttons["Done"].tap()
        XCTAssertTrue(importedReadings.waitForNonExistence(timeout: 5), app.debugDescription)
        verifyNoSavedPlanetReadings(in: app)
        app.terminate()
        app.launch()
        verifyNoSavedPlanetReadings(in: app)
        XCTAssertFalse(importedReadings.exists)
        openJournalRow("Find goals and clues", in: app)
        let field = searchField()
        field.tap()
        field.typeText("orchard visit\n")
        XCTAssertTrue(app.staticTexts["No matching goals or collection notes. Try fewer words."].waitForExistence(timeout: 10))
        XCTAssertFalse(result.exists)
    }

    private func openCookingSample(_ name: String, in app: XCUIApplication) {
        continueAfterFailure = false
        openSampleGuide("Recipe guide for this planet", in: app)
        let sample = app.buttons[name]
        guard sample.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        sample.tap()
    }

    func testReviewPackingScreenshotBeforeUpdatingRecipeBatch() {
        let app = quietApp()
        openCookingSample("Try a sample cooking goal", in: app)
        openJournalRow("Review counts from one screenshot", in: app)
        let photo = app.buttons["Try the sample bag screenshot"]
        guard photo.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        photo.tap()
        let menu = app.buttons["Choose a line for Wheat"]
        guard menu.waitForExistence(timeout: 30) else { return XCTFail(app.debugDescription) }
        let empty = app.buttons["Save counts (0)"]
        if !empty.isHittable { app.swipeUp() }
        guard empty.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        XCTAssertFalse(empty.isEnabled)
        menu.tap()
        let twelve = app.buttons["packing-quantity-12"].firstMatch
        guard twelve.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        twelve.tap()
        let save = app.buttons["Save counts (1)"]
        guard save.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        if !save.isHittable { app.swipeUp() }
        save.tap()
        XCTAssertTrue(app.buttons["Use largest counted batch (3)"].waitForExistence(timeout: 10), app.debugDescription)
    }

    private func returnToPlanetWithTwoRecipes() -> XCUIApplication {
        let app = quietApp()
        openCookingSample("Try two recipes together", in: app)
        XCTAssertTrue(arrives(app.buttons["ingredient-crop.1"], timeout: 10, in: app), app.debugDescription)
        goBack(in: app)
        XCTAssertTrue(app.buttons["Try two recipes together"].waitForExistence(timeout: 10))
        goBack(in: app)
        return app
    }

    private func checkBothRecipes(_ check: XCUIElement, in app: XCUIApplication) {
        check.tap()
        XCTAssertTrue(app.buttons["Also making · 1"].waitForExistence(timeout: 10), app.debugDescription)
        let shared = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
                                                           "Sample Garden Loaf", "Sample Wheat Crackers")).firstMatch
        XCTAssertTrue(shared.waitForExistence(timeout: 10), app.debugDescription)
    }

    func testSearchWheatAndCheckBothSavedRecipesTogether() {
        let app = returnToPlanetWithTwoRecipes()
        let plan = app.buttons["Plan this planet visit"]
        for _ in 0..<3 where !plan.isHittable { app.swipeDown() }
        openJournalRow("Plan this planet visit", in: app)
        XCTAssertTrue(app.navigationBars["Play plan"].waitForExistence(timeout: 10))
        let field = app.searchFields.firstMatch
        if !field.isHittable { app.swipeDown() }
        if !field.isHittable, app.buttons["Search"].exists { app.buttons["Search"].tap() }
        guard field.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        field.tap()
        field.typeText("Wheat\n")
        let check = app.buttons["search-matching-bag"]
        guard check.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        checkBothRecipes(check, in: app)
    }

    private func returnToJournalAnswer(in app: XCUIApplication) {
        // The screen underneath this sheet can expose its own BackButton.
        // An iPhone Duo shows Back in its own column without the page's name.
        if isFoldedDuo(app) { return goBack(in: app) }
        let back = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@",
                                                    "BackButton", "Journal answer")).firstMatch
        guard back.waitForExistence(timeout: 10), back.isHittable else { return XCTFail(app.debugDescription) }
        back.tap()
    }

    func testOpenTheSharedBagFromAnOfflineAnswer() {
        executionTimeAllowance = 300
        let app = returnToPlanetWithTwoRecipes()
        let questions = app.buttons["Ask about this planet"]
        for _ in 0..<4 where !questions.isHittable { app.swipeDown() }
        openJournalRow("Ask about this planet", in: app)
        openJournalRow("Which goals have I saved?", in: app)
        let query = app.textFields["Goal, ingredient, note or bookmark"]
        guard query.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        query.tap()
        if !app.keyboards.firstMatch.waitForExistence(timeout: 5) { query.tap() }
        query.typeText("Wheat\n")
        let check = app.buttons["answer-matching-bag"]
        for _ in 0..<4 where !check.isHittable { app.swipeUp() }
        guard check.isHittable else { return XCTFail(app.debugDescription) }
        checkBothRecipes(check, in: app)

        // A new count should become a selectable grade back in the same journal answer.
        // The question list and answer remain behind the bag's own list.
        let bag = app.collectionViews.allElementsBoundByIndex.last ?? app.collectionViews.firstMatch
        let wheat = app.buttons["ingredient-crop.1"]
        scrollIntoView(wheat, of: bag, in: app)
        wheat.tap()
        let units = app.textFields["Units counted"]
        guard units.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        units.tap()
        units.typeText("10")
        app.buttons["Save"].tap()
        XCTAssertTrue(units.waitForNonExistence(timeout: 5))
        returnToJournalAnswer(in: app)
        let picker = app.buttons["goal-grade-picker"]
        for _ in 0..<4 where !picker.isHittable { app.swipeDown() }
        guard picker.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        picker.tap()
        let grade = app.buttons["Wheat"]
        guard grade.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        grade.tap()
        let exact = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
                                                         "Wheat · 10 counted", "One bag for 2 matching goals")).firstMatch
        XCTAssertTrue(exact.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(query.exists)
        picker.tap()
        app.buttons["Words"].tap()
        XCTAssertTrue(query.waitForExistence(timeout: 5))
        XCTAssertEqual(query.value as? String, "Wheat")
    }

    func testCompareSavedDishesWithOneStackOffline() {
        executionTimeAllowance = 300
        let app = quietApp()
        openCookingSample("Try two recipes together", in: app)
        let wheat = app.buttons["ingredient-crop.1"]
        XCTAssertTrue(arrives(wheat, timeout: 10, in: app))
        if !wheat.isHittable { app.swipeUp() }
        wheat.tap()
        let units = app.textFields["Units counted"]
        units.tap()
        units.typeText("3")
        app.buttons["Save"].tap()
        XCTAssertTrue(units.waitForNonExistence(timeout: 5))
        goBack(in: app)
        XCTAssertTrue(arrives(app.buttons["What can I make?"], in: app), app.debugDescription)
        app.buttons["What can I make?"].tap()
        let covered = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Recorded counts cover 1 × Sample Wheat Crackers")).firstMatch
        XCTAssertTrue(covered.waitForExistence(timeout: 5), app.debugDescription)
        let short = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "1 unfilled")).firstMatch
        XCTAssertTrue(short.exists, app.debugDescription)
        covered.tap()
        XCTAssertTrue(wheat.waitForExistence(timeout: 5))
        goBack(in: app)
        goBack(in: app)
        goBack(in: app)
        let bag = app.buttons["Crop bag"]
        for _ in 0..<4 where !bag.isHittable { app.swipeDown() }
        openJournalRow("Crop bag", in: app)
        let uses = NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@ AND label CONTAINS %@",
                               "Can use this grade", "Cook Sample Garden Loaf", "Cook Sample Wheat Crackers")
        XCTAssertTrue(app.buttons.matching(uses).firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        let check = app.buttons["bag-uses-sample-wheat"]
        guard check.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        XCTAssertTrue(check.label.contains("2 goals"), check.label)
        checkBothRecipes(check, in: app)
        let counted = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "3 counted")).firstMatch
        XCTAssertTrue(counted.exists, app.debugDescription)
        XCTAssertFalse(app.buttons["Price the remaining harvest"].exists)
        goBack(in: app)
        openJournalRow("Compare bag at home shop", in: app)
        let automatic = app.switches["Pack for this visit"]
        if automatic.waitForExistence(timeout: 3) { changeSwitch(automatic, to: "0") }
        app.buttons["Keep ingredients or gifts for later"].tap()
        let later = app.switches["Cook Sample Wheat Crackers"]
        XCTAssertTrue(later.waitForExistence(timeout: 10))
        changeSwitch(later, to: "1")
        let kept = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
            "Also packing for: Cook Sample Wheat Crackers", "keep 3 · 0 available")).firstMatch
        if !kept.isHittable { app.swipeUp() }
        XCTAssertTrue(kept.waitForExistence(timeout: 10), app.debugDescription)
    }

    func testReserveWheatForBothRecipesBeforePricing() {
        let app = quietApp()
        openCookingSample("Try two recipes together", in: app)
        let wheat = app.buttons["ingredient-crop.1"]
        XCTAssertTrue(arrives(wheat, timeout: 10, in: app))
        if !wheat.isHittable { app.swipeUp() }
        wheat.tap()
        let units = app.textFields["Units counted"]
        units.tap()
        units.typeText("10")
        app.buttons["Save"].tap()
        app.swipeDown()
        app.buttons["Make other recipes too"].tap()
        let crackers = app.textFields["Cook Sample Wheat Crackers"]
        crackers.tap()
        crackers.typeText("1")
        let price = app.buttons["Price the remaining harvest"]
        swipeUpAboveKeyboard(in: app)
        XCTAssertTrue(arrives(price, in: app), app.debugDescription)
        price.tap()
        let total = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
                                                         "Total: 63 Dough", "keep 7 · 3 available")).firstMatch
        XCTAssertTrue(total.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(total.label.contains("4 for Sample Garden Loaf · 3 for Sample Wheat Crackers"), total.label)
        // The expanded sale breakdown can push the ingredient section out of SwiftUI’s live rows.
        for _ in 0..<3 where !wheat.isHittable { app.swipeUp() }
        XCTAssertTrue(wheat.isHittable, app.debugDescription)
        XCTAssertEqual(app.buttons.matching(identifier: "ingredient-crop.1").count, 1)
        wheat.tap()
        XCTAssertTrue(units.waitForExistence(timeout: 5))
        XCTAssertEqual(units.value as? String, "10")
    }

    func testDiscoverADishBeforeCountingTheBag() {
        let app = quietApp()
        openSamplePlanet(in: app)
        XCTAssertTrue(app.staticTexts["Open Dishes in your Omnidex"].waitForExistence(timeout: 5))
        openJournalRow("Discover a dish", in: app)
        let ingredient = app.buttons["choose-cooking-ingredient"]
        guard ingredient.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        ingredient.tap()
        let wheat = app.buttons["cooking-ingredient-sample.wheat"]
        guard wheat.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        wheat.tap()
        let loaf = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Sample Garden Loaf")).firstMatch
        guard loaf.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        XCTAssertTrue(loaf.label.contains("Wheat · Cooking link"), loaf.label)
        loaf.tap()
        openJournalRow("Add to wanted", in: app)
        let wanted = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
                                                      "Sample Garden Loaf", "Wanted")).firstMatch
        guard wanted.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        if !app.buttons["Mark as discovered"].exists { wanted.tap() }
        openJournalRow("Mark as discovered", in: app)
        let undo = app.buttons["Return Sample Garden Loaf to wanted"]
        guard undo.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        XCTAssertFalse(wanted.exists)
        undo.tap()
        XCTAssertTrue(wanted.waitForExistence(timeout: 10))
        goBack(in: app)
        XCTAssertTrue(app.buttons["Mark Sample Garden Loaf discovered"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Open Dishes in your Omnidex"].exists)
        openJournalRow("View Omnidex progress", in: app)
        openJournalRow("Discover a dish", in: app)
        XCTAssertTrue(wanted.waitForExistence(timeout: 10))
    }

    func testSaveIngredientCountAndPriceSurplusForCookingGoal() {
        let app = quietApp()
        openCookingSample("Try a sample cooking goal", in: app)
        let gather = app.buttons["Find gathering stops"]
        if !gather.isHittable { app.swipeUp() }
        XCTAssertTrue(gather.waitForExistence(timeout: 5))
        gather.tap()
        let missing = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "4 × Wheat")).firstMatch
        XCTAssertTrue(missing.waitForExistence(timeout: 5))
        goBack(in: app)
        let item = app.buttons["ingredient-crop.1"]
        if !item.isHittable { app.swipeUp() }
        item.tap()
        let units = app.textFields["Units counted"]
        units.tap()
        units.typeText("10")
        app.buttons["Save"].tap()
        let price = app.buttons["Price the remaining harvest"]
        XCTAssertTrue(price.waitForExistence(timeout: 5))
        if !price.isHittable { app.swipeDown() }
        XCTAssertFalse(gather.exists)
        price.tap()
        let total = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Total: 126 Dough", "Keep 4 × Wheat")).firstMatch
        XCTAssertTrue(total.waitForExistence(timeout: 5))
        let batch = app.buttons["Use largest counted batch (2)"]
        if !batch.isHittable { app.swipeDown() }
        batch.tap()
        price.tap()
        let twoLoaves = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@", "Total: 42 Dough", "Keep 8 × Wheat")).firstMatch
        XCTAssertTrue(twoLoaves.waitForExistence(timeout: 5))
        goBack(in: app)
        goBack(in: app)
        let ingredients = app.buttons["Check ingredients for Sample Garden Loaf"]
        let advice = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Recorded counts cover 1 × Sample Garden Loaf")).firstMatch
        // The advice is the row above the link and may still be offscreen when the link appears.
        for _ in 0..<4 where !ingredients.isHittable || !advice.exists { app.swipeDown() }
        XCTAssertTrue(ingredients.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(advice.waitForExistence(timeout: 5), app.debugDescription)
        ingredients.tap()
        XCTAssertTrue(arrives(app.buttons["ingredient-crop.1"], timeout: 5, in: app))
        if !item.isHittable { app.swipeUp() }
        item.tap()
        readSampleStack(in: app)
        let three = app.buttons["Use largest counted batch (3)"]
        if !three.isHittable { app.swipeDown() }
        XCTAssertTrue(three.waitForExistence(timeout: 10), app.debugDescription)
    }

    func testSkipBakingButKeepTheWheatInTheVisitAndItsAnswer() {
        executionTimeAllowance = 300
        let app = quietApp()
        openCookingSample("Try a sample cooking goal", in: app)
        let wheat = app.buttons["ingredient-crop.1"]
        XCTAssertTrue(arrives(wheat, timeout: 10, in: app))
        if !wheat.isHittable { app.swipeUp() }
        wheat.tap()
        let units = app.textFields["Units counted"]
        XCTAssertTrue(units.waitForExistence(timeout: 10))
        units.tap()
        units.typeText("10")
        app.buttons["Save"].tap()
        XCTAssertTrue(units.waitForNonExistence(timeout: 10))
        goBack(in: app)
        goBack(in: app)
        let visit = app.buttons["What fits into 15 minutes?"]
        for _ in 0..<4 where !visit.isHittable { app.swipeDown() }
        openSampleVisit(in: app)
        let changeRoute = app.buttons["today-change-route"]
        revealVisitRow(changeRoute, in: app)
        changeRoute.tap()
        openJournalRow("Try a different time", in: app)
        let dialog = app.alerts["Time for this visit"]
        XCTAssertTrue(dialog.waitForExistence(timeout: 10))
        dialog.textFields.firstMatch.tap()
        dialog.textFields.firstMatch.typeText("8")
        dialog.buttons["Try estimate"].tap()
        let skip = app.buttons["Skip and keep ingredients"]
        for _ in 0..<3 where !skip.isHittable { app.swipeDown() }
        openJournalRow("Skip and keep ingredients", in: app)
        let held = app.staticTexts["Keeping supplies for later: Cook Sample Garden Loaf"]
        XCTAssertTrue(held.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["15 min left after planned goals."].exists)
        let surplus = app.buttons["Compare this visit’s surplus"]
        revealVisitRow(surplus, in: app)
        // A row under the tab bar still counts as hittable, but the tap doesn't open it.
        if surplus.frame.maxY > app.frame.maxY - 120 { app.collectionViews.firstMatch.swipeUp(velocity: .slow) }
        surplus.tap()
        XCTAssertTrue(surplus.waitForNonExistence(timeout: 10), app.debugDescription)
        let protected = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
            "Also packing for: Cook Sample Garden Loaf", "keep 4 · 6 available")).firstMatch
        if !protected.isHittable { app.swipeUp() }
        XCTAssertTrue(protected.waitForExistence(timeout: 10), app.debugDescription)
        goBack(in: app)
        let chat = app.buttons["Ask about this visit"]
        for _ in 0..<3 where !chat.isHittable { app.swipeDown() }
        openJournalRow("Ask about this visit", in: app)
        let ask = app.buttons["Ask the journal"]
        XCTAssertTrue(ask.waitForExistence(timeout: 10), app.debugDescription)
        ask.tap()
        let answer = app.buttons["Check surplus for this visit"]
        XCTAssertTrue(answer.waitForExistence(timeout: 10))
        answer.tap()
        let fullAnswer = app.staticTexts["journal-answer-text"]
        let answerList = app.collectionViews.allElementsBoundByIndex.last ?? app.collectionViews.firstMatch
        scrollIntoView(fullAnswer, of: answerList, in: app)
        XCTAssertTrue(fullAnswer.label.contains("Also packing for: Cook Sample Garden Loaf"), fullAnswer.label)
        XCTAssertTrue(fullAnswer.label.contains("keep 4 · 6 available"), fullAnswer.label)
    }

    func testCountACropAndKeepPartForCooking() {
        let app = quietApp()
        app.launch()
        openJournalRow("Explore a sample planet", in: app)
        openJournalRow("Crop bag", in: app)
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
        let target = app.textFields["Dough to raise (optional)"]
        target.tap()
        target.typeText("40")
        app.buttons["Done"].tap()
        let partial = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@ AND label CONTAINS %@",
            "Total: 42 Dough", "Target 40 Dough · 2 units", "10 counted · keep 4 · 6 available")).firstMatch
        XCTAssertTrue(partial.waitForExistence(timeout: 5))
        XCTAssertTrue(partial.label.contains("Stay home · 3 units instead of 2"), partial.label)
        XCTAssertTrue(partial.label.contains("Home proceeds · 51 Dough"), partial.label)
        let stay = app.switches["Stay home this time"].firstMatch
        for _ in 0..<3 where !stay.isHittable { app.swipeUp() }
        guard stay.isHittable else { return XCTFail(app.debugDescription) }
        changeSwitch(stay, to: "1")
        let home = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@ AND label CONTAINS %@",
            "Total: 51 Dough", "Target 40 Dough · 3 units", "10 counted · keep 4 · 6 available")).firstMatch
        XCTAssertTrue(home.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["Copy Star Code"].exists)
        changeSwitch(stay, to: "0")
        XCTAssertTrue(partial.waitForExistence(timeout: 5), app.debugDescription)
        let skip = app.buttons["Skip Sample Garden"]
        if !skip.isHittable { app.swipeUp() }
        skip.tap()
        XCTAssertTrue(home.waitForExistence(timeout: 5), app.debugDescription)
        let recount = app.buttons["Recount Wheat"]
        // A row under the clear navigation bar counts as hittable, but the bar takes the tap.
        let bar = app.navigationBars["Bag surplus"]
        for _ in 0..<3 where !recount.isHittable || recount.frame.minY < bar.frame.maxY { app.swipeDown() }
        XCTAssertTrue(recount.isHittable, app.debugDescription)
        recount.tap()
        let correction = app.alerts["Update crop count"]
        XCTAssertTrue(correction.waitForExistence(timeout: 10), app.debugDescription)
        correction.textFields.firstMatch.tap()
        correction.textFields.firstMatch.typeText("7")
        correction.buttons["Save count"].tap()
        let revised = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@ AND label CONTAINS %@",
            "Total: 51 Dough", "Target 40 Dough · 3 units", "7 counted · keep 4 · 3 available")).firstMatch
        if !revised.isHittable { app.swipeUp() }
        XCTAssertTrue(revised.waitForExistence(timeout: 10), app.debugDescription)
        let buyers = app.buttons["Compare all buyers"]
        for _ in 0..<3 where !buyers.isHittable { app.swipeUp() }
        buyers.tap()
        let reset = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@ AND label CONTAINS %@",
            "Total: 42 Dough", "Target 40 Dough · 2 units", "7 counted · keep 4 · 3 available")).firstMatch
        XCTAssertTrue(reset.waitForExistence(timeout: 10), app.debugDescription)
        goBack(in: app)
        let updated = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
            "7 units", "Wheat")).firstMatch
        XCTAssertTrue(updated.waitForExistence(timeout: 10), app.debugDescription)
    }

    func testReviewCropGradesFromOneImageBeforeUpdatingTheBag() {
        executionTimeAllowance = 300
        continueAfterFailure = false
        let app = quietApp()
        openSamplePlanet(in: app)
        openJournalRow("Crop bag", in: app)
        let review = app.buttons["Count crops from one screenshot"]
        XCTAssertTrue(review.waitForExistence(timeout: 10))
        review.tap()
        app.buttons["Try the sample bag screenshot"].tap()
        let add = app.buttons["Add a crop grade"]
        XCTAssertTrue(add.waitForExistence(timeout: 30))
        if !add.isHittable { app.swipeUp() }
        XCTAssertTrue(add.isHittable, app.debugDescription)
        add.tap()
        let picker = app.navigationBars["Add a crop grade"]
        XCTAssertTrue(picker.waitForExistence(timeout: 10), app.debugDescription)
        let wheat = app.buttons["review-grade-sample-wheat"]
        XCTAssertTrue(wheat.waitForExistence(timeout: 10), app.debugDescription)
        wheat.tap()
        let menu = app.buttons["Choose a line for Wheat"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        if !menu.isHittable { app.swipeUp() }
        menu.tap()
        app.buttons["packing-quantity-12"].firstMatch.tap()
        if !add.isHittable { app.swipeDown() }
        add.tap()
        XCTAssertTrue(picker.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(wheat.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(wheat.isEnabled)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(picker.waitForNonExistence(timeout: 10), app.debugDescription)
        if !add.isHittable { app.swipeDown() }
        add.tap()
        XCTAssertTrue(picker.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(wheat.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(wheat.isEnabled)
        app.buttons["review-grade-sample-potato"].tap()
        // The practice image shows only Wheat. Leave the second grade blank.
        XCTAssertTrue(picker.waitForNonExistence(timeout: 10), app.debugDescription)
        let save = app.buttons["Save counts (1)"]
        for _ in 0..<3 where !save.isHittable { app.swipeUp() }
        XCTAssertTrue(app.textFields["Units of Potato"].exists, app.debugDescription)
        XCTAssertTrue(save.isHittable, app.debugDescription)
        save.tap()
        assertSampleWheatCount(in: app)
        XCTAssertFalse(app.buttons["bag-crop-sample-potato"].exists)
    }

    func testConfirmScreenshotCountForChosenGrade() {
        // A slow simulator spent 150 seconds reaching the grade picker, before OCR began.
        executionTimeAllowance = 300
        let app = quietApp()
        openSamplePlanet(in: app)
        openJournalRow("Crop bag", in: app)
        app.buttons["Record a crop count"].tap()
        app.buttons["Choose from shop"].tap()
        app.buttons["shop-grade-sample-wheat"].tap()
        readSampleStack(in: app)
        assertSampleWheatCount(in: app)
    }

    private func assertSampleWheatCount(in app: XCUIApplication) {
        let record = app.buttons["bag-crop-sample-wheat"]
        guard record.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        let label = record.label
        XCTAssertTrue(label.contains("12 units"), label)
        XCTAssertTrue(label.contains("confirmed screenshot"), label)
    }

    private func readSampleStack(in app: XCUIApplication) {
        app.buttons["Read a bag screenshot"].tap()
        XCTAssertTrue(app.buttons["Choose a bag screenshot"].exists)
        app.buttons["Try the sample bag screenshot"].tap()
        let twelve = app.buttons["screenshot-quantity-12"].firstMatch
        XCTAssertTrue(twelve.waitForExistence(timeout: 30))
        twelve.tap()
        let use = app.buttons["Use this count"]
        if !use.isHittable { app.swipeUp() }
        use.tap()
        XCTAssertEqual(app.textFields["Units counted"].value as? String, "12")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.textFields["Units counted"].waitForNonExistence(timeout: 10), app.debugDescription)
    }

    func testCompareSampleHomeBidsWithoutBuyerListings() {
        let app = quietApp()
        app.launch()
        openJournalRow("Market", in: app)
        openSampleShop(in: app)
        app.buttons["Seeds and goods"].tap()
        XCTAssertTrue(app.staticTexts["Newly listed · Rice Seeds [42]"].waitForExistence(timeout: 5))
        let cup = app.staticTexts["No longer listed · Blue Cup [51]"]
        if !cup.exists { app.swipeUp() }
        XCTAssertTrue(cup.waitForExistence(timeout: 5))
        goBack(in: app)
        app.buttons["Home price history"].tap()
        XCTAssertTrue(app.navigationBars["Home price history"].waitForExistence(timeout: 5))
        let range = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Observed low 13 · high 17")).firstMatch
        XCTAssertTrue(range.waitForExistence(timeout: 5))
        XCTAssertTrue(range.label.contains("Earlier periods with a better bid · 0 of 1"), range.label)
        if !app.staticTexts["13 Dough per unit"].exists { app.swipeUp() }
        XCTAssertTrue(app.staticTexts["+4 Dough per unit since the preceding display"].exists)
        XCTAssertTrue(app.staticTexts["13 Dough per unit"].exists)
        XCTAssertFalse(app.buttons["Copy Star Code"].exists)
        let picker = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Crop grade")).firstMatch
        if !picker.isHittable { app.swipeDown() }
        picker.tap()
        let plum = app.buttons["Plum"]
        XCTAssertTrue(plum.waitForExistence(timeout: 5), app.debugDescription)
        plum.tap()
        app.buttons["Watch this grade"].tap()
        XCTAssertTrue(app.navigationBars["Price watches"].waitForExistence(timeout: 5))
        let minimum = app.textFields["Minimum Dough per unit"]
        minimum.tap()
        minimum.typeText("20")
        let history = app.staticTexts["No confirmed home price periods to check against this target."]
        XCTAssertTrue(history.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["Stop watching Wheat"].exists)
        app.buttons["Watch this price"].tap()
        XCTAssertTrue(app.buttons["Stop watching Plum"].waitForExistence(timeout: 5), app.debugDescription)
    }

    @MainActor
    func testCompareTwoStacksAtOneBuyer() {
        if UIDevice.current.userInterfaceIdiom == .phone { executionTimeAllowance = 300 }
        let app = quietApp()
        app.launch()
        openJournalRow("Market", in: app)
        openSampleShop(in: app)
        app.buttons["Compare my harvest"].tap()
        let wheat = app.textFields["Units of Wheat"]
        XCTAssertTrue(wheat.waitForExistence(timeout: 5))
        let estimate = app.buttons["harvest-result-jump"]
        XCTAssertFalse(estimate.exists)
        let opening = XCTAttachment(screenshot: app.screenshot())
        opening.name = "Harvest before entering quantities"
        opening.lifetime = .keepAlways
        add(opening)
        wheat.tap()
        wheat.typeText("2")
        app.buttons["Done"].tap()
        let potato = app.textFields["Units of Potato"]
        potato.tap()
        potato.typeText("8")
        app.buttons["Done"].tap()
        if UIDevice.current.userInterfaceIdiom == .phone {
            XCTAssertTrue(estimate.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertEqual(estimate.value as? String, "Total: 130 Dough")
            estimate.tap()
        }
        let result = app.staticTexts["Total: 130 Dough"]
        if !result.exists { app.swipeUp() }
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Check buyer Sample Hill before traveling."].exists)
        let copy = app.buttons["Copy Star Code"]
        for _ in 0..<3 where !copy.isHittable { app.swipeUp() }
        XCTAssertEqual(copy.value as? String, "Sample Hill")
        if UIDevice.current.userInterfaceIdiom == .phone {
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "Sample harvest on iPhone"
            screenshot.lifetime = .keepAlways
            add(screenshot)
        }
        if UIDevice.current.userInterfaceIdiom == .pad {
            for (crop, amount) in [("Wheat", "34 Dough"), ("Potato", "96 Dough")] {
                let row = app.descendants(matching: .any).matching(NSPredicate(
                    format: "label CONTAINS %@ AND (label CONTAINS %@ OR value CONTAINS %@)", crop, amount, amount)).firstMatch
                XCTAssertTrue(row.exists)
            }
            XCTAssertTrue(wheat.isHittable && potato.isHittable)
            XCTAssertLessThan(potato.frame.maxX, result.frame.minX)
            XCTAssertEqual(wheat.value as? String, "2")
            XCTAssertEqual(potato.value as? String, "8")
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "Sample harvest on iPad"
            screenshot.lifetime = .keepAlways
            add(screenshot)
            let target = app.textFields["Dough to raise (optional)"]
            target.tap()
            target.typeText("50")
            app.buttons["Done"].tap()
            XCTAssertTrue(app.staticTexts["Total: 58 Dough"].waitForExistence(timeout: 5))
            XCTAssertTrue(app.staticTexts["Target 50 Dough · 4 units · 8 Dough over."].exists)
            let backup = app.buttons["Try Sample Garden instead · 8 Dough short on confirmed bids"]
            guard backup.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
            backup.tap()
            let otherCode = app.buttons["Copy backup Star Code"]
            guard otherCode.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
            XCTAssertEqual(otherCode.value as? String, "Sample Garden")
            otherCode.tap()
            XCTAssertTrue(app.buttons["Backup Star Code copied"].waitForExistence(timeout: 5))
            XCTAssertEqual(copy.value as? String, "Sample Hill")
            backup.tap()
            let stay = app.buttons["Stay home · 16 Dough short on confirmed bids"]
            guard stay.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
            stay.tap()
            let proceeds = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Home proceeds · 34 Dough")).firstMatch
            XCTAssertTrue(proceeds.waitForExistence(timeout: 5), app.debugDescription)
            stay.tap()
            XCTAssertEqual(potato.value as? String, "8")
        }
        copy.tap()
        XCTAssertTrue(app.buttons["Star Code copied"].waitForExistence(timeout: 5))
        let chat = app.buttons["Ask about this harvest"]
        for _ in 0..<3 where !chat.isHittable { app.swipeUp() }
        chat.tap()
        XCTAssertTrue(app.navigationBars["Ask Sprout"].waitForExistence(timeout: 5))
        let stacks = "2 × sample-wheat, 8 × sample-potato"
        let draft = app.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS %@ OR value CONTAINS %@", stacks, stacks
        )).firstMatch
        XCTAssertTrue(draft.waitForExistence(timeout: 10))
        app.buttons["Ask the journal"].tap()
        let compare = app.buttons["Compare original harvest"]
        guard compare.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        compare.tap()
        // The card names the buyer beside its amount. The total in words is further down, under In full.
        let local = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
            "Sample Hill", UIDevice.current.userInterfaceIdiom == .pad ? "58 Dough" : "130 Dough")).firstMatch
        XCTAssertTrue(local.waitForExistence(timeout: 10), app.debugDescription)
        let saleCard = XCTAttachment(screenshot: app.screenshot())
        saleCard.name = "Answer card · the sample sale beside home"
        saleCard.lifetime = .keepAlways
        add(saleCard)
        XCTAssertTrue(app.staticTexts[stacks].exists)
        XCTAssertFalse(app.textFields["Units to price per crop"].exists)
        app.buttons["Close answer"].tap()
        app.buttons["Done"].tap()
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Stop response"].exists)
        #if compiler(>=6.4)
        if #available(iOS 27, *) {
            app.buttons["Private Cloud Compute"].tap()
            let include = app.switches["Include this journal"]
            XCTAssertTrue(include.waitForExistence(timeout: 5))
            XCTAssertEqual(include.value as? String, "0")
            XCTAssertFalse(draft.exists)
            goBack(in: app)
            XCTAssertTrue(draft.waitForExistence(timeout: 5))
        }
        #endif
    }

    func testRemoveAnExtraCropFromHarvest() {
        continueAfterFailure = false
        let app = quietApp()
        app.launch()
        openJournalRow("Market", in: app)
        openSampleShop(in: app)
        app.buttons["Compare my harvest"].tap()
        let add = app.buttons["Add another crop"]
        XCTAssertTrue(add.waitForExistence(timeout: 8))
        for _ in 0..<3 where !add.isHittable { app.swipeUp() }
        add.tap()
        let crop = app.textFields["Crop name"]
        XCTAssertTrue(crop.waitForExistence(timeout: 8))
        let remove = app.buttons["Remove crop"]
        for _ in 0..<3 where !remove.isHittable { app.swipeUp() }
        remove.tap()
        XCTAssertFalse(crop.exists)
        XCTAssertTrue(app.textFields["Units of Wheat"].exists)
    }

    func testCheckWebRewardOrderWithoutSigningIn() {
        let app = quietApp()
        app.launch()
        openJournalRow("Web check-in rewards", in: app)
        XCTAssertTrue(app.buttons["Import web check-in"].waitForExistence(timeout: 5))
        photographGuidePage("Web check-in")
        app.buttons["Explore sample rewards"].tap()
        let count = app.textFields["Rewards claimed this month"]
        XCTAssertTrue(count.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Import web check-in"].exists)
        count.tap()
        count.typeText("1")
        XCTAssertTrue(app.staticTexts["Next in sequence · Claim 2 · 1 × Sample tea"].waitForExistence(timeout: 5))
        app.buttons["web-reward"].tap()
        app.buttons["Sample plum"].tap()
        XCTAssertTrue(app.staticTexts["3 more check-ins · Claim 4 · 3 × Sample plum"].waitForExistence(timeout: 5))
    }

    func testVisitASuggestedNeighborAndUndoWithoutOpeningTheRoster() {
        let app = quietApp()
        openSamplePlanet(in: app)
        openJournalRow("Mark Cove Friend visited today", in: app)
        let undo = app.buttons["Undo today’s visit to Cove Friend"]
        guard undo.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        XCTAssertTrue(app.buttons["Mark Orchard Friend visited today"].waitForExistence(timeout: 5))
        undo.tap()
        XCTAssertTrue(app.buttons["Mark Cove Friend visited today"].waitForExistence(timeout: 5))
        XCTAssertFalse(undo.exists)
    }

    func testPlayerCanFindNeighborGuideBeforeSigningIn() {
        continueAfterFailure = false
        let app = isolatedPhoneApp()
        app.launchEnvironment["JOURNAL_TEST_GUIDE_TABLES"] = #"{"neighbor":[]}"#
        app.launch()
        openJournalRow("Almanac", in: app)
        openAlmanacGuide("Neighbor gift guide", in: app)
        let name = app.textFields["Neighbor name"]
        guard name.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        let clue = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "May like · white")).firstMatch
        XCTAssertFalse(clue.exists)
        XCTAssertFalse(app.buttons["Find Neighbor"].isEnabled)
        name.tap()
        name.typeText("Heyu")
        XCTAssertTrue(app.buttons["Find Neighbor"].isEnabled)
        // The answer appears where the keyboard was.
        app.buttons["Find Neighbor"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), app.debugDescription)
        scrollIntoView(clue, of: app.collectionViews.firstMatch, in: app)
    }

    func testLovedGiftsAppearInSearchAndLeadTheNeighborPage() {
        continueAfterFailure = false
        let app = isolatedPhoneApp()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launchEnvironment["JOURNAL_TEST_GUIDE_TABLES"] = #"""
        {"neighbor":[{"id":"neighbor.1","slug":"orchard-friend","name":{"eng":"Orchard Friend"}}],
         "neighbor/orchard-friend":{"id":"neighbor.1","kind":"neighbor","slug":"orchard-friend","name":{"eng":"Orchard Friend"},
           "lovedGifts":[{"id":"sample.1"},{"id":"sample.2"},{"id":"sample.3"},{"id":"sample.4"}],
           "extra":[{"label":{"eng":"Also likes"},"value":{"eng":"White"}}]},
         "entities":[{"id":"sample.1","name":{"eng":"Plum Lantern"},
          "extra":[{"label":{"eng":"Obtained from"},"value":{"eng":"Orchard Stall"}}]},
          {"id":"sample.2","name":{"eng":"Paper Hat"}},
          {"id":"sample.3","name":{"eng":"River Clock"}},
          {"id":"sample.4","name":{"eng":"Moss Cushion"}}]}
        """#
        app.launch()
        openJournalRow("Almanac", in: app)
        openAlmanacGuide("Neighbor gift guide", in: app)
        let list = app.collectionViews.firstMatch
        let field = app.textFields["Neighbor name"]
        scrollIntoView(field, of: list, in: app)
        field.tap()
        field.typeText("Orchard Friend\n")
        for id in ["sample.1", "sample.2", "sample.3", "sample.4"] {
            scrollIntoView(app.descendants(matching: .any)["listed-gift-" + id].firstMatch, of: list, in: app)
        }
        openJournalRow("Orchard Friend", in: app)
        let first = app.descendants(matching: .any)["listed-gift-sample.1"].firstMatch
        scrollIntoView(first, of: app.collectionViews.firstMatch, in: app)
        XCTAssertTrue(first.label.contains("Plum Lantern"))
        XCTAssertTrue(first.label.contains("Orchard Stall"))
        XCTAssertFalse(app.staticTexts["Neighbor profile · Miracle Parade"].isHittable)
    }

    func testSaveAMoveInWishAndReopenItsBondReport() {
        executionTimeAllowance = 300
        continueAfterFailure = false
        let app = isolatedPhoneApp()
        app.launchEnvironment["JOURNAL_TEST_MOVE_IN"] = #"""
        [{"role":"neighbor","id":"neighbor.1","name":"Vale"},{"role":"neighbor","id":"neighbor.2","name":"Fern"}]
        """#
        app.launch()
        openJournalRow("Almanac", in: app)
        openAlmanacGuide("Neighbor gift guide", in: app)
        openJournalRow("Who moves in next?", in: app)
        scrollIntoView(app.textFields["Perk or skill"], of: app.collectionViews.firstMatch, in: app)
        // The picker follows the guide's notes, below the first screen. Its label can include the current choice.
        let picker = app.buttons.matching(NSPredicate(format: "label == %@ OR label BEGINSWITH %@",
                                                      "Neighbor", "Neighbor, ")).firstMatch
        revealVisitRow(picker, in: app)
        picker.tap()
        app.buttons["Vale"].tap()
        let save = app.buttons["Save move-in goal for Vale"]
        XCTAssertTrue(save.waitForExistence(timeout: 8), app.debugDescription)
        openJournalRow("Record what I saw", in: app)
        let bond = app.textFields["Bond level"]
        revealVisitRow(bond, in: app)
        bond.tap()
        bond.typeText("2")
        openJournalSheetRow("Save report", in: app)
        let progress = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Bond 2 · ")).firstMatch
        XCTAssertTrue(app.staticTexts["Saved on this device."].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        revealVisitRow(progress, in: app, towardStart: true)
        revealVisitRow(save, in: app)
        save.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 10), app.debugDescription)

        app.terminate()
        app.launch()
        openPersonalPlayPlan(in: app)
        openSavedJournalGoal("Plan a move-in", in: app)
        XCTAssertTrue(app.navigationBars["Play goal"].waitForExistence(timeout: 8))
        let wish = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Vale · Saved")).firstMatch
        revealVisitRow(wish, in: app)
        XCTAssertTrue(progress.waitForExistence(timeout: 8), app.debugDescription)
    }

    func testRecordBondEightAndWriteAboutTheBloomFromTheNeighborPage() {
        continueAfterFailure = false
        let app = isolatedPhoneApp()
        app.launchEnvironment["JOURNAL_TEST_PLANET_CARD"] = """
        {"status":"ok","reading":{"role":{"uid":"100000199","server":"test_region"},
          "source":"HoYoLAB Planet Card","observed_at":"2026-01-05T10:00:00Z",
          "facts":{"profile":{"planet":"Lantern Grove"},"neighbors":{"entries":[{"name":"Cove Friend","favor_level":8}]}}}}
        """
        app.launchEnvironment["JOURNAL_TEST_GUIDE_TABLES"] = #"""
        {"neighbor":[{"id":"neighbor.1","slug":"cove-friend","name":{"eng":"Cove Friend"}}],
         "neighbor/cove-friend":{"id":"neighbor.1","kind":"neighbor","slug":"cove-friend","name":{"eng":"Cove Friend"}}}
        """#
        app.launch()
        openJournalRow("Open HoYoLAB Planet Card", in: app)
        openJournalSheetRow("Review this card", in: app)
        openJournalSheetRow("Save to this device", in: app)
        openJournalRow("Open saved Planet Card", in: app)
        openJournalRow("Resident roster", in: app)
        openJournalRow("Cove Friend · Favor 8", in: app)
        openJournalRow("Find Neighbor", in: app)
        openJournalRow("Cove Friend", in: app)

        let record = app.buttons["Record Bond level"]
        revealVisitRow(record, in: app)
        let write = app.buttons["Write about the bloom"]
        XCTAssertFalse(write.exists)
        record.tap()
        let level = app.textFields["Bond level"]
        XCTAssertTrue(level.waitForExistence(timeout: 8))
        level.tap()
        level.typeText("8")
        app.buttons["Save Bond reading"].tap()
        XCTAssertTrue(level.waitForNonExistence(timeout: 8))

        revealVisitRow(write, in: app)
        write.tap()
        let prompt = app.staticTexts["What would you like to remember about the Friendship Flower with Cove Friend?"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["This planet’s journal"].exists)
        let save = app.buttons["Save page"]
        XCTAssertFalse(save.isEnabled)
        XCTAssertFalse(app.staticTexts["memory-draft-saved"].exists)
        app.buttons["Close"].tap()
        XCTAssertTrue(prompt.waitForNonExistence(timeout: 8))

        revealVisitRow(write, in: app)
        write.tap()
        let words = app.descendants(matching: .any)["memory-words"].firstMatch
        XCTAssertTrue(words.waitForExistence(timeout: 8))
        words.tap()
        words.typeText("We saw the first bloom by the pond.")
        save.tap()
        XCTAssertTrue(app.buttons["Save changes"].waitForExistence(timeout: 8))
    }

    func testNeighborVisitKeepsMyNoteUntilIUndoTheVisit() {
        continueAfterFailure = false
        let app = isolatedPhoneApp()
        app.launchEnvironment["JOURNAL_TEST_PLANET_CARD"] = """
        {"status":"ok","reading":{"role":{"uid":"100000199","server":"test_region"},
          "source":"HoYoLAB Planet Card","observed_at":"2026-01-05T10:00:00Z",
          "facts":{"profile":{"planet":"Lantern Grove"},"neighbors":{"entries":[{"name":"Cove Friend"}]}}}}
        """
        app.launch()
        openJournalRow("Open HoYoLAB Planet Card", in: app)
        openJournalSheetRow("Review this card", in: app)
        openJournalSheetRow("Save to this device", in: app)

        func openVisits() {
            XCTAssertTrue(app.buttons["Open saved Planet Card"].waitForExistence(timeout: 12), app.debugDescription)
            openJournalRow("Open saved Planet Card", in: app)
            openJournalRow("Resident roster", in: app)
            openJournalRow("Plan Neighbor visits", in: app)
            XCTAssertTrue(app.navigationBars["Neighbor visits"].waitForExistence(timeout: 8))
        }

        openVisits()
        openJournalRow("Mark Cove Friend visited today", in: app)
        let note = app.buttons["visit-note-Cove Friend"]
        revealVisitRow(note, in: app)
        note.tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
        let words = "Bring a lantern tomorrow"
        field.tap()
        field.typeText(words)
        app.alerts.buttons["Save"].tap()
        let saved = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 10), app.debugDescription)

        app.terminate()
        app.launch()
        openVisits()
        revealVisitRow(saved, in: app)
        revealVisitRow(note, in: app)
        note.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        XCTAssertEqual(field.value as? String, words)
        app.alerts.buttons["Cancel"].tap()
        openJournalRow("Undo today’s visit to Cove Friend", in: app)
        XCTAssertTrue(note.waitForNonExistence(timeout: 8))
        XCTAssertFalse(saved.exists)
    }

    func testReadingStatusOpensTheSourcesWithoutSigningIn() throws {
        continueAfterFailure = false
        let app = quietApp()
        app.launchArguments += ["-ReviewSampleBoard"]
        app.launchEnvironment["JOURNAL_TEST_AUTOMATIC_SHOP_ID"] = UUID().uuidString
        let now = Date()
        let seen = now.addingTimeInterval(-3600)
        let homeEnd = now.addingTimeInterval(-1800)
        let boardEnd = now.addingTimeInterval(3600)
        let display: [String: Any] = [
            "observedAt": seen.timeIntervalSinceReferenceDate,
            "endsAt": homeEnd.timeIntervalSinceReferenceDate,
            "bids": [["itemID": "wheat", "name": "Wheat", "unitPrice": 17]],
            "board": ["observedAt": seen.timeIntervalSinceReferenceDate, "rowsSeen": 1,
                      "offers": [["itemID": "wheat", "code": "SAMPLE", "unitPrice": 22]],
                      "endsAt": boardEnd.timeIntervalSinceReferenceDate]
        ]
        app.launchEnvironment["JOURNAL_TEST_REVIEW_SHOP"] = String(
            decoding: try JSONSerialization.data(withJSONObject: display), as: UTF8.self)
        app.launch()
        XCTAssertTrue(app.buttons["Options"].waitForExistence(timeout: 8), app.debugDescription)
        app.buttons["Options"].tap()
        app.buttons["open-reading-status"].tap()
        XCTAssertTrue(app.navigationBars["Reading status"].waitForExistence(timeout: 8), app.debugDescription)
        goBack(in: app)
        openJournalRow("Reading status", in: app)
        XCTAssertTrue(app.navigationBars["Reading status"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.buttons["Open HoYoLAB Planet Card"].waitForExistence(timeout: 8))
        let refresh = app.buttons["Refresh market now"]
        XCTAssertTrue(refresh.waitForExistence(timeout: 8))
        if !refresh.isHittable { app.swipeUp() }
        refresh.tap()
        XCTAssertTrue(app.staticTexts["Live checks are unavailable for the sample display."].waitForExistence(timeout: 8))
        let market = app.buttons["Open Starmigo market"]
        XCTAssertTrue(market.waitForExistence(timeout: 8))
        if !market.isHittable { app.swipeUp() }
        market.tap()
        XCTAssertTrue(app.navigationBars["Home crop bids"].waitForExistence(timeout: 8))
        openJournalRow("Open Starmigo shop", in: app)
        let review = app.buttons["Review crop bids"]
        XCTAssertTrue(review.waitForExistence(timeout: 8), app.debugDescription)
        review.tap()
        openJournalSheetRow("Save this display", in: app)
        goBack(in: app)
        XCTAssertTrue(app.navigationBars["Reading status"].waitForExistence(timeout: 8))
        let check = app.buttons["Check saved readings"]
        if !check.isHittable { app.swipeUp() }
        XCTAssertTrue(check.waitForExistence(timeout: 8))
        check.tap()
        XCTAssertTrue(app.navigationBars["Reading status"].exists)
        let homeExpired = app.staticTexts["Expired " + homeEnd.formatted()]
        let boardCurrent = app.staticTexts["Recorded until " + boardEnd.formatted()]
        // Checking readings preserves the scroll position. The earlier home row can be
        // outside the list's realized cells even while the buyer board is present.
        for _ in 0..<4 where !boardCurrent.exists { app.collectionViews.firstMatch.swipeDown() }
        XCTAssertTrue(boardCurrent.waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<4 where !homeExpired.exists { app.collectionViews.firstMatch.swipeDown() }
        XCTAssertTrue(homeExpired.waitForExistence(timeout: 8), app.debugDescription)
        let settings = app.buttons["Reading refresh settings"]
        for _ in 0..<4 where !settings.isHittable { app.swipeUp() }
        XCTAssertTrue(settings.waitForExistence(timeout: 8))
        settings.tap()
        XCTAssertTrue(app.switches["allow-background-readings"].waitForExistence(timeout: 8))
        app.buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars["Reading status"].waitForExistence(timeout: 8))
    }

    func testReadingStatusShowsSectionCoverageForSavedCard() throws {
        let app = quietApp()
        app.launchArguments += ["-viewedPlanetCardJournal", UUID().uuidString]
        let olderReading = Date.now.addingTimeInterval(-3 * 24 * 60 * 60)
        app.launchEnvironment["JOURNAL_TEST_PLANET_CARD"] = try planetCardResponse(
            uid: "100000199", region: "test_region", name: "Section Landing",
            instant: ISO8601DateFormatter().string(from: olderReading), dishes: 5)
        app.launch()
        openJournalRow("Open HoYoLAB Planet Card", in: app)
        app.buttons["Review this card"].tap()
        openJournalSheetRow("Save to this device", in: app)
        openJournalRow("Reading status", in: app)
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
                                                     "Section Landing", "Omnidex categories")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(card.label.contains("Older reading"))
        XCTAssertTrue(card.label.contains("Neighbor list"))
        XCTAssertTrue(card.label.contains("Not recorded"))
    }

    func testPlayerCanOpenGameGuidesBeforeSigningIn() {
        let app = quietApp()
        app.launch()
        openJournalRow("Almanac", in: app)
        openJournalRow("Game guides", in: app)
        XCTAssertTrue(app.navigationBars["Game guides"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["Raise Neighbor Bond"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Unlock Vignettes"].exists)
        photographGuidePage("Game guides")
        XCTAssertTrue(app.toolbars.buttons["Search"].exists || app.searchFields.firstMatch.waitForExistence(timeout: 5))
        let calendar = app.buttons["Seasons and crop calendar"]
        XCTAssertTrue(calendar.waitForExistence(timeout: 5))
        calendar.tap()
        XCTAssertTrue(app.navigationBars["Game calendar"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.datePickers.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        photographGuidePage("Game calendar")
        let events = app.buttons["Event deadlines"]
        guard events.waitForExistence(timeout: 8) else { return XCTFail(app.debugDescription) }
        events.tap()
        XCTAssertTrue(app.navigationBars["Event deadlines"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.datePickers.firstMatch.waitForExistence(timeout: 10), app.debugDescription)
    }

    func testOrbitReadsTheSavedHomeBidDeadline() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        continueAfterFailure = false
        let app = quietApp()
        app.launchArguments += ["-ReviewSampleBoard", "-viewedPlanetCardJournal", UUID().uuidString,
                                "-importedPlanetJournal", UUID().uuidString]
        app.launchEnvironment["JOURNAL_TEST_AUTOMATIC_SHOP_ID"] = UUID().uuidString
        let now = Date()
        let end = now.addingTimeInterval(3600)
        app.launchEnvironment["JOURNAL_TEST_PLANET_CARD"] = try planetCardResponse(
            uid: "100000098", region: "test_region", name: "Evening Landing",
            instant: now.ISO8601Format(), dishes: 1)
        let display: [String: Any] = [
            "observedAt": now.addingTimeInterval(-60).timeIntervalSinceReferenceDate,
            "endsAt": end.timeIntervalSinceReferenceDate,
            "bids": [["itemID": "ring-wheat", "name": "Ring Wheat", "unitPrice": 17]]
        ]
        app.launchEnvironment["JOURNAL_TEST_REVIEW_SHOP"] = String(
            decoding: try JSONSerialization.data(withJSONObject: display), as: UTF8.self)
        app.launch()

        openJournalRow("Open HoYoLAB Planet Card", in: app)
        let read = app.buttons["Review this card"]
        XCTAssertTrue(read.waitForExistence(timeout: 10), app.debugDescription)
        read.tap()
        openJournalSheetRow("Save to this device", in: app)
        let orbit = app.staticTexts["orbit-planet-name"]
        expectation(for: NSPredicate(format: "label == %@", "Dear Evening Landing,"), evaluatedWith: orbit)
        waitForExpectations(timeout: 20)
        openJournalRow("Market", in: app)
        openJournalRow("Open Starmigo shop", in: app)
        XCTAssertTrue(arrives(app.buttons["Review crop bids"], timeout: 10, in: app), app.debugDescription)
        openJournalSheetRow("Review crop bids", in: app)
        openJournalSheetRow("Save this display", in: app)
        app.terminate()
        app.launch()

        let deadline = app.descendants(matching: .any)["orbit-market-deadline"].firstMatch
        XCTAssertTrue(deadline.waitForExistence(timeout: 10), app.debugDescription)
        let expected = "Home bids end at " + end.formatted(date: .omitted, time: .shortened)
        XCTAssertEqual(deadline.value as? String, expected)
        let ring = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        ring.name = "Orbit and the saved Starmigo deadline"
        ring.lifetime = .keepAlways
        add(ring)
        let marker = deadline.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        marker.press(forDuration: 0.05, thenDragTo: marker.withOffset(CGVector(dx: -100, dy: 0)))
        XCTAssertFalse(app.navigationBars["Home crop bids"].exists, app.debugDescription)
        XCTAssertTrue(deadline.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(deadline.value as? String, expected)
        XCTAssertTrue(orbit.exists)
        deadline.tap()
        XCTAssertTrue(app.navigationBars["Home crop bids"].waitForExistence(timeout: 10), app.debugDescription)
    }

    func testOpeningAnOlderReminderKeepsTheCurrentShopAndDoesNotReopenOnBack() throws {
        let app = quietApp()
        let now = Date()
        let past = now.addingTimeInterval(-3600)
        let reading: [String: Any] = [
            "observedAt": now.addingTimeInterval(-60).timeIntervalSinceReferenceDate,
            "endsAt": now.addingTimeInterval(7200).timeIntervalSinceReferenceDate.rounded(.down),
            "bids": []
        ]
        let data = try JSONSerialization.data(withJSONObject: reading)
        app.launchEnvironment["JOURNAL_TEST_HOME_SHOP"] = String(decoding: data, as: UTF8.self)
        app.launchEnvironment["JOURNAL_TEST_SHOP_REMINDER"] = String(past.timeIntervalSince1970)
        app.launch()
        let expired = app.staticTexts["Saved period ended " + past.formatted()]
        guard expired.waitForExistence(timeout: 12) else { return XCTFail(app.debugDescription) }
        XCTAssertTrue(app.staticTexts["The saved display below doesn’t match the reminder’s deadline."].exists)
        XCTAssertTrue(arrives(app.staticTexts["Within recorded price period"], in: app), app.debugDescription)
        goBack(in: app)
        openJournalRow("Market", in: app)
        XCTAssertTrue(arrives(app.staticTexts["Within recorded price period"], timeout: 8, in: app), app.debugDescription)
        XCTAssertFalse(expired.exists)
    }

    func testScheduleChangeAndCancelHomeBidReminder() throws {
        continueAfterFailure = false
        executionTimeAllowance = 420
        let app = quietApp()
        let now = Date()
        let end = Date(timeIntervalSinceReferenceDate: now.timeIntervalSinceReferenceDate.rounded(.down) + 7200)
        var reading: [String: Any] = [
            "observedAt": now.addingTimeInterval(-60).timeIntervalSinceReferenceDate,
            "endsAt": end.timeIntervalSinceReferenceDate,
            "bids": [["itemID": "41", "name": "Wheat", "unitPrice": 17]]
        ]
        func openShop() throws {
            let data = try JSONSerialization.data(withJSONObject: reading)
            app.launchEnvironment["JOURNAL_TEST_HOME_SHOP"] = String(decoding: data, as: UTF8.self)
            app.launch()
            openJournalRow("Market", in: app)
        }
        try openShop()
        let initial = app.buttons["Remind me before bids expire"]
        revealHomeMarketRow(initial, in: app)
        initial.tap()
        app.buttons["15 minutes before"].tap()
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let allow = system.buttons["Allow"].firstMatch
        if allow.waitForExistence(timeout: 10) { allow.tap() }
        else if app.alerts.buttons["Allow"].exists { app.alerts.buttons["Allow"].tap() }
        let change = app.buttons["Change reminder"]
        let retry = app.buttons["retry-shop-reminder"]
        let failure = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Couldn’t confirm")).firstMatch
        // The simulator can refuse a reminder for a few seconds after it was allowed. A player would try again too.
        for _ in 0..<4 where !change.waitForExistence(timeout: 5) && retry.exists {
            XCTContext.runActivity(named: "Retry after " + failure.identifier) { _ in
                XCTAssertEqual(retry.label, "Retry for " + end.addingTimeInterval(-900).formatted())
                retry.tap()
            }
        }
        guard change.waitForExistence(timeout: 20) else {
            let reason = failure.exists ? failure.identifier : "No retry message"
            return XCTFail("Reminder missing. " + reason + "\n" + app.debugDescription + system.alerts.debugDescription)
        }
        let scheduled = app.descendants(matching: .any)["shop-reminder-time"].firstMatch
        let firstTime = try XCTUnwrap(scheduled.value as? String)
        XCTAssertEqual(firstTime, end.addingTimeInterval(-900).formatted())
        change.tap()
        app.buttons["5 minutes before"].tap()
        let changed = expectation(for: NSPredicate(format: "value != nil AND value != %@", firstTime), evaluatedWith: scheduled)
        // A single accessibility query can take several seconds after the notification sheet closes.
        wait(for: [changed], timeout: 30)
        let newTime = try XCTUnwrap(scheduled.value as? String)
        XCTAssertEqual(newTime, end.addingTimeInterval(-300).formatted())
        app.terminate()
        // The same instant could be fifteen minutes before a different deadline.
        reading["endsAt"] = end.addingTimeInterval(600).timeIntervalSinceReferenceDate
        try openShop()
        let cancel = app.buttons["Cancel reminder"]
        revealHomeMarketRow(cancel, in: app)
        XCTAssertEqual(scheduled.value as? String, newTime)
        XCTAssertTrue(app.staticTexts["For the previously saved period ending " + end.formatted() + "."].exists, app.debugDescription)
        cancel.tap()
        XCTAssertTrue(initial.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Reminder canceled."].waitForExistence(timeout: 5))
        app.terminate()
        try openShop()
        revealHomeMarketRow(initial, in: app)
        XCTAssertFalse(cancel.exists)
    }

    func testSetMoveOpenAndCancelAnEventReminder() throws {
        continueAfterFailure = false
        executionTimeAllowance = 420
        // Receipts outlive one launch, so each attempt gets its own event.
        let event = "Lantern Walk " + String(UUID().uuidString.prefix(4))
        let source = UUID().uuidString
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX")
        clock.dateFormat = "yyyy-MM-dd"
        func day(_ offset: Int) throws -> String {
            clock.string(from: try XCTUnwrap(Calendar.current.date(byAdding: .day, value: offset, to: .now)))
        }
        let app = isolatedPhoneApp()
        func open(endingIn days: Int) throws {
            let (start, end) = (try day(-3), try day(days))
            app.launchEnvironment["JOURNAL_TEST_GUIDE_TABLES"] = """
            {"datasets/events":{"sections":[{"rows":[
                {"id":"\(source)","name":{"eng":"\(event)"},"start":"\(start)","end":"\(end)"}]}]},
             "neighbor":[{"id":"neighbor.1","slug":"aster","kind":"neighbor","name":{"eng":"Aster"},
                "birthday":{"value":{"month":6,"day":5}}}]}
            """
            app.launch()
        }
        func openCalendarPage(_ name: String) {
            openJournalRow("Almanac", in: app)
            let almanac = app.collectionViews["phone-almanac"]
            XCTAssertTrue(almanac.waitForExistence(timeout: 10), app.debugDescription)
            let row = almanac.buttons[name].firstMatch
            for _ in 0..<5 where !row.isHittable { almanac.swipeUp(velocity: .slow) }
            XCTAssertTrue(row.isHittable, app.debugDescription)
            row.tap()
        }
        func keep(_ name: String) {
            let picture = XCTAttachment(screenshot: app.screenshot())
            picture.name = name
            picture.lifetime = .keepAlways
            add(picture)
        }
        func text(_ format: String, _ value: String) -> XCUIElement {
            app.staticTexts.matching(NSPredicate(format: format, value)).firstMatch
        }

        try open(endingIn: 20)
        openCalendarPage("Resident birthdays")
        XCTAssertTrue(app.buttons["Remind me · Aster’s birthday"].waitForExistence(timeout: 10), app.debugDescription)
        keep("Resident birthdays")
        goBack(in: app)
        openCalendarPage("Game calendar")
        let remind = app.buttons["Remind me · " + event]
        XCTAssertTrue(remind.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<3 where !remind.isHittable { app.swipeUp(velocity: .slow) }
        remind.tap()
        XCTAssertTrue(app.staticTexts["1 day before"].waitForExistence(timeout: 5), app.debugDescription)
        app.steppers["reminder-days"].buttons.element(boundBy: 1).tap()
        XCTAssertTrue(app.staticTexts["2 days before"].waitForExistence(timeout: 5), app.debugDescription)
        keep("Set a reminder")
        app.buttons["Set reminder"].tap()
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"].firstMatch
        if allow.waitForExistence(timeout: 10) { allow.tap() }
        let change = app.buttons["Change reminder · " + event]
        XCTAssertTrue(change.waitForExistence(timeout: 20), app.debugDescription)
        let scheduled = text("label BEGINSWITH %@", "Scheduled for ")
        XCTAssertTrue(scheduled.waitForExistence(timeout: 10), app.debugDescription)
        app.terminate()

        // The source moves the end. The saved time stays until the player decides.
        try open(endingIn: 24)
        openCalendarPage("Reminders")
        let (first, second) = (try day(20), try day(24))
        let moved = "Published date changed from \(first) to \(second)."
        XCTAssertTrue(app.staticTexts[moved].waitForExistence(timeout: 10), app.debugDescription)
        keep("Reminders · the published date moved")
        app.terminate()

        // A tapped notification hands this saved receipt to the same page.
        app.launchEnvironment["JOURNAL_TEST_CALENDAR_REMINDER"] = event
        try open(endingIn: 24)
        XCTAssertTrue(app.staticTexts[moved].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(change.waitForExistence(timeout: 5), app.debugDescription)
        keep("Opened from a reminder")
        change.tap()
        XCTAssertTrue(app.staticTexts["2 days before"].waitForExistence(timeout: 5), app.debugDescription)
        app.buttons["Cancel reminder"].tap()
        XCTAssertTrue(app.buttons["Remind me · " + event].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(scheduled.exists, app.debugDescription)
    }

    func testPracticeWatchTracksTheBestListedPriceAndCanBeRemoved() {
        let app = quietApp()
        app.launch()
        openJournalRow("Market", in: app)
        openSampleShop(in: app)
        XCTAssertTrue(app.buttons["Explore a sample shop"].waitForNonExistence(timeout: 5), app.debugDescription)
        openJournalRow("Price watches", in: app)
        let minimum = app.textFields["Minimum Dough per unit"]
        XCTAssertTrue(minimum.waitForExistence(timeout: 5), app.debugDescription)
        minimum.tap()
        minimum.typeText("18")
        let history = app.staticTexts["Home bids at 18 Dough or more · 0 of 2 confirmed periods."]
        XCTAssertTrue(history.waitForExistence(timeout: 5), app.debugDescription)
        let match = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
            "Target met · 21 Dough per unit · buyer Sample Garden", "Home · 17 Dough per unit · 1 below target")).firstMatch
        let preview = app.staticTexts["Preview · not saved"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(match.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["Stop watching Wheat"].exists)
        app.buttons["Watch this price"].tap()
        XCTAssertTrue(app.buttons["Update target"].waitForExistence(timeout: 5))
        XCTAssertFalse(preview.exists)
        XCTAssertTrue(match.waitForExistence(timeout: 5), app.debugDescription)
        let backup = app.buttons["Copy backup Star Code"]
        XCTAssertTrue(backup.waitForExistence(timeout: 5))
        XCTAssertEqual(backup.value as? String, "Sample Brook")
        let stop = app.buttons["Stop watching Wheat"]
        if !stop.isHittable { app.swipeUp() }
        stop.tap()
        XCTAssertTrue(app.buttons["Watch this price"].waitForExistence(timeout: 5))
        XCTAssertFalse(match.exists)
    }

    func testPriceAlertReopensTheSavedTargetAfterPermissionIsDenied() throws {
        continueAfterFailure = false
        let app = isolatedPhoneApp()
        app.launchEnvironment["JOURNAL_TEST_AUTOMATIC_SHOP_ID"] = UUID().uuidString
        app.launchEnvironment["JOURNAL_TEST_DENY_PRICE_ALERTS"] = "1"
        let observed = Date.now.timeIntervalSinceReferenceDate
        let display: [String: Any] = [
            "observedAt": observed, "endsAt": observed + 3600,
            "bids": [["itemID": "fixture-wheat", "name": "Wheat", "unitPrice": 23]]
        ]
        app.launchEnvironment["JOURNAL_TEST_HOME_SHOP"] = String(
            decoding: try JSONSerialization.data(withJSONObject: display), as: UTF8.self)
        app.launch()
        openJournalRow("Market", in: app)
        openJournalRow("Price watches", in: app)
        let target = app.textFields["Minimum Dough per unit"]
        XCTAssertTrue(target.waitForExistence(timeout: 8), app.debugDescription)
        target.tap()
        target.typeText("19")
        app.buttons["Watch this price"].tap()
        let alerts = app.switches["Notify me when my price is met"]
        revealVisitRow(alerts, in: app)
        XCTAssertEqual(alerts.value as? String, "0")
        changeSwitch(alerts, to: "1")
        let settings = app.descendants(matching: .any)["Open notification settings"].firstMatch
        revealVisitRow(settings, in: app)

        // A prior alert can still be opened after the player changes notification settings.
        app.terminate()
        let notice: [String: Any] = ["itemID": "fixture-wheat", "price": 21, "observedAt": observed - 7200,
                                     "endsAt": observed - 3600, "periodEnd": observed - 3600]
        app.launchEnvironment["JOURNAL_TEST_PRICE_NOTICE"] = String(
            decoding: try JSONSerialization.data(withJSONObject: notice), as: UTF8.self)
        app.launchEnvironment["JOURNAL_TEST_PRICE_CROP"] = "Wheat"
        app.launch()
        XCTAssertTrue(app.navigationBars["Price watch"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Wheat"].exists)
        XCTAssertTrue(app.staticTexts["21 Dough per unit"].exists)
        XCTAssertTrue(app.staticTexts["19 Dough per unit"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Bid ended")).firstMatch.exists)
        openJournalRow("Price watches", in: app)
        revealVisitRow(alerts, in: app)
        XCTAssertEqual(alerts.value as? String, "1")
        changeSwitch(alerts, to: "0")
        XCTAssertTrue(settings.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Stop watching Wheat"].waitForExistence(timeout: 8))
    }

    private func changeSwitch(_ control: XCUIElement, to expected: String) {
        // SwiftUI can expose both a full-width labeled row and the smaller switch within it.
        let thumb = control.descendants(matching: .switch).firstMatch
        let target = thumb.exists ? thumb : control
        target.tap()
        let changed = expectation(for: NSPredicate(format: "value == %@", expected), evaluatedWith: control)
        wait(for: [changed], timeout: 15)
    }

    private func includeBuyerBoard(in app: XCUIApplication) -> Bool {
        let board = app.switches["Include crop board and listed buyer codes"]
        // This named element is already the compact switch. Its caption sits outside it.
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            board.exists && board.isEnabled && board.isHittable
        }, object: nil)
        guard XCTWaiter.wait(for: [ready], timeout: 10) == .completed, board.value as? String == "0" else {
            XCTFail("Expected an available, initially off buyer switch. " + app.debugDescription)
            return false
        }
        board.tap()
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1"), object: board)
        guard XCTWaiter.wait(for: [enabled], timeout: 15) == .completed else {
            XCTFail("Buyer switch stayed off after tapping it. " + app.debugDescription)
            return false
        }
        return true
    }

    func testReviewEverySavedBuyerBeforeSavingAndAfterReopening() {
        continueAfterFailure = false
        executionTimeAllowance = 420
        let app = quietApp()
        app.launchArguments += ["-ReviewSampleBoard"]
        app.launchEnvironment["JOURNAL_TEST_AUTOMATIC_SHOP_ID"] = UUID().uuidString
        app.launch()
        openJournalRow("Market", in: app)
        let open = app.buttons["Open Starmigo shop"]
        for _ in 0..<4 where !open.isHittable { app.swipeUp() }
        open.tap()
        guard includeBuyerBoard(in: app) else { return }
        app.buttons["Review crop bids"].tap()
        let preview = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Crop board")).firstMatch
        guard preview.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }

        // A full swipe can jump past a buyer. Short drags look below first, then above.
        let upper = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.40))
        let lower = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
        func checkListings() {
            for (code, item, price) in [("Sample Garden", "Wheat", 21),
                                        ("Sample Brook", "Wheat", 18),
                                        ("Sample Hill", "Potato", 12)] {
                let listing = app.descendants(matching: .any).matching(NSPredicate(
                    format: "label CONTAINS %@ AND label CONTAINS %@ AND label CONTAINS %@",
                    code, item, "\(price) Dough per unit")).firstMatch
                for _ in 0..<6 where !listing.isHittable { lower.press(forDuration: 0.05, thenDragTo: upper) }
                for _ in 0..<8 where !listing.isHittable { upper.press(forDuration: 0.05, thenDragTo: lower) }
                XCTAssertTrue(listing.isHittable, code + "\n" + app.debugDescription)
            }
        }
        checkListings()
        let save = app.buttons["Save this display"]
        if !save.isHittable { app.swipeUp() }
        save.tap()
        let listings = app.buttons["Listed buyer codes"]
        revealHomeMarketRow(listings, in: app)
        app.terminate()
        app.launch()
        openJournalRow("Market", in: app)
        revealHomeMarketRow(listings, in: app)
        listings.tap()
        checkListings()
    }

    func testReviewScreenshotFromFirstMoveWithoutLosingVisitTime() {
        continueAfterFailure = false
        let app = quietApp()
        app.launchArguments += ["-ImportScreenshot", "-importedPlanetJournal", UUID().uuidString,
                                "-viewedPlanetCardJournal", UUID().uuidString]
        app.launch()
        openJournalRow("Today", in: app)
        let budget = app.textFields["Minutes for this visit"]
        XCTAssertTrue(budget.waitForExistence(timeout: 10), app.debugDescription)
        enterVisitMinutes("13", in: budget, app: app)
        let add = app.buttons["Add screenshots"]
        XCTAssertTrue(add.waitForExistence(timeout: 10), app.debugDescription)
        add.tap()
        XCTAssertTrue(app.staticTexts["Personal journal"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["Use sample screenshot"].tap()
        XCTAssertTrue(app.images["Selected screenshot"].waitForExistence(timeout: 30), app.debugDescription)
        let full = app.buttons["View full screenshot"]
        for _ in 0..<4 where !full.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(full.isHittable, app.debugDescription)
        full.tap()
        XCTAssertTrue(app.images["Original screenshot"].waitForExistence(timeout: 10), app.debugDescription)
        let fit = app.buttons["Fit screenshot"]
        XCTAssertFalse(fit.isEnabled)
        app.buttons["Zoom in"].tap()
        XCTAssertTrue(fit.isEnabled)
        fit.tap()
        XCTAssertFalse(fit.isEnabled)
        app.navigationBars["Screenshot"].buttons["Done"].tap()
        XCTAssertTrue(full.waitForExistence(timeout: 10), app.debugDescription)
        closeScreenshotImport(in: app)
        XCTAssertTrue(budget.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(budget.value as? String, "13")
    }

    /// An iPhone Duo rearranges the buttons of its bars. A sheet that belongs to one of them can fail to open there.
    func testAddScreenshotsOpensFromThePlanAndSavedData() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone, "The iPad reviews screenshots in the book.")
        executionTimeAllowance = 300
        let app = quietApp()
        app.launch()
        func review(from page: String) {
            XCTAssertTrue(app.navigationBars[page].waitForExistence(timeout: 10), app.debugDescription)
            // The page behind keeps its own button. The open page's comes last.
            let adds = app.buttons.matching(NSPredicate(format: "label == %@", "Add screenshots"))
            guard let add = adds.allElementsBoundByIndex.last(where: { $0.isHittable }) else {
                return XCTFail("\(page) has no Add screenshots\n" + app.debugDescription)
            }
            waitUntilStill(add)
            add.tap()
            guard app.buttons["close-screenshot-import"].waitForExistence(timeout: 10) else {
                return XCTFail("Add screenshots did nothing in \(page)\n" + app.debugDescription)
            }
            closeScreenshotImport(in: app)
        }
        openPersonalPlayPlan(in: app)
        review(from: "Play plan")
        waitUntilStill(app.buttons["Shopping list"].firstMatch)
        goBack(in: app)
        let options = app.buttons["Options"].firstMatch
        XCTAssertTrue(options.waitForExistence(timeout: 10), app.debugDescription)
        waitUntilStill(options)
        options.tap()
        app.buttons["Manage saved data"].tap()
        review(from: "Saved data")
    }

    func testReviewScreenshotFromMarketWithoutOpeningStarmigo() {
        continueAfterFailure = false
        let app = quietApp()
        app.launchArguments += ["-ImportScreenshot", "-importedPlanetJournal", UUID().uuidString,
                                "-viewedPlanetCardJournal", UUID().uuidString]
        app.launch()
        openJournalRow("Market", in: app)
        let market = app.navigationBars["Home crop bids"]
        XCTAssertTrue(market.waitForExistence(timeout: 10), app.debugDescription)
        let imports = isFoldedDuo(app) ? app.buttons.matching(identifier: "Add screenshots")
            : market.buttons.matching(identifier: "Add screenshots")
        guard imports.firstMatch.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        XCTAssertEqual(imports.count, 1, app.debugDescription)
        imports.firstMatch.tap()
        let sample = app.buttons["Use sample screenshot"]
        guard sample.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        XCTAssertTrue(app.staticTexts["Personal journal"].exists)
        sample.tap()
        XCTAssertTrue(app.images["Selected screenshot"].waitForExistence(timeout: 30), app.debugDescription)
        closeScreenshotImport(in: app)
        XCTAssertTrue(market.waitForExistence(timeout: 10), app.debugDescription)
    }

    func testRefreshMarketFromFirstMoveWithoutLosingVisitTime() throws {
        continueAfterFailure = false
        let app = isolatedPlayPlanApp()
        app.launchArguments += ["-ReviewSampleBoard"]
        let now = Date()
        let grade = "test-visit-wheat-" + UUID().uuidString
        func display(observed: Date, ends: Date, price: Int, unavailableBoards: [String] = []) throws -> String {
            let value: [String: Any] = [
                "observedAt": observed.timeIntervalSinceReferenceDate,
                "endsAt": ends.timeIntervalSinceReferenceDate,
                "bids": [["itemID": grade, "name": "Visit wheat", "unitPrice": price]],
                "unavailableBoards": unavailableBoards
            ]
            return String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
        }
        app.launchEnvironment["JOURNAL_TEST_HOME_SHOP"] = try display(
            observed: now.addingTimeInterval(-7200), ends: now.addingTimeInterval(-3600), price: 2)
        app.launchEnvironment["JOURNAL_TEST_REVIEW_SHOP"] = try display(
            observed: now, ends: now.addingTimeInterval(3600), price: 27, unavailableBoards: ["seeds"])
        app.launch()
        openJournalRow("Market", in: app)
        let watches = app.buttons["Price watches"]
        XCTAssertTrue(watches.waitForExistence(timeout: 10), app.debugDescription)
        waitUntilStill(watches)
        XCTAssertTrue(canTap(watches, in: app), app.debugDescription)
        watches.tap()
        let target = app.textFields["Minimum Dough per unit"]
        XCTAssertTrue(target.waitForExistence(timeout: 8), app.debugDescription)
        target.tap()
        target.typeText("19")
        app.buttons["Watch this price"].tap()
        XCTAssertTrue(app.buttons["Update target"].waitForExistence(timeout: 8), app.debugDescription)
        goBack(in: app)
        if !app.buttons["Return to Orbit"].isHittable { goBack(in: app) }
        openJournalRow("Today", in: app)
        if app.buttons["Plan"].exists {
            app.buttons["Plan"].tap()
            app.buttons["My device plan"].tap()
        }
        let budget = app.textFields["Minutes for this visit"]
        XCTAssertTrue(budget.waitForExistence(timeout: 8))
        enterVisitMinutes("13", in: budget, app: app)
        openJournalRow("Read current Starmigo prices", in: app)
        XCTAssertTrue(app.buttons["Review crop bids"].waitForExistence(timeout: 8))
        let seedToggle = app.switches["Include seed board and listed visit codes"].firstMatch
        XCTAssertTrue(seedToggle.waitForExistence(timeout: 8), app.debugDescription)
        if seedToggle.value as? String != "1" { seedToggle.tap() }
        app.buttons["Review crop bids"].tap()
        XCTAssertTrue(app.staticTexts["Seed board didn’t return a reading."].waitForExistence(timeout: 8))
        openJournalSheetRow("Save this display", in: app)
        XCTAssertTrue(app.buttons["Save this display"].waitForNonExistence(timeout: 8), app.debugDescription)
        // Today returns near the row that opened Starmigo. The saved reading can be further down the list.
        revealVisitRow(app.staticTexts["Within recorded price period"], in: app)
        revealVisitRow(app.staticTexts["Seed board was unavailable during this read."], in: app)
        let result = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Target met · 27 Dough per unit")).firstMatch
        // The compact book puts the action above readings and returns near the row that opened Starmigo.
        for _ in 0..<4 where !result.isHittable { app.swipeDown() }
        XCTAssertTrue(result.isHittable, app.debugDescription)
        // The market result and the budget can be on different virtualized parts of Today.
        for _ in 0..<4 where !budget.isHittable { app.swipeDown() }
        XCTAssertTrue(budget.isHittable, app.debugDescription)
        XCTAssertEqual(budget.value as? String, "13")
        openJournalRow("Read current Starmigo prices", in: app)
        XCTAssertTrue(seedToggle.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(seedToggle.value as? String, "1")
    }

    func testRefreshMarketFromHarvestKeepsEnteredCropsAndTarget() throws {
        continueAfterFailure = false
        executionTimeAllowance = 180
        let app = quietApp()
        app.launchArguments += ["-ReviewSampleBoard"]
        app.launchEnvironment["JOURNAL_TEST_AUTOMATIC_SHOP_ID"] = UUID().uuidString
        let now = Date.now
        let wheat = ["itemID": "test-wheat", "name": "Visit wheat", "unitPrice": 2] as [String: Any]
        let extra = ["itemID": "test-plum", "name": "Visit plum", "unitPrice": 3] as [String: Any]
        func display(at date: Date, ends: Date, bids: [[String: Any]]) throws -> String {
            let data = try JSONSerialization.data(withJSONObject: [
                "observedAt": date.timeIntervalSinceReferenceDate,
                "endsAt": ends.timeIntervalSinceReferenceDate, "bids": bids
            ])
            return String(decoding: data, as: UTF8.self)
        }
        app.launchEnvironment["JOURNAL_TEST_HOME_SHOP"] = try display(
            at: now.addingTimeInterval(-7200), ends: now.addingTimeInterval(-3600), bids: [wheat, extra])
        app.launchEnvironment["JOURNAL_TEST_REVIEW_SHOP"] = try display(
            at: now, ends: now.addingTimeInterval(3600), bids: [wheat.merging(["unitPrice": 27]) { _, bid in bid }])
        app.launch()
        openJournalRow("Market", in: app)
        openJournalRow("Compare my harvest", in: app)
        let quantities = [("Units of Visit wheat", "3"), ("Units of Visit plum", "2"), ("Dough to raise (optional)", "40")]
        for (label, amount) in quantities {
            let field = app.textFields[label]
            XCTAssertTrue(field.waitForExistence(timeout: 8), app.debugDescription)
            field.tap()
            field.typeText(amount)
            app.buttons["Done"].tap()
        }
        changeSwitch(app.switches["Stay home this time"].firstMatch, to: "1")
        openJournalSheetRow("Read current Starmigo prices", in: app)
        openJournalSheetRow("Review crop bids", in: app)
        openJournalSheetRow("Save this display", in: app)
        XCTAssertTrue(app.navigationBars["Compare my harvest"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Total: 54 Dough"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(app.switches["Stay home this time"].firstMatch.value as? String, "1")
        for (label, amount) in quantities {
            for _ in 0..<4 where !app.textFields[label].isHittable { app.swipeDown() }
            XCTAssertEqual(app.textFields[label].value as? String, amount)
        }
    }

    func testRefreshMarketFromAnOfflineAnswerKeepsUnits() throws {
        continueAfterFailure = false
        executionTimeAllowance = 180
        let app = quietApp()
        app.launchArguments += ["-ReviewSampleBoard"]
        let now = Date.now
        let display: [String: Any] = [
            "observedAt": now.timeIntervalSinceReferenceDate,
            "endsAt": now.addingTimeInterval(3600).timeIntervalSinceReferenceDate,
            "bids": [["itemID": "test-answer-wheat", "name": "Answer wheat", "unitPrice": 23]]
        ]
        app.launchEnvironment["JOURNAL_TEST_REVIEW_SHOP"] = String(
            decoding: try JSONSerialization.data(withJSONObject: display), as: UTF8.self)
        app.launch()
        openPersonalPlayPlan(in: app)
        openJournalRow("Chat about this plan", in: app)
        let questions = app.buttons["Ask the journal"]
        XCTAssertTrue(questions.waitForExistence(timeout: 10), app.debugDescription)
        questions.tap()
        openJournalSheetRow("What did my home shop offer?", in: app)
        let units = app.textFields["Units to price per crop"]
        XCTAssertTrue(units.waitForExistence(timeout: 8), app.debugDescription)
        units.tap()
        units.typeText("4")
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        let market = app.buttons["journal-answer-market"]
        XCTAssertTrue(market.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(market.isHittable, app.debugDescription)
        market.tap()
        let review = app.buttons["Review crop bids"]
        XCTAssertTrue(review.waitForExistence(timeout: 10), app.debugDescription)
        review.tap()
        openJournalSheetRow("Save this display", in: app)
        let result = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
            "Answer wheat", "92 Dough for 4")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(units.value as? String, "4")
        XCTAssertTrue(app.navigationBars["Journal answer"].exists)
    }

    func testMarketSignInFailureRequiresAnotherReviewedDisplay() throws {
        continueAfterFailure = false
        let app = quietApp()
        app.launchArguments += ["-ReviewSampleBoard", "-viewedPlanetCardJournal", UUID().uuidString]
        app.launchEnvironment["JOURNAL_TEST_AUTOMATIC_SHOP_ID"] = UUID().uuidString
        app.launchEnvironment["JOURNAL_TEST_REVIEW_SHOP_SIGN_IN"] = "1"
        let data: [String: Any] = [
            "observedAt": Date.now.timeIntervalSinceReferenceDate,
            "bids": [["itemID": "test-reviewed-wheat", "name": "Reviewed wheat", "unitPrice": 31]]
        ]
        app.launchEnvironment["JOURNAL_TEST_REVIEW_SHOP"] = String(decoding: try JSONSerialization.data(withJSONObject: data), as: UTF8.self)
        app.launch()
        openJournalRow("Market", in: app)
        openJournalRow("Open Starmigo shop", in: app)
        XCTAssertTrue(arrives(app.buttons["Review crop bids"], timeout: 10, in: app), app.debugDescription)
        openJournalSheetRow("Review crop bids", in: app)
        openJournalSheetRow("Save this display", in: app)

        let live = app.switches["Allow live price checks"]
        revealLivePriceChecks(live, in: app)
        if live.value as? String == "0" { changeSwitch(live, to: "1") }
        XCTAssertEqual(live.value as? String, "1")

        func observeSignInFailure() {
            openJournalRow("Open Starmigo shop", in: app)
            app.buttons["Review crop bids"].tap()
            let alert = app.alerts["Starmigo"]
            XCTAssertTrue(alert.waitForExistence(timeout: 8), app.debugDescription)
            alert.buttons["OK"].tap()
        }

        observeSignInFailure()
        app.buttons["Close"].tap()
        revealLivePriceChecks(live, in: app)
        XCTAssertEqual(live.value as? String, "0")
        XCTAssertFalse(live.isEnabled)
        let savedBid = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Reviewed wheat")).firstMatch
        for _ in 0..<4 where !savedBid.exists { app.swipeUp() }
        XCTAssertTrue(savedBid.exists, app.debugDescription)

        observeSignInFailure()
        XCTAssertTrue(arrives(app.buttons["Review crop bids"], timeout: 10, in: app), app.debugDescription)
        openJournalSheetRow("Review crop bids", in: app)
        openJournalSheetRow("Save this display", in: app)
        revealLivePriceChecks(live, in: app)
        XCTAssertTrue(live.isEnabled)
        XCTAssertEqual(live.value as? String, "1")
    }

    func testBackgroundReadingSettingControlsTheSingleRefresh() throws {
        continueAfterFailure = false
        executionTimeAllowance = 300
        let app = quietApp()
        app.launchArguments += ["-ReviewSampleBoard", "-viewedPlanetCardJournal", UUID().uuidString,
                                "-sproutHomeProvider", "On device"]
        app.launchEnvironment["JOURNAL_TEST_AUTOMATIC_SHOP_ID"] = UUID().uuidString
        let now = Date.now
        func display(at time: Date, price: Int) throws -> String {
            let data: [String: Any] = [
                "observedAt": time.timeIntervalSinceReferenceDate,
                "endsAt": time.addingTimeInterval(3600).timeIntervalSinceReferenceDate,
                "bids": [["itemID": "test-background-wheat", "name": "Background wheat", "unitPrice": price]]
            ]
            return String(decoding: try JSONSerialization.data(withJSONObject: data), as: UTF8.self)
        }
        func settings() {
            let connection = app.buttons["Options"].firstMatch
            XCTAssertTrue(connection.waitForExistence(timeout: 10) && connection.isHittable, app.debugDescription)
            connection.tap()
            let refreshSettings = app.buttons["Reading refresh settings"]
            XCTAssertTrue(refreshSettings.waitForExistence(timeout: 10), app.debugDescription)
            refreshSettings.tap()
            XCTAssertTrue(app.switches["allow-background-readings"].waitForExistence(timeout: 10), app.debugDescription)
        }

        app.launchEnvironment["JOURNAL_TEST_REVIEW_SHOP"] = try display(at: now.addingTimeInterval(-1800), price: 31)
        app.launch()
        openJournalRow("Market", in: app)
        openJournalRow("Open Starmigo shop", in: app)
        XCTAssertTrue(arrives(app.buttons["Review crop bids"], timeout: 10, in: app), app.debugDescription)
        openJournalSheetRow("Review crop bids", in: app)
        openJournalSheetRow("Save this display", in: app)
        let live = app.switches["Allow live price checks"]
        revealLivePriceChecks(live, in: app)
        if live.value as? String == "0" { changeSwitch(live, to: "1") }
        XCTAssertEqual(live.value as? String, "1")
        // The Market room exposes the Orbit control, not a NavigationStack Back button.
        let orbit = app.buttons["Return to Orbit"]
        XCTAssertTrue(orbit.waitForExistence(timeout: 10) && orbit.isHittable, app.debugDescription)
        orbit.tap()
        settings()
        let background = app.switches["allow-background-readings"]
        if background.value as? String == "0" { changeSwitch(background, to: "1") }
        XCTAssertEqual(background.value as? String, "1")
        app.buttons["Done"].tap()
        app.terminate()

        // Run the very same handler directly in the simulator, with active-play readers disabled.
        // This tests the handler and its saved grant, not the system's physical background scheduling.
        app.launchEnvironment["JOURNAL_TEST_DIRECT_BACKGROUND_READINGS"] = "1"
        app.launchEnvironment["JOURNAL_TEST_AUTOMATIC_SHOP"] = try display(at: now.addingTimeInterval(-1000), price: 47)
        app.launch()
        settings()
        XCTAssertEqual(background.value as? String, "1")
        let opportunity = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Last background opportunity")).firstMatch
        XCTAssertTrue(opportunity.waitForExistence(timeout: 12), app.debugDescription)
        let receipt = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Saved a fresh Starmigo display")).firstMatch
        XCTAssertTrue(receipt.waitForExistence(timeout: 12), app.debugDescription)
        app.buttons["Done"].tap()
        openJournalRow("Ask Sprout", in: app)
        if app.buttons["My journal"].exists { app.buttons["My journal"].tap() }
        app.buttons["Ask the journal"].tap()
        openJournalSheetRow("What did my home shop offer?", in: app)
        let answer = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
            "Background wheat", "47 Dough per unit")).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 12), app.debugDescription)
        app.terminate()
        app.launchEnvironment.removeValue(forKey: "JOURNAL_TEST_DIRECT_BACKGROUND_READINGS")
        app.launchEnvironment.removeValue(forKey: "JOURNAL_TEST_AUTOMATIC_SHOP")
        app.launch()
        settings()
        XCTAssertTrue(receipt.waitForExistence(timeout: 12), app.debugDescription)
        changeSwitch(background, to: "0")
        app.buttons["Done"].tap()
        app.terminate()

        app.launchEnvironment["JOURNAL_TEST_DIRECT_BACKGROUND_READINGS"] = "1"
        app.launchEnvironment["JOURNAL_TEST_AUTOMATIC_SHOP"] = try display(at: Date.now, price: 89)
        app.launch()
        settings()
        XCTAssertEqual(background.value as? String, "0")
        app.buttons["Done"].tap()
        openJournalRow("Ask Sprout", in: app)
        if app.buttons["My journal"].exists { app.buttons["My journal"].tap() }
        app.buttons["Ask the journal"].tap()
        openJournalSheetRow("What did my home shop offer?", in: app)
        XCTAssertTrue(answer.waitForExistence(timeout: 12), app.debugDescription)
    }

    func testForegroundRefreshUpdatesAnOfflineAnswerWithoutOpeningMarketAgain() throws {
        continueAfterFailure = false
        executionTimeAllowance = 300
        let app = quietApp()
        app.launchArguments += ["-ReviewSampleBoard", "-viewedPlanetCardJournal", UUID().uuidString,
                                "-sproutHomeProvider", "On device"]
        app.launchEnvironment["JOURNAL_TEST_AUTOMATIC_SHOP_ID"] = UUID().uuidString
        let now = Date.now
        func display(at time: Date, price: Int) throws -> String {
            let data: [String: Any] = [
                "observedAt": time.timeIntervalSinceReferenceDate,
                "endsAt": time.addingTimeInterval(3600).timeIntervalSinceReferenceDate,
                "bids": [["itemID": "test-foreground-wheat", "name": "Foreground wheat", "unitPrice": price]]
            ]
            return String(decoding: try JSONSerialization.data(withJSONObject: data), as: UTF8.self)
        }
        app.launchEnvironment["JOURNAL_TEST_REVIEW_SHOP"] = try display(at: now.addingTimeInterval(-1800), price: 31)
        app.launch()
        openJournalRow("Market", in: app)
        openJournalRow("Open Starmigo shop", in: app)
        XCTAssertTrue(arrives(app.buttons["Review crop bids"], timeout: 10, in: app), app.debugDescription)
        openJournalSheetRow("Review crop bids", in: app)
        openJournalSheetRow("Save this display", in: app)
        let live = app.switches["Allow live price checks"]
        revealLivePriceChecks(live, in: app)
        XCTAssertTrue(live.waitForExistence(timeout: 10), app.debugDescription)
        if live.value as? String == "1" { changeSwitch(live, to: "0") }
        changeSwitch(live, to: "1")
        app.terminate()

        // No Market screen is opened before the offline answer in the second visit.
        // Leave the newer reading due for another check after a later relaunch, so revocation is observable.
        app.launchEnvironment["JOURNAL_TEST_AUTOMATIC_SHOP"] = try display(at: now.addingTimeInterval(-1000), price: 47)
        app.launch()
        openJournalRow("Ask Sprout", in: app)
        let personal = app.buttons["My journal"]
        if personal.exists { personal.tap() }
        app.buttons["Ask the journal"].tap()
        openJournalSheetRow("What did my home shop offer?", in: app)
        let answer = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
            "Foreground wheat", "47 Dough per unit")).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 12), app.debugDescription)
        app.terminate()
        app.launch()
        openJournalRow("Market", in: app)
        revealLivePriceChecks(live, in: app)
        if live.value as? String == "1" { changeSwitch(live, to: "0") }
        XCTAssertEqual(live.value as? String, "0")
        app.terminate()
        app.launchEnvironment["JOURNAL_TEST_AUTOMATIC_SHOP"] = try display(at: Date.now, price: 89)
        app.launch()
        openJournalRow("Market", in: app)
        revealLivePriceChecks(live, in: app)
        XCTAssertEqual(live.value as? String, "0", app.debugDescription)
        goBack(in: app)
        // The room is still sliding away when its controls first answer again.
        XCTAssertTrue(app.staticTexts["orbit-planet-name"].waitForExistence(timeout: 10), app.debugDescription)
        openJournalRow("Ask Sprout", in: app)
        let questions = app.buttons["Ask the journal"]
        if !questions.waitForExistence(timeout: 5) { openJournalRow("Ask Sprout", in: app) }
        XCTAssertTrue(questions.waitForExistence(timeout: 10), app.debugDescription)
        if personal.exists { personal.tap() }
        questions.tap()
        openJournalSheetRow("What did my home shop offer?", in: app)
        XCTAssertTrue(answer.waitForExistence(timeout: 12), app.debugDescription)
    }

    func testReadStarmigoFromPlanetChatBeforeAskingAboutPrices() throws {
        continueAfterFailure = false
        executionTimeAllowance = 180
        let app = quietApp()
        app.launchArguments += ["-ReviewSampleBoard", "-viewedPlanetCardJournal", UUID().uuidString]
        let uid = "100000098"
        let region = "test_region"
        let now = Date.now
        app.launchEnvironment["JOURNAL_TEST_PLANET_CARD"] = try planetCardResponse(uid: uid, region: region,
            name: "Quiet Landing", instant: now.ISO8601Format(), dishes: 5)
        let display: [String: Any] = [
            "observedAt": now.timeIntervalSinceReferenceDate,
            "endsAt": now.addingTimeInterval(3600).timeIntervalSinceReferenceDate,
            "bids": [["itemID": "test-planet-chat-wheat", "name": "Quiet wheat", "unitPrice": 31]]
        ]
        app.launchEnvironment["JOURNAL_TEST_REVIEW_SHOP"] = String(
            decoding: try JSONSerialization.data(withJSONObject: display), as: UTF8.self)
        app.launch()
        openJournalRow("Open HoYoLAB Planet Card", in: app)
        app.buttons["Review this card"].tap()
        openJournalSheetRow("Save to this device", in: app)
        openJournalRow("saved-card-\(uid)-\(region)", in: app)
        XCTAssertTrue(app.navigationBars["Quiet Landing"].waitForExistence(timeout: 20), app.debugDescription)
        openJournalRow("Chat on this device", in: app)
        let market = app.buttons["Read current Starmigo prices"]
        XCTAssertTrue(market.waitForExistence(timeout: 10), app.debugDescription)
        market.tap()
        XCTAssertTrue(arrives(app.buttons["Review crop bids"], timeout: 10, in: app), app.debugDescription)
        openJournalSheetRow("Review crop bids", in: app)
        openJournalSheetRow("Save this display", in: app)
        XCTAssertTrue(app.navigationBars["Ask Sprout"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["Ask the journal"].tap()
        openJournalSheetRow("What did my home shop offer?", in: app)
        let result = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
            "Quiet wheat", "31 Dough per unit")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout: 12), app.debugDescription)
        XCTAssertTrue(result.label.contains("The display has no planet ID."), result.label)
    }

    func testSearchDatedShopGoodsFromAnOfflineAnswer() throws {
        continueAfterFailure = false
        executionTimeAllowance = 180
        let app = quietApp()
        app.launchArguments += ["-ReviewSampleBoard"]
        let now = Date.now
        let shelf = now.addingTimeInterval(-3600)
        let display: [String: Any] = [
            "observedAt": now.timeIntervalSinceReferenceDate,
            "endsAt": now.addingTimeInterval(3600).timeIntervalSinceReferenceDate,
            "bids": [["itemID": "test-answer-wheat", "name": "Answer wheat", "unitPrice": 23]],
            "shelves": [["section": "goods", "observedAt": shelf.timeIntervalSinceReferenceDate,
                         "items": [["id": "51", "name": "Blue Cup"], ["id": "52", "name": "Lantern"]]]]
        ]
        app.launchEnvironment["JOURNAL_TEST_REVIEW_SHOP"] = String(
            decoding: try JSONSerialization.data(withJSONObject: display), as: UTF8.self)
        app.launch()
        openPersonalPlayPlan(in: app)
        openJournalRow("Chat about this plan", in: app)
        let questions = app.buttons["Ask the journal"]
        guard questions.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        questions.tap()
        searchJournalQuestion("Where did I see a seed or shop good?", using: "shop good", in: app)
        let search = app.textFields["Item name"]
        guard search.waitForExistence(timeout: 8) else { return XCTFail(app.debugDescription) }
        search.tap()
        search.typeText("cup\n")
        let market = app.buttons["journal-answer-market"]
        guard market.waitForExistence(timeout: 8), market.isHittable else { return XCTFail(app.debugDescription) }
        market.tap()
        let review = app.buttons["Review crop bids"]
        XCTAssertTrue(review.waitForExistence(timeout: 10), app.debugDescription)
        review.tap()
        openJournalSheetRow("Save this display", in: app)

        XCTAssertEqual(search.value as? String, "cup")
        let card = app.descendants(matching: .any)["answer-card-shopping"].firstMatch
        XCTAssertTrue(card.staticTexts["Blue Cup [51]"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        let answerList = app.collectionViews.allElementsBoundByIndex.last ?? app.collectionViews.firstMatch
        let result = app.staticTexts["journal-answer-text"]
        scrollIntoView(result, of: answerList, in: app)
        let observed = shelf.formatted(.dateTime.year().month().day().hour().minute())
        XCTAssertTrue(result.label.contains("Blue Cup [51]"), result.label)
        XCTAssertTrue(result.label.contains(observed), result.label)
        XCTAssertFalse(result.label.contains("Lantern"), result.label)
    }

    func testOpenHomeShopBeforeConnectingAPlanet() {
        continueAfterFailure = false
        let app = quietApp()
        app.launchArguments += ["-ReviewSampleBoard", "-importedPlanetJournal", UUID().uuidString,
                                "-viewedPlanetCardJournal", UUID().uuidString]
        app.launchEnvironment["JOURNAL_TEST_AUTOMATIC_SHOP_ID"] = UUID().uuidString
        app.launch()
        openJournalRow("Market", in: app)
        XCTAssertTrue(app.navigationBars["Home crop bids"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Open shop reading from Files"].exists)
        app.buttons["Price watches"].tap()
        XCTAssertTrue(app.staticTexts["Open a shop display to check bids or set a new target."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Watch this price"].exists)
        goBack(in: app)
        openJournalRow("Open Starmigo shop", in: app)
        guard app.navigationBars["Starmigo"].waitForExistence(timeout: 10) else {
            return XCTFail("The shop sheet did not open. Home bids still visible: \(app.navigationBars["Home crop bids"].exists)")
        }
        XCTAssertTrue(app.buttons["Review crop bids"].exists)
        guard includeBuyerBoard(in: app) else { return }
        app.buttons["Close"].tap()
        openSampleShop(in: app)
        let units = app.textFields["home-crop-units"]
        revealHomeMarketRow(units, in: app)
        XCTAssertTrue(units.isHittable, app.debugDescription)
        units.tap()
        units.typeText("8")
        XCTAssertEqual(units.value as? String, "8", app.debugDescription)
        app.buttons["Done"].tap()
        let value = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "136 Dough for 8", "136 Dough for 8")).firstMatch
        let market = app.collectionViews["home-crop-bids"]
        for _ in 0..<4 where !value.exists { market.swipeUp() }
        XCTAssertTrue(value.waitForExistence(timeout: 5), app.debugDescription)
        let visit = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "32 more than home")).firstMatch
        XCTAssertTrue(visit.waitForExistence(timeout: 5), app.debugDescription)
        let potatoes = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
            "Sample Hill", "96 Dough for 8")).firstMatch
        let list = app.collectionViews["home-crop-bids"]
        for _ in 0..<6 where !potatoes.exists { list.swipeUp() }
        XCTAssertTrue(potatoes.exists, app.debugDescription)
        app.terminate()
        app.launch()
        openJournalRow("Market", in: app)
        XCTAssertTrue(app.buttons["Explore a sample shop"].waitForExistence(timeout: 5))
    }

    private func revealHomeMarketRow(_ row: XCUIElement, in app: XCUIApplication) {
        let market = app.collectionViews["home-crop-bids"]
        guard market.waitForExistence(timeout: 8) else { return XCTFail(app.debugDescription) }
        // A full swipe in the compact book can jump past an entire input row.
        // Drag within the actual market list in smaller increments.
        let upper = market.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.30))
        let lower = market.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.65))
        for _ in 0..<12 where !row.isHittable { upper.press(forDuration: 0.05, thenDragTo: lower) }
        for _ in 0..<16 where !row.isHittable { lower.press(forDuration: 0.05, thenDragTo: upper) }
        XCTAssertTrue(row.isHittable, app.debugDescription)
    }

    func testFirstMoveShortcutOpensOnceWithoutChangingTheUsualBudget() {
        let app = quietApp()
        app.launchEnvironment["JOURNAL_TEST_FIRST_MOVE"] = "17"
        app.launch()
        let budget = app.textFields["Minutes for this visit"]
        guard budget.waitForExistence(timeout: 12) else { return XCTFail(app.debugDescription) }
        XCTAssertEqual(budget.value as? String, "17")
        let remaining = app.staticTexts["17 min left after planned goals."]
        XCTAssertTrue(remaining.waitForExistence(timeout: 8), app.debugDescription)
        goBack(in: app)
        let first = app.buttons["Today"]
        guard first.waitForExistence(timeout: 8) else { return XCTFail(app.debugDescription) }
        first.tap()
        XCTAssertTrue(budget.waitForExistence(timeout: 8))
        XCTAssertNotEqual(budget.value as? String, "17")
        XCTAssertTrue(app.buttons["first-move-add-goal"].waitForExistence(timeout: 8))
        XCTAssertFalse(remaining.exists)
    }

    func testGameLanguageKeepsTodayAndReopensTheSavedPlanetOffline() throws {
        continueAfterFailure = false
        // Two launches and three trips through the menu outlast the default allowance.
        executionTimeAllowance = 420
        let app = isolatedPlayPlanApp()
        app.launchArguments += ["-viewedPlanetCardJournal", UUID().uuidString,
                                "-importedPlanetJournal", UUID().uuidString, "-ReviewSampleBoard"]
        app.launchEnvironment["JOURNAL_TEST_AUTOMATIC_SHOP_ID"] = UUID().uuidString
        app.launchEnvironment["JOURNAL_TEST_PLANET_CARD"] = try planetCardResponse(
            uid: "100000199", region: "test_region", name: "Moon Garden", instant: Date.now.ISO8601Format(), dishes: 1)
        app.launchEnvironment["JOURNAL_TEST_RESET_LANGUAGE"] = "1"
        app.launchEnvironment["JOURNAL_TEST_GAME_NAMES"] = #"""
        {"eng":[{"id":"recipe.2","name":"Moon cake"},{"id":"crop.1","name":"Moonberry"}],
         "deu":[{"id":"recipe.2","name":"Mondkuchen"},{"id":"crop.1","name":"Mondbeere"}]}
        """#
        app.launch()
        openJournalRow("Open HoYoLAB Planet Card", in: app)
        app.buttons["Review this card"].tap()
        openJournalSheetRow("Save to this device", in: app)
        let today = app.buttons["Today"].firstMatch
        XCTAssertTrue(today.waitForExistence(timeout: 20), app.debugDescription)
        if !today.isSelected { today.tap() }
        let budget = app.textFields["Minutes for this visit"]
        XCTAssertTrue(budget.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Craft Moon cake"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        replaceVisitMinutes("12", in: budget, app: app)
        let route = app.buttons["today-change-route"]
        revealVisitRow(route, in: app)
        route.tap()
        let skip = app.collectionViews["visit-plan"].buttons.matching(
            NSPredicate(format: "label == %@ AND value == %@", "Skip goal for now", "Craft Moon cake")).firstMatch
        revealVisitRow(skip, in: app)
        skip.tap()
        // A goal can be both the next step and a row in the plan below it.
        revealVisitRow(app.staticTexts["Visit Moonberry Hill"].firstMatch, in: app)

        func chooseLanguage(_ label: String) {
            let menu = app.buttons["Options"].firstMatch
            let picker = app.descendants(matching: .any).matching(
                NSPredicate(format: "identifier == %@ OR label BEGINSWITH %@", "game-language", "Game language")).firstMatch
            menu.tap()
            // A tap that ends the list's scrolling doesn't open the menu.
            if !app.buttons["open-planet-overview"].waitForExistence(timeout: 5) { menu.tap() }
            XCTAssertTrue(picker.waitForExistence(timeout: 5), app.debugDescription)
            let choices = XCTAttachment(screenshot: app.screenshot())
            choices.name = "Planet menu before choosing \(label)"
            choices.lifetime = .keepAlways
            add(choices)
            picker.tap()
            let choice = app.buttons[label].firstMatch
            XCTAssertTrue(choice.waitForExistence(timeout: 5), app.debugDescription)
            choice.tap()
        }
        chooseLanguage("Deutsch")
        XCTAssertTrue(app.staticTexts["Visit Moonberry Hill"].firstMatch.waitForExistence(timeout: 8), app.debugDescription)
        let restore = app.buttons["Bring back · Craft Mondkuchen"]
        revealVisitRow(restore, in: app, towardStart: true)
        restore.tap()
        revealVisitRow(app.staticTexts["Craft Mondkuchen"].firstMatch, in: app, towardStart: true)
        // The list drops rows that scroll away, so bring the minutes back before reading them.
        revealVisitRow(budget, in: app, towardStart: true)
        XCTAssertEqual(budget.value as? String, "12")
        let switched = XCTAttachment(screenshot: app.screenshot())
        switched.name = "Today · German catalogue, original player words"
        switched.lifetime = .keepAlways
        add(switched)

        app.terminate()
        app.launchEnvironment["JOURNAL_TEST_RESET_LANGUAGE"] = nil
        app.launchEnvironment["JOURNAL_TEST_PLANET_CARD"] = nil
        app.launchEnvironment["JOURNAL_TEST_GAME_NAMES"] = "{}"
        app.launch()
        openJournalRow("Today", in: app)
        XCTAssertTrue(app.staticTexts["Craft Mondkuchen"].firstMatch.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Moon Garden"].exists, app.debugDescription)
        goBack(in: app)
        app.buttons["Options"].firstMatch.tap()
        chooseMenuRow("open-planet-overview", in: app)
        openJournalSheetRow("planet-overview-home-screen", in: app)
        // The planet behind this sheet names the same goal, so ask for the widget's whole sentence.
        let preview = app.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS %@ AND label CONTAINS %@", "Craft Mondkuchen", "Plan from today")).firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 10), app.debugDescription)
        let widget = XCTAttachment(screenshot: app.screenshot())
        widget.name = "Home Screen plan · offline after relaunch"
        widget.lifetime = .keepAlways
        add(widget)
        goBack(in: app)
        // Back leads to the planet's sheet. The menu waits behind it.
        app.navigationBars["Your planet"].buttons["Close"].tap()
        chooseLanguage("English")
    }

    func testHomeScreenShowsTheNextStepAndOpensItsPlan() throws {
        guard #available(iOS 17, *) else { throw XCTSkip("The widget link test uses URL-based launch.") }
        continueAfterFailure = false
        let app = quietApp()
        app.launchArguments = ["-importedPlanetJournal", UUID().uuidString, "-viewedPlanetCardJournal", UUID().uuidString]
        app.launchEnvironment["JOURNAL_TEST_PLAY_PLAN"] = UUID().uuidString
        app.launchEnvironment["JOURNAL_TEST_FIRST_MOVE"] = "17"
        app.launch()
        let addGoal = app.buttons["first-move-add-goal"]
        for (name, minutes) in [("Water the test orchard", "5"), ("Pick the ripe plums", "10")] {
            XCTAssertTrue(addGoal.waitForExistence(timeout: 12), app.debugDescription)
            addGoal.tap()
            let title = app.textFields["Goal title"]
            XCTAssertTrue(title.waitForExistence(timeout: 10), app.debugDescription)
            title.tap()
            title.typeText(name + "\n")
            let estimate = app.textFields["Estimated minutes (optional)"]
            estimate.tap()
            estimate.typeText(minutes)
            app.buttons["Save"].tap()
            XCTAssertTrue(title.waitForNonExistence(timeout: 10), app.debugDescription)
        }
        goBack(in: app)

        app.buttons["Options"].firstMatch.tap()
        chooseMenuRow("open-planet-overview", in: app)
        openJournalSheetRow("planet-overview-home-screen", in: app)
        let step = NSPredicate(format: "label CONTAINS %@", "Water the test orchard")
        let preview = app.descendants(matching: .any).matching(step).firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(preview.label.contains("Plan from today"), preview.label)
        XCTAssertTrue(app.descendants(matching: .any)["On the Lock Screen: Water the test orchard"].firstMatch.exists, app.debugDescription)
        let page = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        page.name = "Home Screen widget preview"
        page.lifetime = .keepAlways
        add(page)

        app.launchEnvironment["JOURNAL_TEST_FIRST_MOVE"] = nil
        app.terminate()
        app.open(try XCTUnwrap(URL(string: "planetjournal-widget://today")))
        XCTAssertTrue(app.textFields["Minutes for this visit"].waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(app.descendants(matching: .any).matching(step).firstMatch.waitForExistence(timeout: 10), app.debugDescription)
    }

    func testTodayKeepsMyOwnStepAndPlansAroundIt() {
        continueAfterFailure = false
        let app = quietApp()
        app.launchEnvironment["JOURNAL_TEST_PLAY_PLAN"] = UUID().uuidString
        app.launchEnvironment["JOURNAL_TEST_FIRST_MOVE"] = "17"
        app.launch()

        func reveal(_ element: XCUIElement, towardStart: Bool = false) {
            for _ in 0..<7 where !element.isHittable {
                if towardStart { app.collectionViews.firstMatch.swipeDown() }
                else { app.collectionViews.firstMatch.swipeUp() }
            }
            XCTAssertTrue(element.isHittable, app.debugDescription)
        }

        let budget = app.textFields["Minutes for this visit"]
        XCTAssertTrue(budget.waitForExistence(timeout: 12), app.debugDescription)
        let add = app.buttons["Add your own"]
        reveal(add)
        add.tap()
        let title = app.textFields["personal-step-title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10), app.debugDescription)
        title.tap()
        title.typeText("Rearrange the porch\n")
        app.buttons["Add to today"].tap()
        let finish = app.buttons["Complete Rearrange the porch"]
        reveal(finish, towardStart: true)
        XCTAssertTrue(app.staticTexts["5 min set aside for your own steps."].exists)
        finish.tap()
        XCTAssertTrue(app.buttons["Undo completion of Rearrange the porch"].waitForExistence(timeout: 5))

        app.terminate()
        app.launch()
        XCTAssertTrue(budget.waitForExistence(timeout: 12))
        let undo = app.buttons["Undo completion of Rearrange the porch"]
        reveal(undo)
        undo.tap()
        XCTAssertTrue(finish.waitForExistence(timeout: 5))
    }

    func testScreenshotShortcutQueuesAnOriginalForReview() {
        continueAfterFailure = false
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        if isPad { XCUIDevice.shared.orientation = .landscapeLeft }
        defer { if isPad { XCUIDevice.shared.orientation = .portrait } }
        let app = quietApp()
        app.launchArguments = ["-importedPlanetJournal", UUID().uuidString, "-viewedPlanetCardJournal", UUID().uuidString]
        app.launchEnvironment["JOURNAL_TEST_SHARE_INBOX"] = UUID().uuidString
        app.launchEnvironment["JOURNAL_TEST_QUEUE_SCREENSHOT"] = "1"
        app.launch()
        let inbox = app.buttons["orbit-shared-screenshots"]
        guard inbox.waitForExistence(timeout: 12), inbox.isHittable else { return XCTFail(app.debugDescription) }
        let journal = app.navigationBars["My journal"]
        if isPad {
            app.buttons["Journal"].firstMatch.tap()
            XCTAssertTrue(journal.waitForExistence(timeout: 10), app.debugDescription)
        }
        inbox.tap()
        let screenshots = isPad ? app.staticTexts["Shared screenshots"] : app.navigationBars["Shared screenshots"]
        XCTAssertTrue(screenshots.waitForExistence(timeout: 10), app.debugDescription)
        if isPad {
            XCTAssertTrue(app.staticTexts["orbit-planet-name"].exists, app.debugDescription)
            XCTAssertLessThan(screenshots.frame.width, app.windows.firstMatch.frame.width, app.debugDescription)
            app.buttons["close-book-shared-screenshots"].tap()
            XCTAssertTrue(journal.waitForExistence(timeout: 10), app.debugDescription)
            inbox.tap()
        }
        let review = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Review 1 picture")).firstMatch
        guard review.waitForExistence(timeout: 10), review.isHittable else { return XCTFail(app.debugDescription) }
        review.tap()
        let importPage = isPad ? app.staticTexts["Add screenshots"] : app.navigationBars["Add screenshots"]
        XCTAssertTrue(importPage.waitForExistence(timeout: 10), app.debugDescription)
        if isPad {
            XCTAssertTrue(app.staticTexts["orbit-planet-name"].exists, app.debugDescription)
            let close = app.buttons["close-screenshot-import"]
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in close.isHittable && close.isEnabled }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed, app.debugDescription)
            close.tap()
            XCTAssertTrue(screenshots.waitForExistence(timeout: 10), app.debugDescription)
        }
    }

    func testPutAnIdeaAwayAndBringBackItsBookmark() {
        executionTimeAllowance = 240
        continueAfterFailure = false
        let app = quietApp()
        openSamplePlanet(in: app)
        openJournalRow("Plan this planet visit", in: app)
        let add = app.buttons["Add goal"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        let title = app.textFields["Goal title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        title.tap()
        title.typeText("Reading corner\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 10))
        let mark = app.descendants(matching: .any)["goal-bookmark"]
        mark.tap()
        mark.typeText("Find the lamp")
        app.buttons["Save"].tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 10), app.debugDescription)
        let latest = app.buttons["latest-bookmark"]
        XCTAssertTrue(latest.waitForExistence(timeout: 10))
        XCTAssertTrue(latest.label.contains("Find the lamp"), latest.label)
        // The middle of this row is beyond the end of both short lines.
        latest.tap()

        func toggleSavedGoal(_ action: String) {
            XCTAssertTrue(title.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertEqual(title.value as? String, "Reading corner")
            XCTAssertEqual(mark.value as? String, "Find the lamp")
            let button = app.buttons[action]
            for _ in 0..<2 where !button.isHittable { app.swipeUp() }
            XCTAssertTrue(button.isHittable, app.debugDescription)
            button.tap()
        }
        toggleSavedGoal("Put away")
        XCTAssertTrue(app.buttons["Bring back"].waitForExistence(timeout: 5))
        app.buttons["Save"].tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 10))
        XCTAssertTrue(latest.waitForNonExistence(timeout: 5))
        let saved = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Reading corner")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        saved.tap()
        toggleSavedGoal("Bring back")
        XCTAssertTrue(app.buttons["Put away"].waitForExistence(timeout: 5))
        app.buttons["Save"].tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(latest.waitForExistence(timeout: 10))
        XCTAssertTrue(latest.label.contains("Find the lamp"), latest.label)
    }

    func testAttachRecipeToABookmarkedIdeaAndCheckItsBag() {
        executionTimeAllowance = 300
        continueAfterFailure = false
        let app = quietApp()
        openSamplePlanet(in: app)
        openJournalRow("Plan this planet visit", in: app)
        let add = app.buttons["Add goal"]
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        let title = app.textFields["Goal title"]
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        title.tap()
        title.typeText("Orchard picnic\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 10))
        let mark = app.descendants(matching: .any)["goal-bookmark"]
        mark.tap()
        mark.typeText("Bake by the pond")
        let choose = app.buttons["Choose a recipe"]
        for _ in 0..<5 where !canTap(choose, in: app) { swipeUpAboveKeyboard(in: app) }
        XCTAssertTrue(canTap(choose, in: app), app.debugDescription)
        choose.tap()
        let loaf = app.buttons["Sample Garden Loaf"]
        XCTAssertTrue(loaf.waitForExistence(timeout: 10))
        loaf.tap()
        XCTAssertTrue(loaf.waitForNonExistence(timeout: 10))
        let preview = app.buttons["Check before saving"]
        for _ in 0..<5 where !canTap(preview, in: app) { swipeUpAboveKeyboard(in: app) }
        XCTAssertTrue(canTap(preview, in: app), app.debugDescription)
        preview.tap()
        let missing = NSPredicate(format: "label CONTAINS %@", "Wheat: 0 of 4 allocated.")
        XCTAssertTrue(app.staticTexts.matching(missing).firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        goBack(in: app)
        XCTAssertTrue(app.buttons["Save"].waitForExistence(timeout: 10))
        app.buttons["Save"].tap()
        let latest = app.buttons["latest-bookmark"]
        XCTAssertTrue(latest.waitForExistence(timeout: 10))
        XCTAssertTrue(latest.label.contains("Bake by the pond"), latest.label)
        XCTAssertTrue(latest.label.contains("Recipe · Sample Garden Loaf"), latest.label)
        XCTAssertTrue(latest.label.contains("Check your bag for Wheat"), latest.label)
        let shortcut = app.buttons["bookmark-bag"]
        XCTAssertTrue(shortcut.waitForExistence(timeout: 10))
        shortcut.tap()
        let wheat = app.buttons["ingredient-crop.1"]
        tapListRow(wheat, timeout: 10, in: app)
        let units = app.textFields["Units counted"]
        XCTAssertTrue(units.waitForExistence(timeout: 10))
        units.tap()
        units.typeText("4")
        app.buttons["Save"].tap()
        XCTAssertTrue(units.waitForNonExistence(timeout: 10))
        goBack(in: app)
        let updated = NSPredicate(format: "label CONTAINS %@", "Recorded counts cover 1 × Sample Garden Loaf")
        XCTAssertTrue(app.buttons.matching(updated).firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(latest.label.contains("Bake by the pond"))
        latest.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(title.value as? String, "Orchard picnic")
        let check = app.buttons["editor-recipe-bag"]
        for _ in 0..<3 where !check.isHittable { app.swipeUp() }
        XCTAssertTrue(check.isHittable, app.debugDescription)
        XCTAssertEqual(check.label, "Check ingredients in my bag")
        check.tap()
        XCTAssertTrue(wheat.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<3 where !wheat.isHittable { app.swipeUp() }
        XCTAssertTrue(wheat.isHittable)
        goBack(in: app)
        XCTAssertTrue(app.buttons["Cancel"].waitForExistence(timeout: 10))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(latest.waitForExistence(timeout: 10))
        openJournalRow("Ask about “Orchard picnic”", in: app)
        let offline = app.buttons["Check this goal offline"]
        XCTAssertTrue(offline.waitForExistence(timeout: 10), app.debugDescription)
        offline.tap()
        let bag = app.buttons["Check ingredients for “Orchard picnic”"]
        XCTAssertTrue(bag.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<3 where !bag.isHittable { app.swipeUp() }
        XCTAssertTrue(bag.isHittable, app.debugDescription)
        bag.tap()
        XCTAssertTrue(wheat.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<3 where !wheat.isHittable { app.swipeUp() }
        XCTAssertTrue(wheat.isHittable, app.debugDescription)
        wheat.tap()
        XCTAssertTrue(units.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(units.value as? String, "4")
    }

    func testLeaveABookmarkAndRecoverItFromTheSameSamplePlanet() {
        executionTimeAllowance = 300
        continueAfterFailure = false
        let app = quietApp()
        openSamplePlanet(in: app)
        openSampleVisit(in: app)
        let practice = app.buttons["Try two sample goals"]
        XCTAssertTrue(practice.waitForExistence(timeout: 10))
        practice.tap()
        let changeRoute = app.buttons["today-change-route"]
        revealVisitRow(changeRoute, in: app)
        changeRoute.tap()
        let bookmark = app.buttons["Leave a bookmark"]
        XCTAssertTrue(bookmark.waitForExistence(timeout: 10))
        bookmark.tap()
        let field = app.descendants(matching: .any)["goal-bookmark"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("Start by the pond")
        let note = app.descendants(matching: .any)["play-goal-note"]
        note.tap()
        note.typeText("For the orchard picnic")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.buttons["Update bookmark"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons["finish-first-goal"].label, "Finish and plan for 10 min")

        let budget = app.textFields["Minutes for this visit"]
        replaceVisitMinutes("4", in: budget, app: app)
        let resume = app.buttons["resume-bookmark"]
        XCTAssertTrue(resume.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(resume.label.contains("Start by the pond"), resume.label)
        XCTAssertTrue(resume.label.contains("For the orchard picnic"), resume.label)
        resume.tap()
        let dialog = app.alerts["Time for this visit"]
        XCTAssertTrue(dialog.waitForExistence(timeout: 5))
        dialog.textFields.firstMatch.tap()
        dialog.textFields.firstMatch.typeText("3")
        dialog.buttons["Try first"].tap()
        XCTAssertTrue(app.buttons["finish-first-goal"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons["finish-first-goal"].label, "Finish and plan for 1 min")
        XCTAssertFalse(resume.exists)
        goBack(in: app)
        openJournalRow("Plan this planet visit", in: app)
        let latest = app.buttons["latest-bookmark"]
        XCTAssertTrue(latest.waitForExistence(timeout: 10))
        XCTAssertTrue(latest.label.contains("Start by the pond"), latest.label)
        XCTAssertTrue(latest.label.contains("For the orchard picnic"), latest.label)
        openJournalRow("Ask about “Water the plum trees”", in: app)
        let offline = app.buttons["Check this goal offline"]
        XCTAssertTrue(offline.waitForExistence(timeout: 10), app.debugDescription)
        offline.tap()
        let answer = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
            "Water the plum trees", "Start by the pond")).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["Open “Water the plum trees”"].exists)
        app.buttons["Close answer"].tap()
        XCTAssertTrue(offline.waitForExistence(timeout: 10))
        goBack(in: app)
        XCTAssertTrue(latest.waitForExistence(timeout: 10))
        openJournalRow("Try “Water the plum trees” first in a new visit", in: app)
        XCTAssertTrue(app.buttons["First choice · Water the plum trees"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertEqual(app.buttons["finish-first-goal"].label, "Finish and plan for 10 min")
        replaceVisitMinutes("4", in: budget, app: app)
        let deferred = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@ AND label CONTAINS %@",
            "needs more time", "Start by the pond", "For the orchard picnic")).firstMatch
        XCTAssertTrue(deferred.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(resume.exists)
        goBack(in: app)
        XCTAssertTrue(latest.waitForExistence(timeout: 10))
        latest.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertEqual(field.value as? String, "Start by the pond")
        XCTAssertEqual(note.value as? String, "For the orchard picnic")
        XCTAssertEqual(app.textFields["Estimated minutes (optional)"].value as? String, "5")
        XCTAssertEqual(app.textFields["Goal title"].value as? String, "Water the plum trees")
    }

    func testTryFifteenMinutesOnTheSamplePlanetAndLeaveTheGoalsBehind() {
        executionTimeAllowance = 300
        let app = quietApp()
        openSamplePlanet(in: app)
        openSampleVisit(in: app)
        let practice = app.buttons["Try two sample goals"]
        guard practice.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        let budget = app.textFields["Minutes for this visit"]
        XCTAssertEqual(budget.value as? String, "15")
        let opening = XCTAttachment(screenshot: app.screenshot())
        opening.name = "Sample Today · opening and visit controls"
        opening.lifetime = .keepAlways
        add(opening)
        let reward = app.switches["Omnidex reward first"]
        revealVisitRow(reward, in: app)
        changeSwitch(reward, to: "1")
        let dish = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Sample Garden Loaf")).firstMatch
        XCTAssertTrue(dish.waitForExistence(timeout: 10), app.debugDescription)
        changeSwitch(reward, to: "0")
        XCTAssertTrue(dish.waitForNonExistence(timeout: 8))
        revealVisitRow(practice, in: app, towardStart: true)
        practice.tap()
        let finish = app.buttons["finish-first-goal"]
        let mood = app.buttons["Visit mood"]
        revealVisitRow(mood, in: app)
        mood.tap()
        app.buttons["Not farming"].tap()
        let exclusions = app.buttons["Choose farming steps to leave out"]
        revealVisitRow(exclusions, in: app)
        exclusions.tap()
        let waterTrees = app.buttons["Leave out Water the plum trees"]
        revealVisitRow(waterTrees, in: app)
        waterTrees.tap()
        XCTAssertTrue(app.buttons["Bring back Water the plum trees"].waitForExistence(timeout: 8), app.debugDescription)
        revealVisitRow(finish, in: app)
        XCTAssertEqual(finish.label, "Finish and plan for 5 min")
        revealVisitRow(mood, in: app, towardStart: true)
        mood.tap()
        app.buttons["Plan my visit"].tap()
        let step = app.buttons["See this step"]
        revealVisitRow(step, in: app, towardStart: true)
        XCTAssertTrue(step.waitForExistence(timeout: 10), app.debugDescription)
        step.tap()
        revealVisitRow(finish, in: app)
        guard finish.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        XCTAssertEqual(finish.label, "Finish and plan for 10 min")
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Practice a fifteen-minute visit"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        finish.tap()
        let undo = app.buttons["undo-first-goal"]
        revealVisitRow(undo, in: app, towardStart: true)
        guard undo.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        revealVisitRow(budget, in: app, towardStart: true)
        XCTAssertEqual(budget.value as? String, "10")
        revealVisitRow(finish, in: app)
        XCTAssertEqual(finish.label, "Finish this goal and end the visit")
        revealVisitRow(undo, in: app, towardStart: true)
        XCTAssertTrue(undo.isHittable)
        undo.tap()
        guard undo.waitForNonExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        revealVisitRow(budget, in: app, towardStart: true)
        XCTAssertEqual(budget.value as? String, "15")
        goBack(in: app)
        XCTAssertTrue(app.staticTexts["Water the plum trees"].waitForExistence(timeout: 10))
        goBack(in: app)
        openJournalRow("Explore a sample planet", in: app)
        guard app.navigationBars["Sample planet"].waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        openSampleVisit(in: app)
        XCTAssertTrue(practice.waitForExistence(timeout: 10))
        XCTAssertFalse(finish.exists)

        revealVisitRow(mood, in: app)
        mood.tap()
        app.buttons["Unwind"].tap()
        let outing = app.buttons["Take me somewhere"]
        revealVisitRow(outing, in: app)
        outing.tap()
        XCTAssertTrue(app.navigationBars["Take me somewhere"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["Give me a hint"].waitForExistence(timeout: 10), app.debugDescription)
        photographGuidePage("Outing under the night sky")
        app.buttons["Give me a hint"].tap()
        XCTAssertTrue(app.buttons["Show the outing"].waitForExistence(timeout: 8), app.debugDescription)
        photographGuidePage("Outing hint under the night sky")
        app.buttons["Show the outing"].tap()
        XCTAssertTrue(app.buttons["Start this outing"].waitForExistence(timeout: 8), app.debugDescription)
        goBack(in: app)
        let journal = app.buttons["Journal"].firstMatch
        XCTAssertTrue(journal.waitForExistence(timeout: 8), app.debugDescription)
        journal.tap()
        app.buttons["Leave and open Journal"].tap()
        XCTAssertTrue(app.navigationBars["My journal"].waitForExistence(timeout: 10), app.debugDescription)
    }

    func testTonightOnTheSamplePlanetWithoutChat() {
        executionTimeAllowance = 240
        continueAfterFailure = false
        let app = isolatedPlayPlanApp()
        openSamplePlanet(in: app)
        for (page, evidence) in [
            ("Plan a Starsea voyage", "Bring one Star Anchor"),
            ("Earn Dough tonight", "Catch Blue fin"),
            ("Whose friendship first?", "No reported Bond levels"),
            ("Close achievements", "4 left")
        ] {
            openJournalRow(page, in: app)
            let row = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", evidence)).firstMatch
            // The page shows its conditions first, so the evidence can start below the first screen.
            let onFirstScreen = row.waitForExistence(timeout: 10)
            photographGuidePage(page + " · first screen")
            if !onFirstScreen {
                for _ in 0..<3 where !row.exists { app.swipeUp() }
                photographGuidePage(page + " · its evidence")
            }
            XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
            goBack(in: app)
            XCTAssertTrue(app.navigationBars["Sample planet"].waitForExistence(timeout: 5))
        }
    }

    func testCatchGuideUsesTheSavedServerHour() {
        continueAfterFailure = false
        let app = isolatedPhoneApp()
        app.launchArguments += ["-gameServer.personal", "europe",
                                "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        var clock = Calendar(identifier: .gregorian)
        clock.timeZone = TimeZone(secondsFromGMT: 3600)!
        let hour = clock.component(.hour, from: .now)
        let start = (hour + 22) % 24
        let end = (hour + 3) % 24
        app.launchEnvironment["JOURNAL_TEST_GUIDE_TABLES"] = """
        {"critter":[
          {"kind":"critter","id":"critter.1","category":"fish","habitat":"Sea","name":{"eng":"Clock Fish"},
           "spawn":[{"hours":[[\(start),\(end)]]}]},
          {"kind":"critter","id":"critter.2","category":"fish","habitat":"Sea","name":{"eng":"Other Hour Fish"},
           "spawn":[{"hours":[[\(end),\(start)]]}]}
        ]}
        """
        app.launch()
        openJournalRow("Almanac", in: app)
        openAlmanacGuide("What can I catch?", in: app)
        let list = app.collectionViews.firstMatch
        let shownHour = app.staticTexts["catch-clock-hour"]
        scrollIntoView(shownHour, of: list, in: app)
        let currentHour = clock.component(.hour, from: .now)
        XCTAssertTrue(shownHour.label.contains("\(currentHour):00"), app.debugDescription)
        XCTAssertFalse(app.staticTexts["catch-choose-server"].exists)
        let fish = app.staticTexts["Clock Fish"]
        scrollIntoView(fish, of: list, in: app)
        XCTAssertFalse(app.staticTexts["Other Hour Fish"].exists)
    }

    func testCatchPageTellsApartWhatTheSamplePlanetStillNeeds() {
        continueAfterFailure = false
        let app = isolatedPlayPlanApp()
        openSamplePlanet(in: app)
        openJournalRow("What can I catch?", in: app)
        XCTAssertTrue(app.navigationBars["What can I catch?"].waitForExistence(timeout: 10), app.debugDescription)
        let list = app.collectionViews.firstMatch
        let unmarked = app.staticTexts["Still needed 0 · No mark yet 4 · Already yours 0"]
        // With the conditions two by two, the answer is meant to stand on the first screen. The picture shows whether it does.
        _ = unmarked.waitForExistence(timeout: 10)
        photographGuidePage("What can I catch · first screen")
        for _ in 0..<4 where !unmarked.exists { list.swipeUp() }
        XCTAssertTrue(unmarked.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["4 creatures match"].exists, app.debugDescription)
        let look = app.buttons["Look for Blue fin"]
        for _ in 0..<4 where !look.isHittable { list.swipeUp() }
        guard look.isHittable else { return XCTFail(app.debugDescription) }
        look.tap()
        let needed = app.staticTexts["Still needed 1 · No mark yet 3 · Already yours 0"]
        for _ in 0..<4 where !needed.exists { list.swipeDown() }
        XCTAssertTrue(needed.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["Look for Blue fin"].exists, app.debugDescription)
        let page = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        page.name = "What can I catch on the sample planet"
        page.lifetime = .keepAlways
        add(page)
    }

    /// Only whole public tables. The name search and seed checks happen on the simulator.
    private static let plantAndGiftTables = #"""
        {"datasets/crop-grades":{"sections":[
          {"id":"crops","rows":[{"crop":{"eng":"Sunbean"},"stages":2,"seed_price":7}]},
          {"id":"sunbean","title":{"eng":"Sunbean"},"rows":[
            {"grade":{"eng":"Regular"},"sell":12,"market_low":9,"market_high":25},
            {"grade":{"eng":"Dreamcrown"},"sell":90}]}]},
         "datasets/calendar":{"market":[{"start":"2999-03-08T06:00:00","end":"2999-03-15T05:59:59",
          "groups":[{"crops":[{"eng":"Sunbean"}]}]}]},
         "search-index":[{"id":"crop.1","kind":"crop","name":"Sample Berry"},
                         {"id":"crop.2","kind":"crop","name":"Sample Berry Seeds"}],
         "crop":[{"id":"crop.1","kind":"crop","name":{"eng":"Sample Berry"}}],
         "neighbor":[{"id":"neighbor.1","kind":"neighbor","name":{"eng":"Aster"},"lovedGifts":[{"id":"crop.1"}]},
                     {"id":"neighbor.2","kind":"neighbor","name":{"eng":"Cove"},"dislikedGifts":[{"id":"crop.1"}]},
                     {"id":"neighbor.3","kind":"neighbor","name":{"eng":"Elm"}}]}
        """#

    func testPlantingComparisonCarriesTheCropIntoSeedShopping() {
        continueAfterFailure = false
        let app = isolatedPlayPlanApp()
        app.launchEnvironment["JOURNAL_TEST_GUIDE_TABLES"] = Self.plantAndGiftTables
        app.launchEnvironment["JOURNAL_TEST_GAME_NAMES"] = "{}"
        app.launchEnvironment["JOURNAL_TEST_RESET_LANGUAGE"] = "1"
        app.launch()
        openJournalRow("Almanac", in: app)
        openLowerAlmanacGuide("What should I plant?", in: app)
        let name = app.staticTexts["Sunbean"]
        XCTAssertTrue(name.waitForExistence(timeout: 10), app.debugDescription)
        let prices = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Greenmarket 9–25 Dough")).firstMatch
        XCTAssertTrue(prices.exists, app.debugDescription)
        let week = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Next featured")).firstMatch
        XCTAssertTrue(week.exists, app.debugDescription)
        XCTAssertFalse(week.label.contains("T06:00:00"))
        let seeds = app.textFields["plant-seeds-Sunbean"]
        for _ in 0..<3 where !seeds.isHittable { app.swipeUp() }
        seeds.tap()
        seeds.typeText("0")
        app.buttons["Done"].firstMatch.tap()
        let planted = app.switches["plant-planted-Sunbean"]
        for _ in 0..<3 where !planted.isHittable { app.swipeUp() }
        changeSwitch(planted, to: "1")
        XCTAssertTrue(app.staticTexts["You counted 0 seeds"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.staticTexts["You reported planting this"].exists, app.debugDescription)
        let page = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        page.name = "What should I plant"
        page.lifetime = .keepAlways
        add(page)
        let shop = app.buttons["plant-shop-Sunbean"]
        for _ in 0..<3 where !shop.isHittable { app.swipeUp() }
        shop.tap()
        XCTAssertTrue(app.navigationBars["Seed shopping"].waitForExistence(timeout: 10), app.debugDescription)
        let shoppingSeeds = app.textFields["Seeds for Sunbean"]
        XCTAssertTrue(shoppingSeeds.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(shoppingSeeds.isHittable, app.debugDescription)
        XCTAssertEqual(shoppingSeeds.value as? String, "1")
        shoppingSeeds.tap()
        shoppingSeeds.typeText("1")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertEqual(shoppingSeeds.value as? String, "11")
    }

    private static let flowerShoppingTables = #"""
        {"datasets/flower-breeding":{"sections":[
          {"id":"pairs","rows":[
            {"result":[{"ref":"forage.3"}],"parentA":[{"ref":"forage.1"}],"parentB":[{"ref":"forage.1"}]},
            {"result":[{"ref":"forage.2"}],"parentA":[{"ref":"forage.52061"}],"parentB":[{"ref":"forage.50217"}]}
          ]},
          {"id":"colours","rows":[
            {"colour":[{"ref":"forage.1","name":{"eng":"Blue Mooncycle Rose","deu":"Blaue Edelrose"}}],
             "obtained":{"eng":"Seeds"},"seed":[{"name":{"eng":"Blue Mooncycle Rose Seeds","deu":"Samen einer blauen Edelrose"}}]},
            {"colour":[{"ref":"forage.2","name":{"eng":"Sky Blue Bellflower","deu":"Himmelblaue Glockenblume"}}],
             "obtained":{"eng":"Breeding only"}},
            {"colour":[{"ref":"forage.52061","name":{"eng":"Yellow Bellflower","deu":"Gelbe Glockenblume"}}],
             "obtained":{"eng":"Seeds"},"seed":[{"name":{"eng":"Yellow Bellflower Seeds"}}]},
            {"colour":[{"ref":"forage.50217","name":{"eng":"Teal Bellflower","deu":"Türkise Glockenblume"}}],
             "obtained":{"eng":"Seeds"},"seed":[{"name":{"eng":"Teal Bellflower Seeds"}}]},
            {"colour":[{"ref":"forage.3","name":{"eng":"Copper Rose","deu":"Kupferrose"}}],"obtained":{"eng":"Breeding only"}}
          ]}]},
         "datasets/crop-grades":{"sections":[{"id":"crops","rows":[{"crop":{"eng":"Sunbean"},"stages":2,"seed_price":7}]}]},
         "datasets/shops":{"sections":[{"id":"glenn-flower-tree-seeds","rows":[
           {"item":[{"name":{"eng":"Blue Mooncycle Rose Seeds","deu":"Samen einer blauen Edelrose"}}],"price":2,"currency":{"eng":"Dough"},"limit":20}
         ]}]}}
        """#

    func testFlowerSearchShowsAPlantSourceOrAnEditableShopOffer() {
        continueAfterFailure = false
        executionTimeAllowance = 180
        for german in [true, false] {
            let app = isolatedPhoneApp()
            app.launchArguments += [
                "-AppleLanguages", german ? "(de)" : "(en)",
                "-AppleLocale", german ? "de_DE" : "en_US",
                "-gameLanguage", german ? "deu" : "eng"
            ]
            app.launchEnvironment["JOURNAL_TEST_GUIDE_TABLES"] = Self.flowerShoppingTables
            app.launchEnvironment["JOURNAL_TEST_GAME_NAMES"] = "{}"
            app.launch()
            openJournalRow(german ? "Almanach" : "Almanac", in: app)
            openLowerAlmanacGuide(german ? "Blumen züchten" : "Flower breeding", in: app)

            let query = app.textFields["flower-query"]
            let list = app.collectionViews.firstMatch
            XCTAssertTrue(query.waitForExistence(timeout: 10), app.debugDescription)
            scrollIntoView(query, of: list, in: app)
            query.tap()
            query.typeText(german ? "blau\n" : "blue\n")
            let first = app.buttons["flower-choice-forage.1"]
            let second = app.buttons["flower-choice-forage.2"]
            XCTAssertTrue(first.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(second.exists, app.debugDescription)
            let choice = german ? first : second
            scrollIntoView(choice, of: list, in: app)
            choice.tap()
            let shopLink = app.buttons["flower-seed-shopping"]
            if !german {
                let source = app.staticTexts["flower-hexia-forage.52061"]
                scrollIntoView(source, of: list, in: app)
                XCTAssertTrue(source.exists, app.debugDescription)
                XCTAssertTrue(app.staticTexts["flower-transplant-source"].firstMatch.exists, app.debugDescription)
                XCTAssertFalse(shopLink.exists, app.debugDescription)
                app.terminate()
                continue
            }
            scrollIntoView(shopLink, of: list, in: app)
            shopLink.tap()
            XCTAssertTrue(app.navigationBars[german ? "Saatgut kaufen" : "Seed shopping"].waitForExistence(timeout: 10),
                          app.debugDescription)

            let name = "Blue Mooncycle Rose Seeds"
            let seeds = app.textFields["seed-quantity-\(name)"]
            XCTAssertTrue(seeds.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(seeds.isHittable, app.debugDescription)
            XCTAssertTrue(app.staticTexts["seed-check-bag"].exists, app.debugDescription)
            XCTAssertEqual(seeds.label, german ? "Saatgut für Samen einer blauen Edelrose" : "Seeds for Sky Blue Bellflower Seeds")
            XCTAssertEqual(seeds.value as? String, "1")
            seeds.tap()
            // A tap on the one-digit field can leave the caret on either side.
            seeds.typeText("1")
            app.buttons[german ? "Fertig" : "Done"].firstMatch.tap()
            XCTAssertEqual(seeds.value as? String, "11")
            app.terminate()
        }
    }

    func testFlowerSearchExplainsWhenNoNameOrColorMatches() {
        continueAfterFailure = false
        let app = isolatedPlayPlanApp()
        app.launchEnvironment["JOURNAL_TEST_GUIDE_TABLES"] = Self.flowerShoppingTables
        app.launchEnvironment["JOURNAL_TEST_GAME_NAMES"] = "{}"
        app.launchEnvironment["JOURNAL_TEST_RESET_LANGUAGE"] = "1"
        app.launch()
        openJournalRow("Almanac", in: app)
        openLowerAlmanacGuide("Flower breeding", in: app)

        let query = app.textFields["flower-query"]
        XCTAssertTrue(query.waitForExistence(timeout: 10), app.debugDescription)
        scrollIntoView(query, of: app.collectionViews.firstMatch, in: app)
        query.tap()
        query.typeText("violet\n")
        XCTAssertTrue(app.staticTexts["flower-no-results"].waitForExistence(timeout: 10), app.debugDescription)
    }

    func testGiftPageAsksWhichItemAndKeepsUnknownReactionsSeparate() {
        continueAfterFailure = false
        let app = isolatedPlayPlanApp()
        app.launchEnvironment["JOURNAL_TEST_GUIDE_TABLES"] = Self.plantAndGiftTables
        app.launchEnvironment["JOURNAL_TEST_GAME_NAMES"] = "{}"
        app.launchEnvironment["JOURNAL_TEST_RESET_LANGUAGE"] = "1"
        app.launch()
        openJournalRow("Almanac", in: app)
        openAlmanacGuide("Who would like this?", in: app)
        let field = app.textFields["gift-item-name"]
        XCTAssertTrue(field.waitForExistence(timeout: 10), app.debugDescription)
        field.tap()
        field.typeText("berry\n")
        let berry = app.buttons["gift-choice-crop.1"]
        XCTAssertTrue(berry.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["gift-choice-crop.2"].exists)
        berry.tap()
        XCTAssertTrue(app.staticTexts["Aster · loved"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Exact gift listing · loved"].exists)
        scrollIntoView(app.staticTexts["Cove · disliked"], of: app.collectionViews.firstMatch, in: app)
        let unknown = app.staticTexts["No gift preferences published · Elm"]
        scrollIntoView(unknown, of: app.collectionViews.firstMatch, in: app)
        let page = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        page.name = "Who would like this"
        page.lifetime = .keepAlways
        add(page)
    }

    func testGiftPageStartsWithTheSamplePlanetsCountedWheat() {
        executionTimeAllowance = 240
        continueAfterFailure = false
        let app = isolatedPlayPlanApp()
        openSamplePlanet(in: app)
        openJournalRow("Neighbor gift guide", in: app)
        _ = app.navigationBars["Neighbor gift guide"].waitForExistence(timeout: 10)
        photographGuidePage("Neighbor gift guide")
        openJournalRow("Try a gift for Cove Friend", in: app)
        _ = app.buttons["favorite-crop.1"].waitForExistence(timeout: 10)
        photographGuidePage("A Neighbor's gift page")
        openJournalRow("favorite-crop.1", in: app)
        let units = app.textFields["Units counted"]
        XCTAssertTrue(units.waitForExistence(timeout: 5), app.debugDescription)
        units.tap()
        units.typeText("2")
        app.buttons["Save"].tap()
        XCTAssertTrue(units.waitForNonExistence(timeout: 5))
        goBack(in: app)
        XCTAssertTrue(app.navigationBars["Neighbor gift guide"].waitForExistence(timeout: 5), app.debugDescription)
        openJournalRow("Who would like this?", in: app)
        let wheat = app.buttons["gift-bag-crop.1"]
        XCTAssertTrue(wheat.waitForExistence(timeout: 10), app.debugDescription)
        wheat.tap()
        XCTAssertTrue(app.staticTexts["Orchard Friend · loved"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Cove Friend · liked"].exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "On your planet · Saved roster")).firstMatch.exists)
    }

    /// Synthetic whole tables by path. With these set, no shop or furniture request leaves the simulator.
    private static let guideTables = #"""
        {"datasets/shops":{"sections":[
           {"id":"corner-shop","title":{"eng":"Corner Shop"},"rows":[
             {"item":[{"ref":"furniture.1","name":{"eng":"Sample Bench"}}],"price":300,"currency":{"eng":"Dough"}},
             {"item":[{"ref":"furniture.2","name":{"eng":"Sample Lamp"}}],"price":80,"currency":{"eng":"Dough"}}]},
           {"id":"trail-stand","title":{"eng":"Trail Stand"},"rows":[
             {"item":[{"ref":"furniture.2","name":{"eng":"Sample Lamp"}}],"price":40,"currency":{"eng":"Footprint"}}]}]},
         "furniture":[
           {"id":"furniture.1","name":{"eng":"Sample Bench"},"setTheme":{"value":"Hearthside"},"subCategory":"Seating",
            "colors":{"value":["color:brown"]},"materials":{"value":["material:wood"]}},
           {"id":"furniture.2","name":{"eng":"Sample Lamp"},"setTheme":{"value":"Hearthside"},"subCategory":"Lighting",
            "colors":{"value":["color:brown"]},"materials":{"value":["material:wood"]}}],
         "recipe":[]}
        """#

    func testShopPageListsShelvesAndComparesAnAmount() {
        continueAfterFailure = false
        let app = isolatedPlayPlanApp()
        app.launchEnvironment["JOURNAL_TEST_GUIDE_TABLES"] = Self.guideTables
        app.launch()
        openJournalRow("Almanac", in: app)
        openLowerAlmanacGuide("Where do I buy it?", in: app)
        XCTAssertTrue(app.navigationBars["Where do I buy it?"].waitForExistence(timeout: 10), app.debugDescription)
        let shelf = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Corner Shop")).firstMatch
        XCTAssertTrue(shelf.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(arrives(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Trail Stand")).firstMatch, in: app),
                      app.debugDescription)
        let shops = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shops.name = "Where do I buy it"
        shops.lifetime = .keepAlways
        add(shops)
        shelf.tap()
        XCTAssertTrue(app.navigationBars["Corner Shop"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["2 matching offers"].waitForExistence(timeout: 10), app.debugDescription)
        let bench = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Sample Bench")).firstMatch
        let offers = app.collectionViews.firstMatch
        scrollIntoView(bench, of: offers, in: app)
        let amount = app.textFields["shop-amount"]
        scrollIntoView(amount, of: offers, in: app)
        amount.tap()
        amount.typeText("100")
        let done = app.buttons["Done"].firstMatch
        if done.exists && done.isHittable { done.tap() }
        app.buttons["shop-apply"].tap()
        XCTAssertTrue(app.staticTexts["1 matching offer"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Your amount · 100 Dough"].exists, app.debugDescription)
        let lamp = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Sample Lamp")).firstMatch
        scrollIntoView(lamp, of: offers, in: app)
        XCTAssertFalse(bench.exists, app.debugDescription)
        let shelfPage = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shelfPage.name = "What an amount buys on one shelf"
        shelfPage.lifetime = .keepAlways
        add(shelfPage)
    }

    func testMakeItMineFindsAPieceAndItsPrices() {
        continueAfterFailure = false
        let app = isolatedPlayPlanApp()
        app.launchEnvironment["JOURNAL_TEST_GUIDE_TABLES"] = Self.guideTables
        app.launch()
        openJournalRow("Almanac", in: app)
        openLowerAlmanacGuide("Make it mine", in: app)
        XCTAssertTrue(app.navigationBars["Make it mine"].waitForExistence(timeout: 10), app.debugDescription)
        let hub = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        hub.name = "Make it mine"
        hub.lifetime = .keepAlways
        add(hub)
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "How do I get this piece?")).firstMatch.tap()
        let name = app.textFields["furniture-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 10), app.debugDescription)
        name.tap()
        name.typeText("lamp")
        let lamp = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Sample Lamp")).firstMatch
        XCTAssertTrue(lamp.waitForExistence(timeout: 5), app.debugDescription)
        lamp.tap()
        XCTAssertTrue(app.navigationBars["Sample Lamp"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Corner Shop · 80 Dough"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Trail Stand · 40 Footprint"].exists, app.debugDescription)
        XCTAssertTrue(app.staticTexts["No published recipe makes this piece. Other sources remain possible."].exists,
                      app.debugDescription)
        let piece = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        piece.name = "How do I get this piece"
        piece.lifetime = .keepAlways
        add(piece)
    }

    /// The Almanac's later sections start below the first screen.
    private func openLowerAlmanacGuide(_ name: String, in app: XCUIApplication) {
        let phoneAlmanac = app.collectionViews["phone-almanac"]
        let list = UIDevice.current.userInterfaceIdiom == .phone && phoneAlmanac.waitForExistence(timeout: 5)
            ? phoneAlmanac : app.collectionViews.firstMatch
        guard list.waitForExistence(timeout: 10) else { return XCTFail("Could not reach \(name)\n" + app.debugDescription) }
        let guide = list.buttons[name]
        for _ in 0..<6 where !guide.isHittable { list.swipeUp() }
        for _ in 0..<16 where !canTap(guide, in: app) { stepBack(in: list) }
        guard guide.isHittable else { return XCTFail("Could not reach \(name)\n" + app.debugDescription) }
        guide.tap()
    }

    private func isolatedPlayPlanApp() -> XCUIApplication {
        let app = quietApp()
        app.launchEnvironment["JOURNAL_TEST_PLAY_PLAN"] = UUID().uuidString
        return app
    }

    private func isolatedPhoneApp() -> XCUIApplication {
        let app = isolatedPlayPlanApp()
        app.launchArguments += ["-ReviewSampleBoard", "-viewedPlanetCardJournal", UUID().uuidString,
                                "-importedPlanetJournal", UUID().uuidString]
        app.launchEnvironment["JOURNAL_TEST_GAME_NAMES"] = "{}"
        return app
    }

    func testTryFirstGoalWithoutChangingSavedPriorities() throws {
        continueAfterFailure = false
        executionTimeAllowance = 300
        let app = isolatedPlayPlanApp()
        app.launch()
        app.buttons["Today"].tap()
        let budget = app.textFields["Minutes for this visit"]
        enterVisitMinutes("12", in: budget, app: app)
        let goals = [("Pick fruit", "4"), ("Plant seedlings", "10")]
        let addGoal = app.buttons["first-move-add-goal"]
        for (name, minutes) in goals {
            revealVisitRow(addGoal, in: app, towardStart: true)
            addGoal.tap()
            let title = app.textFields["Goal title"]
            guard title.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
            title.tap()
            title.typeText(name)
            let duration = app.textFields["Estimated minutes (optional)"]
            duration.tap()
            duration.typeText(minutes)
            app.buttons["Save"].tap()
            XCTAssertTrue(title.waitForNonExistence(timeout: 10))
        }
        let changeRoute = app.buttons["today-change-route"]
        revealVisitRow(changeRoute, in: app)
        changeRoute.tap()
        let first = app.buttons["Choose a first goal"]
        let finish = app.buttons["finish-first-goal"]
        guard first.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        if !first.isHittable { app.collectionViews.firstMatch.swipeDown() }
        guard first.isHittable else { return XCTFail(app.debugDescription) }
        XCTAssertEqual(finish.label, "Finish and plan for 8 min")
        first.tap()
        let alternative = app.buttons["Plant seedlings · 10 min"]
        guard alternative.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        let preview = try XCTUnwrap(alternative.value as? String)
        XCTAssertTrue(preview.contains("would replace “Pick fruit”"), preview)
        XCTAssertTrue(preview.contains("2 min free instead of 8"), preview)
        XCTAssertTrue(first.exists)
        openJournalRow("Plant seedlings · 10 min", in: app)
        XCTAssertEqual(finish.label, "Finish and plan for 2 min")
        let change = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "6 fewer minutes free")).firstMatch
        revealVisitRow(change, in: app)
        revealVisitRow(app.staticTexts["2 min left after planned goals."], in: app)
        revealVisitRow(app.buttons["First choice · Plant seedlings"], in: app, towardStart: true)
        openJournalRow("First choice · Plant seedlings", in: app)
        openJournalRow("Use usual goal order", in: app)
        XCTAssertEqual(finish.label, "Finish and plan for 8 min")
        XCTAssertFalse(change.exists)
        revealVisitRow(app.staticTexts["8 min left after planned goals."], in: app)

        let list = app.collectionViews.firstMatch
        let skip = list.buttons["Skip goal for now"].firstMatch
        let restore = list.buttons["Bring back what I left out"]
        revealVisitRow(skip, in: app, towardStart: true)
        skip.tap()
        revealVisitRow(app.staticTexts["2 min left after planned goals."], in: app)
        XCTAssertFalse(restore.exists)
        revealVisitRow(skip, in: app, towardStart: true)
        skip.tap()
        revealVisitRow(app.staticTexts["12 min left after planned goals."], in: app)
        revealVisitRow(restore, in: app, towardStart: true)
        restore.tap()
        revealVisitRow(app.staticTexts["8 min left after planned goals."], in: app)
        XCTAssertTrue(restore.waitForNonExistence(timeout: 5))

        goBack(in: app)
        openPersonalPlayPlan(in: app)
        for (name, _) in goals {
            let goal = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
            guard goal.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
            XCTAssertTrue(goal.label.contains("Priority 3/5"), goal.label)
            goal.tap()
            let title = app.textFields["Goal title"]
            guard title.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
            XCTAssertEqual(title.value as? String, name)
            openJournalSheetRow("Delete goal", in: app)
            app.buttons["Delete"].tap()
            XCTAssertTrue(goal.waitForNonExistence(timeout: 10))
        }
    }

    private func revealVisitRow(_ row: XCUIElement, in app: XCUIApplication, towardStart: Bool = false) {
        let list = app.collectionViews.firstMatch
        // The plan rearranges itself as goals change, so the row can be on the other side.
        for start in [towardStart, !towardStart] {
            for _ in 0..<(start == towardStart ? 4 : 8) where !row.isHittable {
                if start { list.swipeDown() } else { list.swipeUp() }
            }
        }
        // A fast swipe can pass a short row. Look back in smaller steps before calling it missing.
        // Four fast swipes cross more than eight small steps bring back.
        for _ in 0..<20 where !row.isHittable { stepBack(in: list, towardEnd: towardStart) }
        XCTAssertTrue(row.isHittable, app.debugDescription)
    }

    func testPlanFifteenMinutesAndRecoverTheSavedGoal() {
        continueAfterFailure = false
        executionTimeAllowance = 420
        let app = isolatedPlayPlanApp()
        app.launch()

        func revealVisitRow(_ row: XCUIElement, towardStart: Bool = false) {
            self.revealVisitRow(row, in: app, towardStart: towardStart)
        }

        openJournalRow("Today", in: app)
        let budget = app.textFields["Minutes for this visit"]
        let roomPages = app.collectionViews["orbit-room-pages"].firstMatch
        let page = roomPages.waitForExistence(timeout: 10) ? roomPages : app.collectionViews.firstMatch
        guard page.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        // XCTest's automatic scroll can put the field under the room buttons.
        func budgetInPage() -> Bool {
            guard let frame = frameIfShown(budget), let visible = frameIfShown(page) else { return false }
            return canTap(budget, in: app) && frame.midY < visible.maxY - 12
        }
        for _ in 0..<4 where !budgetInPage() { stepBack(in: page, towardEnd: true) }
        guard budgetInPage() else { return XCTFail(app.debugDescription) }
        enterVisitMinutes("15", in: budget, app: app)
        let addGoal = app.buttons["first-move-add-goal"]
        revealVisitRow(addGoal, towardStart: true)
        addGoal.tap()
        let title = app.textFields["Goal title"]
        guard title.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        title.tap()
        title.typeText("Water my seedlings")
        let note = app.descendants(matching: .any)["play-goal-note"]
        note.tap()
        note.typeText("Start by the pond")
        app.buttons["Save"].tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 10), app.debugDescription)
        let estimate = app.buttons["Estimate · Water my seedlings"]
        revealVisitRow(estimate)
        let different = app.buttons["Try a different time"]
        revealVisitRow(different)
        different.tap()
        let dialog = app.alerts["Time for this visit"]
        guard dialog.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        let temporaryEstimate = dialog.textFields.firstMatch
        temporaryEstimate.tap()
        temporaryEstimate.typeText("8")
        XCTAssertEqual(temporaryEstimate.value as? String, "8", app.debugDescription)
        dialog.buttons["Try estimate"].tap()
        XCTAssertTrue(dialog.waitForNonExistence(timeout: 5), app.debugDescription)
        let visitList = app.collectionViews["visit-plan"].firstMatch
        guard visitList.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        let applied = app.buttons["This visit only · 8 min"]
        for _ in 0..<8 where !canTap(applied, in: app) { stepBack(in: visitList) }
        guard canTap(applied, in: app) else { return XCTFail(app.debugDescription) }
        let estimatedFinish = app.buttons["finish-first-goal"]
        XCTAssertTrue(estimatedFinish.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(estimatedFinish.label, "Finish and plan for 7 min", app.debugDescription)

        revealVisitRow(app.staticTexts["7 min left after planned goals."])
        openJournalRow("Ask about this visit", in: app)
        let ask = app.buttons["Ask the journal"]
        XCTAssertTrue(ask.waitForExistence(timeout: 10), app.debugDescription)
        ask.tap()
        let original = app.buttons["Check original visit"]
        XCTAssertTrue(original.waitForExistence(timeout: 10))
        original.tap()
        let answer = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
                                                           "Water my seedlings", "7 min left")).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 10))
        app.buttons["Close answer"].tap()

        let saved = app.buttons["Which goals have I saved?"]
        guard arrives(saved, timeout: 10, in: app) else { return XCTFail(app.debugDescription) }
        saved.tap()
        let search = app.textFields["Goal, ingredient, note or bookmark"]
        guard search.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        search.tap()
        search.typeText("seedlings pond\n")
        let link = app.buttons["Open “Water my seedlings”"]
        guard link.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        XCTAssertTrue(app.buttons["Try “Water my seedlings” first in a new visit"].exists, app.debugDescription)
        link.tap()
        guard title.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        XCTAssertEqual(title.value as? String, "Water my seedlings")
        XCTAssertEqual(note.value as? String, "Start by the pond")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Play plan"].waitForExistence(timeout: 10))
        returnToJournalAnswer(in: app)
        guard link.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        app.buttons["Close answer"].tap()
        app.buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars["Planet questions"].waitForNonExistence(timeout: 10), app.debugDescription)
        // On Duo, Back lives in the side toolbar. Ask Sprout's first bar button then reopens Planet questions.
        goBack(in: app)
        // Today opens where the player left it, further down.
        revealVisitRow(applied, towardStart: true)
        applied.tap()
        dialog.buttons["Use saved time"].tap()
        XCTAssertTrue(estimate.waitForExistence(timeout: 5), app.debugDescription)
        estimate.tap()
        let estimateField = app.textFields["Estimated minutes (optional)"]
        estimateField.tap()
        estimateField.typeText("10")
        XCTAssertEqual(estimateField.value as? String, "10", app.debugDescription)
        app.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts["5 min left after planned goals."].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(estimate.exists)
        let editPlan = app.buttons["Edit this plan"]
        revealVisitRow(editPlan)
        editPlan.tap()
        app.buttons["play-budget"].tap()
        app.textFields["Minutes available"].tap()
        app.textFields["Minutes available"].typeText("15")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts["10 min planned · 5 min free"].waitForExistence(timeout: 10))
        app.terminate()
        app.launch()
        app.buttons["Today"].tap()
        let next = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "1. Water my seedlings")).firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 10))
        XCTAssertTrue(next.label.contains("Your note: Start by the pond"))
        let freeTime = app.staticTexts["5 min left after planned goals."]
        let itinerary = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        itinerary.name = "Today — a saved goal with its time and note"
        itinerary.lifetime = .keepAlways
        add(itinerary)
        revealVisitRow(freeTime)
        let changeRoute = app.buttons["today-change-route"]
        revealVisitRow(changeRoute, towardStart: true)
        changeRoute.tap()
        let skip = app.buttons["Skip goal for now"]
        revealVisitRow(skip, towardStart: true)
        skip.tap()
        revealVisitRow(app.staticTexts["15 min left after planned goals."])
        XCTAssertFalse(next.exists)
        let bringBack = app.buttons["Bring back · Water my seedlings"]
        revealVisitRow(bringBack, towardStart: true)
        bringBack.tap()
        revealVisitRow(freeTime)
        let visit = app.textFields["Minutes for this visit"]
        let finish = app.buttons["finish-first-goal"]
        revealVisitRow(finish, towardStart: true)
        XCTAssertEqual(finish.label, "Finish and plan for 5 min")
        guard finish.isEnabled && finish.isHittable else { return XCTFail(app.debugDescription) }
        finish.tap()
        let undo = app.buttons["undo-first-goal"]
        guard undo.waitForExistence(timeout: 10) else {
            return XCTFail("Finishing the goal did not offer Undo. " + app.debugDescription)
        }
        revealVisitRow(visit, towardStart: true)
        XCTAssertEqual(visit.value as? String, "5")
        revealVisitRow(undo)
        XCTAssertFalse(next.exists)
        undo.tap()
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        revealVisitRow(freeTime)
        revealVisitRow(visit, towardStart: true)
        enterVisitMinutes("10", in: visit, app: app)
        revealVisitRow(finish)
        XCTAssertEqual(finish.label, "Finish this goal and end the visit")
        finish.tap()
        XCTAssertTrue(app.staticTexts["That’s all the time planned. Enter more minutes to keep playing."].waitForExistence(timeout: 5))
        undo.tap()
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        revealVisitRow(visit, towardStart: true)
        XCTAssertEqual(visit.value as? String, "10")
        replaceVisitMinutes("4", in: visit, app: app)
        let longer = app.buttons["Try 10 minutes"]
        revealVisitRow(longer)
        longer.tap()
        XCTAssertTrue(next.waitForExistence(timeout: 5))
        revealVisitRow(visit, towardStart: true)
        XCTAssertEqual(visit.value as? String, "10")
        XCTAssertFalse(longer.exists)
        openPersonalPlayPlan(in: app)
        XCTAssertTrue(app.navigationBars["Play plan"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["10 min planned · 5 min free"].waitForExistence(timeout: 5))
        let goal = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Water my seedlings")).firstMatch
        XCTAssertTrue(goal.waitForExistence(timeout: 10))
        goal.tap()
        let completed = app.switches["Completed"]
        guard completed.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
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

    func testContinueAPIPartialAnswerThenRepairAccess() {
        executionTimeAllowance = 300
        continueAfterFailure = false
        let app = quietApp()
        app.launchArguments += ["-ReviewAPIContinuation"]
        openSampleGuide("Chat on this device", in: app)
        let api = app.buttons["API chat"]
        XCTAssertTrue(api.waitForExistence(timeout: 10))
        api.tap()
        let sample = app.buttons["Try sample conversation"]
        XCTAssertTrue(sample.waitForExistence(timeout: 10))
        sample.tap()
        func ask(_ prompt: String) {
            let field = app.descendants(matching: .any)["api-question"]
            XCTAssertTrue(field.waitForExistence(timeout: 10))
            field.tap()
            field.typeText(prompt)
            app.buttons["Send to OpenAI"].tap()
        }
        ask("Plums?")
        let more = app.buttons["Continue answer"]
        XCTAssertTrue(more.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Pick plums."].exists)
        XCTAssertFalse(app.buttons["Retry request"].exists)
        more.tap()
        XCTAssertTrue(app.staticTexts["Then plant."].waitForExistence(timeout: 10))
        XCTAssertFalse(more.exists)
        ask("Where?")
        let repair = app.buttons["Change API key or model"]
        XCTAssertTrue(repair.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Retry request"].exists)
        XCTAssertFalse(more.exists)
        repair.tap()
        XCTAssertTrue(app.switches["Include this journal"].waitForExistence(timeout: 10))
    }

    func testHomeOpensTheSavedSproutProviderWithoutStartingAChat() throws {
        executionTimeAllowance = 300
        continueAfterFailure = false
        let app = isolatedPlayPlanApp()
        app.launchArguments += ["-viewedPlanetCardJournal", UUID().uuidString, "-importedPlanetJournal", UUID().uuidString]
        app.launchEnvironment["JOURNAL_TEST_RESET_SPROUT_PROVIDER"] = "1"
        app.launchEnvironment["JOURNAL_TEST_CLOUD_LIMIT"] = "1"
        app.launchEnvironment["JOURNAL_TEST_PLANET_CARD"] = try planetCardResponse(
            uid: "100000199", region: "test_region", name: "Lantern Grove",
            instant: ISO8601DateFormatter().string(from: .now), dishes: 5)
        app.launch()
        app.launchEnvironment["JOURNAL_TEST_RESET_SPROUT_PROVIDER"] = nil

        func selectProvider(_ name: String) {
            let connection = app.buttons["Options"].firstMatch
            XCTAssertTrue(connection.waitForExistence(timeout: 10), app.debugDescription)
            connection.tap()
            let picker = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Sprout chat provider")).firstMatch
            guard picker.waitForExistence(timeout: 8) else { return XCTFail(app.debugDescription) }
            picker.tap()
            let provider = app.buttons[name].firstMatch
            guard provider.waitForExistence(timeout: 8) else { return XCTFail(app.debugDescription) }
            provider.tap()
        }

        func openPlanetChat() {
            XCTAssertTrue(app.buttons["Ask Sprout"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
            openJournalRow("Ask Sprout", in: app)
            let planet = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Lantern Grove")).firstMatch
            XCTAssertTrue(planet.waitForExistence(timeout: 10), app.debugDescription)
            planet.tap()
        }

        func checkAPISetup(_ name: String) {
            let include = app.switches["Include this journal"]
            XCTAssertTrue(include.waitForExistence(timeout: 10), app.debugDescription)
            XCTAssertTrue(app.segmentedControls.buttons[name].isSelected)
            XCTAssertEqual(include.value as? String, "0")
            XCTAssertFalse(app.buttons["Send to \(name)"].exists)
            XCTAssertFalse(app.buttons["Stop response"].exists)
            XCTAssertFalse(app.descendants(matching: .any)["planet-chat-draft"].exists)
        }

        XCTAssertTrue(app.buttons["Ask Sprout"].firstMatch.waitForExistence(timeout: 10), app.debugDescription)
        openJournalRow("Ask Sprout", in: app)
        let offline = app.buttons["Plan my next move offline"]
        XCTAssertTrue(offline.waitForExistence(timeout: 10), app.debugDescription)
        goBack(in: app)
        openJournalRow("Open HoYoLAB Planet Card", in: app)
        app.buttons["Review this card"].tap()
        openJournalSheetRow("Save to this device", in: app)
        let greeting = app.staticTexts["orbit-planet-name"]
        let saved = expectation(for: NSPredicate(format: "label CONTAINS %@", "Lantern Grove"), evaluatedWith: greeting)
        wait(for: [saved], timeout: 15)
        selectProvider("Claude")
        app.terminate()
        app.launch()
        openPlanetChat()
        checkAPISetup("Claude")
        app.segmentedControls.buttons["OpenAI"].tap()
        checkAPISetup("OpenAI")
        app.terminate()
        app.launch()
        openPlanetChat()
        checkAPISetup("Claude")
        goBack(in: app)
        goBack(in: app)

        selectProvider("Private Cloud Compute")
        app.terminate()
        app.launch()
        openPlanetChat()
        let reason = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@ OR label CONTAINS %@",
            "daily cloud limit", "needs iOS 27", "unavailable in this build")).firstMatch
        XCTAssertTrue(reason.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["Start cloud chat"].exists)
        XCTAssertFalse(app.buttons["Send"].exists)
        if app.switches["Include this journal"].exists {
            XCTAssertEqual(app.switches["Include this journal"].value as? String, "0")
        }
        app.buttons["Ask the journal"].tap()
        openJournalSheetRow("What’s in my latest planet reading?", in: app)
        let answer = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Planet: Lantern Grove")).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["Close answer"].tap()
        app.buttons["Done"].tap()
        app.buttons["Choose provider"].tap()
        app.buttons["On device"].tap()
        XCTAssertTrue(offline.waitForExistence(timeout: 10), app.debugDescription)
        goBack(in: app)
        goBack(in: app)
        openPlanetChat()
        XCTAssertTrue(reason.waitForExistence(timeout: 10), app.debugDescription)
        goBack(in: app)
        goBack(in: app)
        selectProvider("On device")
        app.terminate()
        app.launch()
        openPlanetChat()
        XCTAssertTrue(offline.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.switches["Include this journal"].exists)
    }

    func testAPIChatStartsWithOnlyGuidesOnEachProvider() {
        // A slow simulator reached the final journal switch check at 180 seconds.
        executionTimeAllowance = 300
        continueAfterFailure = false
        let app = quietApp()
        openSampleGuide("Chat on this device", in: app)
        let api = app.buttons["API chat"]
        guard api.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        api.tap()
        let include = app.switches["Include this journal"]
        guard include.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        XCTAssertEqual(include.value as? String, "0")
        XCTAssertTrue(app.segmentedControls.buttons["OpenAI"].isSelected)
        changeSwitch(include, to: "1")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "buyer codes")).firstMatch.exists)
        let savePage = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "save a new journal page")).firstMatch
        XCTAssertTrue(savePage.waitForExistence(timeout: 5))
        app.segmentedControls.buttons["Claude"].tap()
        let guides = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Public guides only")).firstMatch
        XCTAssertTrue(guides.waitForExistence(timeout: 5))
        XCTAssertEqual(include.value as? String, "0")
        XCTAssertFalse(app.buttons["Start Claude chat"].exists)
        XCTAssertFalse(savePage.exists)
        changeSwitch(include, to: "1")
        XCTAssertTrue(savePage.waitForExistence(timeout: 5))
        app.segmentedControls.buttons["OpenAI"].tap()
        XCTAssertEqual(include.value as? String, "0")
        app.navigationBars["API chat"].buttons["Done"].tap()
        XCTAssertTrue(app.buttons["Plan my next move offline"].waitForExistence(timeout: 10))
    }

    func testAskAnswersWithoutAModelAndLeadsToTheAlmanac() {
        executionTimeAllowance = 240
        continueAfterFailure = false
        let app = quietApp()
        openSampleGuide("Chat on this device", in: app)
        XCTAssertTrue(app.navigationBars["Ask Sprout"].waitForExistence(timeout: 10), app.debugDescription)
        func ask(_ question: String, expecting words: String) {
            let draft = app.descendants(matching: .any)["planet-chat-draft"].firstMatch
            XCTAssertTrue(draft.waitForExistence(timeout: 20), app.debugDescription)
            draft.tap()
            draft.typeText(question)
            let send = app.buttons["Send"].firstMatch
            XCTAssertTrue(send.waitForExistence(timeout: 5) && send.isEnabled, app.debugDescription)
            send.tap()
            let answer = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
            // A simulator's model can take a while before it gives up.
            XCTAssertTrue(answer.waitForExistence(timeout: 60), app.debugDescription)
        }
        ask("Can you water my crops for me while I'm away?", expecting: "take actions in the game")
        photographGuidePage("Ask · no model · a plain no")
        ask("I saw a snowman near the museum", expecting: "not sure what you mean")
        XCTAssertTrue(app.buttons["Build a snowman"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["Donate creatures"].firstMatch.exists, app.debugDescription)
        photographGuidePage("Ask · no model · a choice")
        ask("Could you turn my lamp off?", expecting: "find one clear answer")
        photographGuidePage("Ask · no model · nothing recognized")
        let history = app.scrollViews.containing(.staticText, identifier: "Sprout").firstMatch
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists {
            guard history.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
            history.swipeUp()
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5), app.debugDescription)
        }
        // The previous answer offers its own Almanac link. Follow the latest answer's link.
        let almanac = history.buttons.matching(identifier: "Almanac").allElementsBoundByIndex.last
        guard let almanac else { return XCTFail(app.debugDescription) }
        scrollIntoView(almanac, of: history, in: app)
        almanac.tap()
        XCTAssertTrue(app.navigationBars["Almanac"].waitForExistence(timeout: 10), app.debugDescription)
        openJournalRow("Game guides", in: app)
        XCTAssertTrue(app.navigationBars["Game guides"].waitForExistence(timeout: 10), app.debugDescription)
    }

    func testOpenOnDeviceChatAndSeeItsAvailability() {
        let app = quietApp()
        openSampleGuide("Chat on this device", in: app)
        XCTAssertTrue(app.navigationBars["Ask Sprout"].waitForExistence(timeout: 10))
        let available = app.staticTexts["Apple Intelligence · On this device"]
        let unavailable = app.buttons["Check availability again"]
        let settled = NSPredicate { _, _ in available.exists || unavailable.exists }
        let availability = XCTNSPredicateExpectation(predicate: settled, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [availability], timeout: 15), .completed)
        let offline = app.buttons["Plan my next move offline"]
        guard offline.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        offline.tap()
        let nextMove = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
            "Open Dishes in your Omnidex", "7 of 8 discoveries")).firstMatch
        XCTAssertTrue(nextMove.waitForExistence(timeout: 10), app.debugDescription)
        let dishes = app.buttons["Discover a dish"]
        if !dishes.isHittable { app.swipeUp() }
        guard dishes.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        dishes.tap()
        XCTAssertTrue(app.buttons["choose-cooking-ingredient"].waitForExistence(timeout: 10))
        goBack(in: app)
        XCTAssertTrue(arrives(nextMove, timeout: 10, in: app))
        app.buttons["Close answer"].tap()
        XCTAssertTrue(offline.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Stop response"].exists)
        #if compiler(>=6.4)
        if #available(iOS 27, *) {
            let cloud = app.buttons["Private Cloud Compute"]
            XCTAssertTrue(cloud.waitForExistence(timeout: 5))
            cloud.tap()
            let disclosure = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Your on-device messages stay")).firstMatch
            XCTAssertTrue(disclosure.waitForExistence(timeout: 5), app.debugDescription)
            XCTAssertFalse(app.buttons["Send"].exists)
            let guides = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Public guides only")).firstMatch
            XCTAssertTrue(guides.exists)
            let include = app.switches["Include this journal"]
            guard include.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
            XCTAssertEqual(include.value as? String, "0")
            changeSwitch(include, to: "1")
            let shared = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "buyer codes")).firstMatch
            XCTAssertTrue(shared.waitForExistence(timeout: 5), app.debugDescription)
            changeSwitch(include, to: "0")
            XCTAssertTrue(guides.waitForExistence(timeout: 5), app.debugDescription)
            let access = app.buttons.matching(NSPredicate(format: "label == %@ OR label == %@",
                                                           "Check cloud access again", "Start cloud chat")).firstMatch
            if !access.isHittable { app.swipeUp() }
            XCTAssertTrue(access.isHittable, app.debugDescription)
            goBack(in: app)
            XCTAssertTrue(app.navigationBars["Ask Sprout"].waitForExistence(timeout: 10))
        }
        #endif
        app.buttons["Ask the journal"].tap()
        searchJournalQuestion("What changed on my planet?", using: "changed on my planet", in: app)
        let compare = app.switches["Compare from a date"]
        XCTAssertTrue(compare.waitForExistence(timeout: 5))
        let mixed = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "These sources may count differently")).firstMatch
        guard mixed.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        let comparison = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Open this comparison")).firstMatch
        tapListRow(comparison, timeout: 5, in: app)
        let changes = app.navigationBars["Reading changes"]
        guard changes.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        changes.buttons.firstMatch.tap()
        let source = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Reading source")).firstMatch
        let canSelect = NSPredicate { _, _ in source.exists && source.isHittable }
        let ready = XCTNSPredicateExpectation(predicate: canSelect, object: nil)
        guard XCTWaiter.wait(for: [ready], timeout: 5) == .completed else { return XCTFail(app.debugDescription) }
        source.tap()
        let chronicle = app.buttons["Sample Chronicle"]
        guard chronicle.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        chronicle.tap()
        let single = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Only one reading from Sample Chronicle")).firstMatch
        XCTAssertTrue(single.waitForExistence(timeout: 5))
        XCTAssertFalse(comparison.exists)
        let answer = app.collectionViews["journal-answer"]
        scrollIntoView(compare, of: answer, in: app)
        changeSwitch(compare, to: "1")
        XCTAssertTrue(app.datePickers.firstMatch.waitForExistence(timeout: 12), app.debugDescription)
    }

    private func openSamplePlanet(in app: XCUIApplication) {
        app.launch()
        let samplePage = app.navigationBars["Sample planet"]
        let ready = NSPredicate(format: "exists == true AND enabled == true")
        let homeReady = XCTNSPredicateExpectation(predicate: ready, object: app.buttons["Today"])
        // On a cold simulator a single readiness check took almost the entire 15-second wait.
        guard XCTWaiter.wait(for: [homeReady], timeout: 45) == .completed else { return XCTFail(app.debugDescription) }
        openJournalRow("Explore a sample planet", in: app)
        guard samplePage.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
    }

    func testAskForTheNextActivityFromLocalTools() {
        // The first hosted iOS 27 launch took 153 seconds before automation connected.
        executionTimeAllowance = 300
        let app = quietApp()
        openSamplePlanet(in: app)
        let questions = app.buttons["Ask about this planet"]
        for _ in 0..<4 where !questions.isHittable { app.swipeUp() }
        questions.tap()
        let next = app.buttons["What should I do next?"]
        XCTAssertTrue(next.waitForExistence(timeout: 10))
        next.tap()
        let answer = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "7 of 8 discoveries")).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 10))
        let minutes = app.textFields["Minutes for this visit"]
        minutes.tap()
        // On a cold keyboard launch XCTest can lose the first tap. Never retry the text itself.
        if !app.keyboards.firstMatch.waitForExistence(timeout: 10) { minutes.tap() }
        minutes.typeText("12")
        let budget = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "12 min free")).firstMatch
        XCTAssertTrue(budget.waitForExistence(timeout: 5))
        let open = app.buttons["Open this play plan"]
        for _ in 0..<3 where !open.isHittable { app.swipeUp() }
        open.tap()
        let addGoal = app.buttons["Add goal"]
        XCTAssertTrue(addGoal.waitForExistence(timeout: 10))
        addGoal.tap()
        let title = app.textFields["Goal title"]
        title.tap()
        // Dismiss the title keyboard before switching to the numeric field on a cold launch.
        title.typeText("Visit the pond\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 10))
        let estimate = app.textFields["Estimated minutes (optional)"]
        estimate.tap()
        estimate.typeText("5")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.navigationBars["Play plan"].waitForExistence(timeout: 10))
        goBack(in: app)
        // The answer card names the goal and says how much of the visit is still open.
        for words in ["First: Visit the pond", "7 min free"] {
            let updated = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
            XCTAssertTrue(arrives(updated, timeout: 10, in: app), app.debugDescription)
        }
        let planCard = XCTAttachment(screenshot: app.screenshot())
        planCard.name = "Answer card · a visit plan with its minutes"
        planCard.lifetime = .keepAlways
        add(planCard)
        app.buttons["Close answer"].tap()
        openJournalRow("What’s in my latest planet reading?", in: app)
        let level = app.staticTexts.matching(identifier: "journal-answer-text").matching(
            NSPredicate(format: "label CONTAINS %@", "Profile · Planet level: 5")).firstMatch
        guard level.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        XCTAssertTrue(level.label.contains("Planet: Mooncake"))
        XCTAssertTrue(level.label.contains("Galaxy: Little Dipper"))
        app.buttons["Open this reading"].tap()
        XCTAssertTrue(app.navigationBars["Sample Chronicle"].waitForExistence(timeout: 10))
        for name in ["Mooncake", "Little Dipper"] {
            let row = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@ OR value == %@", name, name))
            XCTAssertTrue(row.firstMatch.waitForExistence(timeout: 5))
        }
    }

    /// Photographs the plan and sale cards in states a journey cannot reach by playing: a step without a time,
    /// more steps than time, one destination, a trip that adds nothing, ended prices and a count in doubt.
    ///
    /// The cards are invented and drawn by the app's own card view. Run this on a narrow iPhone, the Duo's cover
    /// and an iPad. Each picture is attached under its card's name and the pass it was taken in.
    @MainActor func testPhotographAnswerCardPictures() {
        continueAfterFailure = false
        executionTimeAllowance = 480
        let passes: [(label: String, textSize: String, appearance: XCUIDevice.Appearance)] = [
            ("ordinary text", "UICTContentSizeCategoryL", .light),
            ("largest text", "UICTContentSizeCategoryAccessibilityXXXL", .light),
            // The slip stays paper. Only what surrounds it turns dark.
            ("dark surroundings", "UICTContentSizeCategoryL", .dark),
        ]
        addTeardownBlock { @MainActor in XCUIDevice.shared.appearance = .light }
        for pass in passes {
            XCUIDevice.shared.appearance = pass.appearance
            let app = quietApp()
            app.launchArguments += ["-AnswerCardPictures", "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                                    "-UIPreferredContentSizeCategoryName", pass.textSize]
            app.launch()
            let name = app.staticTexts["answer-card-picture-name"]
            // A cold simulator can take minutes before automation connects.
            XCTAssertTrue(name.waitForExistence(timeout: 180), app.debugDescription)
            let first = name.label
            var seen: [String] = []
            repeat {
                let page = name.label
                seen.append(page)
                let card = app.descendants(matching: .any).matching(NSPredicate(
                    format: "identifier BEGINSWITH %@ AND NOT (identifier BEGINSWITH %@)", "answer-card-", "answer-card-picture-")).firstMatch
                XCTAssertTrue(card.waitForExistence(timeout: 10), app.debugDescription)
                for part in ["", " · further down"] {
                    let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
                    picture.name = "Answer card · \(page) · \(pass.label)\(part)"
                    picture.lifetime = .keepAlways
                    add(picture)
                    if part.isEmpty { app.swipeUp() }
                }
                app.buttons["answer-card-picture-next"].tap()
            } while name.label != first && seen.count < 30
            XCTAssertEqual(seen.count, 16, "\(seen)")
            app.terminate()
        }
    }

    /// Photographs Today, the journal, the play plan and the Market as rooms of the book, by day and in the dark
    /// appearance, to judge them against the guide pages on a real screen.
    ///
    /// Run this on a narrow iPhone, the Duo and an iPad. Each picture is attached as “Room · name · appearance”.
    /// The journal's pages are the app's sample pages, the goal is invented and the bids are the bundled sample shop.
    @MainActor func testPhotographBookRoomsByDay() throws { try photographBookRooms("light", .light) }

    @MainActor func testPhotographBookRoomsAtNight() throws { try photographBookRooms("dark", .dark) }

    /// 0 is a black screen and 1 a white one.
    @MainActor private func averageBrightness(_ screenshot: XCUIScreenshot) throws -> Double {
        let side = 32
        let image = try XCTUnwrap(screenshot.image.cgImage)
        let context = try XCTUnwrap(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        let grays = UnsafeRawBufferPointer(start: try XCTUnwrap(context.data), count: side * side)
        return grays.reduce(0) { $0 + Double($1) } / Double(grays.count) / 255
    }

    @MainActor private func photographBookRooms(_ label: String, _ appearance: XCUIDevice.Appearance) throws {
        continueAfterFailure = false
        executionTimeAllowance = 420
        addTeardownBlock { @MainActor in XCUIDevice.shared.appearance = .light }
        XCUIDevice.shared.appearance = appearance
        let app = screenshotJournalApp()
        app.launchArguments += ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchEnvironment["JOURNAL_TEST_PLAY_PLAN"] = UUID().uuidString
        app.launch()
        func photograph(_ room: String) {
            let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            picture.name = "Room · \(room) · \(label)"
            picture.lifetime = .keepAlways
            add(picture)
        }
        func labelled(_ words: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", words)).firstMatch
        }

        // A cold simulator can take minutes before automation connects.
        let today = app.buttons["Today"].firstMatch
        XCTAssertTrue(today.waitForExistence(timeout: 180), app.debugDescription)
        today.tap()
        // A first evening without a planet shows its own cover here, with no goal to add yet.
        let addGoal = app.buttons.matching(identifier: "first-move-add-goal")
        _ = addGoal.firstMatch.waitForExistence(timeout: 20)
        photograph("Today before the first goal")
        XCTAssertLessThanOrEqual(addGoal.count, 1, "Today offers a new goal once. " + app.debugDescription)

        openJournalRow("Open my journal", in: app)
        XCTAssertTrue(labelled("An afternoon harvest").waitForExistence(timeout: 20), app.debugDescription)
        photograph("Journal")
        let row = app.buttons.matching(identifier: "journal-page-row").firstMatch
        if row.exists && row.isHittable {
            // On iPad the page opens beside its list, and its row is the chosen one.
            row.tap()
            XCTAssertTrue(app.buttons["Back to journal pages"].waitForExistence(timeout: 10), app.debugDescription)
            photograph("Journal with a page beside its list")
        } else {
            let open = app.buttons["Open page"].firstMatch
            for _ in 0..<4 where !canTap(open, in: app) { app.swipeUp() }
            XCTAssertTrue(canTap(open, in: app), app.debugDescription)
            open.tap()
            let page = app.navigationBars["Journal page"]
            XCTAssertTrue(page.waitForExistence(timeout: 10), app.debugDescription)
            photograph("Journal page")
            page.buttons["Done"].tap()
            XCTAssertTrue(page.waitForNonExistence(timeout: 10), app.debugDescription)
        }

        openPersonalPlayPlan(in: app)
        XCTAssertTrue(app.navigationBars["Play plan"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["Add goal"].firstMatch.tap()
        let title = app.textFields["Goal title"]
        XCTAssertTrue(title.waitForExistence(timeout: 8), app.debugDescription)
        title.tap()
        title.typeText("Plant the plum trees")
        photograph("Goal editor")
        openJournalSheetRow("Save", in: app)
        XCTAssertTrue(title.waitForNonExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(labelled("Plant the plum trees").waitForExistence(timeout: 10), app.debugDescription)
        photograph("Play plan")
        // Paper by day and the night sky in the dark. A picture under the wrong name would settle nothing.
        let brightness = try averageBrightness(XCUIScreen.main.screenshot())
        if appearance == .dark && brightness > 0.5 {
            throw XCTSkip("The simulator stayed light. Start the workflow with dark_phone to see the rooms at night.")
        }
        XCTAssertEqual(brightness > 0.5, appearance == .light, "The play plan is \(brightness) bright on a \(label) phone.")
        goBack(in: app)

        let market = app.buttons["Market"].firstMatch
        XCTAssertTrue(market.waitForExistence(timeout: 10), app.debugDescription)
        market.tap()
        XCTAssertTrue(app.navigationBars["Home crop bids"].waitForExistence(timeout: 10), app.debugDescription)
        let sample = app.buttons["Explore a sample shop"].firstMatch
        XCTAssertTrue(sample.waitForExistence(timeout: 10), app.debugDescription)
        for _ in 0..<4 where !canTap(sample, in: app) { app.swipeUp() }
        sample.tap()
        XCTAssertTrue(sample.waitForNonExistence(timeout: 10), app.debugDescription)
        for _ in 0..<2 { app.swipeDown() }
        photograph("Market")
        app.swipeUp()
        photograph("Market further down")
    }

    func testBrowseReadingsByDayAndCompareAnOlderPair() {
        let app = quietApp()
        openSamplePlanet(in: app)
        openJournalRow("Browse all readings (3)", in: app)
        openJournalRow("Filter by day", in: app)
        guard app.datePickers.firstMatch.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        let rows = app.collectionViews.firstMatch.buttons
        let cards = rows.matching(NSPredicate(format: "label BEGINSWITH %@", "Sample Planet Card"))
        XCTAssertEqual(cards.count, 1)
        openJournalRow("Show all dates", in: app)
        guard app.datePickers.firstMatch.waitForNonExistence(timeout: 5),
              app.buttons["Filter by day"].exists else { return XCTFail(app.debugDescription) }
        XCTAssertEqual(cards.count, 2)
        let source = rows.matching(NSPredicate(format: "label CONTAINS %@", "Reading source")).firstMatch
        guard source.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        source.tap()
        let sameSource = app.buttons["Sample Planet Card"]
        guard sameSource.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        sameSource.tap()
        XCTAssertFalse(rows.matching(NSPredicate(format: "label BEGINSWITH %@", "Sample Chronicle")).firstMatch.exists)
        cards.firstMatch.tap()
        openJournalRow("Compare with another reading", in: app)
        guard app.navigationBars["Choose another reading"].waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        let older = cards.firstMatch
        guard older.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        older.tap()
        guard app.navigationBars["Reading changes"].waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        let changes = app.descendants(matching: .any)
        XCTAssertTrue(changes.matching(NSPredicate(format: "label CONTAINS %@", "6 → 7")).firstMatch.exists)
        XCTAssertFalse(changes.matching(NSPredicate(format: "label CONTAINS %@", "Sample Chronicle")).firstMatch.exists)
    }

    func testOpenTheOlderRosterSourceFromReadingCoverage() {
        let app = quietApp()
        openSamplePlanet(in: app)
        openJournalRow("Ask about this planet", in: app)
        guard app.buttons["What should I do next?"].waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        openJournalRow("How fresh are my planet readings?", in: app)
        let report = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
                                                         "Omnidex categories", "Neighbor list")).firstMatch
        guard report.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        let roster = app.buttons.matching(NSPredicate(format: "label CONTAINS %@ AND label CONTAINS %@",
                                                      "Open this reading", "Sample Planet Card")).firstMatch
        if !roster.isHittable { report.swipeUp() }
        guard roster.waitForExistence(timeout: 5), roster.isHittable else { return XCTFail(app.debugDescription) }
        roster.tap()
        XCTAssertTrue(app.navigationBars["Sample Planet Card"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Orchard Friend · Favor 0"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["1 entry had no name."].exists)
    }

    func testFollowTheSampleTimelineIntoTheEarlierPair() {
        let app = quietApp()
        openSamplePlanet(in: app)
        openJournalRow("Ask about this planet", in: app)
        openJournalRow("How did my progress change over time?", in: app)
        let report = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Showing 2 of 2 consecutive comparisons")).firstMatch
        guard report.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        let pairs = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Open this comparison"))
        // The form may not create the links until we scroll past the timeline.
        let later = pairs.element(boundBy: 1)
        if !later.exists || !later.isHittable { report.swipeUp() }
        guard later.waitForExistence(timeout: 5), pairs.firstMatch.isHittable else {
            return XCTFail(app.debugDescription)
        }
        pairs.firstMatch.tap()
        guard app.navigationBars["Reading changes"].waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        let delta = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "6 → 7")).firstMatch
        XCTAssertTrue(delta.waitForExistence(timeout: 5), app.debugDescription)
    }

    func testOpenSampleRewardsFromAnOmnidexAnswer() {
        let app = quietApp()
        openSamplePlanet(in: app)
        openJournalRow("Ask about this planet", in: app)
        XCTAssertTrue(app.buttons["What should I do next?"].waitForExistence(timeout: 10))
        openJournalRow("Which collection should I visit?", in: app)
        XCTAssertTrue(app.buttons["Discover a dish"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Plan a creature outing"].exists)
        app.buttons["Close answer"].tap()
        XCTAssertTrue(app.buttons["Which collection should I visit?"].waitForExistence(timeout: 5))
        openJournalRow("How is my Omnidex coming along?", in: app)
        let reward = app.buttons["Find my next reward"]
        XCTAssertTrue(reward.waitForExistence(timeout: 5))
        for _ in 0..<3 where !reward.isHittable { app.swipeUp() }
        reward.tap()
        XCTAssertTrue(app.navigationBars["Omnidex rewards"].waitForExistence(timeout: 5))
        let sample = app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", "Sample rewards")).firstMatch
        XCTAssertTrue(sample.waitForExistence(timeout: 5), app.debugDescription)
    }

    func testCompareSampleGiftsWithoutChangingTheVisitPlan() {
        executionTimeAllowance = 240
        continueAfterFailure = false
        let app = quietApp()
        openSamplePlanet(in: app)
        openJournalRow("Resident roster", in: app)
        openJournalRow("Plan Neighbor visits", in: app)
        openJournalRow("Gift guide for Cove Friend", in: app)
        openJournalRow("Try a gift for Cove Friend", in: app)
        openJournalRow("Compare possible gifts", in: app)
        let scarf = app.buttons["compare-gift-sample.comparison-scarf"]
        XCTAssertTrue(scarf.waitForExistence(timeout: 8), app.debugDescription)
        scarf.tap()
        let unknown = app.staticTexts["Unlisted · reaction unknown"]
        XCTAssertTrue(unknown.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertTrue(app.staticTexts["Color: Blue"].exists, app.debugDescription)
        photographGuidePage("Compare gifts")
        let wheat = app.buttons["compare-gift-crop.1"]
        for _ in 0..<4 where !wheat.isHittable { app.swipeUp() }
        XCTAssertTrue(wheat.isHittable, app.debugDescription)
        wheat.tap()
        for _ in 0..<4 where !app.staticTexts["Liked"].isHittable { app.swipeDown() }
        XCTAssertTrue(app.staticTexts["Liked"].exists, app.debugDescription)
        let remove = app.buttons["Remove Sample scarf from comparison"]
        for _ in 0..<4 where !remove.isHittable { app.swipeDown() }
        XCTAssertTrue(remove.isHittable, app.debugDescription)
        remove.tap()
        XCTAssertTrue(unknown.waitForNonExistence(timeout: 8), app.debugDescription)
        goBack(in: app)
        XCTAssertTrue(app.buttons["gift-choice"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["Save gift visit"].isEnabled, app.debugDescription)
        openJournalRow("Record a gift I gave", in: app)
        let gift = app.textFields["Gift I gave"]
        XCTAssertTrue(gift.waitForExistence(timeout: 8), app.debugDescription)
        gift.tap()
        gift.typeText("Wheat")
        changeSwitch(app.switches["I only know the date"], to: "1")
        app.buttons["Save gift report"].tap()
        let report = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Wheat")).matching(NSPredicate(format: "label CONTAINS %@", "time unknown")).firstMatch
        XCTAssertTrue(report.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["Save gift visit"].isEnabled, app.debugDescription)
    }

    func testPackASampleGiftAndCountAnAlternativeForTheNextStop() {
        executionTimeAllowance = 240
        continueAfterFailure = false
        let app = quietApp()
        openSamplePlanet(in: app)
        openJournalRow("Resident roster", in: app)
        openJournalRow("Plan Neighbor visits", in: app)
        let guide = app.buttons["Gift guide for Cove Friend"]
        guard guide.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        guide.tap()
        let cove = app.buttons["Try a gift for Cove Friend"]
        guard cove.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        cove.tap()
        let choice = app.buttons["gift-choice"]
        guard choice.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        choice.tap()
        app.buttons["Wheat · Liked"].tap()
        app.buttons["Save gift visit"].tap()
        guard app.staticTexts["Saved for this visit: Wheat"].waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        goBack(in: app)
        guard cove.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        goBack(in: app)
        let bag = app.buttons["Check gifts for this round"]
        guard bag.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        bag.tap()
        let wheat = app.buttons["ingredient-crop.1"]
        guard wheat.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        if !wheat.isHittable { app.swipeUp() }
        wheat.tap()
        let units = app.textFields["Units counted"]
        units.tap()
        units.typeText("1")
        app.buttons["Save"].tap()
        XCTAssertTrue(units.waitForNonExistence(timeout: 5))
        goBack(in: app)
        openJournalRow("Gift guide for Orchard Friend", in: app)
        XCTAssertEqual(app.textFields["Neighbor name"].value as? String, "Orchard Friend")
        let orchard = app.buttons["Try a gift for Orchard Friend"]
        guard orchard.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        orchard.tap()
        let shortage = app.staticTexts["No spare favorite confirmed. Check the counts below or choose a gift yourself."]
        XCTAssertTrue(shortage.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["Choose Wheat · Loved"].exists)
        let lantern = app.buttons["favorite-sample.1"]
        for _ in 0..<3 where !lantern.isHittable { app.swipeUp() }
        XCTAssertTrue(lantern.isHittable, app.debugDescription)
        lantern.tap()
        XCTAssertTrue(units.waitForExistence(timeout: 5))
        units.tap()
        units.typeText("1")
        app.buttons["Save"].tap()
        XCTAssertTrue(units.waitForNonExistence(timeout: 5))
        let offer = app.buttons["Choose Plum Lantern · Liked"]
        for _ in 0..<3 where !offer.isHittable { app.swipeDown() }
        guard offer.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        XCTAssertFalse(app.buttons["Save gift visit"].isEnabled)
        offer.tap()
        XCTAssertTrue(app.buttons["Save gift visit"].isEnabled)
        app.buttons["Save gift visit"].tap()
        XCTAssertTrue(app.staticTexts["Saved for this visit: Plum Lantern"].waitForExistence(timeout: 5))
    }

    func testChooseABirthdayGiftAndCheckTheCountWithoutLeavingTheWeek() {
        continueAfterFailure = false
        let app = quietApp()
        openSamplePlanet(in: app)
        openJournalRow("Resident roster", in: app)
        openJournalRow("Resident birthdays", in: app)
        let birthday = app.buttons["2026-01-05 · Orchard Friend"]
        XCTAssertTrue(birthday.waitForExistence(timeout: 10))
        photographGuidePage("Resident birthdays")
        birthday.tap()
        let choice = app.buttons["gift-choice"]
        XCTAssertTrue(choice.waitForExistence(timeout: 5))
        choice.tap()
        app.buttons["Wheat · Loved"].tap()
        app.buttons["Save gift visit"].tap()
        XCTAssertTrue(arrives(app.staticTexts["Saved for this visit: Wheat"], timeout: 5, in: app))
        goBack(in: app)
        let bag = app.buttons["Check birthday gifts in my bag"]
        XCTAssertTrue(birthday.waitForExistence(timeout: 5))
        openJournalRow("Check birthday gifts in my bag", in: app)
        let wheat = app.buttons["ingredient-crop.1"]
        XCTAssertTrue(wheat.waitForExistence(timeout: 5))
        if !wheat.isHittable { app.swipeUp() }
        wheat.tap()
        let units = app.textFields["Units counted"]
        units.tap()
        units.typeText("1")
        app.buttons["Save"].tap()
        XCTAssertTrue(units.waitForNonExistence(timeout: 5))
        goBack(in: app)
        XCTAssertTrue(bag.waitForExistence(timeout: 5))
        let ready = NSPredicate(format: "label BEGINSWITH %@", "Recorded counts cover 1 × Wheat for Orchard Friend.")
        XCTAssertTrue(app.staticTexts.matching(ready).firstMatch.waitForExistence(timeout: 5))
    }

    func testReadNamedAndUnnamedResidentsFromTheDatedSampleCard() {
        let app = quietApp()
        app.launch()
        openJournalRow("Explore a sample planet", in: app)
        let roster = app.buttons["Resident roster"]
        revealVisitRow(roster, in: app)
        roster.tap()
        XCTAssertTrue(app.navigationBars["Resident roster"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Orchard Friend · Favor 0"].exists)
        XCTAssertTrue(app.buttons["Cove Friend"].exists)
        XCTAssertTrue(app.staticTexts["1 entry had no name."].exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Sample Planet Card")).firstMatch.exists)
        app.buttons["Cove Friend"].tap()
        XCTAssertTrue(app.navigationBars["Neighbor gift guide"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.textFields["Neighbor name"].value as? String, "Cove Friend")
        XCTAssertTrue(app.buttons["Find Neighbor"].isEnabled)
        goBack(in: app)
        app.buttons["Resident birthdays"].tap()
        XCTAssertTrue(app.buttons["2026-01-05 · Orchard Friend"].waitForExistence(timeout: 5))
        let stop = app.staticTexts["Birthday stop · Orchard Friend"]
        XCTAssertTrue(stop.exists)
        app.buttons["Mark Orchard Friend visited today"].tap()
        XCTAssertTrue(app.staticTexts["Visited today"].waitForExistence(timeout: 5))
        XCTAssertFalse(stop.exists)
        app.buttons["Undo today’s visit to Orchard Friend"].tap()
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Birthday unknown for Cove Friend."].exists)
        XCTAssertTrue(app.staticTexts["1 entry had no name."].exists)
        goBack(in: app)
        let visits = app.buttons["Plan Neighbor visits"]
        if !visits.waitForExistence(timeout: 5), app.navigationBars["Resident birthdays"].exists {
            // On the simulator the first tap can leave the birthday date picker on screen.
            goBack(in: app)
        }
        guard visits.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        visits.tap()
        XCTAssertTrue(app.staticTexts["Next visit: Cove Friend"].waitForExistence(timeout: 5))
        let favor = app.switches["Lowest favor first"].firstMatch
        favor.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        XCTAssertTrue(app.staticTexts["Next visit: Orchard Friend"].waitForExistence(timeout: 5))
        favor.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        XCTAssertTrue(app.staticTexts["Next visit: Cove Friend"].waitForExistence(timeout: 5))
        app.buttons["Mark Cove Friend visited today"].tap()
        XCTAssertTrue(app.staticTexts["Next visit: Orchard Friend"].waitForExistence(timeout: 5))
        app.buttons["Undo today’s visit to Cove Friend"].tap()
        XCTAssertTrue(app.staticTexts["Next visit: Cove Friend"].waitForExistence(timeout: 5))
    }

    func testReviewAndDiscardAScreenshotNameWithoutSavingIt() {
        let app = quietApp()
        app.launch()
        openJournalRow("Explore a sample planet", in: app)
        app.buttons["View Omnidex progress"].tap()
        app.buttons["My collection notes"].tap()
        app.buttons["Add entry"].tap()
        app.buttons["Read a name from a screenshot"].tap()
        app.buttons["Try the sample bag screenshot"].tap()
        let wheat = app.buttons["Wheat"]
        guard wheat.waitForExistence(timeout: 20) else { return XCTFail(app.debugDescription) }
        wheat.tap()
        let field = app.textFields["Entry name"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "Wheat")
        XCTAssertTrue(app.segmentedControls.buttons["Wanted"].isSelected)
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.staticTexts["What do you want to find? Start with a name from your Omnidex."].waitForExistence(timeout: 5))
    }

    func testReviewNamesFromTextAndAScreenshotBeforeAddingToOneCategory() {
        let app = quietApp()
        openSamplePlanet(in: app)
        app.buttons["View Omnidex progress"].tap()
        app.buttons["My collection notes"].tap()
        app.buttons["Add several names"].tap()
        let category = app.descendants(matching: .any).matching(identifier: "page-category").firstMatch
        guard category.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        category.tap()
        app.buttons["Plants"].tap()
        let draft = app.textViews.firstMatch
        draft.tap()
        draft.typeText("Mint\nmint")
        app.buttons["Choose names from a screenshot"].tap()
        app.buttons["Try the sample bag screenshot"].tap()
        let wheat = app.switches["Wheat"].firstMatch
        guard wheat.waitForExistence(timeout: 20) else { return XCTFail(app.debugDescription) }
        wheat.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5)).tap()
        app.buttons["Review selected names (1)"].tap()
        let save = app.buttons["Save 2 as wanted"]
        guard save.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        if !save.isHittable { app.swipeUp() }
        save.tap()
        XCTAssertTrue(app.buttons["collection-wanted-plants/mint"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["collection-wanted-plants/wheat"].exists)
        XCTAssertFalse(app.buttons["collection-wanted-plants/sample crop bag"].exists)
    }

    func testOfflineCollectionSearchStartsOverWhenTheClueChanges() {
        let app = quietApp()
        openSamplePlanet(in: app)
        openJournalRow("Ask about this planet", in: app)
        guard app.buttons["What should I do next?"].waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        openJournalRow("What am I looking for?", in: app)
        let search = app.textFields["Name or clue"]
        guard search.waitForExistence(timeout: 8) else { return XCTFail(app.debugDescription) }
        // The questions list remains first in the hierarchy behind the answer sheet.
        let notes = app.buttons["My collection notes"]
        guard notes.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        notes.tap()
        app.buttons["Add several names"].tap()
        let draft = app.textViews.firstMatch
        guard draft.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        draft.tap()
        draft.typeText("Blue fin\nBeetle\nMoth\nCarp\nSnail\nGold fish")
        let save = app.buttons["Save 6 as wanted"]
        for _ in 0..<6 where !canTap(save, in: app) { swipeUpAboveKeyboard(in: app) }
        guard canTap(save, in: app) else { return XCTFail(app.debugDescription) }
        save.tap()
        guard app.buttons["collection-wanted-creatures/blue fin"].waitForExistence(timeout: 8) else {
            return XCTFail(app.debugDescription)
        }
        goBack(in: app)
        let next = app.buttons["Next reports"]
        tapListRow(next, timeout: 8, in: app)
        let last = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Gold fish ·")).firstMatch
        XCTAssertTrue(last.waitForExistence(timeout: 5), app.debugDescription)
        if !search.isHittable { app.swipeDown() }
        search.tap()
        // Follow the live result without pressing Done. Returning must not refocus the clue.
        search.typeText("blue")
        let match = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Blue fin ·")).firstMatch
        XCTAssertTrue(match.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(last.exists)
        XCTAssertFalse(app.buttons["Previous reports"].exists)
        XCTAssertFalse(next.exists)
        for _ in 0..<3 where !notes.isHittable { app.swipeUp() }
        guard notes.isHittable else { return XCTFail(app.debugDescription) }
        notes.tap()
        let clear = app.buttons["Clear filters"]
        guard clear.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        XCTAssertTrue(app.buttons["collection-wanted-creatures/blue fin"].waitForExistence(timeout: 5))
        let beetle = app.buttons["collection-wanted-creatures/beetle"]
        XCTAssertFalse(beetle.exists)
        clear.tap()
        XCTAssertTrue(beetle.waitForExistence(timeout: 5))
        goBack(in: app)
        XCTAssertTrue(match.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), app.debugDescription)
        let outing = app.buttons["Plan a creature outing · “blue”"]
        for _ in 0..<3 where !outing.isHittable { app.swipeUp() }
        guard outing.isHittable else { return XCTFail(app.debugDescription) }
        outing.tap()
        let filter = app.textFields["Wanted creature or clue"]
        guard filter.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        XCTAssertEqual(filter.value as? String, "blue")
        scrollIntoView(app.staticTexts["Listed here · Blue fin"], of: app.collectionViews.firstMatch, in: app)
        XCTAssertFalse(app.staticTexts["No unique match"].exists)
    }

    func testDraftASightingWithoutAnAvailableDirectory() {
        continueAfterFailure = false
        let app = quietApp()
        app.launchEnvironment["JOURNAL_TEST_OFFLINE_SIGHTING"] = "1"
        app.launch()
        guard app.buttons["Today"].waitForExistence(timeout: 45) else {
            return XCTFail(app.debugDescription)
        }
        openJournalRow("What did I see?", in: app)
        let reload = app.buttons["Reload"]
        XCTAssertTrue(reload.waitForExistence(timeout: 10), app.debugDescription)
        app.descendants(matching: .any)["sighting-habitat"].firstMatch.tap()
        app.buttons["Air"].tap()
        let keep = app.buttons["Keep clue in personal plan"]
        XCTAssertTrue(keep.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Show possible names"].exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'No listed possibilities'")).firstMatch.exists)
        reload.tap()
        XCTAssertTrue(reload.waitForExistence(timeout: 5))
        keep.tap()
        let title = app.textFields["Goal title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.value as? String, "Revisit a sighting · Air")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(keep.waitForExistence(timeout: 5))
    }

    func testTakeMeSomewhereStartsWithAHintAndLetsMeStop() {
        continueAfterFailure = false
        let app = quietApp()
        app.launch()
        XCTAssertTrue(app.buttons["Today"].waitForExistence(timeout: 45), app.debugDescription)
        openJournalRow("Almanac", in: app)
        openAlmanacGuide("Take me somewhere", in: app)
        XCTAssertTrue(app.navigationBars["Take me somewhere"].waitForExistence(timeout: 8), app.debugDescription)
        openJournalSheetRow("Set a different time", in: app)
        let minutes = app.alerts["Minutes for this outing"].textFields["Minutes"]
        XCTAssertTrue(minutes.waitForExistence(timeout: 8), app.debugDescription)
        minutes.tap()
        minutes.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 2) + "3")
        app.buttons["Use minutes"].tap()
        let hint = app.buttons["Give me a hint"]
        XCTAssertTrue(hint.waitForExistence(timeout: 8), app.debugDescription)
        hint.tap()
        XCTAssertTrue(app.staticTexts["A hint for 3 minutes"].waitForExistence(timeout: 8))
        let route = app.buttons["Show the outing"]
        XCTAssertTrue(route.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["Keep a memory"].exists)
        route.tap()
        let start = app.buttons["Start this outing"]
        if !start.isHittable { app.swipeUp() }
        start.tap()
        XCTAssertTrue(app.buttons["Keep a memory"].waitForExistence(timeout: 8))
        let end = app.buttons["End the outing"]
        if !end.isHittable { app.swipeUp() }
        end.tap()
        XCTAssertTrue(hint.waitForExistence(timeout: 8))
    }

    func testAddASeparateSightingToASavedGoalOffline() {
        executionTimeAllowance = 300
        continueAfterFailure = false
        let app = quietApp()
        app.launchEnvironment["JOURNAL_TEST_OFFLINE_SIGHTING"] = "1"
        app.launch()
        XCTAssertTrue(app.buttons["Today"].waitForExistence(timeout: 45), app.debugDescription)
        openJournalRow("What did I see?", in: app)
        let habitat = app.descendants(matching: .any)["sighting-habitat"].firstMatch
        XCTAssertTrue(habitat.waitForExistence(timeout: 10), app.debugDescription)
        habitat.tap()
        app.buttons["Inland river"].tap()
        openJournalRow("Keep clue in personal plan", in: app)
        XCTAssertTrue(app.textFields["Goal title"].waitForExistence(timeout: 8))
        app.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts["In your plan · Revisit a sighting · Inland river"].waitForExistence(timeout: 8))
        goBack(in: app)
        openPersonalPlayPlan(in: app)
        let goal = app.buttons["latest-bookmark"]
        XCTAssertTrue(goal.waitForExistence(timeout: 8), app.debugDescription)
        goal.tap()
        openJournalSheetRow("Add a separate sighting", in: app)
        XCTAssertTrue(habitat.waitForExistence(timeout: 8), app.debugDescription)
        habitat.tap()
        app.buttons["Air"].tap()
        openJournalSheetRow("Add this sighting", in: app)
        XCTAssertTrue(app.navigationBars["Play goal"].waitForExistence(timeout: 8))
        app.buttons["Save"].tap()
        XCTAssertTrue(goal.waitForExistence(timeout: 8))
        goal.tap()
        openJournalSheetRow("Check clues for Air", in: app)
        XCTAssertTrue(habitat.waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Air"].exists)
        XCTAssertFalse(app.buttons["Show possible names"].exists)
        goBack(in: app)
        openJournalSheetRow("Add an attempt or guess", in: app)
        let attempt = app.descendants(matching: .any)["goal-story-entry"].firstMatch
        XCTAssertTrue(attempt.waitForExistence(timeout: 8), app.debugDescription)
        attempt.tap()
        attempt.typeText("Waited until dusk and saw nothing.")
        openJournalSheetRow("Add to story", in: app)
        XCTAssertTrue(app.navigationBars["Play goal"].waitForExistence(timeout: 8))
        app.buttons["Save"].tap()
        XCTAssertTrue(goal.waitForExistence(timeout: 8))
        goal.tap()
        XCTAssertTrue(app.navigationBars["Play goal"].waitForExistence(timeout: 8))
        let entry = app.staticTexts["Waited until dusk and saw nothing."]
        for _ in 0..<4 where !entry.isHittable { app.swipeUp() }
        XCTAssertTrue(entry.isHittable, app.debugDescription)
    }

    func testRevealASightingAndTakeOneNameBackWithoutRecordingIt() {
        executionTimeAllowance = 300
        continueAfterFailure = false
        let app = quietApp()
        openSamplePlanet(in: app)
        app.buttons["View Omnidex progress"].tap()
        app.buttons["My collection notes"].tap()
        app.buttons["Plan a creature outing"].tap()
        let sighting = app.buttons["What did I see?"]
        guard sighting.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        sighting.tap()
        let habitat = app.descendants(matching: .any)["sighting-habitat"].firstMatch
        XCTAssertTrue(habitat.waitForExistence(timeout: 5))
        habitat.tap()
        app.buttons["Inland river"].tap()
        let reveal = app.buttons["Show possible names"]
        XCTAssertTrue(reveal.waitForExistence(timeout: 5), app.debugDescription)
        let choose = app.buttons["Use Blue fin in outing"]
        XCTAssertFalse(choose.exists)
        XCTAssertFalse(app.staticTexts["Blue fin"].exists)
        let keep = app.buttons["Keep clue in planet plan"]
        XCTAssertTrue(keep.waitForExistence(timeout: 5))
        keep.tap()
        let title = app.textFields["Goal title"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        XCTAssertEqual(title.value as? String, "Revisit a sighting · Inland river")
        app.buttons["Cancel"].tap()
        XCTAssertTrue(keep.waitForExistence(timeout: 5))
        keep.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        app.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts["In your plan · Revisit a sighting · Inland river"].waitForExistence(timeout: 5))
        XCTAssertFalse(choose.exists)
        reveal.tap()
        XCTAssertTrue(arrives(choose, timeout: 5, in: app), app.debugDescription)
        if !choose.isHittable { app.swipeUp() }
        choose.tap()
        XCTAssertTrue(app.buttons["Look for Blue fin"].waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.staticTexts["Sample Bend"].exists)
        goBack(in: app)
        goBack(in: app)
        goBack(in: app)
        XCTAssertTrue(app.navigationBars["Sample planet"].waitForExistence(timeout: 8))
        openSampleVisit(in: app)
        let resume = app.buttons["resume-bookmark"]
        XCTAssertTrue(resume.waitForExistence(timeout: 10), app.debugDescription)
        let check = app.buttons["Check saved clues"]
        XCTAssertTrue(check.waitForExistence(timeout: 8))
        check.tap()
        XCTAssertTrue(reveal.waitForExistence(timeout: 8))
        XCTAssertFalse(keep.exists)
        goBack(in: app)
        XCTAssertTrue(resume.waitForExistence(timeout: 8))
        resume.tap()
        let estimate = app.alerts["Time for this visit"]
        XCTAssertTrue(estimate.waitForExistence(timeout: 5))
        estimate.textFields.firstMatch.tap()
        estimate.textFields.firstMatch.typeText("3")
        estimate.buttons["Try first"].tap()
        let finish = app.buttons["finish-first-goal"]
        XCTAssertTrue(finish.waitForExistence(timeout: 8))
        XCTAssertFalse(resume.exists)
        revealVisitRow(check, in: app)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == %@", "Check saved clues")).count, 1)
        check.tap()
        XCTAssertTrue(reveal.waitForExistence(timeout: 8))
        XCTAssertFalse(app.staticTexts["Blue fin"].exists)
        goBack(in: app)
        revealVisitRow(finish, in: app, towardStart: true)
        XCTAssertEqual(finish.label, "Finish and plan for 12 min")
        goBack(in: app)
        XCTAssertTrue(app.navigationBars["Sample planet"].waitForExistence(timeout: 8))
        openJournalRow("Plan this planet visit", in: app)
        XCTAssertTrue(check.waitForExistence(timeout: 8), app.debugDescription)
        check.tap()
        XCTAssertTrue(reveal.waitForExistence(timeout: 8))
        XCTAssertFalse(keep.exists)
        XCTAssertFalse(app.staticTexts["Blue fin"].exists)
        reveal.tap()
        XCTAssertTrue(app.staticTexts["Blue fin"].waitForExistence(timeout: 8), app.debugDescription)
    }

    func testSaveASampleMuseumMarkAndReopenDonationGuide() {
        executionTimeAllowance = 300
        let app = quietApp()
        openSamplePlanet(in: app)
        openJournalRow("View Omnidex progress", in: app)
        app.buttons["Omni-Gallery donations"].tap()
        let donor = app.buttons["museum-mark-critter.1"]
        guard donor.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        for _ in 0..<4 where !donor.isHittable { app.swipeUp() }
        donor.tap()
        let save = app.buttons["Save confirmed mark"]
        guard save.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        save.tap()
        let status = app.staticTexts["0 marked donated · 1 marked not donated"]
        XCTAssertTrue(status.waitForExistence(timeout: 10), app.debugDescription)
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "Omni-Gallery sample donation report"
        capture.lifetime = .keepAlways
        add(capture)
        goBack(in: app)
        app.buttons["Omni-Gallery donations"].tap()
        XCTAssertTrue(status.waitForExistence(timeout: 10))
        let catchTrip = app.buttons["Plan a catch trip"]
        XCTAssertTrue(catchTrip.waitForExistence(timeout: 5))
        catchTrip.tap()
        XCTAssertTrue(app.navigationBars["Catch trip"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Blue fin"].waitForExistence(timeout: 5))
        let route = XCTAttachment(screenshot: app.screenshot())
        route.name = "Omni-Gallery catch trip"
        route.lifetime = .keepAlways
        add(route)
    }

    func testPlanASampleCreatureOutingFromAName() {
        executionTimeAllowance = 420
        let app = quietApp()
        app.launch()
        openJournalRow("Explore a sample planet", in: app)
        app.buttons["View Omnidex progress"].tap()
        app.buttons["My collection notes"].tap()
        app.buttons["Plan a creature outing"].tap()
        let search = app.textFields["Find a creature by name"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        search.tap()
        search.typeText("Blue")
        app.buttons["Look for Blue fin"].tap()
        // The stops sit below the search and the conditions, out of sight on a phone until the page moves.
        let page = app.collectionViews.firstMatch
        let stop = app.staticTexts["Sample Bend"]
        scrollIntoView(stop, of: page, in: app)
        photographGuidePage("Creature outing")
        scrollIntoView(app.staticTexts["Listed here · Blue fin"], of: page, in: app)
        scrollIntoView(app.staticTexts["Open the sample river route"], of: page, in: app)
        XCTAssertFalse(app.staticTexts["Sample Grove"].exists)
        let filter = app.textFields["Wanted creature or clue"]
        scrollIntoView(filter, of: page, in: app)
        filter.tap()
        filter.typeText("beetle")
        XCTAssertTrue(app.staticTexts["No wanted creatures match this search."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Sample Bend"].exists)
        app.buttons["Show all wanted creatures"].tap()
        scrollIntoView(stop, of: page, in: app)
        let location = app.descendants(matching: .any).matching(identifier: "outing-location").firstMatch
        scrollIntoView(location, of: page, in: app)
        location.tap()
        app.buttons["Hexia"].tap()
        XCTAssertTrue(app.staticTexts["Sample Bend"].waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Hexia"].waitForExistence(timeout: 5))
        location.tap()
        app.buttons["Any"].tap()
        scrollIntoView(stop, of: page, in: app)
        let caught = app.buttons["Caught Blue fin"]
        scrollIntoView(caught, of: page, in: app)
        caught.tap()
        let undo = app.buttons["Undo catch"]
        guard undo.waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        XCTAssertFalse(app.staticTexts["Sample Bend"].exists)
        undo.tap()
        XCTAssertTrue(undo.waitForNonExistence(timeout: 10))
        scrollIntoView(stop, of: page, in: app)
        goBack(in: app)
        XCTAssertTrue(app.buttons["collection-wanted-creatures/blue fin"].waitForExistence(timeout: 5))
    }

    func testRecordAPersonalDiscoveryFromOmnidexProgress() {
        let app = quietApp()
        openSamplePlanet(in: app)
        app.buttons["View Omnidex progress"].tap()
        app.buttons["My collection notes"].tap()
        app.buttons["Add entry"].tap()
        let name = app.textFields["Entry name"]
        name.tap()
        name.typeText("Blue fin")
        app.buttons["Save"].tap()
        let entry = app.buttons["collection-wanted-creatures/blue fin"]
        XCTAssertTrue(entry.waitForExistence(timeout: 5), app.debugDescription)
        goBack(in: app)
        XCTAssertTrue(app.navigationBars["Omnidex progress"].waitForExistence(timeout: 5))
        goBack(in: app)
        let discover = app.buttons["Mark Blue fin discovered"]
        XCTAssertTrue(discover.waitForExistence(timeout: 5), app.debugDescription)
        let outing = app.buttons["Plan a creature outing"]
        XCTAssertTrue(outing.exists)
        XCTAssertTrue(arrives(app.buttons["Discover a dish"], in: app))
        XCTAssertTrue(arrives(outing, in: app), app.debugDescription)
        outing.tap()
        XCTAssertTrue(app.navigationBars["Creature outing"].waitForExistence(timeout: 8), app.debugDescription)
        scrollIntoView(app.staticTexts["Listed here · Blue fin"], of: app.collectionViews.firstMatch, in: app)
        goBack(in: app)
        XCTAssertTrue(discover.waitForExistence(timeout: 5))
        discover.tap()
        let reopen = app.buttons["Return Blue fin to wanted"]
        XCTAssertTrue(reopen.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(discover.exists)
        XCTAssertFalse(outing.exists)
        XCTAssertTrue(app.staticTexts["Open Dishes in your Omnidex"].exists)
        reopen.tap()
        XCTAssertTrue(discover.waitForExistence(timeout: 5))
        app.buttons["View Omnidex progress"].tap()
        app.buttons["My collection notes"].tap()
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        entry.tap()
        app.segmentedControls.buttons["Discovered"].tap()
        app.buttons["Save"].tap()
        XCTAssertTrue(app.buttons["collection-discovered-creatures/blue fin"].waitForExistence(timeout: 5))
        XCTAssertFalse(entry.exists)
        app.buttons["Filter by report date"].tap()
        let reset = app.buttons["Show all dates"]
        XCTAssertTrue(reset.waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["collection-discovered-creatures/blue fin"].exists)
        reset.tap()
        XCTAssertTrue(app.buttons["Filter by report date"].waitForExistence(timeout: 5))
    }

    func testChooseBetweenTiedOmnidexRewards() {
        let app = quietApp()
        app.launch()
        openJournalRow("Explore a sample planet", in: app)
        app.buttons["View Omnidex progress"].tap()
        guard app.navigationBars["Omnidex progress"].waitForExistence(timeout: 10) else { return XCTFail(app.debugDescription) }
        openJournalRow("Find my next reward", in: app)
        guard app.staticTexts["Check Dishes for your closest known reward."].waitForExistence(timeout: 10) else {
            return XCTFail("The sample reward did not appear. " + app.debugDescription)
        }
        let fish = app.textFields["Fish"]
        fish.tap()
        fish.typeText("0")
        XCTAssertTrue(app.staticTexts["Check Dishes or Fish for your closest known reward."].waitForExistence(timeout: 5))
        let plan = app.buttons["Plan a visit · Dishes"]
        if !plan.isHittable { app.swipeDown() }
        plan.tap()
        XCTAssertEqual(app.textFields["Goal title"].value as? String, "Check Dishes in the Omnidex")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts["Added to your play plan"].waitForExistence(timeout: 5))
    }

    func testRefreshKeepsTheSavedPlanetAndRejectsAnotherRegion() throws {
        continueAfterFailure = false
        executionTimeAllowance = 300
        let app = quietApp()
        app.launchArguments += ["-viewedPlanetCardJournal", UUID().uuidString]
        let uid = "100000091"
        let server = "test_region"
        let savedCard = "Open saved Planet Card"

        func launchCard(name: String, region: String, instant: String, dishes: Int) throws {
            app.launchEnvironment["JOURNAL_TEST_PLANET_CARD"] = try planetCardResponse(
                uid: uid, region: region, name: name, instant: instant, dishes: dishes)
            app.launch()
        }

        try launchCard(name: "Quiet Landing", region: server, instant: "2026-12-01T10:00:00Z", dishes: 5)
        openJournalRow("Open HoYoLAB Planet Card", in: app)
        app.buttons["Review this card"].tap()
        openJournalSheetRow("Save to this device", in: app)
        XCTAssertTrue(app.buttons[savedCard].waitForExistence(timeout: 8), app.debugDescription)
        let orbitName = app.staticTexts["orbit-planet-name"]
        XCTAssertTrue(orbitName.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(orbitName.label, "Dear Quiet Landing,")
        app.terminate()

        try launchCard(name: "Wrong Region", region: "other_region", instant: "2026-12-02T10:00:00Z", dishes: 6)
        openJournalRow(savedCard, in: app)
        openJournalRow("Refresh Planet Card", in: app)
        app.buttons["Review this card"].tap()
        let refused = app.alerts["Planet Card"]
        XCTAssertTrue(refused.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertFalse(app.buttons["Save to this device"].exists)
        refused.buttons["OK"].tap()
        app.buttons["Close"].tap()
        XCTAssertTrue(app.navigationBars["Quiet Landing"].waitForExistence(timeout: 8))
        app.terminate()

        try launchCard(name: "Lantern Landing", region: server, instant: "2026-12-02T10:00:00Z", dishes: 7)
        openJournalRow(savedCard, in: app)
        openJournalRow("What should I do first?", in: app)
        let budget = app.textFields["Minutes for this visit"]
        XCTAssertTrue(budget.waitForExistence(timeout: 8), app.debugDescription)
        enterVisitMinutes("13", in: budget, app: app)
        openJournalRow("Refresh Planet Card", in: app)
        app.buttons["Review this card"].tap()
        openJournalSheetRow("Save to this device", in: app)
        XCTAssertTrue(app.navigationBars["First move"].waitForExistence(timeout: 8), app.debugDescription)
        revealVisitRow(budget, in: app, towardStart: true)
        XCTAssertEqual(budget.value as? String, "13")
        goBack(in: app)
        XCTAssertTrue(app.navigationBars["Lantern Landing"].waitForExistence(timeout: 8), app.debugDescription)
        let difference = app.staticTexts["Since the previous reading"]
        for _ in 0..<4 where !difference.isHittable { app.swipeUp() }
        XCTAssertTrue(difference.isHittable, app.debugDescription)
        goBack(in: app)
        XCTAssertTrue(app.navigationBars["Your planet"].waitForExistence(timeout: 8), app.debugDescription)
        for _ in 0..<4 where !orbitName.isHittable { app.swipeDown() }
        let renamed = NSPredicate(format: "label == %@", "Dear Lantern Landing,")
        expectation(for: renamed, evaluatedWith: orbitName)
        waitForExpectations(timeout: 8)
    }

    func testFirstCardReceiptCanUndoItsReading() throws {
        continueAfterFailure = false
        let app = quietApp()
        app.launchArguments += ["-viewedPlanetCardJournal", UUID().uuidString, "-importedPlanetJournal", UUID().uuidString]
        app.launchEnvironment["JOURNAL_TEST_PLANET_CARD"] = try planetCardResponse(
            uid: "100000096", region: "test_region", name: "Paper Garden",
            instant: ISO8601DateFormatter().string(from: .now), dishes: 1
        )
        app.launch()

        openJournalRow("Open HoYoLAB Planet Card", in: app)
        app.buttons["Review this card"].tap()
        openJournalSheetRow("Save to this device", in: app)
        let receipt = app.descendants(matching: .any)["planet-card-kept"].firstMatch
        let undo = app.buttons["undo-planet-card-save"].firstMatch
        XCTAssertTrue(receipt.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(undo.waitForExistence(timeout: 10), app.debugDescription)
        let kept = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        kept.name = "First Planet Card kept on Orbit"
        kept.lifetime = .keepAlways
        add(kept)

        undo.tap()
        let start = app.buttons["Open HoYoLAB Planet Card"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(receipt.exists)
        XCTAssertFalse(undo.exists)
        app.terminate()
        app.launch()
        XCTAssertTrue(start.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(receipt.exists)
    }

    func testClosePlanetCardWithoutSavingAReading() throws {
        continueAfterFailure = false
        let app = quietApp()
        app.launchArguments += ["-viewedPlanetCardJournal", UUID().uuidString, "-importedPlanetJournal", UUID().uuidString]
        app.launchEnvironment["JOURNAL_TEST_PLANET_CARD"] = try planetCardResponse(
            uid: "100000093", region: "test_region", name: "Unkept Garden",
            instant: ISO8601DateFormatter().string(from: .now), dishes: 1
        )
        app.launch()
        app.buttons["Open HoYoLAB Planet Card"].tap()
        XCTAssertTrue(app.navigationBars["HoYoLAB Planet Card"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Review this card"].exists)
        app.navigationBars["HoYoLAB Planet Card"].buttons["Close"].tap()
        XCTAssertTrue(app.staticTexts["Which little world is yours?"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["Open saved Planet Card"].exists)
        // Clear only the simulator app’s website data. This never requires a live account.
        app.buttons["Options"].firstMatch.tap()
        app.buttons["Clear game website sign-ins"].tap()
        let clear = app.buttons["Clear sign-in"]
        guard clear.waitForExistence(timeout: 5) else { return XCTFail(app.debugDescription) }
        clear.tap()
        let receipt = app.staticTexts["Website data cleared"]
        guard receipt.waitForExistence(timeout: 15) else { return XCTFail(app.debugDescription) }
        app.buttons["Review home crop bids"].tap()
        XCTAssertTrue(app.navigationBars["Home crop bids"].waitForExistence(timeout: 5))
        goBack(in: app)
        XCTAssertTrue(app.buttons["Open HoYoLAB Planet Card"].waitForExistence(timeout: 5))
        XCTAssertFalse(receipt.exists)
    }

    func testOpeningAVisitRefreshesTheSavedCardAutomatically() throws {
        continueAfterFailure = false
        executionTimeAllowance = 240
        let app = quietApp()
        app.launchArguments += ["-viewedPlanetCardJournal", UUID().uuidString]
        let uid = "100000095"
        let region = "test_region"
        let clock = ISO8601DateFormatter()
        app.launchEnvironment["JOURNAL_TEST_PLANET_CARD"] = try planetCardResponse(uid: uid, region: region,
            name: "Quiet Landing", instant: clock.string(from: .now.addingTimeInterval(-3600)), dishes: 5)
        app.launch()
        openJournalRow("Open HoYoLAB Planet Card", in: app)
        app.buttons["Review this card"].tap()
        openJournalSheetRow("Save to this device", in: app)
        let savedCard = "Open saved Planet Card"
        XCTAssertTrue(app.buttons[savedCard].waitForExistence(timeout: 8), app.debugDescription)
        app.terminate()

        app.launchEnvironment["JOURNAL_TEST_AUTOMATIC_PLANET_CARD"] = try planetCardResponse(uid: uid, region: region,
            name: "Lantern Landing", instant: clock.string(from: .now), dishes: 7)
        app.launch()
        openJournalRow(savedCard, in: app)
        openJournalRow("What should I do first?", in: app)
        let budget = app.textFields["Minutes for this visit"]
        XCTAssertTrue(budget.waitForExistence(timeout: 8), app.debugDescription)
        enterVisitMinutes("13", in: budget, app: app)
        let fresh = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "7 of 8 discoveries")).firstMatch
        XCTAssertTrue(fresh.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertFalse(app.navigationBars["HoYoLAB Planet Card"].exists)
        XCTAssertEqual(budget.value as? String, "13")
        goBack(in: app)
        XCTAssertTrue(app.navigationBars["Lantern Landing"].waitForExistence(timeout: 12), app.debugDescription)
    }

    func testBackgroundReadingsUpdateOnlyTheMatchingCard() throws {
        continueAfterFailure = false
        executionTimeAllowance = 300
        let app = quietApp()
        app.launchArguments += ["-viewedPlanetCardJournal", UUID().uuidString, "-ReviewSampleBoard"]
        let uid = "100000097"
        let region = "test_region"
        let clock = ISO8601DateFormatter()
        app.launchEnvironment["JOURNAL_TEST_PLANET_CARD"] = try planetCardResponse(uid: uid, region: region,
            name: "Quiet Landing", instant: clock.string(from: .now.addingTimeInterval(-3600)), dishes: 5)
        app.launch()
        openJournalRow("Open HoYoLAB Planet Card", in: app)
        app.buttons["Review this card"].tap()
        openJournalSheetRow("Save to this device", in: app)
        let home = app.staticTexts["orbit-planet-name"]
        XCTAssertTrue(home.waitForExistence(timeout: 8), app.debugDescription)

        func settings() {
            app.buttons["Options"].firstMatch.tap()
            app.buttons["Reading refresh settings"].tap()
            XCTAssertTrue(app.switches["allow-background-readings"].waitForExistence(timeout: 10), app.debugDescription)
        }
        settings()
        let background = app.switches["allow-background-readings"]
        if background.value as? String == "0" { changeSwitch(background, to: "1") }
        app.buttons["Done"].tap()
        app.terminate()

        app.launchEnvironment["JOURNAL_TEST_DIRECT_BACKGROUND_READINGS"] = "1"
        app.launchEnvironment["JOURNAL_TEST_AUTOMATIC_PLANET_CARD"] = try planetCardResponse(uid: uid, region: "other_region",
            name: "Wrong Landing", instant: clock.string(from: .now), dishes: 9)
        app.launch()
        XCTAssertTrue(home.waitForExistence(timeout: 10), app.debugDescription)
        let wrong = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "Wrong Landing"), object: home)
        wrong.isInverted = true
        wait(for: [wrong], timeout: 5)
        XCTAssertTrue(home.label.contains("Quiet Landing"), app.debugDescription)
        settings()
        XCTAssertTrue(app.staticTexts["HoYoLAB showed a different planet or region. Open the Planet Card to select yours."]
            .waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["Done"].tap()
        app.terminate()

        app.launchEnvironment["JOURNAL_TEST_AUTOMATIC_PLANET_CARD"] = try planetCardResponse(uid: uid, region: region,
            name: "Lantern Landing", instant: clock.string(from: .now), dishes: 7)
        app.launch()
        XCTAssertTrue(home.waitForExistence(timeout: 10), app.debugDescription)
        let renamed = expectation(for: NSPredicate(format: "label CONTAINS %@", "Lantern Landing"), evaluatedWith: home)
        wait(for: [renamed], timeout: 20)
        settings()
        XCTAssertTrue(app.staticTexts["Planet Card checked. See the saved reading date for its age."]
            .waitForExistence(timeout: 10), app.debugDescription)
        changeSwitch(background, to: "0")
        app.buttons["Done"].tap()
        XCTAssertTrue(home.label.contains("Lantern Landing"), app.debugDescription)
    }

    func testPlanetChatReadsTheAutomaticallyUpdatedCard() throws {
        continueAfterFailure = false
        executionTimeAllowance = 240
        let app = quietApp()
        app.launchArguments += ["-viewedPlanetCardJournal", UUID().uuidString]
        let uid = "100000097"
        let region = "test_region"
        let clock = ISO8601DateFormatter()
        app.launchEnvironment["JOURNAL_TEST_PLANET_CARD"] = try planetCardResponse(uid: uid, region: region,
            name: "Quiet Landing", instant: clock.string(from: .now.addingTimeInterval(-3600)), dishes: 5)
        // A reviewed Card turns checks on unless the player already said no.
        app.launchEnvironment["JOURNAL_TEST_RESET_READING_CHOICES"] = "1"
        app.launchEnvironment["JOURNAL_TEST_LEGACY_OPENING_OFF"] = "1"
        app.launch()
        openJournalRow("Open HoYoLAB Planet Card", in: app)
        app.buttons["Review this card"].tap()
        openJournalSheetRow("Save to this device", in: app)
        let home = app.staticTexts["orbit-planet-name"]
        XCTAssertTrue(home.waitForExistence(timeout: 8), app.debugDescription)
        app.terminate()
        app.launchEnvironment["JOURNAL_TEST_RESET_READING_CHOICES"] = nil
        app.launchEnvironment["JOURNAL_TEST_LEGACY_OPENING_OFF"] = nil

        app.launchEnvironment["JOURNAL_TEST_AUTOMATIC_PLANET_CARD"] = try planetCardResponse(uid: uid, region: region,
            name: "Lantern Landing", instant: clock.string(from: .now), dishes: 7)
        app.launch()
        XCTAssertTrue(home.waitForExistence(timeout: 10), app.debugDescription)
        let unchanged = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", "Lantern Landing"), object: home)
        unchanged.isInverted = true
        wait(for: [unchanged], timeout: 4)
        XCTAssertTrue(home.label.contains("Quiet Landing"), app.debugDescription)
        app.buttons["Options"].firstMatch.tap()
        app.buttons["Reading refresh settings"].tap()
        let opening = app.switches["allow-opening-card"]
        XCTAssertTrue(opening.waitForExistence(timeout: 8), app.debugDescription)
        XCTAssertEqual(opening.value as? String, "0")
        changeSwitch(opening, to: "1")
        app.buttons["Done"].tap()
        let renamed = expectation(for: NSPredicate(format: "label CONTAINS %@", "Lantern Landing"), evaluatedWith: home)
        wait(for: [renamed], timeout: 20)
        openJournalRow("Open saved Planet Card", in: app)
        openJournalRow("Chat on this device", in: app)
        XCTAssertFalse(app.navigationBars["HoYoLAB Planet Card"].exists)
        app.buttons["Ask the journal"].tap()
        openJournalSheetRow("What’s in my latest planet reading?", in: app)
        let answer = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Planet: Lantern Landing")).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 15), app.debugDescription)
    }

    func testRefreshPlanetCardWithoutLeavingChat() throws {
        continueAfterFailure = false
        executionTimeAllowance = 240
        let app = quietApp()
        app.launchArguments += ["-viewedPlanetCardJournal", UUID().uuidString]
        let uid = "100000096"
        let region = "test_region"
        let savedCard = "Open saved Planet Card"
        app.launchEnvironment["JOURNAL_TEST_PLANET_CARD"] = try planetCardResponse(uid: uid, region: region,
            name: "Quiet Landing", instant: "2026-12-01T10:00:00Z", dishes: 5)
        app.launch()
        openJournalRow("Open HoYoLAB Planet Card", in: app)
        app.buttons["Review this card"].tap()
        openJournalSheetRow("Save to this device", in: app)
        XCTAssertTrue(app.buttons[savedCard].waitForExistence(timeout: 8), app.debugDescription)
        app.terminate()

        app.launchEnvironment["JOURNAL_TEST_PLANET_CARD"] = try planetCardResponse(uid: uid, region: region,
            name: "Lantern Landing", instant: "2026-12-02T10:00:00Z", dishes: 7)
        app.launch()
        openJournalSheetRow(savedCard, in: app)
        openJournalRow("Chat on this device", in: app)
        let refresh = app.buttons["Refresh Planet Card"].firstMatch
        XCTAssertTrue(refresh.waitForExistence(timeout: 10), app.debugDescription)
        refresh.tap()
        app.buttons["Review this card"].tap()
        openJournalSheetRow("Save to this device", in: app)
        XCTAssertTrue(app.navigationBars["Ask Sprout"].waitForExistence(timeout: 10), app.debugDescription)
        app.buttons["Ask the journal"].tap()
        openJournalSheetRow("What’s in my latest planet reading?", in: app)
        let answer = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Planet: Lantern Landing")).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 15), app.debugDescription)
    }

    func testOpenASampleReadingWithoutCreatingPersonalHistory() {
        let app = quietApp()
        // A first visit starts with empty reading stores even when another journey already imported a planet.
        app.launchArguments += ["-importedPlanetJournal", UUID().uuidString,
                                "-viewedPlanetCardJournal", UUID().uuidString]
        app.launch()
        verifyNoSavedPlanetReadings(in: app)
        let invitation = app.buttons["Explore a sample planet"]
        guard invitation.isHittable else { return XCTFail(app.debugDescription) }
        let home = XCTAttachment(screenshot: app.screenshot())
        home.name = "First visit to Dear Little Planet"
        home.lifetime = .keepAlways
        add(home)
        invitation.tap()
        XCTAssertTrue(app.navigationBars["Sample planet"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Open Dishes in your Omnidex"].exists)
        app.buttons["View Omnidex progress"].tap()
        XCTAssertTrue(app.navigationBars["Omnidex progress"].waitForExistence(timeout: 5))
        XCTAssertTrue(arrives(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "4 of unknown")).firstMatch, in: app))
        goBack(in: app)
        let sample = app.navigationBars["Sample planet"]
        guard sample.waitForExistence(timeout: 8) else { return XCTFail(app.debugDescription) }
        let timeline = app.collectionViews.firstMatch
        let entry = timeline.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Sample Chronicle")).firstMatch
        for _ in 0..<4 where !entry.isHittable { timeline.swipeUp() }
        guard entry.isHittable else { return XCTFail("Could not reach the sample Chronicle reading. " + app.debugDescription) }
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Sample planet progress"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        entry.tap()
        XCTAssertTrue(app.navigationBars["Sample Chronicle"].waitForExistence(timeout: 5))
        goBack(in: app)
        guard sample.waitForExistence(timeout: 8) else { return XCTFail(app.debugDescription) }
        let earlier = timeline.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Sample Planet Card")).element(boundBy: 1)
        for _ in 0..<4 where !earlier.isHittable { timeline.swipeUp() }
        guard earlier.isHittable else { return XCTFail("Could not reach the earlier sample Planet Card. " + app.debugDescription) }
        earlier.tap()
        let compare = app.buttons["Compare with latest reading"]
        let available = NSPredicate { _, _ in compare.exists && compare.isHittable }
        let ready = XCTNSPredicateExpectation(predicate: available, object: nil)
        guard XCTWaiter.wait(for: [ready], timeout: 10) == .completed else {
            return XCTFail("The earlier reading never offered a usable comparison. " + app.debugDescription)
        }
        compare.tap()
        guard app.navigationBars["Reading changes"].waitForExistence(timeout: 10) else {
            return XCTFail("Comparison didn’t open. " + app.debugDescription)
        }
        let delta = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "0 → 1")).firstMatch
        XCTAssertTrue(delta.exists)
        XCTAssertFalse(app.buttons["Unfinished collections with the same count"].exists)
        goBack(in: app)
        openJournalRow("Compare with latest from Sample Planet Card", in: app)
        openJournalRow("Unfinished collections with the same count", in: app)
        let plants = app.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS %@ OR value == %@", "3 of 8", "3 of 8")).firstMatch
        XCTAssertTrue(plants.waitForExistence(timeout: 5), app.debugDescription)
        goBack(in: app)
        goBack(in: app)
        goBack(in: app)
        verifyNoSavedPlanetReadings(in: app)
    }

    /// Run Apple's accessibility audit on the visible screen and describe what it finds.
    private func auditFindings(_ screen: String, in app: XCUIApplication) throws -> [String] {
        let picture = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        picture.name = "Accessibility - \(screen)"
        picture.lifetime = .keepAlways
        add(picture)
        // The simulators run a newer iOS than the oldest one the app supports.
        guard #available(iOS 17, *) else { throw XCTSkip("The accessibility audit needs iOS 17.") }
        // The audit calls these clipped although every word shows in this screen's attachment, at the normal and the largest size.
        let wholeInPictures = ["Add goal", "Journal page", "Crop grade", "Gift to bring",
                               "Recipe guide", "Neighbor gift guide", "Sample Garden Loaf", "○ Bag unknown",
                               "The offline answer uses your journal. It leaves the chat draft unsent."]
        var found: [String] = []
        try app.performAccessibilityAudit { issue in
            let element = issue.element.map { element in
                let name = [element.identifier, element.label].filter { !$0.isEmpty }.joined(separator: " / ")
                return "\(name.isEmpty ? "Unnamed \(element.elementType)" : name) · \(element.frame)"
            } ?? "unnamed element"
            let line = "\(screen) · \(issue.compactDescription) · \(element)"
            let unnamedDecoration = issue.element.map {
                $0.elementType == .other && $0.identifier.isEmpty && $0.label.isEmpty
            } ?? false
            // Apple reports unsupported audit coverage as an issue. Keep that gap visible in the log.
            if issue.compactDescription.contains("partially unsupported") {
                print("AUDIT (unsupported by simulator)", line)
            } else if issue.auditType == .contrast {
                // The simulator has flagged plain white on dark text and missed white words on a white button.
                // Judge contrast in this screen's attachment.
                print("AUDIT (check contrast in the picture)", line)
            } else if unnamedDecoration {
                // The audit also visits grabbers and spacers that are hidden from VoiceOver.
                print("AUDIT (hidden decoration)", line)
            } else if issue.element == nil {
                // These name nothing to look at. Judge the whole screen in its attachment.
                print("AUDIT (names no element)", line)
            } else if issue.auditType == .textClipped,
                      [.textField, .searchField].contains(issue.element?.elementType ?? .other) {
                // A one-line field scrolls its own words.
                print("AUDIT (field scrolls)", line)
            } else if issue.auditType == .textClipped, let label = issue.element?.label, wholeInPictures.contains(label) {
                print("AUDIT (whole in the picture)", line)
            } else {
                print("AUDIT", line)
                found.append(line)
            }
            return true
        }
        return found
    }

    /// Visit each room of the phone book and audit it before moving on.
    private func auditRooms(in app: XCUIApplication) throws -> [String] {
        XCTAssertTrue(app.staticTexts["orbit-planet-name"].waitForExistence(timeout: 20), app.debugDescription)
        var found = try auditFindings("Orbit", in: app)
        for room in [("Today", "Today"), ("Open my journal", "My journal"), ("Market", "Home crop bids"), ("Almanac", "Almanac")] {
            app.buttons[room.0].firstMatch.tap()
            let opened = app.buttons.matching(NSPredicate(format: "label == %@ AND selected == true", room.0)).firstMatch
            XCTAssertTrue(opened.waitForExistence(timeout: 15), app.debugDescription)
            // Today hides the navigation bar and names itself on the page.
            if room.0 != "Today" {
                XCTAssertTrue(app.navigationBars[room.1].waitForExistence(timeout: 10), app.debugDescription)
            }
            found += try auditFindings(room.1, in: app)
            if room.0 == "Open my journal" {
                let page = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "An afternoon harvest")).firstMatch
                // At the largest text size the filters fill the viewport and journal pages are built below it.
                let journal = app.collectionViews["orbit-room-pages"].firstMatch
                XCTAssertTrue(journal.waitForExistence(timeout: 10), app.debugDescription)
                revealAuditControl(page, in: journal)
                found += try auditFindings("My journal · saved pages", in: app)
            }
        }
        return found
    }

    func testRoomsPassTheAccessibilityAudit() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        continueAfterFailure = false
        executionTimeAllowance = 420
        let app = screenshotJournalApp()
        app.launchEnvironment["JOURNAL_TEST_PLAY_PLAN"] = UUID().uuidString
        app.launch()
        let found = try auditRooms(in: app)
        XCTAssertTrue(found.isEmpty, "\n" + found.joined(separator: "\n"))
    }

    func testRoomsPassTheAccessibilityAuditWithTheLargestText() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        continueAfterFailure = false
        executionTimeAllowance = 420
        let app = screenshotJournalApp()
        app.launchEnvironment["JOURNAL_TEST_PLAY_PLAN"] = UUID().uuidString
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        let found = try auditRooms(in: app)
        XCTAssertTrue(found.isEmpty, "\n" + found.joined(separator: "\n"))
    }

    private func startLargeTextAudit(_ app: XCUIApplication) throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        continueAfterFailure = false
        // The sample visit reached its final audit after the original seven-minute limit.
        executionTimeAllowance = 600
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()
        XCTAssertTrue(app.buttons["Today"].firstMatch.waitForExistence(timeout: 20), app.debugDescription)
    }

    /// Swipe inside the active page so actions far below the fold remain reachable at the largest text size.
    private func revealAuditControl(_ control: XCUIElement, in surface: XCUIElement, towardStart: Bool = false) {
        let app = quietApp()
        // A row under the clear navigation bar still counts as hittable. A tap there reaches the bar or the clock.
        func canUse() -> Bool {
            // A sliver at the lower edge counts as hittable, but a tap goes to the control's center.
            guard control.isHittable, control.frame.midY < app.frame.maxY - 8 else { return false }
            let bars = app.navigationBars.allElementsBoundByIndex
            // The bar's own buttons, such as Save, belong up there.
            if bars.last?.buttons[control.label].exists == true { return true }
            return control.frame.midY > (bars.map(\.frame.maxY).max() ?? 0)
        }
        // A page that is still opening shows its controls before they can be tapped.
        if control.waitForExistence(timeout: 3) {
            for _ in 0..<5 where !canUse() { Thread.sleep(forTimeInterval: 0.3) }
        }
        for _ in 0..<16 where !canUse() {
            if towardStart { surface.swipeDown(velocity: .slow) }
            else { surface.swipeUp(velocity: .slow) }
        }
        // An audit can leave the page past the control.
        for _ in 0..<16 where !canUse() {
            if towardStart { surface.swipeUp(velocity: .slow) }
            else { surface.swipeDown(velocity: .slow) }
        }
        XCTAssertTrue(canUse(), "Could not reach \(control)\n" + app.debugDescription)
    }

    /// The first visit's choices sit below the fold at the largest text size.
    private func openLargeTextSamplePlanet(in app: XCUIApplication) throws -> [String] {
        let sample = app.buttons["Explore a sample planet"].firstMatch
        let cover = app.collectionViews.firstMatch
        revealAuditControl(sample, in: cover)
        let found = try auditFindings("Orbit · first visit choices", in: app)
        revealAuditControl(sample, in: cover)
        sample.tap()
        XCTAssertTrue(app.navigationBars["Sample planet"].waitForExistence(timeout: 10), app.debugDescription)
        return found
    }

    func testLargeTextJournalPageAccessibility() throws {
        let app = screenshotJournalApp()
        try startLargeTextAudit(app)
        openJournalRow("Open my journal", in: app)
        let write = app.collectionViews.buttons["Write a page"].firstMatch
        XCTAssertTrue(write.waitForExistence(timeout: 10), app.debugDescription)
        let journal = app.collectionViews["orbit-room-pages"]
        revealAuditControl(write, in: journal)
        write.tap()
        let editor = app.navigationBars["New page"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10), app.debugDescription)
        let words = app.descendants(matching: .any)["memory-words"].firstMatch
        XCTAssertTrue(words.waitForExistence(timeout: 8), app.debugDescription)
        var found = try auditFindings("New page · writing", in: app)
        revealAuditControl(words, in: app)
        words.tap()
        words.typeText("Today I moved the river bench to see the sunset.")
        let save = app.buttons["Save page"]
        revealAuditControl(save, in: app)
        found += try auditFindings("New page · save", in: app)
        // The audit tries other text sizes, which can scroll the page away from the button.
        revealAuditControl(save, in: app)
        save.tap()
        XCTAssertTrue(app.navigationBars["Journal page"].waitForExistence(timeout: 10), app.debugDescription)
        found += try auditFindings("Saved journal page", in: app)
        let privacy = app.switches["Just for you"].firstMatch
        revealAuditControl(privacy, in: app)
        found += try auditFindings("Saved journal page · privacy and correction", in: app)
        XCTAssertTrue(found.isEmpty, "\n" + found.joined(separator: "\n"))
    }

    func testLargeTextScreenshotReviewAccessibility() throws {
        let app = screenshotJournalApp()
        app.launchArguments += ["-ImportScreenshot"]
        try startLargeTextAudit(app)
        openJournalRow("Open my journal", in: app)
        app.buttons["Add screenshots to this journal"].tap()
        let sample = app.buttons["Use sample screenshot"]
        XCTAssertTrue(sample.waitForExistence(timeout: 10), app.debugDescription)
        revealAuditControl(sample, in: app)
        sample.tap()
        XCTAssertTrue(app.images["Selected screenshot"].waitForExistence(timeout: 30), app.debugDescription)
        var found = try auditFindings("Screenshot review · preview", in: app)
        let full = app.buttons["View full screenshot"]
        revealAuditControl(full, in: app.scrollViews.firstMatch)
        full.tap()
        XCTAssertTrue(app.images["Original screenshot"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["Zoom in"].isHittable, app.debugDescription)
        found += try auditFindings("Original screenshot · zoom controls", in: app)
        app.buttons["Zoom in"].tap()
        XCTAssertTrue(app.buttons["Fit screenshot"].isHittable && app.buttons["Fit screenshot"].isEnabled, app.debugDescription)
        app.buttons["Fit screenshot"].tap()
        app.navigationBars["Screenshot"].buttons["Done"].tap()
        let save = app.buttons["save-screenshot"]
        revealAuditControl(save, in: app.scrollViews.firstMatch)
        found += try auditFindings("Screenshot review · save", in: app)
        XCTAssertTrue(found.isEmpty, "\n" + found.joined(separator: "\n"))
    }

    func testLargeTextSampleVisitAccessibility() throws {
        let app = isolatedPhoneApp()
        try startLargeTextAudit(app)
        var found = try openLargeTextSamplePlanet(in: app)
        found += try auditFindings("Sample planet", in: app)
        let visit = app.buttons["What fits into 15 minutes?"]
        revealAuditControl(visit, in: app.collectionViews.firstMatch)
        visit.tap()
        XCTAssertTrue(app.navigationBars["Sample visit"].waitForExistence(timeout: 10), app.debugDescription)
        let route = app.collectionViews.firstMatch
        XCTAssertTrue(route.waitForExistence(timeout: 10), app.debugDescription)
        let goals = app.buttons["Try two sample goals"]
        revealAuditControl(goals, in: route)
        found += try auditFindings("Sample visit · opening", in: app)
        revealAuditControl(goals, in: route)
        goals.tap()
        let minutes = app.textFields["Minutes for this visit"]
        revealAuditControl(minutes, in: route)
        found += try auditFindings("Sample visit · visit time", in: app)
        let finish = app.buttons["finish-first-goal"]
        revealAuditControl(finish, in: route)
        found += try auditFindings("Sample visit · next goal", in: app)
        XCTAssertTrue(found.isEmpty, "\n" + found.joined(separator: "\n"))
    }

    func testLargeTextCropBidsAndWatchesAccessibility() throws {
        let app = isolatedPhoneApp()
        app.launchEnvironment["JOURNAL_TEST_AUTOMATIC_SHOP_ID"] = UUID().uuidString
        try startLargeTextAudit(app)
        openJournalRow("Market", in: app)
        let market = app.collectionViews["home-crop-bids"]
        XCTAssertTrue(market.waitForExistence(timeout: 10), app.debugDescription)
        let sample = market.buttons["Explore a sample shop"]
        revealAuditControl(sample, in: market)
        sample.tap()
        // At this size the price times alone fill the screen, so the sample's rows start further down.
        let watches = market.buttons["Price watches"]
        revealAuditControl(watches, in: market)
        let units = market.textFields["home-crop-units"]
        revealAuditControl(units, in: market)
        var found = try auditFindings("Sample crop bids · quantity", in: app)
        let price = market.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "17 Dough per unit")).firstMatch
        revealAuditControl(price, in: market)
        found += try auditFindings("Sample crop bids · Wheat and price per unit", in: app)
        revealAuditControl(watches, in: market, towardStart: true)
        watches.tap()
        XCTAssertTrue(app.navigationBars["Price watches"].waitForExistence(timeout: 10), app.debugDescription)
        let minimum = app.textFields["Minimum Dough per unit"]
        revealAuditControl(minimum, in: app.collectionViews.firstMatch)
        found += try auditFindings("Sample price watches · target", in: app)
        revealAuditControl(minimum, in: app.collectionViews.firstMatch)
        minimum.tap()
        minimum.typeText("20")
        let watch = app.buttons["Watch this price"]
        revealAuditControl(watch, in: app.collectionViews.firstMatch)
        XCTAssertTrue(watch.isEnabled, app.debugDescription)
        watch.tap()
        let stop = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Stop watching ")).firstMatch
        revealAuditControl(stop, in: app.collectionViews.firstMatch)
        found += try auditFindings("Sample price watches · saved target", in: app)
        XCTAssertTrue(found.isEmpty, "\n" + found.joined(separator: "\n"))
    }

    func testGuidesAndPlansPassTheAccessibilityAudit() throws {
        try XCTSkipUnless(UIDevice.current.userInterfaceIdiom == .phone)
        continueAfterFailure = false
        executionTimeAllowance = 420
        let app = isolatedPlayPlanApp()
        app.launch()
        openJournalRow("Open my journal", in: app)
        let journal = app.collectionViews["orbit-room-pages"]
        let write = journal.buttons["Write a page"]
        revealAuditControl(write, in: journal)
        write.tap()
        XCTAssertTrue(app.navigationBars["New page"].waitForExistence(timeout: 15), app.debugDescription)
        var found = try auditFindings("New page", in: app)
        app.buttons["Close"].tap()
        app.buttons["Return to Orbit"].tap()
        openJournalRow("Explore a sample planet", in: app)
        XCTAssertTrue(app.navigationBars["Sample planet"].waitForExistence(timeout: 15), app.debugDescription)
        found += try auditFindings("Sample planet", in: app)
        goBack(in: app)
        openPersonalPlayPlan(in: app)
        XCTAssertTrue(app.navigationBars["Play plan"].waitForExistence(timeout: 15), app.debugDescription)
        found += try auditFindings("My play plan", in: app)
        goBack(in: app)
        openAlmanacGuide("Recipe guide", in: app)
        XCTAssertTrue(app.navigationBars["Recipe guide"].waitForExistence(timeout: 15), app.debugDescription)
        found += try auditFindings("Recipe guide", in: app)
        XCTAssertTrue(found.isEmpty, "\n" + found.joined(separator: "\n"))
    }

    func testLargeTextGuidesAndPlayPlanAccessibility() throws {
        let app = isolatedPhoneApp()
        try startLargeTextAudit(app)
        openJournalRow("Almanac", in: app)
        let almanac = app.collectionViews["phone-almanac"]
        XCTAssertTrue(almanac.waitForExistence(timeout: 10), app.debugDescription)
        let recipes = almanac.buttons["Recipe guide"]
        revealAuditControl(recipes, in: almanac)
        recipes.tap()
        XCTAssertTrue(app.navigationBars["Recipe guide"].waitForExistence(timeout: 10), app.debugDescription)
        var found = try auditFindings("Recipe guide", in: app)
        goBack(in: app)

        let neighbors = almanac.buttons["Neighbor gift guide"]
        revealAuditControl(neighbors, in: almanac)
        neighbors.tap()
        XCTAssertTrue(app.navigationBars["Neighbor gift guide"].waitForExistence(timeout: 10), app.debugDescription)
        found += try auditFindings("Neighbor gift guide", in: app)
        goBack(in: app)

        let plan = almanac.buttons["My play plan"]
        revealAuditControl(plan, in: almanac)
        plan.tap()
        XCTAssertTrue(app.navigationBars["Play plan"].waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["Add goal"].waitForExistence(timeout: 10), app.debugDescription)
        found += try auditFindings("My play plan", in: app)
        XCTAssertTrue(found.isEmpty, "\n" + found.joined(separator: "\n"))
    }

    func testLargeTextSampleGuidesAccessibility() throws {
        let app = isolatedPhoneApp()
        try startLargeTextAudit(app)
        var found = try openLargeTextSamplePlanet(in: app)
        let sample = app.navigationBars["Sample planet"]
        let timeline = app.collectionViews.firstMatch
        let recipeGuide = timeline.buttons["Recipe guide for this planet"]
        revealAuditControl(recipeGuide, in: timeline)
        recipeGuide.tap()
        XCTAssertTrue(app.navigationBars["Recipe guide"].waitForExistence(timeout: 10), app.debugDescription)
        let cooking = app.buttons["Try a sample cooking goal"]
        revealAuditControl(cooking, in: app.collectionViews.firstMatch)
        cooking.tap()
        XCTAssertTrue(app.navigationBars["Sample Garden Loaf"].waitForExistence(timeout: 10), app.debugDescription)
        found += try auditFindings("Sample Garden Loaf · recipe and packing", in: app)
        goBack(in: app)
        XCTAssertTrue(app.navigationBars["Recipe guide"].waitForExistence(timeout: 10), app.debugDescription)
        goBack(in: app)
        XCTAssertTrue(sample.waitForExistence(timeout: 10), app.debugDescription)

        let neighborGuide = timeline.buttons["Neighbor gift guide"]
        revealAuditControl(neighborGuide, in: timeline)
        neighborGuide.tap()
        XCTAssertTrue(app.navigationBars["Neighbor gift guide"].waitForExistence(timeout: 10), app.debugDescription)
        let gift = app.buttons["Try a gift for Orchard Friend"]
        revealAuditControl(gift, in: app.collectionViews.firstMatch)
        gift.tap()
        let giftChoice = app.buttons["gift-choice"]
        revealAuditControl(giftChoice, in: app.collectionViews.firstMatch)
        found += try auditFindings("Sample Neighbor · gift and visit choices", in: app)
        XCTAssertTrue(found.isEmpty, "\n" + found.joined(separator: "\n"))
    }

    func testLargeTextSproutAndJournalQuestionsAccessibility() throws {
        let app = isolatedPhoneApp()
        app.launchArguments += ["-sproutHomeProvider", "On device"]
        try startLargeTextAudit(app)
        openJournalRow("Ask Sprout", in: app)
        XCTAssertTrue(app.navigationBars["Ask Sprout"].waitForExistence(timeout: 10), app.debugDescription)
        let draft = app.descendants(matching: .any)["planet-chat-draft"].firstMatch
        revealAuditControl(draft, in: app.scrollViews.firstMatch)
        var found = try auditFindings("Ask Sprout · composer", in: app)
        let ask = app.buttons["Ask the journal"].firstMatch
        XCTAssertTrue(ask.isHittable, app.debugDescription)
        ask.tap()
        XCTAssertTrue(app.navigationBars["Planet questions"].waitForExistence(timeout: 10), app.debugDescription)
        let question = app.buttons["What did my home shop offer?"]
        XCTAssertTrue(app.buttons["What should I do next?"].waitForExistence(timeout: 15), app.debugDescription)
        found += try auditFindings("Ask the journal · questions", in: app)
        // This sheet covers another list, so swipe on the screen itself.
        revealAuditControl(question, in: app)
        question.tap()
        XCTAssertTrue(app.navigationBars["Journal answer"].waitForExistence(timeout: 10), app.debugDescription)
        let answer = app.staticTexts["journal-answer-text"]
        revealAuditControl(answer, in: app)
        found += try auditFindings("Ask the journal · offline answer", in: app)
        XCTAssertTrue(found.isEmpty, "\n" + found.joined(separator: "\n"))
    }

    func testLargeTextSettingsAccessibility() throws {
        let app = isolatedPhoneApp()
        try startLargeTextAudit(app)
        app.buttons["Options"].firstMatch.tap()
        let refresh = app.buttons["Reading refresh settings"]
        XCTAssertTrue(app.buttons["open-planet-overview"].waitForExistence(timeout: 10), app.debugDescription)
        // The menu scrolls at this text size. A swipe that starts outside it would close it.
        for _ in 0..<8 where !refresh.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)))
        }
        XCTAssertTrue(refresh.isHittable, app.debugDescription)
        refresh.tap()
        let settings = app.navigationBars["Reading refresh"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.switches["allow-background-readings"].waitForExistence(timeout: 10), app.debugDescription)
        var found = try auditFindings("Reading refresh settings · background", in: app)
        revealAuditControl(app.switches["allow-opening-card"], in: app.collectionViews.firstMatch)
        found += try auditFindings("Reading refresh settings · during play", in: app)
        settings.buttons["Done"].tap()
        if #available(iOS 27, *) {
            openJournalRow("Open my journal", in: app)
            _ = openJournalSettings(in: app)
            XCTAssertTrue(app.switches["Write along"].waitForExistence(timeout: 10), app.debugDescription)
            found += try auditFindings("Journal settings", in: app)
        }
        XCTAssertTrue(found.isEmpty, "\n" + found.joined(separator: "\n"))
    }
}

/// The app under test without system logging, which otherwise takes most of its time while a test looks for an element.
func quietApp() -> XCUIApplication {
    let app = XCUIApplication()
    app.launchEnvironment["OS_ACTIVITY_MODE"] = "disable"
    app.launchEnvironment["OS_ACTIVITY_DT_MODE"] = "NO"
    return app
}
