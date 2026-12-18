import Foundation
import CoreGraphics
import ImageIO

/// The desktop bag curves inward. Find its paper edge independently for each row and require repeated icon circles.
/// Coordinates are normalized to the upright image, with origin at the upper left.
public enum BackpackGrid {
    public static func slots(in bytes: Data) async -> [CGRect] {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let image = orientedThumbnail(source, pixels: 1720) else { return [] }
        let w = image.width, h = image.height
        guard w > h else { return [] }
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = rgba.withUnsafeMutableBytes { pixels -> Bool in
            guard let context = CGContext(data: pixels.baseAddress, width: w, height: h,
                                          bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return [] }
        return locate(width: w, height: h) { x, y in
            let i = (y * w + x) * 4
            return max(abs(Int(rgba[i]) - 230), abs(Int(rgba[i + 1]) - 225), abs(Int(rgba[i + 2]) - 203))
        }
    }

    /// Decode at original resolution so a detected slot can be cropped upright for reading its small count.
    public static func uprightImage(in bytes: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let raw = properties?[kCGImagePropertyOrientation] as? UInt32 ?? 1
        let orientation = CGImagePropertyOrientation(rawValue: raw) ?? .up
        if orientation == .up { return CGImageSourceCreateImageAtIndex(source, 0, nil) }
        guard let width = properties?[kCGImagePropertyPixelWidth] as? Int,
              let height = properties?[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return orientedThumbnail(source, pixels: max(width, height))
    }

    private static func orientedThumbnail(_ source: CGImageSource, pixels: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels
        ] as CFDictionary)
    }

    static func locate(width: Int, height: Int, distanceFromPaper: (Int, Int) -> Int) -> [CGRect] {
        guard width > height, height >= 200 else { return [] }
        let scale = Double(height) / 1440
        let start = width - Int(905 * scale)
        var slots: [CGRect] = []
        var rows = 0
        for row in 0..<8 {
            let y = Int(Double(200 + row * 138) * scale)
            var run = 0
            var edge: Int?
            for x in start..<width {
                run = distanceFromPaper(x, y) < 7 ? run + 1 : 0
                if Double(run) >= 38 * scale { edge = x + 1 - run; break }
            }
            guard let edge, Double(width - edge) >= 700 * scale else { continue }
            var candidates: [(rect: CGRect, hits: Int)] = []
            for column in 0..<4 {
                let x = edge + Int(Double(115 + column * 139) * scale)
                var hits = 0
                for sample in 0..<24 {
                    let angle = Double(sample) * .pi / 12
                    let sx = x + Int(45 * scale * cos(angle))
                    let sy = y + Int(45 * scale * sin(angle))
                    if distanceFromPaper(sx, sy) > 26 { hits += 1 }
                }
                guard hits >= 11 else { continue }
                let rect = CGRect(x: (Double(x) - 65 * scale) / Double(width),
                                  y: (Double(y) - 65 * scale) / Double(height),
                                  width: 130 * scale / Double(width), height: 130.0 / 1440)
                candidates.append((rect, hits))
            }
            let strong = candidates.filter { $0.hits >= 12 }.count
            // Curved paper and lightly colored icons can hide one ring sample in an otherwise complete row.
            // Require three strong neighbors before checking the borderline slot's identity and count.
            if strong >= 3 { rows += 1 }
            slots.append(contentsOf: candidates.filter { $0.hits >= 12 || strong >= 3 }.map(\.rect))
        }
        return rows >= 2 ? slots : []
    }
}
