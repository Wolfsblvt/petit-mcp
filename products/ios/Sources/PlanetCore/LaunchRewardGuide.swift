import Foundation

/// Public Event Center rules, independent of HoYoLAB and the player's saved progress.
public struct LaunchRewardGuide: Decodable, Sendable {
    public struct Event: Decodable, Identifiable, Sendable {
        public let id: String
        public let title: String
        public let source: URL
        public let description: String
        private let whereToCheck: String
        public let endsExclusive: Date?
        private let after: String?

        private enum CodingKeys: String, CodingKey {
            case id, title, source, description, endsExclusive, after
            case whereToCheck = "where"
        }

        public var reminder: ReminderOccasion? {
            guard let endsExclusive else { return nil }
            return ReminderOccasion(kind: .launchReward, sourceID: id, title: title, published: endsExclusive.ISO8601Format())
        }

        /// A known end changes the location to check, never the player's claim status.
        public func nextStep(at date: Date, copy: AdviceLanguage = .tool) -> String {
            if let endsExclusive, date >= endsExclusive, let after { return copy.core(after) }
            return copy.core("Check the %@ in game.", copy.core(whereToCheck))
        }

        public func description(copy: AdviceLanguage) -> String { copy.core(description) }
    }

    public let unlockMemo: String
    public let verified: String
    public let events: [Event]

    public static let coverage = "Check your own counters and claims in the game. HoYoLAB web check-in is separate."

    public static func coverage(copy: AdviceLanguage) -> String { copy.core(coverage) }

    public static func load() throws -> Self {
        guard let file = Bundle.module.url(forResource: "launch-rewards", withExtension: "json") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Self.self, from: Data(contentsOf: file))
    }
}
