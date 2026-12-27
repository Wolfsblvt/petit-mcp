import Foundation
@testable import PlanetCore
import XCTest

final class GameplayParityTests: XCTestCase {
    func testMuseumMarksKeepPlanetAndDateSeparateFromDiscovery() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "sample-outing", withExtension: "json", subdirectory: "Fixtures"))
        let guide = try JSONDecoder().decode(CreatureGuide.self, from: Data(contentsOf: url))
        let creature = try XCTUnwrap(guide.directory.museumMatch("critter.1"))
        let role = PlanetReading.Role(uid: "123", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let other = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let now = Date.now.addingTimeInterval(-120)
        let undonated = MuseumDonation(role: role, creature: creature, mark: .notDonated, source: .screenshot, at: now)
        let donated = MuseumDonation(role: role, creature: creature, mark: .donated, source: .playerReport, at: now.addingTimeInterval(30))
        _ = try await journal.recordMuseumDonations([undonated], in: scope)
        let first = try await journal.read(scope)
        XCTAssertEqual(first.museumOutingNotes(in: guide.directory).first?.portableEntryID, creature.id)
        XCTAssertTrue(first.collectionNotes.isEmpty)
        _ = try await journal.recordMuseumDonations([donated], in: scope)
        let stale = try await journal.recordMuseumDonations([undonated], in: scope)
        XCTAssertEqual(stale, 0)
        let saved = try await journal.read(scope)
        XCTAssertEqual(saved.museumDonations, [donated])
        XCTAssertTrue(saved.museumOutingNotes(in: guide.directory).isEmpty)
        let foreign = try await journal.read(other)
        XCTAssertTrue(foreign.museumDonations.isEmpty)
    }

    func testVignetteRankPreservesUnknownAndFlexibleRequirements() throws {
        let data = Data(#"{"sections":[{"id":"eco","columns":[{"key":"name"},{"key":"items"},{"key":"other"}],"rows":[{"name":"Unknown setup","items":[{"name":{"eng":"Other"},"ref":"furniture.2","qty":1}]},{"name":"Counted setup","items":[{"name":{"eng":"Bench"},"ref":"furniture.1","qty":2}],"other":"Shrub x 2"}]}]}"#.utf8)
        let table = try JSONDecoder().decode(ReferenceTable.self, from: data)
        let bag = #"{"goals":[],"reportedIngredients":[{"itemID":"furniture.1","name":"Bench","quantity":1,"observedAt":0}]}"#
        let plan = try JSONDecoder().decode(PlayGoals.self, from: Data(bag.utf8))
        let candidates = table.vignetteCandidates(in: plan)
        XCTAssertEqual(candidates.first?.available, 1)
        XCTAssertEqual(candidates.first?.missing, 1)
        XCTAssertEqual(candidates.first?.flexible, true)
        XCTAssertEqual(candidates.last?.unknown, 1)
        XCTAssertEqual(candidates.last?.missing, 0)
        let later = Date.now.addingTimeInterval(90).timeIntervalSinceReferenceDate
        let futureBag = bag.replacingOccurrences(of: #""observedAt":0"#, with: #""observedAt":\#(later)"#)
        let futurePlan = try JSONDecoder().decode(PlayGoals.self, from: Data(futureBag.utf8))
        let future = try XCTUnwrap(table.vignetteCandidates(in: futurePlan).first { $0.name == "Counted setup" })
        XCTAssertEqual(future.available, 0)
        XCTAssertEqual(future.unknown, 2)
        XCTAssertTrue(future.evidence.contains { $0.contains("dated after this plan") })
    }

    func testCookingCategoryCluesDoNotInventReactionsOrRecipeKnowledge() throws {
        let visit = NeighborGuide.Visit(neighbor: .init(id: "neighbor.1", slug: "example", name: ["eng": "Example"]),
            birthday: nil, gifts: [.init(id: "recipe.2", title: "Disliked tart", reaction: .disliked)],
            namesUnavailable: false, marketIDs: [:], profileFacts: ["Also likes: Desserts", "Also dislikes: Dishes containing fish"])
        let book = DishGuide(dishes: [
            .init(id: "recipe.1", name: "Tart", slug: "tart", level: 1, cookware: "Oven", dishType: "Dessert"),
            .init(id: "recipe.2", name: "Disliked tart", slug: "disliked", level: 1, cookware: "Oven", dishType: "Dessert"),
            .init(id: "recipe.3", name: "Fish tart", slug: "fish-tart", level: 1, cookware: "Oven", ingredients: ["fish"], dishType: "Dessert")
        ])
        let plan = PlayGoals()
        let alternatives = visit.cookingAlternatives(in: book, plan: plan)
        XCTAssertEqual(alternatives.map(\.id), ["recipe.1", "recipe.3"])
        XCTAssertEqual(alternatives.last?.avoidClues, ["dishes containing fish"])
        XCTAssertTrue(alternatives.first?.report.contains("Individual reaction unknown") == true)
        XCTAssertTrue(visit.cookingAlternatives(in: book, plan: plan, learnedOnly: true).isEmpty)
    }
}
