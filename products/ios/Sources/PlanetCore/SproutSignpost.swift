import Foundation

/// A read-only answer or guide selected on-device.
public enum SproutSignpost: Equatable, Sendable {
    public enum Page: String, Equatable, Sendable {
        case birthdays, codes, calendar, daily, planting, clothes, reset, shop, pantry, evening
    }

    public enum Action: String, Decodable, Equatable, Sendable {
        case crops, photo, move
    }

    public struct NamedRecipe: Equatable, Sendable {
        public let title: String
        public let slug: String?
    }

    case recipe(NamedRecipe?)
    case recipeIfNamed(GameGuideSearch?)
    case price(String?)
    case gifts(String?)
    case catchNow(habitat: String?)
    case leaving(CreatureGuide.Season?)
    case firstMove(minutes: Int?)
    case market
    case house
    case journalPrivacy
    case cannotAct(Action)
    case page(Page)
    case guide(GameGuideSearch)

    /// Resolve a simple gift request from the bundled guide before asking the catalogue for names.
    public func quickGift(in question: String, language: GameLanguage,
                          guide: [String: EasyGifts.Row] = EasyGifts.guide) -> (slug: String, row: EasyGifts.Row)? {
        guard case .gifts = self else { return nil }
        let line = QuestionWords(question).tokens
        let languages = language == .eng ? [language] : [language, .eng]
        let patterns = languages.flatMap { Self.vocabulary($0.rawValue)?.quickGiftPatterns ?? [] }
        let names = patterns.compactMap { pattern -> String? in
            let parts = pattern.components(separatedBy: "{name}")
            guard parts.count == 2 else { return nil }
            let prefix = QuestionWords(parts[0]).tokens
            let suffix = QuestionWords(parts[1]).tokens
            guard line.count > prefix.count + suffix.count, line.starts(with: prefix),
                  line.suffix(suffix.count).elementsEqual(suffix) else { return nil }
            return line.dropFirst(prefix.count).dropLast(suffix.count).joined(separator: " ")
        }
        // The entire recipient must be a name or alias. A known name in a list or gift title is insufficient.
        let matches = Set(names.flatMap { EasyGifts.matches($0, in: guide) })
        guard matches.count == 1, let slug = matches.first, let row = guide[slug] else { return nil }
        return (slug, row)
    }

    struct Rule: Decodable, Sendable {
        let intent: String
        let all: [[String]]
        let without: [String]?
    }

    struct Vocabulary: Decodable, Sendable {
        let rules: [Rule]
        let quickGiftPatterns: [String]?
        let habitats, seasons: [String: String]
        let durations: [String: Int]
        let minuteUnits: [String]
        let plurals: [String: [String]]
        let seasonReferences: [String]
        let nextQuestion: [String]
        /// How a sentence opens that names what the player does not want, such as "No fishing."
        let refusals: [String]
        /// Words like "actually" that stand between the words of a phrase without changing it.
        let fillers: [String]

        func habitat(in line: QuestionWords) -> String? {
            Set(line.tokens.compactMap { habitats[$0] }).only
        }

        func season(in line: QuestionWords) -> CreatureGuide.Season? {
            let named = Set(line.tokens.filter { seasons[$0] != nil })
            let referenced = named.filter { season in
                seasonReferences.contains { line.has($0.replacingOccurrences(of: "{season}", with: season)) }
            }
            return Set((named.count == 1 ? named : referenced).compactMap { seasons[$0] }).only
                .flatMap(CreatureGuide.Season.init(rawValue:))
        }

        func minutes(in line: QuestionWords) -> Int? {
            let written = durations.filter { line.has($0.key) }.values
            let numbered = zip(line.tokens, line.tokens.dropFirst()).compactMap { number, unit -> Int? in
                guard minuteUnits.contains(unit), let count = Int(number), (1...600).contains(count) else { return nil }
                return count
            }
            return Set(Array(written) + numbered).only
        }
    }

    private static func vocabulary(_ code: String) -> Vocabulary? {
        GameGuideSearch.vocabularies[code]?.ask
    }

    private static func fillers(_ languages: [GameLanguage]) -> Set<String> {
        Set(languages.flatMap { vocabulary($0.rawValue)?.fillers ?? [] }.flatMap { QuestionWords($0).tokens })
    }

    private enum Reading {
        case nothing, unclear, answer(SproutSignpost)
    }

