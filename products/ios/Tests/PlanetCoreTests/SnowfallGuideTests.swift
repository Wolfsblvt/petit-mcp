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
        XCTAssertTrue(guide.budget(for: reward, completed: nil, remaining: nil, balance: 3).hasPrefix("14 Archiboos from the start"))
        XCTAssertTrue(guide.budget(for: reward, completed: 0, remaining: nil, balance: 3).hasPrefix("5–11 more"))
        XCTAssertEqual(guide.budget(for: reward, completed: 0, remaining: 2, balance: 3), "7 more Archiboos to earn.")
        XCTAssertTrue(guide.budget(for: reward, completed: 1, remaining: 0, balance: 0).contains("covers this stage"))
        XCTAssertTrue(guide.budget(for: reward, completed: 1, remaining: 10, balance: nil).contains("full cost is 8"))
        XCTAssertTrue(guide.budget(for: reward, completed: 2, remaining: nil, balance: nil).contains("Stage reached"))
        let scarf = try XCTUnwrap(guide.search("pear", neighbor: "Heyu").first { $0.stage == 2 })
        XCTAssertEqual(scarf.extra, 3)
        let boots = try XCTUnwrap(guide.search("boots", neighbor: nil).first)
        XCTAssertTrue(guide.budget(for: boots, completed: 0, remaining: nil, balance: nil).contains("cost of stage 1"))
        XCTAssertTrue(guide.budget(for: boots, completed: 1, remaining: nil, balance: nil).contains("cost of stage 2"))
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
        await session.close()
    }
}
