import Foundation
@testable import PlanetCore
import PlanetTools
import XCTest

final class LocalPlanetSessionTests: XCTestCase {
    func testPackagePluralUsesAppLanguageAndKeepsCanonicalToolText() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "PackagePlurals", withExtension: "bundle",
                                                 subdirectory: "Fixtures"))
        let bundle = try XCTUnwrap(Bundle(url: url))
        let key = "%1$lld pages since %2$@"
        let countText = { (count: Int) in
            PlayerPassage.render(identifier: "fr", locale: Locale(identifier: "en_US")) { passage in
                AdviceLanguage.passage(passage).countedMessage(key, count, ["mercredi"], one: nil, in: bundle)
            }
        }
        XCTAssertEqual(countText(0), "Depuis mercredi : 0 page")
        XCTAssertEqual(countText(1), "Depuis mercredi : 1 page")
        XCTAssertEqual(countText(2), "Depuis mercredi : 2 pages")
        XCTAssertEqual(AdviceLanguage.tool.countedMessage(key, 1, ["Wednesday"],
                                                          one: "%1$lld page since %2$@", in: bundle),
                       "1 page since Wednesday")
        XCTAssertNil(PlayerPassage.render(identifier: "fr", locale: Locale(identifier: "fr")) {
            AdviceLanguage.passage($0).countedMessage("%1$lld unknown entries", 2, [], one: nil, in: bundle)
        })
    }

    func testPlayerWordingLeavesOutToolNamesAndItemReferences() throws {
        let source = "%@ [%@] · %@ counted"
        XCTAssertEqual(AdviceLanguage.tool.core(source, "Pear", "crop.1", 3), "Pear [crop.1] · 3 counted")
        for (language, counted) in [("en", "Pear · 3 counted"), ("de", "Pear · 3 gezählt")] {
            XCTAssertEqual(PlayerPassage.render(identifier: language, locale: Locale(identifier: language)) {
                AdviceLanguage.passage($0).core(source, "Pear", "crop.1", 3)
            }, counted)
        }
        let voyage = "%@ only on Starsea islets. Use plan_starsea_voyage to choose one."
        let english = try XCTUnwrap(PlayerPassage.render(identifier: "en", locale: Locale(identifier: "en")) {
            AdviceLanguage.passage($0).core(voyage, "Star Cod")
        })
        XCTAssertEqual(english, "Star Cod only on Starsea islets. Ask Sprout about a voyage there.")
        XCTAssertEqual(AssistantReference.hide(in: "%2$@ [%3$@] · %1$lld listings", ["Loomix", "mart"], first: 2).first, "Loomix")
        let shelf = PlayerPassage.render(identifier: "en", locale: Locale(identifier: "en")) {
            AdviceLanguage.passage($0).coreCount("%2$@ [%3$@] · %1$lld listings · %4$@", 2, "Loomix", "mart", "Dough")
        }
        XCTAssertEqual(shelf, "Loomix · 2 listings · Dough")
    }

    func testMissingTranslationFallsBackForTheWholePassage() throws {
        let german = Locale(identifier: "de")
        let available = try XCTUnwrap(PlayerPassage.render(identifier: "de", locale: german) { $0.core("Furniture") })
        XCTAssertNotEqual(available, "Furniture")

        let incomplete = PlayerPassage.render(identifier: "de", locale: german) {
            $0.core("Furniture") + "\n" + $0.core("Synthetic sentence absent from the resources.")
        }
        XCTAssertNil(incomplete)
    }

    func testBidComparisonKeepsCanonicalEvidenceAndRendersPlayerText() async throws {
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(),
                                                        displayAdviceCards: true)
        let tools = try await session.catalogue()
        let reply = try await tools.reply("compare_crop_bids", argumentsJSON:
            #"{"crop":"Sample Potato","quantity":2,"currency":"Dough","home_unit_bid":10,"visiting_unit_bid":14}"#)
        XCTAssertTrue(reply.text.contains("Selling to the visiting buyer pays 8 Dough more."), reply.text)
        XCTAssertNotEqual(reply.text, reply.displayText)
        for value in ["Sample Potato", "20", "28", "8"] {
            XCTAssertTrue(reply.displayText.contains(value), reply.displayText)
        }
        await session.close()
    }

    func testChatsAppearOnTheSelectedPlanetAndReopenInTheNextSession() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "111", server: "fixture"))
        let journal = PlayGoalJournal()
        let id = UUID().uuidString
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal)
        let tools = try await session.catalogue()
        XCTAssertTrue(tools.contains("plan_neighbor_chats"))
        let time = Date.now.addingTimeInterval(-15).ISO8601Format()
        _ = try await tools.perform("record_neighbor_chat", argumentsJSON:
            #"{"report":{"id":"\#(id)","name":"Cove Friend","source":"player_report","chatted_at":"\#(time)"}}"#)
        await session.close()

        let returning = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal)
        let returningTools = try await returning.catalogue()
        let remembered = try await returningTools.perform("list_neighbor_chats", argumentsJSON: #"{"id":"\#(id)"}"#)
        XCTAssertTrue(remembered.contains("Cove Friend"))
        XCTAssertTrue(remembered.contains(time))
        await returning.close()

        let personal = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal)
        let personalTools = try await personal.catalogue()
        XCTAssertFalse(personalTools.contains("record_neighbor_chat"))
        XCTAssertFalse(personalTools.contains("list_neighbor_chats"))
        await personal.close()
    }

    func testSproutKeepsTheNeighborFilterInItsInitialGiftHistorySchema() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "7", server: "fixture"))
        let journal = PlayGoalJournal()
        let date = Date(timeIntervalSince1970: 3600)
        try await journal.recordGift(.init(name: "Aster", gift: "Pear", timing: .instant(date)), in: scope)
        try await journal.recordGift(.init(name: "Brook", gift: "Wheat", timing: .instant(date)), in: scope)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal)
        let catalogue = try await session.catalogue()
        let selected = ["list_neighbor_gifts", "list_cooking_reports"]

        XCTAssertTrue(catalogue.questions.contains { $0.id == "list_neighbor_gifts" })
        let typed = Set(catalogue.typedReadQuestions.filter { selected.contains($0.id) }.map(\.id))
        XCTAssertEqual(typed, ["list_cooking_reports"])
        let schemas = try catalogue.schemas(for: selected, excluding: typed)
        XCTAssertTrue(schemas.contains("list_neighbor_gifts:"), schemas)
        XCTAssertTrue(schemas.contains("\"name\":"), schemas)
        XCTAssertTrue(schemas.contains("\"offset\":"), schemas)
        let result = try await catalogue.perform("list_neighbor_gifts", argumentsJSON: #"{"name":"Aster"}"#)
        XCTAssertTrue(result.contains("Aster") && result.contains("Pear"), result)
        XCTAssertFalse(result.contains("Brook"), result)
        await session.close()
    }

    func testRefreshCardUpdatesLaterOperationsAndExactReadingEvidence() async throws {
        let role = PlanetReading.Role(uid: "card-fixture", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let older = PlanetReading(role: role, source: "Card", observedAt: Date(timeIntervalSince1970: 1000.25),
                                  counters: ["profile.level": 2])
        let newer = PlanetReading(role: role, source: "Card", observedAt: Date(timeIntervalSince1970: 1000.75),
                                  counters: ["profile.level": 3])
        let session = try await LocalPlanetSession.open(in: scope, readings: [older], goals: PlayGoalJournal(),
            cardRefresh: { .init(receipt: "Fresh Card fixture", readings: [older, newer]) })
        let catalogue = try await session.catalogue()
        XCTAssertTrue(catalogue.contains("refresh_planet_card"))
        let initial = try await session.reply("latest_planet_reading")
        XCTAssertEqual(initial.observations.first?.latest, older)
        let refreshed = try await catalogue.reply("refresh_planet_card", argumentsJSON: "{}")
        XCTAssertEqual(refreshed.text, "Fresh Card fixture")
        XCTAssertEqual(refreshed.observations.first?.latest, newer)
        let latest = try await session.reply("latest_planet_reading")
        XCTAssertEqual(latest.observations.first?.latest, newer)
        let comparison = try await session.reply("compare_planet_readings")
        XCTAssertEqual(comparison.observations.first?.earlier, older)
        XCTAssertEqual(comparison.observations.first?.latest, newer)
        await session.close()

        let wrongRole = PlanetReading(role: .init(uid: "another", server: "fixture"), source: "Card",
                                      observedAt: newer.observedAt, counters: ["profile.level": 9])
        let wrong = try await LocalPlanetSession.open(in: scope, readings: [older], goals: PlayGoalJournal(),
            cardRefresh: { .init(receipt: "Wrong fixture", readings: [wrongRole]) })
        let wrongTools = try await wrong.catalogue()
        let refused = try await wrongTools.reply("refresh_planet_card", argumentsJSON: "{}")
        XCTAssertTrue(refused.text.contains("no matching planet"), refused.text)
        XCTAssertTrue(refused.observations.isEmpty)
        let preserved = try await wrong.reply("latest_planet_reading")
        XCTAssertEqual(preserved.observations.first?.latest, older)
        await wrong.close()
    }

    func testDiscoverSavedRecipeAfterListingGoalsAndPriceOnlyTheSurplus() async throws {
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "7", server: "fixture"))
        let url = try XCTUnwrap(Bundle.module.url(forResource: "sample-recipe", withExtension: "json", subdirectory: "Fixtures"))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let recipe = try XCTUnwrap(decoder.decode([SavedRecipe].self, from: Data(contentsOf: url)).first)
        let goal = try await journal.change(.save, title: "Bake for tomorrow", recipe: recipe, in: scope)
        try await journal.countIngredient(goalID: goal.id, itemID: "crop.1", quantity: 10, in: scope)
        let time = Date(timeIntervalSince1970: 3600)
        let board = CropBoard(observedAt: time, rowsSeen: 1, offers: [.init(itemID: "sample-wheat", code: "Hill", unitPrice: 21, name: "Wheat")])
        let shop = HomeShopReading(observedAt: time, endsAt: time.addingTimeInterval(3600),
                                   bids: [.init(itemID: "sample-wheat", name: "Wheat", unitPrice: 17)], board: board)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, homeShop: shop, samplePrices: true)
        let catalogue = try await session.catalogue()
        let before = try await journal.read(scope)
        XCTAssertTrue(catalogue.index.contains("lookup_cooking_recipe"))
        XCTAssertTrue(catalogue.contains("change_crop_bag"))
        XCTAssertEqual(try catalogue.schemas(for: ["not_an_operation"]), "")
        let first = try catalogue.schemas(for: ["list_play_goals", "list_play_goals"])
        XCTAssertEqual(first, try catalogue.schemas(for: ["list_play_goals"]))
        XCTAssertFalse(first.contains("price_surplus"))
        XCTAssertTrue(first.contains("market_id"), first)
        let byGrade = try await catalogue.reply("list_play_goals", argumentsJSON: #"{"market_id":"sample-wheat"}"#)
        XCTAssertEqual(byGrade.goal?.id, goal.id)
        XCTAssertTrue(byGrade.text.contains("10 counted"), byGrade.text)
        XCTAssertTrue(byGrade.text.contains("4 × Wheat"), byGrade.text)
        XCTAssertTrue(byGrade.text.contains("4 for Sample Garden Loaf · 6 unallocated in this comparison."), byGrade.text)
        for invalid in [#"{"market_id":""}"#, #"{"market_id":1}"#, #"{"market_id":"sample-wheat","query":"Bake"}"#] {
            let result = try? await catalogue.reply("list_play_goals", argumentsJSON: invalid)
            XCTAssertNil(result, invalid)
        }
        let listing = try await catalogue.perform("list_play_goals", argumentsJSON: "{}")
        let goalID = try XCTUnwrap(listing.split(separator: " ").first { UUID(uuidString: String($0)) != nil })
        let saved = try await session.reply("list_play_goals", goalID: goal.id.uuidString)
        XCTAssertEqual(saved.goal?.scope, scope)
        XCTAssertEqual(saved.goal?.packingTarget, .recipe(slug: recipe.slug))
        XCTAssertEqual(saved.goal?.packingTarget, goal.packingTarget)
        XCTAssertNil(LocalPlanetSession.Reply(operation: saved.operation, text: saved.text).goal)
        let expanded = try catalogue.schemas(for: ["lookup_cooking_recipe"])
        XCTAssertTrue(expanded.contains("saved_goal_id") && expanded.contains("price_surplus"))
        let mixed = try catalogue.schemas(for: ["list_play_goals", "lookup_cooking_recipe"], excluding: ["lookup_cooking_recipe"])
        XCTAssertEqual(mixed, first)
        XCTAssertEqual(try catalogue.schemas(for: ["lookup_cooking_recipe"]), expanded)
        let sale = try await catalogue.perform("lookup_cooking_recipe",
            argumentsJSON: #"{"saved_goal_id":"\#(goalID)","price_surplus":true}"#)
        for expected in ["Sample prices", "Sample Garden Loaf", "10 counted · keep 4 · 6 available", "126 Dough"] {
            XCTAssertTrue(sale.contains(expected), sale)
        }
        let after = try await journal.read(scope)
        XCTAssertEqual(before, after)
        await session.close()

        let real = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, homeShop: shop)
        let dated = try await real.lookupRecipe(savedGoalID: goal.id.uuidString, priceSurplus: true)
        XCTAssertTrue(dated.contains("Refresh the shop and board"), dated)
        XCTAssertFalse(dated.contains("126 Dough"))
        await real.close()

        let personal = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal)
        try await journal.save(goal, in: .personal)
        let copy = try await personal.reply("list_play_goals", goalID: goal.id.uuidString)
        XCTAssertEqual(copy.goal?.id, goal.id)
        XCTAssertNil(copy.goal?.packingTarget)
        let gradeWithoutPlanet = try? await personal.reply("list_play_goals", marketID: "sample-wheat")
        XCTAssertNil(gradeWithoutPlanet)
        let personalTools = try await personal.catalogue()
        XCTAssertFalse(personalTools.contains("change_crop_bag"))
        XCTAssertFalse(personalTools.contains("record_neighbor_gift_count"))
        XCTAssertFalse(personalTools.contains("find_dishes_from_my_bag"))
        XCTAssertFalse(personalTools.contains("plan_dish_discoveries"))
        do {
            _ = try await personalTools.perform("change_crop_bag", argumentsJSON: "{}")
            XCTFail("An unavailable planet operation ran in the personal play plan")
        } catch { }
        await personal.close()
    }

    func testCoverageOpensEachContributingReadingOnceWithoutMixingPlanets() async throws {
        let fixture = try XCTUnwrap(Bundle.module.url(forResource: "progress", withExtension: "json", subdirectory: "Fixtures"))
        let cards = try JSONDecoder().decode([PlanetReading].self, from: Data(contentsOf: fixture))
        let role = try XCTUnwrap(cards.first?.role)
        let other = PlanetReading(role: .init(uid: role.uid, server: "other"), source: "Different server",
                                  observedAt: .distantFuture, counters: ["profile.level": 22])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let shop = HomeShopJournal(file: folder.appendingPathComponent("shop.json"))
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let session = try await LocalPlanetSession.open(in: scope, readings: cards + [other], goals: PlayGoalJournal(), shopJournal: shop)
        let catalogue = try await session.catalogue()
        let observed = Date(timeIntervalSince1970: Date.now.timeIntervalSince1970.rounded(.down) - 60)
        let deadline = observed.addingTimeInterval(3600)
        _ = try await shop.save(HomeShopReading(observedAt: observed, endsAt: deadline, bids: []))
        let reply = try await catalogue.reply("get_reading_coverage", argumentsJSON: "{}")
        XCTAssertEqual(reply.observations.map(\.latest), [cards[1], cards[0]])
        XCTAssertTrue(reply.observations.allSatisfy { $0.earlier == nil })
        XCTAssertTrue(reply.text.contains("Sample Chronicle · 2026-01-03T10:30:00Z\nProfile, Record card, Omnidex summary, Omnidex categories"), reply.text)
        XCTAssertTrue(reply.text.contains("Sample Planet Card · 2026-01-03T10:00:00Z\nNeighbor list"), reply.text)
        XCTAssertTrue(reply.text.contains("1 entry had no name."))
        XCTAssertTrue(reply.text.contains("No saved data for Account activity"))
        XCTAssertFalse(reply.text.contains("Different server"))
        XCTAssertFalse(reply.text.contains("Orchard Friend"))
        XCTAssertTrue(reply.text.contains("Starmigo · No planet ID"), reply.text)
        XCTAssertTrue(reply.text.contains("Home crop bids · " + observed.ISO8601Format()), reply.text)
        XCTAssertEqual(reply.priceCheck?.date, deadline)
        await session.close()

        let empty = try await LocalPlanetSession.open(for: role, readings: [other])
        let absent = try await empty.reply("get_reading_coverage")
        XCTAssertTrue(absent.observations.isEmpty)
        XCTAssertTrue(absent.text.contains("No saved account readings"), absent.text)
        await empty.close()
    }

    func testEmptyOmnidexIsDatedAndDoesNotRecommendAnOlderCategory() async throws {
        let role = PlanetReading.Role(uid: "1", server: "fixture")
        let old = PlanetReading(role: role, source: "Card", observedAt: Date(timeIntervalSince1970: 1),
                                counters: ["omnidex.categories.plants.collected": 3, "omnidex.categories.plants.total": 10])
        let empty = PlanetReading(role: role, source: "Chronicle", observedAt: Date(timeIntervalSince1970: 2),
                                  counters: [:], emptyCategoryList: true)
        let session = try await LocalPlanetSession.open(in: .init(journalID: UUID(), role: role),
                                                        readings: [old, empty], goals: PlayGoalJournal(),
                                                        displayAdviceCards: true)
        let dates = try await session.reply("get_reading_coverage")
        XCTAssertEqual(dates.observations.map(\.latest), [empty])
        for operation in ["get_collection_progress", "next_collection_visit", "latest_planet_reading"] {
            let reply = try await session.reply(operation)
            XCTAssertTrue(reply.text.contains("empty category list"), reply.text)
            XCTAssertFalse(reply.text.lowercased().contains("plants"), reply.text)
            XCTAssertTrue(reply.displayText.contains("Chronicle"), reply.displayText)
            XCTAssertFalse(reply.displayText.contains("1970-01-01T00:00:02Z"), reply.displayText)
        }
        let plan = try await session.answer("plan_play_session")
        XCTAssertFalse(plan.lowercased().contains("plants"), plan)
        await session.close()
    }

    func testReadingSourceFiltersBothEndsBeforeChoosingTheDate() async throws {
        let role = PlanetReading.Role(uid: "1", server: "fixture")
        func reading(_ seconds: TimeInterval, _ source: String, _ count: Int) -> PlanetReading {
            PlanetReading(role: role, source: source, observedAt: Date(timeIntervalSince1970: seconds),
                          counters: ["omnidex.collected": count, "omnidex.categories.plants.collected": 3,
                                     "omnidex.categories.plants.total": 10])
        }
        let session = try await LocalPlanetSession.open(for: role, readings: [
            reading(1, "Card", 13), reading(2, "Chronicle", 17), reading(3, "Card", 14),
            reading(4, "Card", 16), reading(5, "Other", 15)
        ])
        let mixed = try await session.answer("compare_planet_readings")
        XCTAssertTrue(mixed.contains("16 → 15") && mixed.contains("may count differently"), mixed)
        XCTAssertFalse(mixed.contains("Unfinished collections"), mixed)
        let same = try await session.answer("compare_planet_readings", source: "Card")
        XCTAssertTrue(same.contains("14 → 16") && !same.contains("may count differently"), same)
        XCTAssertTrue(same.contains("Plants · 3 of 10") && same.contains("in between"), same)
        let catalogue = try await session.catalogue()
        let datedReply = try await catalogue.reply("compare_planet_readings",
            argumentsJSON: #"{"source":"Card","since":"1970-01-01T00:00:02Z"}"#)
        let dated = datedReply.text
        XCTAssertEqual(datedReply.observations.first?.earlier, reading(1, "Card", 13))
        XCTAssertEqual(datedReply.observations.first?.latest, reading(4, "Card", 16))
        XCTAssertTrue(dated.contains("13 → 16"), dated)
        XCTAssertTrue(dated.contains("Plants · 3 of 10"), dated)
        let singleReply = try await session.reply("compare_planet_readings", source: "Chronicle")
        XCTAssertTrue(singleReply.observations.isEmpty)
        let single = singleReply.text
        XCTAssertTrue(single.contains("Only one reading from Chronicle"), single)
        let unknown = try await session.answer("compare_planet_readings", source: "missing")
        XCTAssertTrue(unknown.contains("Card, Chronicle, Other"), unknown)
        await session.close()

        let simultaneous = try PlanetProgress(earlier: reading(1, "Card", 16), latest: reading(1, "Chronicle", 15))
        XCTAssertTrue(simultaneous.comparisonNote?.contains("share a timestamp") == true)
    }

    func testCompareFromADatedVisitOnTheSelectedPlanet() async throws {
        let role = PlanetReading.Role(uid: "1", server: "fixture")
        let other = PlanetReading.Role(uid: role.uid, server: "other")
        func reading(_ seconds: TimeInterval, _ level: Int, for planet: PlanetReading.Role) -> PlanetReading {
            PlanetReading(role: planet, source: "Test card", observedAt: Date(timeIntervalSince1970: seconds),
                          counters: ["profile.level": level])
        }
        let session = try await LocalPlanetSession.open(for: role, readings: [
            reading(1.375, 4, for: role), reading(2, 5, for: role), reading(3, 7, for: role), reading(1.5, 88, for: other)
        ])
        let answer = try await session.reply("compare_planet_readings", since: "1970-01-01T01:00:01.5+01:00")
        XCTAssertEqual(answer.observations.first?.earlier, reading(1.375, 4, for: role))
        XCTAssertEqual(answer.observations.first?.latest, reading(3, 7, for: role))
        let result = answer.text
        XCTAssertTrue(result.contains("profile.level: 4 → 7"), result)
        let before = try await session.answer("compare_planet_readings", since: "1970-01-01T00:00:01Z")
        XCTAssertTrue(before.contains("no saved reading at or before"), before)
        let after = try await session.answer("compare_planet_readings", since: "1970-01-01T00:00:03Z")
        XCTAssertTrue(after.contains("no newer reading"), after)
        await session.close()
    }

    func testProgressTimelineKeepsReversalsAndPairsAcrossPagesInThisPlanet() async throws {
        let role = PlanetReading.Role(uid: "1", server: "fixture")
        let other = PlanetReading.Role(uid: role.uid, server: "other")
        func reading(_ seconds: TimeInterval, _ count: Int, source: String = "Card") -> PlanetReading {
            PlanetReading(role: role, source: source, observedAt: Date(timeIntervalSince1970: seconds),
                          counters: ["omnidex.collected": count])
        }
        let history = [10, 13, 10, 14, 15, 16, 17, 18].enumerated().map { reading(Double($0.offset + 1), $0.element) }
        let foreign = PlanetReading(role: other, source: "Card", observedAt: Date(timeIntervalSince1970: 6.5),
                                    counters: ["omnidex.collected": 99])
        let session = try await LocalPlanetSession.open(for: role, readings: history + [foreign, reading(8, 77, source: "Chronicle")])
        let page = try await session.progressTimeline(source: "Card")
        XCTAssertEqual(page.nextOffset, 5)
        XCTAssertEqual(page.observations.compactMap(\.earlier), Array(history[2...6]))
        XCTAssertEqual(page.observations.map(\.latest), Array(history[3...7]))
        XCTAssertFalse(page.text.contains("Chronicle"))
        let older = try await session.progressTimeline(source: "Card", offset: XCTUnwrap(page.nextOffset))
        XCTAssertNil(older.nextOffset)
        XCTAssertEqual(older.observations.last?.latest, page.observations.first?.earlier)
        XCTAssertTrue(older.text.contains("Omnidex · Collected: 10 → 13"), older.text)
        XCTAssertTrue(older.text.contains("Omnidex · Collected: 13 → 10"), older.text)

        let catalogue = try await session.catalogue()
        let tied = try await catalogue.reply("get_progress_timeline", argumentsJSON: #"{"since":"1970-01-01T00:00:07.5Z"}"#)
        XCTAssertTrue(tied.text.contains("share a timestamp"), tied.text)
        XCTAssertEqual(tied.observations.count, 2)
        XCTAssertEqual(tied.observations.first?.earlier, history[6])
        XCTAssertEqual(Set(tied.observations.map(\.latest.source)), ["Chronicle", "Card"])
        let before = try await session.reply("get_progress_timeline", since: "1970-01-01T00:00:00Z", source: "Card")
        XCTAssertTrue(before.text.contains("No reading at or before"), before.text)
        XCTAssertEqual(before.observations, page.observations)
        let late = try await session.reply("get_progress_timeline", since: "1970-01-01T00:00:08Z")
        XCTAssertTrue(late.observations.isEmpty)
        XCTAssertTrue(late.text.contains("no newer reading"))
        let beyond = try await session.progressTimeline(offset: 8)
        XCTAssertNil(beyond.nextOffset)
        XCTAssertTrue(beyond.observations.isEmpty)
        do {
            _ = try await catalogue.reply("get_progress_timeline", argumentsJSON: #"{"offset":-1}"#)
            XCTFail("Accepted a negative page offset")
        } catch { }
        await session.close()
    }

    func testProgressTimelineAddsOlderRecallablePagesAndKeepsTheirBookLinks() async throws {
        let role = PlanetReading.Role(uid: "1", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let other = PlayGoalScope(journalID: UUID(), role: .init(uid: "2", server: "fixture"))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let goals = PlayGoalJournal()
        let asked = Date(timeIntervalSince1970: 1_767_225_600)
        let picture = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))

        func save(_ title: String, on day: Int, in journal: PlayGoalScope, pictured: Bool = false,
                  recall: Bool = true) async throws -> MemoryPage {
            try await book.save(id: UUID(), in: journal, title: title, playerText: title,
                                pictures: pictured ? [picture] : [], happenedAt: asked.addingTimeInterval(Double(day) * 86_400),
                                allowsRecall: recall)
        }

        let bridge = try await save("Bare riverbank", on: -5, in: scope, pictured: true)
        let bench = try await save("Bench before the trees", on: -1, in: .personal)
        let path = try await save("First path", on: 2, in: scope)
        let orchard = try await save("Orchard in snow", on: 6, in: .personal, pictured: true)
        _ = try await save("Farther picture", on: 7, in: scope, pictured: true)
        _ = try await save("Farther page", on: -8, in: scope)
        _ = try await save("Private page", on: 0, in: scope, pictured: true, recall: false)
        _ = try await save("Different planet", on: 0, in: other)
        _ = try await save("After the first reading", on: 31, in: scope)
        let first = PlanetReading(role: role, source: "Card", observedAt: asked.addingTimeInterval(30 * 86_400),
                                  counters: ["profile.level": 8])
        let session = try await LocalPlanetSession.open(in: scope, readings: [first], goals: goals,
                                                        historyMemories: book, displayAdviceCards: true)
        let reply = try await session.progressTimeline(since: asked)
        XCTAssertEqual(reply.journalPageLinks.map(\.pageID), [bridge.id, bench.id, path.id, orchard.id])
        XCTAssertEqual(reply.journalPageLinks.map(\.scope), [scope, .personal, scope, .personal])
        XCTAssertEqual(reply.journalPageLinks.map(\.previewFirstPicture), [true, false, false, true])
        XCTAssertTrue(reply.text.contains("Older journal pages: 6 · Shown here: 4"), reply.text)
        XCTAssertTrue(reply.text.contains(bridge.id.uuidString), reply.text)
        for excluded in ["Private page", "Different planet", "After the first reading", "Farther picture", "Farther page"] {
            XCTAssertFalse(reply.text.contains(excluded), reply.text)
        }
        XCTAssertTrue(reply.displayText.contains("Bare riverbank"), reply.displayText)
        XCTAssertFalse(reply.displayText.contains(bridge.id.uuidString), reply.displayText)
        XCTAssertFalse(reply.displayText.contains("get_progress_timeline"), reply.displayText)

        let covered = try await session.progressTimeline(since: first.observedAt)
        XCTAssertTrue(covered.journalPageLinks.isEmpty)
        XCTAssertFalse(covered.text.contains(bridge.id.uuidString))
        let next = try await session.progressTimeline(since: asked, offset: 1)
        XCTAssertTrue(next.journalPageLinks.isEmpty)
        await session.close()
    }

    func testDiscoverAndCallQuestionsForTheSelectedPlanet() async throws {
        let fixture = try XCTUnwrap(Bundle.module.url(forResource: "progress", withExtension: "json", subdirectory: "Fixtures"))
        let cards = try JSONDecoder().decode([PlanetReading].self, from: Data(contentsOf: fixture))
        let role = try XCTUnwrap(cards.first?.role)
        let session = try await LocalPlanetSession.open(for: role, readings: cards)
        let choices = try await session.questions()
        XCTAssertEqual(choices.first?.title, "What should I do next?")
        XCTAssertEqual(Set(choices.map(\.id)), ["plan_play_session", "list_play_goals", "list_saved_tasks", "list_collection_entries", "next_collection_visit", "get_collection_progress", "compare_planet_readings", "get_returning_player_brief", "get_progress_timeline", "get_reading_coverage", "latest_planet_reading", "get_resident_roster", "compare_neighbor_rosters", "plan_neighbor_round", "get_crop_bag", "get_recorded_wallet", "get_launch_reward_rules", "list_museum_donations", "list_cooking_reports", "list_snowfall_reports", "list_neighbor_gifts", "plan_neighbor_chats", "list_neighbor_requests", "list_crop_field_reports", "list_neighbor_chats", "get_play_preferences", "list_neighbor_visits", "list_neighbor_bonds", "plan_catch_and_give", "plan_goal_shopping"])
        let rewards = try await session.answer("get_launch_reward_rules")
        XCTAssertTrue(rewards.contains("A Letter to Planet Tenders"))
        XCTAssertTrue(rewards.contains("HoYoLAB web check-in is separate."))
        let residents = try await session.answer("get_resident_roster")
        XCTAssertTrue(residents.contains("Sample Planet Card · 2026-01-03T10:00:00Z"))
        XCTAssertTrue(residents.contains("Orchard Friend"))
        XCTAssertTrue(residents.contains("1 entry had no name."))
        let empty = PlanetReading(role: role, source: "Newer card", observedAt: .distantFuture, counters: [:], roster: .init(names: [], unnamedCount: 0))
        let updated = try await LocalPlanetSession.open(for: role, readings: cards + [empty])
        let currentRoster = try await updated.answer("get_resident_roster")
        XCTAssertTrue(currentRoster.contains("no resident entries"))
        XCTAssertFalse(currentRoster.contains("Orchard Friend"))
        let coverage = try await updated.reply("get_reading_coverage")
        XCTAssertEqual(coverage.observations.map(\.latest), [empty, cards[1]])
        XCTAssertTrue(coverage.text.contains("no resident entries"))
        XCTAssertFalse(coverage.text.contains("1 entry had no name."))
        await updated.close()
        let latestReply = try await session.reply("latest_planet_reading")
        XCTAssertNil(latestReply.observations.first?.earlier)
        XCTAssertEqual(latestReply.observations.first?.latest.source, "Sample Chronicle")
        let latest = latestReply.text
        XCTAssertTrue(latest.contains("Sample Chronicle · 2026-01-03T10:30:00Z"))
        XCTAssertTrue(latest.contains("Profile · Level: 5"))
        XCTAssertTrue(latest.contains("Record Card · Residents: 0"))
        XCTAssertTrue(latest.contains("Record card · Omnidex progress: 16/25"))
        XCTAssertFalse(latest.contains("Plants · Total"))
        let answer = try await session.answer("next_collection_visit")
        XCTAssertTrue(answer.contains("7 of 8"))
        XCTAssertTrue(answer.contains("Sample Chronicle"))
        let change = try await session.answer("compare_planet_readings")
        XCTAssertTrue(change.contains("profile.active_days: 0 → 1"))
        XCTAssertTrue(change.contains("Record card · Omnidex progress: Not reported → 16/25"))
        let same = try await session.answer("compare_planet_readings", source: "Sample Planet Card")
        XCTAssertTrue(same.contains("Plants · 3 of 8"), same)
        XCTAssertTrue(same.contains("omnidex.categories.dishes.collected: 6 → 7"), same)
        await session.close()

        let firstVisit = try await LocalPlanetSession.open(for: role, readings: [cards[0]])
        let returning = try await firstVisit.answer("get_returning_player_brief")
        XCTAssertTrue(returning.contains("Save two dated readings of this planet to compare its progress."), returning)
        await firstVisit.close()

        let other = try await LocalPlanetSession.open(for: .init(uid: "another", server: role.server), readings: cards)
        let noEvidence = try await other.reply("next_collection_visit")
        XCTAssertFalse(noEvidence.text.contains("7 of 8"))
        XCTAssertNil(noEvidence.collection)
        XCTAssertTrue(noEvidence.text.contains("no unfinished category"))
        let otherReading = try await other.reply("latest_planet_reading")
        XCTAssertTrue(otherReading.observations.isEmpty)
        XCTAssertEqual(otherReading.text, "There are no saved readings for this planet.")
        let otherRoster = try await other.answer("get_resident_roster")
        XCTAssertTrue(otherRoster.contains("No saved reading"))
        await other.close()
    }

    func testFreshVisitUsesThePublicBriefWithoutSpendingTimeOrOverridingGoals() async throws {
        let journal = PlayGoalJournal()
        let reader = CatalogueReader(sampleTables: ["datasets/events": Data(#"""
        {"sections":[{"rows":[{"id":"orchard-fair","name":{"eng":"Orchard Fair"},"start":"2000-01-01"}]}]}
        """#.utf8)])
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal,
                                                        gradeReader: reader, displayAdviceCards: true)
        let empty = try await session.reply("plan_play_session", availableMinutes: 10)
        XCTAssertTrue(empty.text.hasPrefix("Orchard Fair"), empty.text)
        XCTAssertTrue(empty.text.contains("10 min left"))
        XCTAssertTrue(empty.displayText.hasPrefix("Orchard Fair"), empty.displayText)
        XCTAssertTrue(empty.cards.first?.headline.contains("Orchard Fair") == true)
        let returning = try await session.reply("get_returning_player_brief", since: "2026-12-15T00:00:00Z")
        XCTAssertTrue(returning.displayText.contains("Orchard Fair"), returning.displayText)
        let untouched = try await journal.read(.personal)
        XCTAssertNil(untouched.checklist)
        XCTAssertTrue(untouched.goals.isEmpty)

        let goal = PlayGoal(title: "Visit the orchard", minutes: 5)
        _ = try await journal.save(goal, in: .personal)
        let planned = try await session.answer("plan_play_session", availableMinutes: 10)
        XCTAssertTrue(planned.hasPrefix("1. Visit the orchard"))
        XCTAssertFalse(planned.contains("two task boards"))
        let skipped = try await session.answer("plan_play_session", skipGoalIDs: [goal.id.uuidString])
        XCTAssertTrue(skipped.hasPrefix("You skipped every open goal"))
        await session.close()
    }

    func testReturningWithoutAPlanetKeepsTheSavedShopComparison() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "sample-shop", withExtension: "json", subdirectory: "Fixtures"))
        let shop = try HomeShopJournal.latestDisplay(in: Data(contentsOf: url))
        let reader = CatalogueReader(sampleTables: ["datasets/events": Data(#"""
        {"sections":[{"rows":[{"id":"orchard-fair","name":{"eng":"Orchard Fair"},"start":"2000-01-01"}]}]}
        """#.utf8)])
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), homeShop: shop,
                                                        gradeReader: reader, displayAdviceCards: true)
        let returning = try await session.reply("get_returning_player_brief", since: "2026-02-28T12:00:00Z")
        for text in [returning.text, returning.displayText] {
            XCTAssertTrue(text.contains("Orchard Fair"), text)
            XCTAssertTrue(text.contains("13 → 17"), text)
        }
        await session.close()
    }

    func testTodayMovesAnEventWhenItsPublishedTimePasses() async throws {
        let reader = CatalogueReader(sampleTables: ["datasets/events": Data(#"""
        {"sections":[{"rows":[
            {"id":"orchard-fair","name":{"eng":"Orchard Fair"},"start":"2026-12-01","end":"2026-12-20T12:00:00Z"},
            {"id":"lantern-walk","name":{"eng":"Lantern Walk"},"start":"2026-12-20T11:00:00Z"}]}]}
        """#.utf8)])
        let morning = try XCTUnwrap(PlanetReading.instant("2026-12-20T10:00:00Z"))
        let noon = try XCTUnwrap(PlanetReading.instant("2026-12-20T12:00:00Z"))
        let since = morning.addingTimeInterval(-3 * 86400)
        let brief = await TodayBrief.load(using: reader, language: .eng, at: morning)
        XCTAssertEqual(brief.returning(since: since).open.map(\.id), ["orchard-fair"])
        XCTAssertEqual(brief.nextEventChange(after: morning), PlanetReading.instant("2026-12-20T11:00:00Z"))
        XCTAssertEqual(brief.nextEventChange(after: noon.addingTimeInterval(-1)), noon)
        let later = brief.reading(at: noon).returning(since: since)
        XCTAssertEqual(later.ended.map(\.id), ["orchard-fair"])
        XCTAssertEqual(later.open.map(\.id), ["lantern-walk"])
        XCTAssertNil(brief.nextEventChange(after: noon))
    }

    func testOneTimeBudgetUsesOnlyGoalsFromThisJournalAndPlanet() async throws {
        let journal = PlayGoalJournal()
        let role = PlanetReading.Role(uid: "1", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        try await journal.save(PlayGoal(title: "Water flowers", minutes: 5), in: scope)
        try await journal.save(PlayGoal(title: "Visit neighbors", priority: 5, minutes: 20), in: scope)
        try await journal.save(PlayGoal(title: "Another journal"), in: .init(journalID: UUID(), role: role))
        try await journal.setMinutes(30, in: scope)
        let session = try await LocalPlanetSession.open(for: role, readings: [], goals: journal, journalID: try XCTUnwrap(scope.journalID))
        let short = try await session.answer("plan_play_session", availableMinutes: 10)
        XCTAssertTrue(short.hasPrefix("1. Water flowers"))
        XCTAssertTrue(short.contains("5 min left"))
        XCTAssertTrue(short.contains("Outside this budget: Visit neighbors"))
        XCTAssertTrue(short.contains("With 10 more minutes, “Visit neighbors” would be your first scheduled goal (20 min total)."))
        XCTAssertTrue(short.contains("With 25 minutes in total, keep all scheduled goals and add “Visit neighbors”."))
        XCTAssertFalse(short.contains("Another journal"))
        try await journal.save(PlayGoal(title: "Go fishing", priority: 1, minutes: 16), in: scope)
        let more = try await session.answer("plan_play_session", availableMinutes: 10)
        XCTAssertTrue(more.contains("“Go fishing” needs 41 minutes total to fit and keep scheduled goals."), more)
        let regular = try await session.answer("plan_play_session")
        XCTAssertTrue(regular.hasPrefix("1. Visit neighbors"))
        await session.close()
        try await journal.save(PlayGoal(title: "Check my shopping list", minutes: 2), in: .personal)
        let personal = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal)
        let choices = try await personal.questions()
        XCTAssertEqual(Set(choices.map(\.id)), ["plan_play_session", "list_play_goals", "list_saved_tasks", "get_returning_player_brief", "check_price_watches", "get_reading_coverage", "get_launch_reward_rules", "get_play_preferences", "plan_catch_and_give", "plan_goal_shopping"])
        let coverage = try await personal.reply("get_reading_coverage")
        XCTAssertTrue(coverage.text.contains("No home shop open"))
        XCTAssertTrue(coverage.observations.isEmpty)
        let targets = try XCTUnwrap(choices.first { $0.id == "check_price_watches" })
        XCTAssertEqual(targets.title, "What price targets have I saved?")
        let empty = try await personal.answer(targets.id)
        XCTAssertEqual(empty, "No price watches saved on this device.")
        let personalAnswer = try await personal.answer("plan_play_session", availableMinutes: 5)
        XCTAssertTrue(personalAnswer.contains("Check my shopping list"))
        XCTAssertFalse(personalAnswer.contains("Visit neighbors"))
        await personal.close()
    }

    func testCollectionFocusPersistsPerPlanetAndCanBeOverriddenForOneVisit() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let role = PlanetReading.Role(uid: "1", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let card = PlanetReading(role: role, source: "Sample Chronicle", observedAt: Date(timeIntervalSince1970: 0), counters: [
            "omnidex.categories.dishes.collected": 7, "omnidex.categories.dishes.total": 8,
            "omnidex.categories.creatures.collected": 1, "omnidex.categories.creatures.total": 20,
            "omnidex.categories.plants.collected": 4,
            "omnidex.categories.shells.collected": 3, "omnidex.categories.shells.total": 3
        ])
        try await PlayGoalJournal(file: file).setCollectionFocus(.leastComplete, in: scope)
        let journal = PlayGoalJournal(file: file)
        _ = try await journal.recordCollection("Pear tart", category: .dishes, state: .wanted, replacing: nil, in: scope)
        _ = try await journal.recordCollection("Blue fin", category: .creatures, state: .wanted, replacing: nil, in: scope)
        let session = try await LocalPlanetSession.open(in: scope, readings: [card], goals: journal)
        let alternate = try await session.reply("plan_play_session", collectionFocus: "nearest_finish")
        let catalogue = try await session.catalogue()
        let nextPlan = try await catalogue.reply("plan_play_session", argumentsJSON: "{}")
        let usual = try await session.reply("next_collection_visit")
        let all = try await session.reply("get_collection_progress")
        await session.close()
        XCTAssertTrue(alternate.text.contains("Open Dishes"))
        XCTAssertEqual(alternate.collection, .dishes)
        XCTAssertTrue(alternate.text.contains("Look for Pear tart"))
        XCTAssertFalse(alternate.text.contains("Blue fin"))
        XCTAssertTrue(nextPlan.text.contains("Look for Blue fin"))
        XCTAssertEqual(nextPlan.collection, .creatures)
        let saved = try await journal.read(scope)
        XCTAssertEqual(CollectionVisit.next(for: role, in: [card], focus: try XCTUnwrap(saved.collectionFocus))?.category, "creatures")
        XCTAssertFalse(nextPlan.text.contains("Pear tart"))
        XCTAssertTrue(usual.text.contains("Open Creatures"))
        XCTAssertEqual(usual.collection, .creatures)
        XCTAssertNil(all.collection)
        XCTAssertTrue(all.text.contains("Plants: 4 of unknown · cannot rank"))
        XCTAssertTrue(all.text.contains("Shells: 3 of 3 · complete"))
        XCTAssertTrue(all.text.contains("1970-01-01"))
        let other = PlayGoalScope(journalID: UUID(), role: role)
        let separatePlan = try await journal.read(other)
        XCTAssertNil(separatePlan.collectionFocus)
    }

    func testFirstMoveLinksTheWantedGuideEvenWhenTheCardSuggestsSomethingElse() async throws {
        let role = PlanetReading.Role(uid: "1", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let card = PlanetReading(role: role, source: "Sample", observedAt: .now, counters: [
            "omnidex.categories.dishes.collected": 7, "omnidex.categories.dishes.total": 8
        ])
        let fish = try await journal.recordCollection("Blue fin", category: .creatures, state: .wanted,
                                                      replacing: nil, in: scope)
        let session = try await LocalPlanetSession.open(in: scope, readings: [card], goals: journal)
        let tools = try await session.catalogue()
        let plan = try await tools.reply("plan_play_session", argumentsJSON: "{}")
        XCTAssertTrue(plan.text.contains("Look for Blue fin"))
        XCTAssertTrue(plan.text.contains("Open Dishes"))
        XCTAssertEqual(plan.collections, [.creatures, .dishes])
        let focusOnly = try await session.reply("next_collection_visit")
        XCTAssertEqual(focusOnly.collections, [.dishes])
        _ = try await journal.recordCollection(fish.name, category: fish.category, state: .discovered,
                                               replacing: fish, in: scope)
        let after = try await session.reply("plan_play_session")
        XCTAssertEqual(after.collections, [.dishes])
        XCTAssertFalse(after.text.contains("Blue fin"))
        await session.close()
    }

    func testTimeAloneStillProducesAnActionAndAnUnestimatedGoalCanBeUsed() async throws {
        let goals = PlayGoalJournal()
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: goals,
                                                        gradeReader: CatalogueReader(sampleTables: [:]))
        let empty = try await session.answer("plan_play_session", availableMinutes: 15)
        XCTAssertTrue(empty.hasPrefix("Check the Event Center in game"), empty)
        XCTAssertTrue(empty.contains("15 min left"), empty)
        _ = try await session.changeGoal(action: "save", title: "Gather fruit")
        let unknown = try await session.answer("plan_play_session", availableMinutes: 15)
        XCTAssertTrue(unknown.hasPrefix("Estimate how long “Gather fruit”"))
        let normal = try await session.answer("plan_play_session")
        XCTAssertTrue(normal.hasPrefix("1. Gather fruit"))
        await session.close()
    }

    func testSaveAndCorrectReportedCluesFromChatWithoutRecordingACatch() async throws {
        let journal = PlayGoalJournal()
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal)
        let catalogue = try await session.catalogue()
        let initial = #"{"habitat":"InlandRiver","shadow_size":"Small","planet_hour":12}"#
        let saved = try await session.changeGoalReply(action: "save", title: "Bridge", sightingJSON: initial)
        let link = try XCTUnwrap(saved.goal)
        XCTAssertEqual(link.scope, .personal)
        let plan = try await journal.read(.personal)
        let draft = try XCTUnwrap(plan.latestOpenBookmark)
        XCTAssertEqual(draft.id, link.id)
        XCTAssertNil(draft.minutes)
        XCTAssertEqual(draft.bookmark?.text, "Inland river · Small shadow · 12:00")
        XCTAssertEqual(draft.sighting?.clues, draft.bookmark?.text)
        XCTAssertEqual(saved.text.components(separatedBy: "Small shadow").count, 2)

        _ = try await session.changeGoalReply(action: "save", title: "Bridge", sightingJSON: initial)
        let repeated = try await journal.read(.personal)
        XCTAssertEqual(repeated.goals, [draft])
        let corrected = try await catalogue.reply("change_play_goal", argumentsJSON:
            #"{"action":"save","title":"Bridge","sighting":{"habitat":"Sea","weather":"rain","planet_hour":22}}"#)
        XCTAssertEqual(corrected.goal, link)
        let revised = try await journal.read(.personal)
        XCTAssertEqual(revised.goals.first?.bookmark?.text, "Sea · Rain · 22:00")
        _ = try await session.changeGoal(action: "save", title: "Bridge", note: "Bring fruit", bookmark: "Try downstream")
        _ = try await session.changeGoalReply(action: "save", title: "Bridge", sightingJSON: initial)
        let found = try await session.reply("list_play_goals", goalQuery: "downstream fruit river")
        XCTAssertEqual(found.goal, link)
        XCTAssertTrue(found.text.contains("Saved sighting: Inland river · Small shadow · 12:00"), found.text)
        for invalid in [#"{"habitat":"Blue fin"}"#, #"{"habitat":"Sea","reveal_names":true}"#,
                        #"{"habitat":"Sea","name":"Blue fin"}"#, #"{"habitat":"Sea","planet_hour":24}"#] {
            let result = try? await session.changeGoalReply(action: "save", title: "Bridge", sightingJSON: invalid)
            XCTAssertNil(result)
        }
        let finished = try? await session.changeGoalReply(action: "finish", title: "Bridge", sightingJSON: initial)
        XCTAssertNil(finished)
        let finalPlan = try await journal.read(.personal)
        XCTAssertEqual(finalPlan.latestOpenBookmark?.sighting, draft.sighting)
        XCTAssertEqual(finalPlan.latestOpenBookmark?.bookmark?.text, "Try downstream")
        XCTAssertTrue(finalPlan.wantedCreatures(matching: "").isEmpty)
        await session.close()
    }

    func testFindSavedCluesAfterLeavingANewNote() async throws {
        let journal = PlayGoalJournal()
        var goal = CreatureGuide.Sighting(habitat: "InlandRiver", shadow: .small).goal()
        goal.title = "Bridge"
        try await journal.save(goal, in: .personal)
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal)
        let catalogue = try await session.catalogue()
        _ = try await catalogue.reply("change_play_goal", argumentsJSON:
            #"{"action":"save","title":"Bridge","bookmark":"Start downstream"}"#)
        let hit = try await session.reply("list_play_goals", goalQuery: "bridge river downstream")
        XCTAssertEqual(hit.goal?.id, goal.id)
        XCTAssertTrue(hit.text.contains("Saved sighting: Inland river · Small shadow"), hit.text)
        XCTAssertTrue(hit.text.contains("Start downstream"))
        await session.close()
    }

    func testSearchKeepsEachJournalsBagAndChecksEveryOriginalTarget() async throws {
        let journal = PlayGoalJournal()
        let role = PlanetReading.Role(uid: "7", server: "fixture")
        let files = PlayGoalScope(journalID: UUID(), role: role)
        let card = PlayGoalScope(journalID: UUID(), role: role)
        let url = try XCTUnwrap(Bundle.module.url(forResource: "sample-recipe", withExtension: "json", subdirectory: "Fixtures"))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let recipes = try decoder.decode([SavedRecipe].self, from: Data(contentsOf: url))
        var bread = PlayGoal(title: "Picnic loaf")
        bread.recipe = try XCTUnwrap(recipes.first)
        var snack = PlayGoal(title: "Picnic crackers")
        snack.recipe = try XCTUnwrap(recipes.last)
        snack.setBookmark("Save some for tomorrow")
        for scope in [files, card, .personal] {
            try await journal.save(bread, in: scope)
            try await journal.save(snack, in: scope)
        }
        try await journal.save(PlayGoal(title: "Picnic blanket"), in: card)
        let scopes: Set<PlayGoalScope> = [files, card, .personal]
        let matches = try await journal.findGoals("Picnic", in: scopes)
        let groups = SavedGoalMatch.sharedBags(in: matches)
        XCTAssertEqual(groups.count, 2)
        for group in groups.values { XCTAssertEqual(group.map(\.id), [snack.id, bread.id]) }

        let session = try await LocalPlanetSession.open(in: card, readings: [], goals: journal)
        let tools = try await session.catalogue()
        let result = try await tools.reply("list_play_goals", argumentsJSON: #"{"query":"Picnic"}"#)
        let bag = try XCTUnwrap(result.matchingBag)
        XCTAssertNil(result.goal)
        XCTAssertEqual(bag.scope, card)
        XCTAssertEqual(bag.goals.map(\.id), [snack.id, bread.id])
        XCTAssertEqual(bag.targets.count, 2)
        XCTAssertNil(LocalPlanetSession.Reply(operation: result.operation, text: result.text).matchingBag)
        let unfiltered = try await session.reply("list_play_goals")
        XCTAssertNil(unfiltered.matchingBag)
        let personal = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal)
        let device = try await personal.reply("list_play_goals", goalQuery: "Picnic")
        XCTAssertNil(device.matchingBag)
        await personal.close()

        bread.title = "Renamed loaf"
        let renamed = try await journal.save(bread, in: card)
        XCTAssertTrue(renamed.matchesPackingTargets(bag.targets))
        let fresh = try await journal.countIngredient(goalID: bread.id, itemID: "crop.1", quantity: 9, in: card)
        XCTAssertTrue(fresh.matchesPackingTargets(bag.targets))
        bread.recipe = snack.recipe
        let swapped = try await journal.save(bread, in: card)
        XCTAssertFalse(swapped.matchesPackingTargets(bag.targets))
        let removed = try await journal.delete(bread.id, in: card)
        XCTAssertFalse(removed.matchesPackingTargets(bag.targets))
        let remaining = try await journal.findGoals("Wheat", in: scopes)
        let surviving = try XCTUnwrap(SavedGoalMatch.sharedBags(in: remaining).first)
        XCTAssertEqual(surviving.key.scope, files)
        XCTAssertEqual(PlayGoal.packingTargets(for: surviving.value), bag.targets)
        await session.close()
    }

    func testFindCollectionCluesAcrossSavedPlanetsAndReopenTheSameFilter() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let role = PlanetReading.Role(uid: "1", server: "fixture")
        let files = PlayGoalScope(journalID: UUID(), role: role)
        let card = PlayGoalScope(journalID: UUID(), role: role)
        let removed = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal(file: file)
        for scope in [files, card, removed] {
            _ = try await journal.recordCollection("Moth", category: .creatures, state: .wanted,
                                                   note: "By the old bridge", replacing: nil, in: scope)
        }
        _ = try await journal.recordCollection("Bridge fern", category: .plants, state: .discovered,
                                               replacing: nil, in: files)
        _ = try await journal.recordCollection("Pear", category: .plants, state: .wanted, replacing: nil, in: files)

        let reopened = PlayGoalJournal(file: file)
        let scopes: Set<PlayGoalScope> = [files, card, .personal]
        let empty = try await reopened.findClues("  ", in: scopes)
        XCTAssertTrue(empty.isEmpty)
        let results = try await reopened.findClues("  BRIDGE ", in: scopes)
        XCTAssertEqual(Set(results.map(\.scope)), [files, card])
        let match = try XCTUnwrap(results.first { $0.scope == files })
        XCTAssertEqual(match.count, 2)
        let plan = try await reopened.read(match.scope)
        let notes = match.search.matches(in: plan.collectionNotes)
        XCTAssertEqual(Set(notes.map(\.name)), ["Bridge fern", "Moth"])
        XCTAssertEqual(match.latest.reportedAt, notes.map(\.reportedAt).max())
        let other = try XCTUnwrap(results.first { $0.scope == card })
        XCTAssertEqual(other.count, 1)
        XCTAssertEqual(other.latest.note, "By the old bridge")
        let filtered = try await reopened.findClues("old bridge", in: [card])
        XCTAssertEqual(filtered.map(\.scope), [card])

        // The link carries the filter, not the contents of the preview.
        let session = try await LocalPlanetSession.open(in: other.scope, readings: [], goals: reopened)
        let wanted = try await session.collectionReports(matching: other.search)
        XCTAssertEqual(wanted.outing?.query, "BRIDGE")
        XCTAssertFalse(wanted.text.contains("Bridge fern"))
        _ = try await reopened.recordCollection("Moth", category: .creatures, state: .discovered,
                                                 note: "Under the bridge", replacing: other.latest, in: card)
        let current = try await session.collectionReports(matching: other.search)
        XCTAssertTrue(current.text.contains("Moth · Creatures · discovered"), current.text)
        XCTAssertTrue(current.text.contains("Under the bridge"))
        XCTAssertFalse(current.text.contains("By the old bridge"))
        XCTAssertNil(current.outing)
        await session.close()
    }

    func testFindBookmarksAfterRelaunchAndEditOnlyTheSelectedCopy() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let role = PlanetReading.Role(uid: "1", server: "fixture")
        let files = PlayGoalScope(journalID: UUID(), role: role)
        let card = PlayGoalScope(journalID: UUID(), role: role)
        let old = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal(file: file)
        var goal = PlayGoal(title: "Reading corner")
        goal.setBookmark("Choose a lamp", at: Date(timeIntervalSince1970: 10))
        try await journal.save(goal, in: files)
        try await journal.save(goal, in: old)
        goal.isPutAway = true
        goal.setBookmark("Place the lamp", at: Date(timeIntervalSince1970: 30))
        try await journal.save(goal, in: card)
        var personal = PlayGoal(title: "Corner ideas", completed: true)
        personal.setBookmark("Sketch the lamp", at: Date(timeIntervalSince1970: 20))
        try await journal.save(personal, in: .personal)

        let reopened = PlayGoalJournal(file: file)
        let scopes: Set<PlayGoalScope> = [.personal, files, card]
        let matches = try await reopened.findGoals("lamp CORNER", in: scopes)
        XCTAssertEqual(matches.map(\.scope), [card, .personal, files])
        XCTAssertEqual(Set(matches.map(\.id)).count, 3)
        let first = try XCTUnwrap(matches.first)
        XCTAssertTrue(first.goal.isPutAway)
        var updated = first.goal
        updated.setBookmark("Choose a cushion")
        try await reopened.save(updated, in: first.scope)
        let remaining = try await reopened.findGoals("lamp", in: scopes)
        XCTAssertEqual(remaining.map(\.scope), [.personal, files])
        XCTAssertEqual(remaining.last?.goal.bookmark?.text, "Choose a lamp")
    }

    func testAskAboutOneSavedGoalAfterRenameAndDeletionWithoutFallingBackToItsNamesake() async throws {
        let journal = PlayGoalJournal()
        let role = PlanetReading.Role(uid: "1", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        var goal = PlayGoal(title: "Reading corner")
        goal.setBookmark("Another journal")
        try await journal.save(goal, in: PlayGoalScope(journalID: UUID(), role: role))
        goal.setBookmark("Choose a lamp")
        try await journal.save(goal, in: scope)
        var other = PlayGoal(title: goal.title)
        other.setBookmark("Move the bench")
        try await journal.save(other, in: scope)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal)
        let id = goal.id.uuidString
        let exact = try await session.reply("list_play_goals", goalID: id)
        XCTAssertEqual(exact.goal?.id, goal.id)
        XCTAssertEqual(exact.goal?.scope, scope)
        XCTAssertNil(exact.goal?.packingTarget)
        XCTAssertTrue(exact.text.contains("Choose a lamp"))
        XCTAssertFalse(exact.text.contains("Move the bench"))
        XCTAssertFalse(exact.text.contains("Another journal"))
        goal.title = "Pear tree"
        goal.isPutAway = true
        goal.setBookmark("Hang the lamp")
        try await journal.save(goal, in: scope)
        let catalogue = try await session.catalogue()
        let updated = try await catalogue.reply("list_play_goals", argumentsJSON: #"{"goal_id":"\#(id)"}"#)
        XCTAssertEqual(updated.goal?.title, "Pear tree")
        XCTAssertEqual(updated.goal?.isOpen, false)
        XCTAssertTrue(updated.text.contains("Hang the lamp"))
        try await journal.delete(goal.id, in: scope)
        let removed = try await session.reply("list_play_goals", goalID: id)
        XCTAssertNil(removed.goal)
        XCTAssertTrue(removed.text.contains("no longer in this plan"))
        XCTAssertFalse(removed.text.contains("Move the bench"))
        await session.close()
    }

    func testRememberAStepAndFindItAcrossTitleNoteAndBookmarkOnlyOnThisPlanet() async throws {
        let journal = PlayGoalJournal()
        let role = PlanetReading.Role(uid: "1", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let other = PlayGoalScope(journalID: UUID(), role: role)
        _ = try await journal.change(.save, title: "Pear trees elsewhere", bookmark: "Private clue", in: other)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal)
        let catalogue = try await session.catalogue()
        _ = try await session.changeGoal(action: "save", title: "Reading corner", note: "Under the pear tree.")
        _ = try await session.changeGoal(action: "save", title: "Water seedlings", priority: 5, minutes: 3)
        let saved = try await catalogue.reply("change_play_goal", argumentsJSON:
            #"{"action":"save","title":"Reading corner","bookmark":" Seat placed. Choose the light. "}"#)
        XCTAssertTrue(saved.text.contains("Where you left it"))
        XCTAssertTrue(saved.text.contains("Your note: Under the pear tree."))
        let hit = try await session.reply("list_play_goals", goalQuery: "PEAR corner light")
        XCTAssertEqual(hit.text, saved.text)
        let link = try XCTUnwrap(saved.goal)
        XCTAssertEqual(link.scope, scope)
        XCTAssertEqual(link.title, "Reading corner")
        XCTAssertEqual(hit.goal, link)
        XCTAssertNil(LocalPlanetSession.Reply(operation: saved.operation, text: saved.text).goal)
        let all = try await session.reply("list_play_goals")
        XCTAssertNil(all.goal)
        XCTAssertTrue(all.text.hasPrefix("Reading corner"))
        XCTAssertFalse(all.text.contains("Private clue"))
        let miss = try await catalogue.reply("list_play_goals", argumentsJSON: #"{"query":"elsewhere"}"#)
        XCTAssertTrue(miss.text.contains("No matching goals"))
        XCTAssertTrue(miss.text.contains("Reading corner · ID \(link.id.uuidString)"), miss.text)
        XCTAssertTrue(miss.text.contains("Water seedlings"), miss.text)
        XCTAssertNil(miss.goal)
        XCTAssertTrue(SproutVoice.gameplayInstructions(in: catalogue, selected: ["change_play_goal"]).contains("say they finished"))
        let visit = try await session.answer("plan_play_session")
        XCTAssertTrue(visit.hasPrefix("1. Water seedlings"), visit)
        let short = try await session.reply("plan_play_session", availableMinutes: 3)
        XCTAssertEqual(short.goal, link)
        XCTAssertTrue(short.text.contains("Resume “Reading corner”?"), short.text)
        XCTAssertTrue(short.text.contains("Seat placed. Choose the light."), short.text)
        let chosen = try await session.reply("plan_play_session", availableMinutes: 3, firstGoalID: link.id.uuidString)
        XCTAssertEqual(chosen.goal, link)
        XCTAssertTrue(chosen.text.contains("needs a time estimate"), chosen.text)
        XCTAssertTrue(chosen.text.contains("Your note: Under the pear tree."), chosen.text)
        XCTAssertTrue(chosen.text.contains("Seat placed. Choose the light."), chosen.text)
        XCTAssertFalse(chosen.text.contains("Private clue"))
        let over = try await session.reply("plan_play_session", availableMinutes: 3,
                                           visitEstimates: [link.id.uuidString: 5], firstGoalID: link.id.uuidString)
        XCTAssertEqual(over.goal, link)
        XCTAssertTrue(over.text.contains("needs more time"), over.text)
        XCTAssertTrue(over.text.contains("Seat placed. Choose the light."), over.text)
        for first in [nil, link.id.uuidString] {
            let skip = try await session.reply("plan_play_session", availableMinutes: 3,
                                               skipGoalIDs: [link.id.uuidString], firstGoalID: first)
            XCTAssertNil(skip.goal)
            XCTAssertFalse(skip.text.contains("Seat placed."))
        }
        let resumed = try await session.reply("plan_play_session", availableMinutes: 3,
                                              visitEstimates: [link.id.uuidString: 2], firstGoalID: link.id.uuidString)
        XCTAssertTrue(resumed.text.hasPrefix("1. Reading corner"), resumed.text)
        XCTAssertFalse(resumed.text.contains("Resume “Reading corner”?"))
        XCTAssertEqual(resumed.text.components(separatedBy: "Seat placed.").count, 2)
        let changed = try await session.changeGoal(action: "save", title: "Reading corner", priority: 5, minutes: 2)
        XCTAssertTrue(changed.contains("Seat placed. Choose the light."))
        let next = try await session.answer("plan_play_session", availableMinutes: 2)
        XCTAssertTrue(next.contains("Seat placed. Choose the light."), next)
        let cleared = try await session.changeGoal(action: "save", title: "Reading corner", bookmark: "")
        XCTAssertFalse(cleared.contains("Where you left it"))
        XCTAssertTrue(cleared.contains("Your note: Under the pear tree."))
        await session.close()
    }

    func testAssistantGoalEditsAreScopedRepeatableAndVisibleToThePlanner() async throws {
        let journal = PlayGoalJournal()
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal)
        let created = try await session.changeGoal(action: "save", title: "Check the market", priority: 5, minutes: 8,
                                                   note: "Keep four wheat for soup.")
        let repeated = try await session.changeGoal(action: "save", title: "Check the market")
        XCTAssertEqual(created, repeated)
        let plan = try await session.answer("plan_play_session", availableMinutes: 10)
        XCTAssertTrue(plan.contains("2 min left"))
        XCTAssertTrue(plan.contains("Your note: Keep four wheat for soup."))
        let finished = try await session.changeGoal(action: "finish", title: "Check the market")
        let repeatFinish = try await session.changeGoal(action: "finish", title: "Check the market")
        XCTAssertEqual(finished, repeatFinish)
        let listing = try await session.answer("list_play_goals")
        XCTAssertEqual(listing, finished)
        let stored = try await journal.read(.personal)
        XCTAssertEqual(stored.goals.count, 1)
        XCTAssertTrue(stored.goals[0].completed)
        let resumed = try await session.changeGoal(action: "reopen", title: "Check the market")
        XCTAssertEqual(created, resumed)
        let cleared = try await session.changeGoal(action: "save", title: "Check the market", note: "")
        XCTAssertFalse(cleared.contains("Your note:"))
        let afterClear = try await journal.read(.personal)
        XCTAssertNil(afterClear.goals[0].note)
        await session.close()
    }

    func testAmbiguousTitlesNeedAnIDFromTheOpenPlan() async throws {
        let journal = PlayGoalJournal()
        let first = PlayGoal(title: "Visit the market", minutes: 5)
        let second = PlayGoal(title: first.title, minutes: 10)
        let foreign = PlayGoal(title: first.title)
        let other = PlayGoalScope(journalID: UUID(), role: .init(uid: "another", server: "fixture"))
        try await journal.save(first, in: .personal)
        try await journal.save(second, in: .personal)
        try await journal.save(foreign, in: other)

        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal)
        for id in [nil, foreign.id.uuidString] as [String?] {
            do {
                _ = try await session.changeGoal(action: "finish", title: first.title, id: id)
                XCTFail("An ambiguous title or an ID from another plan must leave goals untouched")
            } catch {}
        }
        let both = try await session.reply("list_play_goals", goalQuery: "market")
        XCTAssertNil(both.goal)
        let finished = try await session.changeGoalReply(action: "finish", title: second.title, id: second.id.uuidString)
        XCTAssertEqual(finished.goal?.id, second.id)
        XCTAssertEqual(finished.goal?.isOpen, false)
        let renamed = try await session.changeGoalReply(action: "save", title: "Pear stall", id: second.id.uuidString)
        XCTAssertEqual(renamed.goal?.id, second.id)
        XCTAssertEqual(renamed.goal?.title, "Pear stall")
        XCTAssertEqual(renamed.goal?.isOpen, false)
        let one = try await session.reply("list_play_goals", goalQuery: "market")
        XCTAssertEqual(one.goal?.id, first.id)
        XCTAssertEqual(one.goal?.isOpen, true)
        let paused = try await session.changeGoalReply(action: "pause", title: first.title, id: first.id.uuidString)
        XCTAssertEqual(paused.goal?.isOpen, false)
        let stillSaved = try await session.reply("list_play_goals", goalQuery: "market")
        XCTAssertEqual(stillSaved.goal?.id, one.goal?.id)
        XCTAssertEqual(stillSaved.goal?.isOpen, false)
        let restored = try await session.changeGoalReply(action: "reopen", title: first.title, id: first.id.uuidString)
        XCTAssertEqual(restored.goal?.isOpen, true)
        let personal = try await journal.read(.personal)
        let separate = try await journal.read(other)
        XCTAssertEqual(personal.goals.filter(\.completed).map(\.id), [second.id])
        XCTAssertFalse(separate.goals[0].completed)
        await session.close()
    }

    func testSeparateSightingsSurviveCorrectingAndReopeningAnExistingGoal() async throws {
        let journal = PlayGoalJournal()
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal)
        let title = "The Shadow under the Bridge"
        let original = #"{"habitat":"InlandRiver","shadow_size":"Small","planet_hour":12}"#
        let later = #"{"habitat":"InlandRiver","weather":"rain","planet_hour":22}"#
        _ = try await session.changeGoalReply(action: "save", title: title, sightingJSON: original)
        let saved = try await session.changeGoalReply(action: "record_sighting", title: title, sightingJSON: later)
        let repeated = try await session.changeGoalReply(action: "record_sighting", title: title, sightingJSON: later)
        XCTAssertEqual(saved.goal, repeated.goal)
        _ = try await session.changeGoal(action: "finish", title: title)
        let corrected = #"{"habitat":"InlandRiver","shadow_size":"Small","planet_hour":13}"#
        _ = try await session.changeGoalReply(action: "save", title: title, sightingJSON: corrected)
        let reopened = try await session.changeGoalReply(action: "reopen", title: title)
        let current = try await journal.read(.personal)
        let goal = try XCTUnwrap(current.goals.first { $0.id == reopened.goal?.id })
        XCTAssertEqual(goal.sighting?.conditions.hour, 13)
        XCTAssertEqual(goal.sightingReports.map(\.sighting.conditions.hour), [22])
        XCTAssertEqual(goal.bookmark?.text, goal.sighting?.clues)
        XCTAssertTrue(goal.isOpen)
        let search = try await session.reply("list_play_goals", goalQuery: "rain")
        XCTAssertEqual(search.goal?.id, goal.id)
        await session.close()

        let bytes = try await journal.exportPlan(in: .personal)
        let restored = PlayGoalJournal()
        let preview = try await restored.previewPlan(bytes, in: .personal)
        _ = try await restored.restore(preview)
        let plan = try await restored.read(.personal)
        XCTAssertEqual(plan.findGoals("rain").first, goal)
        XCTAssertTrue(plan.collectionNotes.isEmpty)
    }

    func testStoryEntriesRemainSearchableAfterReopeningAndRestoringThePlan() async throws {
        let journal = PlayGoalJournal()
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal)
        let title = "The Shadow under the Bridge"
        _ = try await session.changeGoalReply(action: "save", title: title, note: "Check the bridge.")
        let attempt = "Waited through dusk and saw nothing."
        _ = try await session.changeGoalReply(action: "record_story", title: title, note: attempt, storyKind: "attempt")
        let guess = "Maybe an old boot."
        let saved = try await session.changeGoalReply(action: "record_story", title: title, note: guess, storyKind: "guess")
        let repeated = try await session.changeGoalReply(action: "record_story", title: title, note: guess, storyKind: "guess")
        XCTAssertEqual(saved.goal, repeated.goal)
        _ = try await session.changeGoalReply(action: "finish", title: title)
        let reopened = try await session.changeGoalReply(action: "reopen", title: title)
        let link = try XCTUnwrap(reopened.goal)
        let current = try await journal.read(.personal)
        let goal = try XCTUnwrap(current.goals.first { $0.id == link.id })
        XCTAssertEqual(goal.note, "Check the bridge.")
        XCTAssertEqual(goal.storyEntries.map(\.kind), [.attempt, .guess])
        XCTAssertEqual(goal.storyEntries.map(\.text), [attempt, guess])
        XCTAssertNil(goal.identifiedCreature)
        XCTAssertNil(goal.sighting)
        let search = try await session.reply("list_play_goals", goalQuery: "old boot")
        XCTAssertEqual(search.goal?.id, goal.id)
        XCTAssertTrue(search.text.contains(attempt))
        await session.close()

        let bytes = try await journal.exportPlan(in: .personal)
        let restored = PlayGoalJournal()
        let preview = try await restored.previewPlan(bytes, in: .personal)
        _ = try await restored.restore(preview)
        let plan = try await restored.read(.personal)
        XCTAssertEqual(plan.findGoals("dusk").first, goal)
    }

    func testIdentifyingAStoryUsesThisPlanDiscoveryAndCanBeReconsidered() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "one", server: "fixture"))
        let other = PlayGoalScope(journalID: UUID(), role: .init(uid: "two", server: "fixture"))
        let journal = PlayGoalJournal()
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal)
        let title = "The Shadow under the Bridge"
        let creature = "Blue fin"
        let clue = #"{"habitat":"InlandRiver","planet_hour":22}"#
        _ = try await session.changeGoalReply(action: "save", title: title, note: "The story stays.", sightingJSON: clue)
        try await journal.recordCollection(creature, category: .creatures, state: .discovered, replacing: nil, in: other)
        let wanted = try await journal.recordCollection(creature, category: .creatures, state: .wanted,
                                                        note: "Check by the bridge.", replacing: nil, in: scope)
        do {
            _ = try await session.changeGoalReply(action: "link_discovery", title: title, discoveryName: creature)
            XCTFail("A discovery in another planet cannot identify this story")
        } catch {}
        let discovery = try await journal.recordCollection(creature, category: .creatures, state: .discovered,
                                                           replacing: wanted, in: scope)
        let linked = try await session.changeGoalReply(action: "link_discovery", title: title, discoveryName: creature)
        let before = try await journal.read(scope)
        let identified = try XCTUnwrap(before.findGoals(creature).first)
        XCTAssertEqual(identified.id, linked.goal?.id)
        XCTAssertEqual(identified.identifiedCreature, creature)
        XCTAssertEqual(before.collectionNotes, [discovery])

        _ = try await session.changeGoalReply(action: "clear_identification", title: title)
        let after = try await journal.read(scope)
        let story = try XCTUnwrap(after.findGoals(title).first)
        XCTAssertNil(story.identifiedCreature)
        XCTAssertEqual(story.sighting, identified.sighting)
        XCTAssertEqual(story.note, identified.note)
        XCTAssertEqual(after.collectionNotes, [discovery])
        await session.close()
    }
}
