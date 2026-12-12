import Foundation
import MCP
import PlanetCore

/// One local MCP connection to the planet and readings the player opened.
public struct LocalPlanetSession: Sendable {
    public let client: Client
    private let server: Server

    public struct Question: Identifiable, Sendable {
        public let id: String
        public let title: String
        public let detail: String
    }

    /// Discover the operations offered by this session through MCP.
    public func questions() async throws -> [Question] {
        let result = try await client.listTools()
        return result.tools.filter { $0.annotations.readOnlyHint == true && $0.annotations.openWorldHint == false }
            .map { Question(id: $0.name, title: $0.title ?? $0.name, detail: $0.description ?? "") }
    }

    /// Read the text answer for one of this journal's local operations.
    public func answer(_ name: String, availableMinutes: Int? = nil, collectionFocus: String? = nil, cropUnits: Int? = nil) async throws -> String {
        var arguments: [String: Value] = [:]
        arguments["available_minutes"] = availableMinutes.map(Value.int)
        arguments["collection_focus"] = collectionFocus.map(Value.string)
        arguments["crop_units"] = cropUnits.map(Value.int)
        return try await call(name, arguments: arguments)
    }

    /// Apply a deliberate player request through MCP and return the persisted goal.
    public func changeGoal(action: String, title: String, id: String? = nil, priority: Int? = nil, minutes: Int? = nil, recipeSlug: String? = nil) async throws -> String {
        var arguments: [String: Value] = ["action": .string(action), "title": .string(title)]
        arguments["goal_id"] = id.map(Value.string)
        arguments["priority"] = priority.map(Value.int)
        arguments["estimated_minutes"] = minutes.map(Value.int)
        arguments["recipe_slug"] = recipeSlug.map(Value.string)
        return try await call(PlayGoalTools.change.name, arguments: arguments)
    }

    public func lookupNeighbor(query: String? = nil, slug: String? = nil) async throws -> String {
        var arguments: [String: Value] = [:]
        arguments["query"] = query.map(Value.string)
        arguments["slug"] = slug.map(Value.string)
        return try await call(NeighborLookup.tool.name, arguments: arguments)
    }

    public func planGiftVisit(neighborSlug: String, giftID: String) async throws -> String {
        try await call(NeighborLookup.plan.name, arguments: ["slug": .string(neighborSlug), "gift_id": .string(giftID)])
    }

    private func call(_ name: String, arguments: [String: Value]?) async throws -> String {
        let result = try await client.callTool(name: name, arguments: arguments)
        guard result.isError != true else { throw MCPError.internalError("The planet operation failed.") }
        return result.content.compactMap { content in
            guard case .text(let text, _, _) = content else { return nil }
            return text
        }.joined(separator: "\n")
    }

    public static func open(for role: PlanetReading.Role, readings: [PlanetReading],
                            goals: PlayGoalJournal = PlayGoalJournal(), journalID: UUID = UUID(), recipes: RecipeGuide = .shared) async throws -> Self {
        try await open(in: .init(journalID: journalID, role: role), readings: readings, goals: goals, recipes: recipes)
    }

