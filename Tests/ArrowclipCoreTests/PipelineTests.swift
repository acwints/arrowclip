import ArrowclipCore
import CoreGraphics
import XCTest

final class KeyframeSelectorTests: XCTestCase {
    private func thumb(_ value: Float) -> LumaThumbnail {
        LumaThumbnail(pixels: [Float](repeating: value, count: LumaThumbnail.pixelCount))
    }

    func testFirstFrameAlwaysKept() {
        var s = KeyframeSelector<Int>()
        s.offer(at: 0, thumb: thumb(0.2), annotated: false, frame: 0)
        XCTAssertEqual(s.kept.map(\.frame), [0])
    }

    func testUnchangedFramesNotKept() {
        var s = KeyframeSelector<Int>()
        s.offer(at: 0, thumb: thumb(0.2), annotated: false, frame: 0)
        s.offer(at: 1, thumb: thumb(0.2), annotated: false, frame: 1)
        XCTAssertEqual(s.kept.map(\.frame), [0])
    }

    func testSamplingInterval() {
        var s = KeyframeSelector<Int>(minInterval: 0.45)
        XCTAssertTrue(s.wantsSample(at: 0))
        s.offer(at: 0, thumb: thumb(0.2), annotated: false, frame: 0)
        XCTAssertFalse(s.wantsSample(at: 0.3))
        XCTAssertTrue(s.wantsSample(at: 0.45))
    }

    func testEvictionKeepsFirstAndMostRecent() {
        var s = KeyframeSelector<Int>(maxFrames: 6)
        for i in 0..<10 {
            // Alternate brightness so every frame is a scene change.
            s.offer(at: Double(i), thumb: thumb(i % 2 == 0 ? 0.1 : 0.9), annotated: false, frame: i)
        }
        XCTAssertEqual(s.kept.map(\.frame), [0, 6, 7, 8, 9])
    }

    func testAnnotationForcesKeep() {
        var s = KeyframeSelector<Int>()
        s.offer(at: 0, thumb: thumb(0.2), annotated: false, frame: 0)
        s.offer(at: 1, thumb: thumb(0.2), annotated: true, frame: 1)
        XCTAssertEqual(s.kept.map(\.frame), [0, 1])
    }

    func testFinalFrameAddedWhenLaterEnough() {
        var s = KeyframeSelector<Int>(finalFrameGap: 0.4)
        s.offer(at: 0, thumb: thumb(0.2), annotated: false, frame: 0)
        s.offer(at: 2, thumb: thumb(0.2), annotated: false, frame: 2)
        XCTAssertEqual(s.finalize().map(\.frame), [0, 2])
    }

    func testFinalFrameSkippedWhenTooClose() {
        var s = KeyframeSelector<Int>(minInterval: 0.1, finalFrameGap: 0.4)
        s.offer(at: 0, thumb: thumb(0.2), annotated: false, frame: 0)
        s.offer(at: 0.2, thumb: thumb(0.2), annotated: false, frame: 1)
        XCTAssertEqual(s.finalize().map(\.frame), [0])
    }

    func testNeverMoreThanMaxFrames() {
        var s = KeyframeSelector<Int>(maxFrames: 6)
        for i in 0..<40 {
            s.offer(at: Double(i), thumb: thumb(i % 2 == 0 ? 0.1 : 0.9), annotated: false, frame: i)
        }
        s.offer(at: 50, thumb: thumb(0.9), annotated: false, frame: 50)
        XCTAssertEqual(s.finalize().count, 6)
        XCTAssertEqual(s.finalize().first?.frame, 0)
        XCTAssertEqual(s.finalize().last?.frame, 50)
    }

    func testEmptyFinalize() {
        XCTAssertTrue(KeyframeSelector<Int>().finalize().isEmpty)
    }
}

final class TranscriptAccumulatorTests: XCTestCase {
    func testFinalsJoined() {
        var t = TranscriptAccumulator()
        t.final("Hello there.")
        t.final("  How are you?  ")
        XCTAssertEqual(t.text, "Hello there. How are you?")
    }

