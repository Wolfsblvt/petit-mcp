import Foundation
@testable import PlanetCore
import PlanetTools
import XCTest

private final class GiftCatalogue: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems ?? []
        let query = Dictionary(uniqueKeysWithValues: fields.map { ($0.name, $0.value ?? "") })
        let body: String
        let code: Int
        switch (url.path, query) {
        case ("/v1/neighbor", ["langs": "eng"]):
            body = #"""
            [
              {"kind":"neighbor","id":"neighbor.1","slug":"orchard-friend","name":{"eng":"Orchard Friend"},"birthday":{"value":{"month":1,"day":2}}},
              {"kind":"neighbor","id":"neighbor.2","slug":"leap","name":{"eng":"Leap"},"birthday":{"value":{"month":2,"day":29}}},
              {"kind":"neighbor","id":"neighbor.3","slug":"first","name":{"eng":"Cove"},"birthday":{"value":{"month":1,"day":1}}},
              {"kind":"neighbor","id":"neighbor.4","slug":"second","name":{"eng":"Cove"},"birthday":null},
              {"kind":"neighbor","id":"neighbor.5","slug":"shore","name":{"eng":"Shore"},"birthday":{"value":{"month":2,"day":30}}}
            ]
            """#
            code = 200
        case ("/v1/neighbor/heyu", ["langs": "eng"]):
            body = ""; code = 503
        case ("/v1/neighbor/orchard-friend", ["langs": "eng"]):
            body = #"{"id":"neighbor.1","kind":"neighbor","slug":"orchard-friend","name":{"eng":"Orchard Friend"},"birthday":{"value":{"day":22,"month":2}},"lovedGifts":[{"id":"sample.1"},{"id":"sample.2"}],"likedGifts":[{"id":"sample.3"}],"dislikedGifts":[{"id":"sample.2"}],"galaxy":{"value":"sample-galaxy"},"unlock":{"value":{"eng":"Meet during the sample event"}},"extra":[{"label":{"eng":"Also likes"},"value":{"eng":"White"}},{"label":{"eng":"Voyage skills"},"value":{"eng":"Expert: Harvesting"}}]}"#
            code = 200
        case ("/v1/entities", ["langs": "eng", "ids": "sample.1,sample.2,sample.3"]):
            body = #"[{"id":"sample.1","name":{"eng":"Plum Lantern"}},{"id":"sample.2","name":{"eng":"Wooden Bench"}}]"#
            code = 200
        case ("/v1/entities", ["langs": "eng", "ids": "sample.1,sample.2,sample.3,furniture.1"]):
            body = #"[{"id":"sample.1","name":{"eng":"Plum Lantern"}},{"id":"furniture.1","name":{"eng":"Sample Table"},"extra":[{"label":{"eng":"Color"},"value":{"eng":"White, Black"}},{"label":{"eng":"Material"},"value":{"eng":"Wood"}}]}]"#
            code = 200
        case ("/v1/datasets/neighbor-routines", ["langs": "eng"]):
            body = #"{"sections":[{"id":"neighbor-13","rows":[{"activity":{"eng":"Someone else"}}]},{"id":"neighbor-1","rows":[{"activity":{"eng":"Reading"},"hours":{"eng":"No set time"},"likes":{"eng":"Any weather"}},{"activity":{"eng":"Fishing"},"hours":{"eng":"6:00–9:00"},"likes":{"eng":"Sunny skies"},"avoids":{"eng":"Rain"},"early":{"eng":"Not yet"},"close":{"eng":"Often"}},{"activity":{"eng":"Idle 1"}},{"activity":{"eng":"Idle 2"}},{"activity":{"eng":"Idle 3"}},{"activity":{"eng":"Idle 4"}}]}]}"#
            code = 200
        case ("/v1/neighbor/keeper", ["langs": "deu,eng"]):
            body = #"{"id":"neighbor.6","kind":"neighbor","slug":"keeper","name":{"eng":"Keeper"},"birthday":{"value":{"day":1,"month":5}},"giftProfile":{"value":"none"},"unlock":{"value":{"eng":"Part of your planet's staff: no Starsea encounter needed."}},"extra":[{"label":{"eng":"Role","deu":"Rolle"},"value":{"eng":"Sells samples","deu":"Verkauft Beispiele"}},{"label":{"eng":"Luca Fruit","deu":"Luca-Frucht"},"value":{"eng":"Sample fruit"}}]}"#
            code = 200
        case ("/v1/neighbor/quiet", ["langs": "eng"]):
            body = #"{"id":"neighbor.2","kind":"neighbor","slug":"quiet","lovedGifts":[]}"#
            code = 200
        default:
            body = ""; code = 404
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class NeighborGuideTests: XCTestCase {
    func testProfileLinesReachThePlayerInTheirLanguage() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GiftCatalogue.self]
        let visit = try await NeighborGuide(session: URLSession(configuration: config)).visit("keeper", language: "deu")
        XCTAssertFalse(visit.hasGiftTastes)
        XCTAssertEqual(visit.birthday, "05-01")
        let title = try XCTUnwrap(visit.birthdayTitle)
        XCTAssertNotEqual(title, "05-01")
        XCTAssertTrue(title.contains("1"), title)
        let german = PlayerPassage.render(identifier: "de", locale: Locale(identifier: "de_DE")) { passage in
            visit.profileFacts.map { visit.shown($0, copy: .passage(passage)) }.joined(separator: "\n")
        }
        let text = try XCTUnwrap(german)
        XCTAssertTrue(text.contains("Begegnung: Gehört zum Personal deines Planeten."), text)
        XCTAssertTrue(text.contains("Rolle: Verkauft Beispiele"), text)
        XCTAssertTrue(text.contains("Luca-Frucht (auf Englisch): Sample fruit"), text)
        XCTAssertFalse(text.contains("Gift tastes"), text)
        // The assistant keeps the source's English lines.
        XCTAssertTrue(visit.profileFacts.contains("Role: Sells samples"))
    }

    func testCandidateTraitsReachTheAssistantWithoutPromotingUnlistedGifts() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GiftCatalogue.self]
        let guide = NeighborGuide(session: URLSession(configuration: config))
        let visit = try await guide.visit("orchard-friend", candidateIDs: ["furniture.1"])
        XCTAssertEqual(visit.candidates.first?.title, "Sample Table")
        XCTAssertNil(visit.candidates.first?.reaction)
        XCTAssertFalse(visit.gifts.contains { $0.id == "furniture.1" })
        XCTAssertEqual(visit.profileFacts, ["Galaxy: sample-galaxy", "Encounter: Meet during the sample event",
                                           "Also likes: White", "Voyage skills: Expert: Harvesting"])
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), neighbors: guide)
        let report = try await session.lookupNeighbor(slug: "orchard-friend", candidateIDs: ["furniture.1"])
        XCTAssertTrue(report.contains("Sample Table [furniture.1] · Unlisted in the public guide"), report)
        XCTAssertTrue(report.contains("Color: White, Black"), report)
        XCTAssertTrue(report.contains("Material: Wood"), report)
        XCTAssertTrue(report.contains("Also likes: White"), report)
        XCTAssertTrue(report.contains("Voyage skills: Expert: Harvesting"), report)
        XCTAssertTrue(report.contains("Fishing · 6:00–9:00 · likes Sunny skies · avoids Rain · new friend: Not yet · close friend: Often\nReading · No set time"), report)
        XCTAssertTrue(report.contains("1 more in the guide") && report.contains("not a timetable"), report)
        XCTAssertFalse(report.contains("Someone else"), report)
        await session.close()
        let shopkeeper = try await guide.pastimes(of: .init(id: "neighbor.2", slug: "quiet", name: nil))
        XCTAssertTrue(shopkeeper.entries.isEmpty)
        XCTAssertTrue(shopkeeper.report.contains("Shopkeepers have no listed pastimes"))
    }

    func testCommunityHintsStayOutOfIndividualReactionsAndSampleVisits() throws {
        var visit = NeighborGuide.Visit(neighbor: .init(id: "neighbor.1019", slug: "heyu", name: nil),
                                        birthday: nil, gifts: [], namesUnavailable: false, marketIDs: nil)
        let hints = try XCTUnwrap(visit.hints)
        XCTAssertEqual(NeighborGuide.giftHints(for: " Heyu ")?.report, hints.report)
        XCTAssertNil(NeighborGuide.giftHints(for: "Orchard Friend"))
        XCTAssertTrue(hints.report.contains("desserts"))
        XCTAssertTrue(visit.report.contains("different additional categories"))
        XCTAssertTrue(visit.report.contains("https://petitplanetwiki.net/neighbors/heyu/"))
        XCTAssertTrue(hints.report.contains("dishes containing seafood"))
        XCTAssertTrue(visit.gifts.isEmpty)
        visit.syntheticExample = true
        XCTAssertNil(visit.hints)
    }

    func testPreLaunchProfilesShowEncounterCautionWithoutGiftAdvice() throws {
        for slug in ["frostia", "nerina"] {
            let visit = NeighborGuide.Visit(neighbor: .init(id: "neighbor.sample", slug: slug, name: nil),
                                            birthday: nil, gifts: [], namesUnavailable: false, marketIDs: nil)
            let hints = try XCTUnwrap(visit.hints)
            XCTAssertTrue(hints.report.contains("before planning a visit or gift"))
            XCTAssertTrue(hints.report.contains("2026-12-16"))
            XCTAssertFalse(hints.report.contains("May like"))
            XCTAssertTrue(visit.favorites(in: PlayGoals()).isEmpty)
        }
    }

    func testPracticeGiftsShareTheSampleCropBagWithoutClaimingACatalogueSource() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "sample-birthdays", withExtension: "json", subdirectory: "Fixtures"))
        let data = try Data(contentsOf: url)
        let visits = try NeighborGuide.sampleVisits(from: data)
        let orchard = try XCTUnwrap(visits.first { $0.neighbor.title == "Orchard Friend" })
        let cove = try XCTUnwrap(visits.first { $0.neighbor.title == "Cove Friend" })
        XCTAssertFalse(cove.report.contains("miracleparade.com"))
        let role = PlanetReading.Role(uid: "7", server: "sample")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let book = PlayGoalJournal()
        let first = try await book.planGiftVisit(cove, giftID: "crop.1", in: scope)
        let counted = try await book.countIngredient(goalID: first.id, itemID: "crop.1", quantity: 1, in: scope)
        XCTAssertEqual(counted.cropBag.first?.itemID, "sample-wheat")
        let promised = try XCTUnwrap(orchard.favorites(in: counted).first)
        XCTAssertEqual(promised.otherVisits, ["Cove Friend"])
        XCTAssertFalse(promised.canSuggest)
        XCTAssertTrue(promised.detail().contains("1 needed for Cove Friend."))
        XCTAssertTrue(try XCTUnwrap(cove.favorites(in: counted).first(where: { $0.id == "crop.1" })).canSuggest)
        let spare = try await book.countFavorite(promised, quantity: 2, in: scope)
        let choice = try XCTUnwrap(orchard.favorites(in: spare).first(where: \.canSuggest))
        XCTAssertEqual(choice.gift.reaction, .loved)
        XCTAssertEqual(spare.cropBag.first?.quantity, 2)
        XCTAssertTrue(spare.ingredientBag.isEmpty)
        do {
            _ = try await book.countFavorite(promised, quantity: nil, in: scope)
            XCTFail("An older guide forgot a newer stack.")
        } catch PlayGoalJournal.InputError.changedPlan {}
        let second = try await book.planGiftVisit(orchard, giftID: choice.id, in: scope)
        let plan = try await book.read(scope)
        XCTAssertTrue(plan.packRecipes([], giftGoals: [first.id, second.id]).covered)
        let fewer = try await book.countFavorite(choice, quantity: 1, in: scope)
        XCTAssertFalse(fewer.packRecipes([], giftGoals: [first.id, second.id]).covered)
        let calendar = try JSONDecoder().decode(NeighborGuide.BirthdayCalendar.self, from: data)
        let start = try XCTUnwrap(NeighborGuide.BirthdayCalendar.gameDate("2026-01-05"))
        let roster = ResidentRoster(names: visits.map(\.neighbor.title), unnamedCount: 0)
        let card = PlanetReading(role: role, source: "Sample planet", observedAt: start, counters: [:], roster: roster)
        let planet = GiftFinder.Planet(card: card, plan: plan, giftCutoff: nil)
        let wheat = try XCTUnwrap(planet.bag.first)
        XCTAssertEqual(wheat.item, "crop.1")
        let page = GiftFinder.sampleLookup(wheat.item, visits: visits, planet: planet)
        guard case .matches(let result) = page.outcome else { return XCTFail(page.text) }
        XCTAssertEqual(result.local.map(\.name), ["Orchard Friend", "Cove Friend"])
        XCTAssertEqual(result.local.map(\.reaction), [.loved, .liked])
        XCTAssertFalse(page.text.contains("Miracle Parade"))
        let birthday = try XCTUnwrap(calendar.week(starting: start, roster: roster, plan: plan).occasions.first)
        XCTAssertEqual(birthday.gift?.giftName, "Wheat")
        let saved = try JSONDecoder().decode(PlayGoals.self, from: JSONEncoder().encode(plan))
        XCTAssertNil(saved.goals.first?.giftVisit?.source)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: book)
        let summary = try await session.answer("list_play_goals")
        XCTAssertTrue(summary.contains("Sample planet"), summary)
        XCTAssertFalse(summary.contains("miracleparade.com"))
        await session.close()
    }

    func testCountBeforePlanningAndKeepTheNewerObservation() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GiftCatalogue.self]
        let guide = NeighborGuide(session: URLSession(configuration: config))
        let visit = try await guide.visit("orchard-friend")
        let scope = PlayGoalScope(journalID: UUID(), role: PlanetReading.Role(uid: "7", server: "fixture"))
        let journal = PlayGoalJournal()
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, neighbors: guide)
        let tools = try await session.catalogue()
        let tool = "record_neighbor_gift_count"
        let args = #"{"slug":"orchard-friend","gift_id":"sample.1","quantity":1}"#
        let receipt = try await tools.perform(tool, argumentsJSON: args)
        XCTAssertTrue(receipt.contains("Check Plum Lantern first."), receipt)
        for invalid in [args.replacingOccurrences(of: "sample.1", with: "sample.2"),
                        args.replacingOccurrences(of: "sample.1", with: "unknown"),
                        args.replacingOccurrences(of: ":1}", with: ":-1}")] {
            do {
                _ = try await tools.perform(tool, argumentsJSON: invalid)
                XCTFail("Accepted an invalid favorite count.")
            } catch {}
        }
        let plan = try await journal.read(scope)
        XCTAssertTrue(plan.goals.isEmpty)
        XCTAssertEqual(plan.ingredientBag.map(\.quantity), [1])
        let favorite = try XCTUnwrap(visit.favorites(in: plan).first)
        do {
            _ = try await journal.countFavorite(favorite, quantity: 4, in: scope,
                                                screenshotTakenAt: Date(timeIntervalSince1970: 1))
            XCTFail("An earlier screenshot overwrote the current count.")
        } catch PlayGoalJournal.InputError.supersededCount {}
        let zero = try await journal.countFavorite(favorite, quantity: 0, in: scope)
        let empty = try XCTUnwrap(visit.favorites(in: zero).first)
        XCTAssertEqual(empty.count?.quantity, 0)
        XCTAssertFalse(empty.canSuggest)
        let cleared = try await journal.countFavorite(empty, quantity: nil, in: scope)
        XCTAssertTrue(cleared.ingredientBag.isEmpty)
        let other = NeighborGuide.Visit(neighbor: .init(id: "neighbor.9", slug: "cove", name: ["eng": "Cove"]),
                                        birthday: nil, gifts: visit.gifts, namesUnavailable: false, marketIDs: [:])
        try await journal.planGiftVisit(other, giftID: "sample.1", in: scope)
        let promised = try await tools.perform(tool, argumentsJSON: args)
        XCTAssertTrue(promised.contains("No spare favorite confirmed."), promised)
        let spare = try await tools.perform(tool, argumentsJSON: args.replacingOccurrences(of: "sample.1", with: "sample.3"))
        XCTAssertTrue(spare.contains("Check sample.3 first."), spare)
        let advice = try await tools.perform("plan_neighbor_gift_from_journal", argumentsJSON: #"{"slug":"orchard-friend"}"#)
        XCTAssertTrue(advice.contains("1 needed for Cove."), advice)
        XCTAssertTrue(advice.contains("Check sample.3 first."), advice)
        _ = try await tools.perform(tool, argumentsJSON: #"{"slug":"orchard-friend","gift_id":"sample.1","quantity":4}"#)
        _ = try await tools.perform("record_neighbor_gift", argumentsJSON:
            #"{"name":"Orchard Friend","gift":"sample.1","gifted_on":"2020-03-08","time_zone":"UTC"}"#)
        let alternatives = try await tools.perform("plan_neighbor_gift_from_journal", argumentsJSON: #"{"slug":"orchard-friend"}"#)
        XCTAssertTrue(alternatives.contains("Variety-first · sample.3 · 1 spare"), alternatives)
        XCTAssertTrue(alternatives.contains("Surplus-first · Plum Lantern · 3 spare"), alternatives)
        let unchanged = try await journal.read(scope)
        XCTAssertEqual(unchanged.goals.compactMap(\.giftVisit?.neighborSlug), ["cove"])
        await session.close()
    }

    func testBirthdayWeekPacksTheEarlierGiftFirstEvenAfterAVisit() async throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "sample-birthdays", withExtension: "json", subdirectory: "Fixtures"))
        let examples = try NeighborGuide.sampleVisits(from: Data(contentsOf: url))
        let dates = #"""
        [
          {"kind":"neighbor","id":"neighbor.1","slug":"orchard-friend","name":{"eng":"Orchard Friend"},"birthday":{"value":{"month":12,"day":31}}},
          {"kind":"neighbor","id":"neighbor.2","slug":"cove-friend","name":{"eng":"Cove Friend"},"birthday":{"value":{"month":1,"day":2}}}
        ]
        """#
        let calendar = try JSONDecoder().decode(NeighborGuide.BirthdayCalendar.self, from: Data(dates.utf8))
        let date = try XCTUnwrap(NeighborGuide.BirthdayCalendar.gameDate("2026-12-31"))
        let roster = ResidentRoster(names: ["Cove Friend", "Orchard Friend", "orchard-friend"], unnamedCount: 0)
        let journal = PlayGoalJournal()
        let scope = PlayGoalScope(journalID: UUID(), role: PlanetReading.Role(uid: "7", server: "sample"))
        let cove = try XCTUnwrap(examples.first { $0.neighbor.title == "Cove Friend" })
        let orchard = try XCTUnwrap(examples.first { $0.neighbor.title == "Orchard Friend" })
        let later = try await journal.planGiftVisit(cove, giftID: "crop.1", in: scope)
        let first = try await journal.planGiftVisit(orchard, giftID: "crop.1", in: scope)
        _ = try await journal.countIngredient(goalID: first.id, itemID: "crop.1", quantity: 1, in: scope)
        let plan = try await journal.setVisited(true, name: "Orchard Friend", in: scope)
        let week = calendar.week(starting: date, roster: roster, plan: plan)
        XCTAssertEqual(week.giftGoalIDs, [first.id, later.id])
        let check = plan.packRecipes([], giftGoals: week.giftGoalIDs)
        XCTAssertFalse(check.covered)
        XCTAssertTrue(check.nextAction.contains("Cove Friend"), check.nextAction)
        _ = try await journal.change(.pause, title: first.title, id: first.id, in: scope)
        let paused = try await journal.read(scope)
        let remaining = calendar.week(starting: date, roster: roster, plan: paused)
        XCTAssertEqual(remaining.giftGoalIDs, [later.id])
        XCTAssertTrue(paused.packRecipes([], giftGoals: remaining.giftGoalIDs).covered)
        XCTAssertEqual(paused.cropBag, plan.cropBag)
        _ = try await journal.change(.reopen, title: first.title, id: first.id, in: scope)
        let completed = try await journal.setCompleted(true, id: first.id, in: scope)
        XCTAssertEqual(calendar.week(starting: date, roster: roster, plan: completed).giftGoalIDs, [later.id])
        XCTAssertEqual(completed.cropBag.first?.quantity, 1)
    }

    func testCalendarUsesGameDatesAndDoesNotInventLeapBirthdays() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GiftCatalogue.self]
        let guide = NeighborGuide(session: URLSession(configuration: config))
        let calendar = try await guide.birthdays()
        let roster = ResidentRoster(names: ["Leap", "Orchard Friend"], unnamedCount: 0)
        func dates(_ start: String) throws -> [String] {
            let day = try XCTUnwrap(NeighborGuide.BirthdayCalendar.gameDate(start))
            return calendar.week(starting: day, roster: roster, plan: PlayGoals()).occasions.map(\.date)
        }
        XCTAssertEqual(try dates("2026-12-26"), [])
        XCTAssertEqual(try dates("2026-12-27"), ["2027-01-02"])
        XCTAssertEqual(try dates("2027-02-26"), [])
        XCTAssertEqual(try dates("2028-02-29"), ["2028-02-29"])
        XCTAssertNil(NeighborGuide.BirthdayCalendar.gameDate("2027-02-29"))
    }

    func testBirthdayToolUsesTheLastRosterAndAnOpenGiftFromThisPlanet() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GiftCatalogue.self]
        let guide = NeighborGuide(session: URLSession(configuration: config))
        let role = PlanetReading.Role(uid: "7", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let roster = ResidentRoster(names: ["Orchard Friend", "Cove", "Shore", "Lost"], unnamedCount: 1)
        let card = PlanetReading(role: role, source: "Early roster", observedAt: .init(timeIntervalSince1970: 1),
                                 counters: [:], roster: roster)
        let later = PlanetReading(role: role, source: "New counts", observedAt: .init(timeIntervalSince1970: 2), counters: [:])
        let session = try await LocalPlanetSession.open(in: scope, readings: [later, card], goals: journal, neighbors: guide)
        let goal = try await journal.planGiftVisit(guide.visit("orchard-friend"), giftID: "sample.1", in: scope)
        let tools = try await session.catalogue()
        let args = #"{"starting":"2026-12-31"}"#
        let result = try await tools.perform("plan_resident_birthdays", argumentsJSON: args)
        for expected in ["2027-01-02 · Orchard Friend", "Bring Plum Lantern", "Early roster", "Cove · several matches",
                         "Shore · birthday unknown", "Lost · no English match", "1 entry had no name."] {
            XCTAssertTrue(result.contains(expected), result)
        }
        XCTAssertFalse(result.contains("Birthday stop"))
        XCTAssertTrue(result.contains("Plum Lantern: 0 of 1 allocated."), result)
        _ = try await journal.countIngredient(goalID: goal.id, itemID: "sample.1", quantity: 1, in: scope)
        let today = #"{"starting":"2027-01-02"}"#
        let first = try await tools.perform("plan_resident_birthdays", argumentsJSON: today)
        XCTAssertTrue(first.contains("Plum Lantern: 1 of 1 allocated."), first)
        XCTAssertTrue(first.contains("Birthday stop for 2027-01-02: Orchard Friend"), first)
        try await journal.setVisited(true, name: "Orchard Friend", in: scope)
        let visited = try await tools.perform("plan_resident_birthdays", argumentsJSON: today)
        XCTAssertFalse(visited.contains("Birthday stop"))
        XCTAssertTrue(visited.contains("Visited today by the device calendar"), visited)
        XCTAssertTrue(visited.contains("Bring Plum Lantern"), visited)
        XCTAssertTrue(visited.contains("Plum Lantern: 1 of 1 allocated."), visited)
        try await journal.setVisited(false, name: "Orchard Friend", in: scope)
        let reversed = try await tools.perform("plan_resident_birthdays", argumentsJSON: today)
        XCTAssertEqual(first, reversed)
        _ = try await journal.setCompleted(true, id: goal.id, in: scope)
        let refreshed = try await tools.perform("plan_resident_birthdays", argumentsJSON: args)
        XCTAssertFalse(refreshed.contains("Bring Plum Lantern"))
        XCTAssertFalse(refreshed.contains("allocated."))
        await session.close()
    }

    func testChooseACountedFavoriteBeforeSavingAGiftVisit() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GiftCatalogue.self]
        let guide = NeighborGuide(session: URLSession(configuration: config))
        let recipes = RecipeGuide(session: URLSession(configuration: config))
        let visit = try await guide.visit("orchard-friend")
        let role = PlanetReading.Role(uid: "7", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, recipes: recipes, neighbors: guide)
        let tools = try await session.catalogue()
        let tool = "plan_neighbor_gift_from_journal"
        let args = #"{"slug":"orchard-friend"}"#
        let empty = try await tools.perform(tool, argumentsJSON: args)
        XCTAssertTrue(empty.contains("No count recorded."), empty)
        XCTAssertFalse(empty.contains("Wooden Bench"), "A conflicting reaction must not become a favorite.")

        let goal = try await journal.planGiftVisit(visit, giftID: "sample.1", in: scope)
        let counted = Date(timeIntervalSince1970: 100)
        try await journal.countIngredient(goalID: goal.id, itemID: "sample.1", quantity: 1, in: scope, now: counted)
        try await journal.setCompleted(true, id: goal.id, in: scope)
        let used = try await tools.perform(tool, argumentsJSON: args)
        XCTAssertTrue(used.contains("Recount before packing."), used)
        XCTAssertFalse(used.contains("Check Plum Lantern first."), used)

        let next = try await journal.planGiftVisit(visit, giftID: "sample.3", in: scope)
        try await journal.countIngredient(goalID: next.id, itemID: "sample.3", quantity: 2, in: scope)
        let fallback = try await tools.perform(tool, argumentsJSON: args)
        XCTAssertTrue(fallback.contains("Check sample.3 first."), fallback)
        let plan = try await journal.countIngredient(goalID: goal.id, itemID: "sample.1", quantity: 1, in: scope)
        let choice = try await tools.perform(tool, argumentsJSON: args)
        XCTAssertTrue(choice.contains("Check Plum Lantern first."), choice)
        let after = try await journal.read(scope)
        XCTAssertEqual(after, plan)
        let zero = try await journal.countIngredient(goalID: goal.id, itemID: "sample.1", quantity: 0, in: scope)
        XCTAssertEqual(visit.favorites(in: zero).first?.count?.quantity, 0)
        XCTAssertEqual(visit.favorites(in: zero).first(where: \.canSuggest)?.id, "sample.3")
        await session.close()
    }

    func testPlanGiftOverMCPAndReadItOfflineFromTheSamePlanet() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GiftCatalogue.self]
        let guide = NeighborGuide(session: URLSession(configuration: config))
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("plans.json")
        let journal = PlayGoalJournal(file: file)
        let role = PlanetReading.Role(uid: "123", server: "sample")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, neighbors: guide)
        let answer = try await session.giftVisitReply(neighborSlug: "orchard-friend", giftID: "sample.1")
        XCTAssertTrue(answer.text.contains("Bring Plum Lantern to Orchard Friend."))
        var goals = try await journal.read(scope).goals
        let first = try XCTUnwrap(goals.first)
        _ = try await journal.change(.save, title: "Afternoon round", id: first.id, priority: 5, minutes: 8, in: scope)
        XCTAssertEqual(answer.goal?.id, first.id)
        XCTAssertEqual(answer.goal?.scope, scope)
        XCTAssertEqual(answer.goal?.packingTarget, .gift(neighbor: "orchard-friend", item: "sample.1"))
        let again = try await session.giftVisitReply(neighborSlug: "orchard-friend", giftID: "sample.1")
        XCTAssertEqual(again.goal?.id, first.id)
        XCTAssertEqual(again.goal?.title, "Afternoon round")
        XCTAssertEqual(again.goal?.packingTarget, answer.goal?.packingTarget)
        let repeated = try await journal.read(scope).goals
        XCTAssertEqual(repeated.first?.giftVisit, first.giftVisit)
        _ = try await session.planGiftVisit(neighborSlug: "orchard-friend", giftID: "sample.3")
        let changed = try await session.reply("list_play_goals", goalID: first.id.uuidString)
        XCTAssertEqual(changed.goal?.packingTarget, .gift(neighbor: "orchard-friend", item: "sample.3"))
        let current = try await journal.read(scope)
        let replacement = try XCTUnwrap(current.goals.first)
        XCTAssertNotEqual(replacement.packingTarget, answer.goal?.packingTarget)
        XCTAssertEqual(replacement.packingTarget, changed.goal?.packingTarget)
        var closed = replacement
        closed.isPutAway = true
        XCTAssertNil(closed.packingTarget)
        closed.completed = true
        XCTAssertNil(closed.packingTarget)
        do {
            _ = try await session.planGiftVisit(neighborSlug: "orchard-friend", giftID: "unlisted")
            XCTFail("An unlisted gift cannot be saved from the catalogue.")
        } catch { }
        await session.close()
        let reopened = PlayGoalJournal(file: file)
        goals = try await reopened.read(scope).goals
        XCTAssertEqual(goals.count, 1)
        XCTAssertEqual(goals.first?.id, first.id)
        XCTAssertEqual(goals.first?.giftVisit?.reaction, .liked)
        let personal = try await reopened.read(.personal)
        XCTAssertTrue(personal.goals.isEmpty)
        let offline = try await LocalPlanetSession.open(in: scope, readings: [], goals: reopened)
        let advice = try await offline.answer("plan_play_session", availableMinutes: 8)
        for expected in ["Afternoon round", "priority 5/5", "8 min", "Bring sample.3 to Orchard Friend"] {
            XCTAssertTrue(advice.contains(expected), expected)
        }
        let list = try await offline.answer("list_play_goals")
        XCTAssertTrue(list.contains("https://miracleparade.com/neighbors/orchard-friend"))
        _ = try await reopened.setCompleted(true, id: first.id, in: scope)
        let visit = try await guide.visit("orchard-friend")
        let next = try await reopened.planGiftVisit(visit, giftID: "sample.1", in: scope)
        XCTAssertNotEqual(next.id, first.id)
        let history = try await reopened.read(scope).goals
        XCTAssertEqual(history.first?.giftVisit?.giftID, "sample.3")
        XCTAssertEqual(history.first?.completed, true)
        await offline.close()
    }

    func testLookupReadsDatedBagAndGiftsWithoutSavingTheNewReaction() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GiftCatalogue.self]
        let guide = NeighborGuide(session: URLSession(configuration: config))
        let role = PlanetReading.Role(uid: "7", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let visit = try await guide.visit("orchard-friend")
        let goal = try await journal.planGiftVisit(visit, giftID: "sample.1", in: scope)
        try await journal.countIngredient(goalID: goal.id, itemID: "sample.1", quantity: 2, in: scope,
                                          now: Date(timeIntervalSince1970: 100))
        for day in 1...6 {
            let gift = ReportedGift(name: "Orchard Friend", gift: "Earlier gift \(day)",
                                    timing: .day(date: "2026-03-0\(day)", timeZone: "UTC"), note: "She smiled")
            try await journal.recordGift(gift, in: scope)
        }
        try await journal.recordGift(.init(name: "Cove", gift: "Hidden gift", timing: .instant(Date(timeIntervalSince1970: 200))), in: scope)
        let before = try await journal.read(scope)
        let session = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, neighbors: guide)
        let report = try await session.lookupNeighbor(slug: "orchard-friend", candidateIDs: ["furniture.1"],
                                                       giftGiven: "Sample Table", giftReaction: "She loved it")
        for expected in ["Plum Lantern · Loved · 2 counted", "1970-01-01", "Earlier gift 6", "She smiled",
                         "Player-reported reaction: She loved it", "This lookup saved nothing", "record_neighbor_gift"] {
            XCTAssertTrue(report.contains(expected), report)
        }
        XCTAssertFalse(report.contains("Earlier gift 1"), report)
        XCTAssertFalse(report.contains("Hidden gift"), report)
        let shown = try await LocalPlanetSession.open(in: scope, readings: [], goals: journal, neighbors: guide,
                                                      displayAdviceCards: true)
        let reply = try await shown.catalogue().reply("lookup_neighbor_gifts", argumentsJSON:
            #"{"slug":"orchard-friend","gift_given":"Sample Table","gift_reaction":"She loved it"}"#)
        XCTAssertTrue(reply.text.contains("record_neighbor_gift"), reply.text)
        for expected in ["Plum Lantern", "Earlier gift 6", "The reaction you saw: She loved it", "I haven’t saved this gift."] {
            XCTAssertTrue(reply.displayText.contains(expected), reply.displayText)
        }
        XCTAssertFalse(reply.displayText.contains("record_neighbor_gift"), reply.displayText)
        XCTAssertFalse(reply.displayText.contains("list_neighbor_gifts"), reply.displayText)
        await shown.close()
        let after = try await journal.read(scope)
        XCTAssertEqual(before, after)
        await session.close()
    }

    func testReadGiftsByPublicNameOverMCPAndKeepUncertainReactionsVisible() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GiftCatalogue.self]
        let guide = NeighborGuide(session: URLSession(configuration: config))
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), neighbors: guide)
        let matches = try await session.lookupNeighbor(query: "Orchard Friend")
        XCTAssertTrue(matches.contains("Orchard Friend (slug: orchard-friend)"))
        let answer = try await session.lookupNeighbor(slug: "orchard-friend")
        for expected in ["Loved: Plum Lantern", "Liked: sample.3", "Conflicting reports: Wooden Bench", "02-22",
                         "Some gift names are unavailable", "https://miracleparade.com/neighbors/orchard-friend"] {
            XCTAssertTrue(answer.contains(expected), expected)
        }
        XCTAssertFalse(answer.contains("Loved: Plum Lantern, Wooden Bench"))
        let loved = try XCTUnwrap(answer.range(of: "Loved: Plum Lantern"))
        let profile = try XCTUnwrap(answer.range(of: "Miracle Parade public profile:"))
        XCTAssertLessThan(loved.lowerBound, profile.lowerBound)
        let empty = try await session.lookupNeighbor(slug: "quiet")
        XCTAssertTrue(empty.contains("No gift preferences are listed"))
        let byName = try await session.lookupNeighbor(query: "Heyu")
        let bySlug = try await session.lookupNeighbor(slug: "heyu")
        XCTAssertTrue(byName.contains("May like · white"))
        XCTAssertTrue(bySlug.contains("Only the bundled gift clues are available"))
        XCTAssertFalse(byName.contains("Loved:"))
        await session.close()
    }
}
