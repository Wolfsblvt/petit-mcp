import Foundation
import PlanetCore
import PlanetTools
import XCTest

private class CookingCatalogueFixture: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let body: String
        switch request.url?.path {
        case "/v1/datasets/cooking":
            body = #"""
            {"sections":[
              {"id":"chef-levels","rows":[
                {"level":7,"requirement":{"eng":"4 dishes at Proficient or better"}},
                {"level":8,"unlocks":{"eng":"Can discover Banquet Dishes"}}
              ]},
              {"id":"proficiency","rows":[{"level":1,"from":0},{"level":3,"from":50}]},
              {"id":"dishes","rows":[
                {"chef":1,"type":{"eng":"Soup"},"priceLow":30,"category":{"eng":"Simple"},"dish":[{"ref":"recipe.101","name":{"eng":"Oat Broth"}}],"cookware":{"eng":"Cooking Pot"}},
                {"chef":2,"type":{"eng":"Dessert"},"priceLow":60,"category":{"eng":"Simple"},"dish":[{"ref":"recipe.102","name":{"eng":"Pear Soup"}}],"cookware":{"eng":"Cooking Pot"}}
              ]}
            ]}
            """#
        case "/v1/recipe":
            body = #"""
            [{"id":"recipe.101","slug":"oat-broth","name":{"eng":"Oat Broth"}},
             {"id":"recipe.102","slug":"pear-soup","name":{"eng":"Pear Soup"}}]
            """#
        case "/v1/search-index":
            body = #"""
            [{"id":"recipe.101","kind":"recipe","slug":"oat-broth","name":"Oat Broth"},
             {"id":"recipe.102","kind":"recipe","slug":"pear-soup","name":"Pear Soup"}]
            """#
        case "/v1/recipe/oat-broth", "/v1/recipe/pear-soup":
            let broth = request.url?.lastPathComponent == "oat-broth"
            body = #"""
            {"id":"recipe.\#(broth ? 101 : 102)","slug":"\#(broth ? "oat-broth" : "pear-soup")",
             "name":{"eng":"\#(broth ? "Oat Broth" : "Pear Soup")"},
             "dish":{"cookware":{"eng":"Cooking Pot"},"source":{"type":"chef"},"slots":[
               {"label":{"eng":"Grain"},"qty":2,"grade":"A","options":[
                 {"fits":[{"id":"material.101","name":{"eng":"Oats"},"sellPrice":3}]}
               ]}
             ]}}
            """#
        case "/v1/datasets/quests":
            body = #"""
            {"sections":[
              {"id":"planet-memos","rows":[
                {"memo":{"eng":"Dinner Bell"},"description":{"eng":"Serve Oat Broth from the Cooking Pot."}},
                {"memo":{"eng":"Sunset Feast"},"unlock":{"eng":"Cook Oat Broth."}}
              ]},
              {"id":"neighbor-memos","rows":[
                {"memo":{"eng":"Share Oat Broth"},"neighbor":[{"name":{"eng":"Pear Soup"}}]}
              ]},
              {"id":"feature-unlocks","rows":[
                {"feature":{"eng":"Pear Soup Club"},"unlock":{"eng":"Finish the memo \"Sunset Feast\"."}},
                {"feature":{"eng":"Pear Soup Festival"},"unlock":{"eng":"Reach Chef Level 3."}}
              ]}
            ]}
            """#
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        reply(body)
    }

    fileprivate func reply(_ body: String) {
        guard let url = request.url, !request.httpShouldHandleCookies,
              ["langs=eng", "lang=eng&langs=eng"].contains(url.query), request.httpBody == nil else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private final class QuestCookingCatalogueFixture: CookingCatalogueFixture, @unchecked Sendable {
    override func startLoading() {
        switch request.url?.path {
        case "/v1/datasets/cooking":
            reply(#"""
            {"sections":[
              {"id":"dishes","rows":[{"dish":[{"ref":"recipe.101","name":{"eng":"Oat Broth"}},
                {"ref":"recipe.103","name":{"eng":"Dreamy Oat Broth"}}]}]},
              {"id":"secret-recipes","rows":[{"dish":[{"ref":"recipe.103","name":{"eng":"Alternate title"}}],
                "neighbor":[{"ref":"neighbor.7","name":{"eng":"Vale"}}]}]}
            ]}
            """#)
        case "/v1/search-index":
            reply(#"""
            [{"id":"recipe.101","kind":"recipe","slug":"oat-broth","name":"Oat Broth"},
             {"id":"recipe.103","kind":"recipe","slug":"dreamy-oat-broth","name":"Dreamy Oat Broth"}]
            """#)
        case "/v1/recipe/dreamy-oat-broth":
            reply(#"""
            {"id":"recipe.103","slug":"dreamy-oat-broth","name":{"eng":"Dreamy Oat Broth"},
             "dish":{"cookware":{"eng":"Cooking Pot"},"source":{"type":"obtained","text":{"eng":"Neighbor activity"}},"slots":[
                {"label":{"eng":"Grain"},"qty":1,"grade":"stellar","options":[
                  {"fits":[{"id":"material.103","name":{"eng":"Golden Oats"},"sellPrice":10}]}]},
                {"label":{"eng":"Milk"},"qty":1,"options":[
                  {"fits":[{"id":"material.104","name":{"eng":"Milk"},"sellPrice":4}]}]}
             ]}}
            """#)
        default:
            super.startLoading()
        }
    }
}

private final class PagedCookingCatalogueFixture: CookingCatalogueFixture, @unchecked Sendable {
    private let dishes = (1...10).map { (id: "recipe.\(200 + $0)", slug: "sample-\($0)", name: "Sample dish \($0)") }

    override func startLoading() {
        switch request.url?.path {
        case "/v1/crop":
            reply(#"[{"id":"crop.1","name":{"eng":"Sample Fruit"},"cooksInto":[{"id":"recipe.210"}]}]"#)
        case "/v1/datasets/cooking":
            let rows = dishes.map { dish in
                let price = dish.id == "recipe.210" ? 100 : 20
                return #"{"chef":1,"priceLow":\#(price),"category":{"eng":"Simple"},"dish":[{"ref":"\#(dish.id)","name":{"eng":"\#(dish.name)"}}]}"#
            }
            reply(#"{"sections":[{"id":"dishes","rows":[\#(rows.joined(separator: ","))]}]}"#)
        case "/v1/recipe":
            let rows = dishes.map { #"{"id":"\#($0.id)","slug":"\#($0.slug)","name":{"eng":"\#($0.name)"}}"# }
            reply("[" + rows.joined(separator: ",") + "]")
        default:
            guard request.url?.path.hasPrefix("/v1/recipe/") == true,
                  let dish = dishes.first(where: { $0.slug == request.url?.lastPathComponent }) else {
                super.startLoading()
                return
            }
            let ingredient = dish.id == "recipe.210" ? "crop.1" : "material.101"
            reply(#"""
            {"id":"\#(dish.id)","slug":"\#(dish.slug)","name":{"eng":"\#(dish.name)"},
             "dish":{"source":{"type":"chef"},"slots":[{"label":{"eng":"Grain"},"qty":1,
              "options":[{"fits":[{"id":"\#(ingredient)","name":{"eng":"Ingredient"}}]}]}]}}
            """#)
        }
    }
}

final class CookingTests: XCTestCase {
    private let role = PlanetReading.Role(uid: "7", server: "fixture")
    private let date = "2026-03-01T10:00:00Z"

    func testAnIngredientListedTwiceReadsAsOneLine() throws {
        let mushroom = #"{"label":{"eng":"Mushroom"},"qty":1,"options":[{"fits":[{"id":"material.1","name":{"eng":"Shiitake"}}]}]}"#
        let dish = try JSONDecoder().decode(RecipeGuide.Recipe.Dish.self, from: Data(#"""
        {"slots":[\#(mushroom),{"label":{"eng":"Wheat"},"qty":2},\#(mushroom),{"label":{"eng":"Salt"}}]}
        """#.utf8))
        XCTAssertEqual(dish.ingredientRows.map(\.title), ["Mushroom", "Wheat", "Salt"])
        XCTAssertEqual(dish.ingredientRows.map(\.quantity), [2, 2, nil])
        XCTAssertEqual(dish.ingredientRows.first?.examples, ["Shiitake"])
        XCTAssertEqual(SavedRecipe.combining(["1 × Mushroom — options: Shiitake", "2 × Wheat", "1 × Mushroom — options: Shiitake", "Salt"]),
                       ["2 × Mushroom — options: Shiitake", "2 × Wheat", "Salt"])
    }

    func testNativeCookingAndQuestWaitForALaterImportedCount() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CookingCatalogueFixture.self]
        let guide = RecipeGuide(session: URLSession(configuration: config))
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let later = PlanetReading.exportTimestamp(Date.now.addingTimeInterval(90))
        let packet = Data(#"""
        {"format":"petit-player-v3","exported_at":"\#(later)","goals":[],"observations":[],
         "crop_watches":[],"markets":{},"ingredient_counts":[
            {"uid":"7","server":"fixture","item_id":"material.101","quantity":5,"observed_at":"\#(later)"}
         ]}
        """#.utf8)
        let preview = try await journal.previewPortablePlayer(packet, in: scope)
        let plan = try await journal.restore(preview.plan)
        let recipe = SavedRecipe(try await guide.recipe("oat-broth"))
        XCTAssertEqual(recipe.largestCountedBatch(in: plan), 0)
        XCTAssertFalse(recipe.packing(in: plan).covered)
        let gathering = try await guide.gathering(targets: ["material.101": 2], in: plan)
        XCTAssertTrue(gathering.contains("dated after this plan"), gathering)
        XCTAssertFalse(gathering.contains("covered by saved count"), gathering)
        let local = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, recipes: guide)
        let tools = try await local.catalogue()
        _ = try await tools.perform("record_cooking_report", argumentsJSON:
            #"{"report":{"report_id":"chef","observed_at":"2026-03-01T10:00:00Z","chef_level":6}}"#)
        let cooking = try await tools.perform("plan_cooking_progress", argumentsJSON: #"{"game_day":"today"}"#)
        let quest = try await tools.perform("resolve_quest_dish", argumentsJSON:
            #"{"dish_clue":"Oat Broth","order_reward_dough":20,"set_aside":{"material.101":2}}"#)
        await local.close()
        XCTAssertTrue(cooking.contains("No cook in this shortlist is covered"), cooking)
        XCTAssertTrue(cooking.contains("dated after this plan"), cooking)
        XCTAssertTrue(quest.contains("Raw sell value stays unknown"), quest)
        XCTAssertTrue(quest.contains("dated after this plan"), quest)
        XCTAssertFalse(quest.contains("Difference before other costs:"), quest)
    }

    func testNativeRecipeChecksNamedDayGiftAgainstAnImportedStack() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CookingCatalogueFixture.self]
        let guide = RecipeGuide(session: URLSession(configuration: config))
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let packet = Data(#"""
        {"format":"petit-player-v3","exported_at":"2026-03-01T10:00:00Z","goals":[],"observations":[],
         "crop_watches":[],"markets":{},"ingredient_counts":[
            {"uid":"7","server":"fixture","item_id":"material.101","quantity":5,"observed_at":"2026-03-01T10:00:00Z"}
         ]}
        """#.utf8)
        let preview = try await journal.previewPortablePlayer(packet, in: scope)
        _ = try await journal.restore(preview.plan)
        let recipe = SavedRecipe(try await guide.recipe("oat-broth"))
        var goal = PlayGoal(title: "Make oat broth")
        goal.recipe = recipe
        _ = try await journal.save(goal, in: scope)
        try await journal.recordGift(.init(name: "Vale", gift: "Oats",
                                           timing: .day(date: "2026-03-01", timeZone: "Europe/Berlin")), in: scope)
        let plan = try await journal.read(scope)
        let local = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, recipes: guide)
        let tools = try await local.catalogue()
        let args = #"{"slug":"oat-broth","crafts":1}"#
        let before = try await tools.perform("lookup_cooking_recipe", argumentsJSON: args)
        let quest = try await tools.perform("resolve_quest_dish", argumentsJSON:
            #"{"dish_clue":"Oat Broth","order_reward_dough":20}"#)
        let midnight = try XCTUnwrap(PlanetReading.instant("2026-03-01T23:00:00Z"))
        _ = try await journal.countIngredient(goalID: goal.id, itemID: "material.101", quantity: 5, in: scope, now: midnight)
        let after = try await tools.perform("lookup_cooking_recipe", argumentsJSON: args)
        await local.close()

        XCTAssertEqual(plan.ingredientBag.first?.quantity, 5)
        let menu = PantryMenu.saved(in: plan).choices(in: plan)
        XCTAssertEqual(menu.count, 1)
        XCTAssertTrue(menu.first?.packing.nextAction.contains("Recheck Oats") == true)
        XCTAssertTrue(before.contains("Recheck Oats"), before)
        XCTAssertTrue(before.contains("Oats [material.101] · 5 counted") && before.contains("gift report for Vale"), before)
        XCTAssertFalse(before.contains("Recorded counts cover"), before)
        XCTAssertFalse(menu.first?.packing.covered ?? true)
        XCTAssertFalse(before.contains("Largest batch from the recorded counts: 2."), before)
        XCTAssertEqual(recipe.largestCountedBatch(in: plan), 0)
        XCTAssertNil(plan.packRecipes([(goal.id, 1)], preview: (recipe, 3)).smallerPreview)
        XCTAssertTrue(quest.contains("Recheck Oats"), quest)
        XCTAssertFalse(quest.contains("Difference before other costs:"), quest)
        XCTAssertTrue(after.contains("Largest batch from the recorded counts: 2."), after)
        XCTAssertFalse(after.contains("Recheck Oats"), after)
    }

    func testNativeQuestUsesOnlyTheMemoAndItsExplicitRequirementAsDishEvidence() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CookingCatalogueFixture.self]
        let guide = RecipeGuide(session: URLSession(configuration: config))
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let local = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, recipes: guide)
        let tools = try await local.catalogue()
        for title in ["Share Oat Broth", "Sunset Feast", "Pear Soup Club", "Dinner Bell"] {
            let report = try await tools.perform("resolve_quest_dish", argumentsJSON:
                #"{"dish_clue":"Pear Soup","memo_query":"\#(title)"}"#)
            XCTAssertTrue(report.contains("Dish clues disagree"), report)
            XCTAssertTrue(report.contains("Oat Broth [recipe.101] · possible name match, named in a matching Memo"), report)
            XCTAssertTrue(report.contains("Pear Soup [recipe.102] · exact catalogue name\n"), report)
        }
        let feature = try await tools.perform("resolve_quest_dish", argumentsJSON:
            #"{"dish_clue":"Pear Soup","memo_query":"Pear Soup Festival"}"#)
        XCTAssertFalse(feature.contains("named in a matching Memo"), feature)
        XCTAssertTrue(feature.contains("Pear Soup Festival"), feature)
        let after = try await journal.read(scope)
        XCTAssertTrue(after.recipeBookEntries.isEmpty)
        await local.close()
    }

    func testNativeQuestRanksIngredientCluesAmongPossibleDishes() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [QuestCookingCatalogueFixture.self]
        let guide = RecipeGuide(session: URLSession(configuration: config))
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let local = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, recipes: guide)
        let tools = try await local.catalogue()
        let possible = try await tools.perform("resolve_quest_dish", argumentsJSON:
            #"{"dish_clue":"Oat Brot","ingredient_clue":"Golden Oats","order_reward_dough":12}"#)
        let graded = try await tools.perform("resolve_quest_dish", argumentsJSON:
            #"{"dish_clue":"Oat Brot","ingredient_clue":"Grain","ingredient_grade":"Stellar","order_reward_dough":12}"#)
        let differentSlots = try await tools.perform("resolve_quest_dish", argumentsJSON:
            #"{"dish_clue":"Oat Brot","ingredient_clue":"Milk","ingredient_grade":"stellar"}"#)
        let exact = try await tools.perform("resolve_quest_dish", argumentsJSON:
            #"{"dish_clue":"Oat Broth","ingredient_grade":"stellar"}"#)
        let memo = try await tools.perform("resolve_quest_dish", argumentsJSON:
            #"{"dish_clue":"Oat Brot","memo_query":"Dinner Bell","ingredient_grade":"stellar"}"#)
        let described = try await tools.perform("resolve_quest_dish", argumentsJSON:
            #"{"dish_clue":"a dream broth with oat"}"#)
        await local.close()
        let directGuide = try await guide.questDish("Oat Brot", memoQuery: nil, ingredientClue: "Grain",
                                                    ingredientGrade: "Stellar", reward: 12,
                                                    in: journal.read(scope), reserving: [:])

        func firstDish(in report: String) throws -> Substring {
            try XCTUnwrap(report.split(separator: "\n").first { $0.contains("[recipe.") })
        }

        for report in [possible, graded] {
            let first = try firstDish(in: report)
            XCTAssertTrue(first.hasPrefix("Dreamy Oat Broth [recipe.103]"), report)
            XCTAssertTrue(first.contains("possible name match"), report)
            XCTAssertTrue(report.contains("Ingredient clue matches: Grain · stellar grade"), report)
            XCTAssertTrue(report.contains("Secret recipe teacher: Vale"), report)
            XCTAssertTrue(report.contains("Neighbor activity"), report)
            XCTAssertEqual(report.components(separatedBy: "Secret recipe teacher: Vale").count, 2)
            XCTAssertTrue(report.contains("Raw sell value stays unknown"), report)
        }
        XCTAssertEqual(graded, directGuide)
        XCTAssertTrue(described.contains("Dreamy Oat Broth [recipe.103] · possible name match"), described)
        XCTAssertFalse(differentSlots.contains("Ingredient clue matches:"), differentSlots)
        XCTAssertTrue(try firstDish(in: exact).contains("Oat Broth [recipe.101] · exact catalogue name"), exact)
        XCTAssertTrue(try firstDish(in: memo).contains("Oat Broth [recipe.101] · possible name match, named in a matching Memo"), memo)
    }

    func testNativeCookingUsesConfirmedDaysAndOnePantryAcrossTwoRotations() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CookingCatalogueFixture.self]
        let guide = RecipeGuide(session: URLSession(configuration: config))
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let bag = Data(#"{"format":"petit-player-v3","exported_at":"2026-03-01T10:00:00Z","goals":[],"observations":[],"markets":{},"crop_watches":[],"ingredient_counts":[{"uid":"7","server":"fixture","item_id":"material.101","quantity":5,"observed_at":"2026-03-01T10:00:00Z"}]}"#.utf8)
        let bagPreview = try await journal.previewPortablePlayer(bag, in: scope)
        _ = try await journal.restore(bagPreview.plan)
        _ = try await journal.recordRecipeBook([.init(uid: role.uid, server: role.server, recipeID: "recipe.101",
                                                     name: "Oat Broth", mark: .learned, observedAt: date)], in: scope)
        let local = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, recipes: guide)
        let tools = try await local.catalogue()
        let recorded = try await tools.perform("record_cooking_report", argumentsJSON: #"""
        {"report":{"report_id":"first","observed_at":"2026-03-01T10:00:00Z","source":"screenshot","chef_level":6,
                   "chef_xp":955,"chef_xp_target":980,"game_day":"March day",
                   "dishes":{"recipe.101":{"daily_cap_reached":true,"proficiency_percent":47}}}}
        """#)
        XCTAssertTrue(recorded.contains("Saved cooking report first"), recorded)
        await local.close()

        let resumed = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, recipes: guide)
        let reopenedTools = try await resumed.catalogue()
        let short = try await reopenedTools.perform("plan_cooking_progress", argumentsJSON:
            #"{"game_day":"March day","set_aside":{"material.101":6,"material.102":2}}"#)
        let shortQuest = try await reopenedTools.perform("resolve_quest_dish", argumentsJSON:
            #"{"dish_clue":"Oat Broth","set_aside":{"material.101":6,"material.102":2},"order_reward_dough":12}"#)
        for result in [short, shortQuest] {
            XCTAssertTrue(result.contains("material.101 · 5 counted · 1 short of 6 reserved"), result)
            XCTAssertTrue(result.contains("material.102 · check the count for 2 reserved"), result)
            XCTAssertFalse(result.contains("Recorded counts cover 1 × Oat Broth"), result)
        }
        XCTAssertFalse(shortQuest.contains("Difference before other costs:"), shortQuest)
        let laterDay = try await reopenedTools.perform("plan_cooking_progress", argumentsJSON:
            #"{"game_day":"Next day","set_aside":{"material.101":2}}"#)
        XCTAssertTrue(laterDay.contains("Displayed Chef XP: 955"), laterDay)
        XCTAssertTrue(laterDay.contains("Can discover Banquet Dishes"), laterDay)
        XCTAssertTrue(laterDay.contains("Historical cap/counter readings exist [first"), laterDay)
        XCTAssertTrue(laterDay.contains("Proficiency first\n1 × Oat Broth"), laterDay)
        XCTAssertTrue(laterDay.contains("Discovery first\n1 × Pear Soup"), laterDay)
        XCTAssertFalse(laterDay.contains("1 × Oat Broth, 1 × Pear Soup"), laterDay)
        let sameDay = try await reopenedTools.perform("plan_cooking_progress", argumentsJSON:
            #"{"game_day":"March day","set_aside":{"material.101":2}}"#)
        XCTAssertTrue(sameDay.contains("wait for the in-game reset before progressing this dish"), sameDay)
        XCTAssertTrue(sameDay.contains("Reported at its daily cap. Cook it after the reset that follows that report."), sameDay)
        XCTAssertTrue(sameDay.contains("Proficiency first\n1 × Pear Soup"), sameDay)
        let guidePage = try await guide.cookingProgressPage(in: journal.read(scope), gameDay: "March day",
                                                           target: 8, reserving: ["material.101": 2])
        XCTAssertEqual(guidePage.text, sameDay)
        XCTAssertNil(guidePage.nextOffset)
        let quest = try await reopenedTools.perform("resolve_quest_dish", argumentsJSON:
            #"{"dish_clue":"Ot Broth","memo_query":"Dinner Bell","ingredient_clue":"Oats","order_reward_dough":12,"set_aside":{"material.101":2}}"#)
        XCTAssertTrue(quest.contains("possible name match, named in a matching Memo"), quest)
        XCTAssertTrue(quest.contains("Ingredient clue matches: Grain · A grade"), quest)
        XCTAssertTrue(quest.contains("Listed raw sell value for allocated ingredients: 6 Dough"), quest)
        XCTAssertFalse(quest.contains("Dish clues disagree"), quest)
        let conflicting = try await reopenedTools.perform("resolve_quest_dish", argumentsJSON:
            #"{"dish_clue":"Pear Soup","memo_query":"Dinner Bell","set_aside":{"material.101":2}}"#)
        let warning = try XCTUnwrap(conflicting.split(separator: "\n").first)
        XCTAssertTrue(warning.contains("Dish clues disagree") && warning.contains("Pear Soup") && warning.contains("Oat Broth"), conflicting)
        XCTAssertTrue(conflicting.contains("Pear Soup [recipe.102]"), conflicting)
        XCTAssertTrue(conflicting.contains("Oat Broth [recipe.101]"), conflicting)
        let after = try await journal.read(scope)
        XCTAssertEqual(after.ingredientBag.first?.quantity, 5)
        XCTAssertEqual(after.recipeBookEntries.map(\.recipeID), ["recipe.101"])

        let reset = Date.now.addingTimeInterval(-7200)
        let recordedBefore = PlanetReading.exportTimestamp(reset.addingTimeInterval(-1))
        let reportedBefore = PlanetReading.exportTimestamp(reset.addingTimeInterval(18_000))
        let reportedAfter = PlanetReading.exportTimestamp(reset.addingTimeInterval(86_400))
        let timestamped = try await reopenedTools.perform("record_cooking_report", argumentsJSON: #"""
        {"report":{"report_id":"before-reset","observed_at":"\#(recordedBefore)","source":"screenshot",
                   "repeat_xp_cap_reached":true,"dishes":{"recipe.101":{"daily_cap_reached":true}}}}
        """#)
        XCTAssertTrue(timestamped.contains("Saved cooking report before-reset"), timestamped)
        let beforeReset = try await reopenedTools.perform("plan_cooking_progress", argumentsJSON:
            #"{"clock":{"next_reset_at":"\#(reportedBefore)"},"set_aside":{"material.101":2}}"#)
        XCTAssertTrue(beforeReset.contains("wait for the in-game reset before progressing this dish"), beforeReset)
        XCTAssertTrue(beforeReset.contains("Repeat Chef XP cap today: true"), beforeReset)
        let afterReset = try await reopenedTools.perform("plan_cooking_progress", argumentsJSON:
            #"{"clock":{"next_reset_at":"\#(reportedAfter)"},"set_aside":{"material.101":2}}"#)
        XCTAssertTrue(afterReset.contains("Game day started"), afterReset)
        XCTAssertTrue(afterReset.contains("Historical cap/counter readings exist [before-reset"), afterReset)
        XCTAssertTrue(afterReset.contains("Proficiency first\n1 × Oat Broth"), afterReset)
        XCTAssertTrue(afterReset.contains("Today's remaining proficiency capacity is unknown"), afterReset)
        XCTAssertFalse(afterReset.contains("Repeat Chef XP cap today"), afterReset)
        let countedAt = try XCTUnwrap(PlanetReading.instant(date))
        try await journal.recordGift(.init(name: "Garden Friend", gift: "Oats",
                                          timing: .instant(countedAt.addingTimeInterval(60))), in: scope)
        let staleCount = try await reopenedTools.perform("plan_cooking_progress", argumentsJSON:
            #"{"game_day":"Next day","set_aside":{"material.101":2}}"#)
        XCTAssertTrue(staleCount.contains("Recheck Oats"), staleCount)
        XCTAssertTrue(staleCount.contains("No cook in this shortlist is covered"), staleCount)
        XCTAssertFalse(staleCount.contains("Proficiency first\n1 × Oat Broth"), staleCount)
        await resumed.close()
    }

    func testNativeCookingWaitsForTheReportTime() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CookingCatalogueFixture.self]
        let guide = RecipeGuide(session: URLSession(configuration: config))
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        var goal = PlayGoal(title: "Make oat broth")
        goal.recipe = SavedRecipe(try await guide.recipe("oat-broth"))
        _ = try await journal.save(goal, in: scope)
        _ = try await journal.countIngredients([(goal.id, "material.101", 5)], in: scope, now: try XCTUnwrap(PlanetReading.instant(date)))
        _ = try await journal.recordRecipeBook([.init(uid: role.uid, server: role.server, recipeID: "recipe.101",
                                                     name: "Oat Broth", mark: .learned, observedAt: date)], in: scope)
        let local = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, recipes: guide)
        let tools = try await local.catalogue()
        let later = Date.now.addingTimeInterval(90)
        let stamp = PlanetReading.exportTimestamp(later)
        _ = try await tools.perform("record_cooking_report", argumentsJSON:
            #"{"report":{"report_id":"locked","observed_at":"2026-03-01T10:00:00Z","chef_level":6,"locked_cookware":["Cooking Pot"]}}"#)
        _ = try await tools.perform("record_cooking_report", argumentsJSON:
            #"{"report":{"report_id":"later","observed_at":"\#(stamp)","chef_level":8,"cookware":["Cooking Pot"]}}"#)
        let before = try await tools.perform("plan_cooking_progress", argumentsJSON: "{}")
        let quest = try await tools.perform("resolve_quest_dish", argumentsJSON: #"{"dish_clue":"Oat Broth"}"#)
        await local.close()
        let plan = try await journal.read(scope)
        let clock = BeforeResetGuide(now: later.addingTimeInterval(1), server: .europe, localZone: .current, reportedReset: nil)
        let after = try await guide.cookingProgress(in: plan, gameDay: nil, target: 8, reserving: [:], clock: clock)

        XCTAssertEqual(plan.cookingReports.count, 2)
        XCTAssertTrue(before.contains("Chef Level: 6"), before)
        XCTAssertTrue(before.contains("later") && before.contains(stamp), before)
        XCTAssertTrue(before.contains("No cook in this shortlist is covered"), before)
        XCTAssertTrue(quest.contains("Unlock the Cooking Pot before cooking."), quest)
        XCTAssertTrue(after.contains("Chef Level: 8"), after)
        XCTAssertTrue(after.contains("Proficiency first\n1 × Oat Broth"), after)
    }

    func testNativeCookingKeepsLaterCookwareEvidencePerAppliance() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CookingCatalogueFixture.self]
        let guide = RecipeGuide(session: URLSession(configuration: config))
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        var goal = PlayGoal(title: "Make oat broth")
        goal.recipe = SavedRecipe(try await guide.recipe("oat-broth"))
        _ = try await journal.save(goal, in: scope)
        let observedAt = try XCTUnwrap(PlanetReading.instant(date))
        _ = try await journal.countIngredients([(goal.id, "material.101", 5)], in: scope, now: observedAt)
        _ = try await journal.recordRecipeBook([.init(uid: role.uid, server: role.server, recipeID: "recipe.101",
                                                     name: "Oat Broth", mark: .learned, observedAt: date)], in: scope)
        let local = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, recipes: guide)
        let tools = try await local.catalogue()
        _ = try await tools.perform("record_cooking_report", argumentsJSON:
            #"{"report":{"report_id":"pot-locked","observed_at":"2026-03-01T10:00:00Z","chef_level":6,"locked_cookware":["Cooking Pot"]}}"#)
        _ = try await tools.perform("record_cooking_report", argumentsJSON:
            #"{"report":{"report_id":"oven","observed_at":"2026-03-01T10:05:00Z","cookware":["Oven"]}}"#)
        let locked = try await tools.perform("plan_cooking_progress", argumentsJSON: "{}")
        let lockedQuest = try await tools.perform("resolve_quest_dish", argumentsJSON:
            #"{"dish_clue":"Oat Broth","order_reward_dough":12,"set_aside":{"material.101":2}}"#)
        _ = try await tools.perform("record_cooking_report", argumentsJSON:
            #"{"report":{"report_id":"pot-available","observed_at":"2026-03-01T10:10:00Z","cookware":["cooking pot"]}}"#)
        let unlocked = try await tools.perform("plan_cooking_progress", argumentsJSON: "{}")
        _ = try await tools.perform("record_cooking_report", argumentsJSON:
            #"{"report":{"report_id":"pot-conflict","observed_at":"2026-03-01T10:10:00Z","locked_cookware":["Cooking Pot"]}}"#)
        let conflict = try await tools.perform("plan_cooking_progress", argumentsJSON: "{}")
        let conflictingQuest = try await tools.perform("resolve_quest_dish", argumentsJSON: #"{"dish_clue":"Oat Broth"}"#)
        _ = try await tools.perform("record_cooking_report", argumentsJSON:
            #"{"report":{"report_id":"pot-rechecked","observed_at":"2026-03-01T10:15:00Z","cookware":["Cooking Pot"]}}"#)
        let checked = try await tools.perform("plan_cooking_progress", argumentsJSON: "{}")
        let checkedQuest = try await tools.perform("resolve_quest_dish", argumentsJSON: #"{"dish_clue":"Oat Broth"}"#)
        await local.close()

        XCTAssertTrue(locked.contains("Cookware · Cooking Pot: locked"), locked)
        XCTAssertTrue(locked.contains("No cook in this shortlist is covered"), locked)
        XCTAssertTrue(lockedQuest.contains("Unlock the Cooking Pot before cooking."), lockedQuest)
        XCTAssertTrue(lockedQuest.contains("Listed raw sell value for allocated ingredients: 6 Dough"), lockedQuest)
        XCTAssertTrue(unlocked.contains("Cookware · Cooking Pot: available"), unlocked)
        XCTAssertTrue(unlocked.contains("Proficiency first\n1 × Oat Broth"), unlocked)
        XCTAssertTrue(conflict.contains("Cookware · Cooking Pot: conflicting reports"), conflict)
        XCTAssertTrue(conflict.contains("pot-available, pot-conflict"), conflict)
        XCTAssertTrue(conflict.contains("No cook in this shortlist is covered"), conflict)
        XCTAssertTrue(conflictingQuest.contains("Check the Cooking Pot in game before cooking."), conflictingQuest)
        XCTAssertTrue(checked.contains("Proficiency first\n1 × Oat Broth"), checked)
        XCTAssertFalse(checkedQuest.contains("Unlock the Cooking Pot before cooking."), checkedQuest)
        XCTAssertFalse(checkedQuest.contains("Check the Cooking Pot in game before cooking."), checkedQuest)
    }

    func testNativeCookingKeepsOneTrialWhenANewerCapReportOmitsTheCount() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CookingCatalogueFixture.self]
        let guide = RecipeGuide(session: URLSession(configuration: config))
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        var goal = PlayGoal(title: "Make oat broth")
        goal.recipe = SavedRecipe(try await guide.recipe("oat-broth"))
        _ = try await journal.save(goal, in: scope)
        let observedAt = try XCTUnwrap(PlanetReading.instant(date))
        _ = try await journal.countIngredients([(goal.id, "material.101", 10)], in: scope, now: observedAt)
        _ = try await journal.recordRecipeBook([.init(uid: role.uid, server: role.server, recipeID: "recipe.101",
                                                     name: "Oat Broth", mark: .learned, observedAt: date)], in: scope)
        let local = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, recipes: guide)
        let tools = try await local.catalogue()
        _ = try await tools.perform("record_cooking_report", argumentsJSON:
            #"{"report":{"report_id":"three-left","observed_at":"2026-03-01T10:00:00Z","chef_level":6,"game_day":"test-day","dishes":{"recipe.101":{"remaining_today":3}}}}"#)
        let initial = try await tools.perform("plan_cooking_progress", argumentsJSON: #"{"game_day":"test-day"}"#)
        _ = try await tools.perform("record_cooking_report", argumentsJSON:
            #"{"report":{"report_id":"below-cap","observed_at":"2026-03-01T10:05:00Z","game_day":"test-day","dishes":{"recipe.101":{"daily_cap_reached":false}}}}"#)
        let trial = try await tools.perform("plan_cooking_progress", argumentsJSON: #"{"game_day":"test-day"}"#)
        _ = try await tools.perform("record_cooking_report", argumentsJSON:
            #"{"report":{"report_id":"two-left","observed_at":"2026-03-01T10:10:00Z","game_day":"test-day","dishes":{"recipe.101":{"remaining_today":2}}}}"#)
        let restored = try await tools.perform("plan_cooking_progress", argumentsJSON: #"{"game_day":"test-day"}"#)
        await local.close()

        XCTAssertTrue(initial.contains("Proficiency first\n3 × Oat Broth"), initial)
        XCTAssertTrue(trial.contains("Proficiency first\n1 × Oat Broth"), trial)
        XCTAssertTrue(trial.contains("remaining proficiency capacity is unknown"), trial)
        XCTAssertTrue(restored.contains("Proficiency first\n2 × Oat Broth"), restored)
    }

    func testConflictingDailyLimitsPauseOnlyOneDishUntilANewerReading() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CookingCatalogueFixture.self]
        let guide = RecipeGuide(session: URLSession(configuration: config))
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        var goal = PlayGoal(title: "Make oat broth")
        goal.recipe = SavedRecipe(try await guide.recipe("oat-broth"))
        _ = try await journal.save(goal, in: scope)
        let observedAt = try XCTUnwrap(PlanetReading.instant(date))
        _ = try await journal.countIngredients([(goal.id, "material.101", 10)], in: scope, now: observedAt)
        _ = try await journal.recordRecipeBook([.init(uid: role.uid, server: role.server, recipeID: "recipe.101",
                                                     name: "Oat Broth", mark: .learned, observedAt: date)], in: scope)
        let local = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, recipes: guide)
        let tools = try await local.catalogue()
        func record(_ id: String, _ minute: String, _ dish: String) async throws {
            _ = try await tools.perform("record_cooking_report", argumentsJSON: #"""
                {"report":{"report_id":"\#(id)","observed_at":"2026-03-01T10:\#(minute):00Z","source":"screenshot",
                 "game_day":"test-day","chef_level":6,"dishes":{"recipe.101":\#(dish)}}}
                """#)
        }
        func plan() async throws -> String {
            try await tools.perform("plan_cooking_progress", argumentsJSON: #"{"game_day":"test-day"}"#)
        }

        try await record("capped", "00", #"{"daily_cap_reached":true}"#)
        try await record("open", "00", #"{"daily_cap_reached":false}"#)
        let flags = try await plan()
        try await record("two-left", "05", #"{"remaining_today":2}"#)
        try await record("none-left", "05", #"{"remaining_today":0}"#)
        let counts = try await plan()
        try await record("capped-again", "10", #"{"daily_cap_reached":true}"#)
        try await record("one-left", "10", #"{"remaining_today":1}"#)
        let mixed = try await plan()
        try await record("newer", "15", #"{"remaining_today":2}"#)
        let restored = try await plan()
        let tomorrow = try await tools.perform("plan_cooking_progress", argumentsJSON: #"{"game_day":"day-two"}"#)
        await local.close()

        for (report, ids) in [(flags, "capped, open"), (counts, "none-left, two-left"), (mixed, "capped-again, one-left")] {
            XCTAssertTrue(report.contains("check today's conflicting limit reports"), report)
            XCTAssertTrue(report.contains(ids), report)
            XCTAssertTrue(report.contains("Proficiency first\n1 × Pear Soup"), report)
            XCTAssertFalse(report.contains("× Oat Broth"), report)
        }
        XCTAssertTrue(restored.contains("Proficiency first\n2 × Oat Broth"), restored)
        XCTAssertTrue(tomorrow.contains("Proficiency first\n1 × Oat Broth"), tomorrow)
    }

    func testCookingReportsKeepTheirScopeAndSurviveNativeAndPortableRestore() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("goals.json")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let other = PlayGoalScope(journalID: UUID(), role: .init(uid: "8", server: role.server))
        let journal = PlayGoalJournal(file: url)
        let first = try CookingReport.decodeReport(["report_id": "first", "observed_at": date, "chef_level": 6])
        let corrected = try CookingReport.decodeReport(["report_id": "first", "observed_at": date, "chef_level": 7])
        let saved = try await journal.recordCooking(first, in: scope)
        let conflicting = try await journal.recordCooking(corrected, in: scope)
        let correction = try await journal.recordCooking(corrected, correct: true, in: scope)
        XCTAssertTrue(saved)
        XCTAssertFalse(conflicting)
        XCTAssertTrue(correction)
        let reopened = PlayGoalJournal(file: url)
        let onDisk = try await reopened.read(scope)
        XCTAssertEqual(onDisk.cookingReports, [corrected])
        let otherPlan = try await reopened.read(other)
        XCTAssertTrue(otherPlan.cookingReports.isEmpty)
        let nativeFile = try await reopened.exportPlan(in: scope)
        let receiver = PlayGoalJournal()
        let native = try await receiver.previewPlan(nativeFile, in: scope)
        XCTAssertEqual(native.incoming.cookingReports, [corrected])
        let exported = try await reopened.exportPortablePlayer(in: scope)
        let portable = try await receiver.previewPortablePlayer(exported.data, in: scope)
        XCTAssertEqual(portable.plan.incoming.cookingReports, [corrected])
        let foreign = try await receiver.previewPortablePlayer(exported.data, in: other)
        XCTAssertTrue(foreign.plan.incoming.cookingReports.isEmpty)
        let forgotten = try await reopened.forgetCooking("first", in: scope)
        XCTAssertTrue(forgotten)
        let after = try await reopened.read(scope)
        XCTAssertTrue(after.cookingReports.isEmpty)
    }

    func testNativeCookingLooksForHarvestedIngredientsBeforePaging() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PagedCookingCatalogueFixture.self]
        let guide = RecipeGuide(session: URLSession(configuration: config))
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let packet = Data(#"""
        {"format":"petit-player-v3","exported_at":"\#(date)","goals":[],"observations":[],
         "crop_watches":[],"markets":{},"ingredient_counts":[
            {"uid":"7","server":"fixture","item_id":"crop.1","quantity":2,"observed_at":"\#(date)"}
         ]}
        """#.utf8)
        let preview = try await journal.previewPortablePlayer(packet, in: scope)
        _ = try await journal.restore(preview.plan)
        let report = try CookingReport.decodeReport(["report_id": "chef", "observed_at": date, "chef_level": 6])
        _ = try await journal.recordCooking(report, in: scope)
        let plan = try await journal.read(scope)
        let menu = try await guide.menu(chefLevel: nil, cookware: nil, offset: 0, bestPaidFirst: true, plan: plan)
        XCTAssertEqual(menu.dishes.map(\.id), ["recipe.210"])
        let choice = try XCTUnwrap(menu.choices(in: plan, bestPaidFirst: true).first)
        XCTAssertTrue(choice.saleComparison.contains("Catalogue base from 100 Dough"))
        XCTAssertTrue(choice.saleComparison.contains("Raw value unknown"))
        XCTAssertTrue(choice.saleComparison.contains("Cooked value unknown"))
        let one = try await guide.cookingProgress(in: plan, gameDay: nil, target: 8, reserving: ["crop.1": 1])
        let none = try await guide.cookingProgress(in: plan, gameDay: nil, target: 8, reserving: ["crop.1": 2])
        XCTAssertTrue(one.contains("Discovery first\n1 × Sample dish 10"), one)
        XCTAssertFalse(none.contains("Sample dish 10 [recipe.210]"), none)
        XCTAssertTrue(none.contains("No cook in this shortlist is covered"), none)
    }

    func testNativeCookingGuidePagesKeepTheTargetDayAndReserves() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PagedCookingCatalogueFixture.self]
        let guide = RecipeGuide(session: URLSession(configuration: config))
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let report = try CookingReport.decodeReport(["report_id": "first", "observed_at": date, "chef_level": 6])
        _ = try await journal.recordCooking(report, in: scope)
        let plan = try await journal.read(scope)
        let first = try await guide.cookingProgressPage(in: plan, gameDay: "March day", target: 8, reserving: ["material.101": 2])
        let next = try XCTUnwrap(first.nextOffset)
        let second = try await guide.cookingProgressPage(in: plan, gameDay: "March day", target: 8,
                                                       reserving: ["material.101": 2], offset: next)
        XCTAssertEqual(next, 8)
        XCTAssertNil(second.nextOffset)
        XCTAssertTrue(first.text.contains("Sample dish 1 [recipe.201]"), first.text)
        XCTAssertFalse(second.text.contains("Sample dish 1 [recipe.201]"), second.text)
        XCTAssertTrue(second.text.contains("Sample dish 9 [recipe.209]"), second.text)
        XCTAssertTrue(second.text.contains("Chef progression to Level 8\nGame day: March day"), second.text)
        XCTAssertTrue(second.text.contains("Set aside in both rotations: 2 × material.101"), second.text)
    }

    func testNativeCookingGuideRestartsTheShortlistWhenMoreRecipesCrossesReset() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PagedCookingCatalogueFixture.self]
        let guide = RecipeGuide(session: URLSession(configuration: config))
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let reset = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-03-01T05:00:00Z"))
        let observedAt = PlanetReading.exportTimestamp(reset.addingTimeInterval(-60))
        let report = try CookingReport.decodeReport([
            "report_id": "before-reset", "observed_at": observedAt, "chef_level": 6,
            "dishes": ["recipe.201": ["daily_cap_reached": true, "proficiency_percent": 47]]
        ])
        _ = try await journal.recordCooking(report, in: scope)
        let recipes = (1...10).map { number in
            RecipeBookEntry(uid: role.uid, server: role.server, recipeID: "recipe.\(200 + number)",
                            name: "Sample dish \(number)", mark: .learned, observedAt: observedAt)
        }
        _ = try await journal.recordRecipeBook(recipes, in: scope)
        let plan = try await journal.read(scope)
        let local = TimeZone(secondsFromGMT: 0)!
        let before = BeforeResetGuide(now: reset.addingTimeInterval(-1), server: .europe, localZone: local, reportedReset: nil)
        let after = BeforeResetGuide(now: reset, server: .europe, localZone: local, reportedReset: nil)
        let reserved = ["material.101": 2]

        let first = try await guide.cookingProgressPage(in: plan, gameDay: nil, target: 8, reserving: reserved, clock: before)
        let next = try XCTUnwrap(first.nextOffset)
        let sameDay = try await guide.cookingProgressPage(in: plan, gameDay: nil, target: 8, reserving: reserved,
                                                        offset: next, clock: before, previousGameDayStart: first.gameDayStart)
        let restarted = try await guide.cookingProgressPage(in: plan, gameDay: nil, target: 8, reserving: reserved,
                                                          offset: next, clock: after, previousGameDayStart: first.gameDayStart)

        XCTAssertFalse(first.text.contains("Sample dish 1 [recipe.201]"), first.text)
        XCTAssertTrue(sameDay.text.contains("wait for the in-game reset before progressing this dish"), sameDay.text)
        XCTAssertNil(sameDay.nextOffset)
        XCTAssertEqual(restarted.gameDayStart, reset)
        XCTAssertEqual(restarted.nextOffset, next)
        XCTAssertTrue(restarted.text.contains("Sample dish 1 [recipe.201]"), restarted.text)
        XCTAssertTrue(restarted.text.contains("Historical cap/counter readings exist [before-reset"), restarted.text)
        XCTAssertTrue(restarted.text.contains("Set aside in both rotations: 2 × material.101"), restarted.text)
    }

    func testNativeCookingToolContinuesWithinTheGameDayAndRestartsAfterReset() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PagedCookingCatalogueFixture.self]
        let guide = RecipeGuide(session: URLSession(configuration: config))
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let reset = Date.now.addingTimeInterval(-7200)
        let beforeReset = reset.addingTimeInterval(18_000)
        let nextReset = reset.addingTimeInterval(86_400)
        let observedAt = PlanetReading.exportTimestamp(reset.addingTimeInterval(-60))
        let report = try CookingReport.decodeReport([
            "report_id": "before-reset", "observed_at": observedAt, "chef_level": 6,
            "dishes": ["recipe.201": ["daily_cap_reached": true, "proficiency_percent": 47]]
        ])
        _ = try await journal.recordCooking(report, in: scope)
        let recipes = (1...10).map { number in
            RecipeBookEntry(uid: role.uid, server: role.server, recipeID: "recipe.\(200 + number)",
                            name: "Sample dish \(number)", mark: .learned, observedAt: observedAt)
        }
        _ = try await journal.recordRecipeBook(recipes, in: scope)
        let local = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, recipes: guide)
        let tools = try await local.catalogue()

        func check(resetAt: Date, continuing previous: [String: Any] = [:]) async throws -> String {
            var args = previous
            args["clock"] = ["next_reset_at": PlanetReading.exportTimestamp(resetAt)]
            args["target_level"] = 9
            args["set_aside"] = ["material.101": 2]
            let json = String(decoding: try JSONSerialization.data(withJSONObject: args), as: UTF8.self)
            return try await tools.perform("plan_cooking_progress", argumentsJSON: json)
        }

        let first = try await check(resetAt: beforeReset)
        let continuation = try first.split(separator: "\n").first { $0.hasPrefix("{") }.flatMap { line in
            try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
        }
        let previous = continuation ?? ["offset": 8]
        let sameDay = try await check(resetAt: beforeReset, continuing: previous)
        let restarted = try await check(resetAt: nextReset, continuing: previous)
        await local.close()

        XCTAssertFalse(first.contains("Sample dish 1 [recipe.201]"), first)
        XCTAssertTrue(sameDay.contains("wait for the in-game reset before progressing this dish"), sameDay)
        XCTAssertFalse(sameDay.contains("More recipe candidates"), sameDay)
        XCTAssertTrue(restarted.contains("Sample dish 1 [recipe.201]"), restarted)
        XCTAssertTrue(restarted.contains("Historical cap/counter readings exist [before-reset"), restarted)
        XCTAssertTrue(restarted.contains("Chef progression to Level 9"), restarted)
        XCTAssertTrue(restarted.contains("Set aside in both rotations: 2 × material.101"), restarted)
        XCTAssertEqual(continuation?["offset"] as? Int, 8)
        let previousStart = try XCTUnwrap(continuation?["previous_game_day_start"] as? String)
        XCTAssertEqual(PlanetReading.instant(previousStart), beforeReset.addingTimeInterval(-86_400))
    }
}

/// The public name list and price lists, so stacks get names and normal prices. Oat Broth takes Oats (item.101).
private final class NamedStacksFixture: CookingCatalogueFixture, @unchecked Sendable {
    override func startLoading() {
        switch request.url?.path {
        case "/v1/datasets/cooking":
            reply(#"""
            {"sections":[
              {"id":"chef-levels","rows":[{"level":8,"unlocks":{"eng":"Can discover Banquet Dishes"}}]},
              {"id":"proficiency","rows":[{"level":1,"from":0,"price":0},{"level":2,"from":10,"price":10},
                                          {"level":3,"from":50,"price":15},{"level":4,"from":100,"price":20}]},
              {"id":"dishes","rows":[
                {"chef":1,"type":{"eng":"Soup"},"priceLow":30,"category":{"eng":"Simple"},"dish":[{"ref":"recipe.101","name":{"eng":"Oat Broth"}}],"cookware":{"eng":"Cooking Pot"}},
                {"chef":2,"type":{"eng":"Dessert"},"priceLow":60,"category":{"eng":"Simple"},"dish":[{"ref":"recipe.102","name":{"eng":"Pear Soup"}}],"cookware":{"eng":"Cooking Pot"}}
              ]}
            ]}
            """#)
        case "/v1/search-index":
            reply(#"""
            [{"id":"recipe.101","kind":"recipe","slug":"oat-broth","name":"Oat Broth"},
             {"id":"recipe.102","kind":"recipe","slug":"pear-soup","name":"Pear Soup"},
             {"id":"item.101","kind":"item","name":"Oats"},{"id":"crop.7","kind":"crop","name":"Potato"},
             {"id":"crop.8","kind":"crop","name":"Wheat","alt":"Golden Wheat"},{"id":"item.9","kind":"item","name":"Stone"},
             {"id":"item.10","kind":"item","name":"Stone"}]
            """#)
        case "/v1/item":
            reply(#"[{"id":"item.101","name":{"eng":"Oats"},"sellPrice":12}]"#)
        case "/v1/recipe":
            reply(#"""
            [{"id":"recipe.101","slug":"oat-broth","name":{"eng":"Oat Broth"},"dish":{"cookware":{"eng":"Cooking Pot"},"source":{"type":"chef"},"slots":[
               {"label":{"eng":"Grain"},"qty":2,"options":[{"fits":[{"id":"item.101","name":{"eng":"Oats"}}]}]}]}},
             {"id":"recipe.102","slug":"pear-soup","name":{"eng":"Pear Soup"}}]
            """#)
        case "/v1/crop":
            reply(#"[{"id":"crop.7","name":{"eng":"Potato"},"sellPrice":{"value":20}},{"id":"crop.8","name":{"eng":"Wheat"},"sellPrice":6}]"#)
        case "/v1/recipe/oat-broth":
            reply(#"""
            {"id":"recipe.101","slug":"oat-broth","name":{"eng":"Oat Broth"},
             "dish":{"cookware":{"eng":"Cooking Pot"},"source":{"type":"chef"},"slots":[
               {"label":{"eng":"Grain"},"qty":2,"options":[{"fits":[{"id":"item.101","name":{"eng":"Oats"},"sellPrice":12}]}]}]}}
            """#)
        case "/v1/recipe/pear-soup":
            reply(#"""
            {"id":"recipe.102","slug":"pear-soup","name":{"eng":"Pear Soup"},
             "dish":{"cookware":{"eng":"Cooking Pot"},"source":{"type":"chef"},"slots":[
               {"label":{"eng":"Grain"},"qty":2,"options":[{"fits":[{"id":"item.101","name":{"eng":"Oats"},"sellPrice":12}]}]}]}}
            """#)
        default:
            super.startLoading()
        }
    }
}

final class SproutPersonalEvidenceTests: XCTestCase {
    private let role = PlanetReading.Role(uid: "7", server: "fixture")
    private let counted = "2026-03-01T10:00:00Z"

    private func session(bag: Int?, learned: Bool = false, chefLevel: Int? = nil) async throws
        -> (tools: LocalPlanetSession.Catalogue, journal: PlayGoalJournal, scope: PlayGoalScope, session: LocalPlanetSession) {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [NamedStacksFixture.self]
        let transport = URLSession(configuration: config)
        let guide = RecipeGuide(session: transport)
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        if let bag {
            let packet = Data(#"""
            {"format":"petit-player-v3","exported_at":"\#(counted)","goals":[],"observations":[],"markets":{},"crop_watches":[],
             "ingredient_counts":[{"uid":"7","server":"fixture","item_id":"item.101","quantity":\#(bag),"observed_at":"\#(counted)"}]}
            """#.utf8)
            let preview = try await journal.previewPortablePlayer(packet, in: scope)
            _ = try await journal.restore(preview.plan)
        }
        if learned {
            _ = try await journal.recordRecipeBook([.init(uid: role.uid, server: role.server, recipeID: "recipe.101",
                                                         name: "Oat Broth", mark: .learned, observedAt: counted)], in: scope)
        }
        let local = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, recipes: guide,
                                                       gradeReader: CatalogueReader(session: transport))
        let tools = try await local.catalogue()
        if let chefLevel {
            let recorded = try await tools.perform("record_cooking_report", argumentsJSON: #"""
            {"report":{"report_id":"first","observed_at":"\#(counted)","source":"screenshot","chef_level":\#(chefLevel),
                       "chef_xp":955,"chef_xp_target":980,"game_day":"March day"}}
            """#)
            XCTAssertTrue(recorded.contains("Saved cooking report first"), recorded)
        }
        return (tools, journal, scope, local)
    }

    func testTheGameDayIsSaidInWordsLikeTheServers() throws {
        let now = try XCTUnwrap(PlanetReading.instant("2026-03-01T04:20:00Z"))
        let clock = BeforeResetGuide(now: now, server: .europe, localZone: try XCTUnwrap(TimeZone(identifier: "Europe/Berlin")),
                                     reportedReset: nil)
        XCTAssertEqual(clock.inWords, "It is Sun 01 Mar 05:20 (Europe/Berlin). This game day began Sat 28 Feb 06:00 and the next reset is "
            + "Sun 01 Mar 06:00, in 0 h 40 min. Gifts, cooks and daily caps reported since it began still count for today.")
        let unknown = BeforeResetGuide(now: now, server: nil, localZone: .current, reportedReset: nil)
        XCTAssertNil(unknown.inWords)
    }

    func testSavedChefLevelIsNamedAndAGivenLevelWins() async throws {
        let (tools, journal, scope, local) = try await session(bag: 5, learned: true, chefLevel: 1)
        let saved = try await tools.perform("find_dishes_from_my_bag", argumentsJSON: #"{"browse":true}"#)
        XCTAssertTrue(saved.contains("Chef Level 1 · from your saved cooking report [first]"), saved)
        XCTAssertTrue(saved.contains("You may have levelled up since"), saved)
        XCTAssertTrue(saved.contains("1 level above your saved Chef Level 1"), saved)
        XCTAssertTrue(saved.contains("slug: pear-soup"), "A saved level marks dishes but does not hide them: " + saved)
        let given = try await tools.perform("find_dishes_from_my_bag", argumentsJSON: #"{"browse":true,"chef_level":1}"#)
        XCTAssertTrue(given.contains("Chef Level 1 · the level you gave."), given)
        XCTAssertFalse(given.contains("from your saved cooking report"), given)
        XCTAssertFalse(given.contains("slug: pear-soup"), given)
        let quest = try await tools.perform("resolve_quest_dish", argumentsJSON:
            #"{"dish_clue":"Pear Soup","chef_level":5,"set_aside":{"item.101":2}}"#)
        XCTAssertTrue(quest.contains("Chef Level 5 · the level you gave."), quest)
        XCTAssertTrue(quest.contains("Set aside in each comparison: 2 × Oats [item.101]"), quest)
        let after = try await journal.read(scope)
        XCTAssertNil(after.ingredientBag.first?.name, "Names are for the answer. Nothing is saved back.")
        await local.close()
    }

    func testDishTypesAndSaleComparisonUseTheSameBagForEachDish() async throws {
        let (tools, _, _, local) = try await session(bag: 2)
        let sweet = try await tools.perform("find_dishes_from_my_bag", argumentsJSON: #"{"dish_type":"something sweet"}"#)
        XCTAssertTrue(sweet.contains("slug: pear-soup"), sweet)
        XCTAssertFalse(sweet.contains("slug: oat-broth"), sweet)
        let soups = try await tools.perform("plan_dish_discoveries", argumentsJSON: #"{"dish_type":"Soup"}"#)
        XCTAssertTrue(soups.contains("slug: oat-broth"), soups)
        XCTAssertFalse(soups.contains("slug: pear-soup"), soups)
        _ = try await tools.perform("record_cooking_report", argumentsJSON: #"""
        {"report":{"report_id":"pear","observed_at":"\#(counted)","dishes":{"recipe.102":{"proficiency_tier":4}}}}
        """#)
        let answer = try await tools.perform("find_dishes_from_my_bag", argumentsJSON: #"{"best_paid_first":true}"#)
        let first = try XCTUnwrap(answer.range(of: "slug: pear-soup"))
        let second = try XCTUnwrap(answer.range(of: "slug: oat-broth"))
        XCTAssertLessThan(first.lowerBound, second.lowerBound)
        XCTAssertTrue(answer.contains("Raw · 24 Dough (2 × Oats) · Cooked ≈ 28.8 Dough · Difference ≈ +4.8 Dough · Reported proficiency +20%"), answer)
        XCTAssertTrue(answer.contains("Cooked ≈ 24–28.8 Dough · Difference ≈ 0 to +4.8 Dough · Proficiency bonus unknown"), answer)
        let short = try await tools.perform("find_dishes_from_my_bag", argumentsJSON:
            #"{"best_paid_first":true,"said_counts":[{"name":"Oats","quantity":1}]}"#)
        XCTAssertTrue(short.contains("Raw value unknown"), short)
        XCTAssertFalse(short.contains("Difference ≈"), short)
        let joined = try await tools.perform("find_dishes_from_my_bag", argumentsJSON:
            #"{"best_paid_first":true,"said_counts":[{"name":"Potatoes","quantity":1}]}"#)
        XCTAssertTrue(joined.contains("(2 × Oats)"), joined)
        let only = try await tools.perform("find_dishes_from_my_bag", argumentsJSON:
            #"{"best_paid_first":true,"said_counts":[{"name":"Potatoes","quantity":1}],"only_said_counts":true}"#)
        XCTAssertTrue(only.contains("1 × Potato"), only)
        XCTAssertFalse(only.contains("2 × Oats"), only)
        let mine = try await tools.perform("find_dishes_from_my_bag", argumentsJSON:
            #"{"best_paid_first":true,"said_counts":[{"name":"Oats"}],"only_said_counts":true}"#)
        XCTAssertTrue(mine.contains("Saved count used · Oats"), mine)
        XCTAssertTrue(mine.contains("(2 × Oats)"), mine)
        let unnamed = try? await tools.perform("find_dishes_from_my_bag", argumentsJSON: #"{"only_said_counts":true}"#)
        XCTAssertNil(unnamed)
        await local.close()
    }

    func testCountsSaidInChatFindDishesWithoutSavingAnything() async throws {
        let (tools, journal, scope, local) = try await session(bag: nil)
        let answer = try await tools.perform("find_dishes_from_my_bag", argumentsJSON: #"""
        {"said_counts":[{"name":"Oats","quantity":3},{"name":"Potatoes","quantity":5},{"name":"Stone","quantity":1},
                        {"name":"Mystery","quantity":2}]}
        """#)
        XCTAssertTrue(answer.contains("3 × Oats [item.101]"), answer)
        XCTAssertTrue(answer.contains("5 × Potato [crop.7]"), "English plurals match their singular names: " + answer)
        XCTAssertTrue(answer.contains("Stone · could mean Stone · "), "Two items with one name stay unresolved: " + answer)
        XCTAssertTrue(answer.contains("Mystery · no exact match in the public list"), answer)
        XCTAssertTrue(answer.contains("slug: oat-broth"), answer)
        XCTAssertTrue(answer.contains("Nothing was saved"), answer)
        let after = try await journal.read(scope)
        XCTAssertTrue(after.ingredientBag.isEmpty)
        let unsaid = try await tools.perform("find_dishes_from_my_bag", argumentsJSON: #"{"said_counts":[{"name":"Oats"}]}"#)
        XCTAssertTrue(unsaid.contains("so 4 each is assumed · Oats"), unsaid)
        XCTAssertTrue(unsaid.contains("4 × Oats [item.101]"), unsaid)
        let invalid = try? await tools.perform("find_dishes_from_my_bag", argumentsJSON: #"{"said_counts":[{"name":"Oats","quantity":-1}]}"#)
        XCTAssertNil(invalid)
        await local.close()
    }

    func testANamedHarvestIsPricedAtNormalCataloguePrices() async throws {
        let (tools, _, _, local) = try await session(bag: nil)
        let answer = try await tools.perform("get_normal_sell_prices", argumentsJSON: #"""
        {"harvest":[{"crop":"Potato","quantity":4},{"crop":"item.101","quantity":2},{"crop":"Mystery","quantity":1}]}
        """#)
        XCTAssertTrue(answer.contains("not a current bid. Today's shop or a visiting buyer may pay differently."), answer)
        XCTAssertTrue(answer.contains("Potato [crop.7] · 4 counted · 20 each · 4 to sell · 80 Dough"), answer)
        XCTAssertTrue(answer.contains("Oats [item.101] · 2 counted · 12 each · 2 to sell · 24 Dough"), answer)
        XCTAssertTrue(answer.contains("Normal total if the rest is sold · 104 Dough"), answer)
        XCTAssertTrue(answer.contains("Not matched · Mystery"), answer)
        XCTAssertLessThan(try XCTUnwrap(answer.range(of: "Potato [crop.7]")).lowerBound,
                          try XCTUnwrap(answer.range(of: "Oats [item.101]")).lowerBound)
        await local.close()
    }

    func testRecordedSurplusKeepsOneCookOfEachLearnedDishAndSaysWhy() async throws {
        let (tools, journal, scope, local) = try await session(bag: 5, learned: true)
        let answer = try await tools.perform("get_normal_sell_prices", argumentsJSON: #"{"keep":{"item.101":3}}"#)
        XCTAssertTrue(answer.contains("Oats [item.101] · 5 counted · 12 each · keep 3 · 2 to sell · 24 Dough"), answer)
        XCTAssertTrue(answer.contains("Oat Broth (learned dish)"), answer)
        XCTAssertTrue(answer.contains("your minimum"), answer)
        let plain = try await tools.perform("get_normal_sell_prices", argumentsJSON: "{}")
        XCTAssertTrue(plain.contains("Oats [item.101] · 5 counted · 12 each · keep 2 · 3 to sell · 36 Dough"), plain)
        let bag = try await tools.perform("review_bag_space", argumentsJSON: "{}")
        XCTAssertTrue(bag.contains("keep 2 for Oat Broth") && bag.contains("3 spare"), bag)
        try await journal.recordGift(ReportedGift(name: "Vale", gift: "item.101", timing: .instant(.now)), in: scope)
        let gifted = try await tools.perform("get_normal_sell_prices", argumentsJSON: "{}")
        XCTAssertTrue(gifted.contains("Oats [item.101] · 5 counted · 12 each · Recount after"), gifted)
        XCTAssertTrue(gifted.contains("Normal total if the rest is sold · 0 Dough"), gifted)
        await local.close()
    }
}
