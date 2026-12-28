import Foundation
@testable import PlanetCore
import PlanetTools
import XCTest

final class CollectionNoteTests: XCTestCase {
    func testRecipeBookDatedMarksAndPlanTransfer() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "1", server: "fixture"))
        let other = PlayGoalScope(journalID: UUID(), role: .init(uid: "2", server: "fixture"))
        let journal = PlayGoalJournal()
        func row(_ mark: RecipeBookEntry.Mark, _ date: String) -> RecipeBookEntry {
            RecipeBookEntry(uid: "1", server: "fixture", recipeID: "recipe.1", name: "Pear Tart", mark: mark, observedAt: date)
        }
        let latest = row(.locked, "2026-12-20T11:00:00+01:00")
        let older = row(.learned, "2026-12-20T09:00:00Z")
        let conflict = row(.learned, "2026-12-20T10:00:00Z")
        _ = try await journal.recordCollection("Pear Tart", category: .dishes, state: .wanted, note: "Oven", replacing: nil, in: scope)
        _ = try await journal.recordRecipeBook([latest], in: scope)
        let ignored = try await journal.recordRecipeBook([older], in: scope)
        XCTAssertEqual(ignored, 0)
        do {
            _ = try await journal.recordRecipeBook([conflict], in: scope)
            XCTFail("Expected confirmation")
        } catch PlayGoalJournal.InputError.conflictingRecipeBook {}
        let plan = try await journal.read(scope)
        XCTAssertEqual(plan.recipeBookEntries, [latest])
        XCTAssertEqual(plan.collectionNotes.first?.state, .wanted)
        let isolated = try await journal.read(other)
        XCTAssertTrue(isolated.recipeBookEntries.isEmpty)
        let data = try await journal.exportPlan(in: scope)
        let restore = try await PlayGoalJournal().previewPlan(data, in: scope)
        XCTAssertEqual(restore.incoming.recipeBookEntries, [latest])
        _ = try await journal.recordRecipeBook([conflict], in: scope, confirmConflict: true)
        try await journal.removeRecipeBook(conflict, in: scope)
        let removed = try await journal.read(scope)
        XCTAssertTrue(removed.recipeBookEntries.isEmpty)
        XCTAssertEqual(removed.collectionNotes, plan.collectionNotes)
    }

    func testRecipeBookToolsUseSelectedPlanet() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "1", server: "fixture"))
        let journal = PlayGoalJournal()
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal)
        let tools = try await session.catalogue()
        let row = #"{"entries":[{"uid":"1","server":"fixture","recipe_id":"recipe.1","name":"Pear Tart","mark":"locked","observed_at":"2026-12-20T10:00:00Z"}]}"#
        _ = try await tools.perform("record_recipe_book", argumentsJSON: row)
        let locked = try await tools.perform("list_recipe_book", argumentsJSON: #"{"uid":"1","server":"fixture","mark":"locked"}"#)
        XCTAssertTrue(locked.contains("Pear Tart"))
        let learned = try await tools.perform("list_recipe_book", argumentsJSON: #"{"uid":"1","server":"fixture","mark":"learned"}"#)
        XCTAssertFalse(learned.contains("Pear Tart"))
        await session.close()
    }

    func testFutureRecipeBookBatchDoesNotSaveAndToolExplainsClock() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "1", server: "fixture"))
        let journal = PlayGoalJournal()
        let future = Date.now.addingTimeInterval(3600).ISO8601Format()
        let valid = RecipeBookEntry(uid: "1", server: "fixture", recipeID: "recipe.1", name: "Tart", mark: .learned,
                                    observedAt: "2026-01-01T10:00:00Z")
        let invalid = RecipeBookEntry(uid: "1", server: "fixture", recipeID: "recipe.2", name: "Loaf", mark: .locked,
                                      observedAt: future)
        do {
            _ = try await journal.recordRecipeBook([valid, invalid], in: scope, confirmConflict: true)
            XCTFail("Expected future date refusal")
        } catch PlayGoalJournal.InputError.futureRecipeBook {}
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal)
        let tools = try await session.catalogue()
        let packet = ["entries": [valid, invalid]]
        let reply = try await tools.perform("record_recipe_book", argumentsJSON:
            String(decoding: try JSONEncoder().encode(packet), as: UTF8.self))
        XCTAssertTrue(reply.contains("two minutes"), reply)
        XCTAssertTrue(reply.contains("Nothing saved"), reply)
        let plan = try await journal.read(scope)
        XCTAssertTrue(plan.recipeBookEntries.isEmpty)
        await session.close()
    }
    func testReviewedRecipeScreenshotKeepsCaptureTimeAndExistingWantedClue() async throws {
        let guide = DishGuide(dishes: [
            .init(id: "recipe.1", name: "Pear Tart", slug: "pear-tart", level: 2, cookware: "Oven"),
            .init(id: "recipe.2", name: "Soup", slug: "soup", level: 2, cookware: "Pot"),
            .init(id: "recipe.3", name: "Soup", slug: "other-soup", level: 3, cookware: "Pot"),
            .init(id: "recipe.4", name: "Tea", slug: "tea", level: 1, cookware: nil)
        ])
        let reading = ScreenshotText(lines: ["Cooking book", "Pear  Tart", "Soup", "Unknown Card", "TEA", "TeA"])
        XCTAssertEqual(reading.suggestedSubject, .cookingBook)
        let matched = guide.recipeBookMatches(reading.snippets)
        XCTAssertEqual(matched.map(\.id), ["recipe.1", "recipe.4"])

        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "1", server: "fixture"))
        let other = PlayGoalScope(journalID: UUID(), role: .init(uid: "2", server: "fixture"))
        let journal = PlayGoalJournal()
        _ = try await journal.recordCollection("Pear Tart", category: .dishes, state: .wanted,
                                               note: "Check the oven", replacing: nil, in: scope)
        let captured = Date(timeIntervalSince1970: 1_767_225_600)
        let selected = Array(matched.prefix(1))
        let saved = try await journal.confirmLearnedDishes(selected, capturedAt: captured, in: scope)
        let repeated = try await journal.confirmLearnedDishes(selected, capturedAt: nil, in: scope)
        XCTAssertEqual(saved, 1)
        XCTAssertEqual(repeated, 0)
        let plan = try await journal.read(scope)
        let entry = try XCTUnwrap(plan.collectionNotes.first)
        XCTAssertEqual(entry.state, .discovered)
        XCTAssertEqual(entry.note, "Check the oven")
        XCTAssertEqual(entry.screenshotCapturedAt, captured)
        XCTAssertEqual(plan.collectionNotes.count, 1)
        let otherPlan = try await journal.read(other)
        XCTAssertTrue(otherPlan.collectionNotes.isEmpty)
        let roundTrip = try JSONDecoder().decode(CollectionNote.self, from: JSONEncoder().encode(entry))
        XCTAssertEqual(roundTrip, entry)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal)
        let tools = try await session.catalogue()
        let result = try await tools.perform("list_collection_entries", argumentsJSON: #"{"category":"dishes","state":"discovered"}"#)
        XCTAssertTrue(result.contains("Pear Tart"))
        XCTAssertTrue(result.contains(captured.ISO8601Format()))
        XCTAssertFalse(result.contains("Tea"))
        await session.close()
    }

    func testWantedSuggestionUsesPlayerNamesAndLeavesTheCardAlone() async throws {
        let role = PlanetReading.Role(uid: "1", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let card = PlanetReading(role: role, source: "Fixture", observedAt: .now, counters: [
            "omnidex.categories.dishes.collected": 4, "omnidex.categories.dishes.total": 5])
        let journal = PlayGoalJournal()
        let session = try await LocalPlanetSession.open(in: scope, readings: [card], goals: journal)
        let tools = try await session.catalogue()
        let original = try await session.answer("get_collection_progress")
        let empty = try await session.answer("list_collection_entries")
        XCTAssertTrue(empty.contains("No collection notes"))
        let dish = #"{"category":"dishes","state":"wanted","name":"Pear tart","note":"Use the oven"}"#
        let first = try await tools.perform("record_collection_entry", argumentsJSON: dish)
        let retry = try await tools.perform("record_collection_entry", argumentsJSON: dish)
        XCTAssertEqual(first, retry)
        _ = try await tools.perform("record_collection_entry", argumentsJSON:
            #"{"category":"creatures","state":"wanted","name":"Blue fin"}"#)
        let advice = try await session.answer("plan_play_session")
        XCTAssertTrue(advice.contains("Look for Pear tart"))
        XCTAssertTrue(advice.contains("Use the oven"))
        _ = try await tools.perform("record_collection_entry", argumentsJSON:
            #"{"category":"dishes","state":"discovered","name":" PEAR TART "}"#)
        let next = try await session.answer("plan_play_session")
        XCTAssertTrue(next.contains("Look for Blue fin"))
        XCTAssertFalse(next.contains("Pear tart"))
        let list = try await session.answer("list_collection_entries")
        XCTAssertTrue(list.contains("Pear tart · Dishes · discovered"))
        XCTAssertTrue(list.contains("Use the oven"))
        for phrase in [" OVEN ", "tart", "dishes"] {
            let result = try await tools.perform("list_collection_entries", argumentsJSON:
                #"{"query":"\#(phrase)","since":"2000-01-01T04:00:00+04:00"}"#)
            XCTAssertTrue(result.contains("Pear tart · Dishes · discovered"), result)
            XCTAssertFalse(result.contains("Blue fin"), result)
        }
        let wanted = try await tools.perform("list_collection_entries", argumentsJSON:
            #"{"query":"oven","state":"wanted"}"#)
        XCTAssertTrue(wanted.contains("No matching reports"), wanted)
        let current = try await tools.perform("list_collection_entries", argumentsJSON:
            #"{"state":"discovered","category":"dishes","since":"2000-01-01T04:00:00+04:00"}"#)
        XCTAssertTrue(current.contains("Pear tart · Dishes · discovered"), current)
        XCTAssertFalse(current.contains("Blue fin"), current)
        let former = try await tools.perform("list_collection_entries", argumentsJSON:
            #"{"state":"wanted","category":"dishes"}"#)
        XCTAssertTrue(former.contains("No matching reports"), former)
        let future = try await session.answer("list_collection_entries", since: "2100-01-01T00:00:00Z")
        XCTAssertTrue(future.contains("No matching reports"), future)
        for invalid in [#"{"since":"tomorrow"}"#, #"{"state":"owned"}"#, #"{"category":"fish"}"#,
                        #"{"query":"  "}"#, #"{"query":7}"#, #"{"offset":-1}"#, #"{"limit":0}"#, #"{"limit":"5"}"#] {
            do {
                _ = try await tools.perform("list_collection_entries", argumentsJSON: invalid)
                XCTFail("Accepted \(invalid)")
            } catch {}
        }
        let after = try await session.answer("get_collection_progress")
        XCTAssertEqual(after, original)
        await session.close()

        let device = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal)
        let personal = try await device.catalogue()
        XCTAssertFalse(personal.contains("list_collection_entries"))
        XCTAssertFalse(personal.contains("record_collection_entry"))
        XCTAssertFalse(personal.contains("add_collection_names"))
        await device.close()
    }

    func testDiscoveryMovesToTheNextWantAndRejectsAnOutdatedCorrection() async throws {
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "1", server: "fixture"))
        let plant = try await journal.recordCollection("Mint", category: .plants, state: .wanted,
                                                      note: "Check the path", replacing: nil, in: scope)
        let plan = try await journal.read(scope)
        XCTAssertEqual(plan.nextWanted(for: nil), plant)
        XCTAssertTrue(LocalPlanetSession.firstMoves(plan: plan, agenda: plan.agenda(), progress: nil,
                                                    interactiveRows: true).isEmpty)
        let dish = try await journal.recordCollection("Tart", category: .dishes, state: .wanted, replacing: nil, in: scope)
        let focus = CollectionVisit(category: "plants", collected: 2, total: 3, source: "Fixture", observedAt: .now)
        let before = try await journal.read(scope)
        XCTAssertEqual(before.nextWanted(for: focus), plant)
        let found = try await journal.recordCollection(plant.name, category: plant.category, state: .discovered,
                                                      replacing: plant, in: scope)
        let after = try await journal.read(scope)
        XCTAssertEqual(after.nextWanted(for: focus), dish)
        XCTAssertEqual(found.note, plant.note)
        let newer = try await journal.recordCollection(plant.name, category: plant.category, state: .discovered,
                                                      note: "Beside the bridge", replacing: found, in: scope)
        do {
            try await journal.recordCollection(plant.name, category: plant.category, state: .wanted,
                                               replacing: found, in: scope)
            XCTFail("An old suggestion overwrote a newer report")
        } catch PlayGoalJournal.InputError.invalidCollectionNote {}
        let current = try await journal.read(scope)
        XCTAssertEqual(current.collectionEntry(named: plant.name, category: plant.category), newer)
    }

    func testChatAddsOnlyNewNamesAndReturnsTheCategoryForTheNextVisit() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "3", server: "fixture"))
        let journal = PlayGoalJournal()
        let fish = try await journal.recordCollection("Blue fin", category: .creatures, state: .discovered,
                                                      note: "At the bridge", replacing: nil, in: scope)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal)
        let tools = try await session.catalogue()
        let name = "add_collection_names"
        XCTAssertTrue(tools.contains(name))
        let input = #"{"category":"creatures","names":["Gold beetle","Blue fin","gold beetle","Pond snail"],"state":"wanted"}"#
        let reply = try await tools.reply(name, argumentsJSON: input)
        XCTAssertEqual(reply.collection, .creatures)
        XCTAssertTrue(reply.text.contains("Added as wanted · Gold beetle, Pond snail"), reply.text)
        XCTAssertTrue(reply.text.contains("Kept discovered · Blue fin"), reply.text)
        let before = try await journal.read(scope)
        XCTAssertEqual(before.collectionNotes.last, fish)
        XCTAssertEqual(before.nextWanted(for: nil)?.name, "Gold beetle")
        let visit = try await session.reply("plan_play_session")
        XCTAssertNil(visit.collection)
        XCTAssertEqual(visit.collections, [.creatures])
        let retry = try await tools.perform(name, argumentsJSON: input)
        XCTAssertFalse(retry.contains("Added as"))
        for invalid in [#"["Pear","   "]"#, #"["Pear",3]"#, #"["Pear\nMint"]"#, #"[]"#] {
            let args = #"{"category":"plants","names":\#(invalid),"state":"discovered"}"#
            do {
                _ = try await tools.perform(name, argumentsJSON: args)
                XCTFail("Accepted invalid collection names")
            } catch {}
        }
        let after = try await journal.read(scope)
        XCTAssertEqual(after.collectionNotes, before.collectionNotes)
        await session.close()
    }

    func testCollectionAnswersFilterBeforePagingAndExposeTheNextOffset() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "5", server: "fixture"))
        let journal = PlayGoalJournal()
        let names = (1...11).map { "Fish \($0)" }.joined(separator: "\n")
        let page = CollectionPage(text: names, category: .creatures, entries: [])
        try await journal.addCollectionPage(page, state: .wanted, in: scope)
        _ = try await journal.recordCollection("Fish soup", category: .dishes, state: .wanted,
                                               replacing: nil, in: scope)
        _ = try await journal.recordCollection("Fish 12", category: .creatures, state: .discovered,
                                               replacing: nil, in: scope)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal)
        let tools = try await session.catalogue()
        let first = try await tools.reply("list_collection_entries", argumentsJSON:
            #"{"state":"wanted","category":"creatures","query":"fish"}"#)
        XCTAssertEqual(first.nextOffset, 10)
        XCTAssertEqual(first.outing?.query, "fish")
        XCTAssertEqual(first.outing?.conditions, CreatureGuide.Conditions())
        let found = try await tools.reply("list_collection_entries", argumentsJSON: #"{"state":"discovered"}"#)
        XCTAssertNil(found.outing)
        let dishes = try await tools.reply("list_collection_entries", argumentsJSON: #"{"category":"dishes"}"#)
        XCTAssertNil(dishes.outing)
        XCTAssertTrue(first.text.contains("Reports 1–10 of 11"), first.text)
        XCTAssertTrue(first.text.contains("Fish 10 ·"))
        XCTAssertFalse(first.text.contains("Fish 11 ·"))
        XCTAssertFalse(first.text.contains("Fish soup"))
        let last = try await session.collectionReports(query: " FISH ", state: .wanted, category: .creatures,
                                                       after: Date(timeIntervalSince1970: 0), offset: 10, limit: 5)
        XCTAssertNil(last.nextOffset)
        XCTAssertEqual(last.outing?.query, "FISH")
        let search = try XCTUnwrap(last.search)
        XCTAssertEqual(search, CollectionSearch(query: "FISH", state: .wanted, category: .creatures,
                                                after: Date(timeIntervalSince1970: 0)))
        let notes = try await journal.read(scope).collectionNotes
        XCTAssertEqual(search.matches(in: notes).count, 11)
        XCTAssertEqual(found.search?.state, .discovered)
        XCTAssertEqual(dishes.search?.category, .dishes)
        XCTAssertTrue(last.text.contains("Report 11 of 11"), last.text)
        XCTAssertTrue(last.text.contains("Fish 11 ·"))
        XCTAssertFalse(last.text.contains("Fish 10 ·"))
        let past = try await tools.reply("list_collection_entries", argumentsJSON: #"{"offset":20}"#)
        XCTAssertNil(past.nextOffset)
        XCTAssertNil(past.outing)
        XCTAssertTrue(past.text.contains("No further matches"))
        await session.close()
    }

    func testReviewedPageKeepsExistingCluesAndAddsNewNamesOnceInOrder() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "4", server: "fixture"))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let journal = PlayGoalJournal(file: file)
        let mint = try await journal.recordCollection("Mint", category: .plants, state: .discovered,
                                                      note: "At the bridge", replacing: nil, in: scope)
        let dish = try await journal.recordCollection("Rose", category: .dishes, state: .wanted,
                                                      replacing: nil, in: scope)
        let text = " Rose \r\nMINT\n  \nrose\nWheat\nWHEAT "
        let page = CollectionPage(text: text, category: .plants, entries: [mint, dish])
        XCTAssertEqual(page.names, ["Rose", "Wheat"])
        XCTAssertEqual(page.existing, [mint])
        try await journal.addCollectionPage(page, state: .wanted, in: scope)
        let plan = try await PlayGoalJournal(file: file).read(scope)
        XCTAssertEqual(plan.collectionNotes.map(\.name), ["Rose", "Wheat", "Rose", "Mint"])
        XCTAssertEqual(plan.nextWanted(for: nil)?.category, .plants)
        XCTAssertEqual(plan.collectionEntry(named: "Mint", category: .plants), mint)
        XCTAssertEqual(plan.collectionEntry(named: "Rose", category: .dishes), dish)
        XCTAssertTrue(CollectionPage(text: text, category: .plants, entries: plan.collectionNotes).names.isEmpty)
    }

    func testNewerCollectionEntryStopsTheWholeReviewedPage() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "5", server: "fixture"))
        let journal = PlayGoalJournal()
        let page = CollectionPage(text: "Blue fin\nGold beetle", category: .creatures, entries: [])
        let beetle = try await journal.recordCollection("Gold beetle", category: .creatures, state: .wanted,
                                                        note: "On the tree", replacing: nil, in: scope)
        for location in [scope, .personal] {
            do {
                try await journal.addCollectionPage(page, state: .discovered, in: location)
                XCTFail("Accepted an outdated page or missing planet")
            } catch PlayGoalJournal.InputError.invalidCollectionNote {}
        }
        let current = try await journal.read(scope)
        XCTAssertEqual(current.collectionNotes, [beetle])
        let revised = CollectionPage(text: "Blue fin\nGold beetle", category: .creatures, entries: current.collectionNotes)
        let updated = try await journal.addCollectionPage(revised, state: .discovered, in: scope)
        XCTAssertEqual(updated.collectionNotes.map(\.state), [.discovered, .wanted])
        XCTAssertEqual(updated.nextWanted(for: nil), beetle)
    }

    func testTransferRestoresNamedEntriesOnlyToTheSamePlanet() async throws {
        let journalID = UUID()
        let scope = PlayGoalScope(journalID: journalID, role: .init(uid: "4", server: "fixture"))
        let other = PlayGoalScope(journalID: journalID, role: .init(uid: "5", server: "fixture"))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let source = PlayGoalJournal(file: file)
        let wanted = try await source.recordCollection("Amber", category: .plants, state: .wanted,
                                                       note: "By the pond", replacing: nil, in: scope)
        let discovered = try await source.recordCollection("Amber", category: .clothing, state: .discovered,
                                                           replacing: nil, in: scope)
        let backup = try await PlayGoalJournal(file: file).exportPlan(in: scope)
        let journal = PlayGoalJournal()
        do {
            _ = try await journal.previewPlan(backup, in: other)
            XCTFail("Restored another planet’s entries")
        } catch PlayPlanFileError.wrongPlan {}
        let preview = try await journal.previewPlan(backup, in: scope)
        let restored = try await journal.restore(preview)
        XCTAssertEqual(restored.collectionNotes, [discovered, wanted])
        XCTAssertTrue(restored.collectionNotes.reported(after: discovered.reportedAt).isEmpty)
        let updated = try await journal.recordCollection("Amber", category: .plants, state: .discovered,
                                                          replacing: wanted, in: scope)
        do {
            try await journal.removeCollectionNote(wanted, in: scope)
            XCTFail("Deleted a changed note from an old window")
        } catch PlayGoalJournal.InputError.invalidCollectionNote {}
        try await journal.removeCollectionNote(updated, in: scope)
        let remaining = try await journal.read(scope)
        XCTAssertEqual(remaining.collectionNotes, [discovered])
    }
}
