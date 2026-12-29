import Foundation

/// Selects prose at the native display boundary. Game names have their own language.
public enum AdviceLanguage: Sendable {
    case tool
    case player

    public var usesLocalizedProse: Bool {
        self == .player && Locale.Language(identifier: PlayerLanguage.identifier).languageCode?.identifier != "en"
    }

    /// Substitute evidence after the lookup, so names, quotes and codes cannot become format strings.
    public func message(_ source: String, _ arguments: [any CustomStringConvertible], in bundle: Bundle) -> String {
        let template = self == .player ? bundle.localizedString(forKey: source, value: nil, table: nil) : source
        let values: [any CVarArg] = arguments.map { $0.description }
        return values.isEmpty ? template : String(format: template, arguments: values)
    }

    public func names(_ names: [String]) -> String {
        if usesLocalizedProse {
            return names.formatted(.list(type: .and).locale(PlayerLanguage.locale))
        }
        return names.joined(separator: ", ")
    }

    /// Tool timestamps are stable; player timestamps use the active language and device region.
    public func stamp(_ date: Date) -> String {
        guard self == .player else { return date.ISO8601Format() }
        return date.formatted(.dateTime.year().month().day().hour().minute().locale(PlayerLanguage.locale))
    }

    /// Format a count for the player while keeping machine-facing numbers stable.
    public func number(_ count: Int) -> String {
        self == .player ? count.formatted(.number.locale(PlayerLanguage.locale)) : String(count)
    }

    /// Localize a published game-clock value for display while preserving the original tool value.
    public func publishedTime(_ source: String) -> String {
        usesLocalizedProse ? PlayerLanguage.publishedTime(source) : source
    }
}

extension AdviceLanguage {
    func core(_ source: String, _ arguments: any CustomStringConvertible...) -> String {
        message(source, arguments, in: .module)
    }
}
