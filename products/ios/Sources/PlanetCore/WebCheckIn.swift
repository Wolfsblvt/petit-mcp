import Foundation

/// A public sequence of rewards, indexed by claims rather than days on the calendar.
public struct WebCheckIn: Sendable {
    private struct Reward: Decodable, Sendable {
        let name: String
        let amount: Int
        private enum CodingKeys: String, CodingKey { case name, amount = "cnt" }
    }

    private struct Reply: Decodable {
        struct Calendar: Decodable {
            let month: Int
            let biz: String
            let awards: [Reward]
        }
        let retcode: Int
        let data: Calendar?
    }

    public static let page = URL(string: "https://act.hoyolab.com/planet/mx-community/signin/index.html#/pages/index?act_id=e202611201450041&biz=planet")!
    private static let endpoint = URL(string: "https://sg-act-public-api.hoyolab.com/event/luna/hyg/os/home?act_id=e202611201450041&lang=en-us")!
    public let month: Int
    private let rewards: [Reward]
    public let observedAt: Date
    public var monthName: String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        return formatter.monthSymbols[month - 1]
    }

    /// The count is for local comparison. This request is the same for every player.
    public static func load(session: URLSession = .shared) async throws -> Self {
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpShouldHandleCookies = false
        request.setValue("hyg", forHTTPHeaderField: "x-rpc-signgame")
        let (data, response) = try await session.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try decode(data, at: Date())
    }

    static func decode(_ data: Data, at date: Date) throws -> Self {
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        guard reply.retcode == 0, let calendar = reply.data, calendar.biz == "hyg",
              (1...12).contains(calendar.month), !calendar.awards.isEmpty,
              calendar.awards.allSatisfy({ $0.amount > 0 && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        else { throw URLError(.cannotParseResponse) }
        return Self(month: calendar.month, rewards: calendar.awards, observedAt: date)
    }

    public var rewardLines: [String] { rewards.indices.map { line(at: $0) } }
    public var rewardNames: [String] { Set(rewards.map(\.name)).sorted() }

    private func line(at index: Int) -> String {
        let reward = rewards[index]
        return "Claim \(index + 1) · \(reward.amount) × \(reward.name)"
    }

    /// A count alone cannot show whether another reward can be claimed today.
    public func next(after daysClaimed: Int?, reward: String? = nil) -> String {
        let count = daysClaimed ?? 0
        guard (0...rewards.count).contains(count) else {
            return "Check the month and enter a count from 0 to \(rewards.count)."
        }
        if let reward {
            let matches = rewards.indices.filter { rewards[$0].name.caseInsensitiveCompare(reward) == .orderedSame }
            guard !matches.isEmpty else { return "No match for \(reward) in this sequence." }
            guard let index = matches.first(where: { $0 >= count }) else {
                return "No more \(reward) in this sequence."
            }
            if daysClaimed == nil { return "First appearance · " + line(at: index) }
            if index > count { return "\(index + 1 - count) more check-ins · " + line(at: index) }
        }
        guard daysClaimed != nil else { return "Enter the number already claimed this month." }
        if count == rewards.count { return "That covers all \(count) rewards in this sequence." }
        return "Next in sequence · " + line(at: count)
    }

    public func report(daysClaimed: Int?, reward: String? = nil) -> String {
        var lines = ["HoYoLAB · \(monthName) web check-in · read \(observedAt.ISO8601Format())",
                     "Public reward sequence. Today’s claim status and in-game daily tasks are unknown."]
        if let count = daysClaimed { lines.append("Using your count of \(count) for this month.") }
        if daysClaimed != nil || reward != nil {
            lines.append(next(after: daysClaimed, reward: reward))
        }
        lines += rewardLines
        return lines.joined(separator: "\n")
    }

    public static let sample = Self(month: 3, rewards: [
        Reward(name: "Sample pear", amount: 2), Reward(name: "Sample tea", amount: 1),
        Reward(name: "Sample stone", amount: 5), Reward(name: "Sample pear", amount: 3)
    ], observedAt: Date(timeIntervalSince1970: 1772366400))
}
