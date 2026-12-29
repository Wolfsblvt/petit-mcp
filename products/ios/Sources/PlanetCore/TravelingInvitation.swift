import Foundation

/// A prompt and one optional answer, made portable without any link to either journal.
public struct TravelingInvitation: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case outing, decorating, scavengerHunt

        public var title: String {
            switch self {
            case .outing: "Outing"
            case .decorating: "Decorating prompt"
            case .scavengerHunt: "Scavenger hunt"
            }
        }

        public func title(copy: AdviceLanguage) -> String { copy.core(title) }
    }

    public enum Problem: Error { case invalidInvitation }
    public let kind: Kind
    public let title: String
    public let prompt: String
    public private(set) var reply: String?

    public init(kind: Kind, title: String, prompt: String, reply: String = "") throws {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let instructions = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let answer = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !instructions.isEmpty else { throw Problem.invalidInvitation }
        self.kind = kind
        self.title = name
        self.prompt = instructions
        self.reply = answer.isEmpty ? nil : answer
    }

    public func replying(_ words: String) throws -> Self {
        let card = try Self(kind: kind, title: title, prompt: prompt, reply: words)
        guard card.reply != nil else { throw Problem.invalidInvitation }
        return card
    }

    public func invitationOnly() -> Self {
        var copy = self
        copy.reply = nil
        return copy
    }

    public var readableCard: String {
        let invitation = "\(title)\n\(kind.title(copy: .player))\n\n\(prompt)"
        return invitation + (reply.map { "\n\n" + AdviceLanguage.player.core("A reply") + "\n" + $0 } ?? "")
    }

    public func file() throws -> Data { try JSONEncoder().encode(self) }

    public init(file: Data) throws {
        self = try JSONDecoder().decode(Self.self, from: file)
    }

    private struct Envelope: Codable {
        let format: String
        let kind: Kind
        let title: String
        let prompt: String
        let reply: String?
    }
    private static let format = "planet-journal-traveling-invitation-1"

    public func encode(to encoder: Encoder) throws {
        try Envelope(format: Self.format, kind: kind, title: title, prompt: prompt, reply: reply).encode(to: encoder)
    }

    public init(from decoder: Decoder) throws {
        let saved = try Envelope(from: decoder)
        guard saved.format == Self.format else { throw Problem.invalidInvitation }
        try self.init(kind: saved.kind, title: saved.title, prompt: saved.prompt, reply: saved.reply ?? "")
    }
}
