import Foundation

/// Catalogue sale terms for one successful dish. A missing proficiency report leaves a range.
struct DishSale: Sendable {
    var fixed: Double?
    var bonus: Double?
    var possibleBonus: ClosedRange<Double>?

    func estimate(raw: Double?) -> ClosedRange<Double>? {
        if let fixed { return fixed...fixed }
        guard let raw, let bounds = bonus.map({ $0...$0 }) ?? possibleBonus else { return nil }
        return (raw * (1 + bounds.lowerBound / 100))...(raw * (1 + bounds.upperBound / 100))
    }

    static func payOrder(_ left: ClosedRange<Double>?, _ right: ClosedRange<Double>?) -> Bool? {
        if left == right { return nil }
        guard let left else { return false }
        guard let right else { return true }
        return (left.lowerBound, left.upperBound) > (right.lowerBound, right.upperBound)
    }

    func line(normalRaw: Double?, sellRaw: Double?, currency: String, stacks: String? = nil,
              language: AdviceLanguage = .tool) -> String {
        func number(_ value: Double) -> String {
            let style = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...2))
            return value.formatted(language == .player ? style.locale(PlayerLanguage.locale) : style)
        }
        func amount(_ bounds: ClosedRange<Double>, signed: Bool = false) -> String {
            func format(_ value: Double) -> String {
                (signed && value > 0 ? "+" : "") + number(value)
            }
            let low = format(bounds.lowerBound), high = format(bounds.upperBound)
            return (low == high ? low : low + (signed ? " to " : "–") + high) + " " + currency
        }

        var parts = [sellRaw.map { language.core("Raw · %@ %@", number($0), currency) + (stacks.map { " (\($0))" } ?? "") } ?? language.core("Raw value unknown")]
        if let normalRaw, let sellRaw, normalRaw != sellRaw {
            parts.append(language.core("Normal ingredient value · %@ %@", number(normalRaw), currency))
        }
        if let fixed {
            parts.append(language.core("Fixed · %@ %@ if a Miracle Feast appears", number(fixed), currency))
        } else if let cooked = estimate(raw: normalRaw) {
            parts.append(language.core("Cooked ≈ %@", amount(cooked)))
            if let sellRaw {
                parts.append(language.core("Difference ≈ %@", amount((cooked.lowerBound - sellRaw)...(cooked.upperBound - sellRaw), signed: true)))
            }
        } else {
            parts.append(language.core("Cooked value unknown"))
        }
        if fixed == nil {
            if let bonus { parts.append(language.core("Reported proficiency +%@%%", number(bonus))) }
            else { parts.append(language.core("Proficiency bonus unknown")) }
        }
        return parts.joined(separator: " · ")
    }
}