    /// Interpret the question before reading any public tables. Competing local intents stay open.
    public init?(_ question: String, language: GameLanguage) {
        let languages = language == .eng ? [language] : [language, .eng]
        let fillers = Self.fillers(languages)
        let whole = QuestionWords(question).without(fillers)
        // People often add why they ask. Their first question says best what they want to know.
        let sentences = QuestionWords.sentences(question, without: fillers)
        let refusals = languages.flatMap { Self.vocabulary($0.rawValue)?.refusals ?? [] }
        // What they rule out says least, so it comes last.
        let statements = sentences.filter { !$0.isQuestion }
        let parts = sentences.count > 1
            ? (sentences.filter { $0.isQuestion } + statements.filter { !$0.words.opens(withAny: refusals) }
               + statements.filter { $0.words.opens(withAny: refusals) }).map { $0.words } : []
        for allowTypo in [false, true] {
            for part in parts {
                guard case .answer(let answer) = Self.read(part, of: whole, languages: languages, allowTypo: allowTypo),
                      answer != .recipeIfNamed(nil) else { continue }
                self = answer
                return
            }
            switch Self.read(whole, of: whole, languages: languages, allowTypo: allowTypo) {
            case .answer(let answer):
                self = answer
                return
            case .unclear: return nil
            case .nothing: break
            }
        }
        return nil
    }

    /// Up to three likely meanings of a question without one clear answer, for the player to choose from.
    public static func suggestions(for question: String, language: GameLanguage) -> [Self] {
        let languages = language == .eng ? [language] : [language, .eng]
        let sentences = QuestionWords.sentences(question, without: fillers(languages))
        let lines = (sentences.filter { $0.isQuestion } + sentences.filter { !$0.isQuestion }).map { $0.words }
        var found: [Self] = []
        var titles: Set<String> = []
        for line in lines {
            for (intent, vocabulary) in intents(line, languages: languages, allowTypo: true) {
                guard let meaning = Self.answer(intent, vocabulary: vocabulary, line: line, whole: line),
                      !found.contains(where: { $0.sameSubject(as: meaning) }) else { continue }
                if case .cannotAct = meaning { continue }
                found.append(meaning)
            }
        }
        for line in lines {
            for guide in GameGuideSearch.near(line, languages: languages) where titles.insert(guide.title).inserted {
                found.append(.guide(guide))
            }
        }
        return Array(found.prefix(3))
    }

    /// One sentence, or the whole text, with a check that its clauses don't ask for different things.
    private static func read(_ line: QuestionWords, of whole: QuestionWords, languages: [GameLanguage],
                             allowTypo: Bool) -> Reading {
        let reading = interpret(line, of: whole, languages: languages, allowTypo: allowTypo)
        guard case .answer = reading else { return reading }
        let clauses = line.clauses(separators: languages.flatMap { vocabulary($0.rawValue)?.nextQuestion ?? [] })
        guard clauses.count > 1 else { return reading }
        let answers = clauses.compactMap { clause -> Self? in
            guard case .answer(let answer) = interpret(clause, of: whole, languages: languages, allowTypo: false),
                  answer != .recipeIfNamed(nil) else { return nil }
            return answer
        }
        guard let first = answers.first, answers.contains(where: { !$0.sameSubject(as: first) }) else { return reading }
        return .unclear
    }

    private static func interpret(_ line: QuestionWords, of whole: QuestionWords, languages: [GameLanguage],
                                  allowTypo: Bool) -> Reading {
        var matches = intents(line, languages: languages, allowTypo: allowTypo)
        // A direct request to act needs an honest refusal even when it also names a guide topic.
        let actions = matches.filter { Action(rawValue: $0.0) != nil }
        if !actions.isEmpty { matches = actions }
        if matches.contains(where: { $0.0 == "recipe" }) {
            matches.removeAll { $0.0 == "recipeIfNamed" }
        }
        if !matches.isEmpty {
            guard matches.count == 1, let (intent, vocabulary) = matches.first else { return .unclear }
            if intent == "recipeIfNamed" {
                switch GameGuideSearch.askMatch(line, languages: languages, allowTypo: false) {
                case .match(let guide): return .answer(.recipeIfNamed(guide))
                case .none, .ambiguous: return .answer(.recipeIfNamed(nil))
                }
            }
            return Self.answer(intent, vocabulary: vocabulary, line: line, whole: whole).map(Reading.answer) ?? .nothing
        }
        switch GameGuideSearch.askMatch(line, languages: languages, allowTypo: allowTypo) {
        case .match(let guide): return .answer(.guide(guide))
        case .ambiguous: return .unclear
        case .none: return .nothing
        }
    }