    func testRepeatedFinalSkipped() {
        var t = TranscriptAccumulator()
        t.final("same")
        t.final("same")
        XCTAssertEqual(t.text, "same")
    }

    func testPendingIncludedUntilFinal() {
        var t = TranscriptAccumulator()
        t.final("First.")
        t.volatile("second half")
        XCTAssertEqual(t.text, "First. second half")
        t.final("Second half.")
        XCTAssertEqual(t.text, "First. Second half.")
    }

    func testEmptyIgnored() {
        var t = TranscriptAccumulator()
        t.final("   ")
        t.volatile("")
        XCTAssertEqual(t.text, "")
    }
}

final class CapturePlanTests: XCTestCase {
    func testPortraitFrameClampsToTheSelectedDisplay() {
        let usable = CGRect(x: -1200, y: 350, width: 1200, height: 800)
        let left = VideoGeometry.captureFrame(format: .portrait, in: usable, center: CGPoint(x: -1300, y: 100))
        let right = VideoGeometry.captureFrame(format: .portrait, in: usable, center: CGPoint(x: 100, y: 1200))
        XCTAssertEqual(left, CGRect(x: -1200, y: 350, width: 450, height: 800))
        XCTAssertEqual(right, CGRect(x: -450, y: 350, width: 450, height: 800))
        XCTAssertEqual(VideoGeometry.captureFrame(format: .wide, in: usable, center: .zero), usable)
    }

    func testPortraitFrameClampsVerticallyOnANarrowDisplay() {
        let usable = CGRect(x: 100, y: 200, width: 360, height: 800)
        let top = VideoGeometry.captureFrame(format: .portrait, in: usable, center: CGPoint(x: 300, y: 1000))
        XCTAssertEqual(top, CGRect(x: 100, y: 360, width: 360, height: 640))
    }

    func testPortraitEncoderSizePreservesExactNineBySixteen() {
        let retina = VideoGeometry.size(points: CGSize(width: 675, height: 1200), scale: 2, format: .portrait)
        XCTAssertEqual(retina.width, 1080)
        XCTAssertEqual(retina.height, 1920)

        let smaller = VideoGeometry.size(points: CGSize(width: 450, height: 800), scale: 1, format: .portrait)
        XCTAssertEqual(smaller.width, 450)
        XCTAssertEqual(smaller.height, 800)
    }

    func testCustomFrameClampsMinimumSizeAndBounds() {
        let usable = CGRect(x: 100, y: 50, width: 1200, height: 800)
        let tiny = VideoGeometry.clampCustomFrame(CGRect(x: 50, y: 20, width: 40, height: 30), in: usable)
        XCTAssertEqual(tiny, CGRect(x: 100, y: 50, width: 240, height: 180))

        let overflowing = VideoGeometry.clampCustomFrame(CGRect(x: 1000, y: 700, width: 500, height: 400), in: usable)
        XCTAssertEqual(overflowing, CGRect(x: 800, y: 450, width: 500, height: 400))

        let tallSize = VideoGeometry.size(points: CGSize(width: 600, height: 1200), scale: 2, format: .custom)
        XCTAssertEqual(tallSize.width, 960)
        XCTAssertEqual(tallSize.height, 1920)
    }

    func testCameraAndCaptionsFitInBothFormats() {
        let screen = CGRect(x: -1512, y: 56, width: 1512, height: 874)
        for format in CaptureFormat.allCases {
            let frame = VideoGeometry.captureFrame(format: format, in: screen)
            let layout = CaptureOverlayLayout(frame: frame, format: format)
            let camera = layout.cameraFrame(avoidingCaptions: true)
            XCTAssertTrue(frame.contains(camera))
            XCTAssertTrue(frame.contains(layout.captionFrame))
            XCTAssertFalse(camera.intersects(layout.captionFrame))
            XCTAssertEqual(camera.width, camera.height)

            let dragged = layout.cameraFrame(avoidingCaptions: true, origin: CGPoint(x: frame.midX, y: frame.minY - 100))
            XCTAssertTrue(frame.contains(dragged))
            XCTAssertFalse(dragged.intersects(layout.captionFrame))
            XCTAssertEqual(layout.captionLineLimit, format == .portrait ? 3 : 2)
        }
    }