    /// A personal plan can be opened before a player has connected or imported a planet.
    public static func open(in scope: PlayGoalScope, readings: [PlanetReading], goals: PlayGoalJournal, recipes: RecipeGuide = .shared,
                            homeShop: HomeShopReading? = nil, neighbors: NeighborGuide = .shared) async throws -> Self {
        let selected = readings.filter { $0.role == scope.role }.sorted {
            $0.observedAt == $1.observedAt ? $0.source < $1.source : $0.observedAt > $1.observedAt
        }
        let server = Server(name: "Petit Planet", version: "0.1", capabilities: .init(tools: .init()))
        let schema: Value = ["type": "object", "properties": .object([:]), "additionalProperties": false]
        var planProperties: [String: Value] = [
            "available_minutes": ["type": "integer", "minimum": 1, "maximum": 1440,
                                  "description": "Time available for this visit. Omit to use the saved budget."]]
        if scope.role != nil {
            planProperties["collection_focus"] = ["type": "string", "enum": ["nearest_finish", "least_complete"],
                "description": "Override the usual collection focus for this visit."]
        }
        let planSchema: Value = ["type": "object", "additionalProperties": false, "properties": .object(planProperties)]
        let progress = scope.role.flatMap { OmnidexProgress(for: $0, in: selected) }
        let planTool =
            Tool(name: "plan_play_session", title: "What should I do next?",
                 description: "Fit the current plan’s open player goals into the available minutes. A planet with a saved collection reading can also suggest a visit. Use available_minutes for a one-time budget.",
                 inputSchema: planSchema, annotations: .init(readOnlyHint: true, openWorldHint: false))
        let planetTools = [
            Tool(name: "get_resident_roster", title: "Which Neighbors were listed?",
                 description: "Read the displayed resident names from this planet's latest saved roster, with the source, date and unnamed entries. Current presence may have changed.",
                 inputSchema: schema, annotations: .init(readOnlyHint: true, openWorldHint: false)),
            Tool(name: "next_collection_visit", title: "Which collection should I visit?",
                 description: "Suggest an unfinished Omnidex category using this planet’s usual collection focus and saved progress.",
                 inputSchema: schema, annotations: .init(readOnlyHint: true, openWorldHint: false)),
            Tool(name: "get_collection_progress", title: "How is my Omnidex coming along?",
                 description: "Read unfinished, complete and partially observed categories from the same dated reading of this planet.",
                 inputSchema: schema, annotations: .init(readOnlyHint: true, openWorldHint: false)),
            Tool(name: "compare_planet_readings", title: "What changed on my planet?",
                 description: "Compare this planet’s two most recent saved readings and show changes to observed counters.",
                 inputSchema: schema, annotations: .init(readOnlyHint: true, openWorldHint: false)),
            Tool(name: "latest_planet_reading", title: "What’s in my latest planet reading?",
                 description: "Read this planet’s latest saved profile, resident and Omnidex counters with their source and date. Use for level, activity, and collection totals.",
                 inputSchema: schema, annotations: .init(readOnlyHint: true, openWorldHint: false))
        ]
        let sharedTools = [RecipeLookup.tool, NeighborLookup.tool, NeighborLookup.plan, planTool, PlayGoalTools.list, PlayGoalTools.change]
        let shopTools = scope == .personal && homeShop != nil ? [
            Tool(name: "get_home_crop_bids", title: "What did my home shop offer?",
                 description: "Read home bids and reachable buyers from the matching board, including crops listed only by buyers. Supply crop_units to estimate proceeds for each crop and gains where the home price is known.",
                 inputSchema: ["type": "object", "additionalProperties": false, "properties": [
                    "crop_units": ["type": "integer", "minimum": 1]]], annotations: .init(readOnlyHint: true, openWorldHint: false))
        ] : []
        let tools = sharedTools + shopTools + (scope.role == nil ? [] : planetTools)
        await server.withMethodHandler(ListTools.self) { _ in .init(tools: tools) }
        await server.withMethodHandler(CallTool.self) { request in
            if request.name == NeighborLookup.plan.name {
                let goal = try await NeighborLookup.save(request.arguments ?? [:], guide: neighbors, journal: goals, scope: scope)
                return .init(content: [.text(text: PlayGoalTools.describe(goal), annotations: nil, _meta: nil)])
            }
            if request.name == NeighborLookup.tool.name {
                let answer = try await NeighborLookup.run(request.arguments ?? [:], guide: neighbors)
                return .init(content: [.text(text: answer, annotations: nil, _meta: nil)])
            }
            if request.name == RecipeLookup.tool.name {
                let answer = try await RecipeLookup.run(request.arguments ?? [:], guide: recipes, goals: goals, scope: scope)
                return .init(content: [.text(text: answer, annotations: nil, _meta: nil)])
            }
            guard tools.contains(where: { $0.name == request.name }) else { throw MCPError.invalidParams("Unknown operation for this plan.") }
            guard ["plan_play_session", "get_home_crop_bids", PlayGoalTools.change.name].contains(request.name) || request.arguments?.isEmpty != false else {
                throw MCPError.invalidParams("This operation uses the selected planet and takes no arguments.")
            }
            let answer: String
            switch request.name {
            case "get_home_crop_bids":
                guard let homeShop else { throw MCPError.invalidParams("Open a home shop reading first.") }
                let arguments = request.arguments ?? [:]
                if arguments.isEmpty { answer = homeShop.report() }
                else {
                    guard arguments.count == 1, case .int(let units) = arguments["crop_units"], units > 0 else {
                        throw MCPError.invalidParams("Supply a positive whole number of units for one crop.")
                    }
                    answer = homeShop.report(units: units)
                }
            case PlayGoalTools.list.name:
                let plan = try await goals.read(scope)
                answer = plan.goals.isEmpty ? "This play plan has no saved goals." : plan.goals.map(PlayGoalTools.describe).joined(separator: "\n")
            case PlayGoalTools.change.name:
                answer = try await PlayGoalTools.apply(request.arguments ?? [:], journal: goals, scope: scope, recipes: recipes)
            case "plan_play_session":
                let arguments = request.arguments ?? [:]
                guard arguments.keys.allSatisfy({ $0 == "available_minutes" || ($0 == "collection_focus" && scope.role != nil) }) else {
                    throw MCPError.invalidParams("Choose arguments available for this plan.")
                }
                var minutes: Int?
                if let value = arguments["available_minutes"] {
                    guard case .int(let count) = value, (1...1440).contains(count) else {
                        throw MCPError.invalidParams("Available minutes must be a whole number from 1 to 1440.")
                    }
                    minutes = count
                }
                let plan = try await goals.read(scope)
                var focus = plan.collectionFocus ?? .nearestFinish
                if let value = arguments["collection_focus"] {
                    guard case .string(let name) = value, let chosen = CollectionFocus(rawValue: name) else {
                        throw MCPError.invalidParams("Use nearest_finish or least_complete for collection_focus.")
                    }
                    focus = chosen
                }
                answer = Self.firstMoves(plan: plan, availableMinutes: minutes, progress: progress, focus: focus)
                    .joined(separator: "\n")
            case "next_collection_visit":
                let focus = try await goals.read(scope).collectionFocus ?? .nearestFinish
                if let visit = progress?.unfinished(focus).first {
                    answer = Self.describe(visit) + " Focus: " + focus.title + "."
                } else {
                    answer = "The saved readings have no unfinished category with both a collected count and a total."
                }
            case "get_resident_roster":
                if let card = selected.first(where: { $0.roster != nil }), let roster = card.roster {
                    let lines = ["\(card.source) · \(card.observedAt.ISO8601Format())"] + roster.names + [roster.coverage]
                    answer = lines.filter { !$0.isEmpty }.joined(separator: "\n")
                } else { answer = "No saved reading of this planet includes a resident roster. Import a Planet Card with a Neighbor list." }
            case "get_collection_progress":
                if let progress {
                    let focus = try await goals.read(scope).collectionFocus ?? .nearestFinish
                    var lines = ["\(progress.source) · \(progress.observedAt.ISO8601Format())", "Focus: " + focus.title]
                    lines += progress.unfinished(focus).map { "\($0.category.capitalized): \($0.collected) of \($0.total) · \($0.remaining) remaining" }
                    lines += progress.categories.filter { $0.remaining == 0 }.map { "\($0.id.capitalized): \($0.counts) · complete" }
                    lines += progress.categories.filter { $0.remaining == nil }.map { "\($0.id.capitalized): \($0.counts) · cannot rank" }
                    answer = lines.joined(separator: "\n")
                } else { answer = "No saved reading of this planet reports Omnidex categories." }
            case "compare_planet_readings":
                answer = try Self.compare(selected)
            case "latest_planet_reading":
                answer = Self.describe(selected.first)
            default:
                throw MCPError.invalidParams("Unknown planet operation.")
            }
            return .init(content: [.text(text: answer, annotations: nil, _meta: nil)])
        }
        let client = Client(name: "Planet Journal", version: "0.1")
        let (clientSide, serverSide) = await InMemoryTransport.createConnectedPair()
        do {
            try await server.start(transport: serverSide)
            _ = try await client.connect(transport: clientSide)
            return Self(client: client, server: server)
        } catch {
            await client.disconnect()
            await server.stop()
            throw error
        }
    }

