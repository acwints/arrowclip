import SwiftUI

/// The app icon's mark. `arrow` draws the arrow out of the dot.
struct Mark: View {
    let size: CGFloat
    var arrow = 1.0

    var body: some View {
        let stroke = StrokeStyle(lineWidth: size * 0.09, lineCap: .round, lineJoin: .round)
        ZStack {
            MarkDot().fill(.white)
            MarkArrow().trim(from: 0, to: arrow).stroke(.white, style: stroke).opacity(arrow == 0 ? 0 : 1)
            MarkHead().trim(from: 0.5 - arrow / 2, to: 0.5 + arrow / 2).stroke(.white, style: stroke).opacity(arrow == 0 ? 0 : 1)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// The mark's 100-point grid.
private func onGrid(_ rect: CGRect, _ x: CGFloat, _ y: CGFloat) -> CGPoint {
    CGPoint(x: rect.minX + x * rect.width / 100, y: rect.minY + y * rect.height / 100)
}

private struct MarkDot: Shape {
    func path(in rect: CGRect) -> Path {
        let start = onGrid(rect, 21.5, 60.5), end = onGrid(rect, 39.5, 78.5)
        return Path(ellipseIn: CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y))
    }
}

private struct MarkArrow: Shape {
    func path(in rect: CGRect) -> Path {
        Path { $0.move(to: onGrid(rect, 47, 53)); $0.addLine(to: onGrid(rect, 70, 30)) }
    }
}

private struct MarkHead: Shape {
    func path(in rect: CGRect) -> Path {
        Path { $0.addLines([onGrid(rect, 44.5, 30), onGrid(rect, 70, 30), onGrid(rect, 70, 55.5)]) }
    }
}
