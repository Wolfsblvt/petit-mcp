import Foundation
import MCP

/// A provider's final event. Only a completed response can authorize client tool calls.
struct ModelReply: Sendable {
    enum Outcome: Sendable {
        case completed(expectsTools: Bool?)
        case refused, truncated, paused, contextFull, filtered, stopped
    }

    let outcome: Outcome
    let items: [Value]
    let text: String
    private typealias Object = [String: Value]

    init(provider: ModelTurn.Provider, data: Data) throws {
        let reply = try JSONDecoder().decode(Object.self, from: data)
        switch provider {
        case .responses, .chatGPTPlan:
            if reply["type"] == "error" { throw Self.requestError(reply, usesPlan: provider.usesChatGPTPlan) }
            guard case .object(let response) = reply["response"] else { throw ModelTurn.Failure.incompleteReply }
            if reply["type"] == "response.failed" { throw Self.requestError(response, usesPlan: provider.usesChatGPTPlan) }
            guard case .array(let output) = response["output"] else { throw ModelTurn.Failure.incompleteReply }
            items = output
            var lines: [String] = []
            var refusal: String?
            for item in output {
                guard case .object(let message) = item, message["type"] == "message",
                      case .array(let parts) = message["content"] else { continue }
                for part in parts {
                    guard case .object(let block) = part else { continue }
                    if block["type"] == "refusal" {
                        if case .string(let reason) = block["refusal"] { refusal = reason }
                        else { refusal = "" }
                    } else if message["phase"] != "commentary", block["type"] == "output_text",
                              case .string(let line) = block["text"] { lines.append(line) }
                }
            }
            text = (refusal ?? lines.joined(separator: "\n")).trimmingCharacters(in: .whitespacesAndNewlines)
            if refusal != nil {
                outcome = .refused
            } else if reply["type"] == "response.completed", response["status"] == "completed" {
                outcome = .completed(expectsTools: nil)
            } else if reply["type"] == "response.incomplete", response["status"] == "incomplete" {
                guard case .object(let details) = response["incomplete_details"] else {
                    outcome = .stopped
                    return
                }
                switch details["reason"] {
                case .string("max_output_tokens"): outcome = .truncated
                case .string("content_filter"): outcome = .filtered
                default: outcome = .stopped
                }
            } else { throw ModelTurn.Failure.incompleteReply }
        case .claude:
            guard reply["type"] == "message", reply["role"] == "assistant",
                  case .array(let content) = reply["content"] else { throw ModelTurn.Failure.incompleteReply }
            items = content
            text = content.compactMap { item -> String? in
                guard case .object(let block) = item, block["type"] == "text",
                      case .string(let line) = block["text"] else { return nil }
                return line
            }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            switch reply["stop_reason"] {
            case .string("tool_use"): outcome = .completed(expectsTools: true)
            case .string("end_turn"), .string("stop_sequence"): outcome = .completed(expectsTools: false)
            case .string("refusal"): outcome = .refused
            case .string("max_tokens"): outcome = .truncated
            case .string("pause_turn"): outcome = .paused
            case .string("model_context_window_exceeded"): outcome = .contextFull
            default: outcome = .stopped
            }
        }
    }

    // Only the known error code may influence the notice. Provider diagnostics can contain user input.
    private static func requestError(_ event: Object, usesPlan: Bool) -> ModelRequestError {
        let error: Object
        if case .object(let nested) = event["error"] { error = nested }
        else { error = event }
        if usesPlan, case .string(let code) = error["code"],
           let failure = ModelRequestError.planError(code: code) { return failure }
        switch error["code"] {
        case .string("server_error"), .string("rate_limit_exceeded"), .string("timeout"): return .busy
        case .string("invalid_api_key"), .string("permission_denied"): return .accessDenied
        case .string("model_not_found"): return .modelUnavailable
        case .string("context_length_exceeded"): return .requestTooLarge
        default: return .refused
        }
    }
}
