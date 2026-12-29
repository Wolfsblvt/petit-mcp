import Foundation
@testable import PlanetCore
import PlanetTools
import XCTest

final class CropBoardTests: XCTestCase {
    let observed = Date(timeIntervalSinceNow: -300)
    var end: Date { observed.addingTimeInterval(3600) }
    let alerts = PriceNoticeSettings(allowed: true, liveChecks: true, backgroundChecks: false)

    func packet(boardVisit: String = "joint", newerHome: Bool = false, deadline: Date? = nil,
                meadowPrice: Int = 21, boardEnd: Date? = nil, filter: String? = nil, boardTime: Date? = nil) throws -> Data {
        let home: [String: Any] = [
            "source": "Starmigo", "kind": "shop", "visit": "joint", "observed_at": observed.ISO8601Format(),
            "facts": ["crop_refresh_end_unix": Int((deadline ?? end).timeIntervalSince1970),
                      "crops": [["id": 41, "name": "Wheat", "unit_price": 17]]]
        ]
        func offer(_ id: String, _ price: Int?, _ code: String, stale: Bool? = false) -> [String: Any] {
            var row: [String: Any] = ["id": id, "name": "Wheat", "visit_code": code]
            row["unit_price"] = price
            row["stale_period"] = stale
            return row
        }
        let entries = [
                offer("41", 21, "Garden"), offer("41", 80, "Gone", stale: true),
                offer("41", 42, "Disputed"), offer("41", 29, "Disputed"), offer("41", 50, "Unclear", stale: nil),
                offer("042", 100, "OtherGrade"), offer("41", 85, " "), offer("41", meadowPrice, "Meadow"),
                offer("41", 38, "Missing"), offer("41", nil, "Missing")
        ]
        var facts: [String: Any] = ["entries": filter.map { id in entries.filter { $0["id"] as? String == id } } ?? entries]
        if let filter { facts["filter_item_id"] = filter }
        if let boardEnd { facts["board_refresh_end_unix"] = String(Int(boardEnd.timeIntervalSince1970)) }
        let board: [String: Any] = [
            "source": "Starmigo", "kind": "crop_list", "visit": boardVisit,
            "observed_at": (boardTime ?? observed).ISO8601Format(),
            "facts": facts
        ]
        var packet: [String: Any] = ["format": "petit-readings-v4", "markets": ["shop": home, "crop_list": board]]
        if newerHome {
            var newer = home
            newer["observed_at"] = observed.addingTimeInterval(30).ISO8601Format()
            packet["home_price_history"] = [newer]
        }
        return try JSONSerialization.data(withJSONObject: packet)
    }

