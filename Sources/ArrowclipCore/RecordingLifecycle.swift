import Foundation

/// The life of one recording, as a pure state machine. The app feeds it events (user actions and what the
/// capture pipeline reports) and carries out the effects it returns. Each recording has its own id, so a
/// result that arrives after the user moved on (for example capture starting after they pressed Stop) is
/// recognised and cleaned up instead of leaving the screen stream and microphone running.
public struct RecordingLifecycle: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case idle
        /// Capture is being set up; the HUD is already showing.
        case starting(UUID)
        case recording(UUID)
        /// Capture is stopping; outputs are written once it reports `finished`.
        case finishing(UUID)
        /// The user cancelled before capture finished starting; waiting for the start result to clean it up.
        case discarding(UUID)
    }

    public enum Event: Equatable, Sendable {
        /// ⌥⇧A or the menu item: starts a recording when idle (with this id), stops one that is running.
        case userToggle(newID: UUID)
        /// ⌃⇧A, Esc or the HUD stop button.
        case userStop
        /// The HUD discard button or the menu item.
        case userDiscard
        case captureStarted(UUID)
        case captureFailed(UUID)
        /// ScreenCaptureKit ended the stream itself (sharing stopped from the menu bar, display disconnected).
        case streamStopped(UUID)
        /// Capture finished stopping. `saved` is false when there was nothing worth keeping.
        case finished(UUID, saved: Bool)
    }

    public enum Toast: Equatable, Sendable {
        case tooShort
        case startFailed
        case streamEnded
        case saved
    }

    public enum Effect: Equatable, Sendable {
        /// Show the canvas, HUD and camera, create the folder and begin capture for this id.
        case startCapture(UUID)
        /// Stop capture and keep what was recorded; the app reports `finished` when done.
        case stopCapture(UUID)
        /// Stop capture and throw it away.
        case discardCapture(UUID)
        /// Write the recording folder and copy the video to the clipboard.
        case writeOutputs(UUID)
        case deleteFolder(UUID)
        /// Remove the canvas and HUD. The camera stays up while a recording is being finished.
        case teardownUI(keepCamera: Bool)
        case hideCamera
        case showToast(Toast)
    }

    public private(set) var phase: Phase = .idle

    public init() {}

    /// Whether the recording UI is (or should be) on screen.
    public var isActive: Bool {
        switch phase {
        case .starting, .recording: return true
        default: return false
        }
    }

    /// Whether any recording work is still in progress (including finishing or discarding).
    public var isBusy: Bool { phase != .idle }

    /// Whether a stopped take is still flushing and writing files to disk.
    public var isFinishing: Bool {
        if case .finishing = phase { return true }
        return false
    }

    /// The id of the recording whose capture is running or being set up, if any.
    public var currentID: UUID? {
        switch phase {
        case .idle: return nil
        case .starting(let id), .recording(let id), .finishing(let id), .discarding(let id): return id
        }
    }

    public mutating func handle(_ event: Event) -> [Effect] {
        switch (phase, event) {
        case (.idle, .userToggle(let id)):
            phase = .starting(id)
            return [.startCapture(id)]

        case (.starting(let id), .userToggle), (.starting(let id), .userStop):
            // Nothing has been recorded yet: drop it, and clean up once the start result arrives.
            phase = .discarding(id)
            return [.teardownUI(keepCamera: false), .showToast(.tooShort)]

        case (.starting(let id), .userDiscard):
            phase = .discarding(id)
            return [.teardownUI(keepCamera: false)]

        case (.starting(let id), .captureStarted(let started)) where started == id:
            phase = .recording(id)
            return []

        case (.starting(let id), .captureFailed(let failed)) where failed == id:
            phase = .idle
            return [.teardownUI(keepCamera: false), .deleteFolder(id), .showToast(.startFailed)]

        case (.recording(let id), .userToggle), (.recording(let id), .userStop):
            phase = .finishing(id)
            return [.teardownUI(keepCamera: true), .stopCapture(id)]

        case (.recording(let id), .userDiscard):
            phase = .idle
            return [.teardownUI(keepCamera: false), .discardCapture(id), .deleteFolder(id)]

        case (.recording(let id), .streamStopped(let stopped)) where stopped == id:
            phase = .finishing(id)
            return [.teardownUI(keepCamera: false), .showToast(.streamEnded), .stopCapture(id)]

        case (.finishing(let id), .finished(let done, let saved)) where done == id:
            phase = .idle
            return saved
                ? [.hideCamera, .writeOutputs(id), .showToast(.saved)]
                : [.hideCamera, .deleteFolder(id), .showToast(.tooShort)]

        case (.discarding(let id), .captureStarted(let started)) where started == id:
            phase = .idle
            return [.hideCamera, .discardCapture(id), .deleteFolder(id)]

        case (.discarding(let id), .captureFailed(let failed)) where failed == id:
            phase = .idle
            return [.hideCamera, .deleteFolder(id)]

        case (_, .captureStarted(let stale)):
            // A capture this machine no longer wants (should not happen, but never leave one running).
            return [.discardCapture(stale), .deleteFolder(stale)]

        case (_, .captureFailed(let stale)) where stale != currentID:
            return [.deleteFolder(stale)]

        default:
            // Double stops, toggles while finishing, and events for other recordings change nothing.
            return []
        }
    }
}
