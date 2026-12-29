import Foundation
@testable import PlanetCore
import PlanetTools
import XCTest

private final class SetupCatalogue: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let body: String
        switch request.url?.path {
        case "/v1/datasets/vignettes":
            body = #"{"sections":[{"id":"eco","columns":[{"key":"name"},{"key":"number"},{"key":"items"}],"rows":[{"name":{"eng":"Sample Garden","deu":"Muster-Garten"},"number":9001,"items":[{"name":{"eng":"Bench","deu":"Bank"},"ref":"furniture.1","qty":2}]}]}]}"#
        case "/v1/datasets":
            body = #"[{"key":"vignettes","title":{"eng":"Vignettes","deu":"Vignetten"},"intro":{"eng":"Small scenes to build.","deu":"Kleine Szenen zum Bauen."}},{"key":"icons","title":{"eng":"Icons"}}]"#
        case "/v1/entities" where request.url?.query == "ids=furniture.1&langs=eng":
            body = #"[{"id":"furniture.1","name":{"eng":"Bench"}}]"#
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class GameplayParityTests: XCTestCase {
    func testGalaxiesHaveTheirGameNamesInGerman() throws {
        let german = try XCTUnwrap(PlayerPassage.render(identifier: "de", locale: Locale(identifier: "de_DE")) { passage in
            CatchGuide.Region.allCases.map { $0.title(copy: .passage(passage)) }.joined(separator: " · ")
        })
        XCTAssertEqual(german, "Hexia · Taffeh · Sternenmeer")
        XCTAssertEqual(CatchGuide.Region.starsea.title(copy: .tool), "Starsea")
    }

    func testReferenceTablesReadInThePlayersLanguageWithoutCatalogueIDs() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SetupCatalogue.self]
        let reader = CatalogueReader(session: URLSession(configuration: config))
        let listings = try await reader.referenceTables(language: "deu")
        XCTAssertEqual(listings.map { $0.name(language: "deu") }, ["Vignetten", "Icons"])
        XCTAssertEqual(listings.first?.detail(language: "deu"), "Kleine Szenen zum Bauen.")
        XCTAssertEqual(ReferenceTable.filter(listings, query: "szenen").map(\.key), ["vignettes"])
        XCTAssertEqual(ReferenceTable.filter(listings, query: "scenes").map(\.key), ["vignettes"])

        let table = try await reader.referenceTable("vignettes", language: "deu")
        let row = try XCTUnwrap(table.matches(query: "muster").first)
        XCTAssertEqual(row.fields.first?.value, "Sample Garden")
        let shown = row.displayFields.map { $0.displayValue(copy: .player) }
        XCTAssertEqual(shown.first, "Muster-Garten")
        XCTAssertTrue(shown.last?.hasSuffix("× Bank") == true, shown.joined(separator: " · "))
        XCTAssertFalse(shown.joined().contains("furniture.1"))
    }

    func testNamedGiftAfterImportRequiresASetupRecount() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [SetupCatalogue.self]
        let transport = URLSession(configuration: config)
        let reader = CatalogueReader(session: transport)
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "7", server: "fixture"))
        let journal = PlayGoalJournal()
        let packet = Data(#"""
        {"format":"petit-player-v3","exported_at":"2026-03-01T10:00:00Z","goals":[],"observations":[],
         "crop_watches":[],"markets":{},"ingredient_counts":[
            {"uid":"7","server":"fixture","item_id":"furniture.1","quantity":2,"observed_at":"2026-03-01T10:00:00Z"}
         ]}
        """#.utf8)
        let preview = try await journal.previewPortablePlayer(packet, in: scope)
        _ = try await journal.restore(preview.plan)
        try await journal.recordGift(.init(name: "Vale", gift: "Bench",
                                           timing: .day(date: "2026-03-01", timeZone: "Europe/Berlin")), in: scope)
        let plan = try await journal.read(scope)
        let table = try await reader.referenceTable("vignettes")
        let setup = try XCTUnwrap(table.matches(query: "Sample Garden").first?.vignetteGoal(readAt: .now)?.setup)
        let local = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal,
                                                       recipes: RecipeGuide(session: transport), gradeReader: reader,
                                                       displayAdviceCards: true)
        let tools = try await local.catalogue()
        let trip = try await tools.perform("plan_gathering_trip", argumentsJSON: #"{"targets":{"furniture.1":2}}"#)
        let ranked = try await tools.reply("discover_vignettes", argumentsJSON: "{}")
        let named = try await tools.reply("plan_vignette", argumentsJSON: #"{"name":"Sample Garden"}"#)
        let unavailable = try await RecipeGuide(session: transport).gathering(targets: ["furniture.1": 2], in: plan, sample: true)
        XCTAssertTrue(unavailable.contains("Check the item name against the later gift"), unavailable)
        XCTAssertFalse(unavailable.contains("covered by saved count"), unavailable)
        let unchanged = try await journal.read(scope)
        XCTAssertEqual(unchanged, plan)
        try await journal.recordGift(.init(name: "Vale", gift: "Lamp",
                                           timing: .day(date: "2026-03-01", timeZone: "Europe/Berlin")), in: scope)
        let unrelated = try await tools.perform("plan_gathering_trip", argumentsJSON: #"{"targets":{"furniture.1":2}}"#)
        await local.close()
        XCTAssertTrue(unrelated.contains("covered by saved count"), unrelated)
        XCTAssertFalse(unrelated.contains("Recount"), unrelated)
        XCTAssertTrue(setup.comparisonReport(in: plan).contains("Recount"))
        XCTAssertTrue(ranked.text.contains("0 of 2 exact units counted · 0 known short · 2 unchecked"), ranked.text)
        for reply in [ranked, named] {
            XCTAssertTrue(reply.text.contains("9001"), reply.text)
            XCTAssertFalse(reply.displayText.contains("9001"), reply.displayText)
            XCTAssertFalse(reply.displayText.contains("furniture.1"), reply.displayText)
            XCTAssertFalse(reply.displayText.contains("plan_vignette"), reply.displayText)
        }
        let row = try XCTUnwrap(table.matches(query: "Sample Garden").first)
        let german = try XCTUnwrap(PlayerPassage.render(identifier: "de", locale: Locale(identifier: "de_DE")) {
            row.vignetteReport(language: "deu", copy: .passage($0))
        })
        XCTAssertTrue(german.contains("Szene") && german.contains("Bank"), german)
        XCTAssertFalse(german.contains("furniture.1") || german.contains("9001"), german)
        let note = try XCTUnwrap(PlayerPassage.render(identifier: "de", locale: Locale(identifier: "de_DE")) { passage in
            let goal = row.vignetteGoal(readAt: .now, language: "deu", copy: .passage(passage))
            let note = goal?.note ?? ""
            XCTAssertEqual(goal?.setup?.publishedVignetteNote(note, copy: .passage(passage)), note)
            return note
        })
        XCTAssertTrue(note.contains("Bank") && note.contains("Prüfe vor dem Aufbau"), note)
        XCTAssertFalse(note.contains("furniture.1") || note.contains("9001") || note.contains("Published reference"), note)
        // The player switches the app to English afterwards. The note is still the guide's, not their own.
        XCTAssertEqual(row.vignetteGoal(readAt: .now)?.setup?.publishedVignetteNote(note, copy: .tool), note)
        XCTAssertNil(row.vignetteGoal(readAt: .now)?.setup?.publishedVignetteNote("Bench by the pond", copy: .tool))
        let stored = try XCTUnwrap(row.vignetteGoal(readAt: .now)?.note)
        XCTAssertTrue(stored.hasSuffix("before building."), stored)
        for report in [trip, named.text] {
            XCTAssertTrue(report.contains("Recount"), report)
            XCTAssertFalse(report.contains("covered by saved count"), report)
        }
    }

    func testMuseumTripChecksTheNamedGiftBeforeUsingAnImportedCount() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureGuides.self]
        let reader = CatalogueReader(session: URLSession(configuration: config))
        let guide = try await CreatureGuide.load(using: reader)
        let creature = try XCTUnwrap(guide.directory.museumMatch("critter.1"))
        let role = PlanetReading.Role(uid: "7", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let packet = Data(#"""
        {"format":"petit-player-v3","exported_at":"2026-03-01T10:00:00Z","goals":[],"observations":[],
         "crop_watches":[],"markets":{},"ingredient_counts":[
            {"uid":"7","server":"fixture","item_id":"critter.1","quantity":1,"observed_at":"2026-03-01T10:00:00Z"}
         ]}
        """#.utf8)
        let preview = try await journal.previewPortablePlayer(packet, in: scope)
        _ = try await journal.restore(preview.plan)
        let mark = MuseumDonation(role: role, creature: creature, mark: .notDonated, source: .playerReport, at: .now)
        _ = try await journal.recordMuseumDonations([mark], in: scope)
        let local = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, gradeReader: reader)
        let tools = try await local.catalogue()
        let before = try await tools.perform("plan_saved_museum_donations", argumentsJSON: "{}")
        try await journal.recordGift(.init(name: "Vale", gift: creature.title,
                                           timing: .day(date: "2026-03-01", timeZone: "Europe/Berlin")), in: scope)
        let after = try await tools.perform("plan_saved_museum_donations", argumentsJSON: "{}")
        await local.close()
        XCTAssertTrue(before.contains("1 counted"), before)
        XCTAssertTrue(after.contains("Recount"), after)
        XCTAssertTrue(after.contains(creature.title), after)
        XCTAssertTrue(after.contains("1 marked not donated"), after)
    }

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
        let setup = try XCTUnwrap(future.match.vignetteGoal(readAt: .now)?.setup)
        XCTAssertTrue(setup.comparisonReport(in: futurePlan).contains("dated after this plan"))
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
        let shown = try XCTUnwrap(alternatives.last?.playerReport)
        XCTAssertTrue(shown.contains("May dislike · "))
        XCTAssertFalse(shown.contains("recipe.3"), "The dish list names the dish without its catalogue ID.")
        XCTAssertTrue(visit.cookingAlternatives(in: book, plan: plan, learnedOnly: true).isEmpty)
    }
}
