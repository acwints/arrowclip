import AppKit
@preconcurrency import AVFoundation
import ChalkCore
import CoreImage

/// AVPlayer and AVAssetExportSession use the same source-time compositor, even for trimmed ranges.
enum CreatorComposition {
    static func make(asset: AVAsset, edit: CreatorEdit?) async throws -> AVVideoComposition? {
        guard let edit, edit.needsRender else { return nil }
        let renderer = Renderer(edit: edit)
        let composition = try await AVMutableVideoComposition.videoComposition(with: asset, applyingCIFiltersWithHandler: { request in
            let frame = renderer.frame(request.sourceImage, at: request.compositionTime.seconds)
            request.finish(with: frame, context: nil)
        })
        composition.frameDuration = CMTime(value: 1, timescale: 30)
        return composition
    }

    /// The composition can request frames concurrently. NSCache holds only a few rasterized labels.
    final class Renderer: @unchecked Sendable {
        let edit: CreatorEdit
        let labels = NSCache<NSString, CIImage>()

        init(edit: CreatorEdit) {
            self.edit = edit
            labels.countLimit = 12
        }

        func frame(_ image: CIImage, at time: Double) -> CIImage {
            frame(image, caption: edit.captionsEnabled ? cue(at: time)?.text : nil)
        }

        func frame(_ image: CIImage, caption: String?) -> CIImage {
            let rect = image.extent
            let base = backdrop(in: rect).map { background in
                let inset = rect.insetBy(dx: rect.width * 0.06, dy: rect.height * 0.06)
                let transform = CGAffineTransform(translationX: inset.minX, y: inset.minY).scaledBy(x: 0.88, y: 0.88)
                return image.transformed(by: transform).cropped(to: inset).composited(over: background)
            } ?? image
            guard let caption else { return base }
            let key = "\(rect.size)-\(caption)" as NSString
            let safe = CreatorLayout.safeRegion(in: rect)
            let label: CIImage
            if let cached = labels.object(forKey: key) {
                label = cached
            } else {
                // Landscape captions stay narrow enough to clear the webcam in the corner.
                let portrait = rect.height > rect.width
                let width = portrait ? safe.width : rect.width * 0.66
                let size = portrait ? min(rect.width * 0.056, rect.height * 0.054) : rect.height * 0.038
                guard let rendered = Self.label(caption, style: edit.style, width: width, size: size) else { return base }
                labels.setObject(rendered, forKey: key)
                label = rendered
            }
            let y: CGFloat
            switch edit.position {
            case .top: y = safe.maxY - label.extent.height
            case .middle: y = safe.midY - label.extent.height / 2
            case .bottom: y = safe.minY
            }
            let x = safe.midX - label.extent.width / 2
            return label.transformed(by: CGAffineTransform(translationX: x.rounded(), y: y.rounded()))
                .composited(over: base).cropped(to: rect)
        }

        private func cue(at time: Double) -> CaptionCue? {
            var low = 0
            var high = edit.cues.count
            while low < high {
                let mid = (low + high) / 2
                if edit.cues[mid].end <= time { low = mid + 1 } else { high = mid }
            }
            guard low < edit.cues.count, edit.cues[low].start <= time else { return nil }
            return edit.cues[low]
        }

        private func backdrop(in rect: CGRect) -> CIImage? {
            let color: CIColor
            switch edit.background {
            case .none: return nil
            case .midnight: color = CIColor(red: 0.23, green: 0.26, blue: 0.35)
            case .ocean: color = CIColor(red: 0.04, green: 0.61, blue: 0.66)
            case .plum: color = CIColor(red: 0.75, green: 0.3, blue: 0.52)
            }
            return CIFilter(name: "CILinearGradient", parameters: [
                "inputPoint0": CIVector(x: rect.minX, y: rect.maxY),
                "inputPoint1": CIVector(x: rect.maxX, y: rect.minY),
                "inputColor0": color, "inputColor1": CIColor(red: 0.045, green: 0.055, blue: 0.12),
            ])?.outputImage?.cropped(to: rect)
        }

        private static func label(_ text: String, style: CreatorEdit.Style, width: CGFloat, size: CGFloat) -> CIImage? {
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            let padding = ceil(size * 0.4)
            let limit = CGSize(width: max(1, width - 2 * padding), height: .greatestFiniteMagnitude)
            let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
            var fontSize = size
            var label: NSAttributedString
            var bounds: CGRect
            repeat {
                label = NSAttributedString(string: text, attributes: [
                    .font: NSFont.systemFont(ofSize: fontSize, weight: style == .classic ? .semibold : .heavy),
                    .foregroundColor: style == .highlight ? NSColor.black : NSColor.white,
                    .paragraphStyle: paragraph,
                ])
                bounds = label.boundingRect(with: limit, options: options)
                fontSize *= 0.9
            } while bounds.height > size * 3.8 && fontSize > 1
            let w = Int(ceil(bounds.width) + 2 * padding)
            let h = Int(ceil(bounds.height) + padding)
            guard let cg = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            let rect = CGRect(x: 0, y: 0, width: w, height: h)
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: false)
            if style == .bold {
                cg.setShadow(offset: CGSize(width: 0, height: -size * 0.05), blur: size * 0.14, color: NSColor.black.cgColor)
            } else {
                let background = style == .classic ? NSColor.black.withAlphaComponent(0.83)
                    : NSColor(srgbRed: 1, green: 0.86, blue: 0.18, alpha: 1)
                cg.setFillColor(background.cgColor)
                cg.addPath(CGPath(roundedRect: rect, cornerWidth: padding, cornerHeight: padding, transform: nil))
                cg.fillPath()
            }
            label.draw(with: rect.insetBy(dx: padding, dy: padding / 2), options: options)
            return cg.makeImage().map { CIImage(cgImage: $0) }
        }
    }
}
