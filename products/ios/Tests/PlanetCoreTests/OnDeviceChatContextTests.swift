import Foundation
import MCP
@testable import PlanetCore
@testable import PlanetTools
import XCTest

final class OnDeviceChatContextTests: XCTestCase {
    func testTwoQuestionsOnAFullSyntheticPlanetFitEstimatedContext() async throws {
        try await checkTwoQuestions(language: "en", requests: [
            "Selected planet\nPlayer request: What should I do next? I have 25 minutes.",
            "Selected planet\nYou: What should I do next? I have 25 minutes.\nSprout: Start with the lantern path.\nPlayer request: What level was my planet on the last Card?",
        ])
    }

    func testGermanQuestionsAndReplyInstructionFitEstimatedContext() async throws {
        let guidance = SproutVoice.replyLanguageInstruction("de")
        XCTAssertTrue(guidance.contains("German"))
        XCTAssertTrue(guidance.contains("du"))
        XCTAssertTrue(SproutVoice.replyLanguageInstruction("en").isEmpty)
        try await checkTwoQuestions(language: "de", requests: [
            "Selected planet\nPlayer request: Womit soll ich anfangen? Ich habe 25 Minuten.",
            "Selected planet\nYou: Womit soll ich anfangen? Ich habe 25 Minuten.\nSprout: Fang am Laternenpfad an.\nPlayer request: Welches Level hatte mein Planet auf der letzten Planet Card?",
        ])
    }

    private func checkTwoQuestions(language: String, requests: [String]) async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let role = PlanetReading.Role(uid: "fixture-planet", server: "fixture")
        let scope = PlayGoalScope(journalID: UUID(), role: role)
        let goals = PlayGoalJournal()
        for index in 1...12 {
            _ = try await goals.change(.save, title: "Check lantern path \(index)", priority: 3,
                                       minutes: 10, in: scope)
        }
        _ = try await goals.recordCrops((1...12).map { ("\($0 + 100)", "Fixture Pear \($0)", 4) }, in: scope)
        let reading = PlanetReading(role: role, source: "Fixture Planet Card",
                                    observedAt: Date(timeIntervalSince1970: 1_767_268_800),
                                    counters: ["profile.level": 3])
        let session = try await LocalPlanetSession.open(
            in: scope, readings: [reading], goals: goals, memories: MemoryBook(directory: directory),
            shopJournal: HomeShopJournal(file: directory.appendingPathComponent("shop.json")),
            marketRefresh: { "Fixture market only" }, cardRefresh: { .init(receipt: "Fixture Card", readings: [reading]) })
        defer { Task { await session.close() } }
        let catalogue = try await session.catalogue()
        let entries = catalogue.selectionIndex.split(separator: "\n")
        XCTAssertGreaterThan(entries.count, 100)

        let count: @Sendable (String) -> Int = OnDeviceChatContext.estimatedTokens
        let window = OnDeviceChatContext.legacyWindow

        // A question can only use an operation whose schema fits beside the instructions.
        let base = OnDeviceChatContext.answerInstructions(guidesOnly: false, replyLanguage: language)
        let schemaRoom = window - count(base) - 320 - 200
            - OnDeviceChatContext.answerReply - OnDeviceChatContext.framing - OnDeviceChatContext.toolRoom
        let schemas: [(name: String, whole: Int, brief: Int)] = try entries.compactMap { $0.split(separator: " ").first.map(String.init) }.filter(catalogue.contains).map {
            ($0, count(try catalogue.schemas(for: [$0])), count(try catalogue.schemas(for: [$0], brief: true)))
        }
        XCTAssertGreaterThan(schemas.count, 100)
        print("Longest schemas, whole/brief: " + schemas.sorted { $0.whole > $1.whole }.prefix(12).map { "\($0.name) \($0.whole)/\($0.brief)" }.joined(separator: ", "))
        let tooLong = schemas.filter { $0.brief > schemaRoom }.map { $0.name }
        XCTAssertTrue(tooLong.isEmpty, "\(tooLong). Room for a schema: \(schemaRoom)")
        let plan = "plan_play_session"
        let counter = "latest_planet_reading"
        let first = try await catalogue.reply(plan, argumentsJSON: #"{"available_minutes":25}"#)
        let second = try await catalogue.reply(counter, argumentsJSON: "{}")
        XCTAssertTrue(first.text.contains("10 min"))
        XCTAssertTrue(second.text.contains("Fixture Planet Card"))

        let (firstRequest, secondRequest) = (requests[0], requests[1])
        let selectionReserve = OnDeviceChatContext.selectorReply + OnDeviceChatContext.framing + 96
        let answerReserve = OnDeviceChatContext.answerReply + OnDeviceChatContext.framing + 320
        var priorTurn = 0
        for (request, ids, replies) in [(firstRequest, [plan], [first]), (secondRequest, [counter], [second])] {
            let pages = await OnDeviceChatContext.selectorPages(entries[...],
                allowance: window - count(request) - selectionReserve, count: count)
            let recovered = pages.flatMap {
                $0.dropFirst(OnDeviceChatContext.selectorInstructions.count + 1).split(separator: "\n")
            }
            XCTAssertEqual(recovered, entries, "Every operation must have its original cue on a selector page.")
            let peakSelector = pages.map(count).max() ?? window
            XCTAssertLessThanOrEqual(peakSelector + count(request) + selectionReserve, window)

            let instructions = try await OnDeviceChatContext.answerInstructions(base: base, catalogue: catalogue,
                ids: ids, allowance: window - count(request) - answerReserve - OnDeviceChatContext.toolRoom, count: count)
            let whole = try catalogue.schemas(for: ids)
            XCTAssertTrue(instructions.contains(whole), "The selected operations need their complete schemas.")
            let replyCost = replies.map { count($0.text) }.reduce(0, +)
            // Counted text sections before/after, with the old turn's text charged again on the follow-up.
            let olderAnswer = count(SproutVoice.conversation) + count(SproutVoice.gameplayInstructions(in: catalogue, selected: Set(ids)))
                + count(whole) + count(request) + replyCost + priorTurn
            let answerCost = count(instructions) + count(request) + replyCost
            print("Estimated tokens (not Apple tokenizer): \(entries.count) tools, unpaged index \(count(catalogue.selectionIndex)), selector peak instructions \(peakSelector), prior/new answer text \(olderAnswer)/\(answerCost), replies \(replyCost)")
            XCTAssertLessThanOrEqual(answerCost + answerReserve + 128, window,
                                     "Leave room for the tool call and answer as well as the entire observed reply.")
            priorTurn = olderAnswer + OnDeviceChatContext.answerReply
        }
    }

