import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct AnnotationColor: Equatable, Sendable {
    public var red: CGFloat
    public var green: CGFloat
    public var blue: CGFloat
    public var alpha: CGFloat

    public init(red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat = 0.95) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    public static let coral = AnnotationColor(red: 0.98, green: 0.27, blue: 0.22)
}

/// An annotation on the recording canvas.
public struct AnnotationStroke: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case freehand, rectangle, spotlight
    }

    public var color: AnnotationColor
    public var lineWidth: CGFloat
    public let kind: Kind
    /// Points in the drawing canvas's own coordinate space (AppKit: origin at the bottom-left of the display).
    /// For a rectangle or spotlight these are the two opposing corners.
    public var points: [CGPoint]

    public init(color: AnnotationColor = .coral, lineWidth: CGFloat = 4.0, points: [CGPoint], kind: Kind = .freehand) {
        self.color = color
        self.lineWidth = lineWidth
        self.points = points
        self.kind = kind
    }

    public var rectangle: CGRect? {
        guard kind != .freehand, let start = points.first, let end = points.last else { return nil }
        let rect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                          width: abs(end.x - start.x), height: abs(end.y - start.y))
        return rect.isEmpty ? nil : rect
    }

    public var isComplete: Bool {
        kind == .freehand ? points.count >= 2 : rectangle != nil
    }
}

/// Drawing pen strokes, encoding frames, and building the keyframe contact sheet.
public enum FrameImages {
    /// Incomplete drags leave the most recent finished spotlight visible.
    public static func spotlightIndex(in strokes: [AnnotationStroke]) -> Int? {
        strokes.lastIndex { $0.kind == .spotlight && $0.isComplete }
    }

