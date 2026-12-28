import Foundation
import PlanetCore

/// Render typed errors at the screen boundary. The fallback describes what the player was doing.
enum PlayerError {
    static func message(_ error: any Error, fallback: String.LocalizationValue) -> String {
        (error as? any PlayerFacingError)?.playerMessage ?? String(localized: fallback)
    }

    /// Keep a supplied explanation from an identified system or provider. Foundation's
    /// synthesized descriptions for unrecognized errors can contain domains and codes.
    static func externalDetail(_ error: any Error) -> String? {
        let detail = (error as? any LocalizedError)?.errorDescription
            ?? (error as NSError).userInfo[NSLocalizedDescriptionKey] as? String
        guard let detail, !detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return detail
    }
}
