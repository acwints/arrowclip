import CoreGraphics
import Foundation

/// Fixed 64×36 luma thumbnail used for resolution-independent visual change detection.
/// Adapted from Scrawl (`kitlangton/scrawl`, `src/keyframes.rs`, MIT License).
public struct LumaThumbnail: Equatable, Sendable {
    public static let width = 64
    public static let height = 36
    public static let pixelCount = width * height

    public let pixels: [Float]

    public init(pixels: [Float]) {
        if pixels.count == Self.pixelCount {
            self.pixels = pixels
        } else {
            var padded = [Float](repeating: 0, count: Self.pixelCount)
            for i in 0..<min(pixels.count, Self.pixelCount) {
                padded[i] = pixels[i]
            }
            self.pixels = padded
        }
    }
}

/// Resolution-independent visual scene-transition detector.
///
/// Combines global luma diff with localized `8×6`-block diff using the **4th-highest block**
/// so a moving mouse cursor straddling up to a 2×2 block corner never false-triggers, while real
/// UI changes (new chat messages, tab switches, modals) across ≥4 blocks register cleanly.
public enum SceneDiff {
    public static let defaultThreshold: Float = 0.045

    public static func thumbnail(fromRGBA rgba: [UInt8], width: Int, height: Int) -> LumaThumbnail {
        guard width > 0, height > 0, rgba.count >= width * height * 4 else {
            return LumaThumbnail(pixels: [Float](repeating: 0, count: LumaThumbnail.pixelCount))
        }
        var out = [Float](repeating: 0, count: LumaThumbnail.pixelCount)
        for y in 0..<LumaThumbnail.height {
            let sy = min(((2 * y + 1) * height) / (2 * LumaThumbnail.height), height - 1)
            for x in 0..<LumaThumbnail.width {
                let sx = min(((2 * x + 1) * width) / (2 * LumaThumbnail.width), width - 1)
                let offset = (sy * width + sx) * 4
                let r = Float(rgba[offset])
                let g = Float(rgba[offset + 1])
                let b = Float(rgba[offset + 2])
                out[y * LumaThumbnail.width + x] = (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255.0
            }
        }
        return LumaThumbnail(pixels: out)
    }

    public static func thumbnail(from image: CGImage) -> LumaThumbnail? {
        let w = LumaThumbnail.width
        let h = LumaThumbnail.height
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        let drew: Bool = rgba.withUnsafeMutableBytes { ptr in
            guard let ctx = CGContext(
                data: ptr.baseAddress,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else {
                return false
            }
            ctx.interpolationQuality = .low
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drew else { return nil }
        return thumbnail(fromRGBA: rgba, width: w, height: h)
    }

    public static func globalDiff(from a: LumaThumbnail, to b: LumaThumbnail) -> Float {
        var sum: Float = 0
        for i in 0..<LumaThumbnail.pixelCount {
            sum += abs(a.pixels[i] - b.pixels[i])
        }
        return min(max(sum / Float(LumaThumbnail.pixelCount), 0), 1)
    }

    public static func transitionScore(from a: LumaThumbnail, to b: LumaThumbnail) -> Float {
        let global = globalDiff(from: a, to: b)
        let cols = 8
        let rows = 6
        let bw = LumaThumbnail.width / cols
        let bh = LumaThumbnail.height / rows
        let blockArea = Float(bw * bh)

        var top4: [Float] = [0, 0, 0, 0]
        for by in 0..<rows {
            for bx in 0..<cols {
                var sum: Float = 0
                for y in (by * bh)..<((by + 1) * bh) {
                    let rowStart = y * LumaThumbnail.width
                    for x in (bx * bw)..<((bx + 1) * bw) {
                        let idx = rowStart + x
                        sum += abs(a.pixels[idx] - b.pixels[idx])
                    }
                }
                let blockDiff = sum / blockArea
                if blockDiff > top4[3] {
                    top4[3] = blockDiff
                    top4.sort(by: >)
                }
            }
        }
        let localized = min(max(top4[3] * 1.4, 0), 1)
        return max(global, localized)
    }

    public static func isSignificantChange(
        from a: LumaThumbnail,
        to b: LumaThumbnail,
        threshold: Float = defaultThreshold
    ) -> Bool {
        transitionScore(from: a, to: b) >= threshold
    }
}
