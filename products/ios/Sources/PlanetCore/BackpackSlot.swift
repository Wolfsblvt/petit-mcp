import CoreGraphics
import Foundation
import Vision

/// Compare the icon separately from its lower-right quantity. Neither the wallet nor nearby slots are input.
public struct BackpackSlot: Sendable {
    let sample: Data
    public let quantity: Int?
    let confident: Bool

    /// A quantity read clearly enough to use with a unique, player-taught icon match.
    public var automaticQuantity: Int? { confident ? quantity : nil }

    init(sample: Data, quantity: Int?, confident: Bool) {
        self.sample = sample
        self.quantity = quantity
        self.confident = confident
    }

    /// Keep a small colour sample only after the player associates this icon with an item.
    public static func read(_ image: CGImage, known: [BagCrop]? = nil) async throws -> Self? {
        let size = 12
        var pixels = [UInt8](repeating: 0, count: size * size * 4)
        try pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: size, height: size, bitsPerComponent: 8,
                                          bytesPerRow: size * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw CocoaError(.fileReadCorruptFile) }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        }
        var sample = Data()
        for row in 1...10 {
            for col in 1...10 where row < 7 || col < 6 {
                let start = (row * size + col) * 4
                sample.append(contentsOf: pixels[start..<(start + 3)])
            }
        }
        let icon = Self(sample: sample, quantity: nil, confident: false)
        if let known, icon.match(in: known) == nil { return nil }
        let w = CGFloat(image.width), h = CGFloat(image.height)
        guard let corner = image.cropping(to: CGRect(x: w * 0.53, y: h * 0.58, width: w * 0.47, height: h * 0.42)) else { return icon }
        let request = VNRecognizeTextRequest()
        request.usesLanguageCorrection = false
        request.recognitionLevel = .accurate
        do { try VNImageRequestHandler(cgImage: corner, options: [:]).perform([request]) }
        catch { return icon } // An unreadable corner still permits the player to enter a count.
        let results = (request.results ?? []).compactMap { $0.topCandidates(1).first }
        guard results.count == 1, let number = results.first, number.string.allSatisfy(\.isNumber),
              let units = Int(number.string), units > 0 else { return icon }
        return Self(sample: sample, quantity: units, confident: number.confidence >= 0.95)
    }

    private func resembles(_ row: BagCrop) -> Bool {
        guard let other = row.iconSample, other.count == sample.count, !sample.isEmpty else { return false }
        var total = 0
        for (lhs, rhs) in zip(sample, other) {
            let delta = abs(Int(lhs) - Int(rhs))
            // Thin stripes can be the only difference between items on a shared background.
            guard delta <= 32 else { return false }
            total += delta
        }
        return total <= 2 * sample.count
    }

    public func match(in bag: [BagCrop]) -> BagCrop? {
        let near = matchingCandidates(in: bag)
        return near.count == 1 ? near.first : nil
    }

    /// Include ambiguous taught icons in review and overlap detection even when their count is unreadable.
    public func matchingCandidates(in bag: [BagCrop]) -> [BagCrop] {
        bag.filter { resembles($0) }
    }

    /// Compare public catalogue artwork locally for review ordering. A feature-print distance
    /// is relative to the retrieved candidates; it cannot establish a game's exact item identity.
    public static func catalogueDistance(slot: CGImage, thumbnail: CGImage) async -> Float? {
        // The middle of the slot contains the artwork; the lower-right corner contains its quantity.
        let w = CGFloat(slot.width), h = CGFloat(slot.height)
        guard let artwork = slot.cropping(to: CGRect(x: w * 0.18, y: h * 0.12, width: w * 0.64, height: h * 0.58)) else { return nil }
        func printFor(_ image: CGImage) throws -> VNFeaturePrintObservation? {
            let request = VNGenerateImageFeaturePrintRequest()
            request.imageCropAndScaleOption = .scaleFit
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
            return request.results?.first as? VNFeaturePrintObservation
        }
        do {
            guard let source = try printFor(artwork), let candidate = try printFor(thumbnail) else { return nil }
            var distance: Float = 0
            try source.computeDistance(&distance, to: candidate)
            return distance.isFinite ? distance : nil
        } catch { return nil }
    }
}
