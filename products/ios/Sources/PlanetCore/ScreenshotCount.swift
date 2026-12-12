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

    /// Reads only the supplied image. No image, OCR transcript or count is persisted here.
    public static func read(_ data: Data) async throws -> [Self] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = (properties?[kCGImagePropertyOrientation] as? UInt32)
            .flatMap(CGImagePropertyOrientation.init(rawValue:)) ?? .up
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(data: data, orientation: orientation, options: [:]).perform([request])
        return (request.results ?? []).compactMap { $0.topCandidates(1).first.flatMap { candidate($0.string) } }
    }
}
