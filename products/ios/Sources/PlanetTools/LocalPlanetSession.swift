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
        return result.tools.filter { $0.annotations.openWorldHint == false }
            .map { Question(id: $0.name, title: $0.title ?? $0.name, detail: $0.description ?? "") }
    }

    /// Read the text answer for one of this journal's local operations.
    public func answer(_ name: String) async throws -> String {
        let result = try await client.callTool(name: name)
        guard result.isError != true else { throw MCPError.internalError("The planet operation failed.") }
        return result.content.compactMap { content in
            guard case .text(let text, _, _) = content else { return nil }
            return text
        }.joined(separator: "\n")
    }

    public static func open(for role: PlanetReading.Role, readings: [PlanetReading], recipes: RecipeGuide = .shared) async throws -> Self {
        let selected = readings.filter { $0.role == role }.sorted {
            $0.observedAt == $1.observedAt ? $0.source < $1.source : $0.observedAt > $1.observedAt
        }
        let server = Server(name: "Petit Planet", version: "0.1", capabilities: .init(tools: .init()))
        let schema: Value = ["type": "object", "properties": .object([:]), "additionalProperties": false]
        let tools = [
            RecipeLookup.tool,
            Tool(name: "next_collection_visit", title: "What should I do next?",
                 description: "Suggest the closest unfinished Omnidex category from this planet’s saved progress.",
                 inputSchema: schema, annotations: .init(readOnlyHint: true, openWorldHint: false)),
            Tool(name: "compare_planet_readings", title: "What changed on my planet?",
                 description: "Compare this planet’s two most recent saved readings and show changes to observed counters.",
                 inputSchema: schema, annotations: .init(readOnlyHint: true, openWorldHint: false)),
            Tool(name: "latest_planet_reading", title: "What’s in my latest planet reading?",
                 description: "Read this planet’s latest saved profile, resident and Omnidex counters with their source and date. Use for level, activity, and collection totals.",
                 inputSchema: schema, annotations: .init(readOnlyHint: true, openWorldHint: false))
        ]
        await server.withMethodHandler(ListTools.self) { _ in .init(tools: tools) }
        await server.withMethodHandler(CallTool.self) { request in
            if request.name == RecipeLookup.tool.name {
                let answer = try await RecipeLookup.run(request.arguments ?? [:], guide: recipes)
                return .init(content: [.text(text: answer, annotations: nil, _meta: nil)])
            }
            guard request.arguments?.isEmpty != false else {
                throw MCPError.invalidParams("This operation uses the selected planet and takes no arguments.")
            }
            let answer: String
            switch request.name {
            case "next_collection_visit":
                if let visit = CollectionVisit.next(for: role, in: selected) {
                    answer = "Open \(visit.category.capitalized) in your Omnidex. You have \(visit.collected) of \(visit.total) discoveries. Source: \(visit.source), \(visit.observedAt.ISO8601Format())."
                } else {
                    answer = "The saved readings have no unfinished category with both a collected count and a total."
                }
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
