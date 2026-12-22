import AppKit

/// Arrowclip's mark: an arrow leaving a record dot. The same shape is drawn by
/// scripts/generate-icon.swift (app icon) and hosted/public/arrowclip-mark.svg (website).
enum ArrowclipIdentity {
    /// Draws the mark for an icon tile. The mark keeps its own margins inside `tile`.
    static func draw(in tile: CGRect, context ctx: CGContext, color: CGColor) {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: tile.minX + x * tile.width, y: tile.minY + y * tile.height)
        }
        let dot = 0.09 * tile.width
        ctx.setFillColor(color)
        ctx.setStrokeColor(color)
        ctx.fillEllipse(in: CGRect(x: p(0.305, 0.305).x - dot, y: p(0.305, 0.305).y - dot, width: dot * 2, height: dot * 2))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setLineWidth(0.09 * tile.width)
        ctx.move(to: p(0.47, 0.47))
        ctx.addLine(to: p(0.70, 0.70))
        ctx.move(to: p(0.445, 0.70))
        ctx.addLine(to: p(0.70, 0.70))
        ctx.addLine(to: p(0.70, 0.445))
        ctx.strokePath()
    }

    /// Template image for the status bar; tinted red while recording by the caller.
    static func menuBarIcon() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            // The tile is larger than the image so the mark alone fills the status item.
            draw(in: rect.insetBy(dx: -5, dy: -5), context: ctx, color: NSColor.black.cgColor)
            return true
        }
        image.isTemplate = true
        return image
    }
}
