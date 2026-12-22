import ArrowclipCore
import XCTest

final class RecordingLifecycleTests: XCTestCase {
    private let a = UUID()
    private let b = UUID()

    private func started() -> RecordingLifecycle {
        var m = RecordingLifecycle()
        _ = m.handle(.userToggle(newID: a))
        _ = m.handle(.captureStarted(a))
        return m
    }

    func testStartThenStopSaves() {
        var m = RecordingLifecycle()
        XCTAssertEqual(m.handle(.userToggle(newID: a)), [.startCapture(a)])
        XCTAssertTrue(m.isActive)
        XCTAssertEqual(m.handle(.captureStarted(a)), [])
        XCTAssertEqual(m.phase, .recording(a))
        XCTAssertEqual(m.handle(.userStop), [.teardownUI(keepCamera: true), .stopCapture(a)])
        XCTAssertFalse(m.isActive)
        XCTAssertTrue(m.isBusy)
        XCTAssertTrue(m.isFinishing)
        XCTAssertEqual(m.handle(.finished(a, saved: true)), [.hideCamera, .writeOutputs(a), .showToast(.saved)])
        XCTAssertEqual(m.phase, .idle)
        XCTAssertFalse(m.isBusy)
        XCTAssertFalse(m.isFinishing)
    }

    func testToggleWhileRecordingStops() {
        var m = started()
        XCTAssertEqual(m.handle(.userToggle(newID: b)), [.teardownUI(keepCamera: true), .stopCapture(a)])
    }

    func testCancelDuringStartCleansUpWhenCaptureArrives() {
        var m = RecordingLifecycle()
        _ = m.handle(.userToggle(newID: a))
        XCTAssertEqual(m.handle(.userDiscard), [.teardownUI(keepCamera: false)])
        XCTAssertEqual(m.phase, .discarding(a))
        XCTAssertFalse(m.isActive)
        // The capture that was still starting must be stopped, not left running.
        XCTAssertEqual(m.handle(.captureStarted(a)), [.hideCamera, .discardCapture(a), .deleteFolder(a)])
        XCTAssertEqual(m.phase, .idle)
    }

    func testStopDuringStartIsTooShort() {
        var m = RecordingLifecycle()
        _ = m.handle(.userToggle(newID: a))
        XCTAssertEqual(m.handle(.userStop), [.teardownUI(keepCamera: false), .showToast(.tooShort)])
        XCTAssertEqual(m.handle(.captureFailed(a)), [.hideCamera, .deleteFolder(a)])
        XCTAssertEqual(m.phase, .idle)
    }

    func testTogglesIgnoredWhileWaitingForCancelledStart() {
        var m = RecordingLifecycle()
        _ = m.handle(.userToggle(newID: a))
        _ = m.handle(.userDiscard)
        XCTAssertEqual(m.handle(.userToggle(newID: b)), [])
        XCTAssertEqual(m.phase, .discarding(a))
    }

    func testDoubleFinishIsIgnored() {
        var m = started()
        _ = m.handle(.userStop)
        XCTAssertEqual(m.handle(.userStop), [])
        XCTAssertEqual(m.handle(.userToggle(newID: b)), [])
        XCTAssertEqual(m.handle(.userDiscard), [])
        XCTAssertEqual(m.phase, .finishing(a))
    }

    func testStreamErrorWhileRecordingFinishes() {
        var m = started()
        XCTAssertEqual(m.handle(.streamStopped(a)), [.teardownUI(keepCamera: false), .showToast(.streamEnded), .stopCapture(a)])
        XCTAssertEqual(m.handle(.finished(a, saved: true)), [.hideCamera, .writeOutputs(a), .showToast(.saved)])
    }

    func testStreamStopForOtherRecordingIgnored() {
        var m = started()
        XCTAssertEqual(m.handle(.streamStopped(b)), [])
        XCTAssertEqual(m.phase, .recording(a))
    }

    func testFailedStart() {
        var m = RecordingLifecycle()
        _ = m.handle(.userToggle(newID: a))
        XCTAssertEqual(m.handle(.captureFailed(a)), [.teardownUI(keepCamera: false), .deleteFolder(a), .showToast(.startFailed)])
        XCTAssertEqual(m.phase, .idle)
    }

    func testTooShortRecordingDeletesFolder() {
        var m = started()
        _ = m.handle(.userStop)
        XCTAssertEqual(m.handle(.finished(a, saved: false)), [.hideCamera, .deleteFolder(a), .showToast(.tooShort)])
        XCTAssertEqual(m.phase, .idle)
    }

    func testDiscardWhileRecording() {
        var m = started()
        XCTAssertEqual(m.handle(.userDiscard), [.teardownUI(keepCamera: false), .discardCapture(a), .deleteFolder(a)])
        XCTAssertEqual(m.phase, .idle)
    }

    func testStaleCaptureStartedIsStopped() {
        var m = started()
        XCTAssertEqual(m.handle(.captureStarted(b)), [.discardCapture(b), .deleteFolder(b)])
        XCTAssertEqual(m.phase, .recording(a))
    }

    func testStopWhenIdleDoesNothing() {
        var m = RecordingLifecycle()
        XCTAssertEqual(m.handle(.userStop), [])
        XCTAssertEqual(m.handle(.userDiscard), [])
        XCTAssertEqual(m.phase, .idle)
    }
}
