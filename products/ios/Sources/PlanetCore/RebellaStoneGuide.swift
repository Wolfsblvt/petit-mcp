import Foundation

/// The phone and Python MCP package ship the same guide and citations.
enum RebellaStoneGuide {
    private struct Guide: Decodable {
        struct Answer: Decodable { let title, text: String }
        let answers: [String: Answer]
        let sources: [CatalogueReader.GuidePassage.Source]
    }

    private static let guide: Guide? = {
        guard let url = Bundle.module.url(forResource: "rebella-stone-guide", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Guide.self, from: data)
    }()

    static func passage(language: GameLanguage) -> CatalogueReader.GuidePassage? {
        guard let guide, let answer = guide.answers[language.rawValue] else { return nil }
        return .init(title: answer.title, text: answer.text, bundledSources: guide.sources)
    }
}
