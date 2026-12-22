import AppKit
import ArrowclipCore
import XCTest
@testable import Arrowclip

final class CapturePreviewTests: XCTestCase {
    @MainActor func testEveryRecordingOffersLayoutsWithoutLosingFrame() async throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.main else { throw XCTSkip("No display available") }
        var changes = 0
        let preview = CapturePreview(
            screen: screen, format: .custom, layout: .bubble, waitsForRecord: false,
            onLayoutChanged: { changes += 1 }, onStartNow: { XCTFail("Started before confirmation") },
            onCancel: {}, onFormatChanged: { _ in }, onAdjusted: {}, onDragChanged: { _ in }
        )
        defer { preview.close() }
        let original = preview.currentCaptureFrame
        let panel = try XCTUnwrap(NSApp.windows.first { $0.windowNumber > 0 && preview.windowIDs.contains(CGWindowID($0.windowNumber)) })
        let content = try XCTUnwrap(panel.contentView)
        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(descendants)
        }
        content.layoutSubtreeIfNeeded()
        let layouts = try XCTUnwrap(descendants(content).compactMap { $0 as? NSSegmentedControl }.first {
            $0.segmentCount == CreatorLayout.allCases.count
        })
        func choose(_ layout: CreatorLayout) throws {
            layouts.selectedSegment = try XCTUnwrap(CreatorLayout.allCases.firstIndex(of: layout))
            layouts.sendAction(layouts.action, to: layouts.target)
        }
        XCTAssertEqual(CreatorLayout.allCases[layouts.selectedSegment], .bubble)
        XCTAssertFalse(layouts.isHiddenOrHasHiddenAncestor)
        XCTAssertGreaterThanOrEqual(layouts.frame.width, layouts.fittingSize.width)
        XCTAssertTrue(content.bounds.contains(layouts.convert(layouts.bounds, to: content)))
        try choose(.framed)
        XCTAssertEqual(preview.currentCaptureFrame, original)
        XCTAssertEqual(preview.creatorLayout, .framed)
        try choose(.split)
        XCTAssertEqual(preview.currentFormat, .portrait)
        XCTAssertEqual(preview.creatorLayout, .split)
        XCTAssertEqual(changes, 2)
        preview.setFormat(.wide)
        XCTAssertEqual(preview.creatorLayout, .bubble)
        XCTAssertEqual(CreatorLayout.allCases[layouts.selectedSegment], .bubble)
    }

    @MainActor func testRecordingFrameDrawsOnlyOutsideTheVideo() throws {
        let view = RecordingFrameView(frame: NSRect(x: 0, y: 0, width: 200, height: 120))
        view.captureFrame = CGRect(x: 60, y: 20, width: 45, height: 80)
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 200, pixelsHigh: 120, bitsPerSample: 8,
                                                samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        view.cacheDisplay(in: view.bounds, to: rep)
        func alpha(_ x: Int, _ y: Int) -> CGFloat { rep.colorAt(x: x, y: 119 - y)?.alphaComponent ?? -1 }
        for (x, y) in [(60, 20), (104, 20), (60, 99), (104, 99), (82, 60)] { XCTAssertEqual(alpha(x, y), 0) }
        XCTAssertGreaterThan(alpha(57, 60), 0.9)
        XCTAssertGreaterThan(alpha(107, 60), 0.9)
        XCTAssertEqual(alpha(10, 60), 0.35, accuracy: 0.02)
    }
}
