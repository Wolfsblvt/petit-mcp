import Foundation
import PlanetCore
import PlanetTools
import XCTest

final class SnowfallGuideTests: XCTestCase {
    private func sample() throws -> SnowfallGuide {
        let file = try XCTUnwrap(Bundle.module.url(forResource: "sample-snowfall", withExtension: "json", subdirectory: "Fixtures"))
        return try JSONDecoder().decode(SnowfallGuide.self, from: Data(contentsOf: file))
    }

    func testOnlyOpenFootprintsCanNarrowTheSeasonalGap() throws {
        let file = try XCTUnwrap(Bundle.module.url(forResource: "sample-daily", withExtension: "json", subdirectory: "Fixtures"))
        let daily = try JSONDecoder().decode(DailyGuide.self, from: Data(contentsOf: file))
        let guide = try sample()
        let reward = try XCTUnwrap(guide.search("sail", neighbor: "Heyu").first)
        let mingle = try XCTUnwrap(daily.search("pear trees", on: .mingle).first)
        let activities = daily.activities(openIDs: [0, 0, mingle.id])
        let tasks = try XCTUnwrap(Snowfall.Footprints(activities + activities))
        XCTAssertEqual(tasks.potential, 2)
        XCTAssertFalse(tasks.details.contains("Mingle"))
        XCTAssertNil(Snowfall.Footprints(daily.activities(openIDs: [1, mingle.id])))
        func estimate(_ balance: Int?, remaining: Int? = 2, at now: Date = Snowfall.start) -> String {
            guide.budget(for: reward, completed: 0, remaining: remaining, balance: balance, footprints: tasks, at: now)
        }
        XCTAssertTrue(estimate(3).hasPrefix("7 more Archiboos to earn."))
        XCTAssertTrue(estimate(3).contains("still need 5 Archiboos"))
        XCTAssertTrue(estimate(3, remaining: nil).contains("still need 3–9 Archiboos"))
        XCTAssertTrue(estimate(8).contains("could cover the gap"))
        XCTAssertTrue(estimate(8, remaining: nil).contains("may need up to 4 more"))
        XCTAssertFalse(estimate(nil).contains("If you collect"))
        XCTAssertFalse(estimate(3, at: Snowfall.end).contains("If you collect"))
    }

    func testStageCostsAndPartialProgressAreScopedToOneNeighbor() throws {
        let guide = try sample()
        let reward = try XCTUnwrap(guide.search("sail", neighbor: "Heyu").first)
        XCTAssertEqual(reward.track, "Travel Pass")
        let now = Snowfall.start
        XCTAssertTrue(guide.budget(for: reward, completed: nil, remaining: nil, balance: 3, at: now).hasPrefix("14 Archiboos from the start"))
        XCTAssertTrue(guide.budget(for: reward, completed: 0, remaining: nil, balance: 3, at: now).hasPrefix("5–11 more"))
        XCTAssertEqual(guide.budget(for: reward, completed: 0, remaining: 2, balance: 3, at: now), "7 more Archiboos to earn.")
        XCTAssertTrue(guide.budget(for: reward, completed: 1, remaining: 0, balance: 0, at: now).contains("covers this stage"))
        XCTAssertTrue(guide.budget(for: reward, completed: 1, remaining: 10, balance: nil).contains("full cost is 8"))
        XCTAssertTrue(guide.budget(for: reward, completed: 2, remaining: nil, balance: nil).contains("Stage reached"))
        let scarf = try XCTUnwrap(guide.search("pear", neighbor: "Heyu").first { $0.stage == 2 })
        XCTAssertEqual(scarf.extra, 3)
        let boots = try XCTUnwrap(guide.search("boots", neighbor: nil).first)
        XCTAssertTrue(guide.budget(for: boots, completed: 0, remaining: nil, balance: nil).contains("cost of stage 1"))
        XCTAssertTrue(guide.budget(for: boots, completed: 1, remaining: nil, balance: nil).contains("cost of stage 2"))
    }