    func testShortFormKeepsEveryArgumentAndChoice() {
        let reading: Value = ["type": "object", "required": ["name"], "properties": [
            "name": ["type": "string", "description": "As shown in game."], "source": ["enum": ["player_report", "screenshot"]],
            "observed_at": ["type": "string", "format": "date-time"], "level": ["type": "integer", "minimum": 1, "maximum": 10],
        ]]
        let schema: Value = ["type": "object", "required": ["report"], "properties": [
            "report": reading, "earlier": reading, "keep": ["type": "object", "additionalProperties": ["type": "integer", "minimum": 0]],
            "clue": ["oneOf": [["type": "string"], ["type": "array", "items": ["type": "string"]]]],
        ]]
        XCTAssertEqual(ArgumentOutline.text(schema),
            "{report*: {name*: string, level: integer 1 to 10, observed_at: date-time, source: player_report|screenshot}, "
            + "clue: string or [string], earlier: same as report, keep: {name: integer}}")
    }

    func testOversizedEvidenceRemainsWholeAndAffordableEvidenceStillFits() async {
        let budget = OnDeviceChatContext.ToolBudget(160)
        let first = "Fixture Planet Card, 2026-01-01. 12 of 20 fish. The missing species are unknown."
        let large = String(repeating: first + "\n", count: 40) + "Check the actual count before selling. Full source: Fixture Planet Card."
        let firstAdmitted = await budget.admit(OnDeviceChatContext.estimatedTokens(first))
        let largeAdmitted = await budget.admit(OnDeviceChatContext.estimatedTokens(large))
        let notice = OnDeviceChatContext.evidenceNotice(for: "get_progress_timeline")
        let noticeAdmitted = await budget.admit(OnDeviceChatContext.estimatedTokens(notice))
        XCTAssertTrue(firstAdmitted)
        XCTAssertFalse(largeAdmitted)
        XCTAssertTrue(noticeAdmitted)
        XCTAssertTrue(notice.contains("Journal evidence"))
        XCTAssertTrue(large.hasSuffix("Full source: Fixture Planet Card."))
    }

    func testLongReadingKeepsItsLeadingLinesAndSaysWhatIsLeftOut() throws {
        let lines = ["Cook Oats Soup · you have everything", "Sells for 40 Dough"] + (1...30).map { "Other dish \($0) · 1 ingredient missing" }
            + ["Counted 2026-01-01. Prices can change."]
        let text = lines.joined(separator: "\n")
        let excerpt = try XCTUnwrap(OnDeviceChatContext.excerpt(of: text, operation: "find_dishes_from_my_bag", allowance: 120))
        XCTAssertLessThanOrEqual(OnDeviceChatContext.estimatedTokens(excerpt), 120)
        XCTAssertTrue(excerpt.hasPrefix(lines[0] + "\n" + lines[1] + "\n"), excerpt)
        let kept = excerpt.split(separator: "\n").count - 1
        XCTAssertTrue(excerpt.contains("Excerpt · \(lines.count - kept) more lines are in Journal evidence."), excerpt)
        XCTAssertNil(OnDeviceChatContext.excerpt(of: text, operation: "find_dishes_from_my_bag", allowance: 30))
    }
}
