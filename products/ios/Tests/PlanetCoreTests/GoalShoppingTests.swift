import Foundation
import XCTest
@testable import PlanetCore
import PlanetTools

final class GoalShoppingTests: XCTestCase {
    func testOneBagAndDatedWalletAcrossOpenGoalsThroughLocalQuestions() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "sample-recipe", withExtension: "json", subdirectory: "Fixtures"))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let recipes = try decoder.decode([SavedRecipe].self, from: Data(contentsOf: url))
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "7", server: "fixture"))
        let journal = PlayGoalJournal()
        let loaf = try await journal.change(.save, title: "Bake for supper", recipe: recipes[0], in: scope)
        _ = try await journal.change(.save, title: "Make crackers", recipe: recipes[1], in: scope)
        _ = try await journal.change(.save, title: "Pick the picnic spot", in: scope)
        var savedForLater = PlayGoal(title: "Put aside")
        savedForLater.recipe = recipes[0]
        savedForLater.isPutAway = true
        _ = try await journal.save(savedForLater, in: scope)
        let initial = try await journal.read(scope)
        let uncounted = try await RecipeGuide.shared.goalShopping(initial, sample: true)
        XCTAssertEqual(uncounted.rows.first?.section, .checkBag)
        XCTAssertEqual(uncounted.rows.first?.quantity, 7)
        XCTAssertTrue(uncounted.totals.isEmpty)

        _ = try await journal.countIngredient(goalID: loaf.id, itemID: "crop.1", quantity: 5, in: scope)
        _ = try await journal.recordDough(15, replacing: nil, in: scope)
        let counted = try await journal.read(scope)
        let list = try await RecipeGuide.shared.goalShopping(counted, sample: true)
        let german = try XCTUnwrap(PlayerPassage.render(identifier: "de", locale: Locale(identifier: "de_DE")) { passage in
            list.report(names: GameNames(language: .deu), copy: .passage(passage))
        })
        XCTAssertTrue(german.contains("2 × Weizen"), german)
        XCTAssertTrue(german.contains("Es fehlen 5 Moneten"), german)
        XCTAssertFalse(german.contains("crop.1"), german)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, samplePrices: true)
        let catalogue = try await session.catalogue()
        XCTAssertTrue(catalogue.questions.contains { $0.id == "plan_goal_shopping" })
        let answer = try await session.reply("plan_goal_shopping")
        XCTAssertTrue(answer.text.contains("2 × Wheat [crop.1]"), answer.text)
        XCTAssertTrue(answer.text.contains("20 Dough"), answer.text)
        XCTAssertTrue(answer.text.contains("5 Dough short"), answer.text)
        XCTAssertTrue(answer.text.contains("Pick the picnic spot"), answer.text)
        XCTAssertFalse(answer.text.contains("Put aside"), answer.text)
        let after = try await journal.read(scope)
        XCTAssertEqual(after, counted)
        await session.close()

        let publicSession = try await LocalPlanetSession.openGuides()
        let publicCatalogue = try await publicSession.catalogue()
        XCTAssertFalse(publicCatalogue.contains("plan_goal_shopping"))
        await publicSession.close()
    }

    func testUncheckedAlternativeCanFreeTheCountedStackForAnExactSlot() {
        let apple = RecipeIngredient(id: "crop.1", name: "Apple")
        let pear = RecipeIngredient(id: "crop.2", name: "Pear")
        let slots = [
            RecipeRequirement(label: "Fruit", quantity: 1, choices: [apple, pear], partial: false),
            RecipeRequirement(label: "Apple", quantity: 1, choices: [apple], partial: false),
        ]
        let used = allocate(slots, needed: [1, 1], counts: [apple.id: 1], unchecked: [pear.id]).used
        XCTAssertEqual(used, [[pear.id: 1], [apple.id: 1]])
    }
}
