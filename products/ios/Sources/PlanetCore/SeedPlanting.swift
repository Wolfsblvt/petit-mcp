import Foundation

/// Planting targets reduced by the seeds a player actually counted. A crop with no counted stack stays unknown.
public struct SeedPlanting: Sendable, Equatable {
    public struct Row: Sendable, Equatable {
        public let crop: String
        public let target: Int
        public let counted: Int?

        /// Nil while the stack has not been checked, so an unchecked stack is never read as empty.
        public var toBuy: Int? { counted.map { max(0, target - $0) } }
    }

    public enum Problem: Error, Equatable, LocalizedError {
        case emptyName, repeatedTarget, repeatedCount

        public var errorDescription: String? {
            switch self {
            case .emptyName: "Name each crop to plant."
            case .repeatedTarget: "Combine planting targets that use the same crop name."
            case .repeatedCount: "Give one checked count for each named crop."
            }
        }
    }

    public static let coverage = "Only counts reported for this plan reduce the order. The shopping estimate covers known shortages. Check uncounted seeds before buying. The plan does not consume stock or save counts."

    public let rows: [Row]

    /// Names compare like catalogue names, so letter case and apostrophe style do not split one crop in two.
    public init(targets: [String: Int], counts: [String: Int]) throws {
        var counted: [String: Int] = [:]
        for (name, quantity) in counts {
            let key = RecipeGuide.catalogueNameKey(name)
            guard !key.isEmpty, counted.updateValue(quantity, forKey: key) == nil else { throw Problem.repeatedCount }
        }
        var seen = Set<String>()
        var rows: [Row] = []
        for (name, target) in targets.sorted(by: { $0.key < $1.key }) {
            let key = RecipeGuide.catalogueNameKey(name)
            guard !key.isEmpty else { throw Problem.emptyName }
            guard seen.insert(key).inserted else { throw Problem.repeatedTarget }
            rows.append(Row(crop: name, target: target, counted: counted[key]))
        }
        self.rows = rows
    }

    /// Seeds still to buy, by the crop name the player used.
    public var purchases: [String: Int] {
        var order: [String: Int] = [:]
        for row in rows {
            if let buy = row.toBuy, buy > 0 { order[row.crop] = buy }
        }
        return order
    }

    public var lines: [String] { lines(copy: .tool) }

    public func lines(copy: AdviceLanguage) -> [String] {
        rows.map { row in
            let counted = row.counted.map { copy.core("counted %@", copy.number($0)) } ?? copy.core("not counted")
            let buy = row.toBuy.map { $0 > 0 ? copy.core("buy %@", copy.number($0)) : copy.core("nothing to buy") }
                ?? copy.core("check before buying")
            return copy.core("%@ · target %@ · %@ · %@", row.crop, copy.number(row.target), counted, buy)
        }
    }

    public static func coverage(copy: AdviceLanguage) -> String { copy.core(coverage) }
}
