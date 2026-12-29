import Foundation

/// A public guide search selected on-device from the app language's bundled vocabulary.
/// The typed question is never retained in this request.
public struct GameGuideSearch: Equatable, Sendable {
    struct Topic: Decodable, Equatable, Sendable {
        let aliases: [String]
        let query: String?
        let english: String
        let chapter: Bool?
        /// The chapter that continues this one, such as reeling in after fishing.
        let then: Chapter?
    }

    struct Chapter: Decodable, Equatable, Sendable {
        let query: String?
        let english: String
    }

    private struct Vocabulary: Decodable {
        // English has no examples of its own: its list only adds everyday words to the ordinary search.
        let examples: [String]?
        let topics: [Topic]
        // Some writing systems do not reliably put spaces between words.
        let unsegmented: Bool?
    }

    private static let vocabularies: [String: Vocabulary] = {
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
        let words = Self.searchKey(question, unsegmented: vocabulary.unsegmented == true)
        // Earlier topics take precedence when a question mentions several mechanics.
        guard let topic = vocabulary.topics.first(where: { topic in
            topic.aliases.contains { words.contains(Self.searchKey($0, unsegmented: vocabulary.unsegmented == true)) }
        }) else { return nil }
        self.language = language
        self.topic = topic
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
