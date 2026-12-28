import Foundation
import MCP
import PlanetCore

/// The usual visit settings kept with each play plan. A visit can still override them.
enum PlayPreferenceTools {
    static let read = Tool(name: "get_play_preferences", title: "What are my usual visit settings?",
        description: "Read the usual visit length saved with this play plan and, on a planet, its collection focus. plan_play_session uses them unless a visit supplies its own.",
        inputSchema: ["type": "object", "properties": .object([:]), "additionalProperties": false],
        annotations: .init(readOnlyHint: true, openWorldHint: false))

    static func update(onPlanet: Bool) -> Tool {
        var properties: [String: Value] = [
            "default_minutes": ["type": ["integer", "null"], "minimum": 1, "maximum": 1440,
                                "description": "Usual visit length in minutes. Use null to forget it."]
        ]
        if onPlanet {
            properties["collection_focus"] = ["type": ["string", "null"], "enum": ["nearest_finish", "least_complete", .null],
                                              "description": "Which unfinished collection to suggest first. Use null to return to nearest_finish."]
        }
        return Tool(name: "update_play_preferences", title: "Change my usual visit settings",
            description: "Only when the player asks, remember defaults for future visits in this play plan. Omit a setting to keep it or use null to forget it. The reply gives the earlier values for an undo.",
            inputSchema: ["type": "object", "additionalProperties": false, "minProperties": 1,
                          "properties": .object(properties)],
            annotations: .init(readOnlyHint: false, destructiveHint: true, idempotentHint: true, openWorldHint: false))
    }

    static func describe(_ preferences: PlayPreferences, onPlanet: Bool) -> [String] {
        var lines = [preferences.minutes.map { "Usual visit: \($0) minutes · saved" } ?? "Usual visit: no saved length"]
        if onPlanet {
            lines.append(preferences.collectionFocus.map { "Collection focus: \($0.title) [\($0.rawValue)] · saved" }
                         ?? "Collection focus: \(CollectionFocus.nearestFinish.title) [\(CollectionFocus.nearestFinish.rawValue)] · default")
        }
        return lines
    }

    static func heading(_ scope: PlayGoalScope) -> String {
        scope.role == nil ? "Personal play plan" : "This planet’s play plan"
    }

    static func readReport(journal: PlayGoalJournal, scope: PlayGoalScope) async throws -> String {
        let preferences = try await journal.read(scope).preferences
        return ([heading(scope)] + describe(preferences, onPlanet: scope.role != nil)
                + ["A visit can use other minutes or focus without changing these."]).joined(separator: "\n")
    }

    static func change(_ args: [String: Value], journal: PlayGoalJournal, scope: PlayGoalScope) async throws -> String {
        let onPlanet = scope.role != nil
        let allowed = onPlanet ? ["default_minutes", "collection_focus"] : ["default_minutes"]
        guard !args.isEmpty, args.keys.allSatisfy({ allowed.contains($0) }) else {
            throw MCPError.invalidParams(onPlanet
                ? "Supply default_minutes or collection_focus. Omit a setting to keep it or use null to forget it."
                : "Supply default_minutes, or null to forget it. Collection focus belongs to a planet’s plan.")
        }
        var minutes: Int?? = nil
        if let value = args["default_minutes"] {
            switch value {
            case .null: minutes = .some(nil)
            case .int(let count) where (1...1440).contains(count): minutes = .some(count)
            default: throw MCPError.invalidParams("Use 1 to 1440 minutes for default_minutes, or null to forget it.")
            }
        }
        var focus: CollectionFocus?? = nil
        if let value = args["collection_focus"] {
            switch value {
            case .null: focus = .some(nil)
            case .string(let name) where CollectionFocus(rawValue: name) != nil: focus = .some(CollectionFocus(rawValue: name))
            default: throw MCPError.invalidParams("Use nearest_finish, least_complete or null for collection_focus.")
            }
        }
        let minutesChange = minutes
        let focusChange = focus
        let result = try await journal.changePreferences(in: scope) { preferences in
            if let minutesChange { preferences.minutes = minutesChange }
            if let focusChange { preferences.collectionFocus = focusChange }
        }
        var lines = [heading(scope)]
        guard result.before != result.after else {
            return (lines + ["No change."] + describe(result.after, onPlanet: onPlanet)).joined(separator: "\n")
        }
        lines.append("Saved for future visits.")
        lines += describe(result.after, onPlanet: onPlanet)
        var undo: [String] = []
        if result.before.minutes != result.after.minutes {
            undo.append("\"default_minutes\": " + (result.before.minutes.map { String($0) } ?? "null"))
        }
        if result.before.collectionFocus != result.after.collectionFocus {
            undo.append("\"collection_focus\": " + (result.before.collectionFocus.map { "\"\($0.rawValue)\"" } ?? "null"))
        }
        lines.append("Before: " + describe(result.before, onPlanet: onPlanet).joined(separator: " · "))
        lines.append("To undo, update_play_preferences with {" + undo.joined(separator: ", ") + "}.")
        return lines.joined(separator: "\n")
    }
}