    private static func describe(_ visit: CollectionVisit) -> String {
        "Open \(visit.category.capitalized) in your Omnidex. You have \(visit.collected) of \(visit.total) discoveries. Source: \(visit.source), \(visit.observedAt.ISO8601Format())."
    }

    /// Ordered advice used by both the journal home screen and the local MCP tool.
    public static func firstMoves(plan: PlayGoals, availableMinutes: Int?, progress: OmnidexProgress?,
                                  focus: CollectionFocus? = nil) -> [String] {
        let agenda = plan.agenda(availableMinutes: availableMinutes)
        let focus = focus ?? plan.collectionFocus ?? .nearestFinish
        var lines = agenda.selected.enumerated().map { index, goal in
            let estimate = goal.minutes.map { ", \($0) min" } ?? ""
            let gift = goal.giftVisit.map { "\n" + $0.packingNote + " Check your bag before setting out." } ?? ""
            return "\(index + 1). \(goal.title) (your priority \(goal.priority)/5\(estimate))" + gift
        }
        if let visit = progress?.unfinished(focus).first {
            lines.append(Self.describe(visit) + " Time needed is unknown. Focus: " + focus.title + ".")
        } else if lines.isEmpty {
            if let goal = agenda.needsEstimate.first {
                lines.append("Estimate how long “\(goal.title)” will take to see if it fits.")
            } else if !agenda.outsideBudget.isEmpty {
                lines.append("Choose a shorter goal or allow more time for this visit.")
            } else {
                lines.append("Add a goal to your play plan to choose a first activity.")
            }
        }
        if let remaining = agenda.remainingMinutes { lines.append("\(remaining) min left in your session.") }
        if !agenda.needsEstimate.isEmpty { lines.append("Needs an estimate: " + agenda.needsEstimate.map(\.title).joined(separator: ", ")) }
        if !agenda.outsideBudget.isEmpty { lines.append("Outside this budget: " + agenda.outsideBudget.map(\.title).joined(separator: ", ")) }
        return lines
    }

