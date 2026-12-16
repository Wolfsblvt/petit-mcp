import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Two deliberately selected images and their captions. The file has no source journal references.
public struct TravelingPostcard: Sendable {
    public struct Side: Codable, Sendable {
        public let picture: Data
        public let caption: String

        init(image: CGImage, caption: String) throws {
            let bytes = NSMutableData()
            guard let writer = CGImageDestinationCreateWithData(bytes as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
                throw MemoryBook.Problem.unreadableImage
            }
            CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality as String: 0.88] as CFDictionary)
            guard CGImageDestinationFinalize(writer) else { throw MemoryBook.Problem.unreadableImage }
            picture = bytes as Data
            self.caption = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        init(bytes: Data, caption: String) throws {
            try self.init(image: MemoryBook.preview(bytes, pixels: 1200), caption: caption)
        }
    }

    /// Keep captions in the page index and the images in the existing original store.
    public struct Captions: Codable, Equatable, Sendable {
        public let front: String
        public let reply: String?

        var readableCard: String {
            let message = front.isEmpty ? "A postcard for you" : front
            return message + (reply.map { "\n\nPicture reply" + ($0.isEmpty ? "" : "\n" + $0) } ?? "")
        }
    }

    public let front: Side
    public let reply: Side?
    public var captions: Captions { Captions(front: front.caption, reply: reply?.caption) }
    public var readableCard: String { captions.readableCard }

    public init(image: CGImage, caption: String) throws {
        try self.init(front: Side(image: image, caption: caption), reply: nil)
    }

    init(front: Side, reply: Side?) {
        self.front = front
        self.reply = reply
    }

    public func replying(image: CGImage, caption: String) throws -> Self {
        try Self(front: front, reply: Side(image: image, caption: caption))
    }

    public func frontOnly() -> Self { Self(front: front, reply: nil) }

    public init(file: Data) throws {
        guard file.count <= Self.maximumFileBytes else { throw Problem.invalidCard }
        let saved = try JSONDecoder().decode(Envelope.self, from: file)
        guard saved.format == Self.format else { throw Problem.invalidCard }
        front = try Side(bytes: saved.front.picture, caption: saved.front.caption)
        reply = try saved.reply.map { try Side(bytes: $0.picture, caption: $0.caption) }
    }

    public func file() throws -> Data {
        let data = try JSONEncoder().encode(Envelope(format: Self.format, front: front, reply: reply))
        guard data.count <= Self.maximumFileBytes else { throw Problem.invalidCard }
        return data
    }

    public enum Problem: Error { case invalidCard }
    private static let format = "planet-journal-traveling-postcard-1"
    private static let maximumFileBytes = 12 * 1024 * 1024
    private struct Envelope: Codable {
        let format: String
        let front: Side
        let reply: Side?
    }
}
