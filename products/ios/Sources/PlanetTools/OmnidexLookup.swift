import Foundation
import MCP
import PlanetCore

enum OmnidexLookup {
    static let record = Tool(name: "record_omnidex_count", title: "Keep my Omnidex count",
        description: "When asked, save one dated player report on the open planet, e.g. 62 of 120 fish. Use observed_at with an offset for an earlier reading. A newer report replaces the previous one. Never infer names or overwrite a Planet Card.",
        inputSchema: ["type": "object", "additionalProperties": false, "required": ["track", "collected", "total"],
                      "properties": ["track": ["type": "string", "enum": .array(OmnidexRewards.tracks.map(Value.string))],
                                     "collected": ["type": "integer", "minimum": 0],
                                     "total": ["type": "integer", "minimum": 1],
                                     "observed_at": ["type": "string", "format": "date-time"]]],
        annotations: .init(readOnlyHint: false, idempotentHint: false, openWorldHint: false))

    static let list = Tool(name: "list_omnidex_counts", title: "What counts did I report?",
        description: "Read this planet’s dated player reports and count named discoveries by kind. The public creature table supplies the kinds.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [:]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static func display(_ report: OmnidexCount) -> String {
        let copy = AdviceLanguage.player
        return copy.tools("%@ · %@ of %@ · Your report · %@", CollectionVisit.playerCategory(report.track),
                          copy.number(report.collected), copy.number(report.total), copy.stamp(report.observedAt))
    }

    static func save(_ args: [String: Value], journal: PlayGoalJournal, scope: PlayGoalScope) async throws -> (text: String, display: String) {
        guard args.keys.allSatisfy(["track", "collected", "total", "observed_at"].contains),
              case .string(let track) = args["track"], case .int(let count) = args["collected"],
              case .int(let total) = args["total"] else {
            throw MCPError.invalidParams("Give the track, collected count and total.")
        }
        var date = Date.now
        if let value = args["observed_at"] {
            guard case .string(let stamp) = value, let instant = PlanetReading.instant(stamp) else {
                throw MCPError.invalidParams("Include a timezone offset in observed_at.")
            }
            date = instant
        }
        let report = OmnidexCount(track: track, collected: count, total: total, observedAt: date)
        do {
            guard try await journal.recordOmnidexCount(report, in: scope) else {
                return ("Kept your newer \(track) report. Nothing changed.",
                        AdviceLanguage.player.tools("Kept your newer report for %@. Nothing changed.", CollectionVisit.playerCategory(track)))
            }
        } catch PlayGoalJournal.InputError.invalidCollectionNote {
            throw MCPError.invalidParams("Choose a listed track, a positive total and a count from zero to that total. Use a past or current date.")
        }
        return ("Saved · " + report.line + "\nOfficial readings take precedence for the same track.",
                AdviceLanguage.player.tools("Saved · %@", display(report)) + "\n"
                    + AdviceLanguage.player.tools("Official counts take precedence for the same track. Tell me the corrected count if this report was wrong."))
    }

    static let tool = Tool(name: "plan_omnidex_rewards", title: "Which Omnidex reward is closest?",
        description: "How do I earn Omni-Vouchers, and which reward is closest? Compare reported subgroup counts with public milestones, even without a planet or a count. Include dated category counts and score when available. Do not divide a combined plants or creatures count.",
        inputSchema: ["type": "object", "additionalProperties": false, "properties": [
            "subgroup_counts": ["type": "object", "additionalProperties": false, "properties":
                .object(Dictionary(uniqueKeysWithValues: OmnidexRewards.subgroups.map {
                    ($0, Value.object(["type": "integer", "minimum": 0]))
                }))]]],
        annotations: .init(readOnlyHint: true, openWorldHint: true))

    static let subgroupCounts: Value = ["type": "object", "additionalProperties": false, "properties":
        .object(Dictionary(uniqueKeysWithValues: OmnidexRewards.subgroups.map {
            ($0, Value.object(["type": "integer", "minimum": 0]))
        }))]

    /// Discovery counts the player reports for this visit. They are never saved.
    static func counts(_ value: Value?) throws -> [String: Int] {
        guard case .object(let values) = value ?? .object([:]) else {
            throw MCPError.invalidParams("Supply subgroup counts as an object.")
        }
        var counts: [String: Int] = [:]
        for (key, value) in values {
            guard OmnidexRewards.subgroups.contains(key), case .int(let count) = value, count >= 0 else {
                throw MCPError.invalidParams("Use nonnegative whole numbers for fish, insects, shore-dwellers, crops or flowers.")
            }
            counts[key] = count
        }
        return counts
    }