    public static func drawSpotlight(around rect: CGRect, within bounds: CGRect, in ctx: CGContext) {
        let opening = rect.intersection(bounds)
        guard !opening.isEmpty else { return }
        ctx.saveGState()
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.38))
        ctx.beginPath()
        ctx.addRect(bounds)
        ctx.addRect(opening)
        ctx.drawPath(using: .eoFill)
        ctx.restoreGState()
    }

    /// Renders pen strokes with a faint dark halo.
    public static func drawStrokes(_ strokes: [AnnotationStroke], in ctx: CGContext) {
        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        let spotlight = spotlightIndex(in: strokes)
        for (index, stroke) in strokes.enumerated() where !stroke.points.isEmpty {
            if stroke.kind == .spotlight, index != spotlight { continue }
            let strokeColor = CGColor(
                srgbRed: stroke.color.red,
                green: stroke.color.green,
                blue: stroke.color.blue,
                alpha: stroke.color.alpha
            )
            // Subtle dark halo behind strokes so annotations stay crisp on both light and dark UIs.
            drawStroke(stroke, in: ctx, color: CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.28), extraWidth: 3.0)
            drawStroke(stroke, in: ctx, color: strokeColor, extraWidth: 0)
        }
        ctx.restoreGState()
    }

    private static func drawStroke(
        _ stroke: AnnotationStroke,
        in ctx: CGContext,
        color: CGColor,
        extraWidth: CGFloat
    ) {
        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
        ctx.setLineWidth(stroke.lineWidth + extraWidth)

        if stroke.kind != .freehand {
            if let rect = stroke.rectangle { ctx.stroke(rect) }
            return
        }

        guard stroke.points.count >= 2 else {
            let p = stroke.points[0]
            let r = (stroke.lineWidth + extraWidth) / 2
            ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
            return
        }
        ctx.beginPath()
        ctx.move(to: stroke.points[0])
        for i in 1..<stroke.points.count {
            let prev = stroke.points[i - 1]
            let curr = stroke.points[i]
            let mid = CGPoint(x: (prev.x + curr.x) / 2, y: (prev.y + curr.y) / 2)
            ctx.addQuadCurve(to: mid, control: prev)
        }
        if let last = stroke.points.last {
            ctx.addLine(to: last)
        }
        ctx.strokePath()
    }

    /// Downscales to at most `maxDimension` pixels on the longest edge and encodes as JPEG.
    public static func encodeJPEG(_ image: CGImage, maxDimension: Int = 1024, quality: CGFloat = 0.78) -> Data? {
        let scaled = downscaleIfNeeded(image, maxDimension: maxDimension)
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else {
            return nil
        }
        let opts = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        CGImageDestinationAddImage(dest, scaled, opts)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    /// Builds a chronological keyframe contact sheet (1-up, 2×1, 2×2 or 3×2 grid) with timestamp badges.
    public static func buildContactSheet(
        frames: [(seconds: Double, image: CGImage)],
        maxWidth: Int = 1280
    ) -> CGImage? {
        guard !frames.isEmpty else { return nil }
        let selected = Array(frames.prefix(6))
        if selected.count == 1 {
            return downscaleIfNeeded(selected[0].image, maxDimension: maxWidth)
        }

        let cols = selected.count <= 2 ? 2 : (selected.count <= 4 ? 2 : 3)
        let rows = Int(ceil(Double(selected.count) / Double(cols)))
        let gutter = 8
        let aspect = CGFloat(selected[0].image.height) / CGFloat(max(1, selected[0].image.width))
        let tileW = max(120, (maxWidth - gutter * (cols + 1)) / cols)
        let tileH = max(80, Int((CGFloat(tileW) * aspect).rounded()))

        let sheetW = cols * tileW + gutter * (cols + 1)
        let sheetH = rows * tileH + gutter * (rows + 1)
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: sheetW,
            height: sheetH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        ctx.setFillColor(CGColor(srgbRed: 0.08, green: 0.08, blue: 0.10, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: sheetW, height: sheetH))
        ctx.interpolationQuality = .high

        for (idx, item) in selected.enumerated() {
            let col = idx % cols
            let row = idx / cols
            let x = gutter + col * (tileW + gutter)
            // CoreGraphics origin is bottom-left: row 0 goes at the top of the sheet.
            let y = sheetH - gutter - (row + 1) * tileH - row * gutter
            let tileRect = CGRect(x: x, y: y, width: tileW, height: tileH)
            ctx.draw(item.image, in: tileRect)

            // Draw crisp timestamp pill in top-left of tile (e.g. "0:04").
            let secs = max(0, Int(item.seconds.rounded()))
            let label = String(format: "%d:%02d", secs / 60, secs % 60)
            drawTimestampBadge(label, in: ctx, tileRect: tileRect)
        }

        return ctx.makeImage()
    }

    private static func drawTimestampBadge(_ text: String, in ctx: CGContext, tileRect: CGRect) {
        let badgeW: CGFloat = 46
        let badgeH: CGFloat = 20
        let badgeRect = CGRect(x: tileRect.minX + 8, y: tileRect.maxY - badgeH - 8, width: badgeW, height: badgeH)

        ctx.saveGState()
        let path = CGPath(roundedRect: badgeRect, cornerWidth: 6, cornerHeight: 6, transform: nil)
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.72))
        ctx.addPath(path)
        ctx.fillPath()

        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsCtx
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let str = NSAttributedString(string: text, attributes: attrs)
        let sz = str.size()
        str.draw(at: NSPoint(x: badgeRect.midX - sz.width / 2, y: badgeRect.midY - sz.height / 2))
        NSGraphicsContext.restoreGraphicsState()
        ctx.restoreGState()
    }

    private static func downscaleIfNeeded(_ image: CGImage, maxDimension: Int) -> CGImage {
        let w = image.width
        let h = image.height
        let longest = max(w, h)
        guard longest > maxDimension, maxDimension > 0 else { return image }
        let scale = CGFloat(maxDimension) / CGFloat(longest)
        let nw = max(1, Int((CGFloat(w) * scale).rounded()))
        let nh = max(1, Int((CGFloat(h) * scale).rounded()))
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: nw,
            height: nh,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return image
        }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: nw, height: nh))
        return ctx.makeImage() ?? image
    }
}
