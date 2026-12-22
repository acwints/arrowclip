import ArrowclipCore
import CoreGraphics
import XCTest

final class AnnotationTests: XCTestCase {
    func testRectangleUsesOppositeCornersInEitherDirection() {
        let lowerLeft = CGPoint(x: 12, y: 18)
        let upperRight = CGPoint(x: 82, y: 54)
        let expected = CGRect(x: 12, y: 18, width: 70, height: 36)

        for points in [[lowerLeft, upperRight], [upperRight, lowerLeft]] {
            let stroke = AnnotationStroke(points: points, kind: .rectangle)
            XCTAssertEqual(stroke.rectangle, expected)
            XCTAssertTrue(stroke.isComplete)
        }
    }

    func testCollapsedRectangleIsNotSaved() {
        let start = CGPoint(x: 12, y: 18)
        XCTAssertFalse(AnnotationStroke(points: [start], kind: .rectangle).isComplete)
        XCTAssertFalse(AnnotationStroke(points: [start, CGPoint(x: 40, y: 18)], kind: .rectangle).isComplete)
    }

    func testRendererDrawsRectangleEdgesAndLeavesCenterClear() throws {
        let side = 48
        let context = try XCTUnwrap(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                              bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let stroke = AnnotationStroke(points: [CGPoint(x: 8, y: 8), CGPoint(x: 40, y: 40)], kind: .rectangle)
        FrameImages.drawStrokes([stroke], in: context)

        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        func alpha(_ x: Int, _ y: Int) -> UInt8 { pixels[(y * side + x) * 4 + 3] }

        XCTAssertGreaterThan(alpha(8, 8), 128)
        XCTAssertGreaterThan(alpha(39, 39), 128)
        XCTAssertGreaterThan(alpha(8, 24), 128)
        XCTAssertEqual(alpha(24, 24), 0)
    }

    func testLatestCompletedSpotlightReplacesEarlierSpotlightAndUndoRestoresIt() {
        let start = CGPoint(x: 8, y: 8)
        let end = CGPoint(x: 16, y: 16)
        let first = AnnotationStroke(points: [start, end], kind: .spotlight)
        let outline = AnnotationStroke(points: [start, end], kind: .rectangle)
        let latest = AnnotationStroke(points: [end, CGPoint(x: 32, y: 32)], kind: .spotlight)
        let incomplete = AnnotationStroke(points: [end], kind: .spotlight)
        var history = [first, outline, latest]

        XCTAssertEqual(FrameImages.spotlightIndex(in: history + [incomplete]), 2)
        history.removeLast()
        XCTAssertEqual(FrameImages.spotlightIndex(in: history), 0)
        XCTAssertNil(FrameImages.spotlightIndex(in: [outline, incomplete]))
    }

    func testSpotlightDimsOnlyOutsideTheSelection() throws {
        let side = 48
        let context = try XCTUnwrap(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                              bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        FrameImages.drawSpotlight(around: CGRect(x: 12, y: 12, width: 24, height: 24), within: bounds, in: context)

        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        func alpha(_ x: Int, _ y: Int) -> Double { Double(pixels[(y * side + x) * 4 + 3]) / 255 }

        XCTAssertEqual(alpha(4, 24), 0.38, accuracy: 0.01)
        XCTAssertEqual(alpha(24, 24), 0)
    }
}
