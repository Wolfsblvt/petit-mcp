import Foundation

/// Builds native answer text from one complete set of templates. A missing template
/// leaves the entire answer to the caller's original-wording fallback.
public final class PlayerPassage: @unchecked Sendable {
    private let identifier: String
    private let locale: Locale
    // A renderer may compose existing guide helpers across an async read. Only
    // the missing-template flag is mutable, and all access takes this lock.
    private let lock = NSLock()
    private var complete = true
    private static let missing = "\u{FFFF}"

    private init(identifier: String, locale: Locale) {
        self.identifier = identifier
        self.locale = locale
    }

    public static func render(_ body: (PlayerPassage) -> String) -> String? {
        render(identifier: PlayerLanguage.identifier, locale: PlayerLanguage.locale, body)
    }

    static func render(identifier: String, locale: Locale, _ body: (PlayerPassage) -> String) -> String? {
        let copy = Self(identifier: identifier, locale: locale)
        let text = body(copy)
        return copy.finish(text)
    }

    /// Share a passage with guide renderers that already take an AdviceLanguage.
    public static func answer(showPlayer: Bool, _ body: (AdviceLanguage) -> String)
        -> (text: String, display: String?) {
        let text = body(.tool)
        let display = showPlayer ? render { body(.passage($0)) } : nil
        return (text, display)
    }

    public static func begin() -> PlayerPassage {
        Self(identifier: PlayerLanguage.identifier, locale: PlayerLanguage.locale)
    }

    public func finish(_ text: String) -> String? {
        lock.withLock { complete ? text : nil }
    }

    var usesLocalizedProse: Bool { Locale.Language(identifier: identifier).languageCode?.identifier != "en" }

    /// Arguments are already selected evidence, not localization keys.
    public func message(_ source: String, _ arguments: [String], in bundle: Bundle) -> String {
        let language = Locale.Language(identifier: identifier).languageCode
        guard let template = language?.identifier == "en" ? source : localizedTemplate(source, in: bundle) else { return "" }
        let values: [any CVarArg] = arguments.map { $0 }
        return values.isEmpty ? template : String(format: template, arguments: values)
    }

    func countedMessage(_ source: String, _ arguments: [any CVarArg], in bundle: Bundle) -> String {
        guard let template = localizedTemplate(source, in: bundle) else { return "" }
        // The text's region can change its plural rules even when the device uses the same language.
        return String(format: template, locale: Locale(identifier: identifier), arguments: arguments)
    }

    private func localizedTemplate(_ source: String, in bundle: Bundle) -> String? {
        let language = Locale.Language(identifier: identifier).languageCode
        if let selected = Bundle.preferredLocalizations(from: bundle.localizations, forPreferences: [identifier]).first,
           Locale.Language(identifier: selected).languageCode == language,
           let path = bundle.path(forResource: selected, ofType: "lproj"),
           let strings = Bundle(path: path) {
            let template = strings.localizedString(forKey: source, value: Self.missing, table: nil)
            if template != Self.missing { return template }
        }
        lock.withLock { complete = false }
        return nil
    }

    public func date(_ date: Date) -> String {
        date.formatted(.dateTime.year().month().day().hour().minute().locale(locale))
    }

    public func number(_ number: Int) -> String {
        number.formatted(.number.locale(locale))
    }

    func core(_ source: String, _ arguments: String...) -> String {
        message(source, arguments, in: .module)
    }

    /// The number comes first, as in `AdviceLanguage.coreCount`.
    func coreCount(_ source: String, _ count: Int, _ arguments: String...) -> String {
        countedMessage(source, count, arguments, in: .module)
    }
}
