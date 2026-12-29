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
        // English has player wording of its own. The source is readable English, so a missing entry is no gap.
        guard let template = language?.identifier == "en" ? storedTemplate(source, in: bundle) ?? source
            : localizedTemplate(source, in: bundle) else { return "" }
        let shown = AssistantReference.hide(in: source, arguments).endingOnce(in: template)
        let values: [any CVarArg] = shown.map { $0 }
        return values.isEmpty ? template : AssistantReference.clean(String(format: template, arguments: values))
    }

    func countedMessage(_ source: String, _ count: Int, _ arguments: [String], in bundle: Bundle) -> String {
        guard let template = localizedTemplate(source, in: bundle) else { return "" }
        let values = [Int64(count) as any CVarArg] + AssistantReference.hide(in: source, arguments, first: 2).map { $0 as any CVarArg }
        // The text's region can change its plural rules even when the device uses the same language.
        return AssistantReference.clean(String(format: template, locale: Locale(identifier: identifier), arguments: values))
    }

    private func localizedTemplate(_ source: String, in bundle: Bundle) -> String? {
        if let template = storedTemplate(source, in: bundle) { return template }
        lock.withLock { complete = false }
        return nil
    }

    private func storedTemplate(_ source: String, in bundle: Bundle) -> String? {
        let language = Locale.Language(identifier: identifier).languageCode
        if let selected = Bundle.preferredLocalizations(from: bundle.localizations, forPreferences: [identifier]).first,
           Locale.Language(identifier: selected).languageCode == language,
           let path = bundle.path(forResource: selected, ofType: "lproj"),
           let strings = Bundle(path: path) {
            let template = strings.localizedString(forKey: source, value: Self.missing, table: nil)
            if template != Self.missing { return template }
        }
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

extension Array where Element == String {
    /// A German date such as "31. Dez." brings its own dot. A sentence that ends there keeps only one.
    func endingOnce(in template: String) -> [String] {
        guard contains(where: { $0.hasSuffix(".") }) else { return self }
        var result = self
        var next = 1
        for match in template.matches(of: #/%(?:([0-9]+)\$)?@(\.)?/#) {
            let index = (match.output.1.flatMap { Int($0) } ?? next) - 1
            next += 1
            if match.output.2 != nil, result.indices.contains(index), result[index].hasSuffix(".") { result[index].removeLast() }
        }
        return result
    }
}

/// Templates put a locator for the assistant, such as an item or goal ID, in square brackets after a name.
/// Players read the name, so their copy leaves the bracket out in every language.
enum AssistantReference {
    private static let hidden = "\u{FFFE}"

    /// Mark the bracketed arguments of the source template.
    /// - Parameter first: The position of the first text argument. A counted template starts with its number.
    static func hide(in source: String, _ arguments: [String], first: Int = 1) -> [String] {
        guard source.contains("[%") else { return arguments }
        var result = arguments
        var next = 1
        for match in source.matches(of: #/(\[)?%(?:([0-9]+)\$)?(?:@|lld)(\])?/#) {
            let position = match.output.2.flatMap { Int($0) } ?? next
            next += 1
            let index = position - first
            if match.output.1 != nil, match.output.3 != nil, result.indices.contains(index) { result[index] = hidden }
        }
        return result
    }

    static func clean(_ text: String) -> String {
        text.contains(hidden) ? text.replacingOccurrences(of: " [" + hidden + "]", with: "") : text
    }
}