    private static func intents(_ line: QuestionWords, languages: [GameLanguage],
                                allowTypo: Bool) -> [(String, Vocabulary)] {
        var matches: [(String, Vocabulary)] = []
        for language in languages {
            guard let vocabulary = Self.vocabulary(language.rawValue) else { continue }
            for rule in vocabulary.rules where line.matches(rule.all, allowTypo: allowTypo)
                && !(rule.without ?? []).contains(where: { line.has($0) }) {
                if !matches.contains(where: { $0.0 == rule.intent }) {
                    matches.append((rule.intent, vocabulary))
                }
            }
        }
        return matches
    }

    private func sameSubject(as other: Self) -> Bool {
        switch (self, other) {
        case (.firstMove, .firstMove), (.catchNow, .catchNow), (.leaving, .leaving): return true
        case (.guide(let first), .guide(let second)): return first.topic.english == second.topic.english
        case (.recipeIfNamed(let guide), .guide(let other)), (.guide(let other), .recipeIfNamed(let guide)):
            return guide?.topic.english == other.topic.english
        default: return self == other
        }
    }

    private static func answer(_ intent: String, vocabulary: Vocabulary, line: QuestionWords, whole: QuestionWords) -> Self? {
        switch intent {
        case "recipe": return .recipe(nil)
        case "price": return .price(nil)
        case "gifts": return .gifts(nil)
        // A place, season or time may stand in another sentence than the question.
        case "catchNow": return .catchNow(habitat: vocabulary.habitat(in: line) ?? vocabulary.habitat(in: whole))
        case "leaving": return .leaving(vocabulary.season(in: line) ?? vocabulary.season(in: whole))
        case "firstMove": return .firstMove(minutes: vocabulary.minutes(in: line) ?? vocabulary.minutes(in: whole))
        case "market": return .market
        case "house": return .house
        case "journalPrivacy": return .journalPrivacy
        default:
            if let action = Action(rawValue: intent) { return .cannotAct(action) }
            if let page = Page(rawValue: intent) { return .page(page) }
            return nil
        }
    }

    /// Only these intents need entity names. The catalogue request contains the table and language.
    public func resolvingName(in question: String, language: GameLanguage,
                              using reader: CatalogueReader = .shared) async -> Self? {
        switch self {
        case .recipe(nil), .recipeIfNamed, .price(nil), .gifts(nil): break
        default: return self
        }
        let fallback: Self?
        if case .recipeIfNamed(let guide) = self {
            fallback = guide.map(Self.guide)
        } else {
            fallback = self
        }
        let line = QuestionWords(question)
        let rows: [(row: IndexName, english: IndexName?)]
        if let index = try? await reader.nameIndex(language: language.rawValue, publicGuide: true) {
            rows = index
        } else if !Task.isCancelled, language != .eng,
                  let english = try? await reader.nameIndex(language: "eng", publicGuide: true) {
            rows = english
        } else {
            return fallback
        }
        return matchingName(in: line, language: language, rows: rows) ?? fallback
    }

    func matchingName(in line: QuestionWords, language: GameLanguage,
                      rows: [(row: IndexName, english: IndexName?)]) -> Self? {
        var matches: [Range<Int>: [String: (title: String, slug: String?)]] = [:]
        for (row, english) in rows {
            switch self {
            case .recipe, .recipeIfNamed: guard row.id.hasPrefix("recipe.") else { continue }
            case .gifts: guard row.id.hasPrefix("neighbor.") else { continue }
            case .price: guard RecipeGuide.isPublicItemID(row.id) else { continue }
            default: continue
            }
            // Both the price and recipe pages accept the public English title as an alias.
            guard let title = english?.displayName ?? row.displayName else { continue }
            let entry = (title: title, slug: row.slug ?? english?.slug)
            for (name, code) in [(row.name, language.rawValue), (row.alt, language.rawValue),
                                 (english?.name, "eng"), (english?.alt, "eng")] {
                guard let name else { continue }
                let tokens = QuestionWords(name).tokens
                guard let last = tokens.last else { continue }
                let prefix = Array(tokens.dropLast())
                var forms = [tokens]
                for (ending, replacements) in Self.vocabulary(code)?.plurals ?? [:]
                    where last.count >= 4 && last.hasSuffix(ending) {
                    forms += replacements.map { prefix + [String(last.dropLast(ending.count)) + $0] }
                }
                for form in forms {
                    for range in line.ranges(of: form) {
                        matches[range, default: [:]][row.id] = entry
                    }
                }
            }
        }
        // Prefer a complete title over a name inside it. Disjoint titles and aliases shared
        // by different entries still compete, regardless of length.
        let maximal = matches.filter { range, _ in
            !matches.keys.contains { $0 != range && $0.lowerBound <= range.lowerBound && $0.upperBound >= range.upperBound }
        }
        let names = maximal.values.reduce(into: [String: (title: String, slug: String?)]()) { names, matches in
            names.merge(matches) { first, _ in first }
        }
        guard names.count == 1, let name = names.values.first else { return nil }
        switch self {
        case .recipe, .recipeIfNamed: return .recipe(NamedRecipe(title: name.title, slug: name.slug))
        case .price: return .price(name.title)
        case .gifts: return .gifts(name.title)
        default: return nil
        }
    }
}

