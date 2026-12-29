import Foundation
@testable import PlanetCore
import PlanetTools
import XCTest

final class HomeShopTests: XCTestCase {
    func testReturningBriefUsesIndependentDatesAndTheSelectedPlanet() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "sample-shop", withExtension: "json", subdirectory: "Fixtures"))
        let shop = try HomeShopJournal.latestDisplay(in: Data(contentsOf: url))
        let role = PlanetReading.Role(uid: "7", server: "fixture")
        let otherRole = PlanetReading.Role(uid: "8", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let otherScope = PlayGoalScope(journalID: UUID(), role: otherRole)
        let journal = PlayGoalJournal()
        let earlier = try XCTUnwrap(PlanetReading.instant("2026-02-28T08:00:00Z"))
        let later = try XCTUnwrap(PlanetReading.instant("2026-03-01T08:00:00Z"))
        let readings = [
            PlanetReading(role: role, source: "Card", observedAt: earlier, counters: ["profile.level": 2],
                          roster: .init(names: ["Fern"], unnamedCount: 0)),
            PlanetReading(role: role, source: "Card", observedAt: later, counters: ["profile.level": 5],
                          roster: .init(names: ["Fern", "Luma"], unnamedCount: 0)),
            PlanetReading(role: otherRole, source: "Other Card", observedAt: later, counters: ["profile.level": 99],
                          roster: .init(names: ["Another neighbor"], unnamedCount: 0))
        ]
        try await journal.recordCollection("Blue iris", category: .plants, state: .discovered, replacing: nil, in: scope)
        try await journal.recordCollection("Other iris", category: .plants, state: .discovered, replacing: nil, in: otherScope)
        let session = try await LocalPlanetSession.open(in: scope, readings: readings, goals: journal, homeShop: shop)
        let brief = try await session.reply("get_returning_player_brief", since: "2026-02-28T12:00:00Z")
        for expected in ["2026-02-28T08:00:00Z", "Newly listed: Luma", "Blue iris", "Wheat [sample-wheat] · 13 → 17",
                         "No longer listed · Blue Cup [51]", "No planet ID"] {
            XCTAssertTrue(brief.text.contains(expected), brief.text)
        }
        for unexpected in ["Other Card", "Other iris", "Another neighbor", "Sample Brook"] {
            XCTAssertFalse(brief.text.contains(unexpected), brief.text)
        }
        XCTAssertEqual(brief.observations.count, 1)
        XCTAssertEqual(brief.observations.first?.earlier, readings[0])
        XCTAssertEqual(brief.observations.first?.latest, readings[1])
        let noBaseline = try await session.reply("get_returning_player_brief", since: "2026-02-27T12:00:00Z")
        XCTAssertTrue(noBaseline.observations.isEmpty)
        await session.close()
    }

    private func shop(_ day: Int, crops: [[String: Any]]?) -> [String: Any] {
        var facts: [String: Any] = ["crop_refresh_end_unix": "1797076800"]
        if let crops { facts["crops"] = crops }
        return ["kind": "shop", "source": "Starmigo", "observed_at": "2026-12-0\(day)T12:00:00Z", "facts": facts]
    }

    private func packet(_ current: [String: Any], history: [[String: Any]] = []) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "format": "petit-readings-v4", "observations": [], "markets": ["shop": current], "home_price_history": history
        ])
    }

    func testAutomaticDisplayRespectsLaterReviewAndRevocation() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let key = "test-starmigo-grant-" + UUID().uuidString
        let grant = UUID().uuidString
        defer {
            try? FileManager.default.removeItem(at: folder)
            UserDefaults.standard.removeObject(forKey: key)
        }
        let journal = HomeShopJournal(file: folder.appendingPathComponent("shop.json"), automaticRefreshGrantKey: key)
        let url = try XCTUnwrap(Bundle.module.url(forResource: "sample-shop", withExtension: "json", subdirectory: "Fixtures"))
        let original = try HomeShopJournal.latestDisplay(in: Data(contentsOf: url))
        XCTAssertNotNil(original.board)
        var refreshed = try HomeShopJournal.latestDisplay(in: packet(shop(6, crops: [])))
        refreshed.unavailableBoards = [.crops]
        let reviewed = try HomeShopJournal.latestDisplay(in: packet(shop(7, crops: [])))
        let late = try HomeShopJournal.latestDisplay(in: packet(shop(8, crops: [])))

        let initial = try await journal.save(original)
        UserDefaults.standard.set(grant, forKey: key)
        let automatic = try await journal.saveAutomatic(refreshed, replacing: initial, grant: grant)
        XCTAssertEqual(automatic?.observedAt, refreshed.observedAt)
        let afterPartial = try await journal.read()
        XCTAssertEqual(afterPartial?.unavailableBoards, [.crops])
        XCTAssertNil(afterPartial?.board)

        let current = try await journal.save(reviewed)
        let superseded = try await journal.saveAutomatic(late, replacing: initial, grant: grant)
        XCTAssertNil(superseded)
        let afterReview = try await journal.read()
        XCTAssertEqual(afterReview, current)

        let backgroundRevoked = try await journal.saveAutomatic(late, replacing: current, grant: grant, allowed: { false })
        XCTAssertNil(backgroundRevoked)
        let afterBackgroundRevocation = try await journal.read()
        XCTAssertEqual(afterBackgroundRevocation, current)
        XCTAssertEqual(UserDefaults.standard.string(forKey: key), grant)

        UserDefaults.standard.removeObject(forKey: key)
        let revoked = try await journal.saveAutomatic(late, replacing: current, grant: grant)
        XCTAssertNil(revoked)
        UserDefaults.standard.set(grant, forKey: key)
        _ = try await journal.clearHistory(of: current, keepSelected: false)
        XCTAssertNil(UserDefaults.standard.string(forKey: key))
        UserDefaults.standard.set(grant, forKey: key)
        let removed = try await journal.saveAutomatic(late, replacing: current, grant: grant)
        XCTAssertNil(removed)
        let empty = try await journal.read()
        XCTAssertNil(empty)
    }

    func testShopQuestionsSayWhenNoDisplayIsSaved() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(),
            shopJournal: HomeShopJournal(file: folder.appendingPathComponent("shop.json")))
        for question in ["get_home_crop_bids", "get_shop_stock_changes", "find_seed_listings", "find_shop_stock"] {
            let answer = try await session.answer(question)
            XCTAssertTrue(answer.contains("no saved home shop reading"), question + ": " + answer)
        }
        let history = try await session.catalogue().perform("get_crop_price_history", argumentsJSON: #"{"crop":"Wheat"}"#)
        XCTAssertTrue(history.contains("no saved home shop reading"), history)
        await session.close()
    }

    func testChatMarketRefreshUsesTheSameSavedDisplayForTheNextOperation() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let journal = HomeShopJournal(file: folder.appendingPathComponent("shop.json"))
        let original = try HomeShopJournal.latestDisplay(in: packet(shop(5, crops: [])))
        let newer = try HomeShopJournal.latestDisplay(in: packet(shop(6, crops: [])))
        try await journal.save(original)
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(),
            shopJournal: journal, marketRefresh: {
                do { try await journal.save(newer); return "Fresh fixture display saved" }
                catch { return "Fixture refresh failed" }
            })
        let tools = try await session.catalogue()
        XCTAssertTrue(tools.contains("refresh_market"))
        let before = try await session.reply("get_home_crop_bids")
        XCTAssertTrue(before.text.contains(original.observedAt.ISO8601Format()), before.text)
        let receipt = try await tools.perform("refresh_market", argumentsJSON: "{}")
        XCTAssertEqual(receipt, "Fresh fixture display saved")
        let after = try await session.reply("get_home_crop_bids")
        XCTAssertTrue(after.text.contains(newer.observedAt.ISO8601Format()), after.text)
        await session.close()

        let offline = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), shopJournal: journal)
        let offlineTools = try await offline.catalogue()
        XCTAssertFalse(offlineTools.contains("refresh_market"))
        await offline.close()
        let publicGuides = try await LocalPlanetSession.openGuides()
        let publicTools = try await publicGuides.catalogue()
        XCTAssertFalse(publicTools.contains("refresh_market"))
        await publicGuides.close()
    }

    func testReadingsExportShowsTheRequestedFilterWithoutDiscardingTheBoard() throws {
        var current = shop(2, crops: [])
        current["visit"] = "market visit"
        func board(_ kind: String, filter: Any) -> [String: Any] {
            ["kind": kind, "source": "Starmigo", "visit": "market visit", "observed_at": "2026-12-02T12:01:00Z",
             "facts": ["entries": [[String: Any]](), "filter_item_id": filter]]
        }
        func display(crops: Any, seeds: Any) throws -> HomeShopReading {
            let data = try JSONSerialization.data(withJSONObject: [
                "format": "petit-readings-v4", "markets": [
                    "shop": current, "crop_list": board("crop_list", filter: crops),
                    "seed_list": board("seed_list", filter: seeds)
                ]
            ])
            return try HomeShopJournal.latestDisplay(in: data)
        }
        let filtered = try display(crops: "41", seeds: 82)
        XCTAssertTrue(try XCTUnwrap(filtered.board).coverage.contains("Requested item filter 41"))
        XCTAssertTrue(try XCTUnwrap(filtered.seedBoard).report(query: "", at: .now).contains("Requested item filter 82"))

        let other = try display(crops: "0", seeds: ["unexpected"])
        XCTAssertNil(try XCTUnwrap(other.board).filterItemID)
        XCTAssertNil(try XCTUnwrap(other.seedBoard).filterItemID)
    }

    func testShopStockSearchFindsTheDatedGoodsShelfOmittedByTheLatestShop() async throws {
        let current = shop(2, crops: [])
        let shelfAt = "2026-12-01T10:00:00Z"
        let historical: [String: Any] = ["section": "goods", "observed_at": shelfAt,
                                         "items": [["id": "51", "name": "Blue Cup"], ["id": "52", "name": "Lantern"]]]
        let packet = try JSONSerialization.data(withJSONObject: [
            "format": "petit-readings-v4", "observations": [], "markets": ["shop": current],
            "home_stock_history": [historical]
        ])
        let display = try HomeShopJournal.latestDisplay(in: packet)
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), homeShop: display)
        let reply = try await session.findShopStock(query: " Cup ")
        XCTAssertTrue(reply.text.contains("Blue Cup [51]"), reply.text)
        XCTAssertTrue(reply.text.contains(shelfAt), reply.text)
        XCTAssertTrue(reply.text.contains("before the latest shop display"), reply.text)
        XCTAssertFalse(reply.text.contains("Lantern"), reply.text)
        await session.close()
    }

    func testReturningBriefRechecksAtTheFirstDisplayedMarketDeadline() async throws {
        let now = Date.now
        let shelfEnd = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970) + 600)
        let bidEnd = shelfEnd.addingTimeInterval(600)
        var current = shop(2, crops: [])
        current["observed_at"] = now.addingTimeInterval(-60).ISO8601Format()
        current["facts"] = ["crops": [], "goods": [], "crop_refresh_end_unix": Int(bidEnd.timeIntervalSince1970),
                            "goods_refresh_end_unix": Int(shelfEnd.timeIntervalSince1970)] as [String: Any]
        var earlier = shop(1, crops: [])
        earlier["observed_at"] = now.addingTimeInterval(-120).ISO8601Format()
        let display = try HomeShopJournal.latestDisplay(in: packet(current, history: [earlier]))
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), homeShop: display)
        let reply = try await session.reply("get_returning_player_brief")
        XCTAssertEqual(reply.nextPriceChange, shelfEnd)
        XCTAssertTrue(reply.text.contains("Within recorded shelf period"), reply.text)
        XCTAssertEqual(display.bidChangeReport(since: nil, at: shelfEnd).next, bidEnd)
        let expired = display.bidChangeReport(since: nil, at: bidEnd)
        XCTAssertTrue(expired.text.contains("Latest bid period ended "), expired.text)
        XCTAssertNil(expired.next)
        await session.close()
    }

    func testSeedImportNeedsTheSelectedShopVisitAndDoesNotBorrowADeadline() throws {
        func read(visit: String, entries: [[String: Any]]) throws -> HomeShopReading {
            var home = shop(1, crops: [])
            home["visit"] = "joint"
            let seeds: [String: Any] = [
                "kind": "seed_list", "source": "Starmigo", "visit": visit,
                "observed_at": "2026-12-01T12:01:00Z", "facts": ["entries": entries]
            ]
            let data = try JSONSerialization.data(withJSONObject: [
                "format": "petit-readings-v4", "markets": ["shop": home, "seed_list": seeds]
            ])
            return try HomeShopJournal.latestDisplay(in: data)
        }
        let rows: [[String: Any]] = [["id": 13, "name": "Plum Seeds", "visit_code": "Vale", "stale_period": false]]
        XCTAssertNil(try read(visit: "other", entries: rows).seedBoard)
        XCTAssertEqual(try read(visit: "joint", entries: []).seedBoard?.rowsSeen, 0)
        let display = try read(visit: "joint", entries: rows)
        XCTAssertEqual(display.seedBoard?.offers.first?.itemID, "13")
        let report = display.seedReport(query: "13", at: display.observedAt.addingTimeInterval(90))
        XCTAssertTrue(report.contains("Plum Seeds [13]"), report)
        XCTAssertFalse(report.contains("Vale"), report)
    }

    func testReadingsFileReopensOfflineAndPersonalChatReportsPrices() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let saved = directory.appendingPathComponent("saved.json")
        let input = directory.appendingPathComponent("export.json")
        let display = shop(2, crops: [["id": 41, "name": "Wheat", "unit_price": 17],
                                     ["id": "42", "name": "Plum", "unit_price": NSNull()]])
        try packet(shop(3, crops: nil), history: [display, shop(1, crops: [])]).write(to: input)
        let original = try await HomeShopJournal(file: saved).importFile(input)
        let reopened = try await HomeShopJournal(file: saved).read()
        XCTAssertEqual(reopened, original)
        XCTAssertEqual(original.bids.map(\.itemID), ["41", "42"])
        XCTAssertEqual(original.period(at: original.observedAt), "Within recorded price period")
        let cutoff = try XCTUnwrap(original.endsAt)
        XCTAssertEqual(original.period(at: cutoff), "Price period ended")
        XCTAssertEqual(original.period(at: .distantPast), "Price period unknown")
        let personal = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), homeShop: reopened)
        let answer = try await personal.answer("get_home_crop_bids")
        for expected in ["2026-12-02", "Wheat [41]: 17 Dough per unit", "Plum [42]: Price unknown", "no planet identifier"] {
            XCTAssertTrue(answer.contains(expected), expected)
        }
        let harvest = try await personal.answer("get_home_crop_bids", cropUnits: 8)
        XCTAssertTrue(harvest.contains("136 Dough for 8"))
        XCTAssertTrue(harvest.contains("Plum [42]: Price unknown"))
        await personal.close()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "fixture", server: "fixture"))
        let planet = try await LocalPlanetSession.open(in: scope, readings: [], goals: PlayGoalJournal(), homeShop: reopened)
        let questions = try await planet.questions()
        XCTAssertTrue(questions.contains { $0.id == "get_home_crop_bids" })
        XCTAssertTrue(questions.contains { $0.id == "plan_bag_sale" })
        let typed = Set(try await planet.catalogue().typedReadQuestions.map(\.id))
        XCTAssertTrue(typed.isSuperset(of: ["get_home_crop_bids", "plan_bag_sale"]), typed.sorted().joined(separator: ", "))
        XCTAssertTrue(questions.contains { $0.id == "get_shop_stock_changes" })
        let market = try await planet.answer("get_home_crop_bids")
        XCTAssertTrue(market.contains("The display has no planet ID."), market)
        XCTAssertTrue(market.hasSuffix(answer), market)
        await planet.close()
    }

    func testImportAndResaveHistoryWithoutCarryingBuyerCodesIntoPastBids() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let saved = directory.appendingPathComponent("saved.json")
        let journal = HomeShopJournal(file: saved)
        let url = try XCTUnwrap(Bundle.module.url(forResource: "sample-shop", withExtension: "json", subdirectory: "Fixtures"))
        let sample = try await journal.importFile(url)
        XCTAssertNotNil(sample.board)
        XCTAssertEqual(sample.priceHistory(itemID: "sample-wheat").last?.change, 4)
        let current = shop(2, crops: [["id": "sample-wheat", "name": "Wheat", "unit_price": 15]])
        let selected = try await journal.importReading(packet(current))
        let repeated = try await journal.importReading(packet(current))
        XCTAssertEqual(repeated, selected)
        let reopened = try await HomeShopJournal(file: saved).read()
        XCTAssertEqual(reopened, selected)
        XCTAssertEqual(selected.priceHistory(itemID: "sample-wheat").map(\.change), [nil, 4, -2])
        XCTAssertFalse(try String(contentsOf: saved, encoding: .utf8).contains("Sample Garden"))
        do {
            _ = try await journal.clearHistory(of: sample, keepSelected: false)
            XCTFail("Should not replace a newer save")
        } catch HomeShopJournal.ImportError.conflictingReadings { }
        let kept = try await journal.clearHistory(of: selected, keepSelected: true)
        let cleared = try XCTUnwrap(kept)
        XCTAssertFalse(cleared.hasOtherPrices)
        XCTAssertEqual(cleared.bids, selected.bids)
        let after = try await journal.read()
        XCTAssertEqual(after, cleared)
        _ = try await journal.clearHistory(of: cleared, keepSelected: false)
        let forgotten = try await journal.read()
        XCTAssertNil(forgotten)
    }

    func testDuplicateStockHistoryKeepsIndependentShelfTimersAcrossReimport() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = HomeShopJournal(file: directory.appendingPathComponent("shop.json"))
        var current = shop(1, crops: [])
        let items = [["id": "41", "name": "Wheat Seeds"]]
        current["facts"] = ["crops": [], "crop_refresh_end_unix": 1797076800,
                            "seeds": items, "goods": [], "seed_refresh_end_unix": "1797073200",
                            "goods_refresh_end_unix": 1797080400] as [String: Any]
        let history: [String: Any] = ["section": "seeds", "items": items, "observed_at": try XCTUnwrap(current["observed_at"])]
        let data = try JSONSerialization.data(withJSONObject: [
            "format": "petit-readings-v4", "markets": ["shop": current], "home_stock_history": [history]
        ])
        let imported = try await journal.importReading(data)
        let repeated = try await journal.importReading(data)
        XCTAssertEqual(imported, repeated)
        let change = Date(timeIntervalSince1970: 1797073200)
        let shelves = repeated.shopShelves
        XCTAssertEqual(shelves.first?.endsAt, change)
        XCTAssertEqual(shelves.first?.period(at: change), "Shelf period ended")
        XCTAssertEqual(shelves.last?.period(at: change), "Within recorded shelf period")
        XCTAssertEqual(shelves.last?.endsAt?.timeIntervalSince1970, 1797080400)
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), homeShop: repeated)
        let answer = try await session.answer("get_shop_stock_changes")
        XCTAssertTrue(answer.contains(change.ISO8601Format()), answer)
        await session.close()
    }

    func testShelfDatesAndPersonalChatAcrossImportAndClear() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("shop.json")
        let journal = HomeShopJournal(file: file)
        let url = try XCTUnwrap(Bundle.module.url(forResource: "sample-shop", withExtension: "json", subdirectory: "Fixtures"))
        let first = try await journal.importFile(url)
        let repeated = try await journal.importFile(url)
        XCTAssertEqual(first, repeated)
        let shelves = repeated.shopShelves
        XCTAssertEqual(shelves.map(\.changes), [["Newly listed · Rice Seeds [42]"], ["No longer listed · Blue Cup [51]"]])
        XCTAssertNotEqual(shelves.first?.previousDate, shelves.last?.previousDate)
        XCTAssertTrue(repeated.hasOtherShelves)
        let personal = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(),
                                                          homeShop: repeated, samplePrices: true)
        let questions = try await personal.questions()
        XCTAssertTrue(questions.contains { $0.id == "get_shop_stock_changes" })
        XCTAssertTrue(questions.contains { $0.id == "find_shop_stock" })
        let emptyGoods = try await personal.findShopStock(query: "Blue Cup")
        XCTAssertTrue(emptyGoods.text.contains("No items listed."), emptyGoods.text)
        XCTAssertFalse(emptyGoods.text.contains("Blue Cup"), emptyGoods.text)
        let answer = try await personal.answer("get_shop_stock_changes")
        let since = try await personal.reply("get_shop_stock_changes", since: "2026-02-27T12:00:00Z")
        XCTAssertTrue(since.text.contains("No saved display of this shelf at or before 2026-02-27T12:00:00Z."), since.text)
        XCTAssertTrue(since.text.contains("No longer listed · Blue Cup [51]"), since.text)
        XCTAssertFalse(since.text.contains("Newly listed · Rice Seeds"), since.text)
        let after = try await personal.reply("get_shop_stock_changes", since: "2026-03-02T00:00:00Z")
        XCTAssertFalse(after.text.contains("Compared with"), after.text)
        XCTAssertTrue(after.text.contains("No saved display of this shelf after 2026-03-02T00:00:00Z."), after.text)
        let dates = try await personal.reply("get_reading_coverage")
        XCTAssertTrue(dates.text.contains("Sample displays"))
        XCTAssertTrue(dates.text.contains("Seeds shelf"))
        XCTAssertTrue(dates.text.contains("Goods shelf"))
        XCTAssertNil(dates.nextPriceChange)
        await personal.close()
        XCTAssertTrue(answer.contains("Sample shelves."))
        XCTAssertTrue(answer.contains("No items listed."))
        XCTAssertTrue(answer.contains("2026-02-27"))
        XCTAssertFalse(answer.contains("Sample Garden"))
        let kept = try await journal.clearHistory(of: repeated, keepSelected: true)
        let reopened = try await HomeShopJournal(file: file).read()
        XCTAssertEqual(kept, reopened)
        XCTAssertEqual(kept?.hasOtherShelves, false)
        XCTAssertEqual(kept?.shopShelves.first?.listed, ["Wheat Seeds [41]", "Rice Seeds [42]"])
        XCTAssertNil(kept?.shopShelves.first?.previousDate)
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("Blue Cup"))
    }

    func testPartialShelvesQualifyOnlyTheUncertainDirectionAndRejectConflictingImports() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = HomeShopJournal(file: directory.appendingPathComponent("shop.json"))
        func seeds(_ day: Int, _ rows: [[String: Any]]) throws -> Data {
            var display = shop(day, crops: [])
            display["facts"] = ["crops": [], "seeds": rows]
            return try packet(display)
        }
        let partial = try seeds(1, [["id": " ", "name": "Unknown"], ["id": 41]])
        _ = try await journal.importReading(partial)
        let displayed = try await journal.importReading(seeds(2, [["id": "42"], ["id": "42"]]))
        let changes = try XCTUnwrap(displayed.shopShelves.first?.changes)
        XCTAssertEqual(Array(changes.prefix(2)), ["Possibly new · Item 42", "No longer listed · Item 41"])
        XCTAssertNil(displayed.shopShelves.last?.observedAt)
        let missing = try await journal.importReading(packet(shop(3, crops: [])))
        XCTAssertEqual(missing.shopShelves.first?.observedAt, displayed.observedAt)
        let last = try await journal.importReading(seeds(4, [["id": "43"], [:]]))
        let lines = try XCTUnwrap(last.shopShelves.first?.changes)
        XCTAssertTrue(lines.contains("Newly listed · Item 43"))
        XCTAssertEqual(lines.filter { $0 == "Possibly gone · Item 42" }.count, 1)
        do {
            _ = try await journal.importReading(seeds(4, []))
            XCTFail("Conflicting shelves at the same time must not overwrite the journal")
        } catch HomeShopJournal.ImportError.conflictingReadings { }
        let saved = try await journal.read()
        XCTAssertEqual(saved, last)
    }

    func testPriceHistoryPagesWithinTheSameMillisecond() throws {
        var first = shop(1, crops: [["id": 41, "unit_price": 10]])
        var last = shop(1, crops: [["id": 41, "unit_price": 16]])
        first["observed_at"] = "2026-12-01T12:00:00.123125Z"
        last["observed_at"] = "2026-12-01T12:00:00.123875Z"
        let reading = try HomeShopJournal.latestDisplay(in: packet(last, history: [first]))
        let page = reading.priceHistoryReport(crop: "41", limit: 1, before: nil)
        let timestamps = page.split(separator: "\n").compactMap { line in
            line.split(separator: " ").first.flatMap { PlanetReading.instant(String($0)) }
        }
        XCTAssertEqual(timestamps.count, 1, page)
        let date = try XCTUnwrap(timestamps.first)
        XCTAssertEqual(date, reading.observedAt)
        let previous = reading.priceHistoryReport(crop: "41", limit: 1, before: date)
        XCTAssertTrue(previous.contains("10 Dough per unit"), previous)
    }

    func testRepeatingOneBidDoesNotOutweighOtherPeriodsInPersonalChat() async throws {
        func display(_ day: Int, _ bid: Int, ending end: Int) throws -> [String: Any] {
            let rows = [["id": 41, "unit_price": bid]]
            var result = shop(day, crops: rows)
            let date = try XCTUnwrap(PlanetReading.instant("2026-12-0\(end)T12:00:00Z"))
            result["facts"] = ["crop_refresh_end_unix": Int(date.timeIntervalSince1970), "crops": rows] as [String: Any]
            return result
        }
        let history = try [display(1, 25, ending: 3), display(2, 25, ending: 3), display(3, 0, ending: 4),
                           display(4, 9, ending: 6), display(5, 10, ending: 6), display(6, 8, ending: 6)]
        let latest = try display(7, 12, ending: 9)
        let reading = try HomeShopJournal.latestDisplay(in: packet(latest, history: history))
        let journal = PlayGoalJournal()
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal, homeShop: reading)
        let tools = try await session.catalogue()
        let full = try await tools.perform("get_crop_price_history", argumentsJSON: #"{"crop":"41"}"#)
        let page = try await tools.perform("get_crop_price_history", argumentsJSON: #"{"crop":"41","limit":4}"#)
        let trial = try await tools.perform("get_crop_price_history", argumentsJSON: #"{"crop":"41","minimum_unit_bid":25}"#)
        let recent = try await tools.perform("get_crop_price_history", argumentsJSON: #"{"crop":"41","minimum_unit_bid":25,"limit":4}"#)
        let expired = try await tools.perform("get_crop_price_history",
            argumentsJSON: #"{"crop":"41","minimum_unit_bid":8,"limit":1,"before":"2026-12-07T12:00:00Z"}"#)
        let saved = try await journal.read(.personal)
        await session.close()
        XCTAssertTrue(saved.watches.isEmpty)
        XCTAssertFalse(full.contains("at or above target"))
        XCTAssertTrue(trial.contains("Home bids at 25 Dough or more · 1 of 3 confirmed periods."), trial)
        XCTAssertTrue(trial.contains("Last seen at or above target · 25 Dough per unit · 2026-12-02T12:00:00Z"), trial)
        XCTAssertTrue(recent.contains("0 of 1 confirmed period."), recent)
        XCTAssertFalse(recent.contains("Last seen at or above target"))
        XCTAssertTrue(expired.contains("No confirmed home price periods"), expired)
        XCTAssertTrue(full.contains("Earlier periods with a better bid · 1 of 2"), full)
        XCTAssertTrue(full.contains("4 lower · 0 equal · 2 higher"), full)
        XCTAssertTrue(page.contains("No clear comparison across price periods"), page)
        let changed = try HomeShopJournal.latestDisplay(in: packet(display(8, 15, ending: 9), history: history + [latest]))
        let summary = CropPricePoint.summary(changed.priceHistory(itemID: "41"))
        XCTAssertFalse(summary.contains("Earlier periods with a better bid"), summary)
    }

    func testPriceHistorySeparatesGradesAndNeverCalculatesAcrossAGap() async throws {
        let first = shop(1, crops: [["id": 41, "name": "Wheat", "unit_price": 10]])
        let unknown = shop(2, crops: [["id": 41, "name": "Wheat", "unit_price": NSNull()]])
        let conflict = shop(3, crops: [["id": 41, "unit_price": 11], ["id": 41, "unit_price": 12]])
        let missing = shop(4, crops: [["id": 42, "name": "Wheat", "unit_price": 80]])
        let last = shop(5, crops: [["id": 41, "name": "Wheat", "unit_price": 14]])
        let reading = try HomeShopJournal.latestDisplay(in: packet(last, history: [missing, first, unknown, conflict, last]))
        let timeline = reading.priceHistory(itemID: "41")
        XCTAssertEqual(timeline.map(\.price), ["10 Dough per unit", "Price unknown", "Conflicting or incomplete bids",
                                              "Not listed", "14 Dough per unit"])
        XCTAssertTrue(timeline.allSatisfy { $0.change == nil })
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), homeShop: reading)
        let tools = try await session.catalogue()
        let operation = "get_crop_price_history"
        let choose = try await tools.perform(operation, argumentsJSON: #"{"crop":"wheat"}"#)
        XCTAssertTrue(choose.contains("41, 42"), choose)
        let full = try await tools.perform(operation, argumentsJSON: #"{"crop":"41"}"#)
        XCTAssertTrue(full.contains("Displays with a confirmed price · 2 of 5"), full)
        XCTAssertTrue(full.contains("Observed low 10 · high 14"), full)
        XCTAssertTrue(full.contains("1 lower · 0 equal · 0 higher"), full)
        let earlier = try await tools.perform(operation, argumentsJSON: #"{"crop":"41","before":"2026-12-03T12:00:00Z","limit":1}"#)
        XCTAssertFalse(earlier.contains("Observed low") || earlier.contains("Earlier bids"), earlier)
        XCTAssertTrue(earlier.contains("2026-12-02") && earlier.contains("Price unknown"), earlier)
        XCTAssertFalse(earlier.contains("Conflicting") || earlier.contains("10 Dough"))
        await session.close()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "fixture", server: "fixture"))
        let planet = try await LocalPlanetSession.open(in: scope, readings: [], goals: PlayGoalJournal(), homeShop: reading)
        let planetTools = try await planet.catalogue()
        let inPlanetChat = try await planetTools.perform(operation, argumentsJSON: #"{"crop":"41"}"#)
        XCTAssertTrue(inPlanetChat.contains("The display has no planet ID."), inPlanetChat)
        XCTAssertTrue(inPlanetChat.hasSuffix(full), inPlanetChat)
        await planet.close()
    }

    func testReminderUsesOnlyFutureTimesFromAnObservedPeriod() throws {
        let display = try HomeShopJournal.latestDisplay(in: packet(shop(2, crops: [])))
        let end = try XCTUnwrap(display.endsAt)
        let reminder = end.addingTimeInterval(-900)
        XCTAssertEqual(display.reminderDate(minutesBeforeEnd: 15, at: display.observedAt), reminder)
        XCTAssertNil(display.reminderDate(minutesBeforeEnd: 15, at: reminder))
        XCTAssertNil(display.reminderDate(minutesBeforeEnd: 1, at: end))
        XCTAssertNil(display.reminderDate(minutesBeforeEnd: 5, at: display.observedAt.addingTimeInterval(-1)))
        XCTAssertNil(display.reminderDate(minutesBeforeEnd: 0, at: display.observedAt))
        var noDeadline = shop(2, crops: [])
        noDeadline["facts"] = ["crops": []]
        let unknown = try HomeShopJournal.latestDisplay(in: packet(noDeadline))
        XCTAssertNil(unknown.reminderDate(minutesBeforeEnd: 1, at: display.observedAt))
    }

    func testAnEmptyDisplayReplacesOldBidsAndFailedImportPreservesIt() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let journal = HomeShopJournal(file: directory.appendingPathComponent("saved.json"))
        let conflicting = shop(1, crops: [["id": 9, "unit_price": 22], ["id": 9, "unit_price": 5]])
        let withConflict = try await journal.importReading(packet(conflicting))
        XCTAssertTrue(withConflict.report().contains("Conflicting or incomplete bids"))
        let empty = try await journal.importReading(packet(shop(2, crops: []), history: [conflicting]))
        XCTAssertTrue(empty.bids.isEmpty)
        XCTAssertTrue(empty.report().contains("No crops were listed"))
        do {
            _ = try await journal.importReading(packet(shop(1, crops: []), history: [conflicting]))
            XCTFail("Expected contradictory displays at one instant to be refused")
        } catch HomeShopJournal.ImportError.conflictingReadings { }
        let after = try await journal.read()
        XCTAssertEqual(after, empty)
    }
}
