import Foundation
@testable import PlanetCore
import XCTest

final class GameLanguageTests: XCTestCase {
    func testFirstSupportedDeviceLanguageAndChineseScript() {
        XCTAssertEqual(GameLanguage.preferred(["nl-NL", "de-AT"]), .deu)
        XCTAssertEqual(GameLanguage.preferred(["zh-Hant-CN"]), .cht)
        XCTAssertEqual(GameLanguage.preferred(["zh-Hans-HK"]), .chs)
        XCTAssertEqual(GameLanguage.preferred(["zh_TW"]), .cht)
        XCTAssertEqual(GameLanguage.preferred(["zh-SG"]), .chs)
        XCTAssertEqual(GameLanguage.preferred(["pl"]), .eng)
        XCTAssertEqual(Set(CatalogueReader.languageCodes).count, 14)
    }

    private func names() throws -> GameNames {
        let rows = try JSONDecoder().decode([IndexName].self, from: Data(#"""
        [{"id":"crop.1","name":"Mondbeere"},{"id":"recipe.2","name":"Mondkuchen"},
         {"id":"crop.3","name":" "},{"id":"forage.3","name":"Blatt"},
         {"id":"critter.4","name":"Glühfisch"}]
        """#.utf8))
        let english = try JSONDecoder().decode([IndexName].self, from: Data(#"""
        [{"id":"crop.1","name":"Moonberry"},{"id":"recipe.2","name":"Moon cake"},
         {"id":"crop.3","name":"Pear"},{"id":"forage.3","name":"Leaf"},
         {"id":"critter.4","name":"Glowfish"}]
        """#.utf8))
        return GameNames(language: .deu, rows: zip(rows, english).map { (row: $0.0, english: Optional($0.1)) })
    }

    func testNamesFollowIDsAndPreservePersonalLabels() throws {
        let names = try names()
        let stack = BagCrop(itemID: "crop.1", name: "Moonberry", quantity: 3, observedAt: .now)
        XCTAssertEqual(names.stack(stack), "Mondbeere")
        XCTAssertEqual(stack.name, "Moonberry")
        XCTAssertEqual(names.name("crop.3", fallback: "Other"), "Pear")
        XCTAssertEqual(names.market("3", fallback: "Unknown"), "Unknown")
        let personal = BagCrop(itemID: "personal.1", name: "Moonberry", quantity: 1, observedAt: .now)
        XCTAssertEqual(names.stack(personal), "Moonberry")
        let note = CollectionNote(category: .creatures, name: "Glowfish", state: .wanted,
                                  note: "Meet me by Moonberry Hill", reportedAt: .now, portableEntryID: "critter.4")
        XCTAssertEqual(names.note(note), "Glühfisch")
        XCTAssertEqual(CollectionSearch(query: "Glühfisch").matches(in: [note], names: names), [note])
        XCTAssertEqual(CollectionSearch(query: "Glowfish").matches(in: [note], names: names), [note])
        XCTAssertEqual(note.note, "Meet me by Moonberry Hill")
    }

    func testResidentListsUseCatalogueNamesAndKeepUnknownSpellings() throws {
        let german = try JSONDecoder().decode([IndexName].self, from: Data(#"[{"id":"neighbor.1","slug":"moss","kind":"neighbor","name":"Moos"}]"#.utf8))
        let english = try JSONDecoder().decode([IndexName].self, from: Data(#"[{"id":"neighbor.1","slug":"moss","kind":"neighbor","name":"Moss"}]"#.utf8))
        let names = GameNames(language: .deu, rows: zip(german, english).map { (row: $0.0, english: Optional($0.1)) })
        XCTAssertEqual(names.neighbor(named: "Moss"), "Moos")
        XCTAssertEqual(names.neighbor(named: "Moos"), "Moos")
        XCTAssertEqual(names.neighbor(named: "Someone new"), "Someone new")
    }

    func testSuggestedSeedAmountsUseTheChosenLanguage() throws {
        var table = try JSONDecoder().decode(CropTable.self, from: Data(#"""
        {"sections":[{"id":"crops","rows":[
          {"crop":{"eng":"Wheat","deu":"Weizen"},"seed_price":2,"limit":9}]}]}
        """#.utf8))
        table.language = "deu"
        let estimate = table.seedEstimate(["Wheat": 5], availableDough: 6)
        XCTAssertEqual(estimate.options.map(\.crop), ["Wheat"])
        XCTAssertTrue(estimate.options[0].label.hasPrefix("Keep 3 × Weizen"), estimate.options[0].label)
    }

    func testLaterMatchKeepsThePlayersOwnIdentity() async throws {
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "fixture"))
        let own = CollectionNote(category: .creatures, name: "Blue one", state: .wanted, note: "", reportedAt: .now,
                                 portableEntryID: "local.7")
        XCTAssertNil(own.linkedID)
        let link = CollectionNote.link(own, to: "critter.4")
        XCTAssertEqual(link.portable, "local.7")
        XCTAssertEqual(link.matched, "critter.4")
        let saved = try await journal.recordCollection("Glowfish", category: .creatures, state: .wanted,
                                                       replacing: nil, in: scope, catalogueID: "critter.4")
        XCTAssertNil(saved.matchedID)
        XCTAssertEqual(saved.linkedID, "critter.4")
    }

    func testWidgetAndGoalSearchUseTheSameNamesWithoutChangingThePlan() async throws {
        let names = try names()
        let card = try JSONDecoder().decode(RecipeGuide.Recipe.self, from: Data(#"""
        {"id":"recipe.2","slug":"moon-cake","name":{"eng":"Moon cake"},
         "materials":[{"qty":1,"item":{"id":"crop.1","name":{"eng":"Moonberry"}}}]}
        """#.utf8))
        let recipe = SavedRecipe(card)
        var goal = PlayGoal(title: recipe.defaultGoalTitle, minutes: 5)
        goal.recipe = recipe
        let plan = try await PlayGoalJournal().save(goal, in: .personal)
        XCTAssertEqual(plan.findGoals("Mondbeere", names: names).first?.id, goal.id)
        XCTAssertEqual(plan.findGoals("Moonberry", names: names).first?.id, goal.id)
        XCTAssertEqual(plan.findGoals("Mondkuchen", names: names).first?.id, goal.id)
        let widget = plan.homeScreenPlan(named: nil, server: nil, names: names)
        XCTAssertEqual(widget.steps.first?.title, "Craft Mondkuchen")
        XCTAssertEqual(plan.goals.first?.title, "Craft Moon cake")
        goal.title = "My Moon cake experiment"
        XCTAssertEqual(names.goal(goal), goal.title)
    }

    func testChangingLanguageDoesNotCreateAnotherCreatureReport() async throws {
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "fixture"))
        let wanted = try await journal.recordCollection("Glowfish", category: .creatures, state: .wanted,
                                                        note: "After dark", replacing: nil, in: scope, catalogueID: "critter.4")
        let found = try await journal.recordCollection(wanted.name, category: .creatures, state: .discovered,
                                                       replacing: wanted, in: scope, catalogueID: "critter.4")
        let plan = try await journal.read(scope)
        XCTAssertEqual(plan.collectionNotes, [found])
        XCTAssertEqual(found.note, "After dark")
        XCTAssertEqual(found.portableEntryID, "critter.4")
    }
}