    func testPersonalCoverageRechecksAtBoardEndWithoutDisclosingCodes() async throws {
        let early = Date(timeIntervalSince1970: floor(end.timeIntervalSince1970) - 1200)
        let shop = try HomeShopJournal.latestDisplay(in: packet(boardEnd: early))
        let personal = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), homeShop: shop)
        let reply = try await personal.reply("get_reading_coverage")
        XCTAssertEqual(reply.nextPriceChange, early)
        XCTAssertTrue(reply.text.contains("Buyer board (comparison period)"))
        XCTAssertTrue(reply.text.contains("Recorded until " + early.ISO8601Format()))
        XCTAssertTrue(reply.text.contains("Seed board · No saved display"))
        XCTAssertFalse(reply.text.contains("Garden"))
        XCTAssertTrue(reply.observations.isEmpty)
        await personal.close()

        let expired = try HomeShopJournal.latestDisplay(in: packet(boardEnd: observed.addingTimeInterval(60)))
        let later = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), homeShop: expired)
        let revised = try await later.reply("get_reading_coverage")
        XCTAssertTrue(revised.text.contains("Expired "), revised.text)
        XCTAssertEqual(revised.nextPriceChange, expired.endsAt)
        await later.close()
    }

    func testSavedPriceUsesOnlyExactGradesInTheHomeDisplay() throws {
        let display = try HomeShopJournal.latestDisplay(in: packet())
        XCTAssertEqual(display.savedPrice(crop: " wheat "), "Wheat. 17 Dough per unit.")
        XCTAssertEqual(display.savedPrice(crop: "41"), "Wheat. 17 Dough per unit.")
        XCTAssertEqual(display.savedPrice(crop: "042"), "No matching crop in the saved home bids.")

        func row(_ name: String) throws -> IndexName {
            try JSONDecoder().decode(IndexName.self, from: Data(#"{"id":"crop.41","name":"\#(name)"}"#.utf8))
        }
        let german = GameNames(language: .deu, rows: [(row: try row("Weizen"), english: try row("Wheat"))])
        let history = display.priceHistoryReport(crop: "weizen", limit: 1, before: nil, names: german)
        XCTAssertTrue(history.contains("[41]"), history)
        XCTAssertEqual(display.priceHistoryReport(crop: "Wheat", limit: 1, before: nil, names: german), history)
        XCTAssertTrue(display.priceHistoryReport(crop: "weizen", limit: 1, before: nil).hasPrefix("No saved home bid"))
    }

    func testEarlierBoardDeadlineEndsTripsWhileHomeTargetsAndSalesRemainAvailable() async throws {
        let boardEnd = Date(timeIntervalSince1970: floor(observed.timeIntervalSince1970) + 900)
        let display = try HomeShopJournal.latestDisplay(in: packet(boardEnd: boardEnd))
        let shop = try JSONDecoder().decode(HomeShopReading.self, from: JSONEncoder().encode(display))
        XCTAssertEqual(shop.comparisonEnd, boardEnd)
        XCTAssertTrue(shop.priceChanges(minutes: 10).contains(boardEnd.addingTimeInterval(-600)))
        let journal = PlayGoalJournal()
        _ = try await journal.setWatch(itemID: "41", minimum: 20, display: shop)
        let plan = try await journal.save(PlayGoal(title: "Water", minutes: 5), in: .personal)
        let agenda = plan.agenda(availableMinutes: 10)
        XCTAssertNotNil(shop.watchLead(at: boardEnd.addingTimeInterval(-600), minutes: 10,
                                       agenda: agenda, watches: plan.watches))
        let target = try XCTUnwrap(plan.watches.first)
        XCTAssertEqual(target.evaluate(shop, at: boardEnd.addingTimeInterval(-1)).advice.visitCode, "Garden")
        XCTAssertFalse(target.evaluate(shop, at: boardEnd).reached)
        XCTAssertTrue(try XCTUnwrap(shop.priceWatch(itemID: "41", minimum: 17)).evaluate(shop, at: boardEnd).reached)
        let bid = try XCTUnwrap(shop.bids.first)
        XCTAssertNil(shop.boardAdvice(for: bid, units: 2, at: boardEnd)?.visitCode)
        let stack = [HarvestStack(crop: "41", quantity: 2)]
        XCTAssertEqual(shop.harvestAdvice(stack, at: observed).harvest?.endsAt, boardEnd)
        XCTAssertNil(shop.harvestAdvice(stack, at: boardEnd).harvest)
        XCTAssertEqual(shop.harvestAdvice(stack, at: boardEnd, travel: .init(homeOnly: true)).harvest?.endsAt, shop.endsAt)
        let laterBoard = try HomeShopJournal.latestDisplay(in: packet(boardEnd: end.addingTimeInterval(60)))
        XCTAssertEqual(laterBoard.comparisonEnd, laterBoard.endsAt)
    }

    func testWatchSeparatesHomeFromAnUnavailableBuyerBoard() throws {
        let start = observed.addingTimeInterval(90)
        let finish = observed.addingTimeInterval(240)
        let shop = try HomeShopJournal.latestDisplay(in: packet(boardEnd: finish, boardTime: start))
        let watch = try XCTUnwrap(shop.priceWatch(itemID: "41", minimum: 20))
        let waiting = watch.evaluate(shop, at: observed)
        XCTAssertFalse(waiting.reached)
        XCTAssertTrue(waiting.advice.text.contains("Home below target · 17 Dough per unit"), waiting.advice.text)
        XCTAssertTrue(waiting.advice.text.contains("Check the board observation time"))
        XCTAssertNil(waiting.advice.visitCode)
        XCTAssertNil(waiting.advice.backupVisitCode)
        let open = watch.evaluate(shop, at: try XCTUnwrap(shop.board?.observedAt))
        XCTAssertTrue(open.reached)
        XCTAssertEqual(open.advice.visitCode, "Garden")
        XCTAssertEqual(open.advice.backupVisitCode, "Meadow")
        let expired = watch.evaluate(shop, at: try XCTUnwrap(shop.comparisonEnd))
        XCTAssertFalse(expired.reached)
        XCTAssertTrue(expired.advice.text.contains("Home below target · 17 Dough per unit"))
        XCTAssertTrue(expired.advice.text.contains("Board expired"))
        XCTAssertNil(expired.advice.visitCode)
        XCTAssertNil(expired.advice.backupVisitCode)
        let homeWatch = try XCTUnwrap(shop.priceWatch(itemID: "41", minimum: 17))
        XCTAssertTrue(homeWatch.evaluate(shop, at: observed).reached)
        XCTAssertTrue(homeWatch.evaluate(shop, at: finish).reached)
        let alone = try HomeShopJournal.latestDisplay(in: packet(boardVisit: "other"))
        XCTAssertTrue(watch.evaluate(alone, at: observed).advice.text.contains("Home below target"))
        let boardOnly = try XCTUnwrap(shop.priceWatch(itemID: "042", minimum: 50))
        XCTAssertTrue(boardOnly.evaluate(shop, at: observed).advice.text.contains("Check the board observation time"))
    }

    func testNoticesUseTheWinningReadingAndOnlyOneClaimPerPeriodAcrossRelaunch() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("plan.json")
        let journal = PlayGoalJournal(file: file)
        let boardTime = observed.addingTimeInterval(30)
        let boardEnd = observed.addingTimeInterval(120)
        let shop = try HomeShopJournal.latestDisplay(in: packet(boardEnd: boardEnd, boardTime: boardTime))
        let plan = try await journal.setWatch(itemID: "41", minimum: 20, display: shop)
        let watch = try XCTUnwrap(plan.watches.first)
        let off = try await journal.claimPriceNotice(itemID: "41", reading: shop, at: boardTime, settings: alerts)
        XCTAssertNil(off)
        _ = try await journal.setWatchNotifications(true, for: watch)
        let future = try await journal.claimPriceNotice(itemID: "41", reading: shop, at: observed, settings: alerts)
        let expired = try await journal.claimPriceNotice(itemID: "41", reading: shop, at: boardEnd, settings: alerts)
        XCTAssertNil(future)
        XCTAssertNil(expired)
        let match = try await journal.claimPriceNotice(itemID: "41", reading: shop, at: boardTime, settings: alerts)
        let notice = try XCTUnwrap(match)
        XCTAssertEqual(notice.itemID, "41")
        XCTAssertEqual(notice.price, 21)
        XCTAssertEqual(notice.observedAt, shop.board?.observedAt)
        XCTAssertEqual(notice.endsAt, shop.board?.endsAt)
        XCTAssertEqual(notice.periodEnd, shop.endsAt)
        let payload = try JSONEncoder().encode(notice)
        XCTAssertEqual(try JSONDecoder().decode(PriceNotice.self, from: payload), notice)
        XCTAssertFalse(String(decoding: payload, as: UTF8.self).contains("Garden"))

        let reopened = PlayGoalJournal(file: file)
        let changed = try await reopened.setWatch(itemID: "41", minimum: 17, display: shop)
        XCTAssertTrue(changed.notifies(try XCTUnwrap(changed.watches.first)))
        let repeatMatch = try await reopened.claimPriceNotice(itemID: "41", reading: shop, at: boardEnd, settings: alerts)
        XCTAssertNil(repeatMatch)
        let next = try HomeShopJournal.latestDisplay(in: packet(boardVisit: "other", deadline: end.addingTimeInterval(3600)))
        let homeMatch = try await reopened.claimPriceNotice(itemID: "41", reading: next, at: end, settings: alerts)
        let home = try XCTUnwrap(homeMatch)
        XCTAssertEqual(home.price, 17)
        XCTAssertEqual(home.observedAt, next.observedAt)
        XCTAssertEqual(home.endsAt, next.endsAt)
        try await reopened.releasePriceNotice(home)
        let retry = try await reopened.claimPriceNotice(itemID: "41", reading: next, at: end, settings: alerts)
        XCTAssertEqual(retry, home)
        let afterEnd = try await reopened.claimPriceNotice(itemID: "41", reading: next, at: try XCTUnwrap(next.endsAt), settings: alerts)
        XCTAssertNil(afterEnd)
    }

    func testWatchNotificationChoiceStaysLocalAndSproutReportsCurrentPermission() async throws {
        let shop = try HomeShopJournal.latestDisplay(in: packet())
        let journal = PlayGoalJournal()
        let plan = try await journal.setWatch(itemID: "41", minimum: 20, display: shop)
        let watch = try XCTUnwrap(plan.watches.first)
        _ = try await journal.setWatchNotifications(true, for: watch)
        let denied = PriceNoticeSettings(allowed: false, liveChecks: true, backgroundChecks: false)
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal, homeShop: shop,
            priceNoticeSettings: { denied })
        let paused = try await session.answer("check_price_watches")
        XCTAssertTrue(paused.contains("Paused"), paused)
        XCTAssertTrue(paused.contains("iOS decides"), paused)
        let blocked = try await journal.claimPriceNotice(itemID: "41", reading: shop, at: observed, settings: denied)
        XCTAssertNil(blocked)
        let match = try await journal.claimPriceNotice(itemID: "41", reading: shop, at: observed, settings: alerts)
        XCTAssertNotNil(match)
        let data = try await journal.exportPlan(in: .personal)
        let other = PlayGoalJournal()
        let preview = try await other.previewPlan(data, in: .personal)
        let restored = try await other.restore(preview)
        XCTAssertEqual(restored.watches, [watch])
        XCTAssertFalse(restored.notifies(watch))
        XCTAssertNil(restored.notifiedPeriod(for: watch))
        _ = try await session.catalogue().perform("change_price_watch", argumentsJSON: #"{"action":"remove","item_id":"41"}"#)
        let removed = try await journal.claimPriceNotice(itemID: "41", reading: shop, at: observed, settings: alerts)
        XCTAssertNil(removed)
        let added = try await journal.setWatch(itemID: "41", minimum: 20, display: shop)
        XCTAssertFalse(added.notifies(watch))
        _ = try await journal.setWatchNotifications(true, for: watch)
        let repeated = try await journal.claimPriceNotice(itemID: "41", reading: shop, at: observed, settings: alerts)
        XCTAssertNil(repeated)
        await session.close()
    }

    func testWatchUsesOnlyTheChosenGradeAndAConfirmedBuyerDuringThePricePeriod() async throws {
        let shop = try HomeShopJournal.latestDisplay(in: packet())
        let journal = PlayGoalJournal()
        let plan = try await journal.setWatch(itemID: "41", minimum: 21, display: shop)
        let target = try XCTUnwrap(plan.watches.first)
        XCTAssertEqual(target.evaluate(shop, at: observed).advice.visitCode, "Garden")
        XCTAssertEqual(target.evaluate(shop, at: observed).advice.backupVisitCode, "Meadow")
        XCTAssertNil(target.evaluate(shop, at: end).advice.backupVisitCode)
        XCTAssertFalse(target.evaluate(shop, at: end).reached)
        XCTAssertFalse(target.evaluate(shop, at: observed.addingTimeInterval(-1)).reached)
        let higher = try await journal.setWatch(itemID: "41", minimum: 22, display: shop)
        XCTAssertEqual(higher.watches.count, 1)
        XCTAssertFalse(try XCTUnwrap(higher.watches.first).evaluate(shop, at: observed).reached)
        let otherGrade = try await journal.setWatch(itemID: "042", minimum: 100, display: shop)
        XCTAssertEqual(otherGrade.watches.count, 2)
        XCTAssertTrue(shop.watchReport(otherGrade.watches, at: observed, matchesOnly: true).contains("OtherGrade"))
        let home = try HomeShopJournal.latestDisplay(in: packet(boardVisit: "other"))
        let lower = try await journal.setWatch(itemID: "41", minimum: 17, display: home)
        let advice = home.watchReport(lower.watches, at: observed, matchesOnly: true)
        XCTAssertTrue(advice.contains("17 Dough per unit · home"))
        XCTAssertFalse(advice.contains("OtherGrade"))
        let tied = try HomeShopJournal.latestDisplay(in: packet(meadowPrice: 17))
        let lowTarget = try XCTUnwrap(lower.watches.first { $0.itemID == "41" })
        XCTAssertNil(lowTarget.evaluate(tied, at: observed).advice.backupVisitCode)
    }

    func testWatchOffersOnlyBackupsThatMeetTheTargetAndImproveOnHome() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "sample-shop", withExtension: "json", subdirectory: "Fixtures"))
        let shop = try HomeShopJournal.latestDisplay(in: Data(contentsOf: url))
        let date = try XCTUnwrap(shop.board?.observedAt)
        let journal = PlayGoalJournal()
        func watch(_ minimum: Int) async throws -> MarketAdvice {
            let plan = try await journal.setWatch(itemID: "sample-wheat", minimum: minimum, display: shop)
            return try XCTUnwrap(plan.watches.first).evaluate(shop, at: date).advice
        }
        let high = try await watch(20)
        XCTAssertEqual(high.visitCode, "Sample Garden")
        XCTAssertNil(high.backupVisitCode)
        XCTAssertTrue(high.text.contains("Home · 17 Dough per unit · 3 below target"))
        let matched = try await watch(18)
        XCTAssertEqual(matched.backupVisitCode, "Sample Brook")
        let low = try await watch(17)
        XCTAssertTrue(low.text.contains("also meets target"))
        let missed = try await watch(22)
        XCTAssertNil(missed.visitCode)
        XCTAssertNil(missed.backupVisitCode)
    }

    func testBoardFilterKeepsHomeBidsAndExplainsTheMissingAwayComparison() throws {
        let shop = try HomeShopJournal.latestDisplay(in: packet(filter: "042"))
        let wheat = try XCTUnwrap(shop.bids.first)
        let watch = try XCTUnwrap(shop.priceWatch(itemID: "41", minimum: 20)).evaluate(shop, at: observed)
        XCTAssertFalse(watch.reached)
        XCTAssertTrue(watch.advice.text.contains("Home below target · 17 Dough per unit"))
        XCTAssertTrue(watch.advice.text.contains("away bids unchecked"))
        XCTAssertTrue(shop.boardAdvice(for: wheat, units: 2, at: observed)?.text.contains("away bids unchecked") == true)
        let sale = shop.harvestAdvice([HarvestStack(crop: "41", quantity: 2)], at: observed)
        XCTAssertEqual(sale.harvest?.lines.first?.proceeds, 34)
        XCTAssertTrue(sale.harvest?.warning?.contains("Wheat [41]") == true)
        let home = shop.harvestAdvice([HarvestStack(crop: "Wheat", quantity: 2)], at: observed,
                                      travel: .init(homeOnly: true))
        XCTAssertEqual(home.harvest?.lines.first?.proceeds, 34)
        XCTAssertNil(home.harvest?.warning)
    }

    func testWatchOrderingFollowsTheVisitWithoutSpendingGoalMinutes() async throws {
        let shop = try HomeShopJournal.latestDisplay(in: packet())
        let journal = PlayGoalJournal()
        _ = try await journal.setWatch(itemID: "41", minimum: 20, display: shop)
        _ = try await journal.save(PlayGoal(title: "Water the orchard", minutes: 5), in: .personal)
        let plan = try await journal.setMinutes(60, in: .personal)
        let deadline = try XCTUnwrap(shop.endsAt)
        let boundary = deadline.addingTimeInterval(-600)
        let agenda = plan.agenda(availableMinutes: 10)
        XCTAssertEqual(shop.watchPriorityStart(minutes: 10), boundary)
        XCTAssertNil(shop.watchLead(at: boundary.addingTimeInterval(-1), minutes: 10, agenda: agenda))
        XCTAssertNotNil(shop.watchLead(at: boundary, minutes: 10, agenda: agenda))
        XCTAssertNil(shop.watchLead(at: deadline, minutes: 10, agenda: agenda))
        XCTAssertTrue(shop.watchReport(plan.watches, at: deadline, matchesOnly: true).isEmpty)

        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal, homeShop: shop,
                                                        samplePrices: true)
        let long = try await session.answer("plan_play_session")
        XCTAssertTrue(long.hasPrefix("Sample prices\nCheck the bid first."))
        XCTAssertTrue(long.contains(deadline.ISO8601Format()))
        XCTAssertTrue(long.contains("55 min left"))
        let short = try await session.answer("plan_play_session", availableMinutes: 10)
        XCTAssertTrue(short.hasPrefix("1. Water the orchard"))
        XCTAssertTrue(short.contains("Target met"))
        XCTAssertTrue(short.contains("5 min left"))
        let tooShort = try await session.answer("plan_play_session", availableMinutes: 3)
        XCTAssertTrue(tooShort.hasPrefix("Sample prices\nCheck the bid first. A price target has been met."))
        _ = try await journal.setWatch(itemID: "41", minimum: 22, display: shop)
        let below = try await session.answer("plan_play_session")
        XCTAssertTrue(below.hasPrefix("1. Water the orchard"))
        XCTAssertFalse(below.contains("buyer Garden"))
        await session.close()
    }

    func testWatchNamesTheFirstGoalThatWouldFinishTooLate() async throws {
        let shop = try HomeShopJournal.latestDisplay(in: packet())
        let deadline = try XCTUnwrap(shop.endsAt)
        let journal = PlayGoalJournal()
        _ = try await journal.setWatch(itemID: "41", minimum: 20, display: shop)
        let water = PlayGoal(title: "Water the trees", priority: 5, minutes: 3)
        let fish = PlayGoal(title: "Go fishing", minutes: 10)
        _ = try await journal.save(water, in: .personal)
        let plan = try await journal.save(fish, in: .personal)
        let agenda = plan.agenda()
        XCTAssertEqual(shop.watchCheckpoints(for: agenda).map { $0.start },
                       [deadline.addingTimeInterval(-180), deadline.addingTimeInterval(-780)])
        let now = deadline.addingTimeInterval(-600)
        XCTAssertNil(shop.watchLead(at: deadline.addingTimeInterval(-781), minutes: nil, agenda: agenda))
        XCTAssertTrue(try XCTUnwrap(shop.watchLead(at: now, minutes: nil, agenda: agenda)).contains("before “Go fishing”"))
        let atBoundary = shop.watchLead(at: deadline.addingTimeInterval(-180), minutes: nil, agenda: agenda)
        XCTAssertTrue(try XCTUnwrap(atBoundary).contains("before “Water the trees”"))
        let swapped = plan.forVisit(estimates: [fish.id: 8]).agenda(availableMinutes: 15, firstGoalID: fish.id)
        XCTAssertTrue(try XCTUnwrap(shop.watchLead(at: now, minutes: 15, agenda: swapped)).contains("before “Water the trees”"))
        XCTAssertEqual(swapped.remainingMinutes, 4)
        XCTAssertNil(shop.watchLead(at: now, minutes: nil, agenda: plan.agenda(skipping: [fish.id])))

        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal, homeShop: shop,
                                                        samplePrices: true)
        let answer = try await session.reply("plan_play_session", visitEstimates: [fish.id.uuidString: 60])
        XCTAssertTrue(answer.text.contains("Check the bid before “Go fishing”"), answer.text)
        XCTAssertNil(answer.nextPriceChange)
        await session.close()
        let live = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal, homeShop: shop)
        let visit = try await live.reply("plan_play_session")
        XCTAssertEqual(visit.nextPriceChange, deadline.addingTimeInterval(-780))
        let timed = try await live.reply("plan_play_session", availableMinutes: 15)
        XCTAssertEqual(timed.nextPriceChange, deadline.addingTimeInterval(-900))
        let current = try await live.catalogue()
        let visitCheck = try XCTUnwrap(timed.priceCheck)
        let sameVisit = try await current.recheck(visitCheck)
        XCTAssertEqual(sameVisit, timed)
        let longer = try await live.reply("plan_play_session", visitEstimates: [fish.id.uuidString: 60])
        XCTAssertEqual(longer.nextPriceChange, deadline.addingTimeInterval(-180))
        let watches = try await live.reply("check_price_watches")
        XCTAssertEqual(watches.nextPriceChange, deadline)
        let bids = try await live.reply("get_home_crop_bids")
        XCTAssertEqual(bids.nextPriceChange, deadline)
        let goalsOnly = try await live.reply("list_play_goals")
        XCTAssertNil(goalsOnly.nextPriceChange)
        let removed = try await current.reply("change_price_watch", argumentsJSON: #"{"action":"remove","item_id":"41"}"#)
        XCTAssertNil(removed.priceCheck)
        let revised = try await current.recheck(visitCheck)
        XCTAssertNil(revised.priceCheck)
        XCTAssertFalse(revised.text.contains("buyer Garden"))
        XCTAssertTrue(timed.text.contains("buyer Garden"))
        await live.close()
        var noTime = water
        noTime.minutes = nil
        let unknown = try await journal.save(noTime, in: .personal)
        XCTAssertTrue(shop.watchCheckpoints(for: unknown.agenda()).isEmpty)
    }

    func testTryingAPriceChecksOnlyThatGradeAndLeavesTheSavedWatchAlone() async throws {
        let shop = try HomeShopJournal.latestDisplay(in: packet(meadowPrice: 18))
        let journal = PlayGoalJournal()
        try await journal.setWatch(itemID: "41", minimum: 22, display: shop)
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal, homeShop: shop)
        let tools = try await session.catalogue()
        let trial = try await tools.reply("check_price_watches", argumentsJSON: #"{"item_id":"41","minimum":18}"#)
        XCTAssertTrue(trial.text.contains("Preview only"))
        XCTAssertTrue(trial.text.contains("Target met · 21 Dough per unit · buyer Garden"))
        XCTAssertTrue(trial.text.contains("Backup buyer Meadow · 18 Dough per unit"))
        XCTAssertFalse(trial.text.contains("OtherGrade"))
        XCTAssertEqual(trial.nextPriceChange, shop.endsAt)
        let saved = try await session.answer("check_price_watches")
        XCTAssertTrue(saved.contains("target 22 Dough per unit"))
        XCTAssertTrue(saved.contains("Below target"))
        let check = try XCTUnwrap(trial.priceCheck)
        let again = try await tools.recheck(check)
        XCTAssertEqual(again, trial)
        for invalid in [#"{"minimum":18}"#, #"{"item_id":"41"}"#, #"{"item_id":"41","minimum":0}"#,
                        #"{"item_id":"Wheat","minimum":18}"#] {
            do {
                _ = try await tools.perform("check_price_watches", argumentsJSON: invalid)
                XCTFail("Expected a complete preview with one exact grade")
            } catch { }
        }
        await session.close()
    }

    func testRestoredTargetsCanBeReadAndRemovedWithoutReopeningTheShop() async throws {
        let shop = try HomeShopJournal.latestDisplay(in: packet())
        let source = PlayGoalJournal()
        try await source.setWatch(itemID: "41", minimum: 20, display: shop)
        try await source.setWatch(itemID: "042", minimum: 90, display: shop)
        let file = try await source.exportPlan(in: .personal)
        let restored = PlayGoalJournal()
        let importPlan = try await restored.previewPlan(file, in: .personal)
        _ = try await restored.restore(importPlan)
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: restored)
        let tools = try await session.catalogue()
        XCTAssertFalse(tools.contains("get_home_crop_bids"))
        let targets = try await session.reply("check_price_watches")
        XCTAssertTrue(targets.text.contains("Wheat [41] · target 20"))
        XCTAssertTrue(targets.text.contains("Wheat [042] · target 90"))
        XCTAssertFalse(targets.text.contains("Garden"))
        XCTAssertNil(targets.priceCheck)
        do {
            _ = try await tools.perform("change_price_watch", argumentsJSON: #"{"action":"set","item_id":"41","minimum":7}"#)
            XCTFail("A new bid target needs a confirmed grade.")
        } catch { }
        _ = try await tools.perform("change_price_watch", argumentsJSON: #"{"action":"remove","item_id":"042"}"#)
        let remaining = try await restored.read(.personal)
        XCTAssertEqual(remaining.watches.map(\.itemID), ["41"])
        XCTAssertEqual(remaining.watches.map(\.minimum), [20])
        await session.close()
    }

    func testDeviceWatchSurvivesTransferAndIsVisibleInPersonalPlanningOnly() async throws {
        let shop = try HomeShopJournal.latestDisplay(in: packet())
        let journal = PlayGoalJournal()
        let personal = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal, homeShop: shop)
        let catalogue = try await personal.catalogue()
        let change = #"{"action":"set","item_id":"41","minimum":20}"#
        _ = try await catalogue.perform("change_price_watch", argumentsJSON: change)
        _ = try await catalogue.perform("change_price_watch", argumentsJSON: change)
        let summary = try await personal.answer("plan_play_session")
        XCTAssertTrue(summary.contains("Target met · 21 Dough per unit · buyer Garden"))
        XCTAssertTrue(summary.contains("Backup buyer Meadow · 21 Dough per unit"))
        let checked = try await personal.answer("check_price_watches")
        XCTAssertTrue(checked.contains("Wheat [41]"))
        XCTAssertTrue(checked.contains("Backup buyer Meadow · 21 Dough per unit"))
        let data = try await journal.exportPlan(in: .personal)
        let other = PlayGoalJournal()
        let preview = try await other.previewPlan(data, in: .personal)
        let restored = try await other.restore(preview)
        XCTAssertEqual(restored.watches.map(\.minimum), [20])
        _ = try await catalogue.perform("change_price_watch", argumentsJSON: #"{"action":"remove","item_id":"41"}"#)
        let empty = try await personal.answer("check_price_watches")
        XCTAssertTrue(empty.contains("No price watches"))
        await personal.close()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "fixture", server: "fixture"))
        let planet = try await LocalPlanetSession.open(in: scope, readings: [], goals: other, homeShop: shop)
        let planetCatalogue = try await planet.catalogue()
        XCTAssertFalse(planetCatalogue.contains("change_price_watch"))
        XCTAssertFalse(planetCatalogue.contains("check_price_watches"))
        let planetPlan = try await planet.answer("plan_play_session")
        XCTAssertFalse(planetPlan.contains("buyer Garden"))
        XCTAssertFalse(planetPlan.contains("buyer Meadow"))
        await planet.close()
    }

    func testPlayerComparesOneHarvestThroughReopenedPersonalMCP() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("shop.json")
        _ = try await HomeShopJournal(file: file).importReading(packet())
        let reopened = try await HomeShopJournal(file: file).read()
        let shop = try XCTUnwrap(reopened)
        let personal = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), homeShop: shop)
        let result = try await personal.answer("get_home_crop_bids", cropUnits: 8)
        await personal.close()
        for expected in ["10 listings", "Garden", "168 Dough for 8", "32 more than home", "incomplete bids: 2"] {
            XCTAssertTrue(result.contains(expected), expected)
        }
        let sections = result.components(separatedBy: "Board only · ")
        XCTAssertEqual(sections.count, 2)
        XCTAssertFalse(sections[0].contains("OtherGrade"))
        let extra = try XCTUnwrap(sections.last)
        for expected in ["Wheat [042]", "OtherGrade", "800 Dough for 8", "home comparison unavailable"] {
            XCTAssertTrue(extra.contains(expected), expected)
        }
        XCTAssertFalse(extra.contains("more than home"))
        for excluded in ["Gone", "Disputed", "Missing", "Meadow", "Unclear"] {
            XCTAssertFalse(result.contains(excluded), excluded)
        }
        XCTAssertFalse(shop.report(at: end).contains("Garden"))
        XCTAssertFalse(shop.report(at: end).contains("OtherGrade"))
        XCTAssertTrue(shop.report(at: end).contains("Refresh the shop and board"))
    }

    func testUnpairedBoardDoesNotTravelWithAnotherHomeReading() throws {
        for data in [try packet(boardVisit: "other"), try packet(newerHome: true)] {
            let shop = try HomeShopJournal.latestDisplay(in: data)
            XCTAssertNil(shop.board)
            XCTAssertTrue(shop.harvestReport([.init(crop: "Wheat", quantity: 2)]).contains("same visit"))
            XCTAssertTrue(shop.report().contains("17 Dough per unit"))
        }
    }

    func testMixedHarvestChoosesOneBuyerAndMarksUnpricedStacks() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "sample-shop", withExtension: "json", subdirectory: "Fixtures"))
        let shop = try HomeShopJournal.latestDisplay(in: Data(contentsOf: url))
        let date = try XCTUnwrap(shop.board?.observedAt)
        let stacks = [HarvestStack(crop: "wheat", quantity: 2), HarvestStack(crop: "sample-potato", quantity: 8)]
        let advice = shop.harvestAdvice(stacks, at: date)
        XCTAssertEqual(advice.visitCode, "Sample Hill")
        let sale = try XCTUnwrap(advice.harvest)
        XCTAssertEqual(sale.lines.map(\.proceeds), [34, 96])
        XCTAssertEqual(sale.lines.map(\.bid), ["home at 17 each", "Sample Hill at 12 each"])
        XCTAssertEqual(sale.total, "Total: 130 Dough")
        XCTAssertEqual(sale.boardTime, date)
        let bid = try XCTUnwrap(shop.bids.first { $0.itemID == "sample-wheat" })
        XCTAssertEqual(shop.boardAdvice(for: bid, units: 2, at: date)?.visitCode, "Sample Garden")
        let deadline = try XCTUnwrap(shop.endsAt)
        XCTAssertNil(shop.boardAdvice(for: bid, units: 2, at: deadline)?.visitCode)
        XCTAssertNil(shop.harvestAdvice(stacks, at: deadline).visitCode)
        XCTAssertNil(shop.harvestAdvice(stacks, at: deadline).harvest)
        XCTAssertNil(shop.harvestAdvice([.init(crop: "unknown", quantity: 1)], at: date).visitCode)
        let result = advice.text
        for expected in ["Check buyer Sample Hill", "Total: 130 Dough", "home at 17 each · 34 Dough",
                         "Sample Hill at 12 each · 96 Dough", "1 unpriced stack"] {
            XCTAssertTrue(result.contains(expected), result)
        }
        XCTAssertFalse(result.contains("Sample Garden"))
        let adviceWithPear = shop.harvestAdvice(stacks + [.init(crop: "Plum", quantity: 3)], at: date)
        XCTAssertNil(adviceWithPear.harvest?.lines.last?.proceeds)
        XCTAssertEqual(adviceWithPear.harvest?.total, "Known subtotal: 130 Dough")
        let partial = adviceWithPear.text
        XCTAssertTrue(partial.contains("Known subtotal: 130 Dough"), partial)
        XCTAssertTrue(partial.contains("Plum [sample-plum] · no confirmed bid"))
        XCTAssertTrue(shop.harvestReport(stacks, at: try XCTUnwrap(shop.endsAt)).contains("Refresh"))
        XCTAssertTrue(shop.harvestReport([.init(crop: "Wheat", quantity: .max)], at: date).contains("too large"))
    }

    func testHarvestTargetPricesOnlyTheUnitsNeededOnOneRoute() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "sample-shop", withExtension: "json", subdirectory: "Fixtures"))
        let shop = try HomeShopJournal.latestDisplay(in: Data(contentsOf: url))
        let date = try XCTUnwrap(shop.board?.observedAt)
        let stacks = [HarvestStack(crop: "Potato", quantity: 8), HarvestStack(crop: "Wheat", quantity: 2)]
        let home = shop.harvestAdvice(stacks, at: date, targetDough: 17)
        XCTAssertNil(home.visitCode)
        XCTAssertNil(home.harvest?.homeAlternative)
        XCTAssertNil(home.harvest?.backupBuyer)
        XCTAssertEqual(home.harvest?.lines.map(\.proceeds), [17])
        XCTAssertTrue(home.text.contains("1 unit · exact amount"))
        let garden = shop.harvestAdvice(stacks, at: date, targetDough: 40)
        XCTAssertEqual(garden.visitCode, "Sample Garden")
        XCTAssertEqual(garden.harvest?.total, "Total: 42 Dough")
        let other = try XCTUnwrap(garden.harvest?.backupBuyer)
        XCTAssertEqual(other.buyer, "Sample Hill")
        XCTAssertEqual(other.summary, "Try Sample Hill instead · 3 units")
        XCTAssertTrue(other.details.contains("2 × Wheat [sample-wheat] · home at 17 each · 34 Dough"), other.details)
        XCTAssertTrue(other.details.contains("1 × Potato [sample-potato] · Sample Hill at 12 each · 12 Dough"), other.details)
        XCTAssertTrue(other.details.contains("From this sale · 46 Dough"), other.details)
        let journal = PlayGoalJournal()
        let planet = PlayGoalScope(journalID: UUID(), role: .init(uid: "1", server: "a"))
        _ = try await journal.recordCrop(itemID: "sample-wheat", name: "Wheat", quantity: 6, in: planet, now: date)
        let bag = try await journal.recordCrop(itemID: "sample-potato", name: "Potato", quantity: 8, in: planet, now: date)
        let packed = bag.bagSaleAdvice(using: shop, keep: ["sample-wheat": 4], at: date, targetDough: 40)
        XCTAssertEqual(packed.visitCode, "Sample Garden")
        XCTAssertEqual(packed.backupVisitCode, "Sample Hill")
        XCTAssertTrue(packed.text.contains(other.details), packed.text)
        let justWheat = bag.bagSaleAdvice(using: shop, keep: ["sample-wheat": 4, "sample-potato": 8],
                                          at: date, targetDough: 40)
        XCTAssertEqual(justWheat.backupVisitCode, "Sample Brook")
        XCTAssertTrue(justWheat.text.contains("4 Dough short on confirmed bids"), justWheat.text)
        XCTAssertFalse(justWheat.text.contains("Sample Hill"), justWheat.text)
        let moreWheat = shop.harvestAdvice([.init(crop: "Wheat", quantity: 6)], at: date, targetDough: 40)
        XCTAssertNil(moreWheat.harvest?.backupBuyer) // Brook ties home on the number of wheat needed.
        let atHome = try XCTUnwrap(moreWheat.harvest?.homeAlternative)
        XCTAssertEqual(atHome.summary, "Stay home · 3 units instead of 2")
        XCTAssertTrue(atHome.details.contains("3 × Wheat [sample-wheat] · home at 17 each · 51 Dough"), atHome.details)
        let potatoes = shop.harvestAdvice([.init(crop: "Potato", quantity: 8)], at: date, targetDough: 40)
        XCTAssertTrue(potatoes.text.contains("No confirmed positive home bids"), potatoes.text)
        let hill = shop.harvestAdvice(stacks, at: date, targetDough: 50)
        XCTAssertEqual(hill.visitCode, "Sample Hill")
        XCTAssertEqual(hill.harvest?.backupBuyer?.buyer, "Sample Garden")
        XCTAssertTrue(hill.text.contains("Try Sample Garden instead · 8 Dough short on confirmed bids"), hill.text)
        XCTAssertNil(shop.harvestAdvice(stacks, at: try XCTUnwrap(shop.endsAt), targetDough: 50).harvest)
        XCTAssertEqual(hill.harvest?.lines.map(\.proceeds), [34, 24])
        XCTAssertTrue(hill.text.contains("4 units · 8 Dough over"))
        let fallback = try XCTUnwrap(hill.harvest?.homeAlternative)
        XCTAssertEqual(fallback.summary, "Stay home · 16 Dough short on confirmed bids")
        XCTAssertTrue(fallback.details.contains("Home proceeds · 34 Dough"), fallback.details)
        XCTAssertTrue(fallback.details.contains("Check missing home bids for Potato [sample-potato]"), fallback.details)
        XCTAssertTrue(shop.harvestReport(stacks, at: date, targetDough: 150).contains("still short by 20"))
        let huge = shop.harvestAdvice([.init(crop: "Wheat", quantity: .max)], at: date, targetDough: 1)
        XCTAssertEqual(huge.harvest?.total, "Total: 17 Dough")
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(),
                                                        homeShop: shop, samplePrices: true)
        let answer = try await session.answer("get_home_crop_bids", harvest: stacks, targetDough: 50)
        XCTAssertTrue(answer.contains(hill.text), answer)
        await session.close()
    }

    func testSkippedBuyerStaysOutOfRecheckButReturnsForAFreshHarvest() async throws {
        let shop = try HomeShopJournal.latestDisplay(in: packet())
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), homeShop: shop)
        let stacks = [HarvestStack(crop: "41", quantity: 6)]
        let away = try await session.reply("get_home_crop_bids", harvest: stacks, targetDough: 40,
                                           travel: .init(skipped: ["Garden"]))
        XCTAssertTrue(away.text.contains("Check buyer Meadow"), away.text)
        XCTAssertFalse(away.text.contains("Try Garden instead"))
        let tools = try await session.catalogue()
        let check = try XCTUnwrap(away.priceCheck)
        let checked = try await tools.recheck(check)
        XCTAssertEqual(checked, away)
        let fresh = try await session.answer("get_home_crop_bids", harvest: stacks, targetDough: 40)
        XCTAssertTrue(fresh.contains("Check buyer Garden"), fresh)
        await session.close()
    }

    func testPlanetBagRespectsTravelChoicesAndKeepsTheOriginalCounts() async throws {
        let shop = try HomeShopJournal.latestDisplay(in: packet())
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "7", server: "fixture"))
        _ = try await journal.recordCrop(itemID: "41", name: "Wheat", quantity: 10, in: scope, now: observed)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, homeShop: shop)
        let tools = try await session.catalogue()
        let home = try await tools.perform("plan_bag_sale",
            argumentsJSON: #"{"home_only":true,"target_dough":40,"keep":{"41":4}}"#)
        XCTAssertTrue(home.contains("10 counted · keep 4 · 6 available"), home)
        XCTAssertTrue(home.contains("Total: 51 Dough"), home)
        XCTAssertTrue(home.contains("Target 40 Dough · 3 units"), home)
        XCTAssertFalse(home.contains("Garden"))
        let both = try await tools.perform("plan_bag_sale",
            argumentsJSON: #"{"skip_buyer_codes":["Garden","Meadow"],"target_dough":40,"keep":{"41":4}}"#)
        XCTAssertTrue(both.contains("Total: 51 Dough"), both)
        let invalid = try? await tools.perform("plan_bag_sale", argumentsJSON: #"{"skip_buyer_codes":[1]}"#)
        XCTAssertNil(invalid)
        let unchanged = try await journal.read(scope)
        XCTAssertEqual(unchanged.cropBag.first?.quantity, 10)
        await session.close()
    }

    func testHomeBidsNeedNoBuyerBoardButStillExpire() throws {
        let shop = try HomeShopJournal.latestDisplay(in: packet(boardVisit: "other"))
        XCTAssertNil(shop.board)
        let stacks = [HarvestStack(crop: "Wheat", quantity: 6)]
        let travel = SaleTravel(homeOnly: true)
        XCTAssertNil(shop.harvestAdvice(stacks, at: observed).harvest)
        let home = shop.harvestAdvice(stacks, at: observed, targetDough: 40, travel: travel)
        XCTAssertEqual(home.harvest?.total, "Total: 51 Dough")
        XCTAssertNil(home.harvest?.boardTime)
        XCTAssertNil(home.visitCode)
        XCTAssertNil(shop.harvestAdvice(stacks, at: end, travel: travel).harvest)
        let paired = try HomeShopJournal.latestDisplay(in: packet())
        let pairedHome = paired.harvestAdvice(stacks, at: observed, targetDough: 40, travel: travel)
        XCTAssertEqual(pairedHome.harvest?.total, home.harvest?.total)
        XCTAssertNil(pairedHome.harvest?.boardTime)
        XCTAssertNil(pairedHome.visitCode)
    }

    func testRecheckPreservesHarvestAndTargetButDropsExpiredBuyer() async throws {
        let journal = PlayGoalJournal()
        let shop = try HomeShopJournal.latestDisplay(in: packet())
        let live = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal, homeShop: shop)
        let original = try await live.reply("get_home_crop_bids", harvest: [.init(crop: "41", quantity: 8)], targetDough: 40)
        XCTAssertTrue(original.text.contains("42 Dough"), original.text)
        XCTAssertTrue(original.text.contains("Stay home · 3 units instead of 2"), original.text)
        XCTAssertTrue(original.text.contains("Garden"))
        let check = try XCTUnwrap(original.priceCheck)
        let tools = try await live.catalogue()
        let repeatSale = try await tools.recheck(check)
        XCTAssertEqual(repeatSale, original)
        await live.close()

        let past = try HomeShopJournal.latestDisplay(in: packet(deadline: observed.addingTimeInterval(60)))
        let reopened = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal, homeShop: past)
        let updatedTools = try await reopened.catalogue()
        let revised = try await updatedTools.recheck(check)
        XCTAssertTrue(revised.text.contains("Refresh the shop and board"), revised.text)
        XCTAssertFalse(revised.text.contains("Garden"))
        XCTAssertFalse(revised.text.contains("Stay home"))
        XCTAssertNil(revised.priceCheck)
        await reopened.close()
    }

    func testHarvestAssistantResolvesGradesAndOmitsDisputedPrices() async throws {
        let shop = try HomeShopJournal.latestDisplay(in: packet())
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), homeShop: shop)
        let ambiguous = try await session.answer("get_home_crop_bids", harvest: [.init(crop: "wheat", quantity: 1)])
        XCTAssertTrue(ambiguous.contains("042, 41"), ambiguous)
        let result = try await session.answer("get_home_crop_bids", harvest: [.init(crop: "41", quantity: 8)])
        XCTAssertTrue(result.contains("Total: 168 Dough"), result)
        XCTAssertTrue(result.contains("Check buyer Garden"))
        XCTAssertTrue(result.contains("gain: 32 Dough"))
        XCTAssertTrue(result.contains("incomplete bids were excluded"))
        let repeated = try await session.answer("get_home_crop_bids", harvest: [.init(crop: "41", quantity: 1), .init(crop: "41", quantity: 2)])
        XCTAssertTrue(repeated.contains("Combine the quantities"))
        await session.close()
    }

    func testAnOpenPlanetChatUsesTheNextSavedShopForTheSameHarvestAndTarget() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let shop = HomeShopJournal(file: directory.appendingPathComponent("shop.json"))
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "fixture", server: "one"))
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, shopJournal: shop)
        let tools = try await session.catalogue()
        XCTAssertTrue(tools.contains("get_home_crop_bids"))
        XCTAssertTrue(tools.contains("find_shop_stock"))
        XCTAssertFalse(tools.contains("change_price_watch"))

        _ = try await shop.importReading(packet())
        let harvest = [HarvestStack(crop: "41", quantity: 8)]
        let original = try await session.reply("get_home_crop_bids", harvest: harvest, targetDough: 40)
        XCTAssertTrue(original.text.contains("42 Dough"), original.text)
        XCTAssertTrue(original.text.contains("The display has no planet ID."), original.text)
        let check = try XCTUnwrap(original.priceCheck)

        // The next display has a better competing buyer. Repeat the old question without reconnecting.
        _ = try await shop.importReading(packet(meadowPrice: 40))
        let revised = try await tools.recheck(check)
        XCTAssertTrue(revised.text.contains("Meadow"), revised.text)
        XCTAssertTrue(revised.text.contains("Target 40 Dough · 1 unit"), revised.text)
        XCTAssertTrue(original.text.contains("Target 40 Dough · 2 units"), original.text)

        // A later display with no matching crop board cannot reuse the previous buyer in this chat.
        _ = try await shop.importReading(packet(boardVisit: "earlier board"))
        let incomplete = try await tools.recheck(check)
        XCTAssertTrue(incomplete.text.contains("choose to stay home"), incomplete.text)
        XCTAssertFalse(incomplete.text.contains("Meadow"), incomplete.text)
        XCTAssertFalse(incomplete.text.contains("Target 40 Dough"), incomplete.text)

        let homeOnly = try await session.reply("get_home_crop_bids", harvest: harvest, targetDough: 40,
                                               travel: .init(homeOnly: true))
        XCTAssertTrue(homeOnly.text.contains("Target 40 Dough · 3 units"), homeOnly.text)
        XCTAssertFalse(homeOnly.text.contains("Meadow"), homeOnly.text)

        let coverage = try await tools.reply("get_reading_coverage", argumentsJSON: "{}")
        XCTAssertTrue(coverage.text.contains("No saved account readings"), coverage.text)
        XCTAssertTrue(coverage.text.contains("Starmigo · No planet ID"), coverage.text)
        XCTAssertTrue(coverage.text.contains("Home crop bids · " + observed.ISO8601Format()), coverage.text)
        XCTAssertTrue(coverage.observations.isEmpty)
        await session.close()
    }
}
