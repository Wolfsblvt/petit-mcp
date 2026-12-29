import Foundation
@testable import PlanetTools
import PlanetCore
import XCTest

/// Intercept both provider requests before network access. No shared fixture state between tests.
private final class ModelEndpoint: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    private func body() -> Data? {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var result = Data()
        var bytes = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = stream.read(&bytes, maxLength: 4096)
            if count == 0 { return result }
            if count < 0 { return nil }
            result.append(contentsOf: bytes.prefix(count))
        }
    }

    override func startLoading() {
        let auth = request.value(forHTTPHeaderField: "Authorization")
        let usesPlan = auth == "Bearer plan-only-fixture" || auth == "Bearer plan-scope-fixture" ||
            auth == "Bearer plan-outage-fixture"
        guard let url = request.url, request.value(forHTTPHeaderField: "Cookie") == nil,
              auth == "Bearer fixture-only" || usesPlan else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        if request.httpMethod == "GET" {
            XCTAssertNil(request.httpBody)
            XCTAssertNil(request.httpBodyStream)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
            switch url.absoluteString {
            case "https://api.openai.com/v1/models" where auth == "Bearer plan-scope-fixture":
                respond(url, 403, #"{"error":{"code":"chatpass_v2_scope_not_authorized"}}"#)
            case "https://api.openai.com/v1/models" where auth == "Bearer plan-outage-fixture":
                respond(url, 503, #"{"error":{"code":"subscription_sharing_user_unavailable"}}"#)
            case "https://api.openai.com/v1/models" where usesPlan:
                respond(url, 200, #"{"models":[{"slug":"fixture-sol","display_name":"Fixture Sol","visibility":"list"},{"slug":"internal","display_name":"Internal","visibility":"hide"}]}"#)
            case "https://api.openai.com/v1/models":
                respond(url, 200, #"{"object":"list","data":[{"id":"one","object":"model"}]}"#)
            case "https://api.anthropic.com/v1/models":
                XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), "2026-10-21")
                respond(url, 200, #"{"data":[{"id":"a","display_name":"First","max_tokens":4096}],"has_more":true,"last_id":"a"}"#)
            case "https://api.anthropic.com/v1/models?after_id=a":
                respond(url, 200, #"{"data":[{"id":"b","display_name":"Second"}],"has_more":false}"#)
            default:
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            }
            return
        }
        guard request.httpMethod == "POST", request.value(forHTTPHeaderField: "Content-Type") == "application/json",
              let data = body(), !String(decoding: data, as: UTF8.self).contains("fixture-only"),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let model = object["model"] as? String else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        if let status = Int(model) {
            respond(url, status, "Provider details stay out of chat")
            return
        }
        let text: String
        var status = 200
        switch url.absoluteString {
        case "https://api.openai.com/v1/responses":
            XCTAssertNil(request.value(forHTTPHeaderField: "anthropic-version"))
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "text/event-stream")
            let input = object["input"] as? [[String: Any]]
            if usesPlan {
                XCTAssertEqual(object["stream"] as? Bool, true)
                XCTAssertEqual(object["store"] as? Bool, false)
                XCTAssertNil(object["previous_response_id"])
                XCTAssertNil(object["max_output_tokens"])
                XCTAssertEqual(object["parallel_tool_calls"] as? Bool, false)
                let tools = object["tools"] as? [[String: Any]]
                XCTAssertEqual(tools?.first?["type"] as? String, "namespace")
                XCTAssertEqual(tools?.first?["name"] as? String, "planet_journal")
                if model == "fixture-plan-limit" {
                    respond(url, 200, "data: {\"type\":\"response.failed\",\"response\":{\"error\":{\"code\":\"subscription_sharing_usage_limit_exceeded\"}}}\n\n")
                    return
                }
                if model == "fixture-admission-limit" {
                    respond(url, 429, #"{"error":{"code":"subscription_sharing_usage_limit_exceeded"}}"#)
                    return
                }
                if model == "fixture-denied-permission" {
                    respond(url, 200, "data: {\"type\":\"response.failed\",\"response\":{\"error\":{\"code\":\"chatpass_v2_invalid_authorization_context\"}}}\n\n")
                    return
                }
            }
            let item: String
            if input?.last?["type"] as? String == "function_call_output" {
                XCTAssertEqual(input?.last?["call_id"] as? String, "first")
                item = #"{"type":"message","content":[{"type":"output_text","text":"Local plan read."}]}"#
            } else {
                item = usesPlan
                    ? #"{"type":"function_call","namespace":"planet_journal","name":"list_play_goals","call_id":"first","arguments":"{}"}"#
                    : #"{"type":"function_call","name":"list_play_goals","call_id":"first","arguments":"{}"}"#
            }
            text = "data: {\"type\":\"response.completed\",\"response\":{\"status\":\"completed\",\"output\":[\(item)]}}\n\n"
        case "https://api.anthropic.com/v1/messages":
            XCTAssertEqual(request.value(forHTTPHeaderField: "anthropic-version"), "2026-10-21")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
            let messages = object["messages"] as? [[String: Any]]
            if let results = messages?.last?["content"] as? [[String: Any]] {
                XCTAssertEqual(results.first?["tool_use_id"] as? String, "first")
                if model == "limited" {
                    status = 429
                    text = "Provider details stay out of chat"
                } else {
                    text = #"{"type":"message","role":"assistant","stop_reason":"end_turn","content":[{"type":"text","text":"Local plan read."}]}"#
                }
            } else {
                text = #"{"type":"message","role":"assistant","stop_reason":"tool_use","content":[{"type":"tool_use","name":"list_play_goals","id":"first","input":{}}]}"#
            }
        default:
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        respond(url, status, text)
    }

    private func respond(_ url: URL, _ status: Int, _ text: String) {
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class ModelExchangeTests: XCTestCase {
    private func offline() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ModelEndpoint.self]
        return config
    }

    func testPlanUsesItsModelListAndLocalToolsAndStopsAtUsageLimit() async throws {
        let exchange = try ModelExchange(provider: .chatGPTPlan, apiKey: "plan-only-fixture", configuration: offline())
        defer { exchange.close() }
        let choices = try await exchange.models()
        XCTAssertEqual(choices.map(\.id), ["fixture-sol"])
        let local = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal())
        let catalogue = try await local.catalogue()
        defer { Task { await local.close() } }
        let turn = ModelTurn(provider: .chatGPTPlan, model: "fixture-sol", prompt: "Read my plan.", catalogue: catalogue)
        let answer = try await turn.run { try await exchange.send($0) }
        XCTAssertEqual(answer, "Local plan read.")
        let receipts = await turn.receipts
        XCTAssertEqual(receipts.count, 1)

        for model in ["fixture-plan-limit", "fixture-admission-limit"] {
            let limited = ModelTurn(provider: .chatGPTPlan, model: model, prompt: "Read my plan.", catalogue: catalogue)
            do {
                _ = try await limited.run { try await exchange.send($0) }
                XCTFail("A plan usage limit should stop the question")
            } catch ModelRequestError.planLimit { }
            let interruption = await limited.interruption
            XCTAssertTrue(interruption?.reachedChatGPTLimit == true)
            let limitedReceipts = await limited.receipts
            XCTAssertTrue(limitedReceipts.isEmpty)
        }
    }

    func testPlanListingAndStreamRefusalsChangeTheSettingsRecovery() async throws {
        let account = "oaiapp_fixture"
        func session(access: String) -> ChatGPTPlanSession {
            let tokens = ChatGPTPlanSession.Tokens(access: access, refresh: "renewable-fixture",
                                                  expires: Date().addingTimeInterval(3600),
                                                  scopes: ChatGPTPlanAuthorization.planScopes)
            let registration = ChatGPTPlanSession.Registration(id: account, subject: "synthetic-player",
                                                               email: nil, tokens: tokens)
            let store = PlanStore(.init(active: account, registrations: [registration]))
            return ChatGPTPlanSession(store: store.store, transport: { _ in throw URLError(.unsupportedURL) })
        }

        let listing = session(access: "plan-scope-fixture")
        do {
            _ = try await listing.models(account: account, configuration: offline())
            XCTFail("Model listing accepted a refused grant")
        } catch ModelRequestError.planPermissionDenied { }
        let afterListing = try await listing.settings()
        XCTAssertTrue(afterListing.active?.permissionDenied == true)
        XCTAssertTrue(afterListing.active?.signedIn == true)
        XCTAssertFalse(afterListing.active?.sharingEnabled == true)

        let outage = session(access: "plan-outage-fixture")
        do {
            _ = try await outage.models(account: account, configuration: offline())
            XCTFail("Model listing accepted a temporary failure")
        } catch ModelRequestError.planTemporarilyUnavailable { }
        let afterOutage = try await outage.settings()
        XCTAssertTrue(afterOutage.active?.sharingEnabled == true)

        let chat = session(access: "plan-only-fixture")
        let local = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal())
        defer { Task { await local.close() } }
        let catalogue = try await local.catalogue()
        let turn = ModelTurn(provider: .chatGPTPlan, model: "fixture-denied-permission", prompt: "Read my plan.", catalogue: catalogue)
        do {
            _ = try await turn.run(chatGPTPlan: chat, account: account, configuration: offline())
            XCTFail("A provider refusal completed the question")
        } catch ModelRequestError.planPermissionDenied { }
        let afterChat = try await chat.settings()
        XCTAssertTrue(afterChat.active?.permissionDenied == true)
        XCTAssertTrue(afterChat.active?.signedIn == true)
        XCTAssertFalse(afterChat.active?.sharingEnabled == true)
        let interruption = await turn.interruption
        XCTAssertEqual(interruption?.action, .settings)
        let receipts = await turn.receipts
        XCTAssertTrue(receipts.isEmpty)
    }

    func testAccountModelsIncludeEveryPageWithoutAConversation() async throws {
        let first = try ModelExchange(provider: .responses, apiKey: "fixture-only", configuration: offline())
        defer { first.close() }
        let choices = try await first.models()
        XCTAssertEqual(choices.map(\.id), ["one"])
        XCTAssertNil(choices.first?.displayName)
        let second = try ModelExchange(provider: .claude(maxTokens: 512), apiKey: "fixture-only", configuration: offline())
        defer { second.close() }
        let models = try await second.models()
        XCTAssertEqual(models.map(\.id), ["a", "b"])
        XCTAssertEqual(models.first?.maxTokens, 4096)
        XCTAssertEqual(models.last?.displayName, "Second")
    }

    func testEachEndpointCompletesAToolRoundTripWithoutPuttingItsKeyInTheBody() async throws {
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal())
        let catalogue = try await session.catalogue()
        for provider in [ModelTurn.Provider.responses, .claude(maxTokens: 512)] {
            let turn = ModelTurn(provider: provider, model: "fixture", prompt: "My plan?", catalogue: catalogue)
            let answer = try await turn.run(apiKey: "fixture-only", configuration: offline())
            XCTAssertEqual(answer, "Local plan read.")
            let receipts = await turn.receipts
            XCTAssertEqual(receipts.map(\.operation), ["list_play_goals"])
        }
        await session.close()
    }

    func testOnlyTemporaryHTTPFailuresCanResendTheRequest() async throws {
        let session = try await LocalPlanetSession.openGuides()
        let catalogue = try await session.catalogue()
        let cases: [(Int, ModelTurn.Interruption.Action)] = [
            (400, .settings), (401, .settings), (403, .settings), (404, .settings),
            (413, .newQuestion), (429, .retry), (503, .retry)
        ]
        for (status, action) in cases {
            let turn = ModelTurn(provider: .responses, model: String(status), prompt: "My plan?", catalogue: catalogue)
            do {
                _ = try await turn.run(apiKey: "fixture-only", configuration: offline())
                XCTFail("Expected HTTP failure")
            } catch is ModelRequestError {
                let reason = await turn.interruption
                let resumable = await turn.canResume
                XCTAssertEqual(reason?.action, action)
                XCTAssertEqual(resumable, action == .retry)
                XCTAssertEqual(reason?.requestTitle, resumable ? "Retry request" : nil)
                XCTAssertFalse(reason?.message.contains("Provider details") == true)
                if !resumable {
                    do { _ = try await turn.request(); XCTFail("Repeated an unchanged request") }
                    catch ModelTurn.Failure.turnClosed {}
                }
            }
        }
        await session.close()
    }

    func testRefusedFollowUpKeepsReceiptsAndDoesNotRetry() async throws {
        let session = try await LocalPlanetSession.open(in: .personal, readings: [], goals: PlayGoalJournal())
        let turn = ModelTurn(provider: .claude(maxTokens: 512), model: "limited", prompt: "My plan?",
                             catalogue: try await session.catalogue())
        do {
            _ = try await turn.run(apiKey: "fixture-only", configuration: offline())
            XCTFail("No answer after the usage limit")
        } catch ModelRequestError.busy { }
        let receipts = await turn.receipts
        XCTAssertEqual(receipts.map(\.operation), ["list_play_goals"])
        let pending = String(decoding: try await turn.request(), as: UTF8.self)
        XCTAssertTrue(pending.contains("tool_result"))
        XCTAssertFalse(pending.contains("Provider details"))
        await session.close()
    }
}