    func testPassSalesAndRewardAccessAreSeparateFromTheStageBudget() throws {
        let guide = try sample()
        let sail = try XCTUnwrap(guide.search("sail", neighbor: "Heyu").first)
        let free = try XCTUnwrap(guide.freeAlternatives(for: sail).first)
        XCTAssertEqual(free.title, "Pear scarf")
        let cutoff = Snowfall.passSalesEnd
        XCTAssertTrue(Snowfall.passSales(at: cutoff.addingTimeInterval(-1)).contains("sales close "))
        XCTAssertTrue(Snowfall.passSales(at: cutoff).contains("sales closed "))
        XCTAssertTrue(Snowfall.period(at: cutoff).contains("Redeem before"))
        XCTAssertTrue(sail.access(hasTravelPass: false, at: cutoff).contains("reported no Travel Pass"))
        XCTAssertTrue(sail.access(hasTravelPass: nil, at: cutoff).contains("Check whether"))
        XCTAssertTrue(sail.access(hasTravelPass: true, at: cutoff).contains("covers this reward track"))
        XCTAssertTrue(free.access(hasTravelPass: false, at: cutoff).contains("free track"))
        XCTAssertTrue(sail.access(hasTravelPass: true, at: Snowfall.end).contains("redemption has closed"))
        let historical = guide.budget(for: sail, completed: 0, remaining: 2, balance: 3, at: Snowfall.end)
        XCTAssertTrue(historical.contains("gap of 7 Archiboos"))
        XCTAssertFalse(historical.contains("to earn"))
    }

    func testDatedInvitationRetainsEvidenceAtTheSeasonBoundary() throws {
        let lastReading = Snowfall.end.addingTimeInterval(-1)
        let beforeStart = Snowfall.start.addingTimeInterval(-1)
        let afterEnd = Snowfall.end.addingTimeInterval(1)
        let reached = Snowfall.invitation("Heyu", encounters: 2, bond: 2, observedAt: lastReading, at: afterEnd)
        XCTAssertTrue(reached.contains("dated report shows both requirements"))
        XCTAssertTrue(reached.contains("Check the move-in invitation"))
        let atEnd = Snowfall.invitation("Heyu", encounters: 2, bond: 2, observedAt: Snowfall.end, at: afterEnd)
        XCTAssertTrue(atEnd.contains("Check whether"))
        let undated = Snowfall.invitation("Heyu", encounters: 2, bond: 2, at: afterEnd)
        XCTAssertEqual(undated, atEnd)
        let incomplete = Snowfall.invitation("Heyu", encounters: 1, bond: 2, observedAt: lastReading, at: afterEnd)
        XCTAssertEqual(incomplete, atEnd)
        let early = Snowfall.invitation("Heyu", encounters: 2, bond: 2, observedAt: beforeStart, at: Snowfall.start)
        XCTAssertTrue(early.contains("since the season began"))
    }

    func testInvitationNeedsBothReadingsWithinTheSeason() async throws {
        let now = Snowfall.start
        XCTAssertTrue(Snowfall.invitation("Heyu", encounters: 1, bond: 2, at: now).contains("1 more"))
        XCTAssertTrue(Snowfall.invitation("Heyu", encounters: 2, bond: nil, at: now).contains("Check your Bond"))
        XCTAssertTrue(Snowfall.invitation("Heyu", encounters: 2, bond: 2, at: now).contains("move-in invitation"))
        XCTAssertTrue(Snowfall.invitation("Heyu", encounters: 2, bond: 2, at: Snowfall.end).contains("before the season ended"))
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal())
        let catalogue = try await session.catalogue()
        XCTAssertTrue(catalogue.contains("plan_snowfall_invitation"))
        XCTAssertFalse(catalogue.questions.contains { $0.id == "plan_snowfall_invitation" })
        let answer = try await catalogue.perform("plan_snowfall_invitation", argumentsJSON:
            #"{"neighbor":"Medowlyn","bond_level":2,"starsea_encounters":1}"#)
        XCTAssertTrue(answer.contains("Medowlyn"))
        XCTAssertTrue(answer.contains(Snowfall.notice.absoluteString))
        XCTAssertTrue(answer.contains(Snowfall.requirements))
        let dated = try await catalogue.perform("plan_snowfall_invitation", argumentsJSON:
            #"{"neighbor":"Medowlyn","bond_level":2,"starsea_encounters":2,"observed_at":"2026-12-11T09:00:00+08:00"}"#)
        XCTAssertTrue(dated.contains("Player report from 2026-12-11T01:00:00Z."), dated)
        await session.close()
    }
}
