import Foundation
import MCP
@testable import PlanetCore
import PlanetTools
import XCTest

private final class ResetJournalCatalogue: URLProtocol, @unchecked Sendable {
    static let tasks = #"""
    {"sections":[{"id":"footprints","rows":[
      {"set":1,"task":{"eng":"Water orchard"},"goal":{"eng":"Water a tree"},"reward":[{"name":{"eng":"Snowspring Archiboo"},"qty":2}]},
      {"set":2,"task":{"eng":"Collect fruit"},"goal":{"eng":"Collect an orchard fruit"},"reward":[{"name":{"eng":"Snowspring Archiboo"},"qty":99}]},
      {"set":3,"task":{"eng":"Carry seeds"},"goal":{"eng":"Carry seeds home"},"reward":[{"name":{"eng":"Snowspring Archiboo"},"qty":5}]}
    ]}]}
    """#

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let body: String
        let url = request.url
        guard let url, url.host == "api.miracleparade.com", !request.httpShouldHandleCookies,
              request.httpBody == nil, url.query == "langs=eng" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        switch url.path {
        case "/v1/datasets/daily-tasks": body = Self.tasks
        case "/v1/datasets/crop-grades":
            body = #"{"sections":[{"rows":[{"item":[{"ref":"crop.8","name":{"eng":"Sunbean"}}]}]}]}"#
        case "/v1/datasets/calendar":
            body = #"""
            {"seasons":[],"market":[{"start":"2026-12-26T06:00:00","end":"2026-12-27T05:59:59","groups":[{"crops":[{"eng":"Sunbean"}]}]}]}
            """#
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class BeforeResetJournalTests: XCTestCase {
    func testReturnTimeSeparatesVisitDeadlinesFromDeadlinesPassedWhileAway() throws {
        let now = try XCTUnwrap(PlanetReading.instant("2026-12-27T04:50:00Z"))
        let reset = try XCTUnwrap(PlanetReading.instant("2026-12-27T05:00:00Z"))
        let guide = BeforeResetGuide(now: now, server: .europe, localZone: TimeZone(secondsFromGMT: 0)!,
                                     reportedReset: nil, language: .player)
        let action = BeforeResetGuide.Action("Check unfinished daily tasks.", by: reset)
        let card = guide.card([action], minutes: 2, returnAt: reset)
        let details = try XCTUnwrap(card.sections.first?.rows.first?.details).map(\.text)

        XCTAssertFalse(details.contains("Deadline falls during this visit"))
        XCTAssertTrue(details.contains { $0.contains("Deadline at or before your return") })
        let unchanged = guide.card([action], minutes: 15).sections.first?.rows.first?.details.map(\.text) ?? []
        XCTAssertFalse(unchanged.contains { $0.contains("your return") })
        XCTAssertFalse(details.contains { $0.localizedCaseInsensitiveContains("available") })
    }

    func testConfirmedDailyActionExplainsResetButTimedEventDoesNot() throws {
        let now = try XCTUnwrap(PlanetReading.instant("2026-12-27T04:50:00Z"))
        let reset = try XCTUnwrap(PlanetReading.instant("2026-12-27T05:00:00Z"))
        let guide = BeforeResetGuide(now: now, server: .europe, localZone: .gmt,
                                     reportedReset: nil, language: .player)
        let event = BeforeResetGuide.Action("Check the event in game.", by: reset)
        let confirmedFootprint = BeforeResetGuide.Action("Water the orchard.", by: reset, explainsDailyReset: true)

        XCTAssertFalse(guide.hasConfirmedDailyAction(atResetAmong: [event]))
        XCTAssertTrue(guide.hasConfirmedDailyAction(atResetAmong: [confirmedFootprint]))
        XCTAssertTrue(guide.hasConfirmedDailyAction(atResetAmong: [event, confirmedFootprint]))
    }

    private let role = PlanetReading.Role(uid: "7", server: "fixture")

    func testSnowDistinguishesUnreportedCountsFromAnExplicitZero() throws {
        let now = try XCTUnwrap(PlanetReading.instant("2026-12-27T04:50:00Z"))
        let clock = BeforeResetGuide(now: now, server: .europe, localZone: .gmt, reportedReset: nil)
        let absent = try JSONDecoder().decode(BeforeResetGuide.SnowReport.self, from: Data("{}".utf8))
        let zero = try JSONDecoder().decode(BeforeResetGuide.SnowReport.self,
                                            from: Data(#"{"built_this_game_day":3,"free_placements":0}"#.utf8))
        XCTAssertEqual(clock.snow(absent, observedAt: nil).detail,
                       "Snowman builds left today · unknown. Free placement space · unknown.")
        XCTAssertTrue(clock.snow(zero, observedAt: nil).detail.hasPrefix(
            "Snowman builds left today · 0. Free placement space · 0."))
        XCTAssertNil(clock.snow(zero, observedAt: nil).action)
    }

    func testActivityPlanUsesServerClockAndRemovesTheBazaarAtItsExactClose() {
        let zone = TimeZone(secondsFromGMT: 0)!
        let beforeClose = BeforeResetGuide(now: ISO8601DateFormatter().date(from: "2026-12-31T23:30:00Z")!,
                                           server: .europe, localZone: zone, reportedReset: nil)
        let openLines = beforeClose.ordered(beforeClose.eventActivityPlan().actions, minutes: nil)
        XCTAssertTrue(openLines[0].contains("Bazaar Fireworks Show"), openLines.description)
        XCTAssertTrue(openLines[0].contains("Open on your game server"), openLines[0])
        XCTAssertTrue(openLines[1].contains("Fireworks with Neighbors"), openLines.description)

        let afterClose = BeforeResetGuide(now: ISO8601DateFormatter().date(from: "2027-01-01T01:00:00Z")!,
                                          server: .europe, localZone: zone, reportedReset: nil)
        let laterLines = afterClose.ordered(afterClose.eventActivityPlan().actions, minutes: nil)
        XCTAssertFalse(laterLines.contains { $0.contains("Bazaar Fireworks Show") }, laterLines.description)
        XCTAssertTrue(laterLines.first?.contains("Fireworks with Neighbors") == true, laterLines.description)
        XCTAssertFalse(laterLines.contains { $0.contains("Jumpstart") })
        XCTAssertTrue(afterClose.eventActivityPlan().details.contains { $0.contains("Later · Jumpstart") })
        for server in [BeforeResetGuide.Server.europe, nil] {
            for stamp in ["2026-10-01T00:00:00Z", "2027-01-05T00:00:00Z"] {
                let clock = BeforeResetGuide(now: ISO8601DateFormatter().date(from: stamp)!,
                                             server: server, localZone: zone, reportedReset: nil)
                XCTAssertTrue(clock.eventActivityPlan().actions.isEmpty)
                XCTAssertTrue(clock.eventActivityPlan().details.isEmpty)
            }
        }
    }

    func testActivityPlanWarnsWhenAnUpcomingWindowPassesBeforeReturn() {
        let zone = TimeZone(secondsFromGMT: 0)!
        let now = ISO8601DateFormatter().date(from: "2026-12-31T20:00:00Z")!
        let returned = now.addingTimeInterval(5 * 60 * 60)
        let plan = BeforeResetGuide(now: now, server: .europe, localZone: zone, reportedReset: nil)
            .eventActivityPlan(returnAt: returned)

        XCTAssertFalse(plan.actions.contains { $0.text.contains("Bazaar Fireworks Show") })
        XCTAssertTrue(plan.details.contains {
            $0.contains("Bazaar Fireworks Show") && $0.contains("will be over when you return")
        }, plan.details.description)
        XCTAssertFalse(plan.details.contains { $0.contains("Jumpstart the New Year") && $0.contains("when you return") })

        let morning = BeforeResetGuide(now: ISO8601DateFormatter().date(from: "2026-12-31T02:00:00Z")!,
                                       server: .europe, localZone: zone, reportedReset: nil)
        let weekend = morning.eventActivityPlan(returnAt: ISO8601DateFormatter().date(from: "2027-01-02T05:00:00Z"))
        XCTAssertTrue(weekend.details.contains { $0.contains("Jumpstart the New Year") && $0.contains("when you return") })
    }

    func testNativeCardReadKeepsTheMCPResultForTheSameHarvest() async throws {
        let observed = try XCTUnwrap(PlanetReading.instant("2026-12-27T04:50:00Z"))
        let shop = HomeShopReading(observedAt: observed, endsAt: observed.addingTimeInterval(3600), bids: [])
        let local = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(),
                                                      homeShop: shop, samplePrices: true, displayAdviceCards: true)
        do {
            let arguments = #"{"harvest":[{"crop":"unknown-fixture","quantity":2}],"home_only":true}"#
            let catalogue = try await local.catalogue()
            let native = try await catalogue.reply("get_home_crop_bids", argumentsJSON: arguments)
            let wire = try await local.client.callTool(name: "get_home_crop_bids",
                arguments: ["harvest": [["crop": "unknown-fixture", "quantity": 2]], "home_only": true])
            let text = wire.content.compactMap { content -> String? in
                if case .text(let text, _, _) = content { return text }
                return nil
            }.joined(separator: "\n")
            XCTAssertEqual(native.text, text)
            XCTAssertEqual(native.cards.count, 1)
            XCTAssertEqual(native.displayCards.count, 1)
            XCTAssertNil(native.displayCards.first?.figure)
            await local.close()
        } catch {
            await local.close()
            throw error
        }
    }

    func testNativeBeforeResetLimitsSnowmenEvenWithOpenSnowyGround() async throws {
        let now = try XCTUnwrap(PlanetReading.instant("2026-12-27T04:50:00Z"))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ResetJournalCatalogue.self]
        let reader = CatalogueReader(session: URLSession(configuration: config))
        let shop = HomeShopReading(observedAt: now, endsAt: nil, bids: [])
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let local = try await LocalPlanetSession.open(in: scope, readings: [], goals: PlayGoalJournal(), homeShop: shop,
                                                       gradeReader: reader, samplePrices: true)
        let tools = try await local.catalogue()
        func plan(_ placed: Int) async throws -> String {
            try await tools.perform("plan_before_reset", argumentsJSON: #"""
            {"clock":{"game_server":"europe"},"minutes":15,
             "snow":{"snow_on_ground":true,"built_this_game_day":1,"snowmen_placed":\#(placed),"free_placements":2}}
            """#)
        }
        let one = try await plan(7)
        let full = try await plan(8)
        let check = try await plan(9)
        await local.close()

        XCTAssertTrue(one.contains("Try building up to 1 small snowman"), one)
        XCTAssertTrue(full.contains("Free placement space · 0"), full)
        XCTAssertTrue(full.contains("only if you’re willing to lose an old snowman"), full)
        XCTAssertFalse(full.contains("Try building"), full)
        XCTAssertTrue(check.contains("Recount the snowmen on your planet"), check)
        XCTAssertFalse(check.contains("Try building"), check)
    }

    func testTheOpenPlanetSetsTheClockUntilThePlayerNamesAnother() async throws {
        let now = try XCTUnwrap(PlanetReading.instant("2026-12-27T04:50:00Z"))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ResetJournalCatalogue.self]
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "7", server: "os_euro"))
        let local = try await LocalPlanetSession.open(in: scope, readings: [], goals: PlayGoalJournal(),
                                                       homeShop: HomeShopReading(observedAt: now, endsAt: nil, bids: []),
                                                       gradeReader: CatalogueReader(session: URLSession(configuration: config)),
                                                       samplePrices: true)
        let tools = try await local.catalogue()
        let reply = try await tools.reply("plan_before_reset", argumentsJSON: #"{"clock":{"local_timezone":"UTC"}}"#)
        let home = reply.text
        let card = try XCTUnwrap(reply.cards.first)
        let reset = try XCTUnwrap(PlanetReading.instant("2026-12-27T05:00:00Z"))
        XCTAssertEqual(card.kind, .beforeReset)
        XCTAssertEqual(card.expires?.date, reset)
        XCTAssertEqual(card.sections.first?.rows.first?.deadline, reset)
        XCTAssertEqual(card.actions, [.openDailyGuide])
        XCTAssertTrue(card.plainText(at: reset).contains("Deadline passed"))
        let away = try await tools.reply("plan_before_reset", argumentsJSON:
            #"{"clock":{"local_timezone":"UTC"},"minutes":2,"return_at":"2026-12-27T05:00:00Z"}"#)
        let awayRow = try XCTUnwrap(away.cards.first?.sections.first?.rows.first)
        XCTAssertTrue(away.text.contains("Deadline at or before your return"), away.text)
        XCTAssertFalse(awayRow.details.contains { $0.text.contains("Deadline falls during this visit") })
        XCTAssertTrue(awayRow.details.contains { $0.text.contains("Deadline at or before your return") })
        XCTAssertEqual(awayRow.value, "Check in game")
        XCTAssertFalse(awayRow.details.contains { $0.text.localizedCaseInsensitiveContains("available") })
        let abroad = try await tools.perform("plan_before_reset", argumentsJSON:
            #"{"clock":{"game_server":"asia","local_timezone":"UTC"}}"#)
        let typedReply = try await tools.reply("plan_before_reset", argumentsJSON:
            #"{"clock":{"local_timezone":"UTC"},"use_saved_plan":false}"#)
        let typedOnly = typedReply.text
        XCTAssertNil(try XCTUnwrap(typedReply.cards.first).expires)
        let chats = try await tools.perform("plan_neighbor_chats", argumentsJSON: "{}")
        await local.close()

        XCTAssertTrue(home.contains("published server schedule"), home)
        XCTAssertTrue(home.contains("in 0 h 10 min"), home)
        XCTAssertTrue(abroad.contains("in 17 h 10 min"), abroad)
        XCTAssertTrue(typedOnly.contains("Next game reset unconfirmed"), typedOnly)
        XCTAssertTrue(chats.contains("Checking chats since"), chats)
    }

    func testNativeBeforeResetRechecksADoneCounterFromAnotherGameDay() async throws {
        let now = try XCTUnwrap(PlanetReading.instant("2026-12-27T05:10:00Z"))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ResetJournalCatalogue.self]
        let reader = CatalogueReader(session: URLSession(configuration: config))
        let shop = HomeShopReading(observedAt: now, endsAt: nil, bids: [])
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let local = try await LocalPlanetSession.open(in: scope, readings: [], goals: PlayGoalJournal(), homeShop: shop,
                                                       gradeReader: reader, samplePrices: true)
        let tools = try await local.catalogue()
        func check(_ confirmed: String) async throws -> String {
            try await tools.perform("plan_before_reset", argumentsJSON: #"""
            {"clock":{"game_server":"europe"},"checklist":{"source":"screenshot","observed_at":"2026-12-27T04:50:00Z",
             "tasks":[{"board":"footprints","title":"Water orchard","set":1,"done":true,"confirmed_at":"\#(confirmed)"}]}}
            """#)
        }
        let earlier = try await check("2026-12-27T04:59:59Z")
        let later = try await check("2026-12-27T05:11:00Z")
        let current = try await check("2026-12-27T05:00:00Z")
        await local.close()

        for answer in [earlier, later] {
            XCTAssertTrue(answer.contains("Check open Footprints and their rewards in game."), answer)
            XCTAssertTrue(answer.contains("Water orchard"), answer)
            XCTAssertFalse(answer.contains("Do a confirmed open Snowfall Footprint"), answer)
        }
        XCTAssertFalse(current.contains("Water orchard"), current)
        XCTAssertFalse(current.contains("Check open Footprints and their rewards in game."), current)
    }

    func testNativeBeforeResetRanksAConfirmedFootprintBeforeASnowCheckAtTheSameDeadline() async throws {
        let now = try XCTUnwrap(PlanetReading.instant("2026-12-27T04:50:00Z"))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ResetJournalCatalogue.self]
        let reader = CatalogueReader(session: URLSession(configuration: config))
        let shop = HomeShopReading(observedAt: now, endsAt: nil, bids: [])
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let local = try await LocalPlanetSession.open(in: scope, readings: [], goals: PlayGoalJournal(), homeShop: shop,
                                                       gradeReader: reader, samplePrices: true)
        let tools = try await local.catalogue()
        let check = try await tools.perform("plan_before_reset", argumentsJSON: #"""
        {"clock":{"game_server":"europe","local_timezone":"America/New_York"},"minutes":15,
         "snow":{"snow_on_ground":true,"built_this_game_day":1},
         "checklist":{"source":"screenshot","observed_at":"2026-12-27T04:45:00Z","tasks":[
           {"board":"footprints","title":"Water orchard","set":1,"done":false}
         ]}}
        """#)
        let ready = try await tools.perform("plan_before_reset", argumentsJSON: #"""
        {"clock":{"game_server":"europe","local_timezone":"America/New_York"},"minutes":15,
         "snow":{"snow_on_ground":true,"built_this_game_day":1,"free_placements":1},
         "checklist":{"source":"screenshot","observed_at":"2026-12-27T04:45:00Z","tasks":[
           {"board":"footprints","title":"Water orchard","set":1,"done":false}
         ]}}
        """#)
        await local.close()

        let task = try XCTUnwrap(check.range(of: "Do a confirmed open Snowfall Footprint"), check)
        let placementCheck = try XCTUnwrap(check.range(of: "Check the open snowy space and available placements"), check)
        XCTAssertLessThan(task.lowerBound, placementCheck.lowerBound, check)
        XCTAssertEqual(check.components(separatedBy: "Before 2026-12-27 00:00:00 -05:00").count, 3, check)
        let build = try XCTUnwrap(ready.range(of: "Try building up to 1 small snowman"), ready)
        let equalDeadlineTask = try XCTUnwrap(ready.range(of: "Do a confirmed open Snowfall Footprint"), ready)
        XCTAssertLessThan(build.lowerBound, equalDeadlineTask.lowerBound, ready)
    }

    func testNativeBeforeResetKeepsLocalDeadlinesWhenTheCropRotationNeedsAGameDate() async throws {
        let now = try XCTUnwrap(PlanetReading.instant("2026-12-27T04:50:00Z"))
        let shop = HomeShopReading(observedAt: now, endsAt: nil, bids: [])
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ResetJournalCatalogue.self]
        let reader = CatalogueReader(session: URLSession(configuration: config))
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let local = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, homeShop: shop,
                                                      gradeReader: reader, samplePrices: true)
        let tools = try await local.catalogue()

        let missingDate = try await tools.perform("plan_before_reset", argumentsJSON: #"""
        {"clock":{"next_reset_at":"2026-12-27T05:00:00Z","local_timezone":"America/New_York"},"minutes":15,
         "snow":{"snow_on_ground":true,"building_unlocked":true,"built_this_game_day":1,"free_placements":2}}
        """#)
        let suppliedDate = try await tools.perform("plan_before_reset", argumentsJSON: #"""
        {"clock":{"next_reset_at":"2026-12-27T05:00:00Z","game_date":"2026-12-27","local_timezone":"America/New_York"}}
        """#)
        let knownServer = try await tools.perform("plan_before_reset", argumentsJSON: #"""
        {"clock":{"game_server":"europe","local_timezone":"America/New_York"}}
        """#)
        let emptyCalendar = try await tools.perform("plan_before_reset", argumentsJSON: #"""
        {"clock":{"next_reset_at":"2026-12-27T05:00:00Z","game_date":"2026-12-29","local_timezone":"America/New_York"}}
        """#)
        await local.close()

        XCTAssertTrue(missingDate.contains("Next game reset · 2026-12-27 00:00:00 -05:00 · player report"), missingDate)
        XCTAssertTrue(missingDate.contains("Before 2026-12-27 00:00:00 -05:00"), missingDate)
        XCTAssertTrue(missingDate.contains("Snowman builds left today · 2"), missingDate)
        XCTAssertTrue(missingDate.contains("choose the game server or enter the in-game date"), missingDate)
        XCTAssertFalse(missingDate.contains("Sunbean"), missingDate)
        XCTAssertTrue(suppliedDate.contains("Published rotation · Sunbean") && suppliedDate.contains("in game-server time"), suppliedDate)
        XCTAssertFalse(suppliedDate.contains("Current rotation"), suppliedDate)
        XCTAssertTrue(knownServer.contains("Current rotation · Sunbean") && knownServer.contains("until 2026-12-27 00:00:00 -05:00"), knownServer)
        XCTAssertTrue(emptyCalendar.contains("calendar returned no featured crops"), emptyCalendar)
    }

    func testNativeBeforeResetUsesScopedJournalAndPreservesSavedBidDeadline() async throws {
        let now = try XCTUnwrap(PlanetReading.instant("2026-12-27T04:50:00Z"))
        let older = try XCTUnwrap(PlanetReading.instant("2026-12-26T04:50:00Z"))
        let giftAt = try XCTUnwrap(PlanetReading.instant("2026-12-26T06:00:00Z"))
        var board = CropBoard(observedAt: now, rowsSeen: 2, offers: [
            .init(itemID: "8", code: "SampleBuyer", unitPrice: 9, name: "Sunbean"),
            .init(itemID: "9", code: "SampleBuyer", unitPrice: 10, name: "Pear")
        ])
        board.endsAt = now.addingTimeInterval(300)
        let shop = HomeShopReading(observedAt: now, endsAt: now.addingTimeInterval(480),
                                   bids: [.init(itemID: "8", name: "Sunbean", unitPrice: 5)], board: board)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ResetJournalCatalogue.self]
        let reader = CatalogueReader(session: URLSession(configuration: config))
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let guide = try JSONDecoder().decode(DailyGuide.self, from: Data(ResetJournalCatalogue.tasks.utf8))
        let list = DailyGuide.Checklist(guide: guide, openIDs: guide.search("Water orchard").map(\.id), at: now)
        _ = try await journal.saveChecklist(list, replacing: nil, in: scope)
        _ = try await journal.recordCrops([("8", "Sunbean", 5), ("9", "Pear", 4)], in: scope, now: older)
        try await journal.recordGift(.init(name: "Garden Friend", gift: "Pear", timing: .instant(giftAt)), in: scope)
        var cook = PlayGoal(title: "Keep enough for the soup")
        cook.recipe = try JSONDecoder().decode(SavedRecipe.self, from: Data(#"""
        {"slug":"sample-soup","title":"Sample soup","ingredients":["2 Sunbean"],"hasIngredientSlots":true,"savedAt":0,
         "marketIDs":{"crop.8":"8"},"requirements":[{"label":"Sunbean","quantity":2,"choices":[{"id":"crop.8","name":"Sunbean"}],"partial":false}]}
        """#.utf8))
        _ = try await journal.save(cook, in: scope)
        var craft = PlayGoal(title: "Make a lantern")
        craft.recipe = try JSONDecoder().decode(SavedRecipe.self, from: Data(#"""
        {"slug":"sample-lantern","title":"Sample lantern","ingredients":["1 Metal"],"hasIngredientSlots":true,"savedAt":0,
         "requirements":[{"label":"Metal","quantity":1,"choices":[{"id":"material.1","name":"Metal"}],"partial":false}]}
        """#.utf8))
        _ = try await journal.save(craft, in: scope)

        let local = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, homeShop: shop,
                                                      gradeReader: reader, samplePrices: true)
        let tools = try await local.catalogue()
        let screenshotSave = try await tools.perform("save_daily_tasks", argumentsJSON: #"""
        {"open":[{"board":"footprints","title":"Collect fruit","set":2}],"screenshot":{"captured_at":"2026-12-26T04:50:00Z"}}
        """#)
        XCTAssertTrue(screenshotSave.contains("New counters added: 1"), screenshotSave)
        _ = try await tools.perform("save_daily_tasks", argumentsJSON:
            #"{"open":[{"board":"footprints","title":"Carry seeds","set":3}],"screenshot":{}}"#)
        let report = try await tools.perform("plan_before_reset", argumentsJSON: #"""
        {"clock":{"game_server":"europe","local_timezone":"America/New_York"},"minutes":12,
         "snow":{"snow_on_ground":true,"built_this_game_day":1,"snowmen_placed":7}}
        """#)
        let bid = try XCTUnwrap(report.range(of: "Recheck the displayed bid. Check buyer SampleBuyer"), report)
        let footprint = try XCTUnwrap(report.range(of: "Do a confirmed open Snowfall Footprint"), report)
        XCTAssertLessThan(bid.lowerBound, footprint.lowerBound)
        XCTAssertTrue(report.contains("Before 2026-12-26 23:55:00 -05:00"), report)
        XCTAssertTrue(report.contains("Total: 27 Dough"), report)
        XCTAssertTrue(report.contains("Sunbean [8] · 5 counted · keep 2 · 3 available"), report)
        XCTAssertTrue(report.contains("Pear [9] · 4 counted") && report.contains("a later recipe or gift may have used this stack"), report)
        XCTAssertTrue(report.contains("Unchecked Footprints list 2 Archiboos"), report)
        XCTAssertTrue(report.contains("Recheck Footprints from another game day or screenshots with an unknown capture time"), report)
        XCTAssertFalse(report.contains("99 Archiboos"), report)
        XCTAssertTrue(report.contains("Current rotation · Sunbean"), report)
        let kept = try await tools.perform("plan_before_reset", argumentsJSON:
            #"{"clock":{"game_server":"europe"},"keep":{"8":4}}"#)
        XCTAssertTrue(kept.contains("keep 4 · 1 available"), kept)
        XCTAssertTrue(kept.contains("Total: 9 Dough"), kept)
        let override = try await tools.perform("plan_before_reset", argumentsJSON: #"""
        {"clock":{"game_server":"europe"},"use_saved_plan":false,"harvest":[{"crop":"8","quantity":2}]}
        """#)
        XCTAssertTrue(override.contains("Total: 18 Dough"), override)
        XCTAssertFalse(override.contains("Saved Footprints"), override)
        XCTAssertFalse(override.contains("Player-reported counts"), override)
        await local.close()

        let strongerHome = HomeShopReading(observedAt: now, endsAt: shop.endsAt,
                                           bids: [.init(itemID: "8", name: "Sunbean", unitPrice: 12)], board: board)
        let atHome = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, homeShop: strongerHome,
                                                       gradeReader: reader, samplePrices: true)
        let homeTools = try await atHome.catalogue()
        let homePlan = try await homeTools.perform("plan_before_reset", argumentsJSON:
            #"{"clock":{"game_server":"europe","local_timezone":"America/New_York"}}"#)
        await atHome.close()
        XCTAssertTrue(homePlan.contains("Sell the priced stacks at home.\nBefore 2026-12-26 23:58:00 -05:00"), homePlan)
        XCTAssertTrue(homePlan.contains("Total: 36 Dough"), homePlan)
        XCTAssertTrue(homePlan.contains("Buyer comparison expires: 2026-12-27T04:55:00Z"), homePlan)

        let atExpiry = try XCTUnwrap(board.endsAt)
        let homeAfterBid = HomeShopReading(observedAt: atExpiry, endsAt: shop.endsAt, bids: shop.bids, board: board)
        let expired = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, homeShop: homeAfterBid,
                                                        gradeReader: reader, samplePrices: true)
        let expiredTools = try await expired.catalogue()
        let repriced = try await expiredTools.perform("plan_before_reset", argumentsJSON: #"{"clock":{"game_server":"europe"}}"#)
        XCTAssertTrue(repriced.contains("Total: 15 Dough"), repriced)
        XCTAssertFalse(repriced.contains("SampleBuyer"), repriced)
        await expired.close()

        let current = try await journal.read(scope)
        XCTAssertEqual(current.cropBag.map(\.quantity).sorted(), [4, 5])
        XCTAssertEqual(current.checklist?.completed.count, 0)
        let other = PlayGoalScope(journalID: UUID(), role: .init(uid: "8", server: role.server))
        let openOther = try await LocalPlanetSession.open(in: other, readings: [], goals: journal, homeShop: shop,
                                                          gradeReader: reader, samplePrices: true)
        let otherTools = try await openOther.catalogue()
        let foreign = try await otherTools.perform("plan_before_reset", argumentsJSON: #"{"clock":{"game_server":"europe"}}"#)
        XCTAssertFalse(foreign.contains("Water orchard"), foreign)
        XCTAssertFalse(foreign.contains("SampleBuyer"), foreign)
        await openOther.close()
    }

    func testNativeBeforeResetPricesTheLatestCountOfAnExactlyLinkedCrop() async throws {
        let now = try XCTUnwrap(PlanetReading.instant("2026-12-27T04:50:00Z"))
        let old = try XCTUnwrap(PlanetReading.instant("2026-12-26T14:00:00Z"))
        let recounted = try XCTUnwrap(PlanetReading.instant("2026-12-26T16:00:00Z"))
        let shop = HomeShopReading(observedAt: now, endsAt: now.addingTimeInterval(480),
                                   bids: [.init(itemID: "8", name: "Sunbean", unitPrice: 5)], board: nil)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ResetJournalCatalogue.self]
        let reader = CatalogueReader(session: URLSession(configuration: config))
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let grade = CropGrade(id: "crop.8", itemID: "8", name: "Sunbean")
        let slot = BackpackSlot(sample: Data(repeating: 100, count: 240), quantity: 5, confident: true)
        _ = try await journal.identifySlot(slot, name: "", grade: grade, quantity: 5,
                                           replacing: nil, in: scope, takenAt: old)

        let local = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, homeShop: shop,
                                                      gradeReader: reader, samplePrices: true)
        let tools = try await local.catalogue()
        let args = #"{"clock":{"game_server":"europe"},"home_only":true}"#
        let first = try await tools.perform("plan_before_reset", argumentsJSON: args)
        XCTAssertTrue(first.contains("Total: 25 Dough"), first)

        let transfer = Data(#"""
        {"format":"petit-player-v3","exported_at":"2026-12-26T15:00:00Z","goals":[],"observations":[],
         "crop_watches":[],"markets":{},"ingredient_counts":[
            {"uid":"7","server":"fixture","item_id":"crop.8","quantity":1,"observed_at":"2026-12-26T15:00:00Z"}
         ]}
        """#.utf8)
        let preview = try await journal.previewPortablePlayer(transfer, in: scope)
        let restored = try await journal.restore(preview.plan)
        XCTAssertEqual(restored.cropBag.first?.quantity, 5)
        XCTAssertEqual(restored.recordedIngredients.first?.quantity, 1)
        let imported = try await tools.perform("plan_before_reset", argumentsJSON: args)
        XCTAssertTrue(imported.contains("Sunbean [8] · 1 counted · keep 0 · 1 available"), imported)
        XCTAssertTrue(imported.contains("Total: 5 Dough"), imported)

        _ = try await journal.recordCrop(itemID: "8", name: "Sunbean", quantity: 3, in: scope, now: recounted)
        let updated = try await tools.perform("plan_before_reset", argumentsJSON: args)
        XCTAssertTrue(updated.contains("Total: 15 Dough"), updated)
        await local.close()
    }

    func testNativeBeforeResetPlacesRemainingVisitsByTheDeadline() async throws {
        let now = try XCTUnwrap(PlanetReading.instant("2026-12-27T04:50:00Z"))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ResetJournalCatalogue.self]
        let reader = CatalogueReader(session: URLSession(configuration: config))
        let shop = HomeShopReading(observedAt: now, endsAt: nil, bids: [])
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let gifted = try XCTUnwrap(PlanetReading.instant("2026-12-26T06:00:00Z"))
        try await journal.recordGift(.init(name: "Aster", gift: "Pear", timing: .instant(gifted)), in: scope)
        try await journal.recordGift(.init(name: "Brook", gift: "Pear", timing: .day(date: "2026-12-26", timeZone: "UTC")), in: scope)
        let future = Date.now.addingTimeInterval(86_400)
        try await journal.recordGift(.init(name: "Cook", gift: "Pear", timing: .instant(future)), in: scope, now: future)
        let card = PlanetReading(role: role, source: "Fixture Planet Card", observedAt: gifted, counters: [:],
                                 roster: .init(names: ["Aster", "Brook", "Cook"], unnamedCount: 0))
        let local = try await LocalPlanetSession.open(in: scope, readings: [card], goals: journal, homeShop: shop,
                                                      gradeReader: reader, samplePrices: true)
        let tools = try await local.catalogue()
        let clock = #""clock":{"game_server":"europe","local_timezone":"America/New_York"}"#
        let saved = try await tools.perform("plan_before_reset", argumentsJSON: "{\(clock)}")
        let typed = try await tools.perform("plan_before_reset", argumentsJSON: "{\(clock),\"use_saved_plan\":false}")
        try await journal.recordGift(.init(name: "Cook", gift: "Apple", timing: .instant(gifted)), in: scope)
        let unclear = try await tools.perform("plan_before_reset", argumentsJSON: "{\(clock)}")
        await local.close()

        XCTAssertTrue(saved.contains("Visit Cook. No gift is reported since reset. Plan the gift round to choose what to pack.\nBefore 2026-12-27 00:00:00 -05:00"), saved)
        XCTAssertTrue(saved.contains("Check whether an earlier gift already counts today · Brook"), saved)
        XCTAssertTrue(saved.contains("Check the recorded gift time"), saved)
        XCTAssertFalse(typed.contains("Visit Cook"), typed)
        XCTAssertFalse(typed.contains("Neighbor roster"), typed)
        XCTAssertFalse(unclear.contains("Visit Cook"), unclear)
        XCTAssertTrue(unclear.contains("Check whether Brook still takes a gift today."), unclear)
    }

    func testNativeReservedStackStillAsksForARecountAfterItsGift() async throws {
        let counted = try XCTUnwrap(PlanetReading.instant("2026-12-26T06:00:00Z"))
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let before = try await journal.recordCrop(itemID: "9", name: "Pear", quantity: 4, in: scope, now: counted)
        let shop = HomeShopReading(observedAt: counted, endsAt: nil, bids: [])
        XCTAssertFalse(before.bagSale(using: shop, keep: ["9": 4]).contains("Recount before relying on this reserve"))
        try await journal.recordGift(.init(name: "Aster", gift: "Pear", timing: .instant(counted.addingTimeInterval(60))), in: scope)
        let after = try await journal.read(scope).bagSale(using: shop, keep: ["9": 4])
        XCTAssertTrue(after.contains("keep 4 · 0 available"), after)
        XCTAssertTrue(after.contains("Recount before relying on this reserve"), after)
    }

    func testNativeSaleWaitsForALaterImportedCount() async throws {
        let now = try XCTUnwrap(PlanetReading.instant("2026-12-27T04:50:00Z"))
        let shop = HomeShopReading(observedAt: now, endsAt: now.addingTimeInterval(480),
                                   bids: [.init(itemID: "8", name: "Sunbean", unitPrice: 5)], board: nil)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ResetJournalCatalogue.self]
        let reader = CatalogueReader(session: URLSession(configuration: config))
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        // Practice prices keep an old clock, so the count must be ahead of the real one.
        let later = Date.now.addingTimeInterval(90)
        let stamp = PlanetReading.exportTimestamp(later)
        let packet = Data(#"""
        {"format":"petit-player-v3","exported_at":"\#(stamp)","goals":[],"observations":[],
         "crop_watches":[],"markets":{},"ingredient_counts":[
            {"uid":"7","server":"fixture","item_id":"crop.8","quantity":6,"observed_at":"\#(stamp)"}
         ]}
        """#.utf8)
        let preview = try await journal.previewPortablePlayer(packet, in: scope)
        let restored = try await journal.restore(preview.plan)
        let local = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, homeShop: shop,
                                                      gradeReader: reader, samplePrices: true)
        let tools = try await local.catalogue()
        let reset = try await tools.perform("plan_before_reset", argumentsJSON: #"{"clock":{"game_server":"europe"}}"#)
        let sale = try await tools.perform("plan_bag_sale", argumentsJSON: #"{"home_only":true}"#)
        await local.close()
        for report in [reset, sale] {
            XCTAssertFalse(report.contains("Total: 30 Dough"), report)
            XCTAssertTrue(report.contains("newer than the comparison"), report)
        }
        let plan = try await reader.marketSalePlan(restored)
        let counted = plan.bagSaleAdvice(using: shop, at: now, confirmedBy: later.addingTimeInterval(1)).text
        XCTAssertTrue(counted.contains("Total: 30 Dough"), counted)
        let unchanged = try await journal.read(scope)
        XCTAssertEqual(unchanged, restored)
    }

    func testNativeSalePricesAnImportedCropWithoutRequiringAMarketBagCount() async throws {
        let now = try XCTUnwrap(PlanetReading.instant("2026-12-27T04:50:00Z"))
        let shop = HomeShopReading(observedAt: now, endsAt: now.addingTimeInterval(480),
                                   bids: [.init(itemID: "8", name: "Sunbean", unitPrice: 5)], board: nil)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ResetJournalCatalogue.self]
        let reader = CatalogueReader(session: URLSession(configuration: config))
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let transfer = Data(#"""
        {"format":"petit-player-v3","exported_at":"2026-12-26T15:00:00Z","goals":[],"observations":[],
         "crop_watches":[],"markets":{},"ingredient_counts":[
            {"uid":"7","server":"fixture","item_id":"crop.8","quantity":6,"observed_at":"2026-12-26T15:00:00Z"},
            {"uid":"7","server":"fixture","item_id":"forage.8","quantity":30,"observed_at":"2026-12-26T15:00:00Z"}
         ]}
        """#.utf8)
        let preview = try await journal.previewPortablePlayer(transfer, in: scope)
        let restored = try await journal.restore(preview.plan)
        XCTAssertTrue(restored.cropBag.isEmpty)
        var goal = PlayGoal(title: "Make the soup first")
        goal.recipe = try JSONDecoder().decode(SavedRecipe.self, from: Data(#"""
        {"slug":"sample-soup","title":"Sample soup","ingredients":["2 Sunbean"],"hasIngredientSlots":true,"savedAt":0,
         "requirements":[{"label":"Sunbean","quantity":2,"choices":[{"id":"crop.8","name":"Sunbean"}],"partial":false}]}
        """#.utf8))
        _ = try await journal.save(goal, in: scope)
        var visit = PlayGoal(title: "Bring a gift")
        visit.giftVisit = try JSONDecoder().decode(SavedGiftVisit.self, from: Data(#"""
        {"neighborSlug":"garden-friend","neighborName":"Garden Friend","giftID":"crop.8","giftName":"Sunbean",
         "reaction":"Liked","savedAt":0}
        """#.utf8))
        _ = try await journal.save(visit, in: scope)
        let local = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, homeShop: shop,
                                                      gradeReader: reader, samplePrices: true)
        let tools = try await local.catalogue()
        let resetArgs = #"{"clock":{"game_server":"europe"},"home_only":true}"#
        let beforeReset = try await tools.perform("plan_before_reset", argumentsJSON: resetArgs)
        let bagSale = try await tools.perform("plan_bag_sale", argumentsJSON: #"{"home_only":true}"#)
        for report in [beforeReset, bagSale] {
            XCTAssertTrue(report.contains("Sunbean [8] · 6 counted · keep 3 · 3 available"), report)
            XCTAssertTrue(report.contains("Total: 15 Dough"), report)
            XCTAssertTrue(report.contains("forage.8"), report)
        }
        let readBack = try await journal.read(scope)
        XCTAssertTrue(readBack.cropBag.isEmpty)
        XCTAssertEqual(readBack.recordedIngredients, restored.recordedIngredients)
        let giftAt = try XCTUnwrap(PlanetReading.instant("2026-12-26T16:00:00Z"))
        try await journal.recordGift(.init(name: "Garden Friend", gift: "Sunbean", timing: .instant(giftAt)), in: scope)
        let needsRecount = try await tools.perform("plan_before_reset", argumentsJSON: resetArgs)
        XCTAssertFalse(needsRecount.contains("Total:"), needsRecount)
        XCTAssertTrue(needsRecount.contains("Recheck Sunbean"), needsRecount)
        await local.close()
    }

    func testNativeBeforeResetKeepsConfirmedDailyFootprintsAtSnowfallClose() async throws {
        let close = Snowfall.end
        let countedAt = close.addingTimeInterval(-600)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ResetJournalCatalogue.self]
        let reader = CatalogueReader(session: URLSession(configuration: config))
        let guide = try JSONDecoder().decode(DailyGuide.self, from: Data(ResetJournalCatalogue.tasks.utf8))
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let list = DailyGuide.Checklist(guide: guide, openIDs: guide.search("Water orchard").map(\.id), at: countedAt)
        _ = try await journal.saveChecklist(list, replacing: nil, in: scope)
        let saved = try await journal.read(scope)
        let clock = #"{"clock":{"game_server":"europe","local_timezone":"America/New_York"}}"#

        let lastMinute = HomeShopReading(observedAt: close.addingTimeInterval(-60), endsAt: nil, bids: [])
        let seasonal = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, homeShop: lastMinute,
                                                         gradeReader: reader, samplePrices: true)
        let winter = try await seasonal.catalogue().perform("plan_before_reset", argumentsJSON: clock)
        await seasonal.close()
        XCTAssertTrue(winter.contains("Do a confirmed open Snowfall Footprint · Water a tree"), winter)
        XCTAssertTrue(winter.contains("Before 2027-02-21 17:00:00 -05:00"), winter)
        XCTAssertTrue(winter.contains("Unchecked Footprints list 2 Archiboos"), winter)

        let atClose = HomeShopReading(observedAt: close, endsAt: nil, bids: [])
        let ordinary = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, homeShop: atClose,
                                                         gradeReader: reader, samplePrices: true)
        let tools = try await ordinary.catalogue()
        let savedTask = try await tools.perform("plan_before_reset", argumentsJSON: clock)
        let suppliedTasks = try await tools.perform("plan_before_reset", argumentsJSON: #"""
        {"clock":{"game_server":"europe","local_timezone":"America/New_York"},
         "checklist":{"source":"screenshot","observed_at":"2027-02-21T21:50:00Z","tasks":[
           {"board":"footprints","title":"Water orchard","set":1,"done":false},
           {"board":"footprints","title":"Collect fruit","set":2,"done":false,"confirmed_at":"2027-02-20T21:50:00Z"}
         ]}}
        """#)
        let staleReport = try await tools.perform("plan_before_reset", argumentsJSON: #"""
        {"clock":{"game_server":"europe","local_timezone":"America/New_York"},
         "checklist":{"source":"screenshot","observed_at":"2027-02-20T21:50:00Z","tasks":[
           {"board":"footprints","title":"Water orchard","set":1,"done":false}
         ]}}
        """#)
        await ordinary.close()

        for answer in [savedTask, suppliedTasks] {
            XCTAssertTrue(answer.contains("Do this confirmed open Footprint · Water a tree"), answer)
            XCTAssertTrue(answer.contains("Before 2027-02-22 00:00:00 -05:00"), answer)
            XCTAssertFalse(answer.contains("Archiboo"), answer)
            XCTAssertFalse(answer.contains("Confirmed open · Footprints · Collect fruit"), answer)
            XCTAssertFalse(answer.contains("Collect an orchard fruit"), answer)
        }
        XCTAssertTrue(suppliedTasks.contains("Recheck older or unclear Footprints"), suppliedTasks)
        XCTAssertTrue(suppliedTasks.contains("Footprints · Collect fruit · Set 2"), suppliedTasks)
        XCTAssertTrue(staleReport.contains("Check open Footprints and their rewards in game."), staleReport)
        XCTAssertFalse(staleReport.contains("Do this confirmed open Footprint"), staleReport)
        let after = try await journal.read(scope)
        XCTAssertEqual(after, saved)
    }

    func testSavedFootprintsKeepCaptureDatesAcrossReopenAndCheckmarks() throws {
        let guide = try JSONDecoder().decode(DailyGuide.self, from: Data(ResetJournalCatalogue.tasks.utf8))
        let start = try XCTUnwrap(PlanetReading.instant("2026-12-26T05:00:00Z"))
        let now = start.addingTimeInterval(2700)
        let old = start.addingTimeInterval(-60)
        let id = try XCTUnwrap(guide.search("Water orchard").first?.id)
        let legacy = DailyGuide.Checklist(guide: guide, openIDs: [id], evidence: "Screenshot captured \(old.ISO8601Format()).", at: now)
        XCTAssertTrue(legacy.footprints(since: start, through: now).open.isEmpty)
        let earlier = DailyGuide.Checklist(guide: guide, openIDs: [id], observation: .screenshot(capturedAt: old), at: now)
        let reopened = try JSONDecoder().decode(DailyGuide.Checklist.self, from: JSONEncoder().encode(earlier))
        XCTAssertTrue(reopened.footprints(since: start, through: now).needsRecheck)
        let explicitlyOpen = reopened.changing(id, done: false, at: now)
        XCTAssertEqual(explicitlyOpen.footprints(since: start, through: now).open.flatMap(\.tasks).count, 1)
        XCTAssertEqual(explicitlyOpen.changing(id, done: false, at: now.addingTimeInterval(30)), explicitlyOpen)
        let unknown = reopened.addingMissing(from: guide, openIDs: [id], observation: .screenshot(capturedAt: nil),
                                            confirmingOlderMatches: true, at: now)
        XCTAssertEqual(unknown, reopened)
        let recent = reopened.addingMissing(from: guide, openIDs: [id], observation: .screenshot(capturedAt: now.addingTimeInterval(-120)),
                                           confirmingOlderMatches: true, at: now)
        XCTAssertEqual(recent.footprints(since: start, through: now).open.flatMap(\.tasks).count, 1)
        let finished = recent.changing(id, done: true, at: now)
        XCTAssertTrue(finished.footprints(since: start, through: now).open.isEmpty)
        XCTAssertFalse(finished.footprints(since: start, through: now).needsRecheck)
    }
}

/// An open "Cook a dish" Footprint and one learned dish that takes two Oats (material.101).
private final class CookingFootprintCatalogue: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let body: String
        guard let url = request.url, url.host == "api.miracleparade.com", !request.httpShouldHandleCookies,
              request.httpBody == nil, url.query == "langs=eng" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        switch url.path {
        case "/v1/datasets/daily-tasks":
            body = #"{"sections":[{"id":"footprints","rows":[{"set":1,"task":{"eng":"Cook dinner"},"goal":{"eng":"Cook a dish"}}]}]}"#
        case "/v1/datasets/crop-grades":
            body = #"{"sections":[{"rows":[{"item":[{"ref":"crop.8","name":{"eng":"Sunbean"}}]}]}]}"#
        case "/v1/datasets/calendar":
            body = #"{"seasons":[],"market":[{"start":"2026-12-26T06:00:00","end":"2026-12-27T05:59:59","groups":[{"crops":[{"eng":"Sunbean"}]}]}]}"#
        case "/v1/datasets/cooking":
            body = #"""
            {"sections":[{"id":"dishes","rows":[
              {"chef":1,"category":{"eng":"Simple"},"dish":[{"ref":"recipe.101","name":{"eng":"Oat Broth"}}],"cookware":{"eng":"Cooking Pot"}}]}]}
            """#
        case "/v1/recipe":
            body = #"[{"id":"recipe.101","slug":"oat-broth","name":{"eng":"Oat Broth"}}]"#
        case "/v1/recipe/oat-broth":
            body = #"""
            {"id":"recipe.101","slug":"oat-broth","name":{"eng":"Oat Broth"},
             "dish":{"cookware":{"eng":"Cooking Pot"},"source":{"type":"chef"},"slots":[
               {"label":{"eng":"Grain"},"qty":2,"options":[{"fits":[{"id":"material.101","name":{"eng":"Oats"},"sellPrice":3}]}]}]}}
            """#
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class CookingFootprintTests: XCTestCase {
    private let role = PlanetReading.Role(uid: "7", server: "fixture")

    func testAnOpenCookingFootprintNamesALearnedDishTheBagCoversAndSaysWhichGameDayItIs() async throws {
        let now = try XCTUnwrap(PlanetReading.instant("2026-12-27T04:50:00Z"))
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CookingFootprintCatalogue.self]
        let session = URLSession(configuration: config)
        let reader = CatalogueReader(session: session)
        let guide = RecipeGuide(session: session)
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let counted = "2026-12-27T04:00:00Z"
        let packet = Data(#"""
        {"format":"petit-player-v3","exported_at":"\#(counted)","goals":[],"observations":[],"markets":{},"crop_watches":[],
         "ingredient_counts":[{"uid":"7","server":"fixture","item_id":"material.101","quantity":5,"observed_at":"\#(counted)"}]}
        """#.utf8)
        let preview = try await journal.previewPortablePlayer(packet, in: scope)
        _ = try await journal.restore(preview.plan)
        _ = try await journal.recordRecipeBook([.init(uid: role.uid, server: role.server, recipeID: "recipe.101",
                                                     name: "Oat Broth", mark: .learned, observedAt: counted)], in: scope)
        let tasks = try JSONDecoder().decode(DailyGuide.self, from: Data(
            #"{"sections":[{"id":"footprints","rows":[{"set":1,"task":{"eng":"Cook dinner"},"goal":{"eng":"Cook a dish"}}]}]}"#.utf8))
        let list = DailyGuide.Checklist(guide: tasks, openIDs: tasks.search("Cook dinner").map(\.id),
                                        at: now.addingTimeInterval(-600))
        _ = try await journal.saveChecklist(list, replacing: nil, in: scope)
        let saved = try await journal.read(scope)
        let shop = HomeShopReading(observedAt: now, endsAt: nil, bids: [])
        let local = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, recipes: guide, homeShop: shop,
                                                       gradeReader: reader, samplePrices: true)
        let tools = try await local.catalogue()
        let clock = #"{"clock":{"game_server":"europe","local_timezone":"America/New_York"}}"#
        let plan = try await tools.perform("plan_before_reset", argumentsJSON: clock)
        XCTAssertTrue(plan.contains("Do this confirmed open Footprint · Cook a dish. Cook Oat Broth."), plan)
        XCTAssertTrue(plan.contains("Dish for the cooking Footprint · Cook Oat Broth. It is learned, and your counted bag covers it"), plan)
        XCTAssertTrue(plan.contains("It is Sat 26 Dec 23:50 (America/New_York). This game day began Sat 26 Dec 00:00"), plan)
        await local.close()
        let after = try await journal.read(scope)
        XCTAssertEqual(after, saved, "Naming and planning never save back.")
    }
}
