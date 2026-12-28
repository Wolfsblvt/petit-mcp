import Foundation
@testable import PlanetCore
import PlanetTools
import XCTest

final class AnswerCardTests: XCTestCase {
    private func sampleShop() throws -> HomeShopReading {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "sample-shop", withExtension: "json", subdirectory: "Fixtures"))
        return try HomeShopJournal.latestDisplay(in: Data(contentsOf: url))
    }

    private let harvest = [HarvestStack(crop: "wheat", quantity: 2), HarvestStack(crop: "sample-turnip", quantity: 8)]

    func testHarvestAnswerCarriesItsCardBesideUnchangedWords() async throws {
        let shop = try sampleShop()
        let board = try XCTUnwrap(shop.board?.observedAt)
        let read = max(shop.observedAt, board)
        let words = shop.harvestAdvice(harvest, at: read).text
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(),
                                                        homeShop: shop, samplePrices: true)
        let reply = try await session.reply("get_home_crop_bids", harvest: harvest)
        await session.close()

        // A model receives these words and nothing from the card.
        XCTAssertTrue(reply.text.hasSuffix(words), reply.text)
        XCTAssertFalse(reply.text.contains("Where to sell"), reply.text)

        XCTAssertEqual(reply.cards.count, 1)
        let card = try XCTUnwrap(reply.cards.first)
        XCTAssertEqual(card.kind, .sale)
        XCTAssertEqual(card.headline, "Check buyer Sample Hill before traveling.")
        XCTAssertEqual(card.figure, "Total: 130 Dough")
        let sold = try XCTUnwrap(card.sections.first { $0.heading == "What to sell" }).rows
        XCTAssertEqual(sold.map(\.value), ["34 Dough", "96 Dough"])
        XCTAssertEqual(sold.map { $0.details.first?.text }, ["At home · 17 Dough each", "Buyer Sample Hill · 12 Dough each"])
        // The two destinations stand side by side. The sentence that compared them is not repeated under them.
        XCTAssertEqual(card.picture, .choice(.init([
            .init("Split · home and Sample Hill", amount: "130 Dough",
                  notes: ["1 stack with the buyer", "1 stack at home"], badge: "Most Dough"),
            // Turnip has no home bid, so home is not "everything" and no difference is claimed.
            .init("At home", amount: "34 Dough", notes: ["1 stack without a home bid", "No trip"]),
        ])))
        XCTAssertNil(card.sections.first { $0.heading == "Compared with" })
        XCTAssertFalse(reply.text.contains("Most Dough"), reply.text)
        XCTAssertEqual(card.actions, [.copyBuyerCode("Sample Hill"), .openMarket])
        XCTAssertEqual(card.evidence.first, AnswerCard.Evidence("Home shop read", shop.observedAt))
        // Sample prices are a fixed moment. They are labelled and never count down.
        XCTAssertEqual(card.summary, ["Sample prices at the time of the reading."])
        XCTAssertNil(card.expires)
    }

    func testSaleCardEndsWithItsPricesAndIsAbsentWithoutAComparison() throws {
        let shop = try sampleShop()
        let read = try XCTUnwrap(shop.board?.observedAt)
        let advice = shop.harvestAdvice(harvest, at: read)
        let card = try XCTUnwrap(advice.card())
        let ends = try XCTUnwrap(advice.harvest).endsAt
        XCTAssertEqual(card.expires, AnswerCard.Expiry("Buyer comparison ends", ends))

        let unpriced = try XCTUnwrap(shop.harvestAdvice(harvest + [.init(crop: "Pear", quantity: 3)], at: read).card())
        XCTAssertEqual(unpriced.figure, "Known subtotal: 130 Dough")
        let pear = try XCTUnwrap(unpriced.sections.first?.rows.last)
        XCTAssertEqual(pear.mark, AnswerCard.Mark.check)
        XCTAssertEqual(pear.value, "No confirmed bid")
        guard case .choice(let partly)? = unpriced.picture else { return XCTFail("\(String(describing: unpriced.picture))") }
        XCTAssertEqual(partly.options.first?.notes.last, "Known subtotal · 1 stack without a bid")

        // After the period ends there is nothing to compare. The words say to refresh and no card pretends otherwise.
        let ended = try XCTUnwrap(shop.endsAt)
        XCTAssertNil(shop.harvestAdvice(harvest, at: ended).card())
    }

    func testBagSaleKeepsItsComparisonAndCountsThroughThePackingReport() async throws {
        let shop = try sampleShop()
        let read = try XCTUnwrap(shop.board?.observedAt)
        let journal = PlayGoalJournal()
        let planet = PlayGoalScope(journalID: UUID(), role: .init(uid: "1", server: "a"))
        _ = try await journal.recordCrop(itemID: "sample-wheat", name: "Wheat", quantity: 6, in: planet, now: read)
        let bag = try await journal.recordCrop(itemID: "sample-turnip", name: "Turnip", quantity: 8, in: planet, now: read)

        let advice = bag.bagSaleAdvice(using: shop, keep: ["sample-wheat": 4], at: read, targetDough: 40)

        // The editable harvest view still reads the full report. Only the card reads the comparison.
        XCTAssertNil(advice.harvest)
        let card = try XCTUnwrap(advice.card())
        XCTAssertEqual(card.actions, [.copyBuyerCode("Sample Garden"), .copyBackupCode("Sample Hill"), .openMarket])
        let details = card.sections.first?.rows.flatMap(\.details) ?? []
        XCTAssertTrue(details.contains { $0.text == "6 in the bag · keeping 4" && $0.counted != nil }, "\(details)")
        XCTAssertTrue(card.evidence.contains { $0.label == "Oldest bag count" && $0.date != nil })
        // Toward a target the two differ in what they reach. The backup buyer and its stacks stay in the rows.
        XCTAssertEqual(card.picture, .choice(.init([
            .init("Buyer Sample Garden", amount: "42 Dough", notes: ["1 stack with the buyer", "2 units sold"],
                  badge: "Reaches 40 Dough"),
            .init("At home", amount: "34 Dough", notes: ["6 Dough short of 40", "1 stack without a home bid", "No trip"]),
        ])))
        let compared = try XCTUnwrap(card.sections.first { $0.heading == "Compared with" }).rows
        XCTAssertEqual(compared.count, 3, "\(compared)")
    }

    private func route(_ buyer: String?, _ dough: Int, away: Int = 0, atHome: Int = 0, unpriced: Int = 0,
                       units: Int = 0) -> HarvestBreakdown.Route {
        .init(buyer: buyer, dough: dough, away: away, atHome: atHome, unpriced: unpriced, units: units)
    }

    func testSaleDestinationsSayTheDifferenceFirst() {
        let trip = HarvestBreakdown.Routes(chosen: route("Sample Hill", 130, away: 1, atHome: 1),
                                           home: route(nil, 114, atHome: 2), buyers: 2, target: nil)
        XCTAssertEqual(trip.choice(boardRead: true, recounts: 0), .init([
            .init("Split · home and Sample Hill", amount: "130 Dough",
                  notes: ["1 stack with the buyer", "1 stack at home"], badge: "Most Dough"),
            .init("Everything at home", amount: "114 Dough", notes: ["16 Dough less", "No trip"]),
        ]))

        // Nothing sells at home: there is no amount to set beside the trip.
        let noHome = HarvestBreakdown.Routes(chosen: route("Sample Hill", 96, away: 1), home: route(nil, 0, unpriced: 1),
                                             buyers: 1, target: nil)
        XCTAssertEqual(noHome.choice(boardRead: true, recounts: 0).options.last,
                       .init("At home", amount: "No home bid", notes: ["No trip"]))

        // Both reach the target. What differs is how much of the bag goes.
        let target = HarvestBreakdown.Routes(chosen: route("Sample Hill", 104, away: 1, units: 8),
                                             home: route(nil, 102, atHome: 1, units: 10), buyers: 1, target: 100)
        XCTAssertEqual(target.choice(boardRead: true, recounts: 0), .init([
            .init("Buyer Sample Hill", amount: "104 Dough", notes: ["1 stack with the buyer", "8 units sold"], badge: "Fewest units"),
            .init("At home", amount: "102 Dough", notes: ["10 units sold · 2 more", "No trip"]),
        ]))
    }

    func testSaleDestinationsStayClearAloneAndWhenATripAddsNothing() {
        // Home bids only: one destination, and nothing is called the better choice.
        let alone = HarvestBreakdown.Routes(chosen: route(nil, 34, atHome: 1), home: nil, buyers: 0, target: nil)
        XCTAssertEqual(alone.choice(boardRead: false, recounts: 0), .init([
            .init("Everything at home", amount: "34 Dough", notes: ["No trip", "Home bids only · no buyers compared"]),
        ]))
        XCTAssertEqual(alone.choice(boardRead: true, recounts: 0).options.first?.notes.last,
                       "No buyer on the crop board bids on these stacks")

        // Buyers were compared and none pays more. The second place says so instead of repeating the amount.
        let equal = HarvestBreakdown.Routes(chosen: route(nil, 114, atHome: 2), home: nil, buyers: 3, target: nil)
        XCTAssertEqual(equal.choice(boardRead: true, recounts: 0), .init([
            .init("Everything at home", amount: "114 Dough", notes: ["No trip"], badge: "No trip needed"),
            .init("With a buyer", amount: "No gain", notes: ["None of the 3 buyers compared pays more for these stacks"]),
        ]))
        let oneBuyer = HarvestBreakdown.Routes(chosen: route(nil, 100, atHome: 1, units: 6), home: nil, buyers: 1, target: 100)
        XCTAssertEqual(oneBuyer.choice(boardRead: true, recounts: 0).options.last?.notes,
                       ["No buyer compared reaches 100 Dough with fewer units"])

        // A count in doubt is said beside the amounts it holds up.
        XCTAssertEqual(equal.choice(boardRead: true, recounts: 1).doubts,
                       ["1 stack needs a recount. These totals assume the old count."])
        XCTAssertEqual(equal.choice(boardRead: true, recounts: 2).doubts,
                       ["2 stacks need a recount. These totals assume the old count."])
    }

    func testSaleFromTheSampleBoardFindsNoGainWhenBuyersMatchHome() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "sample-shop", withExtension: "json", subdirectory: "Fixtures"))
        var packet = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var markets = try XCTUnwrap(packet["markets"] as? [String: Any])
        var list = try XCTUnwrap(markets["crop_list"] as? [String: Any])
        var facts = try XCTUnwrap(list["facts"] as? [String: Any])
        let entries = try XCTUnwrap(facts["entries"] as? [[String: Any]])
        // Both wheat buyers now pay exactly the home price.
        facts["entries"] = entries.map { entry -> [String: Any] in
            var entry = entry
            if entry["id"] as? String == "sample-wheat" { entry["unit_price"] = 17 }
            return entry
        }
        list["facts"] = facts
        markets["crop_list"] = list
        packet["markets"] = markets
        let shop = try HomeShopJournal.latestDisplay(in: JSONSerialization.data(withJSONObject: packet))
        let read = try XCTUnwrap(shop.board?.observedAt)
        let wheat = [HarvestStack(crop: "sample-wheat", quantity: 2)]

        let card = try XCTUnwrap(shop.harvestAdvice(wheat, at: read, exactItemIDs: true).card())
        XCTAssertEqual(card.headline, "Sell the priced stacks at home.")
        XCTAssertEqual(card.picture, .choice(.init([
            .init("Everything at home", amount: "34 Dough", notes: ["No trip"], badge: "No trip needed"),
            .init("With a buyer", amount: "No gain", notes: ["None of the 2 buyers compared pays more for these stacks"]),
        ])))

        // Staying home on purpose compares no buyer, so the card shows one destination.
        let home = try XCTUnwrap(shop.harvestAdvice(wheat, at: read, exactItemIDs: true, travel: .init(homeOnly: true)).card())
        XCTAssertEqual(home.picture, .choice(.init([
            .init("Everything at home", amount: "34 Dough", notes: ["No trip", "Home bids only · no buyers compared"]),
        ])))
        XCTAssertEqual(home.expires?.label, "Home bid ends")
    }

    func testSaleRowAndAmountsSayWhenACountNeedsAnotherLook() throws {
        let shop = try sampleShop()
        let read = try XCTUnwrap(shop.board?.observedAt)
        let priced = shop.harvestAdvice([HarvestStack(crop: "sample-wheat", quantity: 2)], at: read, exactItemIDs: true)
        let counted = MarketAdvice(report: priced.text, including: priced, counts: [
            "sample-wheat": .init(counted: 6, kept: 4, observedAt: read, needsRecount: true),
        ])

        let card = try XCTUnwrap(counted.card())
        let wheat = try XCTUnwrap(card.sections.first?.rows.first)
        // Priced, but covered only if the count still stands.
        XCTAssertEqual(wheat.mark, AnswerCard.Mark.check)
        XCTAssertEqual(wheat.details.map(\.text).suffix(2),
                       ["6 in the bag · keeping 4", "Recount before selling. A recipe or gift may have used some."])
        guard case .choice(let choice)? = card.picture else { return XCTFail("\(String(describing: card.picture))") }
        XCTAssertEqual(choice.doubts, ["1 stack needs a recount. These totals assume the old count."])
        XCTAssertTrue(card.plainText().contains("1 stack needs a recount."), card.plainText())

        let steady = try XCTUnwrap(MarketAdvice(report: priced.text, including: priced, counts: [
            "sample-wheat": .init(counted: 6, kept: 4, observedAt: read),
        ]).card())
        XCTAssertEqual(steady.sections.first?.rows.first?.mark, AnswerCard.Mark.ready)
    }

    func testVisitPlanCardNumbersTheStepsAndAddsUpTheirTimes() async throws {
        let journal = PlayGoalJournal()
        _ = try await journal.save(PlayGoal(title: "Water the orchard", priority: 5, minutes: 5), in: .personal)
        _ = try await journal.save(PlayGoal(title: "Go fishing", minutes: 10), in: .personal)
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal)

        let fits = try await session.reply("plan_play_session", availableMinutes: 20)
        XCTAssertTrue(fits.text.hasPrefix("1. Water the orchard"), fits.text)
        let card = try XCTUnwrap(fits.cards.first)
        XCTAssertEqual(card.kind, .visitPlan)
        XCTAssertEqual(card.headline, "First: Water the orchard")
        XCTAssertEqual(card.figure, "15 of 20 min")
        let steps = try XCTUnwrap(card.sections.first { $0.heading == "Steps" }).rows
        XCTAssertEqual(steps.map(\.title), ["Water the orchard", "Go fishing"])
        XCTAssertEqual(steps.map(\.step), [1, 2])
        XCTAssertEqual(steps.map(\.value), ["5 min", "10 min"])
        XCTAssertEqual(card.actions, [.openPlan])
        XCTAssertNil(card.expires)
        // The bar gets one piece for each timed step, in order, and leaves the rest of the visit open.
        XCTAssertEqual(card.picture, .minutes(.init(available: 20, steps: [5, 10])))
        XCTAssertTrue(card.plainText().contains("15 of 20 min\n5 min free"), card.plainText())
        XCTAssertFalse(card.plainText().contains("min left"), card.plainText())

        // A goal that does not fit is named as a caution, not dropped.
        let tight = try await session.reply("plan_play_session", availableMinutes: 7)
        let short = try XCTUnwrap(tight.cards.first)
        XCTAssertEqual(short.figure, "5 of 7 min")
        XCTAssertEqual(short.picture, .minutes(.init(available: 7, steps: [5])))
        XCTAssertTrue(short.cautions.contains { $0.hasPrefix("Outside this budget: Go fishing") }, "\(short.cautions)")
        await session.close()
    }

    func testVisitMinutesNeverGiveAnUntimedStepAShare() {
        // The third step has no time. It counts toward nothing and is named in words.
        let visit = AnswerCard.Minutes(available: 20, steps: [5, 10, nil])
        XCTAssertEqual(visit.planned, 15)
        XCTAssertEqual(visit.balance, "5 min free")
        XCTAssertEqual(visit.untimedNote, "1 step has no time estimate")
        XCTAssertEqual(AnswerCard.Picture.minutes(visit).lines, ["5 min free", "1 step has no time estimate"])

        XCTAssertEqual(AnswerCard.Minutes(available: 10, steps: [8, 5]).balance, "3 min over")
        XCTAssertEqual(AnswerCard.Minutes(available: 15, steps: [5, 10]).balance, "0 min free")
        XCTAssertNil(AnswerCard.Minutes(available: 15, steps: [5, 10]).untimedNote)

        // Without a budget there is nothing to measure against. Steps without a time are still said.
        let open = AnswerCard.Minutes(available: nil, steps: [nil, 5, nil])
        XCTAssertNil(open.balance)
        XCTAssertEqual(open.untimedNote, "2 steps have no time estimate")
    }

    func testCardLinesLeaveOutCatalogueIDsAndReadTimesAsDates() {
        let line = "1 × Shared Button [material.3] · counted 2026-03-08T09:00:00Z · goal [2F1C0A52-7B1E-4C55-9E0B-6A4D1F6E2B10]"
        XCTAssertEqual(AnswerCard.reading(line) { "day \(Int($0.timeIntervalSince1970) / 86_400)" },
                       "1 × Shared Button · counted day 20520 · goal")
        // A player's own brackets stay.
        XCTAssertEqual(AnswerCard.reading("Buy chairs [blue]") { _ in "" }, "Buy chairs [blue]")
    }

    func testCardSurvivesItsDeviceTransportAndReadsAsWords() throws {
        let counted = Date(timeIntervalSince1970: 1_797_163_200)
        let goal = UUID()
        let card = AnswerCard(
            kind: .recipe, eyebrow: "Bag check", headline: "Check the ingredients for 1 × Sample Tart before selling.",
            figure: "Enough for 0",
            picture: .choice(.init([.init("Everything at home", amount: "34 Dough", notes: ["No trip"])],
                                   doubts: ["1 stack needs a recount."])),
            sections: [.init("Ingredients", rows: [
                .init("Fruit", mark: .short, value: "0 of 2", details: [.init("Still need 2.")]),
                .init("Pear", mark: .ready, value: "2 of 2", details: [.init("Keep 2 × Pear · 2 counted · player count", counted: counted)]),
            ]), .init("Nothing here", rows: [])],
            evidence: [.init("Roster", nil), .init("Oldest count used", counted)],
            expires: AnswerCard.Expiry("Home bid ends", counted.addingTimeInterval(3600)),
            actions: [.checkGoalBag(goal), .copyBuyerCode("Sample Hill")])

        XCTAssertEqual(card.sections.count, 1)
        XCTAssertEqual(AnswerCard.decoded(try XCTUnwrap(AnswerCard.encoded([card]))), [card])
        XCTAssertNil(AnswerCard.encoded([]))
        XCTAssertEqual(AnswerCard.decoded("Fruit: 0 of 2 allocated."), [])

        // Unknown stays unknown and old stays dated when the card is copied or saved.
        let words = card.plainText()
        XCTAssertTrue(words.contains("Fruit · 0 of 2 · missing"), words)
        XCTAssertTrue(words.contains("counted " + counted.ISO8601Format()), words)
        XCTAssertTrue(words.contains("Roster · date unknown"), words)
        XCTAssertTrue(words.hasPrefix("Check the ingredients for 1 × Sample Tart before selling.\nEnough for 0\n"
                                      + "Everything at home · 34 Dough · No trip\n1 stack needs a recount.\n"), words)

        // A card saved before pictures existed still opens.
        let older = #"[{"kind":"visitPlan","eyebrow":"This visit","headline":"First: Water the orchard","summary":[],"sections":[],"cautions":[],"evidence":[],"actions":[]}]"#
        XCTAssertEqual(AnswerCard.decoded(older), [AnswerCard(kind: .visitPlan, eyebrow: "This visit", headline: "First: Water the orchard")])
    }
}
