import Foundation

/// German display names for fictional entities bundled with the sample planet.
/// Real game entities continue to use their IDs and the public game-name tables.
public enum SampleNames {
    private static let translations: [GameLanguage: [String: String]] = [
        .deu: [
            "Orchard Friend": "Freundin vom Obstgarten",
            "Cove Friend": "Freund aus der Bucht",
            "Plum Lantern": "Pflaumenlaterne",
            "Sample Garden Loaf": "Gartenlaib",
            "Sample Wheat Crackers": "Weizenknusper",
            "Sample Garden": "Musterhain",
            "Sample Brook": "Musterbach",
            "Sample Hill": "Musterhügel",
            "Sample stall": "Musterstand"
        ]
    ]

    /// Returns a translated sample-only name, keeping all other labels unchanged.
    public static func display(_ english: String, language: GameLanguage) -> String {
        translations[language]?[english] ?? english
    }

    /// Matches either the source spelling or its translated sample spelling.
    public static func matches(_ query: String, english: String, language: GameLanguage) -> Bool {
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return false }
        return [english, display(english, language: language)].contains {
            $0.localizedCaseInsensitiveContains(key)
        }
    }
}
