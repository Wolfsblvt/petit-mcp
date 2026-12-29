import Foundation

/// Selects prose at the native display boundary. Game names have their own language.
public enum AdviceLanguage: Sendable, Equatable {
    case tool
    case player
    case passage(PlayerPassage)

    /// Compare the intended audience. Passage lookup uses the same player-facing
    /// choices as the existing player renderer.
    public static func == (left: Self, right: Self) -> Bool { left.isTool == right.isTool }

    public var usesLocalizedProse: Bool {
        switch self {
        case .tool: false
        case .player: Locale.Language(identifier: PlayerLanguage.identifier).languageCode?.identifier != "en"
        case .passage(let passage): passage.usesLocalizedProse
        }
    }

    public var isTool: Bool {
        if case .tool = self { return true }
        return false
    }

    /// Substitute evidence after the lookup, so names, quotes and codes cannot become format strings.
    public func message(_ source: String, _ arguments: [any CustomStringConvertible], in bundle: Bundle) -> String {
        if case .passage(let passage) = self {
            return passage.message(source, arguments.map(\.description), in: bundle)
        }
        let template = isTool ? source : bundle.localizedString(forKey: source, value: nil, table: nil)
        let texts = arguments.map(\.description)
        let shown = isTool ? texts : AssistantReference.hide(in: source, texts).endingOnce(in: template)
        let values: [any CVarArg] = shown.map { $0 }
        guard !values.isEmpty else { return template }
        let text = String(format: template, arguments: values)
        return isTool ? text : AssistantReference.clean(text)
    }

    /// The first argument selects a Foundation plural form. The source and optional singular
    /// are also the stable English formats used for tool output and direct-display fallback.
    public func countedMessage(_ source: String, _ count: Int, _ arguments: [any CustomStringConvertible],
                               one: String?, in bundle: Bundle) -> String {
        let texts = arguments.map(\.description)
        if case .passage(let passage) = self {
            return passage.countedMessage(source, count, texts, in: bundle)
        }
        if !isTool {
            let passage = PlayerPassage.begin()
            let text = passage.countedMessage(source, count, texts, in: bundle)
            if let text = passage.finish(text) { return text }
        }
        let values = [Int64(count) as any CVarArg] + texts.map { $0 as any CVarArg }
        return String(format: count == 1 ? one ?? source : source, arguments: values)
    }

    public func names(_ names: [String]) -> String {
        if usesLocalizedProse {
            return names.formatted(.list(type: .and).locale(PlayerLanguage.locale))
        }
        return names.joined(separator: ", ")
    }

    /// Tool timestamps are stable; player timestamps use the active language and device region.
    public func stamp(_ date: Date) -> String {
        if case .passage(let passage) = self { return passage.date(date) }
        guard !isTool else { return date.ISO8601Format() }
        return date.formatted(.dateTime.year().month().day().hour().minute().locale(PlayerLanguage.locale))
    }

    /// Format a count for the player while keeping machine-facing numbers stable.
    public func number(_ count: Int) -> String {
        if case .passage(let passage) = self { return passage.number(count) }
        return isTool ? String(count) : count.formatted(.number.locale(PlayerLanguage.locale))
    }

    /// Localize a published game-clock value for display while preserving the original tool value.
    public func publishedTime(_ source: String) -> String {
        isTool ? source : PlayerLanguage.publishedTime(source)
    }
}

extension AdviceLanguage {
    func core(_ source: String, _ arguments: any CustomStringConvertible...) -> String {
        message(source, arguments, in: .module)
    }

    func coreCount(_ source: String, _ count: Int, _ arguments: any CustomStringConvertible...,
                   one: String? = nil) -> String {
        countedMessage(source, count, arguments, one: one, in: .module)
    }
}
