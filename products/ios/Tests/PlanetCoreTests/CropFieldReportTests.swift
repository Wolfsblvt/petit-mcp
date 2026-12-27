import Foundation
import PlanetCore
@testable import PlanetTools
import MCP
import XCTest

final class CropFieldReportTests: XCTestCase {
    func testCheckExistingPairBeforeMovingWholeParents() throws {
        typealias Tile = CropFieldReport.Tile
        let plump = CropFieldReport.Position(row: 0, column: 0)
        let strange = CropFieldReport.Position(row: 0, column: 1)
        let check = CropFieldReport.Position(row: 1, column: 1)
        let otherEmpty = CropFieldReport.Position(row: 1, column: 0)
        let fixed: [Tile] = [
            .init(position: plump, state: .ripe, crop: "Sunbean", grade: .plump),
            .init(position: strange, state: .ripe, crop: "Sunbean", grade: .strange),
            .init(position: otherEmpty, state: .empty), .init(position: .init(row: -1, column: 0), state: .untilled),
            .init(position: .init(row: 0, column: 3), state: .empty), .init(position: .init(row: 0, column: 4), state: .empty),
            .init(position: .init(row: 1, column: 3), state: .empty), .init(position: .init(row: 1, column: 4), state: .empty),
        ]
        let uncertain = CropFieldReport(tiles: fixed + [.init(position: check, state: .unknown)], source: .playerReport, seedsOnHand: 2)
        let needsCheck = try uncertain.plan(crop: "Sunbean")
        XCTAssertEqual(needsCheck.checkTiles, [check])
        XCTAssertEqual(needsCheck.parents.map(\.tile), [plump, strange])
        XCTAssertNil(needsCheck.replanting)
        XCTAssertEqual(needsCheck.seedBudget, 0)
        XCTAssertFalse(uncertain.report(needsCheck).contains { $0.hasPrefix("Move the whole") })

        let cleared = CropFieldReport(tiles: fixed + [.init(position: check, state: .empty)], source: .playerReport, seedsOnHand: 2)
        let sow = try cleared.plan(crop: "Sunbean")
        XCTAssertEqual(sow.candidates.map(\.tile), [otherEmpty, check])
        XCTAssertNil(sow.replanting)

        let blocked = CropFieldReport(tiles: fixed + [.init(position: check, state: .untilled)], source: .playerReport, seedsOnHand: 2)
        let move = try blocked.plan(crop: "Sunbean")
        XCTAssertTrue(move.checkTiles.isEmpty)
        XCTAssertEqual(Set(try XCTUnwrap(move.replanting).moves.compactMap(\.fromTile)), [plump, strange])
    }