    private static func describe(_ reading: PlanetReading?) -> String {
        guard let reading else { return "There are no saved readings for this planet." }
        var lines = ["\(reading.source) · \(reading.observedAt.ISO8601Format())"]
        if reading.counters.isEmpty {
            lines.append("This reading includes no recognized progress counters.")
        } else {
            for (key, value) in reading.counters.sorted(by: { $0.key < $1.key }) {
                lines.append("\(PlanetReading.counterLabel(key)): \(value)")
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func compare(_ readings: [PlanetReading]) throws -> String {
        guard readings.count >= 2 else { return "Save two dated readings of this planet to compare its progress." }
        let comparison = try PlanetProgress(earlier: readings[1], latest: readings[0])
        let earlier = comparison.earlier
        let latest = comparison.latest
        var lines = ["\(earlier.source) (\(earlier.observedAt.ISO8601Format())) → \(latest.source) (\(latest.observedAt.ISO8601Format()))"]
        if comparison.comparable.isEmpty { lines.append("No counter appeared in both readings.") }
        else if comparison.changes.isEmpty { lines.append("The comparable counters stayed the same.") }
        for change in comparison.changes { lines.append("\(change.field): \(change.before) → \(change.after)") }
        if !comparison.onlyInEarlier.isEmpty { lines.append("Only in the earlier reading: " + comparison.onlyInEarlier.joined(separator: ", ")) }
        if !comparison.onlyInLatest.isEmpty { lines.append("Only in the latest reading: " + comparison.onlyInLatest.joined(separator: ", ")) }
        return lines.joined(separator: "\n")
    }

    public func close() async {
        await client.disconnect()
        await server.stop()
    }
}
