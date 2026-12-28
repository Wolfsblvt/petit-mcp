import Foundation

/// A looked-up answer in a shape the app lays out itself.
///
/// The operation that computed the answer builds the card from its own result. Nothing here is read back from a
/// model's prose, and a card never reaches a model: the operation's text stays the only thing a model receives.
/// A new kind of answer adds a builder and a `Kind`. The row does not change.
public struct AnswerCard: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case sale, recipe, giftRound, visitPlan
    }

    /// How a row stands against the player's dated counts and readings.
    public enum Mark: String, Codable, Sendable {
        /// Covered by what the journal knows.
        case ready
        /// Known to be missing.
        case short
        /// Not established. The player has to look in game or count again.
        case check
        case plain
    }

    /// A reading or count the answer rests on. A missing date is unknown, never assumed current.
    public struct Evidence: Codable, Hashable, Sendable {
        public var label: String
        public var date: Date?

        public init(_ label: String, _ date: Date?) {
            self.label = label
            self.date = date
        }
    }

    public struct Detail: Codable, Hashable, Sendable {
        public var text: String
        /// When the count behind this line was made.
        public var counted: Date?

        public init(_ text: String, counted: Date? = nil) {
            self.text = text
            self.counted = counted
        }
    }

    public struct Row: Codable, Hashable, Sendable {
        public var mark: Mark
        /// Position in an ordered plan. Nil in an unordered list.
        public var step: Int?
        public var title: String
        public var value: String?
        public var details: [Detail]

        public init(_ title: String, mark: Mark = .plain, step: Int? = nil, value: String? = nil, details: [Detail] = []) {
            self.mark = mark
            self.step = step
            self.title = title
            self.value = value
            self.details = details
        }
    }

    public struct Section: Codable, Hashable, Sendable {
        public var heading: String?
        public var rows: [Row]

        public init(_ heading: String? = nil, rows: [Row]) {
            self.heading = heading
            self.rows = rows
        }
    }

    /// Prices end. From this time the card says so instead of looking current.
    public struct Expiry: Codable, Hashable, Sendable {
        public var label: String
        public var date: Date

        public init(_ label: String, _ date: Date) {
            self.label = label
            self.date = date
        }
    }

    /// A next step the app already has. The operation chooses it. A model cannot add or change one.
    /// Each one only navigates or copies. Anything that writes keeps its own confirmation on the page it opens.
    public enum Action: Codable, Hashable, Sendable {
        case copyBuyerCode(String)
        case copyBackupCode(String)
        case openMarket
        case countBag
        case checkGoalBag(UUID)
        case openRecipes
        case openGifts
        case openPlan
    }

    public var kind: Kind
    /// Names the kind of answer in a few words.
    public var eyebrow: String
    /// The answer itself.
    public var headline: String
    /// The one number that matters most, when there is one.
    public var figure: String?
    public var summary: [String]
    public var sections: [Section]
    public var cautions: [String]
    public var evidence: [Evidence]
    public var expires: Expiry?
    public var actions: [Action]

    public init(kind: Kind, eyebrow: String, headline: String, figure: String? = nil, summary: [String] = [],
                sections: [Section] = [], cautions: [String] = [], evidence: [Evidence] = [],
                expires: Expiry? = nil, actions: [Action] = []) {
        self.kind = kind
        self.eyebrow = eyebrow
        self.headline = headline
        self.figure = figure
        self.summary = summary
        self.sections = sections.filter { !$0.rows.isEmpty }
        self.cautions = cautions
        self.evidence = evidence
        self.expires = expires
        self.actions = actions
    }

    /// A line as a player reads it. The operations keep catalogue IDs and exact timestamps in their words for a model.
    public static func reading(_ line: String, date: (Date) -> String) -> String {
        line.replacing(#/ \[(?:[a-z][a-z-]*\.[A-Za-z0-9._-]+|[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12})\]/#, with: "")
            .replacing(#/[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z/#) { match in
                let stamp = String(match.output)
                guard let moment = try? Date(stamp, strategy: .iso8601) else { return stamp }
                return date(moment)
            }
    }

    /// The card in words, for copying, VoiceOver summaries and a saved journal page.
    public func plainText(date: (Date) -> String = { $0.ISO8601Format() }) -> String {
        var lines = [headline]
        if let figure { lines.append(figure) }
        lines += summary
        for section in sections {
            if let heading = section.heading { lines.append(heading + ":") }
            for row in section.rows {
                let position = row.step.map { "\($0). " } ?? ""
                let state = switch row.mark {
                case .short: " · missing"
                case .check: " · check"
                case .ready, .plain: ""
                }
                lines.append(position + row.title + (row.value.map { " · " + $0 } ?? "") + state)
                lines += row.details.map { "  " + $0.text + ($0.counted.map { " · counted " + date($0) } ?? "") }
            }
        }
        lines += cautions
        lines += evidence.map { $0.label + " · " + ($0.date.map(date) ?? "date unknown") }
        if let expires { lines.append(expires.label + " · " + date(expires.date)) }
        return lines.map { Self.reading($0, date: date) }.joined(separator: "\n")
    }

    /// Device-only transport beside an operation's text.
    public static func encoded(_ cards: [AnswerCard]) -> String? {
        guard !cards.isEmpty, let data = try? JSONEncoder().encode(cards) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    public static func decoded(_ text: String) -> [AnswerCard] {
        (try? JSONDecoder().decode([AnswerCard].self, from: Data(text.utf8))) ?? []
    }
}
