import Foundation
@testable import PlanetCore
import PlanetTools
import XCTest

final class ModelTurnTests: XCTestCase {
    private func body(_ turn: ModelTurn) async throws -> [String: Any] {
        let data = try await turn.request()
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testBothProvidersKeepPriceChecksLocalAndSendOnlyAnswerText() async throws {
        let deadline = Date(timeIntervalSince1970: Date.now.timeIntervalSince1970.rounded() + 3600)
        let shop = HomeShopReading(observedAt: .now, endsAt: deadline,
                                   bids: [.init(itemID: "41", name: "Wheat", unitPrice: 17)], board: nil)
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), homeShop: shop)
        let catalogue = try await session.catalogue()
        let providers: [(ModelTurn.Provider, String)] = [
            (.responses, #"{"type":"response.completed","response":{"status":"completed","output":[{"type":"function_call","call_id":"c","name":"get_home_crop_bids","arguments":"{\"crop_units\":8}"}]}}"#),
            (.claude(maxTokens: 1024), #"{"type":"message","role":"assistant","stop_reason":"tool_use","content":[{"type":"tool_use","id":"c","name":"get_home_crop_bids","input":{"crop_units":8}}]}"#)
        ]
        for (provider, response) in providers {
            let turn = ModelTurn(provider: provider, model: "fixture", prompt: "Price eight crops.", catalogue: catalogue)
            try await turn.receive(Data(response.utf8))
            let receipts = await turn.receipts
            let result = try XCTUnwrap(receipts.first)
            XCTAssertEqual(result.nextPriceChange, deadline)
            let updated = try await catalogue.recheck(XCTUnwrap(result.priceCheck))
            XCTAssertEqual(updated, result)
            XCTAssertTrue(updated.text.contains("136"), updated.text)
            let request = try await body(turn)
            switch provider {
            case .responses, .chatGPTPlan:
                XCTAssertTrue(try XCTUnwrap(request["instructions"] as? String).hasPrefix(SproutVoice.conversation))
                XCTAssertTrue(try XCTUnwrap(request["instructions"] as? String).contains("plan_before_reset"))
                let input = try XCTUnwrap(request["input"] as? [[String: Any]])
                let output = try XCTUnwrap(input.last)
                XCTAssertEqual(Set(output.keys), ["type", "call_id", "output"])
                XCTAssertEqual(output["output"] as? String, result.text)
            case .claude:
                XCTAssertTrue(try XCTUnwrap(request["system"] as? String).hasPrefix(SproutVoice.conversation))
                XCTAssertTrue(try XCTUnwrap(request["system"] as? String).contains("plan_before_reset"))
                let messages = try XCTUnwrap(request["messages"] as? [[String: Any]])
                let content = try XCTUnwrap(messages.last?["content"] as? [[String: Any]])
                let output = try XCTUnwrap(content.last)
                XCTAssertEqual(Set(output.keys), ["type", "tool_use_id", "content"])
                XCTAssertEqual(output["content"] as? String, result.text)
            }
        }
        await session.close()
    }

    func testBothProvidersCanSaveAPageWithoutReadingTheBookOrSendingPictures() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let book = MemoryBook(directory: directory)
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal(), pageWriter: book)
        let catalogue = try await session.catalogue()
        XCTAssertTrue(catalogue.contains("remember_journal_page"))
        for name in ["search_journal_pages", "open_journal_picture", "forget_journal_page", "correct_journal_page", "undo_journal_save"] {
            XCTAssertFalse(catalogue.contains(name))
        }
        let png = try XCTUnwrap(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let providers: [(ModelTurn.Provider, String)] = [
            (.responses, #"{"type":"response.completed","response":{"status":"completed","output":[{"type":"function_call","call_id":"c","name":"remember_journal_page","arguments":"{\"entry_id\":\"\#(UUID())\",\"agent_note\":\"A picnic\"}"}]}}"#),
            (.claude(maxTokens: 1024), #"{"type":"message","role":"assistant","stop_reason":"tool_use","content":[{"type":"tool_use","id":"c","name":"remember_journal_page","input":{"entry_id":"\#(UUID())","agent_note":"A picnic"}}]}"#)
        ]
        for (provider, response) in providers {
            let turn = ModelTurn(provider: provider, model: "fixture", prompt: "Save our picnic.", catalogue: catalogue)
            try await turn.receive(Data(response.utf8))
            let receipts = await turn.receipts
            let receipt = try XCTUnwrap(receipts.first)
            let pages = try await book.pages(in: .personal)
            let page = try XCTUnwrap(pages.first { $0.id == receipt.pageIDs.first })
            XCTAssertEqual(receipt.pageSavedAt, page.recordedAt)
            let updated = try await book.addPictures([png], to: page, in: .personal)
            let request = String(decoding: try await turn.request(), as: UTF8.self)
            XCTAssertFalse(request.contains("planet-journal/saved-at"))
            XCTAssertFalse(request.contains(png.base64EncodedString()))
            XCTAssertFalse(request.contains(try XCTUnwrap(updated.pictures.first)))
        }
        await session.close()
    }

    func testNewGuideOnlyConversationCannotCallAPlanOperation() async throws {
        let session = try await LocalPlanetSession.openGuides()
        let turn = ModelTurn(provider: .responses, model: "fixture", prompt: "What do I plant?",
                             catalogue: try await session.catalogue())
        let request = try await body(turn)
        XCTAssertTrue((request["instructions"] as? String)?.contains("Public guides only") == true)
        XCTAssertFalse((request["instructions"] as? String)?.contains("record_cooking_report") == true)
        let tools = try XCTUnwrap(request["tools"] as? [[String: Any]])
        XCTAssertFalse(tools.contains { $0["name"] as? String == "list_play_goals" })
        let reply = #"{"type":"response.completed","response":{"status":"completed","output":[{"type":"function_call","call_id":"c","name":"list_play_goals","arguments":"{}"}]}}"#
        do {
            try await turn.receive(Data(reply.utf8))
            XCTFail("No access to a private play plan")
        } catch ModelTurn.Failure.invalidCall { }
        let receipts = await turn.receipts
        XCTAssertTrue(receipts.isEmpty)
        await session.close()
    }

    func testResponsesStreamStopsBeforeAnUnfinishedWriteAndResumesAfterALostFollowUp() async throws {
        let journal = PlayGoalJournal()
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal)
        let turn = ModelTurn(provider: .responses, model: "fixture", prompt: "Save a pear harvest.",
                             catalogue: try await session.catalogue())
        let starting = try await body(turn)
        XCTAssertEqual(starting["include"] as? [String], ["reasoning.encrypted_content"])
        let item = #"{"type":"function_call","call_id":"c1","name":"change_play_goal","arguments":"{\"action\":\"save\",\"title\":\"Harvest pears\"}"}"#
        let early = "data: {\"type\":\"response.output_item.done\",\"item\":\(item)}\r\n\r\n"
        let complete = "event: response.completed\r\ndata: {\"type\":\"response.completed\",\r\ndata: \"response\":{\"status\":\"completed\",\"output\":[\(item)]}}\r\n\r\n"
        for partial in [early, early + String(complete.dropLast())] {
            do {
                _ = try await turn.run { _ in Data(partial.utf8) }
                XCTFail("Ran a tool before the response completed")
            } catch let reason as ModelTurn.Interruption {
                XCTAssertEqual(reason.requestTitle, "Retry request")
            }
        }
        let untouched = try await journal.read(.personal)
        XCTAssertTrue(untouched.goals.isEmpty)

        do {
            _ = try await turn.run { data in
                if String(decoding: data, as: UTF8.self).contains("function_call_output") {
                    throw URLError(.networkConnectionLost)
                }
                return Data((early + complete).utf8)
            }
            XCTFail("Expected a lost reply")
        } catch let error as URLError { XCTAssertEqual(error.code, .networkConnectionLost) }
        let resumable = await turn.canResume
        XCTAssertTrue(resumable)
        let saved = try await journal.read(.personal)
        XCTAssertEqual(saved.goals.map(\.title), ["Harvest pears"])
        let answer = try await turn.run { data in
            XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("function_call_output"))
            let event = #"{"type":"response.completed","response":{"status":"completed","output":[{"type":"message","content":[{"type":"output_text","text":"Added pears."}]}]}}"#
            return Data("data: \(event)\n\n".utf8)
        }
        XCTAssertEqual(answer, "Added pears.")
        let receipts = await turn.receipts
        XCTAssertEqual(receipts.map(\.operation), ["change_play_goal"])
        await session.close()
    }

