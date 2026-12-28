import Foundation
import PlanetCore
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
        XCTAssertNotNil(card.sections.first { $0.heading == "Compared with" })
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

        // A goal that does not fit is named as a caution, not dropped.
        let tight = try await session.reply("plan_play_session", availableMinutes: 7)
        let short = try XCTUnwrap(tight.cards.first)
        XCTAssertEqual(short.figure, "5 of 7 min")
        XCTAssertTrue(short.cautions.contains { $0.hasPrefix("Outside this budget: Go fishing") }, "\(short.cautions)")
        await session.close()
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
        XCTAssertTrue(words.hasPrefix("Check the ingredients for 1 × Sample Tart before selling.\nEnough for 0"), words)
    }
}
