import Foundation
import XCTest
@testable import PlanetCore
import PlanetTools

final class NeighborRoundTests: XCTestCase {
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