    /// Put the closest known discovery reward first, leaving the other moves and their budget intact.
    /// Without a known milestone the move stays out and the reason explains what is missing.
    static func priorityMove(role: PlanetReading.Role?, readings: [PlanetReading], counts: [String: Int],
                             reader: CatalogueReader, saved: PlayGoals, packing: [PlayGoal], recipes: RecipeGuide = .shared,
                             language: String = GameLanguage.selected.rawValue,
                             sample: Bool = false, display: Bool = false) async -> (move: String?, reason: String?, display: String?) {
        let copy = AdviceLanguage.player
        func unavailable(_ reason: String) -> (String?, String?, String?) {
            (nil, reason, display ? copy.message(reason, [], in: .module) : nil)
        }
        if role == nil && counts.isEmpty {
            return unavailable("For reward advice, supply a discovery count or open a planet with a saved Planet Card.")
        }
        let guide: OmnidexRewards
        do {
            if sample {
                guard let url = Bundle.main.url(forResource: "sample-omnidex", withExtension: "json") else {
                    throw CocoaError(.fileNoSuchFile)
                }
                guide = try JSONDecoder().decode(OmnidexRewards.self, from: Data(contentsOf: url))
            } else {
                guide = try await OmnidexRewards.load(using: reader, language: language)
            }
        }
        catch { return unavailable("The Omnidex reward table couldn’t be read. Try again later.") }
        let plan = guide.plan(role: role, readings: readings, counts: counts, saved: saved)
        let nearest = plan.nearest
        guard let gap = nearest.first?.gap else {
            if plan.tracks.isEmpty {
                return unavailable(counts.isEmpty ? "For reward advice, supply a discovery count or save a Planet Card for this planet."
                                            : "No matching discovery counts yet. Try supplying a fish or flower count.")
            }
            return unavailable("No higher reward is listed for the counts you have. Check claims in your Omnidex.")
        }
        let names = nearest.map { $0.id.capitalized }.joined(separator: " or ")
        let entry = gap == 1 ? "new discovery" : "new discoveries"
        var lines = ["Closest Omnidex reward first · Open \(names) in your Omnidex and look for an undiscovered entry.",
                     "Your closest known reward takes \(gap) \(entry) in \(names)."]
        for track in nearest {
            lines.append([track.summary, track.prizes, track.source].filter { !$0.isEmpty }.joined(separator: " · "))
        }
        var dish: String?
        if nearest.count == 1, nearest.first?.id == "dishes" {
            do {
                let menu = sample ? DishGuide.sample : try await recipes.dishGuide(language: language)
                dish = try await recipes.rewardDish(from: menu, in: saved, packing: packing,
                                                    language: language, sample: sample)
            } catch {
                lines.append("The dish menu couldn’t be read. Check your recipe book or try again later.")
            }
            if let dish { lines.append(dish) }
        }
        if let notice = guide.offlineNotice { lines.append(notice) }
        lines.append("Choose one track. Discoveries and reward claims need in-game confirmation.")
        let move = lines.joined(separator: "\n")
        guard display else { return (move, nil, nil) }
        let categories = nearest.map { CollectionVisit.playerCategory($0.id) }
        let list = categories.formatted(.list(type: .or).locale(PlayerLanguage.locale))
        var shown = [copy.tools("Look for an undiscovered entry in your Omnidex · %@", list),
                     gap == 1 ? copy.tools("Your closest known reward needs 1 new discovery.")
                        : copy.tools("Your closest known reward needs %@ new discoveries.", gap)]
        for track in nearest {
            if let next = track.next {
                shown.append(copy.tools("%@ · %@ of %@ discoveries", CollectionVisit.playerCategory(track.id), track.current, next))
            }
            shown += [track.prizes, track.source].filter { !$0.isEmpty }
        }
        if let notice = guide.offlineNotice { shown.append(notice) }
        if nearest.count == 1, nearest.first?.id == "dishes" {
            shown.append(copy.tools("Check your saved recipes for a dish you haven’t discovered."))
        }
        shown.append(copy.tools("Choose one track. Discoveries and reward claims need in-game confirmation."))
        return (move, nil, shown.joined(separator: "\n"))
    }

    static func run(_ args: [String: Value], role: PlanetReading.Role?, readings: [PlanetReading],
                    reader: CatalogueReader, saved: PlayGoals?, showPlayer: Bool) async throws -> (text: String, display: String?) {
        guard args.keys.allSatisfy({ $0 == "subgroup_counts" }) else {
            throw MCPError.invalidParams("Supply only subgroup counts for this planet.")
        }
        let counts = try Self.counts(args["subgroup_counts"])
        let guide = try await OmnidexRewards.load(using: reader, language: GameLanguage.selected.rawValue)
        return PlayerPassage.answer(showPlayer: showPlayer) { copy in
            let report = guide.plan(role: role, readings: readings, counts: counts, saved: saved, prose: copy)
            return [guide.offlineNotice(copy: copy), report.report(copy: copy)].compactMap { $0 }.joined(separator: "\n")
        }
    }
}
