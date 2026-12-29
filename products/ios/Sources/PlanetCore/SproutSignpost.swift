import Foundation

/// Where an everyday question leads when the app answers on its own.
///
/// The question's words are read on this device and nothing is sent to decide. A signpost names a place the app
/// already has. It never says that the place holds an answer: the lookup behind it does, or says it found nothing.
public enum SproutSignpost: Equatable, Sendable {
    /// What a dish needs. The name is the player's own short wording for it.
    case recipe(dish: String)
    /// What one of an item normally sells for.
    case price(item: String)
    /// What the next house costs.
    case nextHouse
    /// What a Neighbor likes to be given.
    case gifts(neighbor: String)
    /// What is out to catch at this hour.
    case catchNow
    /// A first move for this visit, with the minutes the player said they have.
    case firstMove(minutes: Int?)
    /// Where to sell today.
    case market
    /// Who can read the journal and where a question goes.
    case whoReads
    /// Who Sprout is and what she can be asked.
    case whoIsSprout

    /// One language's ways of asking. Every pattern is anchored and matches a whole tidied question.
    ///
    /// The three naming kinds capture `name`. A first move may capture `minutes`.
    struct Phrases: Decodable, Sendable {
        let whoReads: [String]
        let whoIsSprout: [String]
        /// Read before a dish and a price, so “the next house” is not taken for the name of one.
        let nextHouse: [String]
        let recipe: [String]
        let price: [String]
        let gifts: [String]
        let catchNow: [String]
        let firstMove: [String]
        let market: [String]
        /// Words dropped from the front of a captured name, each with its trailing space.
        let articles: [String]
        /// Captured words that name nothing, such as “it” or “this”.
        let notNames: [String]
    }

    /// Read a question in the player's language, then in English. An unrecognised question leads nowhere.
    public init?(_ question: String, playerLanguage: String = "en") {
        let line = Self.tidied(question)
        guard !line.isEmpty, line.count <= 160 else { return nil }
        let languages = [PlayerLanguageText.forLanguage(playerLanguage)?.signposts, Self.english].compactMap { $0 }
        for phrases in languages {
            if let signpost = phrases.read(line) {
                self = signpost
                return
            }
        }
        return nil
    }

