import Foundation
import MCP
import PlanetCore
@testable import PlanetTools
import XCTest

final class SnowfallReportTests: XCTestCase {
    func testReportReopensAndTravelsOnlyInTheMatchingNativePlan() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("plan.json")
        let planet = PlayGoalScope(journalID: UUID(), role: .init(uid: "123", server: "fixture"))
        let other = PlayGoalScope(journalID: UUID(), role: .init(uid: "124", server: "fixture"))
        let journal = PlayGoalJournal(file: file)
        let report = SnowfallReport(neighbor: "Heyu", source: .screenshot, observedAt: "2026-12-11T09:00:00+08:00",
                                    completedStage: 0, remainingForNextStage: 2, availableArchiboos: 3, hasTravelPass: false)
        let now = Snowfall.start.addingTimeInterval(86_400 * 10)
        try await journal.saveSnowfall(report, in: planet, now: now)
        try await journal.saveSnowfall(report, in: planet, now: now)
        let reopened = PlayGoalJournal(file: file)
        let stored = try await reopened.read(planet)
        let foreign = try await reopened.read(other)
        XCTAssertEqual(stored.snowfallReports, [report])
        XCTAssertTrue(foreign.snowfallReports.isEmpty)

        let backup = try await reopened.exportPlan(in: planet, at: now)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: backup) as? [String: Any])
        XCTAssertEqual(object["format"] as? String, "petit-play-plan-v4")
        let receiver = PlayGoalJournal()
        let sameRole = PlayGoalScope(journalID: UUID(), role: try XCTUnwrap(planet.role))
        let preview = try await receiver.previewPlan(backup, in: sameRole)
        let restored = try await receiver.restore(preview)
        XCTAssertEqual(restored.snowfallReports, [report])
        do {
            _ = try await receiver.previewPlan(backup, in: other)
            XCTFail("Another planet must not receive the report.")
        } catch PlayPlanFileError.wrongPlan {}
        object["format"] = "petit-play-plan-v3"
        do {
            _ = try await receiver.previewPlan(JSONSerialization.data(withJSONObject: object), in: sameRole)
            XCTFail("The earlier format cannot declare a backup with Snowfall reports.")
        } catch PlayPlanFileError.unreadable {}
        let desktop = try await reopened.exportPortablePlayer(in: planet, at: now)
        XCTAssertTrue(desktop.omitted.contains { $0.contains("Snowfall report") })

        let corrected = SnowfallReport(id: report.id, neighbor: report.neighbor, source: report.source,
                                       observedAt: report.observedAt, completedStage: 1)
        try await reopened.saveSnowfall(corrected, replacing: report, in: planet, now: now)
        do {
            _ = try await reopened.forgetSnowfall(report, in: planet)
            XCTFail("Forgetting a report from its previous snapshot would erase the correction.")
        } catch SnowfallReportError.changedReport {}
        let removed = try await reopened.forgetSnowfall(corrected, in: planet)
        XCTAssertTrue(removed)
        let after = try await reopened.read(planet)
        XCTAssertTrue(after.snowfallReports.isEmpty)
    }

    func testAssistantReopensOnlyAnExactReportAndKeepsUnknownTimingUnknown() async throws {
        let planet = PlayGoalScope(journalID: UUID(), role: .init(uid: "123", server: "fixture"))
        let journal = PlayGoalJournal()
        let now = Snowfall.end
        let reportID = UUID().uuidString
        let when = now.addingTimeInterval(-1).ISO8601Format()
        let undated: [String: Value] = ["report_id": .string(reportID), "neighbor": "Heyu", "source": "screenshot",
                                         "starsea_encounters": 2, "bond_level": 2]
        let dated = undated.merging(["observed_at": .string(when)]) { _, new in new }
        let selection: [String: Value] = ["saved_report_id": .string(reportID)]
        func run(_ tool: Tool, _ args: [String: Value], scope: PlayGoalScope? = nil) async throws -> String {
            try await SnowfallLookup.run(tool.name, args, reader: .shared, journal: journal, scope: scope ?? planet, at: now)
        }

        _ = try await run(SnowfallLookup.record, ["report": .object(undated)])
        let earlier = try await run(SnowfallLookup.invitation, selection)
        XCTAssertTrue(earlier.contains("observation time is unknown"))
        XCTAssertFalse(earlier.contains("shows both requirements"))
        let listed = try await run(SnowfallLookup.reports, ["report_id": .string(reportID)])
        let snapshot = try XCTUnwrap(listed.components(separatedBy: "\n\n").last)
        let picked = try JSONDecoder().decode(Value.self, from: Data(snapshot.utf8))
        XCTAssertEqual(picked, .object(undated))
        _ = try await run(SnowfallLookup.record, ["report": .object(dated), "replacing": picked])
        let later = try await run(SnowfallLookup.invitation, selection)
        XCTAssertTrue(later.contains("dated report shows both requirements"))
        XCTAssertTrue(later.contains(when))
        do {
            _ = try await run(SnowfallLookup.invitation, selection.merging(["bond_level": 0]) { _, new in new })
            XCTFail("Reading a saved report must not blend unrelated observations.")
        } catch MCPError.invalidParams {}
        let other = PlayGoalScope(journalID: UUID(), role: .init(uid: "124", server: "fixture"))
        do {
            _ = try await run(SnowfallLookup.invitation, selection, scope: other)
            XCTFail("A report ID must not resolve across planets.")
        } catch MCPError.invalidParams {}
    }
}