    func testDroppedCameraSnapsToEdgesAndClearsCaptions() {
        let frame = CGRect(x: 100, y: 50, width: 540, height: 960)
        let layout = CaptureOverlayLayout(frame: frame, format: .portrait)
        let topRight = layout.settledCameraFrame(origin: CGPoint(x: 465, y: 830), avoidingCaptions: true)
        XCTAssertEqual(topRight.maxX, frame.maxX - 24)
        XCTAssertEqual(topRight.maxY, frame.maxY - 24)
        let middle = CGPoint(x: 280, y: 560)
        XCTAssertEqual(layout.settledCameraFrame(origin: middle, avoidingCaptions: true).origin, middle)
        let onCaptions = CGPoint(x: 280, y: layout.captionFrame.minY)
        XCTAssertFalse(layout.settledCameraFrame(origin: onCaptions, avoidingCaptions: true).intersects(layout.captionFrame))
        XCTAssertEqual(layout.settledCameraFrame(origin: onCaptions, avoidingCaptions: false).origin, onCaptions)
    }

    func testCaptureExcludesTopBarAndBottomDock() throws {
        let display = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let usable = CGRect(x: 0, y: 70, width: 1512, height: 874)
        let crop = try XCTUnwrap(VideoGeometry.sourceRect(displayFrame: display, captureFrame: usable))
        XCTAssertEqual(crop, CGRect(x: 0, y: 38, width: 1512, height: 874))

        let size = VideoGeometry.size(points: crop.size, scale: 2)
        XCTAssertEqual(size.width, 1920)
        XCTAssertEqual(size.height, 1110)
    }

    func testCaptureExcludesSideDockOnOffsetDisplay() {
        let display = CGRect(x: -1200, y: 350, width: 1200, height: 900)
        let leftDock = CGRect(x: -1120, y: 350, width: 1120, height: 876)
        let rightDock = CGRect(x: -1200, y: 350, width: 1120, height: 876)
        XCTAssertEqual(VideoGeometry.sourceRect(displayFrame: display, captureFrame: leftDock),
                       CGRect(x: 80, y: 24, width: 1120, height: 876))
        XCTAssertEqual(VideoGeometry.sourceRect(displayFrame: display, captureFrame: rightDock),
                       CGRect(x: 0, y: 24, width: 1120, height: 876))
    }

    func testCaptureClipsToSelectedDisplay() {
        let display = CGRect(x: 100, y: -800, width: 1000, height: 800)
        let otherDisplay = CGRect(x: -500, y: 0, width: 600, height: 800)
        XCTAssertNil(VideoGeometry.sourceRect(displayFrame: display, captureFrame: otherDisplay))
        XCTAssertEqual(VideoGeometry.sourceRect(displayFrame: display, captureFrame: display.insetBy(dx: -10, dy: -10)),
                       CGRect(x: 0, y: 0, width: 1000, height: 800))
    }

    func testRetinaDisplayCappedAt1920() {
        let size = VideoGeometry.size(points: CGSize(width: 1512, height: 982), scale: 2)
        XCTAssertEqual(size.width, 1920)
        XCTAssertEqual(size.height, 1246)
    }

    func testSmallDisplayKeepsSizeWithEvenDimensions() {
        let size = VideoGeometry.size(points: CGSize(width: 1001, height: 701), scale: 1)
        XCTAssertEqual(size.width, 1000)
        XCTAssertEqual(size.height, 700)
    }

    func testFloor() {
        let size = VideoGeometry.size(points: CGSize(width: 100, height: 100), scale: 1)
        XCTAssertEqual(size.width, 320)
        XCTAssertEqual(size.height, 240)
    }

    func testAttemptOrder() {
        XCTAssertEqual(CaptureAttempt.plan(micAuthorized: true), [.withStreamMic, .withoutStreamMic])
        XCTAssertEqual(CaptureAttempt.plan(micAuthorized: false), [.withoutStreamMic])
    }
}