    func testOneDugUpParentOpensBothConfirmedSquares() async throws {
        typealias Tile = CropFieldReport.Tile
        typealias Position = CropFieldReport.Position
        let plump = Position(row: 1, column: 0)
        let placement = Position(row: 1, column: 1)
        let aboveLeft = Position(row: 0, column: 0)
        let aboveRight = Position(row: 0, column: 1)
        let belowLeft = Position(row: 2, column: 0)
        let belowRight = Position(row: 2, column: 1)
        let fixed: [Tile] = [
            .init(position: plump, state: .ripe, crop: "Sunbean", grade: .plump),
            .init(position: placement, state: .empty), .init(position: aboveLeft, state: .empty),
            .init(position: belowLeft, state: .empty), .init(position: belowRight, state: .empty),
        ]
        let confirmed = CropFieldReport(tiles: fixed + [.init(position: aboveRight, state: .empty)],
                                         source: .playerReport, farmingSkill: 7, seedsOnHand: 3, dugUpPlants: .init(strange: 1))
        let plan = try confirmed.plan(crop: "Sunbean")
        let option = try XCTUnwrap(plan.replanting)
        XCTAssertEqual(option.moves.map(\.parent.tile), [placement])
        XCTAssertEqual(option.moves.map(\.parent.grade), [.strange])
        XCTAssertNil(option.moves.first?.fromTile)
        XCTAssertEqual(option.sowAfterReplanting, [aboveLeft, aboveRight, belowLeft, belowRight])
        XCTAssertEqual(plan.parents.map(\.tile), [plump])
        XCTAssertEqual(plan.seedBudget, 3)

        let uncertain = CropFieldReport(tiles: fixed + [.init(position: aboveRight, state: .unknown)],
                                         source: .playerReport, seedsOnHand: 3, dugUpPlants: .init(strange: 1))
        XCTAssertEqual(try uncertain.plan(crop: "Sunbean").replanting?.sowAfterReplanting, [belowLeft, belowRight])

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureGuides.self]
        let reader = CatalogueReader(session: URLSession(configuration: config))
        let field = try JSONDecoder().decode(Value.self, from: JSONEncoder().encode(confirmed))
        let answer = try await CropBreedingLookup.run(CropBreedingLookup.tool.name,
            ["crop": .string("Sunbean"), "field": field], reader: reader, journal: PlayGoalJournal(), scope: .personal)
        XCTAssertTrue(answer.contains("Move the whole strange plant from the dug-up plants to row 1, column 1"), answer)
        XCTAssertTrue(answer.contains("row 0, column 0 / row 0, column 1 / row 2, column 0 / row 2, column 1"), answer)
        let locked = try await CropBreedingAdvice.preview(crop: "Sunbean", target: .radiantCrown, field: confirmed, reader: reader)
        XCTAssertTrue(locked.text.contains("Level up first."), locked.text)
        XCTAssertFalse(locked.text.contains("Move the whole"), locked.text)
        XCTAssertTrue(locked.text.contains("Possible sowing plots"), locked.text)
        XCTAssertEqual(locked.layout.replanting?.sowAfterReplanting, option.sowAfterReplanting)
        let unknownSkill = CropFieldReport(tiles: confirmed.tiles, source: .playerReport,
                                           seedsOnHand: 3, dugUpPlants: .init(strange: 1))
        let unchecked = try await CropBreedingAdvice.preview(crop: "Sunbean", target: .dreamcrown, field: unknownSkill, reader: reader)
        XCTAssertFalse(unchecked.text.contains("Move the whole"), unchecked.text)
        XCTAssertTrue(unchecked.text.contains("Check your Farming Skill"), unchecked.text)
    }

    func testFutureFieldWaitsBeforeAdvisingAParentMove() async throws {
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "11", server: "fixture"))
        let journal = PlayGoalJournal()
        let later = Date.now.addingTimeInterval(90)
        let stamp = PlanetReading.exportTimestamp(later)
        let field = CropFieldReport(tiles: [
            .init(position: .init(row: 0, column: 0), state: .ripe, crop: "Sunbean", grade: .plump),
            .init(position: .init(row: 0, column: 1), state: .empty),
            .init(position: .init(row: 1, column: 0), state: .empty),
            .init(position: .init(row: 1, column: 1), state: .empty),
            .init(position: .init(row: 5, column: 5), state: .ripe, crop: "Sunbean", grade: .strange)
        ], source: .screenshot, observedAt: stamp, farmingSkill: 7, seedsOnHand: 1)
        let report = CropFieldReport.Saved(name: "Orchard", crop: "Sunbean", target: .dreamcrown, field: field)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureGuides.self]
        let reader = CatalogueReader(session: URLSession(configuration: config))
        let payload = try JSONDecoder().decode(Value.self, from: JSONEncoder().encode(report))
        _ = try await CropBreedingLookup.run("record_crop_field_report", ["report": payload], reader: reader,
                                             journal: journal, scope: scope)
        let saved = try await CropBreedingLookup.run("plan_crop_breeding", ["saved_report_id": .string(report.id.uuidString)],
                                                     reader: reader, journal: journal, scope: scope)
        let input = try JSONDecoder().decode(Value.self, from: JSONEncoder().encode(field))
        let direct = try await CropBreedingLookup.run("plan_crop_breeding", ["crop": .string("Sunbean"), "field": input],
                                                      reader: reader, journal: journal, scope: scope)
        for answer in [saved, direct] {
            XCTAssertTrue(answer.contains("Check the capture time"), answer)
            XCTAssertTrue(answer.contains(stamp), answer)
            XCTAssertFalse(answer.contains("Move the whole"), answer)
        }
        let current = try await journal.read(scope)
        XCTAssertEqual(current.cropFields, [report])
        let ready = try field.plan(crop: "Sunbean", at: later.addingTimeInterval(1))
        XCTAssertEqual(ready.replanting?.moves.first?.fromTile, .init(row: 5, column: 5))
        XCTAssertEqual(ready.seedBudget, 1)
    }

    func testNativeCrownBedKeepsThePlacementConditionalUntilSeedsAreReported() async throws {
        typealias Tile = CropFieldReport.Tile
        let destination = CropFieldReport.Position(row: 0, column: 1)
        let standing = CropFieldReport.Position(row: 5, column: 5)
        let tiles: [Tile] = [
            .init(position: .init(row: 0, column: 0), state: .ripe, crop: "Sunbean", grade: .plump),
            .init(position: destination, state: .empty), .init(position: .init(row: 1, column: 0), state: .empty),
            .init(position: .init(row: 1, column: 1), state: .empty),
            .init(position: standing, state: .ripe, crop: "Sunbean", grade: .strange),
        ]
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureGuides.self]
        let reader = CatalogueReader(session: URLSession(configuration: config))
        let cases: [(count: Int?, cue: String)] = [(nil, "Check how many seeds"), (0, "Get more seeds"), (1, "Move the whole")]
        for (count, cue) in cases {
            let report = CropFieldReport(tiles: tiles, source: .playerReport, farmingSkill: 7, seedsOnHand: count)
            let plan = try report.plan(crop: "Sunbean")
            let move = try XCTUnwrap(plan.replanting?.moves.first)
            XCTAssertEqual(move.fromTile, standing)
            XCTAssertEqual(move.parent.tile, destination)
            XCTAssertEqual(plan.replanting?.sowAfterReplanting.count, 2)
            XCTAssertEqual(plan.seedBudget, count)

            let field = try JSONDecoder().decode(Value.self, from: JSONEncoder().encode(report))
            let answer = try await CropBreedingLookup.run(CropBreedingLookup.tool.name,
                ["crop": .string("Sunbean"), "field": field], reader: reader, journal: PlayGoalJournal(), scope: .personal)
            XCTAssertTrue(answer.contains(cue), answer)
            XCTAssertEqual(answer.split(separator: "\n").contains { $0.hasPrefix("Move the whole") }, count == 1, answer)
        }
    }

    func testSavedLayoutReopensWithItsExactEvidenceAndSurvivesNativeBackup() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("play-goals.json")
        let scope = PlayGoalScope(journalID: UUID(), role: .init(uid: "11", server: "fixture"))
        let role = try XCTUnwrap(scope.role)
        let other = PlayGoalScope(journalID: UUID(), role: .init(uid: "12", server: "fixture"))
        let report = CropFieldReport.Saved(name: "South path", crop: "Sunbean", target: .dreamcrown,
            field: .init(tiles: [.init(position: .init(row: 0, column: -1), state: .empty),
                                 .init(position: .init(row: 0, column: 0), state: .unknown)],
                         source: .screenshot, observedAt: "2026-03-08T06:00:05.123456789-04:00", seedsOnHand: 0,
                         wateredThisStage: false, dugUpPlants: .init(plump: 1), harvestedProduce: .init(strange: 4)))
        let writer = PlayGoalJournal(file: file)
        try await writer.saveCropField(report, in: scope)
        try await writer.saveCropField(report, in: scope)
        let reopened = PlayGoalJournal(file: file)
        let plan = try await reopened.read(scope)
        XCTAssertEqual(plan.cropFields, [report])
        let wrongPlanet = try await reopened.read(other)
        XCTAssertTrue(wrongPlanet.cropFields.isEmpty)
        let backup = try await reopened.exportPlan(in: scope)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: backup) as? [String: Any])
        XCTAssertEqual(object["format"] as? String, "petit-play-plan-v7")
        let received = PlayGoalJournal()
        let destination = PlayGoalScope(journalID: UUID(), role: role)
        let preview = try await received.previewPlan(backup, in: destination)
        let restored = try await received.restore(preview)
        XCTAssertEqual(restored.cropFields, [report])
        do {
            _ = try await received.previewPlan(backup, in: other)
            XCTFail("A different planet must keep its own beds.")
        } catch PlayPlanFileError.wrongPlan {}
        object["format"] = "petit-play-plan-v6"
        do {
            _ = try await received.previewPlan(JSONSerialization.data(withJSONObject: object), in: destination)
            XCTFail("Older backups cannot declare saved crop fields.")
        } catch PlayPlanFileError.unreadable {}

        let correction = CropFieldReport.Saved(id: report.id, name: "Lower path", crop: report.crop,
                                               target: report.target, field: report.field)
        try await received.saveCropField(correction, replacing: report, in: destination)
        do {
            _ = try await received.forgetCropField(report, in: destination)
            XCTFail("An older reading cannot remove a corrected field.")
        } catch CropFieldReport.InvalidReport.changed {}
        let forgotten = try await received.forgetCropField(correction, in: destination)
        XCTAssertTrue(forgotten)
    }

    func testPlannerUsesTheSavedCropAndUnknownTilesWithoutChangingItsReport() async throws {
        let journalID = UUID()
        let scope = PlayGoalScope(journalID: journalID, role: .init(uid: "11", server: "fixture"))
        let journal = PlayGoalJournal()
        let report = CropFieldReport.Saved(name: "Orchard", crop: "Sunbean", target: .dreamcrown,
            field: .init(tiles: [
                .init(position: .init(row: 1, column: 1), state: .ripe, crop: "Sunbean", grade: .plump),
                .init(position: .init(row: 1, column: 2), state: .ripe, crop: "Sunbean", grade: .strange),
                .init(position: .init(row: 2, column: 1), state: .empty),
                .init(position: .init(row: 2, column: 2), state: .unknown),
            ], source: .playerReport))
        let args: [String: Value] = ["saved_report_id": .string(report.id.uuidString)]
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureGuides.self]
        let reader = CatalogueReader(session: URLSession(configuration: config))
        let payload = try JSONDecoder().decode(Value.self, from: JSONEncoder().encode(report))
        _ = try await CropBreedingLookup.run("record_crop_field_report", ["report": payload], reader: reader,
                                             journal: journal, scope: scope)
        let snapshot = try await CropBreedingLookup.run("list_crop_field_reports", ["report_id": .string(report.id.uuidString)],
                                                       reader: reader, journal: journal, scope: scope)
        XCTAssertEqual(try JSONDecoder().decode(CropFieldReport.Saved.self, from: Data(snapshot.utf8)), report)
        let result = try await CropBreedingLookup.run(CropBreedingLookup.tool.name, args, reader: reader,
                                                      journal: journal, scope: scope)
        XCTAssertTrue(result.contains("Saved bed · Orchard"))
        XCTAssertTrue(result.contains("observation time unknown"))
        XCTAssertTrue(result.contains("row 2, column 2"))
        XCTAssertFalse(result.contains("Sow if you have seeds"))
        let unchanged = try await journal.read(scope)
        XCTAssertEqual(unchanged.cropFields, [report])
        do {
            _ = try await CropBreedingLookup.run(CropBreedingLookup.tool.name, args, reader: reader,
                                                  journal: journal, scope: .personal)
            XCTFail("A saved field needs its selected planet.")
        } catch MCPError.invalidParams {}
        let other = PlayGoalScope(journalID: journalID, role: .init(uid: "12", server: "fixture"))
        do {
            _ = try await CropBreedingLookup.run(CropBreedingLookup.tool.name, args, reader: reader,
                                                  journal: journal, scope: other)
            XCTFail("Another planet cannot reuse this bed by ID.")
        } catch MCPError.invalidParams {}
    }
}
