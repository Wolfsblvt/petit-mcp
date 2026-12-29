import Foundation

/// Display names for the made-up Neighbors, dishes and places of the sample planet, from each language's `Language.json`.
/// Its Wheat has no catalogue ID, so the game's own word is there too. Other real things use the public game-name tables.
public enum SampleNames {
    // Every name on the screen asks here, so the files are read once.
    private static let translations = Dictionary(uniqueKeysWithValues: GameLanguage.allCases.map {
        ($0, PlayerLanguageText.forLanguage($0.languageTag)?.sampleNames ?? [:])
    })

    /// Returns a translated sample-only name, keeping all other labels unchanged.
    public static func display(_ english: String, language: GameLanguage) -> String {
        translated(english, language: language) ?? english
    }

    /// The translated sample name, or nothing when the label is not one of the sample's own.
    static func translated(_ english: String, language: GameLanguage) -> String? {
        translations[language]?[english]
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
