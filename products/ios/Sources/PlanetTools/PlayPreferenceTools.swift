import Foundation
import MCP
import PlanetCore

/// The usual visit settings kept with each play plan. A visit can still override them.
enum PlayPreferenceTools {
    static let read = Tool(name: "get_play_preferences", title: "What are my usual visit settings?",
        description: "Read the usual visit length saved with this play plan and, on a planet, its collection focus and reward priority. plan_play_session uses them unless a visit supplies its own.",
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
            properties["prioritize_reward"] = ["type": ["boolean", "null"],
                                               "description": "Put the closest known Omnidex reward first in future visits. Use null to forget it."]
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
            lines.append(preferences.prioritizeReward.map { "Closest Omnidex reward first: \($0 ? "on" : "off") · saved" }
                         ?? "Closest Omnidex reward first: off · default")
        }
        return lines
    }

    static func heading(_ scope: PlayGoalScope) -> String {
        scope.role == nil ? "Personal play plan" : "This planet’s play plan"
    }

    static func readReport(journal: PlayGoalJournal, scope: PlayGoalScope, showTranslation: Bool) async throws -> (text: String, display: String?) {
        let preferences = try await journal.read(scope).preferences
        let text = ([heading(scope)] + describe(preferences, onPlanet: scope.role != nil)
                + ["A visit can use other minutes, focus or reward priority without changing these."]).joined(separator: "\n")
        let display = showTranslation ? (playerLines(preferences, scope: scope)
            + [AdviceLanguage.player.tools("You can choose different settings for one visit and keep these defaults.")]).joined(separator: "\n") : nil
        return (text, display)
    }

    private static func playerLines(_ preferences: PlayPreferences, scope: PlayGoalScope) -> [String] {
        let copy = AdviceLanguage.player
        var lines = [copy.tools(heading(scope))]
        lines.append(preferences.minutes.map { copy.tools("Usual visit: %@ minutes · saved", copy.number($0)) }
            ?? copy.tools("Usual visit: no saved length"))
        if scope.role != nil {
            lines.append(preferences.collectionFocus.map { copy.tools("Collection focus: %@ · saved", $0.playerTitle) }
                ?? copy.tools("Collection focus: %@ · default", CollectionFocus.nearestFinish.playerTitle))
            if let reward = preferences.prioritizeReward {
                lines.append(copy.tools(reward ? "Closest Omnidex reward first · on" : "Closest Omnidex reward first · off"))
            } else {
                lines.append(copy.tools("Closest Omnidex reward first · off by default"))
            }
        }
        return lines
    }

    static func change(_ args: [String: Value], journal: PlayGoalJournal, scope: PlayGoalScope,
                       showTranslation: Bool) async throws -> (text: String, display: String?) {
        let onPlanet = scope.role != nil
        let allowed = onPlanet ? ["default_minutes", "collection_focus", "prioritize_reward"] : ["default_minutes"]
        guard !args.isEmpty, args.keys.allSatisfy({ allowed.contains($0) }) else {
            throw MCPError.invalidParams(onPlanet
                ? "Supply default_minutes, collection_focus or prioritize_reward. Omit a setting to keep it or use null to forget it."
                : "Supply default_minutes, or null to forget it. Collection focus and reward priority belong to a planet’s plan.")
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
        var reward: Bool?? = nil
        if let value = args["prioritize_reward"] {
            switch value {
            case .null: reward = .some(nil)
            case .bool(let flag): reward = .some(flag)
            default: throw MCPError.invalidParams("Use true, false or null for prioritize_reward.")
            }
        }
        let minutesChange = minutes
        let focusChange = focus
        let rewardChange = reward
        let result = try await journal.changePreferences(in: scope) { preferences in
            if let minutesChange { preferences.minutes = minutesChange }
            if let focusChange { preferences.collectionFocus = focusChange }
            if let rewardChange { preferences.prioritizeReward = rewardChange }
        }
        let copy = AdviceLanguage.player
        let changed = result.before != result.after
        var display: String?
        if showTranslation {
            var shown = [copy.tools(changed ? "Saved for future visits." : "No change.")]
            shown += playerLines(result.after, scope: scope)
            if changed {
                let before = playerLines(result.before, scope: scope).dropFirst().joined(separator: " · ")
                shown.append(copy.tools("Before: %@", before))
                shown.append(copy.tools("To undo, ask Sprout to restore your previous visit settings."))
            }
            display = shown.joined(separator: "\n")
        }
        var lines = [heading(scope)]
        guard changed else {
            return ((lines + ["No change."] + describe(result.after, onPlanet: onPlanet)).joined(separator: "\n"), display)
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
        if result.before.prioritizeReward != result.after.prioritizeReward {
            undo.append("\"prioritize_reward\": " + (result.before.prioritizeReward.map { $0 ? "true" : "false" } ?? "null"))
        }
        lines.append("Before: " + describe(result.before, onPlanet: onPlanet).joined(separator: " · "))
        lines.append("To undo, update_play_preferences with {" + undo.joined(separator: ", ") + "}.")
        return (lines.joined(separator: "\n"), display)
    }
}
