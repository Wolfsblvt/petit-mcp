import Foundation

/// Editorial instructions, the sample planet's names and the optional reminder and everyday-question vocabulary shipped with a language.
public enum PlayerLanguageText {
    struct Profile: Decodable, Sendable {
        let addressInstruction: String?
        let reminders: ReminderRequest.Phrases?
        /// The ways of asking an everyday question that the app answers on its own.
        let signposts: SproutSignpost.Phrases?
        /// The sample planet's made-up names, by their English spelling.
        let sampleNames: [String: String]?
    }

    public static func addressInstruction(for identifier: String) -> String? {
        guard let instruction = forLanguage(identifier)?.addressInstruction, !instruction.isEmpty else { return nil }
        return instruction
    }

    private static let texts: [String: Profile] = {
        var result: [String: Profile] = [:]
        for identifier in Bundle.module.localizations {
            guard let url = Bundle.module.url(forResource: "Language", withExtension: "json",
                                              subdirectory: nil, localization: identifier),
                  url.deletingLastPathComponent().lastPathComponent == "\(identifier).lproj",
                  let data = try? Data(contentsOf: url),
                  let text = try? JSONDecoder().decode(Profile.self, from: data) else { continue }
            result[identifier] = text
        }
        return result
    }()

    static func forLanguage(_ identifier: String) -> Profile? {
        let preferred = Locale.Language(identifier: identifier)
        if let exact = texts[identifier] { return exact }
        guard let selected = Bundle.preferredLocalizations(from: texts.keys.sorted(), forPreferences: [identifier]).first else { return nil }
        let candidate = Locale.Language(identifier: selected)
        guard candidate.languageCode == preferred.languageCode,
              selected == preferred.languageCode?.identifier || candidate.script == preferred.script else { return nil }
        return texts[selected]
    }
}