private extension Set {
    var only: Element? { count == 1 ? first : nil }
}

/// Shared token and phrase matching for Ask and the Game guides search.
struct QuestionWords {
    let tokens: [String]

    init(_ text: String) {
        tokens = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split { !$0.isLetter && !$0.isNumber }.flatMap(Self.written)
    }

    /// Chinese, Japanese and Thai don't separate words, so each character stands alone and a phrase is a row of them.
    private static func written(_ word: Substring) -> [String] {
        var parts: [String] = []
        var joins = false
        for character in word {
            let alone = character.unicodeScalars.contains { scalar in
                switch scalar.value {
                case 0x0E00...0x0E7F, 0x3040...0x30FF, 0x3400...0x9FFF: return true
                default: return false
                }
            }
            if joins && !alone { parts[parts.count - 1].append(character) } else { parts.append(String(character)) }
            joins = !alone
        }
        return parts
    }

    private init(tokens: [String]) {
        self.tokens = tokens
    }

    func without(_ fillers: Set<String>) -> Self {
        Self(tokens: tokens.filter { !fillers.contains($0) })
    }

    static func sentences(_ text: String, without fillers: Set<String> = []) -> [(words: Self, isQuestion: Bool)] {
        var sentences: [(words: Self, isQuestion: Bool)] = []
        var rest = text[...]
        while !rest.isEmpty {
            let end = rest.firstIndex { ".!?。！？\n".contains($0) } ?? rest.endIndex
            let words = Self(String(rest[..<end])).without(fillers)
            if !words.tokens.isEmpty { sentences.append((words, end < rest.endIndex && "?？".contains(rest[end]))) }
            rest = end < rest.endIndex ? rest[rest.index(after: end)...] : ""
        }
        return sentences
    }

    func clauses(separators: [String]) -> [Self] {
        let boundaries = Set(separators.flatMap { ranges(of: Self($0).tokens).map(\.lowerBound) }).sorted()
        return zip([0] + boundaries.map { $0 + 1 }, boundaries + [tokens.count]).map { start, end in
            Self(tokens: Array(tokens[start..<end]))
        }
    }

    func opens(withAny phrases: [String]) -> Bool {
        phrases.contains { tokens.starts(with: Self($0).tokens) }
    }

    func ranges(of phrase: [String]) -> [Range<Int>] {
        guard !phrase.isEmpty, tokens.count >= phrase.count else { return [] }
        return (0...(tokens.count - phrase.count)).compactMap { start in
            let range = start..<(start + phrase.count)
            return tokens[range].elementsEqual(phrase) ? range : nil
        }
    }

    func matches(_ groups: [[String]], allowTypo: Bool) -> Bool {
        // At most one group may depend on a typo. All other evidence must be literal.
        let missing = groups.filter { group in !group.contains { has($0) } }
        return missing.isEmpty || (allowTypo && missing.count == 1 && missing[0].contains { has($0, allowTypo: true) })
    }

    func has(_ term: String, allowTypo: Bool = false) -> Bool {
        let phrase = Self(term).tokens
        if phrase.count == 1, term.hasPrefix("*") || term.hasSuffix("*") {
            // "suppe" also ends "Pilzsuppe" when it is listed as "*suppe".
            return tokens.contains { term.hasPrefix("*") ? $0.hasSuffix(phrase[0]) : $0.hasPrefix(phrase[0]) }
        }
        if !ranges(of: phrase).isEmpty { return true }
        guard allowTypo, phrase.count == 1, let word = phrase.first, word.count >= 7 else { return false }
        return tokens.contains { Self.oneEdit(Array(word), Array($0)) }
    }

    private static func oneEdit(_ first: [Character], _ second: [Character]) -> Bool {
        guard abs(first.count - second.count) <= 1 else { return false }
        let common = zip(first, second).prefix { $0.0 == $0.1 }.count
        if first.count == second.count {
            guard common < first.count else { return true }
            let tail = common + 1
            if first[tail...] == second[tail...] { return true }
            return tail < first.count && first[common] == second[tail] && first[tail] == second[common]
                && first.dropFirst(tail + 1).elementsEqual(second.dropFirst(tail + 1))
        }
        let longer = first.count > second.count ? first : second
        let shorter = first.count > second.count ? second : first
        return longer.dropFirst(common + 1).elementsEqual(shorter.dropFirst(common))
    }
}
