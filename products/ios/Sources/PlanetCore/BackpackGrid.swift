import Foundation
import CoreGraphics
import ImageIO

/// The desktop bag curves inward. Find its paper edge independently for each row and require repeated icon circles.
/// Coordinates are normalized to the upright image, with origin at the upper left.
public enum BackpackGrid {
    public static func slots(in bytes: Data) async -> [CGRect] {
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1720
              ] as CFDictionary) else { return [] }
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
            var found = 0
            for column in 0..<4 {
                let x = edge + Int(Double(115 + column * 139) * scale)
                var hits = 0
                for sample in 0..<24 {
                    let angle = Double(sample) * .pi / 12
                    let sx = x + Int(45 * scale * cos(angle))
                    let sy = y + Int(45 * scale * sin(angle))
                    if distanceFromPaper(sx, sy) > 26 { hits += 1 }
                }
                guard hits >= 12 else { continue }
                found += 1
                slots.append(CGRect(x: (Double(x) - 65 * scale) / Double(width),
                                    y: (Double(y) - 65 * scale) / Double(height),
                                    width: 130 * scale / Double(width), height: 130.0 / 1440))
            }
            if found >= 3 { rows += 1 }
        }
        return rows >= 2 ? slots : []
    }
}
