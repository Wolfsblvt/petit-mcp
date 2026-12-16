import Foundation
import ImageIO
import Vision

/// A possible stack size, paired with the exact text the player must identify.
public struct ScreenshotCount: Equatable, Sendable {
    public let line: String
    public let quantity: Int

    static func candidate(_ text: String) -> Self? {
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // A bare number or a marked stack size. Fractions, balances and item names with digits stay ambiguous.
        let pattern = #"(?:^|\s)[xX×]\s*([0-9]+)$|^([0-9]+)$"#
        guard let range = line.range(of: pattern, options: .regularExpression),
              let digits = line[range].split(whereSeparator: { !$0.isNumber }).last,
              let quantity = Int(digits) else { return nil }
        return Self(line: line, quantity: quantity)
    }
}

/// Temporary suggestions for a player-selected screenshot. Only the player identifies the item.
public struct ScreenshotText: Sendable {
    private let lines: [String]
    public var counts: [ScreenshotCount] { lines.compactMap(ScreenshotCount.candidate) }

    /// Search one picture at a time so terms on unrelated screenshots cannot combine into a hit.
    public func matches(_ phrase: String) -> Bool {
        let terms = phrase.split(whereSeparator: \.isWhitespace)
        return !terms.isEmpty && terms.allSatisfy { term in
            lines.contains { $0.localizedStandardContains(String(term)) }
        }
    }

    public var names: [String] {
        var seen = Set<String>()
        return lines.compactMap(Self.name).filter { seen.insert($0).inserted }
    }

    /// Remove only an explicit stack suffix. A digit can be part of the name itself.
    static func name(_ line: String) -> String? {
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = text.replacingOccurrences(of: #"(?:^|\s)[xX×]\s*[0-9]+$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return title.contains(where: \.isLetter) ? title : nil
    }

    /// Reads only the supplied image. No image or transcript is persisted here.
    public static func read(_ data: Data) async throws -> Self {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = (properties?[kCGImagePropertyOrientation] as? UInt32)
            .flatMap(CGImagePropertyOrientation.init(rawValue:)) ?? .up
        func recognize(_ level: VNRequestTextRecognitionLevel) throws -> Self {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = level
            request.usesLanguageCorrection = false
            try VNImageRequestHandler(data: data, orientation: orientation, options: [:]).perform([request])
            return Self(lines: (request.results ?? []).compactMap { $0.topCandidates(1).first?.string })
        }
        do { return try recognize(.accurate) }
        catch {
            // Accurate recognition can fail on a valid image. Both paths produce suggestions for review.
            try Task.checkCancellation()
            return try recognize(.fast)
        }
    }
}