    func testRefusalsEndTheTurnWithoutExecutingSiblingCalls() async throws {
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal())
        let catalogue = try await session.catalogue()
        let event = #"{"type":"response.completed","response":{"status":"completed","output":[{"type":"function_call","call_id":"c","name":"list_play_goals","arguments":"{}"},{"type":"message","content":[{"type":"refusal","refusal":"No thanks."}]}]}}"#
        let cases: [(ModelTurn.Provider, String, String)] = [
            (.responses, "data: \(event)\n\n", "No thanks."),
            (.claude(maxTokens: 512), #"{"type":"message","role":"assistant","stop_reason":"refusal","content":[{"type":"text","text":"I decline."}]}"#, "I decline."),
            (.claude(maxTokens: 512), #"{"type":"message","role":"assistant","stop_reason":"refusal","content":[]}"#, "The provider declined this question.")
        ]
        for (provider, response, expected) in cases {
            let turn = ModelTurn(provider: provider, model: "fixture", prompt: "My plan?", catalogue: catalogue)
            let answer = try await turn.run { _ in Data(response.utf8) }
            XCTAssertEqual(answer, expected)
            let stop = await turn.interruption
            let receipts = await turn.receipts
            XCTAssertNil(stop)
            XCTAssertTrue(receipts.isEmpty)
            do { _ = try await turn.request(); XCTFail("Replayed a refusal") }
            catch ModelTurn.Failure.turnClosed {}
        }
        await session.close()
    }

    func testContinueAnswerSendsPartialTextAndNoUnfinishedCalls() async throws {
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal())
        let catalogue = try await session.catalogue()
        let incomplete = #"{"type":"response.incomplete","response":{"status":"incomplete","incomplete_details":{"reason":"max_output_tokens"},"output":[{"type":"message","content":[{"type":"output_text","text":"Pick pears."}]},{"type":"function_call","name":"list_play_goals","call_id":"unfinished","arguments":"{}"}]}}"#
        let end = #"{"type":"response.completed","response":{"status":"completed","output":[{"type":"message","content":[{"type":"output_text","text":"Then plant."}]}]}}"#
        let cases: [(ModelTurn.Provider, String, String, String)] = [
            (.responses, "input", "data: \(incomplete)\n\n", "data: \(end)\n\n"),
            (.claude(maxTokens: 512), "messages",
             #"{"type":"message","role":"assistant","stop_reason":"max_tokens","content":[{"type":"text","text":"Pick pears."},{"type":"tool_use","id":"unfinished","name":"list_play_goals","input":{}}]}"#,
             #"{"type":"message","role":"assistant","stop_reason":"end_turn","content":[{"type":"text","text":"Then plant."}]}"#)
        ]
        for (provider, field, response, final) in cases {
            let turn = ModelTurn(provider: provider, model: "fixture", prompt: "My plan?", catalogue: catalogue)
            do {
                _ = try await turn.run { _ in Data(response.utf8) }
                XCTFail("Expected explicit continuation")
            } catch let reason as ModelTurn.Interruption {
                XCTAssertEqual(reason.partialText, "Pick pears.")
                XCTAssertEqual(reason.requestTitle, "Continue answer")
            }
            let receipts = await turn.receipts
            XCTAssertTrue(receipts.isEmpty)
            let answer = try await turn.run { data in
                let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                let history = try XCTUnwrap(object[field] as? [[String: String]])
                XCTAssertEqual(history.compactMap { $0["role"] }, ["user", "assistant", "user"])
                XCTAssertEqual(history.dropFirst().first?["content"], "Pick pears.")
                XCTAssertTrue(history.last?["content"]?.hasPrefix("Continue") == true)
                XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(#""id":"unfinished""#))
                return Data(final.utf8)
            }
            XCTAssertEqual(answer, "Then plant.")
            let cleared = await turn.interruption
            XCTAssertNil(cleared)
        }
        await session.close()
    }

    func testFullClaudeContextKeepsTextAndRequiresANewQuestion() async throws {
        let session = try await LocalPlanetSession.openGuides()
        let turn = ModelTurn(provider: .claude(maxTokens: 512), model: "fixture", prompt: "Pears?",
                             catalogue: try await session.catalogue())
        let full = #"{"type":"message","role":"assistant","stop_reason":"model_context_window_exceeded","content":[{"type":"text","text":"Pick pears."}]}"#
        do {
            _ = try await turn.run { _ in Data(full.utf8) }
            XCTFail("Expected a full conversation")
        } catch let reason as ModelTurn.Interruption {
            XCTAssertEqual(reason.action, .newQuestion)
            XCTAssertNil(reason.requestTitle)
            XCTAssertEqual(reason.partialText, "Pick pears.")
        }
        await session.close()
    }

    func testClaudePauseCarriesAllServerBlocksWithoutAnotherUserPrompt() async throws {
        let session = try await LocalPlanetSession.openGuides()
        let turn = ModelTurn(provider: .claude(maxTokens: 512), model: "fixture", prompt: "Pears?",
                             catalogue: try await session.catalogue())
        let blocks = #"[{"type":"text","text":"Checking."},{"type":"server_tool_use","id":"s","name":"web_search","input":{"query":"pears"}}]"#
        let pause = #"{"type":"message","role":"assistant","stop_reason":"pause_turn","content":\#(blocks)}"#
        do {
            _ = try await turn.run { _ in Data(pause.utf8) }
            XCTFail("Expected a pause")
        } catch let reason as ModelTurn.Interruption {
            XCTAssertEqual(reason.requestTitle, "Continue answer")
            XCTAssertEqual(reason.partialText, "Checking.")
        }
        let request = try await body(turn)
        let history = try XCTUnwrap(request["messages"] as? [[String: Any]])
        XCTAssertEqual(history.compactMap { $0["role"] as? String }, ["user", "assistant"])
        let expected = try JSONSerialization.jsonObject(with: Data(blocks.utf8)) as? NSArray
        XCTAssertEqual(history.last?["content"] as? NSArray, expected)
        await session.close()
    }

    func testOnlyTransientStreamErrorsOfferRetry() async throws {
        let session = try await LocalPlanetSession.openGuides()
        let catalogue = try await session.catalogue()
        let cases: [(String, ModelTurn.Interruption.Action)] = [
            (#"{"type":"response.failed","response":{"error":{"code":"server_error"}}}"#, .retry),
            (#"{"type":"error","code":"invalid_api_key","message":"private diagnostics"}"#, .settings),
            (#"{"type":"response.failed","response":{"error":{"code":"context_length_exceeded"}}}"#, .newQuestion),
            (#"{"type":"response.failed"}"#, .newQuestion),
            (#"{"type":"response.incomplete","response":{"status":"incomplete","incomplete_details":{"reason":"content_filter"},"output":[]}}"#, .newQuestion)
        ]
        for (event, expected) in cases {
            let turn = ModelTurn(provider: .responses, model: "fixture", prompt: "Pears?", catalogue: catalogue)
            do {
                _ = try await turn.run { _ in Data("data: \(event)\n\n".utf8) }
                XCTFail("Unexpected answer")
            } catch {
                let reason = await turn.interruption
                XCTAssertEqual(reason?.action, expected)
                XCTAssertEqual(reason?.requestTitle, expected == .retry ? "Retry request" : nil)
                XCTAssertFalse(reason?.message.contains("private diagnostics") == true)
            }
        }
        await session.close()
    }

    func testClaudeContinuesWithLocalResultsUntilTheFinalMessage() async throws {
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal())
        let turn = ModelTurn(provider: .claude(maxTokens: 512), model: "fixture", prompt: "What is on my list?",
                             catalogue: try await session.catalogue())
        let answer = try await turn.run { data in
            if String(decoding: data, as: UTF8.self).contains("tool_result") {
                return Data(#"{"type":"message","role":"assistant","stop_reason":"end_turn","content":[{"type":"text","text":"No goals yet."}]}"#.utf8)
            }
            return Data(#"{"type":"message","role":"assistant","stop_reason":"tool_use","content":[{"type":"tool_use","id":"a","name":"list_play_goals","input":{}}]}"#.utf8)
        }
        XCTAssertEqual(answer, "No goals yet.")
        let receipts = await turn.receipts
        XCTAssertEqual(receipts.map(\.operation), ["list_play_goals"])
        await session.close()
    }

    func testResponsesCompletesLocallyThenContinuesWithoutReplayingTheWrite() async throws {
        let journal = PlayGoalJournal()
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal)
        let turn = ModelTurn(provider: .responses, model: "fixture", prompt: "Save Visit the orchard.",
                             catalogue: try await session.catalogue())
        let initial = try await body(turn)
        XCTAssertEqual(initial["store"] as? Bool, false)
        XCTAssertEqual(initial["stream"] as? Bool, true)
        let tools = try XCTUnwrap(initial["tools"] as? [[String: Any]])
        XCTAssertTrue(tools.contains { $0["name"] as? String == "change_play_goal" && $0["parameters"] != nil })
        XCTAssertFalse(tools.contains { $0["name"] as? String == "change_crop_bag" })

        let reply = Data(#"""
        {"type":"response.completed","response":{"status":"completed","output":[
          {"type":"reasoning","encrypted_content":"opaque","summary":[]},
          {"type":"function_call","call_id":"c1","name":"change_play_goal",
           "arguments":"{\"action\":\"save\",\"title\":\"Visit the orchard\"}"}
        ]}}
        """#.utf8)
        try await turn.receive(reply)
        let continuation = try await body(turn)
        let input = try XCTUnwrap(continuation["input"] as? [[String: Any]])
        XCTAssertEqual(input.compactMap { $0["type"] as? String }, ["reasoning", "function_call", "function_call_output"])
        XCTAssertEqual(input.last?["call_id"] as? String, "c1")
        XCTAssertTrue((input.last?["output"] as? String)?.contains("Visit the orchard") == true)
        do {
            _ = try await turn.followUp("What if I only have five minutes?")
            XCTFail("Continue the outstanding tool results before accepting a new question")
        } catch ModelTurn.Failure.unfinishedTurn { }
        do {
            try await turn.receive(reply)
            XCTFail("Replayed a completed call")
        } catch ModelTurn.Failure.repeatedCall { }
        let receipts = await turn.receipts
        XCTAssertEqual(receipts.map(\.operation), ["change_play_goal"])
        let saved = try await journal.read(.personal)
        XCTAssertEqual(saved.goals.map(\.title), ["Visit the orchard"])
        try await turn.receive(Data(#"""
        {"type":"response.completed","response":{"status":"completed","output":[
          {"type":"message","role":"assistant","phase":"commentary","content":[{"type":"output_text","text":"Checking the journal."}]},
          {"type":"reasoning","encrypted_content":"opaque_final","summary":[]},
          {"type":"message","role":"assistant","phase":"final_answer","content":[{"type":"output_text","text":"Saved the orchard visit."}]}
        ]}}
        """#.utf8))
        let answer = await turn.answer
        XCTAssertEqual(answer, "Saved the orchard visit.")
        let next = try await turn.followUp("What if I only have five minutes?")
        let request = try await body(next)
        let history = try XCTUnwrap(request["input"] as? [[String: Any]])
        XCTAssertEqual(history.compactMap { $0["type"] as? String },
                       ["reasoning", "function_call", "function_call_output", "message", "reasoning", "message"])
        XCTAssertEqual(history.dropLast(3).last?["phase"] as? String, "commentary")
        XCTAssertEqual(history.dropLast().last?["phase"] as? String, "final_answer")
        XCTAssertEqual(history.dropLast(2).last?["encrypted_content"] as? String, "opaque_final")
        XCTAssertEqual(history.last?["content"] as? String, "What if I only have five minutes?")
        do {
            try await next.receive(reply)
            XCTFail("Replayed a write from the previous question")
        } catch ModelTurn.Failure.repeatedCall { }
        try await journal.save(PlayGoal(title: "Water seedlings", minutes: 4), in: .personal)
        try await next.receive(Data(#"""
        {"type":"response.completed","response":{"status":"completed","output":[
          {"type":"function_call","call_id":"c2","name":"plan_play_session","arguments":"{\"available_minutes\":5}"}
        ]}}
        """#.utf8))
        let revised = await next.receipts
        XCTAssertEqual(revised.map(\.operation), ["plan_play_session"])
        XCTAssertTrue(revised.first?.text.contains("Water seedlings") == true)
        XCTAssertTrue(revised.first?.text.contains("1 min left") == true)
        let after = try await journal.read(.personal)
        XCTAssertEqual(after.goals.count, 2)
        await session.close()
    }

    func testClaudeReturnsEachResultInOneMessageAndRejectsAnIncompleteBatch() async throws {
        let journal = PlayGoalJournal()
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal)
        let turn = ModelTurn(provider: .claude(maxTokens: 1024), model: "fixture",
                             prompt: "Save Pack gifts and list my goals.", catalogue: try await session.catalogue())
        let initial = try await body(turn)
        let tools = try XCTUnwrap(initial["tools"] as? [[String: Any]])
        XCTAssertTrue(tools.contains { $0["name"] as? String == "list_play_goals" && $0["input_schema"] != nil })
        let batch = #"""
        {"type":"message","role":"assistant","stop_reason":"tool_use","content":[
          {"type":"tool_use","id":"a","name":"change_play_goal","input":{"action":"save","title":"Pack gifts"}},
          {"type":"tool_use","id":"b","name":"list_play_goals","input":{}}
        ]}
        """#
        do {
            try await turn.receive(Data(batch.replacingOccurrences(of: "list_play_goals", with: "change_crop_bag").utf8))
            XCTFail("Executed a batch with a tool outside this session")
        } catch ModelTurn.Failure.invalidCall { }
        do {
            let capped = ModelTurn(provider: .claude(maxTokens: 512), model: "fixture", prompt: "My plan?",
                                   catalogue: try await session.catalogue())
            try await capped.receive(Data(batch.replacingOccurrences(of: #""stop_reason":"tool_use""#,
                                                                  with: #""stop_reason":"max_tokens""#).utf8))
            XCTFail("Executed an incomplete batch")
        } catch let reason as ModelTurn.Interruption {
            XCTAssertEqual(reason.action, .newQuestion)
            XCTAssertNil(reason.requestTitle)
        }
        let before = try await journal.read(.personal)
        XCTAssertTrue(before.goals.isEmpty)
        try await turn.receive(Data(batch.utf8))
        let continuation = try await body(turn)
        let messages = try XCTUnwrap(continuation["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.compactMap { $0["role"] as? String }, ["user", "assistant", "user"])
        let results = try XCTUnwrap(messages.last?["content"] as? [[String: Any]])
        XCTAssertEqual(results.compactMap { $0["tool_use_id"] as? String }, ["a", "b"])
        XCTAssertTrue((results.last?["content"] as? String)?.contains("Pack gifts") == true)
        try await turn.receive(Data(#"""
        {"type":"message","role":"assistant","stop_reason":"end_turn","content":[{"type":"text","text":"Pack gifts"}]}
        """#.utf8))
        let answer = await turn.answer
        XCTAssertEqual(answer, "Pack gifts")
        let next = try await turn.followUp("What did I ask you to pack?")
        let followUp = try await body(next)
        let history = try XCTUnwrap(followUp["messages"] as? [[String: Any]])
        XCTAssertEqual(history.compactMap { $0["role"] as? String }, ["user", "assistant", "user", "assistant", "user"])
        let assistant = try XCTUnwrap(history.dropLast().last?["content"] as? [[String: String]])
        XCTAssertEqual(assistant, [["type": "text", "text": "Pack gifts"]])
        XCTAssertEqual(history.last?["content"] as? String, "What did I ask you to pack?")
        let followUpAnswer = try await next.run { _ in
            Data(#"{"type":"message","role":"assistant","stop_reason":"end_turn","content":[{"type":"text","text":"Gifts."}]}"#.utf8)
        }
        XCTAssertEqual(followUpAnswer, "Gifts.")
        let nextReceipts = await next.receipts
        XCTAssertTrue(nextReceipts.isEmpty)
        await session.close()
    }

    func testFailedSecondOperationKeepsFirstReceiptAndStopsReplay() async throws {
        let journal = PlayGoalJournal()
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: journal)
        let turn = ModelTurn(provider: .claude(maxTokens: 1024), model: "fixture", prompt: "Save my plans.",
                             catalogue: try await session.catalogue())
        let batch = Data(#"""
        {"type":"message","role":"assistant","stop_reason":"tool_use","content":[
          {"type":"tool_use","id":"a","name":"change_play_goal","input":{"action":"save","title":"Go fishing"}},
          {"type":"tool_use","id":"b","name":"change_play_goal","input":{"action":"invalid"}}
        ]}
        """#.utf8)
        do {
            try await turn.receive(batch)
            XCTFail("The invalid change should fail")
        } catch { }
        let receipts = await turn.receipts
        XCTAssertEqual(receipts.map(\.operation), ["change_play_goal"])
        XCTAssertTrue(receipts.first?.text.contains("Go fishing") == true)
        let resumable = await turn.canResume
        XCTAssertFalse(resumable)
        do {
            try await turn.receive(batch)
            XCTFail("An interrupted batch must not start over")
        } catch ModelTurn.Failure.turnClosed { }
        await session.close()
    }
}
