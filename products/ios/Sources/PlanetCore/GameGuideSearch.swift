import Foundation

/// A public guide search selected on-device from the app language's bundled vocabulary.
/// The typed question is never retained in this request.
public struct GameGuideSearch: Equatable, Sendable {
    struct Topic: Decodable, Equatable, Sendable {
        let aliases: [String]
        let query: String?
        let english: String
        let chapter: Bool?
        /// A few words that name the topic when Ask offers several.
        let title: String?
        /// Each group supplies one required part of an everyday how-to question.
        let rules: [[[String]]]?
        let action: SproutSignpost.Action?
        let toolLookup: Bool?
        /// A short, bundled guide when the public catalogue does not own this game interaction.
        let localGuide: String?
        /// The chapter that continues this one, such as reeling in after fishing.
        let then: Chapter?
    }

    struct Chapter: Decodable, Equatable, Sendable {
        let query: String?
        let english: String
    }

    struct Vocabulary: Decodable, Sendable {
        let examples: [String]?
        let topics: [Topic]
        let ask: SproutSignpost.Vocabulary?
        // Some writing systems do not reliably put spaces between words.
        let unsegmented: Bool?
    }

    static let vocabularies: [String: Vocabulary] = {
        guard let url = Bundle.module.url(forResource: "game-guide-topics", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: Vocabulary].self, from: data)) ?? [:]
    }()

    let language: GameLanguage
    let topic: Topic

    /// Examples double as search inputs. Languages without a vocabulary use the existing English search.
    public static func examples(for language: GameLanguage) -> [String]? {
        vocabularies[language.rawValue]?.examples
    }

    public init?(_ question: String, language: GameLanguage) {
        guard let vocabulary = Self.vocabularies[language.rawValue] else { return nil }
        let line = QuestionWords(question)
        if case .match(let search) = Self.askMatch(line, languages: [language], allowTypo: false) {
            self = search
            return
        }
        // Retain broad keyword browsing for the Game guides search field.
        guard let topic = Self.browse(question, topics: vocabulary.topics,
                                      unsegmented: vocabulary.unsegmented == true) else { return nil }
        self.language = language
        self.topic = topic
    }

    /// Keep the existing guide search tool's chapter selection separate from Ask and the guide page.
    static func toolTopic(_ question: String) -> Self? {
        let topics = vocabularies[GameLanguage.eng.rawValue]?.topics.filter { $0.toolLookup == true && $0.localGuide == nil } ?? []
        return browse(question, topics: topics, unsegmented: false).map { Self(language: .eng, topic: $0) }
    }

    /// Match a bundled guide before any public search or query truncation.
    public static func bundledGuide(_ query: String, language: GameLanguage = .eng) -> CatalogueReader.GuidePassage? {
        let question = QuestionWords(query)
        for candidate in [GameLanguage.eng, .deu] {
            guard let topic = localTopic(question, language: candidate), let identifier = topic.localGuide else { continue }
            return BundledGameGuide.passage(identifier, language: language == .deu ? .deu : candidate)
        }
        return nil
    }

    private static func localTopic(_ question: QuestionWords, language: GameLanguage) -> Topic? {
        vocabularies[language.rawValue]?.topics.first { topic in
            topic.localGuide != nil && (topic.aliases.contains { question.has($0) } ||
                (topic.rules ?? []).contains { question.matches($0, allowTypo: false) })
        }
    }

    private static func browse(_ query: String, topics: [Topic], unsegmented: Bool) -> Topic? {
        let words = searchKey(query, unsegmented: unsegmented)
        return topics.first { topic in
            topic.aliases.contains { words.contains(searchKey($0, unsegmented: unsegmented)) }
        }
    }

    private init(language: GameLanguage, topic: Topic) {
        self.language = language
        self.topic = topic
    }

    enum Match {
        case none, ambiguous, match(GameGuideSearch)
    }

    static func askMatch(_ line: QuestionWords, languages: [GameLanguage], allowTypo: Bool) -> Match {
        for language in languages {
            if let topic = localTopic(line, language: language) {
                return .match(Self(language: language, topic: topic))
            }
        }
        var best = 0
        var matches: [GameGuideSearch] = []
        for language in languages {
            for topic in vocabularies[language.rawValue]?.topics ?? [] {
                let rank = (topic.rules ?? []).filter { line.matches($0, allowTypo: allowTypo) }
                    .map { $0.count + 1 }.max() ?? (topic.aliases.contains { QuestionWords($0).tokens == line.tokens } ? 1 : 0)
                guard rank > 0, rank >= best else { continue }
                if rank > best { matches.removeAll(); best = rank }
                if !matches.contains(where: { $0.topic.english == topic.english }) {
                    matches.append(GameGuideSearch(language: language, topic: topic))
                }
            }
        }
        if matches.count > 1 { return .ambiguous }
        return matches.first.map(Match.match) ?? .none
    }

    /// Topics a question may be about, the best supported first. A single search word counts here.
    static func near(_ line: QuestionWords, languages: [GameLanguage]) -> [GameGuideSearch] {
        var found: [(search: GameGuideSearch, rank: Int)] = []
        for language in languages {
            for topic in vocabularies[language.rawValue]?.topics ?? [] {
                let rank = (topic.rules ?? []).filter { line.matches($0, allowTypo: true) }.map { $0.count + 1 }.max()
                    ?? (topic.aliases.contains { line.has($0, allowTypo: true) } ? 1 : 0)
                if rank > 0 { found.append((GameGuideSearch(language: language, topic: topic), rank)) }
            }
        }
        let ranks = Set(found.map { $0.rank }).sorted(by: >)
        return ranks.flatMap { rank in found.filter { $0.rank == rank }.map { $0.search.preferring(languages) } }
    }

    /// An English word may lead to a topic that also has a title in the player's language.
    private func preferring(_ languages: [GameLanguage]) -> Self {
        for language in languages {
            if let own = Self.vocabularies[language.rawValue]?.topics.first(where: { $0.english == topic.english }) {
                return Self(language: language, topic: own)
            }
        }
        return self
    }

    public var title: String { topic.title ?? topic.english }

    /// Instructions for the player after Ask declines to act in the game.
    public static func help(for action: SproutSignpost.Action, language: GameLanguage) -> Self? {
        for language in [language, .eng] {
            if let topic = vocabularies[language.rawValue]?.topics.first(where: { $0.action == action }) {
                return Self(language: language, topic: topic)
            }
        }
        return nil
    }

    private static func searchKey(_ text: String, unsegmented: Bool) -> String {
        let words = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split { !$0.isLetter }
        return unsegmented ? words.joined() : " " + words.joined(separator: " ") + " "
    }

    /// Each set comes from one language of the source, including explicit English fallback.
    public struct Result: Sendable {
        public let passages: [CatalogueReader.GuidePassage]
        public let language: GameLanguage
    }
}
