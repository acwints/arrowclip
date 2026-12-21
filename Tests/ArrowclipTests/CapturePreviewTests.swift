import AppKit
import ChalkCore
import XCTest
@testable import Arrowclip

final class CapturePreviewTests: XCTestCase {
    @MainActor func testQuickRecordingCanChooseLayoutWithoutLosingFrame() async throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.main else { throw XCTSkip("No display available") }
        var paused = false
        let preview = CapturePreview(
            screen: screen, format: .custom, chooseLayout: false,
            onChooseLayout: { paused = true }, onStartNow: { XCTFail("Started before confirmation") },
            onCancel: {}, onFormatChanged: { _ in }, onAdjusted: {}, onDragChanged: { _ in }
        )
        defer { preview.close() }
        let original = preview.currentCaptureFrame
        let panel = try XCTUnwrap(NSApp.windows.first { $0.windowNumber > 0 && preview.windowIDs.contains(CGWindowID($0.windowNumber)) })
        let content = try XCTUnwrap(panel.contentView)
        func descendants(_ view: NSView) -> [NSView] {
            [view] + view.subviews.flatMap(descendants)
        }
        let button = try XCTUnwrap(descendants(content).compactMap { $0 as? NSButton }.first { $0.title == "Layouts…" })
        content.layoutSubtreeIfNeeded()
        XCTAssertNil(preview.creatorLayout)
        button.performClick(nil)
        content.layoutSubtreeIfNeeded()
        XCTAssertTrue(paused)
        XCTAssertEqual(preview.currentCaptureFrame, original)
        XCTAssertEqual(preview.creatorLayout, .screen)
        let layouts = try XCTUnwrap(descendants(content).compactMap { $0 as? NSSegmentedControl }.first {
            $0.segmentCount == CreatorLayout.allCases.count
        })
        XCTAssertFalse(layouts.isHiddenOrHasHiddenAncestor)
        XCTAssertGreaterThanOrEqual(layouts.frame.width, layouts.fittingSize.width)
        XCTAssertTrue(content.bounds.contains(layouts.convert(layouts.bounds, to: content)))
        layouts.selectedSegment = try XCTUnwrap(CreatorLayout.allCases.firstIndex(of: .split))
        layouts.sendAction(layouts.action, to: layouts.target)
        XCTAssertEqual(preview.currentFormat, .portrait)
        XCTAssertEqual(preview.creatorLayout, .split)
    }
}
