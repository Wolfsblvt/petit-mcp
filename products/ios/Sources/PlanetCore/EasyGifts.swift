import Foundation

/// Bundled public gift suggestions for a typical visit. Reading them needs no journal or provider.
public enum EasyGifts {
    /// A note the player chose to save for this Neighbor, separate from visits and gifts.
    public struct Note: Codable, Equatable, Sendable {
        public let text: String
        public let date: NeighborReportTime

        /// Display the recorded calendar day without converting it to the receiving phone’s time zone.
        public var displayDate: String {
            switch date {
            case .day(let day, _): PlayerLanguage.publishedTime(day)
            case .instant(let instant): AdviceLanguage.player.stamp(instant)
            }
        }

        var valid: Bool {
            (1...ReportedVisit.noteLimit).contains(text.count)
                && text == text.trimmingCharacters(in: .whitespacesAndNewlines)
                && date.dayBounds != nil
        }
    }

    public struct Row: Decodable, Sendable {
        public let names: [String: String]
        public let aliases: [String]
        public let first: Choice
        public let alternatives: [Choice]
    }

    public enum Reaction: String, Decodable, Sendable {
        case loved, liked
        case guideOnly = "guide_only"
    }

    public enum Basis: String, Decodable, Sendable {
        case exact, category, guide
    }

    public enum Station: String, Decodable, Sendable {
        case pot, oven, bench
    }

    public struct Input: Decodable, Equatable, Sendable {
        public let item: [String: String]
        public let quantity: Int
    }

    public struct Choice: Decodable, Sendable {
        public let id: String
        public let item: [String: String]
        public let how: [String: String]
        public let why: [String: String]
        public let reaction: Reaction
        public let basis: Basis
        public let saleValue: Int?
        public let sources: [String]?
        public let matchingIDs: [String]?
        public let station: Station?
        public let unlock: [String: String]?
        public let inputs: [Input]?

        enum CodingKeys: String, CodingKey {
            case id, item, how, why, reaction, basis, sources, station, unlock, inputs
            case matchingIDs = "matching_ids"
            case saleValue = "sale_value"
        }
    }

    /// One batch of identical selected gifts. A different station or recipe stays on its own line.
    public struct Batch: Sendable {
        public let choice: Choice
        public fileprivate(set) var recipients: [String]
        public var count: Int { recipients.count }

        public var inputs: [Input] {
            (choice.inputs ?? []).map { Input(item: $0.item, quantity: $0.quantity * count) }
        }
    }

    public static let guide: [String: Row] = {
        guard let url = Bundle.module.url(forResource: "easy-gifts", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let guide = try? JSONDecoder().decode([String: Row].self, from: data) else { return [:] }
        return guide
    }()

    /// An exact normalized match can still have multiple candidates. Leave that choice to the caller.
    public static func matches(_ name: String, in guide: [String: Row] = EasyGifts.guide) -> [String] {
        let key = nameKey(name)
        guard !key.isEmpty else { return [] }
        return guide.keys.sorted().filter { slug in
            guard let row = guide[slug] else { return false }
            return ([slug] + Array(row.names.values) + row.aliases).contains { nameKey($0) == key }
        }
    }

    public static func localized(_ text: [String: String], language: String) -> String {
        text.gameName(language) ?? ""
    }

    /// Combine one explicitly chosen gift per visit. Never combine different catalogue items or preparations.
    public static func batches(for choices: [(neighbor: String, gift: Choice)]) -> [Batch] {
        var batches: [Batch] = []
        for (neighbor, choice) in choices {
            if let index = batches.firstIndex(where: {
                $0.choice.id == choice.id && $0.choice.station == choice.station && $0.choice.inputs == choice.inputs
            }) {
                batches[index].recipients.append(neighbor)
            } else {
                batches.append(Batch(choice: choice, recipients: [neighbor]))
            }
        }
        return batches
    }

    private static func nameKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
}
