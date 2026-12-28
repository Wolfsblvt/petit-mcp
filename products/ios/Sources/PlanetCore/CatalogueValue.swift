import Foundation

/// A public catalogue value read without a fixed schema, so an unexpected field shape stays visible as unclear
/// instead of failing the whole table. Only the questions that compare listed conditions or traits use it.
enum CatalogueValue: Decodable, Sendable, Equatable {
    case null
    case flag(Bool)
    case integer(Int)
    case number(Double)
    case text(String)
    case list([CatalogueValue])
    case fields([String: CatalogueValue])

    init(from decoder: Decoder) throws {
        let single = try decoder.singleValueContainer()
        if single.decodeNil() { self = .null }
        else if let value = try? single.decode(Bool.self) { self = .flag(value) }
        else if let value = try? single.decode(Int.self) { self = .integer(value) }
        else if let value = try? single.decode(Double.self) { self = .number(value) }
        else if let value = try? single.decode(String.self) { self = .text(value) }
        else if let value = try? single.decode([CatalogueValue].self) { self = .list(value) }
        else { self = .fields(try single.decode([String: CatalogueValue].self)) }
    }

    subscript(key: String) -> CatalogueValue? {
        if case .fields(let fields) = self { return fields[key] }
        return nil
    }

    var string: String? {
        if case .text(let value) = self { return value }
        return nil
    }

    var array: [CatalogueValue]? {
        if case .list(let value) = self { return value }
        return nil
    }

    var object: [String: CatalogueValue]? {
        if case .fields(let value) = self { return value }
        return nil
    }

    /// A public sell price can be a number or a value alongside the game's internal field.
    var listedPrice: Double? {
        switch self["value"] ?? self {
        case .integer(let value) where value >= 0: return Double(value)
        case .number(let value) where value.isFinite && value >= 0: return value
        default: return nil
        }
    }

    /// The English text of a localized name such as `{"eng": "Frost Trout"}`.
    var english: String? { self["eng"]?.string }
}
