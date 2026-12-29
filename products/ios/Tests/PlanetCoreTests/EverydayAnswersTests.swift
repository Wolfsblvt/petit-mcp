import Foundation
@testable import PlanetCore
@testable import PlanetTools
import MCP
import XCTest

/// Visit notes, saved batches and the reward preference stay with the plan that owns them.
final class EverydayAnswersTests: XCTestCase {
    private let role = PlanetReading.Role(uid: "123", server: "fixture")

    func testNamedVisitsCountAndLinkOnlyRecallablePagesFromTheTwoBooks() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let other = PlayGoalScope(journalID: UUID(), role: .init(uid: "456", server: "fixture"))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let goals = PlayGoalJournal()
        let start = Date(timeIntervalSince1970: 1_767_225_600)
        func save(_ title: String, _ words: String, in bookScope: PlayGoalScope, day: Int,
                  recall: Bool = true, place: String? = nil) async throws -> MemoryPage {
            try await book.save(id: UUID(), in: bookScope, title: title, playerText: words,
                                happenedAt: start.addingTimeInterval(Double(day) * 86_400), allowsRecall: recall, place: place)
        }
        _ = try await save("Old tea", "Vale visited.", in: .personal, day: 1)
        let dated = try await save("Hat", "Vale liked the hat.", in: scope, day: 2)
        _ = try await book.revise(dated, in: scope, correction: "Vale actually liked the kettle.", allowsRecall: true)
        let long = try await save("Vale’s hat", String(repeating: "windy day ", count: 40) + "TRUNCATED_END",
                                  in: scope, day: 3)
        let personal = try await save("Tea", "We shared pears.", in: .personal, day: 4, place: "Vale’s porch")
        _ = try await save("Valentine", "A holiday.", in: scope, day: 5)
        _ = try await save("Private page", "Vale private.", in: .personal, day: 6, recall: false)
        _ = try await save("Other planet", "Vale overseas.", in: other, day: 7)
        _ = try await save("Lanterns", "今日はグレンと散歩した", in: scope, day: 8)
        try await goals.setVisitNote("Brought a pear.", name: "Vale", in: scope)

        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: goals, memories: book)
        let tools = try await session.catalogue()
        let query = #"{"name":" VALE "}"#
        let reply = try await tools.reply("list_neighbor_visits", argumentsJSON: query)
        XCTAssertTrue(reply.text.contains("Matching journal pages: 4"), reply.text)
        XCTAssertTrue(reply.text.contains("Vale actually liked the kettle.") && reply.text.contains("Brought a pear."), reply.text)
        XCTAssertTrue(reply.text.contains("…"), reply.text)
        for excluded in ["Vale liked the hat.", "Old tea", "TRUNCATED_END", "Private page", "Other planet", "Valentine"] {
            XCTAssertFalse(reply.text.contains(excluded), reply.text)
        }
        XCTAssertEqual(reply.journalPageLinks.map(\.pageID), [personal.id, long.id, dated.id])
        XCTAssertEqual(reply.journalPageLinks.map(\.scope), [.personal, scope, scope])
        let excerpt = try XCTUnwrap(OnDeviceChatContext.excerpt(of: reply.text, operation: reply.operation, allowance: 225))
        XCTAssertLessThanOrEqual(OnDeviceChatContext.estimatedTokens(excerpt), 225)
        XCTAssertTrue(excerpt.contains("Matching journal pages: 4") && excerpt.contains("We shared pears."), excerpt)
        let zero = try await tools.reply("list_neighbor_visits", argumentsJSON: #"{"name":"Fern"}"#)
        XCTAssertTrue(zero.text.contains("Matching journal pages: 0"), zero.text)
        let japanese = try await tools.reply("list_neighbor_visits", argumentsJSON: #"{"name":"グレン"}"#)
        XCTAssertTrue(japanese.text.contains("Matching journal pages: 1"), japanese.text)
        for args in ["{}", #"{"name":"Vale","offset":1}"#] {
            let visits = try await tools.reply("list_neighbor_visits", argumentsJSON: args)
            XCTAssertTrue(visits.journalPageLinks.isEmpty)
            XCTAssertFalse(visits.text.contains("Matching journal pages"))
        }
        await session.close()

        let noRecall = try await LocalPlanetSession.open(in: scope, readings: [], goals: goals, pageWriter: book)
        let restricted = try await noRecall.catalogue().reply("list_neighbor_visits", argumentsJSON: query)
        XCTAssertTrue(restricted.journalPageLinks.isEmpty)
        XCTAssertFalse(restricted.text.contains("Matching journal pages"))
        await noRecall.close()
    }

    func testGuideCurrencyDetectionRequiresOneCurrencyAndASpendingQuestion() {
        XCTAssertEqual(ShoppingLookup.spendingCurrency(in: "Wofür kann ich Omni-Gutscheine ausgeben?"), "Omni-Voucher")
        XCTAssertEqual(ShoppingLookup.spendingCurrency(in: "Giftarium"), "Omni-Voucher")
        XCTAssertEqual(ShoppingLookup.spendingCurrency(in: "What do bazaar jellies buy?"), "Bazaar Jelly")
        XCTAssertEqual(ShoppingLookup.spendingCurrency(in: "Outfit token prices"), "Neighbor Outfit Token")
        for query in ["How do I earn Footprints?", "How do I get Omni-Vouchers?", "Spend Omni-Vouchers or Footprints"] {
            XCTAssertNil(ShoppingLookup.spendingCurrency(in: query), query)
        }
    }

    func testVisitNoteStaysWithTodaysVisitAndSproutCanReadItLater() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let card = PlanetReading(role: role, source: "Fixture", observedAt: .now, counters: [:],
                                 roster: .init(names: ["Heyu", "Vale"], unnamedCount: 0))
        let session = try await LocalPlanetSession.open(in: scope, readings: [card], goals: journal)
        let tools = try await session.catalogue()
        XCTAssertTrue(tools.contains("list_neighbor_visits"))

        let empty = try await tools.perform("list_neighbor_visits", argumentsJSON: "{}")
        XCTAssertEqual(empty, "No visits recorded on this planet.")
        let noted = try await tools.perform("set_neighbor_visited",
            argumentsJSON: #"{"name":"heyu","visited":true,"note":"  Asked about the blue kettle.  "}"#)
        XCTAssertTrue(noted.contains("Visit recorded for Heyu today. Your note: Asked about the blue kettle."), noted)
        let kept = try await tools.perform("set_neighbor_visited", argumentsJSON: #"{"name":"Heyu","visited":true}"#)
        XCTAssertTrue(kept.contains("Visit recorded for Heyu today."), kept)
        var plan = try await journal.read(scope)
        XCTAssertEqual(plan.visits.map(\.note), ["Asked about the blue kettle."])

        let vale = try await tools.perform("set_neighbor_visited", argumentsJSON: #"{"name":"Vale","visited":true}"#)
        XCTAssertEqual(vale, "Visit recorded for Vale today.")
        plan = try await journal.read(scope)
        XCTAssertEqual(Set(plan.visits.map(\.name)), ["Heyu", "Vale"], vale)
        let listed = try await tools.perform("list_neighbor_visits", argumentsJSON: "{}")
        XCTAssertTrue(listed.hasPrefix("Your visit journal · player reports on this device"), listed)
        XCTAssertTrue(listed.contains("Heyu · ") && listed.contains(" · Your note: Asked about the blue kettle."), listed)
        XCTAssertTrue(listed.contains("Vale · ") && listed.contains(" · no note"), listed)
        let one = try await tools.perform("list_neighbor_visits", argumentsJSON: #"{"name":"VALE"}"#)
        XCTAssertFalse(one.contains("Heyu"), one)
        let page = try LocalPlanetSession.visitNotes(["offset": .int(0)], plan: plan, pageSize: 1)
        XCTAssertTrue(page.contains("Next offset: 1."), page)

        let round = try XCTUnwrap(NeighborRound(card: card, reports: plan.visits, goals: plan.goals))
        XCTAssertEqual(round.stops.first { $0.name == "Heyu" }?.lastNote?.note, "Asked about the blue kettle.")

        let cleared = try await tools.perform("set_neighbor_visited", argumentsJSON: #"{"name":"Heyu","visited":true,"note":""}"#)
        XCTAssertTrue(cleared.contains("No note kept."), cleared)
        plan = try await journal.read(scope)
        XCTAssertEqual(plan.visits.filter { $0.name == "Heyu" }.count, 1)
        XCTAssertNil(plan.visits.first { $0.name == "Heyu" }?.note)

        _ = try await tools.perform("set_neighbor_visited", argumentsJSON: #"{"name":"Heyu","visited":true,"note":"Second thought."}"#)
        let undone = try await tools.perform("set_neighbor_visited", argumentsJSON: #"{"name":"Heyu","visited":false}"#)
        XCTAssertTrue(undone.contains("Cleared today’s visit report and its note for Heyu."), undone)
        plan = try await journal.read(scope)
        XCTAssertFalse(plan.visits.contains { $0.name == "Heyu" })

        let long = String(repeating: "a", count: ReportedVisit.noteLimit + 1)
        for invalid in [#"{"name":"Heyu","visited":false,"note":"Too late"}"#,
                        #"{"name":"Heyu","visited":true,"note":"\#(long)"}"#] {
            do {
                _ = try await tools.perform("set_neighbor_visited", argumentsJSON: invalid)
                XCTFail("Accepted \(invalid.prefix(60))")
            } catch {}
        }
        await session.close()
    }

    func testYesterdayAndAnExactVisitDoNotReplaceTodayOrInventAnHour() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let card = PlanetReading(role: role, source: "Fixture", observedAt: .now, counters: [:],
                                 roster: .init(names: ["Tika"], unnamedCount: 0))
        let session = try await LocalPlanetSession.open(in: scope, readings: [card], goals: journal)
        let tools = try await session.catalogue()
        let yesterday = try await tools.perform("set_neighbor_visited", argumentsJSON:
            #"{"name":"Tika","visited":true,"visited_on":"yesterday","note":"Brought a book"}"#)
        XCTAssertTrue(yesterday.contains("time unknown"), yesterday)
        let plan = try await journal.read(scope)
        XCTAssertEqual(plan.visits.count, 1)
        XCTAssertFalse(Calendar.current.isDateInToday(try XCTUnwrap(plan.visits.first?.reportedAt)))
        _ = try await tools.perform("set_neighbor_visited", argumentsJSON:
            #"{"name":"Tika","visited":true,"visited_at":"2025-01-03T08:00:00Z"}"#)
        let list = try await tools.perform("list_neighbor_visits", argumentsJSON: "{}")
        XCTAssertTrue(list.contains("Brought a book") && list.contains("2025-01-03T08:00:00Z"), list)
        let backup = try await journal.exportPlan(in: scope)
        let preview = try await journal.previewPlan(backup, in: scope)
        XCTAssertEqual(preview.incoming.visits.count, 2)
        _ = try await tools.perform("set_neighbor_visited", argumentsJSON:
            #"{"name":"Tika","visited":false,"visited_on":"yesterday"}"#)
        let remaining = try await journal.read(scope)
        XCTAssertEqual(remaining.visits.count, 1)
        XCTAssertNil(remaining.visits.first?.day)
        await session.close()
    }

    func testVisitNotesTravelInThePortableFile() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let visitedAt = Date(timeIntervalSince1970: 1_772_000_000)
        try await journal.setVisitNote("Brought spare seeds.", name: "Cove", in: scope, now: visitedAt)
        let exported = try await journal.exportPortablePlayer(in: scope)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: exported.data) as? [String: Any])
        let rows = try XCTUnwrap(object["neighbor_visits"] as? [[String: Any]])
        XCTAssertEqual(rows.first?["note"] as? String, "Brought spare seeds.")

        let destination = PlayGoalScope(journalID: UUID(), role: role)
        let received = PlayGoalJournal()
        let preview = try await received.previewPortablePlayer(exported.data, in: destination)
        XCTAssertEqual(preview.plan.incoming.visits.map(\.note), ["Brought spare seeds."])
        let restored = try await received.restore(preview.plan)
        XCTAssertEqual(restored.visits.first?.note, "Brought spare seeds.")

        var changed = object
        var row = try XCTUnwrap(rows.first)
        row["note"] = "A different memory."
        changed["neighbor_visits"] = [row]
        let conflict = try await received.previewPortablePlayer(JSONSerialization.data(withJSONObject: changed), in: destination)
        XCTAssertTrue(conflict.skipped.contains { $0.contains("a different note is saved for that instant") }, "\(conflict.skipped)")
        XCTAssertEqual(conflict.plan.incoming.visits.map(\.note), ["Brought spare seeds."])
    }

    func testBatchesNotesAndRewardPreferenceNeedTheNewPlanFormat() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let plain = try await journal.exportPlan(in: scope)
        let plainObject = try XCTUnwrap(JSONSerialization.jsonObject(with: plain) as? [String: Any])
        XCTAssertEqual(plainObject["format"] as? String, "petit-play-plan-v1")

        let recipe = try JSONDecoder().decode(RecipeGuide.Recipe.self, from: Data(#"{"id":"recipe.52","slug":"stool","name":{"eng":"Stool"},"materials":[{"qty":2,"item":{"id":"material.10","name":{"eng":"Fixture wood"}}}]}"#.utf8))
        let goal = try await journal.change(.save, title: "Craft Stool", recipe: SavedRecipe(recipe), crafts: 3, in: scope)
        XCTAssertEqual(goal.batchSize, 3)
        try await journal.setVisitNote("Liked the lanterns.", name: "Cove", in: scope)
        try await journal.changePreferences(in: scope) { $0.prioritizeReward = true }

        let backup = try await journal.exportPlan(in: scope)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: backup) as? [String: Any])
        XCTAssertEqual(object["format"] as? String, "petit-play-plan-v8")
        let received = PlayGoalJournal()
        let destination = PlayGoalScope(journalID: UUID(), role: role)
        let restored = try await received.restore(received.previewPlan(backup, in: destination))
        XCTAssertEqual(restored.goals.first?.batchSize, 3)
        XCTAssertEqual(restored.visits.first?.note, "Liked the lanterns.")
        XCTAssertEqual(restored.preferences.prioritizeReward, true)

        object["format"] = "petit-play-plan-v7"
        do {
            _ = try await received.previewPlan(JSONSerialization.data(withJSONObject: object), in: destination)
            XCTFail("An older backup cannot declare saved batches, visit notes or reward priority.")
        } catch PlayPlanFileError.unreadable {}

        // A one-craft goal keeps the older encoding, so unchanged plans still open in older app versions.
        _ = try await journal.change(.save, title: "Craft Stool", id: goal.id, crafts: 1, in: scope)
        try await journal.setVisitNote("", name: "Cove", in: scope)
        try await journal.changePreferences(in: scope) { $0.prioritizeReward = nil }
        let older = try await journal.exportPlan(in: scope)
        let olderObject = try XCTUnwrap(JSONSerialization.jsonObject(with: older) as? [String: Any])
        XCTAssertNotEqual(olderObject["format"] as? String, "petit-play-plan-v8")
    }

    func testPersonalPlanKeepsNoRewardPreferenceOrBatchWithoutRecipe() async throws {
        let journal = PlayGoalJournal()
        let idea = try await journal.change(.save, title: "Tidy the porch", in: .personal)
        do {
            _ = try await journal.change(.save, title: "Tidy the porch", id: idea.id, crafts: 2, in: .personal)
            XCTFail("A goal without a recipe has no batch")
        } catch PlayGoalJournal.InputError.invalidGoal {}
        do {
            _ = try await journal.setVisitNote("Hello", name: "Cove", in: .personal)
            XCTFail("Visits belong to a planet")
        } catch PlayGoalJournal.InputError.invalidVisit {}
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal)
        let tools = try await session.catalogue()
        do {
            _ = try await tools.perform("update_play_preferences", argumentsJSON: #"{"prioritize_reward":true}"#)
            XCTFail("A personal plan has no Omnidex rewards")
        } catch {}
        await session.close()
    }

    func testGuideSearchKeepsNamesAndCountsOnThePhone() {
        XCTAssertEqual(CatalogueReader.publicGuideTopic("How do I get bond faster with Rosalind? I gave her 7 pears for her birthday"),
                       "how do i get bond faster with i for birthday")
        XCTAssertEqual(CatalogueReader.publicGuideTopic("Where do I get wood quickly?"), "where do i get wood quickly")
        XCTAssertEqual(CatalogueReader.publicGuideTopic("Wie bekomme ich mehr Moneten für Rosalind?"), "how to earn Dough")
        XCTAssertEqual(CatalogueReader.publicGuideTopic("How much Dough does the next house upgrade cost?"),
                       "how much dough does the next house upgrade cost")
        XCTAssertEqual(CatalogueReader.publicGuideTopic("How do I get luxury furniture?"), "how do i get furniture")
        XCTAssertEqual(CatalogueReader.publicGuideTopic("Làm sao để có thêm Xu?"), "how to earn Dough")
        XCTAssertEqual(CatalogueReader.publicGuideTopic("もっとコインがほしい"), "how to earn Dough")
        XCTAssertNil(CatalogueReader.publicGuideTopic("What did Rosalind say?"))
    }

    func testOnlyReadsMayRunAgainForThePlayersLanguage() async throws {
        let role = PlanetReading.Role(uid: "1", server: "fixture")
        let session = try await LocalPlanetSession.open(in: PlayGoalScope(journalID: UUID(), role: role), readings: [],
                                                        goals: PlayGoalJournal())
        let catalogue = try await session.catalogue()
        for name in LocalPlanetSession.playerWordedReads where catalogue.contains(name) {
            XCTAssertTrue(catalogue.isReadOnly(name), "\(name) could write twice")
        }
        for name in LocalPlanetSession.playerWordedChanges where catalogue.contains(name) {
            XCTAssertFalse(catalogue.isReadOnly(name), name)
        }
        XCTAssertTrue(LocalPlanetSession.playerWordedReads.isDisjoint(with: LocalPlanetSession.playerWordedChanges))
        await session.close()
    }
}
