import Foundation

/// App prose follows the language that iOS selected for this executable's bundle.
/// A separate GameLanguage preference controls the catalogue's names.
public enum PlayerLanguage {
    public static var identifier: String {
        Bundle.main.preferredLocalizations.first { $0 != "Base" }
            ?? Bundle.main.developmentLocalization ?? "en"
    }

    /// Keep the phone's regional conventions, calendar and time zone when its app language differs.
    public static var locale: Locale {
        let current = Locale.current
        let language = Locale.Language(identifier: identifier)
        guard current.language.languageCode != language.languageCode ||
              (language.script != nil && current.language.script != language.script) else { return current }
        var components = Locale.Components(locale: current)
        components.languageComponents.languageCode = language.languageCode
        components.languageComponents.script = language.script
        return Locale(components: components)
    }
}
