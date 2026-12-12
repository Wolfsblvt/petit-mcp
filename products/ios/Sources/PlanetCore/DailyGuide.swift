import Foundation

/// Public objectives and rewards. The caller supplies only the tasks still open on the player's boards.
public struct DailyGuide: Decodable, Sendable {
    private struct Section: Decodable {
        let id: String
        let rows: [Row]
    }

    private struct Row: Decodable {
        let task, goal, note: [String: String]?
        let set, count: Int?
        let reward: [Reward]?

        var archiboos: Int? {
            let listed = (reward ?? []).filter { $0.name?["eng"] == "Snowspring Archiboo" }
            guard listed.count == 1, let amount = listed.first?.qty, amount > 0 else { return nil }
            return amount
        }

        var prizes: String {
            (reward ?? []).compactMap { item -> String? in
                guard let name = item.name?["eng"] else { return nil }
                return name + (item.qty.map { " × \($0)" } ?? "")
            }.joined(separator: ", ")
        }
    }

    private struct Reward: Decodable {
        let name: [String: String]?
        let qty: Int?
    }

    public enum Board: String, CaseIterable, Sendable {
        case footprints, starter = "footprints-starter", mingle, bazaar = "bazaar-first-tasks"

        public var label: String {
            switch self {
            case .footprints: return "Footprints"
            case .starter: return "Starter Footprints"
            case .mingle: return "Mingle"
            case .bazaar: return "First Bazaar tasks"
            }
        }
    }

    public struct Entry: Identifiable, Sendable {
        public let id: Int
        public let board: Board
        public let title, action, note, prizes: String
        public let archiboos: Int?
        public fileprivate(set) var sets: [Int]

        public var label: String {
            let suffix = sets.isEmpty ? "" : " · Set " + sets.map(String.init).joined(separator: ", ")
            return board.label + " · " + title + suffix
        }

        public var details: String {
            [label, note, prizes].filter { !$0.isEmpty }.joined(separator: "\n")
        }
    }

    public struct Activity: Identifiable, Sendable {
        public var id: String { action }
        public let action: String
        public let tasks: [Entry]

        public func goal(sample: Bool) -> PlayGoal {
            var goal = PlayGoal(title: action)
            let source = sample ? "Sample board" : "Miracle Parade · Check each counter in game."
            goal.setNote((tasks.map(\.details) + [source]).joined(separator: "\n"))
            return goal
        }
    }

    public let entries: [Entry]
    private let milestones: [Int: String]
    public static let source = URL(string: "https://api.miracleparade.com/v1/datasets/daily-tasks?langs=eng")!

    public static func load(using reader: CatalogueReader = .shared) async throws -> Self {
        try await reader.read(Self.self, path: "datasets/daily-tasks", route: "datasets", params: [])
    }

    private enum CodingKeys: CodingKey { case sections }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let sections = try container.decode([Section].self, forKey: .sections)
        var tasks: [Entry] = []
        var rewards: [Int: String] = [:]
        for section in sections {
            if section.id == "bazaar-first-rewards" {
                for row in section.rows {
                    if let count = row.count, !row.prizes.isEmpty { rewards[count] = row.prizes }
                }
            }
            guard let board = Board(rawValue: section.id) else { continue }
            for row in section.rows {
                guard let title = row.task?["eng"], !title.isEmpty,
                      let action = row.goal?["eng"] ?? (board == .mingle ? title : nil), !action.isEmpty else { continue }
                let note = row.note?["eng"] ?? ""
                // A repeated objective in another set is still one task on this board.
                if let index = tasks.firstIndex(where: {
                    $0.board == board && $0.title == title && $0.action == action && $0.note == note && $0.prizes == row.prizes
                }) {
                    if let set = row.set, !tasks[index].sets.contains(set) { tasks[index].sets.append(set) }
                } else {
                    tasks.append(Entry(id: tasks.count, board: board, title: title, action: action,
                                       note: note, prizes: row.prizes,
                                       archiboos: board == .footprints || board == .starter ? row.archiboos : nil,
                                       sets: row.set.map { [$0] } ?? []))
                }
            }
        }
        guard !tasks.isEmpty else { throw CatalogueReader.Failure.unavailable }
        entries = tasks
        milestones = rewards
    }

    /// Search displayed names and objectives locally. A match says nothing about the player's active boards.
    public func search(_ query: String, on board: Board? = nil) -> [Entry] {
        let phrase = query.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "’", with: "'")
        let setNumber = phrase.lowercased().hasPrefix("set ") ? Int(phrase.dropFirst(4)) : nil
        return entries.filter { item in
            guard board == nil || board == item.board else { return false }
            if let setNumber { return item.sets.contains(setNumber) }
            return phrase.isEmpty || [item.label, item.action, item.board.rawValue].contains {
                $0.replacingOccurrences(of: "’", with: "'").localizedCaseInsensitiveContains(phrase)
            }
        }
    }

    public func bazaarProgress(completed: Int) -> String {
        guard !milestones.isEmpty else { return "No first Bazaar milestones listed." }
        guard let next = milestones.keys.filter({ $0 > completed }).min(), let prize = milestones[next] else {
            return "You’ve reached the last listed first Bazaar milestone."
        }
        return "First Bazaar · \(next - completed) more to reach \(next) · \(prize)"
    }

    /// Keep the player's order on ties. A shared objective is a suggestion, never a completion claim.
    public func activities(openIDs: [Int]) -> [Activity] {
        var seen = Set<Int>()
        var groups: [String: [Entry]] = [:]
        var order: [String] = []
        for id in openIDs where entries.indices.contains(id) && seen.insert(id).inserted {
            let item = entries[id]
            if groups[item.action] == nil { order.append(item.action) }
            groups[item.action, default: []].append(item)
        }
        return order.map { Activity(action: $0, tasks: groups[$0] ?? []) }
            .sorted { $0.tasks.count > $1.tasks.count }
    }
}
