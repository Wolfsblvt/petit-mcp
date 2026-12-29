import Foundation

/// A read-only answer or guide selected on-device. Only the guide case carries a public search request.
public enum SproutSignpost: Equatable, Sendable {
    case recipe(String)
    case price(String)
    case gifts(String)
    case catchNow(habitat: String?)
    case leaving(CreatureGuide.Season?)
    case firstMove(minutes: Int?)
    case market
    case house
    case journalPrivacy
    case cannotWater
    case guide(GameGuideSearch)

    private struct Phrases: Decodable, Sendable {
        let recipe, price, gifts, catchNow, leaving, firstMove, market, house, journalPrivacy, cannotWater: [String]
        let articles, notNames: [String]
        let habitats, seasons: [String: String]

        func read(_ line: String) -> SproutSignpost? {
            if match(journalPrivacy, line) != nil { return .journalPrivacy }
            if match(cannotWater, line) != nil { return .cannotWater }
            if match(house, line) != nil { return .house }
            if let value = match(leaving, line) {
                return .leaving(seasons[value].flatMap(CreatureGuide.Season.init(rawValue:)))
            }
            if let value = match(catchNow, line) { return .catchNow(habitat: habitats[value]) }
            if let value = match(firstMove, line) {
                return .firstMove(minutes: Int(value).flatMap { (1...600).contains($0) ? $0 : nil })
            }
            if match(market, line) != nil { return .market }
            if let value = match(price, line).flatMap(name) { return .price(value) }
            if let value = match(gifts, line).flatMap(name) { return .gifts(value) }
            if let value = match(recipe, line).flatMap(name) { return .recipe(value) }
            return nil
        }

        private func match(_ patterns: [String], _ line: String) -> String? {
            let whole = NSRange(line.startIndex..., in: line)
            for pattern in patterns {
                guard let regex = try? NSRegularExpression(pattern: pattern),
                      let match = regex.firstMatch(in: line, range: whole), match.range == whole else { continue }
                guard let range = Range(match.range(withName: "value"), in: line) else { return "" }
                return String(line[range])
            }
            return nil
        }

        private func name(_ value: String) -> String? {
            var name = value.replacingOccurrences(of: #"^[0-9]+ "#, with: "", options: .regularExpression)
            while let article = articles.first(where: { name.hasPrefix($0) }) { name.removeFirst(article.count) }
            guard (2...60).contains(name.count), name.split(separator: " ").count <= 6,
                  name.rangeOfCharacter(from: .decimalDigits) == nil,
                  !notNames.contains(name), !articles.contains(name + " ") else { return nil }
            return name
        }
    }

    private static let phrases: [String: Phrases] = {
        guard let url = Bundle.module.url(forResource: "sprout-questions", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: Phrases].self, from: data)) ?? [:]
    }()

    /// Read everyday questions locally, and reuse the Game guides vocabulary for how-to questions.
    public init?(_ question: String, language: GameLanguage) {
        let line = question.lowercased().replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: #"^\s*(?:(?:hey|hi|hallo|hello)\s+)?sprout[ ,:!]+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[?!.,;:“”„"]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return nil }
        if let local = Self.phrases[language.rawValue]?.read(line) ?? Self.phrases["eng"]?.read(line) {
            self = local
        } else if let guide = GameGuideSearch(line, language: language) ?? GameGuideSearch(line, language: .eng) {
            self = .guide(guide)
        } else {
            return nil
        }
    }
}
