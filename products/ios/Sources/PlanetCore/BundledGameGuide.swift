import Foundation

/// The phone and Python MCP package ship the same local game guides and citations.
enum BundledGameGuide {
    private struct Guide: Decodable {
        struct Answer: Decodable { let title, text: String }
        let answers: [String: Answer]
        let sources: [CatalogueReader.GuidePassage.Source]
    }

    static func passage(_ identifier: String, language: GameLanguage) -> CatalogueReader.GuidePassage? {
        guard let url = Bundle.module.url(forResource: "\(identifier)-guide", withExtension: "json"),
              let data = try? Data(contentsOf: url), let guide = try? JSONDecoder().decode(Guide.self, from: data),
              let answer = guide.answers[language.rawValue] else { return nil }
        return .init(title: answer.title, text: answer.text, path: "/guides/\(identifier)", bundledSources: guide.sources)
    }
}
