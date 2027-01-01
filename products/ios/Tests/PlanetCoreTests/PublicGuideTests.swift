import Foundation
@testable import PlanetCore
import PlanetTools
import XCTest

final class FixtureGuides: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let fixtures = [OmnidexRewards.source: "sample-omnidex",
                        FarmingGuide.source: "sample-farming", CropTable.source: "sample-seeds",
                        URL(string: "https://api.miracleparade.com/v1/datasets/crop-grades?langs=deu,eng")!: "sample-seeds",
                        URL(string: "https://api.miracleparade.com/v1/critter?langs=eng")!: "sample-outing",
                        URL(string: "https://api.miracleparade.com/v1/islet?langs=eng")!: "sample-outing",
                        URL(string: "https://api.miracleparade.com/v1/datasets/vignettes?langs=eng")!: "sample-vignette-leads",
                        MemoGuide.source: "sample-memos", DailyGuide.source: "sample-daily",
                        URL(string: "https://api.miracleparade.com/v1/datasets/calendar?langs=eng")!: "sample-reset-calendar",
                        SnowfallGuide.source: "sample-snowfall", RedeemCodes.source: "sample-redeem-codes",
                        URL(string: "https://api.miracleparade.com/v1/datasets/islets?langs=eng")!: "sample-voyage-islets",
                        URL(string: "https://api.miracleparade.com/v1/forage?langs=eng")!: "sample-voyage-trees",
                        URL(string: "https://api.miracleparade.com/v1/datasets/hair-dye?langs=eng")!: "sample-hair-dye",
                        URL(string: "https://api.miracleparade.com/v1/datasets/hair-dye?langs=deu,eng")!: "sample-hair-dye",
                        URL(string: "https://api.miracleparade.com/v1/datasets/flower-breeding?langs=eng")!: "sample-flowers",
                        URL(string: "https://api.miracleparade.com/v1/datasets/flower-breeding?langs=deu,eng")!: "sample-flowers",
                        URL(string: "https://api.miracleparade.com/v1/datasets/shops?langs=eng")!: "sample-flower-shop",
                        URL(string: "https://api.miracleparade.com/v1/datasets/shops?langs=deu,eng")!: "sample-flower-shop",
                        VoyageGuide.skillsSource: "sample-voyage-companions"]
        guard let url = request.url, let fixture = fixtures[url], !request.httpShouldHandleCookies,
              let file = Bundle.module.url(forResource: fixture, withExtension: "json", subdirectory: "Fixtures"),
              let data = try? Data(contentsOf: file) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        if fixture == "sample-outing" {
            let key = url.lastPathComponent == "critter" ? "creatures" : "islets"
            guard let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rows = body[key], let response = try? JSONSerialization.data(withJSONObject: rows) else {
                client?.urlProtocol(self, didFailWithError: URLError(.cannotDecodeContentData))
                return
            }
            client?.urlProtocol(self, didLoad: response)
        } else {
            client?.urlProtocol(self, didLoad: data)
        }
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class PublicGuideTests: XCTestCase {
    func testCookingScreenshotSuggestionsRequireAnExplicitLabelAndAgreeingReadings() {
        let clear = CookingReport.screenshotSuggestions(["Cooking book", "Chef Level 3", "CHEF XP: 40 / 100", "75 / 80"])
        XCTAssertEqual(clear.level, 3)
        XCTAssertEqual(clear.xp, 40)
        XCTAssertEqual(clear.target, 100)

        let conflicting = CookingReport.screenshotSuggestions(["Chef level 3", "Chef level 4", "Chef XP 40 / 100", "Chef XP 90 / 100"])
        XCTAssertNil(conflicting.level)
        XCTAssertNil(conflicting.xp)
        XCTAssertNil(conflicting.target)

        let unlabeled = CookingReport.screenshotSuggestions(["Level 3", "40 / 100"])
        XCTAssertNil(unlabeled.level)
        XCTAssertNil(unlabeled.xp)
        XCTAssertNil(unlabeled.target)
    }

    private func fixtureReader() -> CatalogueReader {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureGuides.self]
        return CatalogueReader(session: URLSession(configuration: config))
    }

    func testGermanFlowerSeedSuggestionKeepsItsShopKeyWithoutAListing() async throws {
        let reader = fixtureReader()
        let guide = try await reader.flowerBreedingGuide(language: "deu")
        let rose = try XCTUnwrap(guide.matches("Blaue Edelrose").first)
        let step = try XCTUnwrap(guide.path(to: rose.id, plan: PlayGoals()).first)
        let seed = try XCTUnwrap(step.seedSuggestion)
        XCTAssertEqual(seed.englishName, "Blue Mooncycle Rose Seeds")
        XCTAssertEqual(seed.name, "Samen einer blauen Edelrose")
        XCTAssertEqual(seed.quantity, 1)

        let table = try await CropTable.load(using: reader, language: "deu")
        let offers = try await table.seedOffers(using: reader)
        XCTAssertFalse(offers.contains { $0.englishName == seed.englishName })
        let estimate = table.seedEstimate([seed.englishName: 3], availableDough: 10,
                                          seedOffers: offers, suggestedSeedNames: [seed.englishName: seed.name])
        XCTAssertTrue(estimate.lines.contains { $0.contains("3 × " + seed.name) && $0.contains("price unknown") })
        XCTAssertTrue(estimate.lines.contains { $0.contains("Known subtotal") })
        XCTAssertNil(estimate.fundingGap)
    }

    func testPickedFlowersDoNotReduceWholePlantOrSeedNeeds() async throws {
        let guide = try await fixtureReader().flowerBreedingGuide(language: "eng")
        let coral = try XCTUnwrap(guide.matches("Coral Lily").first)
        var plan = PlayGoals()
        plan.reportedIngredients = [BagCrop(itemID: "forage.1", name: "White Lily", quantity: 1, observedAt: .now)]
        let steps = try guide.path(to: coral.id, plan: plan)
        let parent = try XCTUnwrap(steps.first)
        XCTAssertEqual(parent.needed, 2)
        XCTAssertEqual(parent.counted, 1)
        XCTAssertNil(parent.plantsInBed)
        XCTAssertEqual(parent.seedSuggestion?.quantity, 2)

        let partial = try guide.path(to: coral.id, plan: plan, plantsInBed: ["forage.1": 1])
        XCTAssertEqual(partial.first?.seedSuggestion?.quantity, 1)
        XCTAssertEqual(partial.first?.counted, 1)
        let complete = try guide.path(to: coral.id, plan: plan, plantsInBed: ["forage.1": 2])
        XCTAssertNil(complete.first?.seedSuggestion)
    }

    func testVoyageUsesReportedDockingsAndCrewWithoutInferringAccessFromTheCatalogue() async throws {
        let reader = fixtureReader()
        let guide = try await VoyageGuide.load(using: reader)
        let now = try XCTUnwrap(PlanetReading.instant("2027-01-08T01:00:00Z"))
        let plan = try guide.plan(.init(voyageUnlocked: true, anchors: 1, plannedLandings: 2, zone: "hexia-h83",
            destination: "Sample Quartz", dockableIslets: ["Moon Ore Islet"], companions: ["Nim", "Pip", "Maybe"],
            observedAt: "2027-01-08T00:50:00Z"), at: now)
        XCTAssertEqual(plan.destinations.map(\.islet.name), ["Moon Ore Islet"])
        XCTAssertEqual(plan.destinations.first?.access, .reportedDockable)
        XCTAssertEqual(plan.shortage, 1)
        XCTAssertNil(plan.remaining)
        XCTAssertEqual(plan.skill, .mining)
        XCTAssertEqual(plan.crew.map(\.name), ["Nim"])
        XCTAssertEqual(plan.companions.map(\.name), ["Nim", "Pip"])
        XCTAssertEqual(plan.unmatchedCompanions, ["Maybe"])
        XCTAssertEqual(plan.observedAt, "2027-01-08T00:50:00Z")
        let gated = try guide.plan(.init(voyageUnlocked: true, anchors: 2, zone: "hexia-h83",
                                         destination: "Pebble Pond Islet", distinctLandings: 7), at: now)
        XCTAssertEqual(gated.destinations.first?.access, .moreDistinctLandings)
        let noChart = try guide.plan(.init(voyageUnlocked: true, anchors: 2, zone: "hexia-h83",
                                           destination: "Pebble Pond Islet", distinctLandings: 8), at: now)
        XCTAssertEqual(noChart.destinations.first?.access, .checkChart)
        let closed = try guide.plan(.init(anchors: 2, destination: "Sample Lantern",
                                          dockableIslets: ["Encounter: Lantern Bay"]), at: Snowfall.end)
        XCTAssertEqual(closed.destinations.first?.access, .seasonEnded)
        XCTAssertEqual(closed.destinations.first?.seasonEnd, Snowfall.end)

        let session = try await LocalPlanetSession.openGuides(gradeReader: reader, displayAdviceCards: true)
        let tools = try await session.catalogue()
        let reply = try await tools.reply("plan_starsea_voyage", argumentsJSON: #"{"report":{"anchors":0,"destination":"Moon Ore Islet","companions":["Nim"]}}"#)
        let answer = reply.text
        XCTAssertTrue(answer.contains("Find 1 more Star Anchor"), answer)
        XCTAssertTrue(answer.contains("Nim · Enthusiast"), answer)
        XCTAssertFalse(answer.contains("Vale · Expert"), answer)
        XCTAssertFalse(reply.displayText.contains("plan_snowfall_invitation"), reply.displayText)
        for value in ["Moon Ore Islet", "Nim"] {
            XCTAssertTrue(reply.displayText.contains(value), reply.displayText)
        }
        await session.close()
    }

    func testWhichIsletTonightUsesTheOpenPlanetAndChart() async throws {
        let reader = fixtureReader()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "42", server: "fixture"))
        let journal = PlayGoalJournal()
        try await journal.recordCollection("Blue fin", category: .creatures, state: .wanted,
                                           replacing: nil, in: scope, catalogueID: "critter.1")
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, gradeReader: reader)
        let tools = try await session.catalogue()
        let name = "plan_starsea_voyage"
        XCTAssertTrue(tools.selectionIndex.contains(name + " · Which islet"))
        XCTAssertTrue(SproutVoice.gameplayInstructions(in: tools, selected: [name]).contains("what to bring"))
        let answer = try await tools.perform(name, argumentsJSON: #"""
        {"language":"eng","report":{"voyage_unlocked":true,"anchors":1,"planet_hour":22,"season":"summer","weather":"rain",
        "dockable_islets":["Moon Ore Islet","Pebble Pond Islet"]}}
        """#)
        XCTAssertTrue(answer.contains("First choice · Pebble Pond Islet"), answer)
        XCTAssertTrue(answer.contains("Blue fin · wanted") && answer.contains("Leaving after summer"), answer)
        XCTAssertTrue(answer.contains("fishing rod") && answer.contains("Alternative · Moon Ore Islet"), answer)
        let guide = try await VoyageGuide.load(using: reader)
        let trip = try await guide.tonight(.init(voyageUnlocked: true, anchors: 0,
            dockableIslets: ["Moon Ore Islet"], companions: ["Nim"], season: .summer, weather: .rain, planetHour: 22),
            saved: journal.read(scope), reader: reader, language: "eng", at: .now)
        XCTAssertEqual(trip.choices.map(\.destination.islet.name), ["Moon Ore Islet"])
        XCTAssertEqual(trip.chartStops.map(\.islet.name), ["Moon Ore Islet"])
        XCTAssertEqual(trip.choices.first?.bring, "mattock")
        XCTAssertEqual(trip.plan.shortage, 1)
        XCTAssertEqual(trip.plan.crew.map(\.name), ["Nim"])
        await session.close()
    }

    func testVoyageWithoutAPlanetChecksTheWindowAndDoesNotInventDockings() async throws {
        let session = try await LocalPlanetSession.openGuides(gradeReader: fixtureReader())
        let tools = try await session.catalogue()
        let name = "plan_starsea_voyage"
        let possible = try await tools.perform(name, argumentsJSON: #"{"language":"eng","report":{"want":["Blue fin"]}}"#)
        XCTAssertTrue(possible.contains("Check in-game hour, season, weather"), possible)
        XCTAssertTrue(possible.contains("Check the current chart"), possible)
        let blocked = try await tools.perform(name, argumentsJSON: #"{"language":"eng","report":{"want":["Blue fin"],"planet_hour":12}}"#)
        XCTAssertFalse(blocked.contains("First choice"), blocked)
        XCTAssertTrue(blocked.contains("Outside the listed Starsea windows"), blocked)
        await session.close()
    }

    func testWoodLeadsToTheIsletWithItsTree() async throws {
        let session = try await LocalPlanetSession.openGuides(gradeReader: fixtureReader())
        let tools = try await session.catalogue()
        let name = "plan_starsea_voyage"
        for request in [#"{"report":{"want":["Willow Wood"]}}"#, #"{"report":{"destination":"Willow Wood"}}"#] {
            let answer = try await tools.perform(name, argumentsJSON: request)
            XCTAssertTrue(answer.contains("First choice · Moon Ore Islet"), answer)
            XCTAssertTrue(answer.contains("Willow Wood · chop Sample Willow · requested"), answer)
            XCTAssertTrue(answer.contains("Bring one Star Anchor, mattock and free bag space."), answer)
        }
        let unlisted = try await tools.perform(name, argumentsJSON: #"{"report":{"want":["Emberwood"]}}"#)
        XCTAssertFalse(unlisted.contains("First choice"), unlisted)
        XCTAssertTrue(unlisted.contains("Emberwood drops when you chop Ember Tree 27%. The catalogue places these trees in the Taffeh galaxy."), unlisted)
        await session.close()
    }

    func testVoyageChecksAnchorPurchasesAndCarryingCapacity() async throws {
        let reader = fixtureReader()
        let guide = try await VoyageGuide.load(using: reader)
        let first = try guide.plan(.init(voyageUnlocked: false, anchors: 0, plannedLandings: 5))
        XCTAssertTrue(first.actions[0].contains("two free"))
        XCTAssertEqual(first.shortage, 5)
        let split = try guide.plan(.init(voyageUnlocked: true, anchors: 10, plannedLandings: 11))
        XCTAssertTrue(split.actions[0].contains("another departure"))
        let invalid = try guide.plan(.init(voyageUnlocked: true, anchors: 11))
        XCTAssertNil(invalid.remaining)
        XCTAssertNil(invalid.shortage)
        XCTAssertTrue(invalid.actions[0].contains("Recount"))
        let session = try await LocalPlanetSession.openGuides(gradeReader: reader)
        let tools = try await session.catalogue()
        let answer = try await tools.perform("plan_starsea_voyage", argumentsJSON: #"""
        {"report":{"voyage_unlocked":true,"anchors":1,"planned_landings":5,"destination":"Moon Ore Islet",
                   "dockable_islets":["Moon Ore Islet"],"companions":["Nim"]}}
        """#)
        await session.close()
        XCTAssertTrue(answer.contains("4 more needed"), answer)
        XCTAssertTrue(answer.contains("more than one day"), answer)
        XCTAssertTrue(answer.contains("fewer landings"), answer)
        XCTAssertTrue(answer.contains("three per day at 300 Footprints each"), answer)
        XCTAssertTrue(answer.contains("Nim · Enthusiast"), answer)
        XCTAssertFalse(answer.contains("Prepare to dock"), answer)
    }

    func testRedeemCodeChecksExpireAtTheirPublishedOffsetAndKeepUncertainReports() async throws {
        let reader = fixtureReader()
        let guide = try await RedeemCodes.load(using: reader)
        let earlier = try XCTUnwrap(PlanetReading.instant("2026-03-11T23:59:59Z"))
        let deadline = try XCTUnwrap(PlanetReading.instant("2026-03-12T00:00:00Z"))
        let candidates = guide.entries(at: earlier)
        XCTAssertEqual(candidates.map(\.code), ["SAMPLEWINDOW", "SAMPLEFUTURE", "SAMPLEUNKNOWN"])
        XCTAssertEqual(candidates.map(\.status), [.previouslyVerified, .unconfirmed, .unconfirmed])
        XCTAssertEqual(candidates[0].verifiedOn, "2026-03-09")
        XCTAssertEqual(candidates[0].expiry, deadline)
        XCTAssertEqual(candidates[0].redeemURL?.absoluteString, "https://planet.hoyoverse.com/en-us/redeem?code=SAMPLEWINDOW")
        XCTAssertEqual(candidates[2].deadlineLabel, "Listed deadline unclear")
        XCTAssertFalse(guide.entries(at: deadline).contains { $0.code == "SAMPLEWINDOW" })
        XCTAssertEqual(guide.entries(code: "SAMPLEWINDOW", at: deadline).first?.status, .expired)
        XCTAssertNil(guide.entries(code: "SAMPLEWINDOW", at: deadline).first?.redeemURL)
        XCTAssertEqual(guide.entries(code: "SAMPLELIMIT", at: deadline).first?.status, .fullyClaimed)

        let session = try await LocalPlanetSession.openGuides(gradeReader: reader)
        let tools = try await session.catalogue()
        let answer = try await tools.perform("list_redeem_codes", argumentsJSON: #"{"code":" samplewindow "}"#)
        XCTAssertTrue(answer.contains("SAMPLEWINDOW · Expired"), answer)
        XCTAssertTrue(answer.contains("Checked 2026-03-10"), answer)
        XCTAssertTrue(answer.contains("Listed deadline 2026-03-12T00:00:00Z"), answer)
        XCTAssertTrue(SproutVoice.gameplayInstructions(in: tools).contains("list_redeem_codes"))
        await session.close()
    }

    func testCropCareKeepsUnknownConditionsSeparateFromReportedProblems() async throws {
        let guide = try await FarmingGuide.load(using: fixtureReader())
        let dry = guide.plan(grade: .plump, skill: 2, watered: false, pests: nil, crop: " Sunbean ")
        XCTAssertEqual(dry.care, ["Water this plot. A dry stage reduces quality.", "Check the plant for pests. Protect the seedlings."])
        XCTAssertTrue(dry.target.contains("Your level meets the requirement."))
        XCTAssertEqual(dry.nextLevel, ["Farming Skill 3", "Grow twelve sprouts.", "Make garden mix.", "Sun seeds × 3", "Unlocks Sunbean trellis."])
        XCTAssertEqual(dry.yieldSteps, ["50 yield points · More chance of an extra harvest."])
        XCTAssertEqual(dry.pestRiskSteps, ["15 pest points · \(0.1.formatted(.percent)) chance"])
        XCTAssertEqual(dry.fertilizers.count, 1)
        XCTAssertTrue(dry.fertilizers[0].contains("Only before flowering."))
        let clear = guide.plan(grade: .regular, skill: nil, watered: true, pests: false)
        XCTAssertEqual(clear.care, ["Watered and free of pests at this stage."])
        XCTAssertTrue(clear.nextLevel.isEmpty)
        XCTAssertTrue(clear.fertilizers.isEmpty)
        XCTAssertTrue(clear.yieldSteps.isEmpty)
        XCTAssertTrue(clear.pestRiskSteps.isEmpty)
        XCTAssertTrue(guide.plan(grade: .stunted, skill: nil, watered: false, pests: true).care.isEmpty)
    }

    func testPlotToolLooksUpEveryMatchingGradeAndKeepsThePlayersReportLocal() async throws {
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), gradeReader: fixtureReader())
        let catalogue = try await session.catalogue()
        let answer = try await catalogue.perform("plan_crop_care", argumentsJSON:
            #"{"crop":" sunBEAN ","target_grade":"radiant_crown","farming_skill":2,"pests_present":true}"#)
        XCTAssertTrue(answer.contains("Check whether you watered this stage."))
        XCTAssertTrue(answer.contains("Remove the pests."))
        XCTAssertTrue(answer.contains("Requires Farming Skill 13."))
        XCTAssertTrue(answer.contains("Level up first."))
        XCTAssertTrue(answer.contains("Seed price · 7 Dough"))
        XCTAssertTrue(answer.contains("Growth stages · 2"))
        XCTAssertTrue(answer.contains("Copper Sunbean, Silver Sunbean"))
        XCTAssertTrue(answer.contains("50 yield points · More chance of an extra harvest."))
        XCTAssertTrue(answer.contains("Unlocks Sunbean trellis."))
        let unknown = try await catalogue.perform("plan_crop_care", argumentsJSON: #"{"crop":"other"}"#)
        XCTAssertTrue(unknown.contains("Choose one crop: Sunbean"))
        XCTAssertFalse(unknown.contains("Seed price"))
        XCTAssertFalse(unknown.contains("yield points"))
        await session.close()
    }

    func testDoughBelongsToOnePlanetAndOnlyProvidesADefaultBudget() async throws {
        let journal = PlayGoalJournal()
        let role = PlanetReading.Role(uid: "7", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, gradeReader: fixtureReader(),
                                                        displayAdviceCards: true)
        let catalogue = try await session.catalogue()
        let unknown = try await session.answer("get_recorded_wallet")
        XCTAssertTrue(unknown.contains("No Dough count"), unknown)
        let saved = try await journal.recordDough(0, replacing: nil, in: scope, now: Date(timeIntervalSince1970: 0))
        let reply = try await session.reply("get_recorded_wallet")
        let count = reply.text
        XCTAssertTrue(count.contains("0 Dough · player count · 1970-01-01T00:00:00Z"), count)
        XCTAssertTrue(reply.displayText.contains("0"), reply.displayText)
        let toolText = try await catalogue.perform("get_recorded_wallet", argumentsJSON: "{}")
        XCTAssertEqual(toolText, count)
        let trip = try await catalogue.perform("plan_seed_shopping", argumentsJSON:
            #"{"crops":{"Sunbean":2},"available_dough":12}"#)
        XCTAssertTrue(trip.contains("short by 2"), trip)
        XCTAssertTrue(trip.contains("Trip budget · 12 Dough"), trip)
        XCTAssertTrue(trip.contains("Keep 1 × Sunbean · 7 Dough total · 5 left"), trip)
        XCTAssertFalse(trip.contains("player count"))
        let wallet = try await catalogue.perform("get_recorded_wallet", argumentsJSON: #"{"language":"fra"}"#)
        XCTAssertTrue(wallet.contains("0 Sous · player count"), wallet)
        let seeds = try await catalogue.perform("plan_seed_planting", argumentsJSON:
            #"{"language":"deu","targets":{"Sunbean":2},"seed_counts":{"Sunbean":0},"available_dough":12}"#)
        XCTAssertTrue(seeds.contains("14 Moneten") && seeds.contains("7 Moneten total · 5 left"), seeds)
        XCTAssertFalse(seeds.contains("Dough"), seeds)
        let estimate = try await catalogue.perform("plan_seed_shopping", argumentsJSON: #"{"crops":{"Sunbean":2}}"#)
        XCTAssertTrue(estimate.contains("short by 14"), estimate)
        XCTAssertFalse(estimate.contains("plan_bag_sale"))
        XCTAssertTrue(estimate.contains("0 Dough · player count · 1970-01-01T00:00:00Z"), estimate)
        XCTAssertFalse(estimate.contains("Skip Sunbean"))
        let other = try await journal.read(.init(journalID: UUID(), role: role))
        XCTAssertNil(other.dough)
        let otherRole = PlayGoalScope(journalID: try XCTUnwrap(scope.journalID), role: .init(uid: "8", server: "fixture"))
        let neighbor = try await journal.read(otherRole)
        XCTAssertNil(neighbor.dough)
        let corrected = try await journal.recordDough(45, replacing: saved.dough, in: scope)
        do {
            try await journal.recordDough(nil, replacing: saved.dough, in: scope)
            XCTFail("An older window removed the corrected count")
        } catch PlayGoalJournal.InputError.supersededCount {}
        let forgotten = try await journal.recordDough(nil, replacing: corrected.dough, in: scope)
        XCTAssertNil(forgotten.dough)
        do {
            try await journal.recordDough(-1, replacing: nil, in: scope)
            XCTFail("Accepted negative Dough")
        } catch PlayGoalJournal.InputError.invalidBagCount {}
        do {
            try await journal.recordDough(1, replacing: nil, in: .personal)
            XCTFail("Stored a planet balance on the device plan")
        } catch PlayGoalJournal.InputError.invalidBagCount {}
        await session.close()
    }

    func testHairDyeIsDiscoverableAndKeepsSpokenCountsForOneAnswer() async throws {
        let session = try await LocalPlanetSession.openGuides(gradeReader: fixtureReader())
        let tools = try await session.catalogue()
        let name = "plan_hair_dye"
        XCTAssertTrue(tools.selectionIndex.contains(name))
        XCTAssertTrue(tools.index.contains("lavender hair"))
        XCTAssertTrue(SproutVoice.gameplayInstructions(in: tools, selected: [name]).contains(name))
        let lavender = try await tools.perform(name, argumentsJSON: #"{"target":"lavender","language":"eng"}"#)
        XCTAssertTrue(lavender.contains("Purple") && lavender.contains("Red + Blue") && lavender.contains("Pink + Blue"), lavender)
        XCTAssertTrue(lavender.contains("random") && lavender.contains("Spellbubbles") && lavender.contains("plan_flower_breeding"))
        let spoken = try await tools.perform(name, argumentsJSON: #"{"language":"eng","said_counts":[{"name":"white lilies","quantity":40},{"name":"red roses","quantity":30}]}"#)
        XCTAssertTrue(spoken.contains("White + Red → Pink") && spoken.contains("if confirmed"), spoken)
        XCTAssertFalse(spoken.contains("ready with"))
        let next = try await tools.perform(name, argumentsJSON: #"{"language":"eng"}"#)
        XCTAssertTrue(next.contains("Give flower names and counts"), next)
        await session.close()
    }

    func testHairDyeUsesOpenPlanDatesAndKeepsUnknownFlowersDistinctFromZero() async throws {
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "123", server: "fixture"))
        let date = Date(timeIntervalSince1970: 0)
        _ = try await journal.recordCrop(itemID: "forage.1", name: "White Lily", quantity: 40, in: scope, now: date)
        _ = try await journal.recordCrop(itemID: "forage.2", name: "Red Sunflower", quantity: 30, in: scope, now: date)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, gradeReader: fixtureReader())
        let tools = try await session.catalogue()
        let result = try await tools.perform("plan_hair_dye", argumentsJSON: #"{"language":"deu"}"#)
        XCTAssertTrue(result.contains("Weiß + Rot → Rosatöne") && result.contains("30 × Weiße Lilie"), result)
        XCTAssertTrue(result.contains("1970-01-01") && result.contains("unknown"), result)
        let mixed = try await tools.perform("plan_hair_dye", argumentsJSON: #"{"language":"eng","said_counts":[{"name":"Twin Bell","quantity":4},{"name":"Ruby Bell","quantity":3}]}"#)
        XCTAssertTrue(mixed.contains("check mixed rarities"), mixed)
        XCTAssertFalse(mixed.contains("ready with"))
        let saved = try await tools.perform("plan_hair_dye", argumentsJSON: #"{"language":"eng"}"#)
        XCTAssertTrue(saved.contains("30 × Red Sunflower"), saved)
        await session.close()
    }

    func testFlowerQuestionShowsSeedChoicesAndTracesSharedParentsLocally() async throws {
        let session = try await LocalPlanetSession.openGuides(gradeReader: fixtureReader(), displayAdviceCards: true)
        let tools = try await session.catalogue()
        let name = "plan_flower_breeding"
        XCTAssertTrue(tools.contains(name))
        let instructions = SproutVoice.gameplayInstructions(in: tools)
        XCTAssertTrue(instructions.contains("How do I start breeding flowers?") && instructions.contains(name))
        let beginner = try await tools.perform(name, argumentsJSON: #"{"language":"eng"}"#)
        XCTAssertTrue(beginner.contains("No listed cross is confirmed") && beginner.contains("https://gamewith.jp/petitplanet/582799"), beginner)
        let choices = try await tools.perform(name, argumentsJSON: #"{"target":"purple","language":"eng"}"#)
        XCTAssertTrue(choices.contains("leave an empty space beside them") && choices.contains("water both flowers each day"), choices)
        XCTAssertTrue(choices.contains("chance, not a schedule") && choices.contains("https://gamewith.jp/petitplanet/582799"), choices)
        XCTAssertTrue(choices.contains("Purple Lily Seeds") && choices.contains("Purple Rose Seeds"), choices)
        XCTAssertTrue(choices.contains("2 Dough each") && choices.contains("Uncounted"), choices)
        XCTAssertFalse(choices.contains(" · breed ") || choices.contains(" · If needed, breed "), choices)
        XCTAssertTrue(choices.contains("no listed parent pair") && choices.contains("no published shop listing found"), choices)
        XCTAssertTrue(choices.contains("dig up and transplant a whole plant"), choices)
        let answer = try await tools.reply(name, argumentsJSON: #"{"target":"Samtblume","language":"deu"}"#)
        let path = answer.text
        XCTAssertTrue(path.contains("water both flowers each day"), path)
        XCTAssertTrue(answer.displayText.contains("https://gamewith.jp/petitplanet/582799"), answer.displayText)
        XCTAssertTrue(answer.displayText.contains("https://wiki.biligame.com/xbgd/"), answer.displayText)
        XCTAssertTrue(path.contains("2 × Weiße Lilie") && path.contains("several tries"), path)
        XCTAssertEqual(path.components(separatedBy: "Korallenlilie [forage.3]").count, 2)
        let coral = try XCTUnwrap(path.range(of: "Korallenlilie [forage.3]"))
        let pink = try XCTUnwrap(path.range(of: "Rosa Lilie [forage.4]"))
        XCTAssertLessThan(coral.lowerBound, pink.lowerBound)
        XCTAssertTrue(answer.displayText.contains("2 × Weiße Lilie"), answer.displayText)
        XCTAssertFalse(answer.displayText.contains("forage."), answer.displayText)
        await session.close()
    }

    func testNativeFlowerGuideUsesWholePlantsForCrossesAndKeepsBagEvidence() async throws {
        let reader = fixtureReader()
        let guide = try await reader.flowerBreedingGuide(language: "eng")
        let blue = guide.matches("blue flower")
        XCTAssertGreaterThan(blue.count, 1)
        XCTAssertTrue(blue.contains { $0.name == "Sky Blue Bellflower" })
        XCTAssertTrue(blue.contains { $0.name == "Blue Mooncycle Rose" })

        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "123", server: "fixture"))
        let date = Date(timeIntervalSince1970: 0)
        _ = try await journal.recordCrop(itemID: "forage.1", name: "White Lily", quantity: 2, in: scope, now: date)
        let plan = try await journal.read(scope)
        let crosses = guide.possibleCrosses()
        XCTAssertFalse(crosses.contains { $0.result.name == "Coral Lily" })
        let crossesFromGarden = guide.possibleCrosses(plantsInBed: ["forage.1": 2])
        XCTAssertTrue(crossesFromGarden.contains { $0.first.name == "White Lily" && $0.second.name == "White Lily" && $0.result.name == "Coral Lily" })

        let path = try guide.path(to: "forage.4", plan: plan)
        XCTAssertEqual(path.map(\.flower.name), ["White Lily", "Coral Lily", "Purple Lily", "Pink Lily"])
        XCTAssertEqual(path.first?.needed, 2)
        XCTAssertEqual(path.first?.counted, 2)
        XCTAssertNil(path.first?.plantsInBed)
        let plantedPath = try guide.path(to: "forage.4", plan: plan, plantsInBed: ["forage.1": 1])
        XCTAssertEqual(plantedPath.first?.plantsInBed, 1)
        XCTAssertEqual(plantedPath.first?.seedSuggestion?.quantity, 1)
        XCTAssertEqual(path.first?.evidence.contains(AdviceLanguage.player.stamp(date)), true)
        XCTAssertEqual(path.last?.parents?.map(\.name), ["Coral Lily", "Purple Lily"])

        let german = try await reader.flowerBreedingGuide(language: "deu")
        XCTAssertTrue(german.matches("blue flower").contains { $0.name == "Himmelblaue Glockenblume" })
    }

    func testBlueFlowerQuestionsKeepBlueSpeciesAsSeparateLocalizedChoices() async throws {
        let session = try await LocalPlanetSession.openGuides(gradeReader: fixtureReader())
        let tools = try await session.catalogue()
        for target in ["blue flower", "blue flowers", "blaue", "blaue Blume", "blaue Blumen"] {
            let answer = try await tools.perform("plan_flower_breeding",
                argumentsJSON: #"{"target":"\#(target)","language":"deu"}"#)
            XCTAssertTrue(answer.contains("Which flower do you want?"), answer)
            XCTAssertTrue(answer.contains("Himmelblaue Glockenblume"), answer)
            XCTAssertTrue(answer.contains("Blaue Edelrose"), answer)
            XCTAssertTrue(answer.contains("Gelbe Glockenblume") && answer.contains("Türkise Glockenblume"), answer)
        }
        await session.close()
    }

    func testBellflowerParentsShowTheirOwnHexiaSourceAndKeepTheirPair() async throws {
        let reader = fixtureReader()
        let guide = try await reader.flowerBreedingGuide(language: "deu")
        let steps = try guide.path(to: "forage.56214", plan: PlayGoals(), plantsInBed: ["forage.52061": 0])
        let shops = try await reader.flowerSeedShopNames(language: "deu")
        let parents = steps.filter { $0.flower.id != "forage.56214" }
        XCTAssertEqual(parents.map(\.flower.name), ["Gelbe Glockenblume", "Türkise Glockenblume"])
        XCTAssertEqual(parents.compactMap { $0.flower.hexiaSeedSource?.lastPathComponent },
                       ["yellow-bellflower-seeds", "teal-bellflower-seeds"])
        XCTAssertFalse(parents.contains { $0.flower.hasShopOffer(in: shops) })

        let result = try await reader.flowerPlanAnswer(target: "forage.56214", language: "deu", plan: nil,
                                                      showPlayer: false, plantsInBed: ["forage.52061": 0])
        XCTAssertTrue(result.text.contains("Gelbe Glockenblume + Türkise Glockenblume"), result.text)
        XCTAssertTrue(result.text.contains("a chance to find these seeds in Hexia"), result.text)
        XCTAssertTrue(result.text.contains("dig up and transplant a whole plant"), result.text)
    }

    func testFlowerPairsUseExplicitPlantsAndKeepBagReservationsSeparate() async throws {
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "123", server: "fixture"))
        let date = Date(timeIntervalSince1970: 0)
        _ = try await journal.recordCrop(itemID: "forage.1", name: "White Lily", quantity: 2, in: scope, now: date)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, gradeReader: fixtureReader())
        let tools = try await session.catalogue()
        let name = "plan_flower_breeding"
        let pickedOnly = try await tools.perform(name, argumentsJSON: #"{"language":"eng"}"#)
        XCTAssertTrue(pickedOnly.contains("No listed cross is confirmed"), pickedOnly)
        let ready = try await tools.perform(name, argumentsJSON: #"{"language":"eng","plants_in_bed":{"forage.1":2}}"#)
        XCTAssertTrue(ready.contains("2 × White Lily → Coral Lily"), ready)
        let guide = try await LocalPlanetSession.openGuides(gradeReader: fixtureReader())
        let other = try await guide.catalogue().perform(name, argumentsJSON: #"{"language":"eng"}"#)
        XCTAssertTrue(other.contains("No listed cross is confirmed"), other)
        var goal = PlayGoal(title: "Garden")
        let flower = try JSONDecoder().decode(ReferenceTable.ItemReference.self,
            from: Data(#"{"ref":"forage.1","name":{"eng":"White Lily"}}"#.utf8))
        goal.setup = SavedSetup(capturedAt: date, items: [.init(reference: flower, quantity: 1)])
        _ = try await journal.save(goal, in: scope)
        let after = try await tools.perform(name, argumentsJSON: #"{"target":"Coral Lily","language":"eng","plants_in_bed":{"forage.1":1}}"#)
        XCTAssertTrue(after.contains("1970-01-01") && after.contains("1 reserved") && after.contains("short by 1"), after)
        await guide.close()
        await session.close()
    }

    func testNativeCropBreedingCombinesAReportedLayoutAndPublicCareWithoutOpeningAPlan() async throws {
        let session = try await LocalPlanetSession.openGuides(gradeReader: fixtureReader())
        let catalogue = try await session.catalogue()
        XCTAssertTrue(catalogue.contains("plan_crop_breeding"))
        let answer = try await catalogue.perform("plan_crop_breeding", argumentsJSON: #"""
        {"crop":"Sunbean","target_grade":"radiant_crown","field":{
          "source":"screenshot","observed_at":"2026-03-08T06:00:00+00:00","farming_skill":13,
          "watered_this_stage":false,"pests_present":true,"seeds_on_hand":1,"tiles":[
            {"row":0,"column":0,"state":"ripe","crop":"Sunbean","grade":"plump"},
            {"row":1,"column":1,"state":"ripe","crop":"sunbean","grade":"strange"},
            {"row":0,"column":1,"state":"empty"},
            {"row":1,"column":0,"state":"growing","crop":"Sunbean"},
            {"row":0,"column":2,"state":"ripe","crop":"Sunbean","grade":"regular"},
            {"row":2,"column":1,"state":"ripe","crop":"Moonbean","grade":"plump"}
          ]}}
        """#)
        XCTAssertTrue(answer.contains("Screenshot · 2026-03-08T06:00:00+00:00"), answer)
        XCTAssertTrue(answer.contains("Sow if you have seeds · row 0, column 1"), answer)
        XCTAssertTrue(answer.contains("Leave the seedling growing · row 1, column 0"), answer)
        XCTAssertTrue(answer.contains("Ordinary ripe crops to harvest · row 0, column 2"), answer)
        XCTAssertTrue(answer.contains("Protect ripe Strange plants at row 1, column 1"), answer)
        XCTAssertTrue(answer.contains("Reported seeds cover 1 of the empty candidate tiles."), answer)
        XCTAssertTrue(answer.contains("Requires Farming Skill 13."), answer)
        XCTAssertTrue(answer.contains("Orange plants nearby favor Copper Sunbean."), answer)
        XCTAssertFalse(answer.contains("Midnight Moonbean"), answer)
        XCTAssertTrue(answer.contains("Water this plot."), answer)
        XCTAssertTrue(answer.contains("Remove the pests."), answer)
        let start = try await catalogue.perform("plan_crop_breeding", argumentsJSON: #"{"crop":"Sunbean"}"#)
        XCTAssertTrue(start.contains("First grow both parents from the same crop."), start)
        XCTAssertTrue(start.contains("Leave one ripe Plump and one ripe Strange plant standing."), start)
        XCTAssertTrue(start.contains("Dreamcrown"), start)
        await session.close()
    }

    func testAssistantReopensOnlyAnExactSavedCropFieldOnItsPlanet() async throws {
        let journalID = UUID()
        let scope = PlayGoalScope(journalID: journalID, role: .init(uid: "123", server: "fixture"))
        let foreign = PlayGoalScope(journalID: journalID, role: .init(uid: "124", server: "fixture"))
        let journal = PlayGoalJournal()
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, gradeReader: fixtureReader())
        let other = try await LocalPlanetSession.open(in: foreign, readings: [], goals: journal, gradeReader: fixtureReader())
        let tools = try await session.catalogue()
        let foreignTools = try await other.catalogue()
        let id = UUID().uuidString
        let snapshot = #"""
        {"report_id":"\#(id)","name":"Orchard bed","crop":"Sunbean","target_grade":"radiant_crown","field":{
          "source":"screenshot","observed_at":"2026-03-08T06:00:00+02:00","seeds_on_hand":1,"tiles":[
            {"row":0,"column":0,"state":"ripe","crop":"Sunbean","grade":"plump"},
            {"row":1,"column":1,"state":"ripe","crop":"Sunbean","grade":"strange"},
            {"row":0,"column":1,"state":"empty"},{"row":1,"column":0,"state":"unknown"}]}}
        """#
        _ = try await tools.perform("record_crop_field_report", argumentsJSON: #"{"report":\#(snapshot)}"#)
        let named = try await tools.perform("list_crop_field_reports", argumentsJSON: #"{"report_id":"\#(id)"}"#)
        let report = try JSONDecoder().decode(CropFieldReport.Saved.self, from: Data(named.utf8))
        XCTAssertEqual(report.field.observedAt, "2026-03-08T06:00:00+02:00")
        let saved = try await tools.perform("plan_crop_breeding", argumentsJSON: #"{"saved_report_id":"\#(id)"}"#)
        XCTAssertTrue(saved.contains("Saved bed · Orchard bed"), saved)
        XCTAssertTrue(saved.contains("Check the current field"), saved)
        XCTAssertTrue(saved.contains("Check unclear tiles"), saved)
        let empty = try await foreignTools.perform("list_crop_field_reports", argumentsJSON: "{}")
        XCTAssertFalse(empty.contains("Orchard bed"), empty)
        await session.close()
        await other.close()
    }

    func testCropReportKeepsDugUpPlantsHarvestedProduceAndUnknownSoilSeparate() throws {
        let plan = { (extra: String, tileList: String) in
            let data = Data("""
                {"harvested_produce":{"strange":3},\(extra)"tiles":[\(tileList)]}
                """.utf8)
            return try JSONDecoder().decode(CropFieldReport.self, from: data).plan(crop: "Sunbean")
        }
        let tiles = """
            {"row":0,"column":0,"state":"ripe","crop":"Sunbean","grade":"plump"},
            {"row":0,"column":1,"state":"empty"},
            {"row":1,"column":0,"state":"empty"},
            {"row":1,"column":1,"state":"empty"}
            """
        let produceOnly = try plan("", tiles)
        XCTAssertNil(produceOnly.replanting)
        XCTAssertEqual(produceOnly.gradesToFind, [.strange])
        let wholePlant = try plan(#""dug_up_plants":{"strange":1},"#, tiles)
        let replanting = try XCTUnwrap(wholePlant.replanting)
        XCTAssertEqual(replanting.moves.count, 1)
        XCTAssertEqual(replanting.moves.first?.parent.grade, .strange)
        XCTAssertNil(replanting.moves.first?.fromTile)
        XCTAssertEqual(replanting.sowAfterReplanting.count, 2)
        XCTAssertTrue(wholePlant.candidates.isEmpty)

        let sparse = try plan("", """
            {"row":0,"column":0,"state":"ripe","crop":"Sunbean","grade":"plump"},
            {"row":0,"column":1,"state":"ripe","crop":"Sunbean","grade":"strange"},
            {"row":1,"column":0,"state":"empty"}
            """)
        XCTAssertTrue(sparse.candidates.isEmpty)
        XCTAssertTrue(sparse.checkTiles.contains { $0.row == 1 && $0.column == 1 })
    }

    func testNativeFieldGridChecksUnknownTilesInsideTheGridAndSowsOnlyAfterConfirmation() async throws {
        typealias Tile = CropFieldReport.Tile
        let plump = Tile(position: .init(row: 1, column: 1), state: .ripe, crop: "Sunbean", grade: .plump)
        let strange = Tile(position: .init(row: 1, column: 2), state: .ripe, crop: "Sunbean", grade: .strange)
        let check = CropFieldReport.Position(row: 2, column: 1)
        let seedling = Tile(position: .init(row: 2, column: 2), state: .growing, crop: "Sunbean")
        let reader = fixtureReader()
        let unclear = try await CropBreedingAdvice.preview(crop: "Sunbean", target: .radiantCrown,
            field: .init(tiles: [plump, strange, .init(position: check, state: .unknown), seedling], source: .playerReport),
            includeUnreportedTiles: false, reader: reader)
        XCTAssertEqual(unclear.layout.checkTiles, [check])
        XCTAssertTrue(unclear.layout.candidates.isEmpty)
        XCTAssertEqual(unclear.layout.parents.map(\.tile), [plump.position, strange.position])

        let confirmed = try await CropBreedingAdvice.preview(crop: "Sunbean", target: .radiantCrown,
            field: .init(tiles: [plump, strange, .init(position: check, state: .empty), seedling],
                         source: .screenshot, observedAt: "2026-03-08T06:00:00Z", farmingSkill: 13, seedsOnHand: 1),
            includeUnreportedTiles: false, reader: reader)
        XCTAssertTrue(confirmed.layout.checkTiles.isEmpty)
        XCTAssertEqual(confirmed.layout.candidates.map(\.tile), [check, seedling.position])
        XCTAssertEqual(confirmed.layout.candidates.map(\.action), [.sow, .keepGrowing])
        XCTAssertEqual(confirmed.layout.seedBudget, 1)
        XCTAssertTrue(confirmed.text.contains("Requires Farming Skill 13."), confirmed.text)
    }

    func testNativeBeforeResetRanksTheSavedBidBeforeTheSeparateGameDeadline() async throws {
        let now = try XCTUnwrap(PlanetReading.instant("2026-12-27T04:50:00Z"))
        var board = CropBoard(observedAt: now, rowsSeen: 1,
                              offers: [.init(itemID: "8", code: "SampleBuyer", unitPrice: 9, name: "Sunbean")])
        board.endsAt = now.addingTimeInterval(300)
        let shop = HomeShopReading(observedAt: now, endsAt: now.addingTimeInterval(480),
                                   bids: [.init(itemID: "8", name: "Sunbean", unitPrice: 5)], board: board)
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(),
                                                        homeShop: shop, gradeReader: fixtureReader(), samplePrices: true)
        let tools = try await session.catalogue()
        XCTAssertTrue(tools.contains("plan_before_reset"))
        let answer = try await tools.perform("plan_before_reset", argumentsJSON: #"""
        {"clock":{"game_server":"europe","local_timezone":"America/New_York"},"minutes":12,
         "snow":{"snow_on_ground":true,"built_this_game_day":1,"snowmen_placed":7},
         "checklist":{"source":"screenshot","observed_at":"2026-12-26T20:00:00Z","tasks":[
           {"board":"footprints","title":"Garden day","set":1,"done":false},
           {"board":"footprints","title":"Garden day","set":2,"done":false,"confirmed_at":"2026-12-26T04:55:00Z"}]},
         "harvest":[{"crop":"8","quantity":3}]}
        """#)
        let sale = try XCTUnwrap(answer.range(of: "Recheck the displayed bid. Check buyer SampleBuyer"))
        let snow = try XCTUnwrap(answer.range(of: "Try building up to 1 small snowman"))
        XCTAssertLessThan(sale.lowerBound, snow.lowerBound)
        XCTAssertTrue(answer.contains("Before 2026-12-26 23:55:00 -05:00"), answer)
        XCTAssertTrue(answer.contains("Next game reset · 2026-12-27 00:00:00 -05:00"), answer)
        XCTAssertTrue(answer.contains("Open Footprints list 2 Archiboos."), answer)
        XCTAssertTrue(answer.contains("Recheck older or unclear Footprints"), answer)
        XCTAssertTrue(answer.contains("Total: 27 Dough"), answer)
        XCTAssertTrue(answer.contains("Current rotation · Sunbean"), answer)
        XCTAssertTrue(answer.contains("Next rotation · Moonbean"), answer)
        await session.close()
    }

    func testNativeResetUsesTheFixedRegionClockAndKeepsThePlacementLimitSeparate() throws {
        let summer = try XCTUnwrap(PlanetReading.instant("2026-07-01T10:58:00Z"))
        let local = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let guide = BeforeResetGuide(now: summer, server: .america, localZone: local, reportedReset: nil)
        let reset = try XCTUnwrap(guide.reset)
        XCTAssertEqual(guide.local(reset), "2026-07-01 04:00:00 -07:00")
        let later = summer.addingTimeInterval(1400)
        let reported = BeforeResetGuide(now: summer, server: .america, localZone: local, reportedReset: later)
        XCTAssertEqual(reported.reset, later)
        XCTAssertTrue(reported.usedReportedReset)
        let spent = try JSONDecoder().decode(BeforeResetGuide.SnowReport.self, from: Data(
            #"{"snow_on_ground":true,"built_this_game_day":3,"snowmen_placed":2}"#.utf8))
        let reward = guide.snow(spent, observedAt: nil)
        XCTAssertNil(reward.action)
        XCTAssertTrue(reward.detail.contains("Free placement space · 6"))
        XCTAssertTrue(reward.detail.contains("does not restore a used build"))
    }

    func testConfirmedScreenshotDoughRetainsCaptureTimeAndNewerCount() async throws {
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "7", server: "fixture"))
        let capture = Date(timeIntervalSince1970: 50)
        let now = Date(timeIntervalSince1970: 100)
        let first = try await journal.recordDough(154, replacing: nil, in: scope, now: now, screenshotTakenAt: capture)
        XCTAssertEqual(first.dough?.observedAt, capture)
        XCTAssertEqual(first.dough?.origin, .screenshot)
        let newer = try await journal.recordDough(100, replacing: first.dough, in: scope, now: now)
        do {
            _ = try await journal.recordDough(154, replacing: newer.dough, in: scope, now: now, screenshotTakenAt: capture)
            XCTFail("Accepted an older screenshot in place of the current balance")
        } catch PlayGoalJournal.InputError.supersededCount {}
        let current = try await journal.read(scope)
        XCTAssertEqual(current.dough, newer.dough)
    }

    func testHouseLadderAndChatShareThePublishedCosts() async throws {
        let upgrades = #"""
        {"sections":[{"id":"my-house","rows":[
          {"level":3,"house":{"eng":"Hill House","deu":"Hügelhaus"},"unlock":{"eng":"Reach a Home Rating of 1,000"},"days":2,
           "cost":[{"qty":1800,"name":{"eng":"Dough","deu":"Moneten"}},{"qty":7,"ref":"material.8","name":{"eng":"Wood","deu":"Holz"}}]},
          {"level":1,"house":{"eng":"Starter Hut","deu":"Starthütte"},"unlock":{"eng":"Your starter home"}},
          {"level":2,"house":{"eng":"River House","deu":"Flusshaus"},"cost":[{"qty":400,"name":{"eng":"Dough"}},{"name":{"eng":"Stone"}}]}
        ]}]}
        """#
        let reader = CatalogueReader(sampleTables: ["datasets/upgrades": Data(upgrades.utf8)])
        let reading = try await reader.houseGuide(language: "deu")
        let houses = reading.houses
        XCTAssertEqual(houses.map(\.name), ["Starthütte", "Flusshaus", "Hügelhaus"])
        let starter = try XCTUnwrap(houses.first)
        let partial = try XCTUnwrap(houses.dropFirst().first)
        let last = try XCTUnwrap(houses.last)
        XCTAssertTrue(starter.hasUnlistedCost)
        XCTAssertNil(starter.days)
        XCTAssertTrue(partial.hasUnlistedCost)
        XCTAssertEqual(last.requiredRating, 1000)
        XCTAssertEqual(last.costs.map(\.quantity), [1800, 7])
        XCTAssertEqual(last.costs.last?.checklistItem?.selectedID, "material.8")
        XCTAssertEqual(BiggerProject.House.owned(in: "Mein Haus: Flusshaus.", among: houses)?.id, "River House")
        XCTAssertEqual(BiggerProject.House.owned(in: "I live in the River House.", among: houses)?.id, "River House")
        XCTAssertNil(BiggerProject.House.owned(in: "I want to move into River House.", among: houses))
        XCTAssertNil(BiggerProject.House.owned(in: "My house: Starter Hut\nI live in River House.", among: houses))
        let answer = try await reader.houseAnswer("Hill House", language: "deu")
        XCTAssertTrue(answer?.contains("1800 Moneten · 7 Holz") == true, answer ?? "")

        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "7", server: "fixture"))
        var goal = PlayGoal(title: last.name)
        goal.setup = SavedSetup(capturedAt: nil, items: last.costs.compactMap(\.checklistItem),
                               referenceURL: ReferenceTable.source("upgrades"))
        try await journal.save(goal, in: scope)
        let plan = try await journal.recordDough(1000, replacing: nil, in: scope)
        let shopping = RecipeGuide.shared.recordedGoalShopping(plan)
        XCTAssertEqual(shopping.totals.first?.amount, 1800)
        XCTAssertEqual(shopping.totals.first?.balance?.quantity, 1000)
        XCTAssertEqual(shopping.rows.first?.itemID, "material.8")
        XCTAssertEqual(shopping.rows.first?.quantity, 7)
        XCTAssertEqual(shopping.rows.first?.section, .checkBag)
        XCTAssertEqual(goal.setup?.gatheringTargets, ["material.8": 7])
    }

    func testHousePricesUseTheSavedPace() async throws {
        let upgrades = #"""
        {"sections":[{"id":"my-house","rows":[
          {"house":{"eng":"Starter"},"cost":null},
          {"house":{"eng":"Small Cottage","deu":"Kleines Häuschen"},"cost":[{"qty":1200,"name":{"eng":"Dough"}}]},
          {"house":{"eng":"Big Cottage","deu":"Großes Häuschen"},"unlock":{"eng":"Reach a Home Rating of 350"},"cost":[{"qty":5000,"name":{"eng":"Dough"}}]}
        ]}]}
        """#
        let reader = CatalogueReader(sampleTables: ["datasets/upgrades": Data(upgrades.utf8)])
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "7", server: "fixture"))
        let latest = Date(timeIntervalSince1970: floor(Date.now.timeIntervalSince1970))
        let first = try await journal.recordDough(1000, replacing: nil, in: scope, now: latest.addingTimeInterval(-86_400))
        _ = try await journal.recordDough(2000, replacing: first.dough, in: scope, now: latest)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, gradeReader: reader)
        let tools = try await session.catalogue()
        let questions = try await session.questions()
        XCTAssertTrue(questions.contains { $0.id == "get_recorded_wallet" })
        let answer = try await tools.reply("get_recorded_wallet", argumentsJSON: #"{"language":"deu"}"#)
        XCTAssertTrue(answer.text.contains("Kleines Häuschen · 1200 Moneten · no Home Rating needed · The last count covered"), answer.text)
        XCTAssertTrue(answer.text.contains("Großes Häuschen · 5000 Moneten · Home Rating 350 · About \(latest.addingTimeInterval(3 * 86_400).ISO8601Format())"), answer.text)
        XCTAssertFalse(answer.text.contains("Starter"), answer.text)
        let offline = try await HouseAffordability.load(using: CatalogueReader(sampleTables: [:]), language: "eng")
        XCTAssertTrue(offline.lines(counts: [], language: "eng", at: latest, copy: .tool).first?.contains("house prices") == true)
        await session.close()
    }

    func testDoughHistoryPlansInSproutAndSurvivesBothPhoneExports() async throws {
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "7", server: "fixture"))
        let at = Date(timeIntervalSince1970: floor(Date.now.timeIntervalSince1970))
        let baseline = at.addingTimeInterval(-172_800)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, gradeReader: fixtureReader())
        let tools = try await session.catalogue()
        let first = try await journal.recordDough(8, replacing: nil, in: scope, now: baseline)
        let next = try await journal.recordDough(10, replacing: first.dough, in: scope, now: at)
        let earlier = at.addingTimeInterval(-120).ISO8601Format()
        _ = try await tools.perform("record_named_bag_counts", argumentsJSON:
            """
            {"readings":[{"name":"Dough","quantity":9}],"observed_at":"\(earlier)"}
            """)
        let saved = try await journal.read(scope)
        XCTAssertEqual(saved.doughCounts.map(\.quantity), [10, 9, 8])
        let estimate = DoughOutlook(counts: saved.doughCounts, target: 14, at: at)
        XCTAssertEqual(estimate.estimatedAt, at.addingTimeInterval(345_600))
        let wallet = try await tools.perform("get_recorded_wallet", argumentsJSON: #"{"target_dough":14}"#)
        XCTAssertTrue(wallet.contains("Net change +2"), wallet)
        let seeds = try await tools.perform("plan_seed_shopping", argumentsJSON: #"{"crops":{"Sunbean":2}}"#)
        XCTAssertTrue(seeds.contains("Net change +2"), seeds)
        let native = try await journal.exportPlan(in: scope)
        XCTAssertTrue(String(decoding: native, as: UTF8.self).contains("petit-play-plan-v11"))
        let nativePreview = try await journal.previewPlan(native, in: scope)
        XCTAssertEqual(nativePreview.incoming.doughCounts, saved.doughCounts)
        let portable = try await journal.exportPortablePlayer(in: scope)
        XCTAssertTrue(String(decoding: portable.data, as: UTF8.self).contains("petit-player-v34"))
        let receiver = PlayGoalScope(journalID: UUID(), role: try XCTUnwrap(scope.role))
        let portablePreview = try await journal.previewPortablePlayer(portable.data, in: receiver)
        XCTAssertEqual(portablePreview.plan.incoming.doughCounts.map(\.quantity), [10, 9, 8])
        let corrected = try await journal.editDough(try XCTUnwrap(first.dough), amount: 10, in: scope)
        XCTAssertNil(DoughOutlook(counts: corrected.doughCounts, target: 14, at: at).estimatedAt)
        let removed = try await journal.editDough(try XCTUnwrap(next.dough), amount: nil, in: scope)
        XCTAssertEqual(removed.dough?.quantity, 9)
        await session.close()
    }

    func testSeedShortfallLeadsToASurplusSaleWithoutChangingTheBag() async throws {
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "7", server: "fixture"))
        let now = Date()
        let shop = HomeShopReading(observedAt: now, endsAt: now.addingTimeInterval(3600),
                                   bids: [.init(itemID: "001", name: "Plum", unitPrice: 3)],
                                   board: CropBoard(observedAt: now, rowsSeen: 1, offers: [
                                    .init(itemID: "001", code: "Hill", unitPrice: 5, name: "Plum")]))
        let plan = try await journal.recordCrop(itemID: "001", name: "Plum", quantity: 6, in: scope)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, homeShop: shop,
                                                        gradeReader: fixtureReader())
        let catalogue = try await session.catalogue()
        let estimate = try await catalogue.perform("plan_seed_shopping", argumentsJSON:
            #"{"crops":{"Sunbean":2},"available_dough":5}"#)
        XCTAssertTrue(estimate.contains("plan_bag_sale with target_dough 9"), estimate)
        let alternatives = try await catalogue.perform("plan_seed_shopping", argumentsJSON:
            #"{"crops":{"Sunbean":2,"Wheat":4},"available_dough":7}"#)
        XCTAssertTrue(alternatives.contains("3 × Wheat\nSkip Sunbean\n6 Dough total · 1 left"), alternatives)
        XCTAssertTrue(alternatives.contains("plan_bag_sale with target_dough 15"), alternatives)
        let sale = try await catalogue.perform("plan_bag_sale", argumentsJSON: #"{"target_dough":9,"keep":{"001":4}}"#)
        XCTAssertTrue(sale.contains("Target 9 Dough · 2 units"), sale)
        XCTAssertTrue(sale.contains("Total: 10 Dough"), sale)
        let overLimit = try await catalogue.perform("plan_seed_shopping", argumentsJSON:
            #"{"crops":{"Sunbean":3},"available_dough":5}"#)
        XCTAssertFalse(overLimit.contains("plan_bag_sale"), overLimit)
        let after = try await journal.read(scope)
        XCTAssertEqual(after.cropBag, plan.cropBag)
        XCTAssertNil(after.dough)
        await session.close()
    }

    func testSeedOptionsKeepTheOtherCropsAndRespectListedLimits() throws {
        let data = Data(#"""
        {"sections":[{"id":"crops","rows":[
          {"crop":{"eng":"Wheat"},"seed_price":2,"limit":4},
          {"crop":{"eng":"Rice"},"seed_price":3,"limit":5}
        ]}]}
        """#.utf8)
        let table = try JSONDecoder().decode(CropTable.self, from: data)
        let choices = table.seedEstimate(["Wheat": 3, "Rice": 2], availableDough: 9)
        XCTAssertNil(choices.mix)
        XCTAssertEqual(choices.fundingGap, 3)
        XCTAssertEqual(table.seedEstimate(["Rice": 1], availableDough: 0).fundingGap, 3)
        XCTAssertNil(table.seedEstimate(["Rice": 1], availableDough: nil).fundingGap)
        XCTAssertNil(table.seedEstimate(["Rice": 1], availableDough: 3).fundingGap)
        XCTAssertNil(table.seedEstimate(["Rice": 1, "Other": 2], availableDough: 0).fundingGap)
        XCTAssertNil(table.seedEstimate(["Rice": Int.max], availableDough: 0).fundingGap)
        XCTAssertEqual(choices.options.map(\.label), [
            "Keep 1 × Rice · 9 Dough total · 0 left", "Keep 1 × Wheat · 8 Dough total · 1 left"])
        let skip = table.seedEstimate(["Wheat": 1, "Rice": 1], availableDough: 2)
        XCTAssertEqual(skip.options.map(\.label), ["Skip Rice · 2 Dough total · 0 left"])
        let limited = table.seedEstimate(["Wheat": 5, "Rice": 1], availableDough: 12)
        XCTAssertNil(limited.fundingGap)
        XCTAssertEqual(limited.options.map(\.label), ["Keep 4 × Wheat · 11 Dough total · 1 left"])
        let both = table.seedEstimate(["Wheat": 5, "Rice": 6], availableDough: 20)
        XCTAssertTrue(both.options.isEmpty)
        XCTAssertEqual(both.mix?.crops, ["Rice": 4, "Wheat": 4])
        let tight = try XCTUnwrap(table.seedEstimate(["Wheat": 5, "Rice": 3], availableDough: 7).mix)
        XCTAssertEqual(tight.crops, ["Wheat": 2, "Rice": 1])
        XCTAssertEqual(tight.total, 7)
        XCTAssertEqual(tight.remaining, 0)
        XCTAssertEqual(table.seedEstimate(["Wheat": 5, "Rice": 3], availableDough: 4).mix?.skipped, ["Rice"])
        XCTAssertNil(table.seedEstimate(["Wheat": 5, "Rice": 3], availableDough: 0).mix)
        XCTAssertNil(table.seedEstimate(["Wheat": 5, "Rice": 3], availableDough: nil).mix)
        XCTAssertNil(table.seedEstimate(["Wheat": 5, "Other": 1], availableDough: 8).mix)
        XCTAssertTrue(table.seedEstimate(["Wheat": 5, "Other": 1], availableDough: 8).options.isEmpty)
    }

    func testFlowerSeedOfferJoinsCropShoppingAndUsesItsPublishedLimit() throws {
        let data = Data(#"{"sections":[{"id":"crops","rows":[{"crop":{"eng":"Wheat","deu":"Weizen"},"seed_price":2,"limit":20}]}]}"#.utf8)
        let table = try JSONDecoder().decode(CropTable.self, from: data)
        let offer = CropTable.SeedOffer(name: "Blaue Mondrose-Samen", englishName: "Blue Mooncycle Rose Seeds",
                                        shelf: "Glenn's Goods: Crop seeds", itemID: "seed.flower.001", price: 2, limit: 10)
        let now = Date()
        let item = try JSONDecoder().decode(ShopShelf.Item.self, from: Data(#"{"id":"001"}"#.utf8))
        var shop = HomeShopReading(observedAt: now, endsAt: nil, bids: [])
        shop.shelves = [.init(section: .seeds, observedAt: now, items: [item], endsAt: now.addingTimeInterval(60))]
        let result = table.seedEstimate(["Wheat": 3, "Blaue Mondrose-Samen": 2], availableDough: 7,
                                        shop: shop, at: now, seedOffers: [offer])
        XCTAssertTrue(result.lines.contains("Seen at home · Blaue Mondrose-Samen"), result.lines.joined(separator: "\n"))
        XCTAssertEqual(result.fundingGap, 3)
        XCTAssertTrue(result.lines.contains("Reference total · 10 Dough · short by 3"), result.lines.joined(separator: "\n"))
        XCTAssertTrue(result.lines.contains(where: { $0.contains("Blaue Mondrose-Samen") && $0.contains("listed limit 10") }))
        XCTAssertTrue(result.lines.contains(where: { $0.contains("Glenn's Goods: Crop seeds") }))
    }

    func testShoppingLoadsStableFlowerSeedOffersWithoutDuplicatingCropSeeds() async throws {
        let reader = fixtureReader()
        let table = try await CropTable.load(using: reader)
        let offers = try await table.seedOffers(using: reader)
        XCTAssertEqual(offers.map(\.englishName), ["Purple Lily Seeds"])
        XCTAssertEqual(offers.first?.price, 2)
        let result = table.seedEstimate(["Wheat": 1, "Purple Lily Seeds": 2], availableDough: 6, seedOffers: offers)
        XCTAssertTrue(result.lines.contains("Reference total · 6 Dough · 0 left"), result.lines.joined(separator: "\n"))
        XCTAssertTrue(result.lines.contains(where: { $0.contains("Purple Lily Seeds") && $0.contains("2 each") }))
    }

    func testSeedShoppingUsesOnlyTheFixedTableAndKeepsIncompleteTotalsDistinct() async throws {
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), gradeReader: fixtureReader())
        let catalogue = try await session.catalogue()
        XCTAssertFalse(catalogue.contains("get_recorded_wallet"))
        let priced = try await catalogue.perform("plan_seed_shopping", argumentsJSON:
            #"{"crops":{"Sun seeds":3},"available_dough":25}"#)
        XCTAssertTrue(priced.contains("Reference total · 21 Dough · 4 left"), priced)
        XCTAssertTrue(priced.contains("exceeds listed limit of 2"), priced)
        let mixed = try await catalogue.perform("plan_seed_shopping", argumentsJSON:
            #"{"crops":{"Sunbean":2,"Wheat":5},"available_dough":12}"#)
        XCTAssertTrue(mixed.contains("1 × Sunbean, 2 × Wheat\n11 Dough total · 1 left"), mixed)
        let partial = try await catalogue.perform("plan_seed_shopping", argumentsJSON:
            #"{"crops":{"sunbean":1,"Other":2},"available_dough":0}"#)
        XCTAssertTrue(partial.contains("Known subtotal · 7 Dough · short by at least 7"), partial)
        XCTAssertTrue(partial.contains("Other · no match"), partial)
        let duplicate = try await catalogue.perform("plan_seed_shopping", argumentsJSON:
            #"{"crops":{"sunbean":1,"Sun seeds":2}}"#)
        XCTAssertTrue(duplicate.contains("Combine the quantities"), duplicate)
        let table = try await CropTable.load(using: fixtureReader())
        let enough = table.seedShopping(["Sunbean": 1, "Other": 2], availableDough: 30)
        XCTAssertFalse(enough.joined().contains("left"))
        XCTAssertTrue(table.seedShopping(["Sunbean": Int.max], availableDough: nil).joined().contains("too large"))
        await session.close()
    }

    func testCreatureOutingComparesTheIsletsOwnWindowAndLeavesTransitionsUncertain() async throws {
        let guide = try await CreatureGuide.load(using: fixtureReader())
        let fin = try XCTUnwrap(guide.creatures.first { $0.title == "Blue fin" })
        XCTAssertEqual(fin.fit(.init(hour: 12)), .possible)
        XCTAssertEqual(fin.fit(.init(hour: 12, biome: .starsea)), .outside)
        XCTAssertEqual(fin.fit(.init(hour: 18, biome: .starsea)), .unknown)
        XCTAssertEqual(fin.fit(.init(hour: 6, biome: .starsea)), .unknown)
        XCTAssertEqual(fin.fit(.init(season: .summer, weather: .rain, hour: 0, biome: .starsea)), .possible)
        XCTAssertEqual(fin.fit(.init(weather: .dry, hour: 22, biome: .starsea)), .outside)
        XCTAssertEqual(fin.fit(.init(season: .winter, hour: 22, biome: .starsea)), .outside)
        XCTAssertEqual(fin.fit(.init(hour: 12, biome: .hexia)), .possible)
        XCTAssertEqual(fin.fit(.init(hour: 12, biome: .tafa)), .outside)
        XCTAssertEqual(fin.fit(.init(hour: 18, biome: .hexia)), .unknown)
        XCTAssertTrue(fin.clues.contains("Shadow size · Small"))
    }

    func testIsletsRankMatchesBeforeUncertainCatchesAndKeepMixedStopsTogether() throws {
        let data = #"""
        {
          "creatures": [
            {"id":"a","name":{"eng":"Day fish"},"habitat":"InlandRiver",
             "spawn":[{"biomes":[{"id":"planetoid.starsea"}],"hours":[[6,18]]}]},
            {"id":"b","name":{"eng":"Gull"},"spawn":[{"biomes":[{"id":"planetoid.starsea"}],"hours":"late"}]},
            {"id":"c","name":{"eng":"Crab"},"spawn":[{"biomes":[{"id":"planetoid.starsea"}],"hours":[[12,18]]}]}
          ],
          "islets": [
            {"id":"1","name":{"eng":"Beach"},"creatures":[{"id":"b"},{"id":"c"}]},
            {"id":"2","name":{"eng":"River"},"creatures":[{"id":"a"}]},
            {"id":"3","name":{"eng":"Lake"},"creatures":[{"id":"a"},{"id":"b"}]}
          ]
        }
        """#
        let guide = try JSONDecoder().decode(CreatureGuide.self, from: Data(data.utf8))
        let notes = guide.creatures.map {
            CollectionNote(category: .creatures, name: $0.title, state: .wanted, note: "", reportedAt: .now)
        }
        let trip = guide.outing(for: notes, conditions: .init(hour: 12))
        XCTAssertEqual(trip.stops.map(\.title), ["Lake", "River", "Beach"])
        let first = try XCTUnwrap(trip.stops.first)
        XCTAssertEqual(first.matching, ["Day fish"])
        XCTAssertEqual(first.uncertain, ["Gull"])
        XCTAssertEqual(trip.stops.last?.uncertain, ["Gull", "Crab"])
        XCTAssertEqual(trip.later?.stop.names, ["Crab"])
        XCTAssertEqual(trip.later?.hour, 13)
        XCTAssertTrue(trip.targets.first?.clues.contains("Inland river") == true)
        let unfiltered = guide.outing(for: notes, conditions: .init())
        XCTAssertEqual(unfiltered.stops.first?.title, "Beach")
        XCTAssertEqual(unfiltered.stops.first?.summary(for: .init()), "Listed here · Gull, Crab")
    }

    func testAConditionTheWindowLeavesOutHasNoLimit() throws {
        let home = #""habitat":"InlandRiver","extra":[{"label":{"eng":"Shadow size"},"value":{"eng":"Small"}}]"#
        let hexia = #""biomes":[{"id":"planetoid.hexia"}]"#
        let data = """
        {"islets": [], "creatures": [
          {"id":"a","name":{"eng":"Always"},\(home),"spawn":[{\(hexia)}]},
          {"id":"b","name":{"eng":"Summer"},\(home),"spawn":[{\(hexia),"seasons":["summer"]}]},
          {"id":"c","name":{"eng":"Unreadable"},\(home),"spawn":[{\(hexia),"hours":"late"}]},
          {"id":"d","name":{"eng":"No rules"},\(home)},
          {"id":"e","name":{"eng":"Dragonfly"},"category":"bug","habitat":"InlandRiver","spawn":[{\(hexia)}]}]}
        """
        let guide = try JSONDecoder().decode(CreatureGuide.self, from: Data(data.utf8))
        var seen = CreatureGuide.Sighting(habitat: "InlandRiver", shadow: .small,
                                          conditions: .init(season: .winter, weather: .rain, hour: 22))
        func found() -> [String] {
            seen.candidates(in: guide.creatures).map { $0.creature.title + " · " + $0.confidence }
        }
        XCTAssertEqual(found(), ["Always · Fits your clues", "Unreadable · Unconfirmed · conditions", "No rules · Unconfirmed · conditions"])
        seen.conditions.season = .summer
        XCTAssertEqual(found().prefix(2), ["Always · Fits your clues", "Summer · Fits your clues"])
        // Without a shadow, something in the air above the river is possible again.
        seen.shadow = nil
        XCTAssertTrue(found().contains("Dragonfly · Fits your clues"))
        XCTAssertEqual(guide.creatures.map { $0.fit(.init()) }, Array(repeating: .unknown, count: 5))
    }

    func testMorningIsletCheckRollsOverWithoutUsingThePhonesTimeZone() throws {
        let data = #"""
        {
          "creatures": [{"id":"a","name":{"eng":"Day fish"},
            "spawn":[{"biomes":[{"id":"planetoid.starsea"}],"hours":[[6,18]]}]}],
          "islets": [{"id":"lake","name":{"eng":"Lake"},"creatures":[{"id":"a"}]}]
        }
        """#
        let guide = try JSONDecoder().decode(CreatureGuide.self, from: Data(data.utf8))
        let note = CollectionNote(category: .creatures, name: "Day fish", state: .wanted, note: "", reportedAt: .now)
        let trip = guide.outing(for: [note], conditions: .init(hour: 23))
        XCTAssertTrue(trip.stops.isEmpty)
        XCTAssertEqual(trip.later?.suggestion, "Try Lake at 7:00 tomorrow in game for Day fish.")
    }

    func testSightingStartsWithoutNamesAndRevealsUncertainPossibilitiesOnlyOnRequest() async throws {
        let session = try await LocalPlanetSession.openGuides(gradeReader: fixtureReader())
        let tools = try await session.catalogue()
        let hint = try await tools.reply("narrow_creature_sighting", argumentsJSON:
            #"{"habitat":"InlandRiver","shadow_size":"Small","planet_hour":12,"biome":"planetoid.hexia"}"#)
        let sighting = try XCTUnwrap(hint.sighting)
        XCTAssertEqual(sighting.linkTitle, "Check clues · Inland river · Small shadow · Hexia · 12:00")
        let draft = sighting.goal()
        XCTAssertEqual(draft.title, "Revisit a sighting · Inland river")
        XCTAssertEqual(draft.bookmark?.text, "Inland river · Small shadow · Hexia · 12:00")
        XCTAssertNil(draft.minutes)
        let journal = PlayGoalJournal()
        _ = try await journal.save(draft, in: .personal)
        let reopened = try await journal.read(.personal)
        XCTAssertEqual(reopened.latestOpenBookmark?.id, draft.id)
        XCTAssertEqual(reopened.findGoals("river Hexia").map(\.id), [draft.id])
        XCTAssertTrue(reopened.wantedCreatures(matching: "").isEmpty)
        XCTAssertTrue(hint.text.contains("Fits your clues · 1 · Unconfirmed · 1"), hint.text)
        XCTAssertTrue(hint.text.contains("Shadow size · Small 1"), hint.text)
        for spoiler in ["Blue fin", "Pebble dace", "critter.1"] {
            XCTAssertFalse(hint.text.contains(spoiler), hint.text)
        }
        let reveal = try await tools.reply("narrow_creature_sighting", argumentsJSON:
            #"{"habitat":"InlandRiver","shadow_size":"Small","planet_hour":12,"biome":"planetoid.hexia","reveal_names":true}"#)
        XCTAssertEqual(reveal.sighting, sighting)
        XCTAssertTrue(reveal.text.contains("Blue fin · Fits your clues"), reveal.text)
        XCTAssertTrue(reveal.text.contains("Pebble dace · Unconfirmed · shadow size"), reveal.text)
        let edge = try await tools.perform("narrow_creature_sighting", argumentsJSON:
            #"{"habitat":"InlandRiver","planet_hour":18,"reveal_names":true,"offset":1}"#)
        XCTAssertFalse(edge.contains("Pebble dace"), edge)
        XCTAssertTrue(edge.contains("Blue fin · Unconfirmed · conditions"), edge)
        let large = try await tools.perform("narrow_creature_sighting", argumentsJSON:
            #"{"habitat":"InlandRiver","shadow_size":"Large","reveal_names":true}"#)
        XCTAssertFalse(large.contains("Blue fin"))
        XCTAssertTrue(large.contains("Pebble dace · Unconfirmed · shadow size"), large)
        for invalid in [#"{"habitat":"Trees","reveal_names":"yes"}"#, #"{"habitat":"Air","planet_hour":24}"#,
                        #"{"habitat":"InlandRiver","shadow_size":"Huge"}"#, #"{"query":"a private note"}"#] {
            let result = try? await tools.perform("narrow_creature_sighting", argumentsJSON: invalid)
            XCTAssertNil(result)
        }
        await session.close()
    }

    func testCreatureOutingRanksVignettesByExactWantedCreatureIDs() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "7", server: "fixture"))
        let journal = PlayGoalJournal()
        for name in ["Blue fin", "Gold beetle"] {
            try await journal.recordCollection(name, category: .creatures, state: .wanted, replacing: nil, in: scope)
        }
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, gradeReader: fixtureReader())
        let tools = try await session.catalogue()
        let plain = try await tools.perform("plan_creature_outing", argumentsJSON: "{}")
        XCTAssertFalse(plain.contains("Vignette leads"), plain)
        let result = try await tools.reply("plan_creature_outing", argumentsJSON: #"{"include_vignettes":true}"#)
        XCTAssertEqual(result.outing?.includeVignettes, true)
        XCTAssertTrue(result.text.contains("Sample Pool · May attract"), result.text)
        let pool = try XCTUnwrap(result.text.range(of: "Sample Pool"))
        let garden = try XCTUnwrap(result.text.range(of: "Sample Garden"))
        XCTAssertLessThan(pool.lowerBound, garden.lowerBound)
        XCTAssertFalse(result.text.contains("Same-named decoy"), result.text)
        let narrowed = try await tools.perform("plan_creature_outing", argumentsJSON:
            #"{"query":"Gold beetle","include_vignettes":true}"#)
        XCTAssertTrue(narrowed.contains("Sample Pool · May attract Gold beetle"), narrowed)
        XCTAssertFalse(narrowed.contains("Sample Garden"), narrowed)
        await session.close()
    }

    func testNativeDonationToolsMatchPreviewSaveAndPlanInOnePlanet() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "7", server: "fixture"))
        let journal = PlayGoalJournal()
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, gradeReader: fixtureReader())
        let tools = try await session.catalogue()
        let arguments = #"{"entries":[{"creature":"Blue fin","mark":"not_donated","source":"screenshot","observed_at":"2026-01-02T03:04:05Z"}]}"#
        let preview = try await tools.perform("plan_museum_donations", argumentsJSON: arguments)
        XCTAssertTrue(preview.contains("critter.1"), preview)
        let before = try await journal.read(scope)
        XCTAssertTrue(before.museumDonations.isEmpty)
        let receipt = try await tools.perform("record_museum_donations", argumentsJSON: arguments)
        XCTAssertTrue(receipt.contains("Saved 1 of 1"), receipt)
        let plan = try await tools.perform("plan_saved_museum_donations", argumentsJSON: #"{"include_vignettes":true}"#)
        XCTAssertTrue(plan.contains("Sample Bend"), plan)
        XCTAssertTrue(plan.contains("Bag count") || plan.contains("bag count"), plan)
        XCTAssertTrue(plan.contains("Sample Garden"), plan)
        XCTAssertFalse(plan.contains("Same-named decoy"), plan)
        let candidates = try await tools.perform("discover_vignettes", argumentsJSON: "{}")
        XCTAssertTrue(candidates.contains("Flexible items to confirm"), candidates)
        let narrowed = try await tools.perform("discover_vignettes", argumentsJSON: #"{"creature":"critter.1","observed_setups":[{"name":"Sample Garden","section":"eco","status":"completed"}]}"#)
        XCTAssertTrue(narrowed.contains("Sample Pool"), narrowed)
        XCTAssertFalse(narrowed.contains("Sample Garden"), narrowed)
        XCTAssertFalse(narrowed.contains("Same-named decoy"), narrowed)
        await session.close()
    }

    func testCreatureToolRanksSharedStopsWithoutSendingPlayerNames() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "7", server: "fixture"))
        let journal = PlayGoalJournal()
        for name in ["Gold beetle", "Unlisted sample"] {
            try await journal.recordCollection(name, category: .creatures, state: .wanted, replacing: nil, in: scope)
        }
        try await journal.recordCollection("Blue fin", category: .creatures, state: .wanted,
                                           note: "By the bridge", replacing: nil, in: scope)
        try await journal.recordCollection("Pond snail", category: .creatures, state: .discovered, replacing: nil, in: scope)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, gradeReader: fixtureReader())
        let tools = try await session.catalogue()
        let nightReply = try await tools.reply("plan_creature_outing", argumentsJSON:
            #"{"planet_hour":22,"season":"summer","weather":"rain"}"#)
        let night = nightReply.text
        XCTAssertEqual(nightReply.outing?.conditions, CreatureGuide.Conditions(season: .summer, weather: .rain, hour: 22))
        XCTAssertEqual(nightReply.outing?.query, "")
        XCTAssertTrue(night.contains("Sample Bend · Open the sample river route\nFits your report · Blue fin, Gold beetle"), night)
        XCTAssertFalse(night.contains("Try Sample Bend"))
        XCTAssertTrue(night.contains("No unique English match · Unlisted sample"))
        XCTAssertFalse(night.contains("Pond snail"))
        let reply = try await tools.reply("plan_creature_outing", argumentsJSON:
            #"{"query":" BRIDGE ", "planet_hour":12,"biome":"planetoid.starsea"}"#)
        let filtered = reply.text
        XCTAssertEqual(reply.outing?.query, "BRIDGE")
        XCTAssertEqual(reply.outing?.conditions, CreatureGuide.Conditions(hour: 12, biome: .starsea))
        XCTAssertTrue(filtered.contains("Try Sample Bend at 19:00 today in game for Blue fin."), filtered)
        XCTAssertTrue(filtered.contains("Your note · By the bridge"))
        XCTAssertFalse(filtered.contains("Gold beetle"))
        XCTAssertFalse(filtered.contains("Unlisted sample"))
        let caught = try await tools.perform("plan_creature_outing", argumentsJSON: #"{"query":"snail"}"#)
        XCTAssertTrue(caught.contains("No wanted creatures matched"))
        let blank = try? await tools.perform("plan_creature_outing", argumentsJSON: #"{"query":" "}"#)
        XCTAssertNil(blank)
        let day = try await tools.perform("plan_creature_outing", argumentsJSON: #"{"planet_hour":12}"#)
        XCTAssertTrue(day.contains("Sample Bend · Open the sample river route\nFits your report · Gold beetle"), day)
        XCTAssertFalse(day.contains("Fits your report · Blue fin"))
        XCTAssertTrue(day.contains("Try Sample Bend at 19:00 today in game for Blue fin."), day)
        let dry = try await tools.perform("plan_creature_outing", argumentsJSON: #"{"planet_hour":12,"weather":"dry"}"#)
        XCTAssertFalse(dry.contains("Try Sample Bend"))
        let unknown = try await tools.perform("plan_creature_outing", argumentsJSON: "{}")
        XCTAssertFalse(unknown.contains("Try Sample Bend"))
        let local = try await tools.perform("plan_creature_outing", argumentsJSON:
            #"{"planet_hour":12,"biome":"planetoid.hexia"}"#)
        XCTAssertTrue(local.contains("Hexia\nFits your report · Blue fin"), local)
        XCTAssertTrue(local.contains("Gold beetle · Outside your conditions"), local)
        XCTAssertFalse(local.contains("Sample Bend"))
        let tomorrow = try await tools.perform("plan_creature_outing", argumentsJSON:
            #"{"planet_hour":22,"biome":"planetoid.hexia"}"#)
        XCTAssertTrue(tomorrow.contains("Try Hexia at 7:00 tomorrow in game for Blue fin."), tomorrow)
        XCTAssertFalse(tomorrow.contains("Sample Bend"))
        let elsewhere = try await tools.perform("plan_creature_outing", argumentsJSON:
            #"{"planet_hour":12,"biome":"planetoid.tafa"}"#)
        XCTAssertTrue(elsewhere.contains("No matching stops"), elsewhere)
        XCTAssertFalse(elsewhere.contains("Try "))
        let invalid = try? await tools.perform("plan_creature_outing", argumentsJSON: #"{"biome":"unknown"}"#)
        XCTAssertNil(invalid)
        await session.close()
    }

    func testGuideChatCanUseReportedTasksWithoutOpeningAPlayPlan() async throws {
        let session = try await LocalPlanetSession.openGuides(gradeReader: fixtureReader())
        let catalogue = try await session.catalogue()
        let report = try await catalogue.perform("plan_daily_tasks", argumentsJSON:
            #"{"open":[{"board":"footprints","title":"Garden day","set":1}]}"#)
        XCTAssertTrue(report.contains("Water the plum trees"))
        let plot = try await catalogue.perform("plan_crop_care", argumentsJSON: #"{"watered_this_stage":false}"#)
        XCTAssertTrue(plot.contains("Water this plot."))
        let seeds = try await catalogue.perform("plan_seed_shopping", argumentsJSON:
            #"{"crops":{"Sunbean":2},"available_dough":12}"#)
        XCTAssertTrue(seeds.contains("Reference total · 14 Dough · short by 2"), seeds)
        XCTAssertTrue(catalogue.contains("lookup_cooking_recipe"))
        XCTAssertTrue(catalogue.contains("search_daily_tasks"))
        for id in ["list_play_goals", "change_play_goal", "plan_neighbor_gift", "plan_neighbor_gift_from_journal",
                   "record_neighbor_gift_count", "get_home_crop_bids",
                   "plan_play_session", "latest_planet_reading", "get_reading_coverage", "get_progress_timeline", "list_saved_tasks", "add_saved_task", "save_daily_tasks", "set_saved_task_done",
                   "list_collection_entries", "record_collection_entry", "add_collection_names", "find_dishes_from_my_bag", "plan_dish_discoveries",
                   "plan_creature_outing", "get_crop_price_history", "change_crop_bag", "get_resident_roster"] {
            XCTAssertFalse(catalogue.contains(id), id)
        }
        do {
            _ = try await session.changeGoal(action: "save", title: "Test orchard")
            XCTFail("A guide-only session should not offer saved goals.")
        } catch {
            let after = try await session.catalogue()
            XCTAssertTrue(after.contains("plan_daily_tasks"))
            XCTAssertFalse(after.contains("list_play_goals"))
        }
        await session.close()
    }

    func testSnowfallBudgetThroughLocalTool() async throws {
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), gradeReader: fixtureReader())
        let catalogue = try await session.catalogue()
        let answer = try await catalogue.perform("plan_snowfall_keepsake", argumentsJSON:
            #"{"neighbor":"Heyu","reward":"sail","completed_stage":0,"remaining_for_next_stage":2,"available_archiboos":3}"#)
        XCTAssertTrue(answer.contains("Frost sail"))
        XCTAssertTrue(answer.contains("Stage 2 · Travel Pass"))
        XCTAssertTrue(answer.contains("7 more Archiboos to earn.") || answer.contains("gap of 7 Archiboos"), answer)
        XCTAssertTrue(answer.contains(SnowfallGuide.source.absoluteString))
        let projected = try await catalogue.perform("plan_snowfall_keepsake", argumentsJSON:
            #"{"neighbor":"Heyu","reward":"sail","completed_stage":0,"remaining_for_next_stage":2,"available_archiboos":3,"open":[{"board":"footprints","title":"Garden day"},{"board":"footprints","title":"Garden day","set":1},{"board":"footprints","title":"Water the plum trees"},{"board":"mingle","title":"Water the plum trees"}]}"#)
        XCTAssertTrue(projected.contains("Which objective for Garden day?"))
        XCTAssertTrue(projected.contains("Open Footprints list 2 Archiboos."))
        XCTAssertTrue(projected.contains(DailyGuide.source.absoluteString))
        await session.close()
    }

    func testSnowfallToolReopensASavedKeepsakeReportInANewSession() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "1", server: "fixture"))
        let journal = PlayGoalJournal()
        let id = UUID().uuidString
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, gradeReader: fixtureReader())
        let catalogue = try await session.catalogue()
        let saved = try await catalogue.perform("record_snowfall_report", argumentsJSON:
            #"{"report":{"report_id":"\#(id)","neighbor":"Heyu","source":"screenshot","completed_stage":0,"remaining_for_next_stage":2,"available_archiboos":3,"has_travel_pass":false}}"#)
        XCTAssertTrue(saved.contains(id))
        await session.close()

        let returning = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, gradeReader: fixtureReader())
        let tools = try await returning.catalogue()
        let answer = try await tools.perform("plan_snowfall_keepsake", argumentsJSON: #"{"reward":"sail","saved_report_id":"\#(id)"}"#)
        XCTAssertTrue(answer.contains("Screenshot"))
        XCTAssertTrue(answer.contains("Frost sail"))
        XCTAssertTrue(answer.contains("7 more Archiboos to earn.") || answer.contains("gap of 7 Archiboos"), answer)
        await returning.close()
    }

    func testNearestRewardUsesReportedSubgroupsAndIndependentScore() async throws {
        let role = PlanetReading.Role(uid: "1", server: "fixture")
        let cards = [
            PlanetReading(role: role, source: "Older card", observedAt: Date(timeIntervalSince1970: 1), counters: [
                "omnidex.categories.dishes.collected": 7, "omnidex.categories.dishes.total": 8,
                "omnidex.categories.plants.collected": 5, "omnidex.score": 1]),
            PlanetReading(role: role, source: "Score reading", observedAt: Date(timeIntervalSince1970: 2), counters: ["omnidex.score": 97]),
            PlanetReading(role: .init(uid: "1", server: "other"), source: "Other", observedAt: Date(timeIntervalSince1970: 3),
                          counters: ["omnidex.score": 110, "omnidex.categories.dishes.collected": 8])
        ]
        let reader = fixtureReader()
        let guide = try await OmnidexRewards.load(using: reader)
        let plan = guide.plan(role: role, readings: cards, counts: ["fish": 0, "crops": 4])
        XCTAssertEqual(plan.nearest.map(\.id), ["dishes", "fish"])
        XCTAssertTrue(plan.unknown.contains("flowers"))
        XCTAssertTrue(plan.report.contains("Orchard ribbon × 2"))
        XCTAssertTrue(plan.report.contains("Older card"))
        XCTAssertTrue(plan.report.contains("Crops · 4 · Last listed milestone reached"))
        XCTAssertTrue(plan.report.contains("Sample archivist · 3 points to go"))
        XCTAssertTrue(plan.report.contains("Score reading"))
        let session = try await LocalPlanetSession.open(in: .init(journalID: UUID(), role: role),
            readings: cards, goals: PlayGoalJournal(), gradeReader: reader)
        let catalogue = try await session.catalogue()
        let answer = try await catalogue.perform("plan_omnidex_rewards", argumentsJSON: #"{"subgroup_counts":{"flowers":5}}"#)
        XCTAssertTrue(answer.contains("Check Dishes or Flowers"))
        XCTAssertTrue(answer.contains("Your count for this visit"))
        // The fish prize is listed for a track without a count. It is never offered as a close reward.
        let listed = answer.components(separatedBy: "No count yet.")
        XCTAssertEqual(listed.count, 2, answer)
        XCTAssertTrue(listed.last?.contains("Glass float") == true, answer)
        XCTAssertFalse(listed[0].contains("Glass float"), answer)
        await session.close()

        let personal = try await LocalPlanetSession.open(in: .personal, readings: cards, goals: PlayGoalJournal(), gradeReader: reader)
        let tools = try await personal.catalogue()
        let newcomer = try await tools.perform("plan_omnidex_rewards", argumentsJSON: "{}")
        XCTAssertTrue(newcomer.contains("No count yet. All listed milestones:"), newcomer)
        XCTAssertTrue(newcomer.contains("Dishes · ") && newcomer.contains("Orchard ribbon × 2"), newcomer)
        XCTAssertFalse(newcomer.contains("Older card"), newcomer)
        let flowers = try await tools.perform("plan_omnidex_rewards", argumentsJSON: #"{"subgroup_counts":{"flowers":5}}"#)
        XCTAssertTrue(flowers.contains("Check Flowers for your closest known reward."))
        XCTAssertFalse(flowers.contains("Older card"))
        XCTAssertFalse(flowers.contains("Sample archivist"))
        await personal.close()
    }

    func testQuestionFollowsCheckmarksOnlyInTheSelectedPlan() async throws {
        let guide = try await DailyGuide.load(using: fixtureReader())
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "1", server: "fixture"))
        let board = DailyGuide.Checklist(guide: guide, openIDs: guide.search("Water the plum trees").map(\.id),
                                         at: Date(timeIntervalSince1970: 0))
        try await journal.saveChecklist(board, replacing: nil, in: scope)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, gradeReader: fixtureReader())
        let other = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal)
        let empty = try await other.answer("list_saved_tasks")
        XCTAssertTrue(empty.contains("No checklist saved"))
        await other.close()
        let answer = try await session.answer("list_saved_tasks")
        XCTAssertTrue(answer.contains("1970-01-01"))
        XCTAssertTrue(answer.contains("Recheck in game"))
        XCTAssertTrue(answer.contains("0 checked off · 0 open · 2 to recheck"))
        XCTAssertFalse(answer.contains("Unchecked Footprints list"))
        let tools = try await session.catalogue()
        let budget = #"{"neighbor":"Heyu","reward":"sail","completed_stage":0,"remaining_for_next_stage":2,"available_archiboos":3,"use_saved_checklist":true}"#
        let staleBudget = try await tools.perform("plan_snowfall_keepsake", argumentsJSON: budget)
        XCTAssertTrue(staleBudget.contains("Recheck older Footprints"))
        XCTAssertFalse(staleBudget.contains("Unchecked Footprints list"))
        let footprint = try XCTUnwrap(board.entries.first { $0.id == 0 })
        let id = board.taskID(for: footprint)
        let confirmation = try await tools.perform("set_saved_task_done", argumentsJSON: #"{"task_id":"\#(id)","done":false}"#)
        XCTAssertTrue(confirmation.contains("Unchecked Footprints list 2 Archiboos."))
        XCTAssertTrue(confirmation.contains("0 checked off · 1 open · 1 to recheck"))
        let refreshed = try await journal.read(scope)
        let checked = try XCTUnwrap(refreshed.checklist)
        let confirmedFootprint = try XCTUnwrap(checked.entries.first { $0.id == footprint.id })
        XCTAssertTrue(confirmation.contains("Confirmed open " + checked.lastReported(confirmedFootprint).ISO8601Format()))
        XCTAssertEqual(checked.savedAt, board.savedAt)
        XCTAssertEqual(checked.currentOpen().flatMap(\.tasks).map(\.id), [footprint.id])
        XCTAssertEqual(checked.entries.filter { checked.needsRecheck($0) }.map(\.board), [.mingle])
        let checkedBudget = try await tools.perform("plan_snowfall_keepsake", argumentsJSON: budget)
        XCTAssertTrue(checkedBudget.contains("Unchecked Footprints list 2 Archiboos."))
        let marked = checked.changing(0, done: true)
        try await journal.saveChecklist(marked, replacing: checked, in: scope)
        let changed = try await session.answer("list_saved_tasks")
        XCTAssertTrue(changed.contains("Checked off · Footprints · Garden day · Set 1"))
        XCTAssertTrue(changed.contains("1 checked off · 0 open · 1 to recheck"))
        let markedFootprint = try XCTUnwrap(marked.entries.first { $0.id == footprint.id })
        XCTAssertTrue(changed.contains("Confirmed done " + marked.lastReported(markedFootprint).ISO8601Format()))
        XCTAssertTrue(changed.contains("Mingle · Water the plum trees"))
        XCTAssertFalse(changed.contains("Archiboos"))
        try await journal.saveChecklist(nil, replacing: marked, in: scope)
        let cleared = try await session.answer("list_saved_tasks")
        XCTAssertEqual(cleared, empty)
        await session.close()
    }

    func testAddTasksOfflineAndKeepSeparateCheckmarksWhenANameRepeats() async throws {
        let journal = PlayGoalJournal()
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal, gradeReader: fixtureReader())
        let tools = try await session.catalogue()
        let first = #"{"board":"footprints","title":" Wheel ","set":1}"#
        let result = try await tools.perform("add_saved_task", argumentsJSON: first)
        XCTAssertTrue(result.contains("Entered by you"))
        let initial = try await journal.read(.personal)
        let list = try XCTUnwrap(initial.checklist)
        let entry = try XCTUnwrap(list.entries.first)
        let id = list.taskID(for: entry)
        let check = #"{"task_id":"\#(id)","done":true}"#
        _ = try await tools.perform("set_saved_task_done", argumentsJSON: check)
        let retry = try await tools.perform("add_saved_task", argumentsJSON: first)
        XCTAssertTrue(retry.contains("1 of 1 checked off"))
        let second = #"{"board":"footprints","title":"Wheel","set":3,"screenshot":{"captured_at":"2026-12-12T18:20:00+01:00"}}"#
        let added = try await tools.perform("add_saved_task", argumentsJSON: second)
        XCTAssertTrue(added.contains("Checked off · Footprints · Wheel · Set 1"))
        XCTAssertTrue(added.contains("Footprints · Wheel · Set 3"))
        let saved = try await journal.read(.personal)
        let both = try XCTUnwrap(saved.checklist)
        XCTAssertEqual(both.savedAt, list.savedAt)
        XCTAssertEqual(both.open.first?.tasks.first?.sets, [3])
        XCTAssertTrue(both.open.first?.tasks.first?.note.contains("Screenshot captured 2026-12-12T17:20:00Z.") == true)
        XCTAssertNil(Snowfall.Footprints(both.open))
        let remaining = try XCTUnwrap(both.removing(entry.id))
        XCTAssertTrue(remaining.completed.isEmpty)
        try await journal.saveChecklist(remaining, replacing: both, in: .personal)
        _ = try await tools.perform("add_saved_task", argumentsJSON: first)
        do {
            _ = try await tools.perform("set_saved_task_done", argumentsJSON: check)
            XCTFail("An old task ID checked a newly added counter")
        } catch { }
        let reread = try await journal.read(.personal)
        XCTAssertEqual(reread.checklist?.completed.count, 0)
        let undated = #"{"board":"mingle","title":"Garden","screenshot":{}}"#
        _ = try await tools.perform("add_saved_task", argumentsJSON: undated)
        let recalled = try await tools.perform("list_saved_tasks", argumentsJSON: "{}")
        XCTAssertTrue(recalled.contains("Screenshot capture time unknown."))
        XCTAssertTrue(recalled.contains("Screenshot captured 2026-12-12T17:20:00Z."))
        await session.close()
    }

    func testSaveConfirmedGuideTasksFromChatPreservesCheckmarksOnRetry() async throws {
        let journal = PlayGoalJournal()
        let planet = PlayGoalScope(journalID: UUID(), role: .init(uid: "1", server: "fixture"))
        let session = try await LocalPlanetSession.open(in: planet, readings: [], goals: journal, gradeReader: fixtureReader())
        let tools = try await session.catalogue()
        let unclear = try await tools.perform("save_daily_tasks", argumentsJSON:
            #"{"open":[{"board":"mingle","title":"Water the plum trees"},{"board":"footprints","title":"Gather plums"}]}"#)
        XCTAssertTrue(unclear.contains("Which set for Gather plums?"))
        let before = try await journal.read(planet)
        XCTAssertNil(before.checklist)

        let answer = try await tools.perform("save_daily_tasks", argumentsJSON:
            #"{"open":[{"board":"footprints","title":"Garden day","set":1},{"board":"footprints","title":"Water the plum trees"}],"screenshot":{"captured_at":"2026-12-12T18:20:00+01:00"}}"#)
        XCTAssertTrue(answer.contains("New counters added: 1"))
        XCTAssertTrue(answer.contains("Unchecked Footprints list 2 Archiboos."))
        let saved = try await journal.read(planet)
        let board = try XCTUnwrap(saved.checklist)
        let entry = try XCTUnwrap(board.entries.first)
        XCTAssertTrue(entry.note.contains("Screenshot captured 2026-12-12T17:20:00Z."))
        let checked = board.changing(entry.id, done: true)
        try await journal.saveChecklist(checked, replacing: board, in: planet)
        let both = #"{"open":[{"board":"footprints","title":"Garden day","set":1},{"board":"mingle","title":"Water the plum trees"}],"screenshot":{}}"#
        let extended = try await tools.perform("save_daily_tasks", argumentsJSON: both)
        XCTAssertTrue(extended.contains("New counters added: 1"))
        XCTAssertTrue(extended.contains("1 of 2 checked off"))
        let retry = try await tools.perform("save_daily_tasks", argumentsJSON: both)
        XCTAssertTrue(retry.contains("New counters added: 0"))
        XCTAssertTrue(retry.contains("Checked off · Footprints · Garden day · Set 1"))
        XCTAssertFalse(retry.contains("Unchecked Footprints"))
        let reread = try await journal.read(planet)
        let after = try XCTUnwrap(reread.checklist)
        XCTAssertEqual(after.entries.first?.note, entry.note)
        XCTAssertTrue(after.entries.last?.note.contains("Screenshot capture time unknown.") == true)
        let personal = try await journal.read(.personal)
        XCTAssertNil(personal.checklist)
        await session.close()
    }

    func testChatChecksOnlyTheRequestedCounterAndRejectsAnOldTaskID() async throws {
        let guide = try await DailyGuide.load(using: fixtureReader())
        let journal = PlayGoalJournal()
        let board = DailyGuide.Checklist(guide: guide, openIDs: guide.search("Water the plum trees").map(\.id))
        try await journal.saveChecklist(board, replacing: nil, in: .personal)
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal, gradeReader: fixtureReader())
        let tools = try await session.catalogue()
        let budget = #"{"neighbor":"Heyu","reward":"sail","completed_stage":0,"remaining_for_next_stage":2,"available_archiboos":3,"use_saved_checklist":true}"#
        let before = try await tools.perform("plan_snowfall_keepsake", argumentsJSON: budget)
        XCTAssertTrue(before.contains("Unchecked Footprints list 2 Archiboos."))
        let listing = try await tools.perform("list_saved_tasks", argumentsJSON: "{}")
        let footprint = try XCTUnwrap(board.entries.first { $0.id == 0 })
        let id = board.taskID(for: footprint)
        XCTAssertTrue(listing.contains("Task ID " + id))
        let check = #"{"task_id":"\#(id)","done":true}"#
        let reopen = #"{"task_id":"\#(id)","done":false}"#
        let result = try await tools.perform("set_saved_task_done", argumentsJSON: check)
        XCTAssertTrue(result.contains("Checked off · Footprints · Garden day"))
        XCTAssertTrue(result.contains("Task ID " + id))
        XCTAssertFalse(result.contains("Archiboos"))
        let after = try await tools.perform("plan_snowfall_keepsake", argumentsJSON: budget)
        XCTAssertTrue(after.contains("No unchecked Archiboo rewards"))
        XCTAssertTrue(after.contains("7 more Archiboos to earn.") || after.contains("gap of 7 Archiboos"), after)
        let retry = try await tools.perform("set_saved_task_done", argumentsJSON: check)
        XCTAssertEqual(retry, result)
        let marked = try await journal.read(.personal)
        let stored = try XCTUnwrap(marked.checklist)
        XCTAssertEqual(stored.completed, [footprint.id])
        let storedFootprint = try XCTUnwrap(stored.entries.first { $0.id == footprint.id })
        XCTAssertEqual(stored.taskID(for: storedFootprint), id)
        XCTAssertGreaterThanOrEqual(stored.lastReported(storedFootprint), board.savedAt)
        let restored = try await tools.perform("set_saved_task_done", argumentsJSON: reopen)
        XCTAssertTrue(restored.contains("Unchecked Footprints list 2 Archiboos."))
        let reopenedPlan = try await journal.read(.personal)
        let reopenedBoard = try XCTUnwrap(reopenedPlan.checklist)
        let reopenedFootprint = try XCTUnwrap(reopenedBoard.entries.first { $0.id == footprint.id })
        XCTAssertTrue(reopenedBoard.completed.isEmpty)
        XCTAssertGreaterThanOrEqual(reopenedBoard.lastReported(reopenedFootprint), stored.lastReported(storedFootprint))

        let replacement = DailyGuide.Checklist(guide: guide, openIDs: [0], at: board.savedAt.addingTimeInterval(1))
        try await journal.saveChecklist(replacement, replacing: reopenedBoard, in: .personal)
        for arguments in [check, #"{"task_id":"\#(replacement.taskID(for: footprint))","done":"false"}"#] {
            do {
                _ = try await tools.perform("set_saved_task_done", argumentsJSON: arguments)
                XCTFail("Accepted an old task ID or a non-Boolean checkmark")
            } catch {}
        }
        let finalPlan = try await journal.read(.personal)
        XCTAssertEqual(finalPlan.checklist, replacement)
        await session.close()
    }

    func testSavedBoardsSurviveRelaunchAndTransferWithSeparateCounters() async throws {
        let guide = try await DailyGuide.load(using: fixtureReader())
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let journal = PlayGoalJournal(file: file)
        let mingle = try XCTUnwrap(guide.search("Water the plum trees", on: .mingle).first)
        let board = DailyGuide.Checklist(guide: guide, openIDs: [0, mingle.id, 0])
        XCTAssertEqual(board.open.first?.tasks.count, 2)
        try await journal.saveChecklist(board, replacing: nil, in: .personal)
        let marked = board.changing(0, done: true)
        try await journal.saveChecklist(marked, replacing: board, in: .personal)
        do {
            try await journal.saveChecklist(nil, replacing: board, in: .personal)
            XCTFail("An older window cleared updated checkmarks")
        } catch PlayGoalJournal.InputError.changedChecklist {}

        let reopened = PlayGoalJournal(file: file)
        let plan = try await reopened.read(.personal)
        XCTAssertEqual(plan.checklist?.open.first?.tasks, [mingle])
        // The native controls replace the text, including when a board is the only next move.
        XCTAssertTrue(LocalPlanetSession.firstMoves(plan: plan, agenda: plan.agenda(), progress: nil,
                                                    interactiveRows: true).isEmpty)
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: reopened, gradeReader: fixtureReader())
        let answer = try await session.answer("plan_play_session")
        await session.close()
        XCTAssertTrue(answer.contains("Mingle"))
        XCTAssertFalse(answer.contains("Garden day"))
        let data = try await reopened.exportPlan(in: .personal)
        let target = PlayGoalJournal()
        let planet = PlayGoalScope(journalID: UUID(), role: .init(uid: "1", server: "fixture"))
        do {
            _ = try await target.previewPlan(data, in: planet)
            XCTFail("Device checklist imported into a planet")
        } catch PlayPlanFileError.wrongPlan {}
        let preview = try await target.previewPlan(data, in: .personal)
        let restored = try await target.restore(preview)
        XCTAssertEqual(restored.checklist, marked)
        XCTAssertNil(marked.changing(mingle.id, done: true).advice())
        let unmarked = marked.changing(0, done: false)
        XCTAssertEqual(unmarked.open.flatMap(\.tasks).map(\.id), board.open.flatMap(\.tasks).map(\.id))
        XCTAssertEqual(unmarked.savedAt, board.savedAt)
        let tomorrow = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: board.savedAt))
        XCTAssertTrue(try XCTUnwrap(marked.advice(at: tomorrow)).contains("still open"))
        try await target.saveChecklist(nil, replacing: marked, in: .personal)
        let cleared = try await target.read(.personal)
        XCTAssertNil(cleared.checklist)
    }

    func testGroupOnlyOpenTasksWithMatchingObjectives() async throws {
        let reader = fixtureReader()
        let guide = try await DailyGuide.load(using: reader)
        let bazaar = try XCTUnwrap(guide.search("Welcome").first)
        let activities = guide.activities(openIDs: [bazaar.id, 0] + guide.search("plum trees").map(\.id) + [1])
        XCTAssertEqual(activities.map(\.action), ["Water the plum trees", "Visit the orchard stall", "Gather plums"])
        let goal = try XCTUnwrap(activities.first?.goal(sample: true))
        XCTAssertNil(goal.minutes)
        let note = try XCTUnwrap(goal.note)
        XCTAssertTrue(note.contains("Garden day"))
        XCTAssertTrue(note.contains("Mingle"))
        XCTAssertFalse(note.contains("Gather plums"))

        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), gradeReader: reader)
        let catalogue = try await session.catalogue()
        let ambiguous = try await catalogue.perform("plan_daily_tasks", argumentsJSON:
            #"{"open":[{"board":"footprints","title":"Garden day"}],"bazaar_first_completed":1}"#)
        XCTAssertTrue(ambiguous.contains("Which objective"))
        XCTAssertTrue(ambiguous.contains("3 more to reach 4"))
        XCTAssertTrue(ambiguous.contains("Ferry ticket"))
        let answer = try await catalogue.perform("plan_daily_tasks", argumentsJSON:
            #"{"open":[{"board":"footprints","title":"Garden day","set":1},{"board":"mingle","title":"Water the plum trees"},{"board":"mingle","title":"Hilltop"}]}"#)
        XCTAssertTrue(answer.hasPrefix("Water the plum trees\n"))
        XCTAssertTrue(answer.contains("Sample ribbon × 3"))
        XCTAssertTrue(answer.contains("No match for Hilltop"))
        XCTAssertFalse(answer.contains("Gather plums"))
        await session.close()
    }

    func testSearchUsesTheSameBoardAndSetAsTheNativeGuide() async throws {
        let reader = fixtureReader()
        let guide = try await DailyGuide.load(using: reader)
        XCTAssertEqual(guide.search("Set 3").map(\.action), ["Gather plums"])
        XCTAssertEqual(guide.search("plum trees").map(\.board), [.footprints, .mingle])
        XCTAssertEqual(guide.search("  ", on: .mingle).count, 1)
        XCTAssertEqual(guide.search("Set 1", on: .footprints, sharedOnly: true).map(\.board), [.footprints, .mingle])
        XCTAssertTrue(guide.search("Gather plums", sharedOnly: true).isEmpty)
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), gradeReader: reader)
        let catalogue = try await session.catalogue()
        let answer = try await catalogue.perform("search_daily_tasks", argumentsJSON:
            #"{"query":" PLUM ","board":"footprints"}"#)
        XCTAssertTrue(answer.contains("footprints · Garden day · Set 1 · Water the plum trees"))
        XCTAssertTrue(answer.contains("footprints · Garden day · Set 2 · Gather plums"))
        XCTAssertTrue(answer.contains("footprints · Garden day · Set 3 · Gather plums"))
        XCTAssertFalse(answer.contains("mingle"))
        XCTAssertTrue(answer.contains("Check which"))
        let shared = try await catalogue.perform("search_daily_tasks", argumentsJSON: #"{"shared_only":true}"#)
        XCTAssertTrue(shared.contains("footprints · Garden day · Set 1"))
        XCTAssertTrue(shared.contains("mingle · Water the plum trees"))
        XCTAssertFalse(shared.contains("Gather plums"))
        let plan = try await catalogue.perform("plan_daily_tasks", argumentsJSON:
            #"{"open":[{"board":"footprints","title":"Garden day","set":3}]}"#)
        XCTAssertTrue(plan.hasPrefix("Gather plums\n"))
        XCTAssertTrue(plan.contains("Garden day · Set 3"))
        XCTAssertFalse(plan.contains("Set 2"))
        XCTAssertFalse(plan.contains("Water the plum trees"))
        let ambiguous = try await catalogue.perform("plan_daily_tasks", argumentsJSON:
            #"{"open":[{"board":"footprints","title":"Gather plums"}]}"#)
        XCTAssertTrue(ambiguous.hasPrefix("Which set for Gather plums?"))
        let none = try await catalogue.perform("search_daily_tasks", argumentsJSON: #"{"query":"Hilltop"}"#)
        XCTAssertTrue(none.contains("No matching task"))
        await session.close()
    }

    func testSameObjectiveInDifferentSetsHasIndependentCountersAndRewards() throws {
        let row = #"{"set":3,"task":{"eng":"Wheel"},"goal":{"eng":"Spin"},"reward":[{"name":{"eng":"Snowspring Archiboo"},"qty":2}]}"#
        let other = row.replacingOccurrences(of: #""set":3"#, with: #""set":4"#)
        let data = Data("""
            {"sections":[{"id":"footprints","rows":[\(row),\(row),\(other)]},
                         {"id":"mingle","rows":[{"task":{"eng":"Spin"}}]}]}
            """.utf8)
        let guide = try JSONDecoder().decode(DailyGuide.self, from: data)
        let hits = guide.search("Set 3", on: .footprints, sharedOnly: true)
        XCTAssertEqual(hits.map(\.label), ["Footprints · Wheel · Set 3", "Mingle · Spin"])
        let wheels = guide.search("Wheel")
        XCTAssertEqual(wheels.map(\.sets), [[3], [4]])
        let list = DailyGuide.Checklist(guide: guide, openIDs: wheels.map(\.id))
        XCTAssertEqual(Snowfall.Footprints(list.open)?.potential, 4)
        let checked = list.changing(try XCTUnwrap(wheels.first).id, done: true)
        let restored = try JSONDecoder().decode(DailyGuide.Checklist.self, from: JSONEncoder().encode(checked))
        XCTAssertEqual(restored.open.first?.tasks.map(\.sets), [[4]])
        XCTAssertEqual(Snowfall.Footprints(restored.open)?.potential, 2)
    }

    func testLookupAndSaveAnUnlockWithSeveralCandidateMemos() async throws {
        let reader = fixtureReader()
        let guide = try await MemoGuide.load(using: reader)
        XCTAssertEqual(guide.search().map(\.title), ["Orchard ferry", "Lantern stall"])
        let ferry = try XCTUnwrap(guide.search("ferry").first)
        XCTAssertTrue(ferry.details.contains("Several Memos"))
        XCTAssertTrue(ferry.details.contains("Open the orchard gate"))
        XCTAssertTrue(ferry.details.contains("Meet Pip"))
        let german = try XCTUnwrap(PlayerPassage.render(identifier: "de", locale: Locale(identifier: "de_DE")) { passage in
            guide.search("ferry", copy: .passage(passage)).first?.details ?? ""
        })
        XCTAssertTrue(german.contains("Mehrere Memos haben diesen Titel"), german)
        XCTAssertFalse(german.contains("Requirement:"), german)
        let matches = guide.search("Pip’s Crossing")
        XCTAssertEqual(Set(matches.map(\.id)).count, 2)
        XCTAssertEqual(guide.search(neighbor: "neighbor.7").count, 2)
        XCTAssertEqual(guide.search("Pip’s Crossing", neighbor: "pip").count, 1)
        XCTAssertFalse(try XCTUnwrap(guide.search("Lantern").first).details.contains("Pip"))
        let journal = PlayGoalJournal()
        let plan = try await journal.save(ferry.goal(sample: true), in: .personal)
        XCTAssertTrue(try XCTUnwrap(plan.goals.first?.note).contains("Meet Pip"))
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal, gradeReader: reader)
        let result = try await session.client.callTool(name: "plan_memo",
            arguments: ["neighbor": .string("Pip"), "limit": .int(1)])
        guard case .text(let report, _, _) = result.content.first else { return XCTFail("Missing Memo answer") }
        XCTAssertTrue(report.contains("Unlocks: Orchard ferry"))
        XCTAssertTrue(report.contains("offset 1"))
        XCTAssertFalse(report.contains("A late boat"))
        let saved = try await session.answer("list_play_goals")
        XCTAssertTrue(saved.contains("Unlock Orchard ferry"))
        await session.close()
    }
}
