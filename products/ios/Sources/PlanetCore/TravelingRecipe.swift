import Foundation

/// A player's recipe variation. The card contains only the text chosen for the exchange.
public struct TravelingRecipe: Codable, Equatable, Identifiable, Sendable {
    public struct Version: Codable, Equatable, Identifiable, Sendable {
        public let id: UUID
        public let title: String
        public let ingredients: [String]
        public let note: String?
    }

    public enum Problem: Error { case invalidCard, chooseOneIngredient, tooLargeToShare }
    public private(set) var versions: [Version]
    public var current: Version { versions[versions.count - 1] }
    public var id: UUID { current.id }

    /// MCP card attachments accept up to the same 256 KiB used by the companion servers.
    public static let maximumShareFileBytes = 256 * 1024

    public init(title: String, ingredients: [String], note: String) throws {
        versions = [try Self.version(title: title, ingredients: ingredients, note: note)]
    }

    /// Keep a chosen ingredient in every other slot, including its written quantity.
    public func replacing(_ slot: Int, with ingredient: String, title: String, note: String) throws -> Self {
        guard current.ingredients.indices.contains(slot),
              ingredient.trimmingCharacters(in: .whitespacesAndNewlines) != current.ingredients[slot] else {
            throw Problem.chooseOneIngredient
        }
        var ingredients = current.ingredients
        ingredients[slot] = ingredient
        var copy = self
        copy.versions.append(try Self.version(title: title, ingredients: ingredients, note: note))
        return copy
    }

    /// An exchange may omit earlier versions. A new copy can still change one ingredient and travel.
    public func shared(includeEarlierVersions: Bool) -> Self {
        var copy = self
        if !includeEarlierVersions { copy.versions = [current] }
        return copy
    }

    public var readableCard: String {
        let entries = versions.map { version in
            ([version.title] + version.ingredients.map { "• " + $0 } + [version.note].compactMap { $0 })
                .joined(separator: "\n")
        }
        return (entries + [AdviceLanguage.player.core("Change one ingredient and pass it on.")]).joined(separator: "\n\n")
    }

    public func file() throws -> Data {
        try JSONEncoder().encode(self)
    }

    /// Keep native imports and saved pages free to retain larger histories; constrain only outgoing card files.
    public func fileForSharing() throws -> Data {
        let data = try file()
        guard data.count <= Self.maximumShareFileBytes else { throw Problem.tooLargeToShare }
        return data
    }

    public init(file: Data) throws {
        self = try JSONDecoder().decode(Self.self, from: file)
    }

    public func encode(to encoder: Encoder) throws {
        try Envelope(format: Self.format, versions: versions).encode(to: encoder)
    }

    public init(from decoder: Decoder) throws {
        let envelope = try Envelope(from: decoder)
        guard envelope.format == Self.format, !envelope.versions.isEmpty,
              Set(envelope.versions.map(\.id)).count == envelope.versions.count else { throw Problem.invalidCard }
        for entry in envelope.versions {
            let checked = try Self.version(title: entry.title, ingredients: entry.ingredients, note: entry.note ?? "", id: entry.id)
            guard checked == entry else { throw Problem.invalidCard }
        }
        for (earlier, next) in zip(envelope.versions, envelope.versions.dropFirst()) {
            guard earlier.ingredients.count == next.ingredients.count,
                  zip(earlier.ingredients, next.ingredients).filter({ $0.0 != $0.1 }).count == 1
            else { throw Problem.chooseOneIngredient }
        }
        versions = envelope.versions
    }

    private static let format = "planet-journal-traveling-recipe-1"

    private struct Envelope: Codable {
        let format: String
        let versions: [Version]
    }

    private static func version(title: String, ingredients: [String], note: String, id: UUID = UUID()) throws -> Version {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let ingredients = ingredients.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !ingredients.isEmpty, ingredients.allSatisfy({ !$0.isEmpty && !$0.contains(where: \.isNewline) })
        else { throw Problem.invalidCard }
        return Version(id: id, title: title, ingredients: ingredients, note: note.isEmpty ? nil : note)
    }
}
