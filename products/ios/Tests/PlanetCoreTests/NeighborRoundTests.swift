import Foundation
import XCTest
@testable import PlanetCore
import PlanetTools

final class NeighborRoundTests: XCTestCase {
    func testUnplannedStopShowsDatedCategoryCluesUntilVisited() async throws {
        let role = PlanetReading.Role(uid: "42", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let card = PlanetReading(role: role, source: "Fixture", observedAt: .now, counters: [:],
                                 roster: .init(names: ["Heyu", "Vale"], unnamedCount: 0))
        let session = try await LocalPlanetSession.open(in: scope, readings: [card], goals: journal)

        let pending = try await session.answer("plan_neighbor_round")
        XCTAssertTrue(pending.contains("desserts"), pending)
        XCTAssertTrue(pending.contains("https://petitplanet.tools/neighbors"), pending)
        XCTAssertFalse(pending.contains("Gift check for remaining stops"), pending)

        _ = try await journal.setVisited(true, name: "Heyu", in: scope)
        let afterVisit = try await session.answer("plan_neighbor_round")
        XCTAssertTrue(afterVisit.contains("Heyu · visited today"), afterVisit)
        XCTAssertFalse(afterVisit.contains("desserts"), afterVisit)
        await session.close()
    }

    func testExtraVisitUsesRequestedOrderAndDateOfLastRoster() async throws {
        let role = PlanetReading.Role(uid: "42", server: "fixture")
        let card = PlanetReading(role: role, source: "Fixture", observedAt: Date(timeIntervalSince1970: 3600),
                                 counters: [:], roster: .init(names: ["Cove", "Hill", "Vale"], unnamedCount: 0,
                                                            favorLevels: ["cove": 2, "hill": 0]))
        let newer = PlanetReading(role: role, source: "Counters", observedAt: Date(timeIntervalSince1970: 7200),
                                  counters: [:], roster: nil)
        let session = try await LocalPlanetSession.open(for: role, readings: [card, newer])
        let tools = try await session.catalogue()
        let priority = try await tools.reply("plan_play_session", argumentsJSON: #"{"lowest_favor_first":true}"#)
        let direct = try await session.reply("plan_play_session", lowestFavorFirst: true)
        for answer in [priority.text, direct.text] {
            XCTAssertTrue(answer.contains("Look for Hill"), answer)
            XCTAssertTrue(answer.contains("Fixture, 1970-01-01T01:00:00Z"), answer)
        }
        let normal = try await session.answer("plan_play_session")
        XCTAssertTrue(normal.contains("Look for Cove"), normal)
        await session.close()
    }

    func testFavorChangesNeedTwoLevelsOnTheSamePlanet() async throws {
        func read(_ day: String, _ rows: String) throws -> PlanetReading {
            let json = #"{"role":{"uid":"7","server":"fixture"},"source":"Card","observed_at":"2026-01-\#(day)T10:00:00Z","facts":{"neighbors":{"entries":[\#(rows)]}}}"#
            return try JSONDecoder().decode(PlanetReading.self, from: Data(json.utf8))
        }
        let before = try read("01", #"{"name":"Cove","favor_level":0},{"name":"Hill","favor_level":1}"#)
        let after = try read("02", #"{"name":"Hill","favor_level":true},{"name":"COVE","favor_level":2},{"name":"Vale","favor_level":-1}"#)
        let session = try await LocalPlanetSession.open(for: after.role, readings: [before, after])
        let roster = try await session.answer("get_resident_roster")
        XCTAssertTrue(roster.contains("Hill\nCOVE · Favor 2\nVale"), roster)
        XCTAssertFalse(roster.contains("Vale · Favor"), roster)
        let comparison = try await session.answer("compare_neighbor_rosters")
        XCTAssertTrue(comparison.contains("COVE · Favor 0 → 2"), comparison)
        XCTAssertFalse(comparison.contains("Hill · Favor"), comparison)
        let visit = try await session.answer("plan_neighbor_round")
        XCTAssertTrue(visit.contains("COVE · Favor 2"), visit)
        await session.close()
        let legacy = try JSONDecoder().decode(ResidentRoster.self, from: Data(#"{"names":["Hill"],"unnamedCount":0}"#.utf8))
        XCTAssertEqual(legacy.label(for: "Hill"), "Hill")
    }

    func testReturningPlayerComparesOnlyDatedResidentListsOnTheSamePlanet() async throws {
        let role = PlanetReading.Role(uid: "7", server: "fixture")
        let other = PlanetReading.Role(uid: "7", server: "elsewhere")
        func card(_ time: Double, _ role: PlanetReading.Role, _ names: [String]?, unnamed: Int = 0) -> PlanetReading {
            PlanetReading(role: role, source: "Sample card", observedAt: Date(timeIntervalSince1970: time),
                          counters: [:], roster: names.map { .init(names: $0, unnamedCount: unnamed) })
        }
        let cards = [card(1, role, ["Aster", "Vale"], unnamed: 1), card(2, role, ["Cove", "Vale"]),
                     card(3, role, ["Rue", "VALE"]), card(4, role, nil), card(5, other, ["Other resident"])]
        let session = try await LocalPlanetSession.open(for: role, readings: cards)
        let latest = try await session.answer("compare_neighbor_rosters")
        XCTAssertTrue(latest.contains("Newly listed: Rue\nNo longer listed: Cove"), latest)
        let dated = try await session.answer("compare_neighbor_rosters", since: "1970-01-01T01:00:01.5+01:00")
        XCTAssertTrue(dated.contains("Newly listed: Rue\nNo longer listed: Aster"), dated)
        XCTAssertTrue(dated.contains("1 earlier, 0 latest"), dated)
        XCTAssertFalse(dated.contains("Other resident"))
        let tooLate = try await session.answer("compare_neighbor_rosters", since: "1970-01-01T00:00:04Z")
        XCTAssertTrue(tooLate.contains("another later list"), tooLate)
        await session.close()
        let emptied = try XCTUnwrap(RosterComparison(for: role, in: cards + [card(6, role, [])]))
        XCTAssertEqual(emptied.noLongerListed, ["Rue", "VALE"])
        XCTAssertTrue(emptied.newlyListed.isEmpty)
    }

    func testTodayRollsOverOnTheLocalCalendarAndUndoPreservesEarlierReports() async throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 3600))
        let beforeMidnight = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-03-01T22:55:00Z"))
        let afterMidnight = beforeMidnight.addingTimeInterval(600)
        let role = PlanetReading.Role(uid: "1", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let card = PlanetReading(role: role, source: "Fixture", observedAt: beforeMidnight, counters: [:],
                                 roster: .init(names: ["Cove", "Hill"], unnamedCount: 0))
        _ = try await journal.setVisited(true, name: "Hill", in: scope, now: beforeMidnight, calendar: calendar)
        let later = try await journal.setVisited(true, name: "Cove", in: scope, now: afterMidnight, calendar: calendar)
        let round = try XCTUnwrap(NeighborRound(card: card, reports: later.visits, now: afterMidnight, calendar: calendar))
        XCTAssertEqual(round.next?.name, "Hill")
        XCTAssertEqual(round.next?.lastReport, beforeMidnight)
        _ = try await journal.setVisited(true, name: "Hill", in: scope, now: afterMidnight, calendar: calendar)
        let repeated = try await journal.setVisited(true, name: "HILL", in: scope, now: afterMidnight.addingTimeInterval(20), calendar: calendar)
        XCTAssertEqual(repeated.visits.count, 3)
        XCTAssertNil(NeighborRound(card: card, reports: repeated.visits, now: afterMidnight, calendar: calendar)?.next)
        let corrected = try await journal.setVisited(false, name: "hill", in: scope, now: afterMidnight, calendar: calendar)
        XCTAssertEqual(corrected.visits.count, 2)
        XCTAssertEqual(corrected.visits.first?.reportedAt, beforeMidnight)
    }

    func testRoundSharesOneBagAcrossRemainingStopsAndRespectsTheTimedPlan() async throws {
        let role = PlanetReading.Role(uid: "1", server: "garden")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let journal = PlayGoalJournal()
        let card = PlanetReading(role: role, source: "Fixture", observedAt: .now, counters: [:],
                                 roster: .init(names: ["Hill", "COVE", "Vale"], unnamedCount: 0,
                                               favorLevels: ["hill": 0, "cove": 2]))
        func visit(_ name: String) -> PlayGoal {
            var goal = PlayGoal(title: "Visit " + name, minutes: 5)
            goal.giftVisit = SavedGiftVisit(neighborSlug: name.lowercased(), neighborName: name, giftID: "sample.1",
                                            giftName: "Pear Lantern", reaction: .loved, savedAt: .now, marketIDs: nil)
            return goal
        }
        let cove = visit("Cove"), hill = visit("Hill")
        try await journal.save(hill, in: scope)
        try await journal.save(cove, in: scope)
        let plan = try await journal.countIngredient(goalID: hill.id, itemID: "sample.1", quantity: 1, in: scope)
        let round = try XCTUnwrap(NeighborRound(card: card, reports: [], goals: plan.goals))
        XCTAssertEqual(round.remainingGiftIDs, [cove.id, hill.id])
        let low = try XCTUnwrap(NeighborRound(card: card, reports: [], goals: plan.goals, lowestFavorFirst: true))
        XCTAssertEqual(low.stops.map(\.name), ["Hill", "COVE", "Vale"])
        XCTAssertEqual(low.remainingGiftIDs, [hill.id, cove.id])
        let now = Date.now
        let visited = try XCTUnwrap(NeighborRound(card: card, reports: [.init(name: "Hill", reportedAt: now)],
                                                 goals: plan.goals, now: now, lowestFavorFirst: true))
        XCTAssertEqual(visited.next?.name, "COVE")
        XCTAssertEqual(visited.remainingGiftIDs, [cove.id])
        XCTAssertEqual(round.additionalStop?.name, "Vale")
        let session = try await LocalPlanetSession.open(in: scope, readings: [card], goals: journal)
        let report = try await session.answer("plan_neighbor_round")
        let tools = try await session.catalogue()
        let priority = try await tools.reply("plan_neighbor_round", argumentsJSON: #"{"lowest_favor_first":true}"#)
        XCTAssertTrue(priority.text.contains("for Hill\nPear Lantern: 1 of 1 allocated."), priority.text)
        XCTAssertTrue(report.contains("Planned gift · Pear Lantern"), report)
        XCTAssertTrue(report.contains("for Cove\nPear Lantern: 1 of 1 allocated."), report)
        XCTAssertTrue(report.contains("for Hill\nPear Lantern: 0 of 1 allocated."), report)
        let timed = try await session.answer("plan_play_session", availableMinutes: 10)
        let skipped = try await session.answer("plan_play_session", availableMinutes: 5, skipGoalIDs: [cove.id.uuidString])
        let tooShort = try await session.answer("plan_play_session", availableMinutes: 2)
        let priorityPlan = try await session.reply("plan_play_session", availableMinutes: 10, lowestFavorFirst: true)
        for answer in [timed, skipped, tooShort, priorityPlan.text] {
            XCTAssertTrue(answer.contains("Look for Vale"), answer)
            XCTAssertFalse(answer.contains("Look for COVE"), answer)
        }

        _ = try await session.setNeighborVisited("Cove", visited: true)
        let left = try await session.answer("plan_neighbor_round")
        let afterVisit = try await session.answer("plan_play_session", availableMinutes: 10)
        XCTAssertTrue(afterVisit.contains("You recorded a visit today. The gift is still open."), afterVisit)
        XCTAssertTrue(afterVisit.contains("Check your bag before setting out."), afterVisit)
        XCTAssertTrue(left.contains("Open gift goal · Pear Lantern"), left)
        XCTAssertTrue(left.contains("Recorded counts cover 1 × Pear Lantern for Hill."), left)
        let saved = try await journal.read(scope)
        XCTAssertEqual(saved.goals, plan.goals)
        XCTAssertEqual(saved.ingredientBag, plan.ingredientBag)
        _ = try await session.setNeighborVisited("Cove", visited: false)
        let restored = try await session.answer("plan_neighbor_round")
        XCTAssertEqual(restored, report)
        await session.close()

        var duplicate = visit("Cove")
        let ambiguous = try XCTUnwrap(NeighborRound(card: card, reports: [], goals: plan.goals + [duplicate, visit("Rue")]))
        XCTAssertEqual(ambiguous.remainingGiftIDs, [hill.id])
        XCTAssertTrue(ambiguous.next?.giftNote?.contains("Several open gift goals") == true)
        duplicate.completed = true
        let resolved = try XCTUnwrap(NeighborRound(card: card, reports: [], goals: plan.goals + [duplicate]))
        XCTAssertEqual(resolved.remainingGiftIDs, [cove.id, hill.id])
    }

    func testMCPKeepsDateOnlyGiftReportsSeparateFromVisitsAfterReopening() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("goals.json")
        let role = PlanetReading.Role(uid: "1", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let card = PlanetReading(role: role, source: "Fixture roster", observedAt: Date(timeIntervalSince1970: 0), counters: [:],
                                 roster: .init(names: ["Cove", "Hill"], unnamedCount: 0))
        let journal = PlayGoalJournal(file: file)
        let session = try await LocalPlanetSession.open(in: scope, readings: [card], goals: journal)
        let tools = try await session.catalogue()
        let reported = try await tools.perform("record_neighbor_gift", argumentsJSON:
            #"{"name":"Cove","gift":"forage.10","gifted_on":"2026-03-08","time_zone":"America/New_York","gift_source":"screenshot"}"#)
        XCTAssertTrue(reported.contains("2026-03-08 (America/New_York, time unknown)"), reported)
        _ = try await session.setNeighborVisited("Hill", visited: true)
        await session.close()

        let reopened = PlayGoalJournal(file: file)
        let saved = try await reopened.read(scope)
        XCTAssertEqual(saved.visits.map(\.name), ["Hill"])
        let gift = try XCTUnwrap(saved.giftReports.first)
        XCTAssertEqual(gift.source, .screenshot)
        XCTAssertEqual(gift.timing.dayBounds?.duration, 23 * 60 * 60)
        let countAt = try XCTUnwrap(PlanetReading.instant("2026-03-08T06:00:00Z"))
        let laterAt = try XCTUnwrap(PlanetReading.instant("2026-03-09T04:00:00Z"))
        XCTAssertTrue(saved.needsRecount(BagCrop(itemID: "forage.10", name: nil, quantity: 3, observedAt: countAt)))
        XCTAssertFalse(saved.needsRecount(BagCrop(itemID: "forage.10", name: nil, quantity: 3, observedAt: laterAt)))

        let fresh = try await LocalPlanetSession.open(in: scope, readings: [card], goals: reopened)
        let resumed = try await fresh.catalogue()
        let recall = try await resumed.perform("list_neighbor_gifts", argumentsJSON: #"{"name":"cove"}"#)
        XCTAssertTrue(recall.contains("forage.10"), recall)
        let ambiguous = try await resumed.perform("plan_neighbor_round", argumentsJSON: #"{"gifted_since":"2026-03-08T06:00:00Z"}"#)
        XCTAssertTrue(ambiguous.contains("Cove · A date-only report overlaps"), ambiguous)
        XCTAssertTrue(ambiguous.contains("Hill · No gift confirmed"), ambiguous)
        let definite = try await resumed.perform("plan_neighbor_round", argumentsJSON: #"{"gifted_since":"2026-03-08T05:00:00Z"}"#)
        XCTAssertTrue(definite.contains("Cove · Gift already reported"), definite)
        _ = try await resumed.perform("record_neighbor_gift", argumentsJSON:
            #"{"name":"COVE","gift":"forage.11","gifted_on":"2026-03-08","time_zone":"America/New_York"}"#)
        let corrected = try await reopened.read(scope)
        XCTAssertEqual(corrected.giftReports.map(\.gift), ["forage.11"])
        _ = try await resumed.perform("forget_neighbor_gift", argumentsJSON:
            #"{"name":"Cove","gifted_on":"2026-03-08","time_zone":"America/New_York"}"#)
        let cleared = try await reopened.read(scope)
        XCTAssertTrue(cleared.giftReports.isEmpty)
        XCTAssertEqual(cleared.visits, saved.visits)
        await fresh.close()
    }

    func testMCPAndFirstMoveUseTheSameReopenedPlanetVisitReports() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("goals.json")
        let id = UUID()
        let role = PlanetReading.Role(uid: "1", server: "fixture")
        let scope = PlayGoalScope(journalID: id, role: role)
        let card = PlanetReading(role: role, source: "Fixture roster", observedAt: Date(timeIntervalSince1970: 0), counters: [:],
                                 roster: .init(names: ["Cove", "Hill"], unnamedCount: 1))
        let journal = PlayGoalJournal(file: file)
        let session = try await LocalPlanetSession.open(in: scope, readings: [card], goals: journal)
        _ = try await session.setNeighborVisited("COVE", visited: true)
        _ = try await session.setNeighborVisited("Cove", visited: true)
        do {
            _ = try await session.setNeighborVisited("Other", visited: true)
            XCTFail("An absent name must not create a visit from the roster tool")
        } catch { }
        await session.close()
        let reopened = PlayGoalJournal(file: file)
        let saved = try await reopened.read(scope)
        XCTAssertEqual(saved.visits.map(\.name), ["Cove"])
        let advice = LocalPlanetSession.firstMoves(plan: saved, agenda: saved.agenda(availableMinutes: 10), progress: nil, rosterCard: card)
        XCTAssertTrue(advice[0].contains("Look for Hill"))
        let interactive = LocalPlanetSession.firstMoves(plan: saved, agenda: saved.agenda(), progress: nil,
                                                        rosterCard: card, interactiveRows: true)
        XCTAssertFalse(interactive.contains { $0.contains("Look for Hill") || $0.contains("two task boards") })
        XCTAssertEqual(NeighborRound(card: card, reports: saved.visits)?.additionalStop?.name, "Hill")
        let all = try await reopened.setVisited(true, name: "Hill", in: scope)
        XCTAssertNil(NeighborRound(card: card, reports: all.visits)?.additionalStop)
        let corrected = try await reopened.setVisited(false, name: "Hill", in: scope)
        XCTAssertEqual(corrected.visits, saved.visits)
        XCTAssertEqual(NeighborRound(card: card, reports: corrected.visits)?.additionalStop?.name, "Hill")
        let fresh = try await LocalPlanetSession.open(in: scope, readings: [card], goals: reopened)
        let first = try await fresh.answer("plan_play_session", availableMinutes: 10)
        XCTAssertEqual(first, advice.joined(separator: "\n"))
        let report = try await fresh.answer("plan_neighbor_round")
        XCTAssertTrue(report.contains("Cove · visited today"))
        XCTAssertTrue(report.contains("1 entry had no name."))
        await fresh.close()
        for other in [PlayGoalScope(journalID: UUID(), role: role), .init(journalID: id, role: .init(uid: "1", server: "other")), .personal] {
            let isolated = try await reopened.read(other)
            XCTAssertTrue(isolated.visits.isEmpty)
        }
    }
}