    /// Lowercased words with single spaces. Sentence marks become spaces, so “anfangen? Ich habe” reads as one line.
    static func tidied(_ question: String) -> String {
        var line = question.lowercased().replacingOccurrences(of: "’", with: "'")
        for greeting in [#"^\s*(?:hey|hi|hallo|hello)?[ ,]*sprout[ ,:!]+"#, #"^\s*(?:please|bitte)[ ,]+"#] {
            line = line.replacingOccurrences(of: greeting, with: "", options: .regularExpression)
        }
        return line.replacingOccurrences(of: #"[?!.,;:“”„"]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    static let english = Phrases(
        whoReads: [
            #"^who (?:can|could|is able to|gets to|will) (?:read|see|look at) (?:my |this |the )?(?:journal|pages?|notes?|diary|questions?|chat|data|writing|pictures?)(?: here)?$"#,
            #"^who (?:reads|sees) (?:my |this |the )?(?:journal|pages?|notes?|diary|questions?|chat|data)$"#,
            #"^where (?:does|do|is|are|will) (?:my |this |the )?(?:questions?|chat|text|words|journal|pages?|data|pictures?) (?:go|going|goes|sent|stored|saved|kept)(?: to)?$"#,
            #"^(?:is|are) (?:my |this |the )?(?:journal|pages?|notes?|diary|chat|questions?|data) (?:private|safe|sent anywhere|shared|stored on (?:my|this) (?:phone|device|iphone))$"#,
            #"^what (?:is|gets|do you) (?:sent|send|share|shared)$"#,
            #"^(?:does|do) (?:anything|this|my (?:journal|data|pages?|questions?)) leave (?:my|this|the) (?:phone|device|iphone)$"#,
        ],
        whoIsSprout: [
            #"^(?:who|what)(?:'s| is| are) (?:sprout|you)$"#,
            #"^what can (?:i|you) (?:ask|do)(?: you| here| sprout)?$"#,
            #"^help$"#,
        ],
        nextHouse: [
            #"^(?:how much|what) (?:does|do|will|would) (?:the |my |a )?(?:(?:next|bigger|new|first) )*(?:house|home)(?: upgrade)? cost$"#,
            #"^how much is (?:the |my |a )?(?:(?:next|bigger|new) )+(?:house|home)(?: upgrade)?$"#,
            #"^what do i need (?:for|to (?:build|buy|get)) (?:the |my |a )?(?:(?:next|bigger|new) )+(?:house|home)(?: upgrade)?$"#,
            #"^how (?:do|can) i (?:get|build|buy|upgrade(?: to)?) (?:the |my |a )?(?:(?:next|bigger|new) )*(?:house|home)$"#,
        ],
        recipe: [
            #"^what (?:do i need|does it take|is needed|ingredients do i need|are the ingredients)(?: to (?:cook|make))? (?:for|in) (?<name>.+)$"#,
            #"^what do i need to (?:cook|make|bake) (?<name>.+)$"#,
            #"^what(?:'s| is| goes) in(?:to)? (?<name>.+)$"#,
            #"^(?:what are the )?ingredients (?:for|of|in) (?<name>.+)$"#,
            #"^how (?:do|can) (?:i|you) (?:cook|make|bake) (?!money|dough|friends)(?<name>.+)$"#,
            #"^(?:what(?:'s| is) the )?recipe (?:for|of) (?<name>.+)$"#,
            #"^(?<name>.+) recipe$"#,
        ],
        price: [
            #"^how much (?:does|do|is|are|would|will|can) (?<name>.+?) (?:sell|sells|go|goes|worth)(?: for)?(?: each| apiece)?$"#,
            #"^how much (?:do|would|will|can) i get for (?<name>.+)$"#,
            #"^what(?:'s| is| are| does| do) (?<name>.+?) (?:worth|sell for|sells for|go for|goes for)$"#,
            #"^(?:what(?:'s| is) )?(?:the )?(?:sell(?:ing)? )?price (?:of|for) (?<name>.+)$"#,
        ],
        gifts: [
            #"^what (?:does|do|would) (?<name>.+?) (?:like|likes|love|loves|want|wants|enjoy)(?: as a (?:gift|present)| to get| best| most)?$"#,
            #"^what (?:should|can|could|do) i (?:give|gift)(?: to)? (?<name>.+)$"#,
            #"^(?:a |what )?(?:gift|gifts|present|presents)(?: ideas?)? for (?<name>.+)$"#,
            #"^(?<name>.+?)(?:'s|s') (?:favou?rite )?(?:gifts?|presents?|likes)$"#,
        ],
        catchNow: [
            #"^what (?:can|could|should) (?:i|we) (?:catch|fish|fish for)(?: right now| now| tonight| today| at the moment)?$"#,
            #"^what(?:'s| is) (?:out|biting|around)(?: right now| now| tonight| today)?$"#,
            #"^what (?:fish|bugs|creatures|insects) (?:can i (?:catch|get)|are (?:out|around|biting))(?: right now| now| tonight| today)?$"#,
        ],
        firstMove: [
            #"^what (?:should|can|could|shall) (?:i|we) do(?: first| next| now| today| tonight| here)*(?: i(?: have|'ve got| only have| got) (?<minutes>[0-9]{1,3}) min(?:ute)?s?)?$"#,
            #"^where (?:do|should|can) i (?:start|begin)(?: i(?: have|'ve got| only have| got) (?<minutes>[0-9]{1,3}) min(?:ute)?s?)?$"#,
            #"^i(?: have|'ve got| only have| got) (?<minutes>[0-9]{1,3}) min(?:ute)?s?(?: what (?:should|can|could) i do)?$"#,
            #"^what(?:'s| is) (?:next|my next move|a good first move)$"#,
        ],
        market: [
            #"^where (?:should|can|do) i sell(?: this| these| them| it| my (?:harvest|crops?|stuff|things))?(?: today| now)?$"#,
            #"^(?:what|how)(?:'s| is| are) (?:the )?(?:market|prices?|bids?)(?: like)?(?: today| now)?$"#,
            #"^(?:show me |open )?(?:the )?(?:market|prices)$"#,
        ],
        articles: ["a ", "an ", "the ", "one ", "my ", "some "],
        notNames: ["i", "it", "this", "that", "these", "those", "they", "them", "we", "you", "me", "everyone", "people"])
}

extension SproutSignpost.Phrases {
    func read(_ line: String) -> SproutSignpost? {
        if matches(whoReads, line) { return .whoReads }
        if matches(whoIsSprout, line) { return .whoIsSprout }
        if matches(nextHouse, line) { return .nextHouse }
        if let found = capture("name", from: recipe, in: line) { return name(found).map { .recipe(dish: $0) } }
        if let found = capture("name", from: price, in: line) { return name(found).map { .price(item: $0) } }
        if let found = capture("name", from: gifts, in: line) { return name(found).map { .gifts(neighbor: $0) } }
        if matches(catchNow, line) { return .catchNow }
        if let found = capture("minutes", from: firstMove, in: line) {
            // “I have 0 minutes” and a typing slip are not a time budget.
            return .firstMove(minutes: Int(found).flatMap { (1...600).contains($0) ? $0 : nil })
        }
        if matches(market, line) { return .market }
        return nil
    }

    private func matches(_ patterns: [String], _ line: String) -> Bool {
        capture(nil, from: patterns, in: line) != nil
    }

    /// The named field of the first pattern that matches the whole line. Empty when that pattern has no such field.
    private func capture(_ field: String?, from patterns: [String], in line: String) -> String? {
        let whole = NSRange(line.startIndex..., in: line)
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: line, range: whole), match.range == whole else { continue }
            guard let field, let range = Range(match.range(withName: field), in: line) else { return "" }
            return String(line[range])
        }
        return nil
    }

    /// A short name with nothing about one player in it. A count in front is dropped, any other number refuses.
    private func name(_ captured: String) -> String? {
        var name = captured.replacingOccurrences(of: #"^[0-9]+ "#, with: "", options: .regularExpression)
        while let article = articles.first(where: { name.hasPrefix($0) }) { name.removeFirst(article.count) }
        name = name.trimmingCharacters(in: .whitespaces)
        guard (2...40).contains(name.count), name.split(separator: " ").count <= 4,
              name.rangeOfCharacter(from: .decimalDigits) == nil,
              !notNames.contains(name), !articles.contains(name + " ") else { return nil }
        return name
    }
}
