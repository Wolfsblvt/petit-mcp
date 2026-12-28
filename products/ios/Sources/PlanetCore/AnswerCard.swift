import Foundation

/// A looked-up answer in a shape the app lays out itself.
///
/// The operation that computed the answer builds the card from its own result. Nothing here is read back from a
/// model's prose, and a card never reaches a model: the operation's text stays the only thing a model receives.
/// A new kind of answer adds a builder and a `Kind`. A kind whose answer is a
/// proportion or a choice also names a `Picture`, which the app draws above the rows.
public struct AnswerCard: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case sale, recipe, giftRound, visitPlan, catchNow, shopping, dough, beforeReset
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
        /// A deadline for this step, independent of the card's overall expiry.
        public var deadline: Date?

        public init(_ title: String, mark: Mark = .plain, step: Int? = nil, value: String? = nil,
                    details: [Detail] = [], deadline: Date? = nil) {
            self.mark = mark
            self.step = step
            self.title = title
            self.value = value
            self.details = details
            self.deadline = deadline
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

    /// A visit's minutes against the player's time, in the order the steps come.
    public struct Minutes: Codable, Hashable, Sendable {
        /// The player's time for this visit. Nil when none was given, so no bar is drawn against it.
        public var available: Int?
        /// One entry for each numbered step. Nil is a step without a known time. It is shown as that and takes
        /// no room in the bar, so the bar never holds a guess.
        public var steps: [Int?]

        public init(available: Int?, steps: [Int?]) {
            self.available = available
            self.steps = steps
        }

        public var planned: Int { steps.compactMap { $0 }.reduce(0, +) }
        public var untimed: Int { steps.filter { $0 == nil }.count }

        /// Time left in the visit, or how far the timed steps run past it. Nil without a budget.
        public var balance: String? { balance(language: .tool) }

        public func balance(language: AdviceLanguage) -> String? {
            guard let available else { return nil }
            return planned > available ? language.core("%@ min over", planned - available)
                : language.core("%@ min free", available - planned)
        }

        /// Says in words what the bar leaves out.
        public var untimedNote: String? { untimedNote(language: .tool) }

        public func untimedNote(language: AdviceLanguage) -> String? {
            switch untimed {
            case 0: nil
            case 1: language.core("1 step has no time estimate")
            default: language.core("%@ steps have no time estimate", untimed)
            }
        }
    }

    /// Ways to act on the same answer, side by side. One option alone is a statement, not a comparison.
    public struct Choice: Codable, Hashable, Sendable {
        public struct Option: Codable, Hashable, Sendable {
            public var title: String
            /// What this option comes to. Nil when the journal has no amount for it.
            public var amount: String?
            public var notes: [String]
            /// Why the operation chose this option. Nil on the others, and when there is nothing to choose between.
            public var badge: String?

            public init(_ title: String, amount: String? = nil, notes: [String] = [], badge: String? = nil) {
                self.title = title
                self.amount = amount
                self.notes = notes
                self.badge = badge
            }
        }

        public var options: [Option]
        /// What every amount here assumes and the journal cannot vouch for.
        public var doubts: [String]

        public init(_ options: [Option], doubts: [String] = []) {
            self.options = options
            self.doubts = doubts
        }
    }

    /// What a kind of answer draws above its rows. Rows, cautions, dates and actions stay shared.
    public enum Picture: Codable, Hashable, Sendable {
        case minutes(Minutes)
        case choice(Choice)

        /// The picture in words, for copying, a saved journal page and anyone who cannot see it.
        public var lines: [String] { lines(language: .tool) }

        func lines(language: AdviceLanguage) -> [String] {
            switch self {
            case .minutes(let minutes):
                return [minutes.balance(language: language), minutes.untimedNote(language: language)].compactMap { $0 }
            case .choice(let choice):
                return choice.options.map { option in
                    ([option.title, option.amount].compactMap { $0 } + option.notes + [option.badge].compactMap { $0 })
                        .joined(separator: " · ")
                } + choice.doubts
            }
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
        case openCatchGuide
        case openShopGuide
        case openDoughGuide
        case openDailyGuide
    }

    public var kind: Kind
    /// Names the kind of answer in a few words.
    public var eyebrow: String
    /// The answer itself.
    public var headline: String
    /// The one number that matters most, when there is one.
    public var figure: String?
    public var picture: Picture?
    public var summary: [String]
    public var sections: [Section]
    public var cautions: [String]
    public var evidence: [Evidence]
    public var expires: Expiry?
    public var actions: [Action]
    /// The dish this card is about, so its recipe guide button can open on it.
    public var recipeName: String?

    public init(kind: Kind, eyebrow: String, headline: String, figure: String? = nil, picture: Picture? = nil,
                summary: [String] = [], sections: [Section] = [], cautions: [String] = [], evidence: [Evidence] = [],
                expires: Expiry? = nil, actions: [Action] = []) {
        self.kind = kind
        self.eyebrow = eyebrow
        self.headline = headline
        self.figure = figure
        self.picture = picture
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
    public func plainText(date: (Date) -> String = { $0.ISO8601Format() }, at now: Date = .now,
                          language: AdviceLanguage = .tool) -> String {
        var lines = [headline]
        if let figure { lines.append(figure) }
        if let picture { lines += picture.lines(language: language) }
        lines += summary
        for section in sections {
            if let heading = section.heading { lines.append(heading + ":") }
            for row in section.rows {
                let position = row.step.map { "\($0). " } ?? ""
                let state = switch row.mark {
                case .short: String(localized: " · missing", bundle: .module)
                case .check: String(localized: " · check", bundle: .module)
                case .ready, .plain: ""
                }
                lines.append(position + row.title + (row.value.map { " · " + $0 } ?? "") + state)
                lines += row.details.map { detail in
                    "  " + detail.text + (detail.counted.map {
                        String(localized: " · counted \(date($0))", bundle: .module)
                    } ?? "")
                }
                if let deadline = row.deadline { lines.append(Self.deadlineLine(deadline, at: now, date: date)) }
            }
        }
        lines += cautions
        lines += evidence.map {
            $0.label + " · " + ($0.date.map(date) ?? String(localized: "date unknown", bundle: .module))
        }
        if let expires {
            lines.append(expires.label + " · " + date(expires.date))
            if now >= expires.date { lines.append(Self.deadlineLine(expires.date, at: now, date: date)) }
        }
        return lines.map { Self.reading($0, date: date) }.joined(separator: "\n")
    }

    /// The same deadline wording in the card, copied text and saved page.
    public static func deadlineLine(_ deadline: Date, at now: Date, date: (Date) -> String) -> String {
        let time = date(deadline)
        if now >= deadline { return String(localized: "Deadline passed · \(time)", bundle: .module) }
        return String(localized: "Before \(time)", bundle: .module)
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
