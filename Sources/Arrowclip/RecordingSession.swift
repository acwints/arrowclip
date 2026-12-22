import AVFoundation
import AppKit
import CoreGraphics
import ArrowclipCore
import SwiftUI

/// One recording at a time: a click-through drawing canvas over the display, a HUD pill (left out of the
/// video), the webcam bubble and the screen recorder. `RecordingLifecycle` decides what happens on each
/// user action and capture result; this class carries out its effects.
/// - Hold Shift to draw freehand or Shift and Command to draw a rectangle, then move the pointer.
/// - Press Option, Shift, and D to toggle click-and-drag drawing.
/// - Stopping writes the recording folder (see `RecordingStore`) and copies the `.mp4` to the clipboard.
@MainActor
final class RecordingSession {
    var protectedFolders: (() -> [URL])?
    var onIdle: (() -> Void)?
    var onActiveChanged: ((Bool) -> Void)?
    var onPermissionRequired: (() -> Void)?
    var onRecordingSaved: ((URL) -> Void)?
    let store = RecordingStore()

    var isActive: Bool { preview != nil || lifecycle.isActive }
    var isBusy: Bool { preview != nil || lifecycle.isBusy }
    var isFinishing: Bool { lifecycle.isFinishing }
    var canDraw: Bool { state != nil }
    var isDrawModeLocked: Bool { state?.drawModeLocked ?? false }
    var recordMenuTitle: String {
        if preview != nil { return countdown == nil ? "Cancel Recording Setup" : "Cancel Countdown" }
        if lifecycle.isFinishing { return "Saving Recording…" }
        return lifecycle.isActive ? "Stop Recording" : "Record Desktop"
    }

    private var lifecycle = RecordingLifecycle()
    private var idleWaiters: [@MainActor () -> Void] = []
    private struct Take {
        var folder: URL
        var startedAt: Date
        var format: CaptureFormat
        let creatorLayout: CreatorLayout
        var source: (app: String, bundleID: String, title: String)?
        let captionsEnabled: Bool
        var result: FinishedRecording?
    }
    private struct PreviewDisplay {
        let screen: NSScreen
        let displayID: CGDirectDisplayID
        let displayFrame: CGRect
    }
    private struct CaptureSelection {
        let screen: NSScreen
        let displayID: CGDirectDisplayID
        let displayFrame: CGRect
        let captureFrame: CGRect
        let format: CaptureFormat
        let creatorLayout: CreatorLayout
        var previewWindowIDs: Set<CGWindowID>
    }
    private var takes: [UUID: Take] = [:]
    private var copyIsReady = false
    private var copyTask: Task<Void, Never>?
    private var waitsForRecord = false
    private var lastSavedDuration: Double = 0
    private var lastSavedBytes: Int64 = 0
    private var lastCustomFrame: CGRect?
    private var preview: CapturePreview?
    private var previewDisplay: PreviewDisplay?
    private var countdown: Task<Void, Never>?

    private let recorder = ScreenRecorder()
    private let camera = CameraBubble()
    private var canvasPanel: LiveOverlayPanel?
    private var spotlightPanel: LiveOverlayPanel?
    private var hudPanel: LiveOverlayPanel?
    private var framePanel: LiveOverlayPanel?
    private weak var canvasView: AnnotatorCanvasView?
    private var state: AnnotatorState?

    private var elapsedTimer: Timer?
    private var recordingStartedAt: Date?
    private var pointerTimer: Timer?
    private var pointerStartPoint: CGPoint?

    private var toastPanel: NSPanel?
    private var toastHideWork: DispatchWorkItem?

    init() {
        recorder.onCaptionError = { [weak self] message in self?.showToast(message) }
        recorder.onStreamStopped = { [weak self] in
            guard let self, let id = self.lifecycle.currentID else { return }
            self.send(.streamStopped(id))
        }
    }

    /// Opens framing with an immediate countdown in `format`, switches format during countdown, or stops recording.
    func toggle(format: CaptureFormat = .wide) {
        if let preview {
            if preview.currentFormat != format {
                preview.setFormat(format)
            } else {
                cancelPreparation()
            }
        } else if lifecycle.phase == .idle {
            showPreview(format: format)
        } else {
            send(.userToggle(newID: UUID()))
        }
    }

    /// Cancels framing and countdown, or saves the recording in progress.
    func finish() {
        if preview != nil { cancelPreparation() } else { send(.userStop) }
    }

    func cancel() {
        if preview != nil { cancelPreparation() } else { send(.userDiscard) }
    }

    /// Saves an in-progress recording (or discards an unstarted one) before quitting.
    /// Returns true if asynchronous finalization is in flight and `completion` will run when done.
    func finishForQuit(completion: @escaping @MainActor () -> Void) -> Bool {
        if preview != nil {
            cancelPreparation()
            return false
        }
        guard lifecycle.isBusy else { return false }
        var finished = false
        let notify: @MainActor () -> Void = {
            guard !finished else { return }
            finished = true
            completion()
        }
        idleWaiters.append(notify)
        switch lifecycle.phase {
        case .recording:
            send(.userStop)
        case .starting:
            send(.userDiscard)
        case .finishing, .discarding, .idle:
            break
        }
        if !lifecycle.isBusy {
            notifyIdleWaiters()
            return false
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(10))
            notify()
        }
        return true
    }

    func prepareRecording() {
        guard !isBusy else { return }
        showPreview(format: .portrait, waitsForRecord: true)
    }

    private func showPreview(format: CaptureFormat, waitsForRecord: Bool = false) {
        guard CGPreflightScreenCaptureAccess() else {
            onPermissionRequired?()
            return
        }
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main,
              let displayID = Self.displayID(for: screen) else {
            showToast("Could not find a display to record")
            return
        }
        previewDisplay = PreviewDisplay(screen: screen, displayID: displayID, displayFrame: screen.frame)
        self.waitsForRecord = waitsForRecord
        let preview = CapturePreview(
            screen: screen,
            format: format,
            initialCustomFrame: lastCustomFrame,
            layout: .standard(camera: Config.load().camera),
            waitsForRecord: waitsForRecord,
            onLayoutChanged: { [weak self] in
                if self?.countdown != nil { self?.restartCountdown() }
            },
            onStartNow: { [weak self] in self?.commitPreview() },
            onCancel: { [weak self] in self?.cancelPreparation() },
            onFormatChanged: { [weak self] newFormat in
                guard let self else { return }
                if self.waitsForRecord { return }
                if newFormat == .custom {
                    self.pauseCountdown()
                    self.preview?.showCustomHint()
                } else {
                    self.restartCountdown()
                }
            },
            onAdjusted: { [weak self] in self?.restartCountdown() },
            onDragChanged: { [weak self] dragging in
                guard let self else { return }
                if dragging {
                    self.pauseCountdown()
                    self.preview?.hideHint()
                } else {
                    self.restartCountdown()
                }
            }
        )
        self.preview = preview
        preview.show()
        onActiveChanged?(true)
        if waitsForRecord { return }
        if format == .custom {
            preview.showCustomHint()
        } else {
            restartCountdown()
        }
    }

    private func pauseCountdown() {
        countdown?.cancel()
        countdown = nil
        preview?.hideCountdown()
    }

    private func restartCountdown() {
        countdown?.cancel()
        countdown = nil
        guard let preview, !waitsForRecord else { return }
        countdown = Task { [weak self] in
            let clock = ContinuousClock()
            let start = clock.now
            do {
                for seconds in stride(from: 2, through: 1, by: -1) {
                    try Task.checkCancellation()
                    preview.showCountdown(seconds)
                    try await clock.sleep(until: start + .seconds(3 - seconds))
                }
                try Task.checkCancellation()
            } catch { return }
            self?.commitPreview()
        }
    }

    private func commitPreview() {
        guard let preview, let display = previewDisplay else { return }
        countdown?.cancel()
        countdown = nil
        guard NSScreen.screens.contains(where: {
            Self.displayID(for: $0) == display.displayID && $0.frame == display.displayFrame
        }) else {
            cancelPreparation()
            showToast("The display changed. Choose a recording frame again.")
            return
        }
        let capture = CaptureSelection(
            screen: display.screen,
            displayID: display.displayID,
            displayFrame: display.displayFrame,
            captureFrame: preview.currentCaptureFrame,
            format: preview.currentFormat,
            creatorLayout: preview.creatorLayout,
            previewWindowIDs: preview.windowIDs
        )
        if preview.currentFormat == .custom {
            lastCustomFrame = preview.currentCaptureFrame
        }
        preview.close()
        self.preview = nil
        self.previewDisplay = nil
        send(.userToggle(newID: UUID()), selection: capture)
    }

    private func cancelPreparation() {
        guard let preview else { return }
        countdown?.cancel()
        countdown = nil
        self.preview = nil
        self.previewDisplay = nil
        preview.close()
        onActiveChanged?(false)
        onIdle?()
    }

    private static func displayID(for screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    func toggleDrawMode() {
        guard let state else { return }
        canvasView?.endPointerStroke()
        pointerStartPoint = nil
        state.pointerDrawingKind = nil
        state.drawModeLocked.toggle()
    }

    // MARK: - Lifecycle effects

    private func send(_ event: RecordingLifecycle.Event, selection: CaptureSelection? = nil) {
        for effect in lifecycle.handle(event) { perform(effect, selection: selection) }
        if !lifecycle.isBusy {
            onIdle?()
            notifyIdleWaiters()
        }
    }

    private func notifyIdleWaiters() {
        let waiters = idleWaiters
        idleWaiters.removeAll()
        for waiter in waiters { waiter() }
    }

    private func perform(_ effect: RecordingLifecycle.Effect, selection: CaptureSelection?) {
        switch effect {
        case .startCapture(let id):
            guard let selection else { send(.captureFailed(id)); return }
            beginCapture(id, selection: selection)
        case .stopCapture(let id):
            takes[id]?.source = Self.frontWindow()
            Task { [weak self] in
                guard let self else { return }
                let result = await self.recorder.stop()
                self.takes[id]?.result = result
                self.send(.finished(id, saved: result != nil))
            }
        case .discardCapture:
            recorder.discard()
        case .writeOutputs(let id):
            writeOutputs(id)
        case .deleteFolder(let id):
            guard let take = takes.removeValue(forKey: id) else { return }
            // The recorder deletes its partial video asynchronously; give it a moment before removing the folder.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { try? FileManager.default.removeItem(at: take.folder) }
        case .teardownUI(let keepCamera):
            teardown(keepCamera: keepCamera)
        case .hideCamera:
            camera.hide()
            hideDrawingOverlays()
        case .showToast(let toast):
            switch toast {
            case .tooShort: showToast("Recording too short — nothing saved")
            case .startFailed: showToast("Could not start screen recording — check Screen Recording permission")
            case .streamEnded: showToast("Screen sharing stopped — saving the recording")
            case .saved:
                guard copyIsReady else {
                    showToast("Preparing video…")
                    return
                }
                let secs = max(1, Int(lastSavedDuration.rounded()))
                let time = String(format: "%d:%02d", secs / 60, secs % 60)
                let mb = Double(lastSavedBytes) / 1_000_000
                let size = mb >= 1 ? String(format: " · %.0f MB", mb) : ""
                if lastSavedBytes > 50_000_000 {
                    showToast("Video copied (\(time)\(size)) — large file, ⌥⇧L for a link")
                } else {
                    showToast("Video copied (\(time)\(size)) — ⌘V to paste, ⌥⇧L for a link")
                }
            }
        }
    }

    private func beginCapture(_ id: UUID, selection: CaptureSelection) {
        let now = Date()
        guard let folder = try? store.makeFolder(date: now) else {
            send(.captureFailed(id))
            return
        }
        let screen = selection.screen
        let captureFrame = selection.captureFrame
        let layout = selection.creatorLayout
        let cfg = Config.load()
        takes[id] = Take(folder: folder, startedAt: now, format: selection.format, creatorLayout: layout,
                         captionsEnabled: cfg.liveCaptions)
        showRecordingUI(on: screen, canvasFrame: captureFrame, showsFrame: selection.format != .wide)

        // Exclude the setup and controls. The drawing, spotlight, captions, and webcam are recorded.
        let excludedIDs = Set(
            [hudPanel?.windowNumber, toastPanel?.windowNumber, framePanel?.windowNumber]
                .compactMap { $0 }
                .filter { $0 > 0 }
                .map { CGWindowID($0) }
        ).union(selection.previewWindowIDs)
        let scale = screen.backingScaleFactor
        let videoURL = folder.appendingPathComponent(RecordingStore.videoName)
        let cameraLevel = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 9)

        Task { [weak self] in
            guard let self else { return }
            @Sendable @MainActor func showCamera() async -> Bool {
                await self.camera.show(in: captureFrame, format: selection.format, showCaptions: cfg.liveCaptions,
                                       creatorLayout: layout, level: cameraLevel, backdrop: cfg.blackBackground,
                                       studioLight: cfg.studioLight, logoPath: cfg.logoPath)
            }
            // Split has nothing to show in its top half without a camera. Other layouts record regardless.
            if layout == .split {
                let shown = await showCamera()
                guard shown, self.lifecycle.phase == .starting(id) else {
                    self.send(.captureFailed(id))
                    if !shown { self.showToast("Camera unavailable — allow Camera access or choose another layout") }
                    return
                }
            }
            async let cameraShown: Bool = layout == .bubble ? showCamera() : true
            let started = await self.recorder.start(
                outputURL: videoURL,
                copyURL: folder.appendingPathComponent(RecordingStore.copyName),
                edit: CreatorEdit(layout: layout, cues: [], captionsEnabled: cfg.liveCaptions),
                format: selection.format,
                displayID: selection.displayID,
                displayFrame: selection.displayFrame,
                captureFrame: captureFrame,
                backingScale: scale,
                excludedWindowIDs: excludedIDs
            )
            let shown = await cameraShown
            self.send(started ? .captureStarted(id) : .captureFailed(id))
            if self.lifecycle.phase == .recording(id) {
                if !shown { self.showToast("Camera unavailable — check Camera permission in System Settings") }
                self.state?.micAuthorized = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
            } else {
                // The user stopped or discarded while the camera was still opening.
                self.camera.hide()
            }
        }
    }

    private func writeOutputs(_ id: UUID) {
        guard let take = takes.removeValue(forKey: id), let recorded = take.result else { return }
        let source = take.source ?? ("Screen", "", "")
        var info = RecordingInfo(
            createdAt: take.startedAt,
            durationSeconds: recorded.durationSeconds,
            sourceApp: source.app,
            sourceBundleID: source.bundleID,
            sourceWindowTitle: source.title,
            transcript: recorded.transcript,
            captureFormat: take.format
        )
        info.creatorLayout = take.creatorLayout
        info.originalCaptions = recorded.cues
        info.captionsEnabled = take.captionsEnabled
        let folder = take.folder
        copyIsReady = false
        copyTask?.cancel()
        do {
            try store.finish(folder: take.folder, info: info, contactSheetJPEG: recorded.contactSheetJPEG)
            store.prune(protecting: protectedFolders?() ?? [])
            onRecordingSaved?(take.folder)
        } catch {
            Log.write("session: could not write recording files: \(error)")
        }

        let recipe = RenderedClip.Recipe(info: info, details: RecordingLibraryDetails())
        if recorded.copyReady { try? RenderedClip.markCurrent(in: folder, recipe: recipe) }
        if let file = RenderedClip.ready(in: folder, recipe: recipe) {
            placeOnClipboard(file, duration: recorded.durationSeconds)
            return
        }
        // The live copy failed or missed the speech, so render it now.
        copyTask = Task { [weak self] in
            let rendered = try? await RenderedClip.file(in: folder, info: info, details: RecordingLibraryDetails())
            guard let self, !Task.isCancelled else { return }
            self.placeOnClipboard(rendered ?? recorded.videoURL, duration: recorded.durationSeconds)
            if rendered == nil {
                self.showToast("Video copied without captions — ⌘V to paste")
            } else {
                self.perform(.showToast(.saved), selection: nil)
            }
        }
    }

    private func placeOnClipboard(_ file: URL, duration: Double) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([file as NSURL])
        lastSavedDuration = duration
        lastSavedBytes = Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        copyIsReady = true
    }

    private func showRecordingUI(on screen: NSScreen, canvasFrame: CGRect, showsFrame: Bool) {
        recordingStartedAt = Date()

        let st = AnnotatorState()
        st.micAuthorized = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        st.onInteractivityChanged = { [weak self] in
            self?.syncCanvasInteractivity()
        }
        state = st

        if showsFrame {
            let outline = RecordingFrameView(frame: NSRect(origin: .zero, size: screen.frame.size))
            outline.captureFrame = canvasFrame.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
            framePanel = showDrawingOverlay(outline, in: screen.frame, levelOffset: 7)
        }

        let bounds = NSRect(origin: .zero, size: canvasFrame.size)
        let mask = SpotlightMaskView(frame: bounds)
        spotlightPanel = showDrawingOverlay(mask, in: canvasFrame, levelOffset: 8)

        let canvas = AnnotatorCanvasView(frame: bounds, state: st)
        canvas.autoresizingMask = [.width, .height]
        canvas.onSpotlightChanged = { [weak mask] rect in mask?.spotlight = rect }
        canvas.onStrokeEnded = { [weak self] in
            self?.recorder.noteAnnotationChanged()
            self?.syncCanvasInteractivity()
        }
        canvasPanel = showDrawingOverlay(canvas, in: canvasFrame, levelOffset: 10)
        canvasView = canvas

        // Draggable HUD pill, left out of the video.
        let hudView = NSHostingView(rootView: AnnotatorHUDView(
            state: st,
            onUndo: { [weak canvas] in canvas?.undo() },
            onClear: { [weak canvas] in canvas?.clear() },
            onStop: { [weak self] in self?.finish() },
            onDiscard: { [weak self] in self?.cancel() }
        ))
        hudView.layoutSubtreeIfNeeded()
        let fitting = hudView.fittingSize
        let hudW = ceil(fitting.width) + 4
        let hudH = max(36, ceil(fitting.height))
        let hudRect = NSRect(
            x: screen.visibleFrame.midX - hudW / 2,
            y: screen.visibleFrame.maxY - hudH - 14,
            width: hudW,
            height: hudH
        )
        let hudWin = LiveOverlayPanel(
            contentRect: hudRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        hudWin.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 11)
        hudWin.isOpaque = false
        hudWin.backgroundColor = .clear
        hudWin.hasShadow = true
        hudWin.ignoresMouseEvents = false
        hudWin.isMovableByWindowBackground = true
        hudWin.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        hudWin.contentView = hudView
        hudWin.orderFrontRegardless()
        hudPanel = hudWin

        onActiveChanged?(true)
        startPointerPolling()
        syncCanvasInteractivity()
        startElapsedTimer()
    }

    private func showDrawingOverlay(_ view: NSView, in frame: CGRect, levelOffset: Int) -> LiveOverlayPanel {
        let panel = LiveOverlayPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                     backing: .buffered, defer: false)
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + levelOffset)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = view
        panel.orderFrontRegardless()
        return panel
    }

    func showToast(_ message: String) {
        toastHideWork?.cancel()
        toastPanel?.orderOut(nil)

        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        let view = NSHostingView(rootView: AnnotatorToastView(message: message))
        let fitting = view.fittingSize
        let width = max(260, min(480, fitting.width + 20))
        let height = max(34, fitting.height + 8)

        let frame: NSRect
        if let sf = screen?.visibleFrame {
            frame = NSRect(x: sf.midX - width / 2, y: sf.maxY - height - 24, width: width, height: height)
        } else {
            frame = NSRect(x: 400, y: 700, width: width, height: height)
        }

        let p = NSPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = .statusBar
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.ignoresMouseEvents = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.contentView = view
        p.orderFrontRegardless()
        toastPanel = p

        let work = DispatchWorkItem { [weak self] in
            self?.toastPanel?.orderOut(nil)
            self?.toastPanel = nil
        }
        toastHideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: work)
    }

    // MARK: - Interactivity, Modifier Drawing & Elapsed Timer

    private func startElapsedTimer() {
        elapsedTimer?.invalidate()
        let t = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let started = self.recordingStartedAt else { return }
                self.state?.elapsedSeconds = Int(Date().timeIntervalSince(started))
            }
        }
        RunLoop.main.add(t, forMode: .common)
        elapsedTimer = t
    }

    /// Polls the modifier keys and pointer at 60 Hz. Unlike global event monitors this needs no
    /// Accessibility or Input Monitoring permission.
    private func startPointerPolling() {
        stopPointerPolling()
        let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollPointer() }
        }
        RunLoop.main.add(t, forMode: .common)
        pointerTimer = t
    }

    private func stopPointerPolling() {
        pointerTimer?.invalidate()
        pointerTimer = nil
        pointerStartPoint = nil
    }

    private func pollPointer() {
        guard let state, !state.drawModeLocked, let canvas = canvasView else { return }
        let kind = NSEvent.modifierFlags.annotationKind
        let point = canvasPoint(fromScreen: NSEvent.mouseLocation)
        if state.pointerDrawingKind != kind {
            canvas.endPointerStroke()
            state.pointerDrawingKind = kind
            pointerStartPoint = kind == nil ? nil : point
        }
        guard let kind, let point else { return }
        if !canvas.isDraggingStroke {
            let start = pointerStartPoint ?? point
            pointerStartPoint = start
            let dx = point.x - start.x
            let dy = point.y - start.y
            guard dx * dx + dy * dy >= 9 else { return }
            canvas.beginPointerStroke(at: start, kind: kind)
        }
        canvas.extendPointerStroke(to: point)
    }

    private func canvasPoint(fromScreen screenPoint: NSPoint) -> CGPoint? {
        guard let panel = canvasPanel, let view = canvasView else { return nil }
        let winPt = panel.convertPoint(fromScreen: screenPoint)
        let point = view.convert(winPt, from: nil)
        return view.bounds.contains(point) ? point : nil
    }

    private func syncCanvasInteractivity() {
        guard let canvasPanel, let state else { return }
        canvasPanel.ignoresMouseEvents = !state.drawModeLocked
        canvasView?.needsDisplay = true
        canvasPanel.invalidateCursorRects(for: canvasView ?? NSView())
    }

    private func teardown(keepCamera: Bool) {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        recordingStartedAt = nil
        stopPointerPolling()
        if keepCamera {
            canvasView?.endPointerStroke()
            canvasPanel?.ignoresMouseEvents = true
        } else {
            camera.hide()
            hideDrawingOverlays()
        }
        hudPanel?.orderOut(nil)
        hudPanel = nil
        framePanel?.orderOut(nil)
        framePanel = nil
        state = nil
        onActiveChanged?(false)
    }

    private func hideDrawingOverlays() {
        canvasPanel?.orderOut(nil)
        canvasPanel = nil
        spotlightPanel?.orderOut(nil)
        spotlightPanel = nil
        canvasView = nil
    }

    /// The frontmost app and its frontmost window title. Window titles come from the window list,
    /// which macOS only fills in when Screen Recording is granted.
    private static func frontWindow() -> (app: String, bundleID: String, title: String) {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() else {
            return ("Screen", "", "")
        }
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let title = windows.first {
            ($0[kCGWindowOwnerPID as String] as? pid_t) == app.processIdentifier
                && ($0[kCGWindowLayer as String] as? Int) == 0
        }?[kCGWindowName as String] as? String
        return (app.localizedName ?? "Screen", app.bundleIdentifier ?? "", title ?? "")
    }
}

private extension NSEvent.ModifierFlags {
    var annotationKind: AnnotationStroke.Kind? {
        let relevant = intersection([.shift, .option, .command, .control])
        if relevant == [.shift, .command] { return .rectangle }
        if relevant == .shift { return .freehand }
        return nil
    }
}

// MARK: - Non-activating floating panel (never steals focus from apps underneath)

private final class LiveOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: - Observable toolbar state

@MainActor
final class AnnotatorState: ObservableObject {
    @Published var drawModeLocked: Bool = false { didSet { onInteractivityChanged?() } }
    @Published var pointerDrawingKind: AnnotationStroke.Kind? { didSet { onInteractivityChanged?() } }
    @Published var spotlightEnabled = true
    @Published var strokeCount: Int = 0
    @Published var elapsedSeconds: Int = 0
    @Published var micAuthorized: Bool = false

    var onInteractivityChanged: (() -> Void)?

    var isDrawingActive: Bool { drawModeLocked || pointerDrawingKind != nil }

    var elapsedLabel: String {
        String(format: "%d:%02d", elapsedSeconds / 60, elapsedSeconds % 60)
    }
}

// MARK: - Transparent High-FPS CoreGraphics Drawing Canvas (no border so .mp4 stays pristine)

@MainActor
final class AnnotatorCanvasView: NSView {
    private let state: AnnotatorState
    private var strokes: [(id: UUID, drawing: AnnotationStroke)] = []
    private var activeStroke: AnnotationStroke?
    private var visibleSpotlight: CGRect?

    var isDraggingStroke: Bool { activeStroke != nil }
    var onStrokeEnded: (() -> Void)?
    var onSpotlightChanged: ((CGRect?) -> Void)?

    init(frame: NSRect, state: AnnotatorState) {
        self.state = state
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        if state.isDrawingActive {
            addCursorRect(bounds, cursor: .crosshair)
        }
    }

    func undo() {
        guard !strokes.isEmpty else { return }
        strokes.removeLast()
        state.strokeCount = strokes.count
        refreshDrawing()
        onStrokeEnded?()
    }

    func clear() {
        guard !strokes.isEmpty || activeStroke != nil else { return }
        strokes.removeAll()
        activeStroke = nil
        state.strokeCount = 0
        refreshDrawing()
        onStrokeEnded?()
    }

    func beginPointerStroke(at pt: CGPoint, kind: AnnotationStroke.Kind) {
        let style: AnnotationStroke.Kind = kind == .rectangle && state.spotlightEnabled ? .spotlight : kind
        activeStroke = AnnotationStroke(points: [pt], kind: style)
        refreshDrawing()
    }

    func extendPointerStroke(to pt: CGPoint) {
        guard var s = activeStroke, let start = s.points.first, let last = s.points.last else { return }
        if s.kind != .freehand {
            guard pt != last else { return }
            s.points = [start, pt]
        } else {
            let dx = pt.x - last.x
            let dy = pt.y - last.y
            guard dx * dx + dy * dy >= 4 else { return }
            s.points.append(pt)
        }
        activeStroke = s
        refreshDrawing()
    }

    func endPointerStroke() {
        if let s = activeStroke {
            if s.isComplete {
                let id = UUID()
                strokes.append((id, s))
                state.strokeCount = strokes.count
                DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(3)) { [weak self] in
                    self?.expireStroke(id)
                }
            }
            activeStroke = nil
            refreshDrawing()
            onStrokeEnded?()
        }
    }

    private func expireStroke(_ id: UUID) {
        guard let index = strokes.firstIndex(where: { $0.id == id }) else { return }
        strokes.remove(at: index)
        state.strokeCount = strokes.count
        refreshDrawing()
    }

    private func refreshDrawing() {
        needsDisplay = true
        let inProgress = activeStroke?.kind == .spotlight ? activeStroke?.rectangle : nil
        let spotlight = inProgress ?? strokes.last(where: { $0.drawing.kind == .spotlight })?.drawing.rectangle
        guard visibleSpotlight != spotlight else { return }
        visibleSpotlight = spotlight
        onSpotlightChanged?(spotlight)
    }

    override func mouseDown(with event: NSEvent) {
        beginPointerStroke(at: convert(event.locationInWindow, from: nil), kind: event.modifierFlags.annotationKind ?? .freehand)
    }

    override func mouseDragged(with event: NSEvent) {
        extendPointerStroke(to: convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        if let stroke = activeStroke, stroke.kind != .freehand {
            extendPointerStroke(to: convert(event.locationInWindow, from: nil))
        }
        endPointerStroke()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)
        var drawings = strokes.map(\.drawing)
        if let activeStroke { drawings.append(activeStroke) }
        FrameImages.drawStrokes(drawings, in: ctx)
    }
}

@MainActor
private final class SpotlightMaskView: NSView {
    var spotlight: CGRect? { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(dirtyRect)
        if let spotlight { FrameImages.drawSpotlight(around: spotlight, within: bounds, in: ctx) }
    }
}

/// Shows what is in the video while recording Portrait or Custom. Everything is drawn outside the
/// captured area, so it can never appear in the video.
final class RecordingFrameView: NSView {
    var captureFrame = CGRect.zero { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)
        ctx.addRect(bounds)
        ctx.addRect(captureFrame.insetBy(dx: -1, dy: -1))
        ctx.clip(using: .evenOdd)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.35).cgColor)
        ctx.fill(bounds)
        ctx.setStrokeColor(NSColor.systemRed.cgColor)
        ctx.setLineWidth(3)
        ctx.stroke(captureFrame.insetBy(dx: -2.5, dy: -2.5))
    }
}

// MARK: - Floating Draggable Recording HUD & Toast (excluded from .mp4)

private struct AnnotatorHUDView: View {
    @ObservedObject var state: AnnotatorState
    let onUndo: () -> Void
    let onClear: () -> Void
    let onStop: () -> Void
    let onDiscard: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            // Live recording dot + timer + mic indicator
            HStack(spacing: 5) {
                Circle()
                    .fill(Color.red)
                    .frame(width: 8, height: 8)
                Text(state.elapsedLabel)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.primary)
                Image(systemName: state.micAuthorized ? "mic.fill" : "mic.slash")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(state.micAuthorized ? Color.red.opacity(0.85) : .secondary)
            }

            Divider().frame(height: 14)

            // Modifier drawing shortcuts and active state
            HStack(spacing: 4) {
                Image(systemName: "scribble.variable")
                    .font(.system(size: 10.5, weight: .semibold))
                Text(state.spotlightEnabled ? "⇧ Draw · ⇧⌘ Spotlight" : "⇧ Draw · ⇧⌘ Rectangle")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
            }
            .foregroundStyle(state.isDrawingActive ? Color(red: 0.98, green: 0.27, blue: 0.22) : .secondary)

            Toggle(isOn: $state.spotlightEnabled) {
                Label("Spotlight", systemImage: "viewfinder")
                    .labelStyle(.iconOnly)
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .help("Dim Outside the Next Rectangle")

            // Undo & clear strokes
            HStack(spacing: 7) {
                Button(action: onUndo) {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.plain)
                .disabled(state.strokeCount == 0)
                .opacity(state.strokeCount == 0 ? 0.3 : 0.85)
                .help("Undo stroke")

                Button(action: onClear) {
                    Image(systemName: "trash")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.plain)
                .disabled(state.strokeCount == 0)
                .opacity(state.strokeCount == 0 ? 0.3 : 0.85)
                .help("Clear drawings")
            }

            Divider().frame(height: 14)

            Button(action: onStop) {
                HStack(spacing: 4) {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 8.5, weight: .bold))
                    Text("Stop · esc")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(Capsule(style: .continuous).fill(Color.red))
            }
            .buttonStyle(.plain)

            Button(action: onDiscard) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(3)
            }
            .buttonStyle(.plain)
            .help("Discard recording")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .fixedSize(horizontal: true, vertical: true)
        .background(
            Capsule(style: .continuous)
                .fill(.ultraThickMaterial)
                .shadow(color: .black.opacity(0.24), radius: 12, y: 5)
        )
        .overlay(
            Capsule(style: .continuous)
                .stroke(Color.primary.opacity(0.14), lineWidth: 0.75)
        )
    }
}

private struct AnnotatorToastView: View {
    let message: String

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "video.fill")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(Color.accentColor)
            Text(message)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(
            Capsule(style: .continuous)
                .fill(.ultraThickMaterial)
        )
        .overlay(
            Capsule(style: .continuous)
                .stroke(Color.primary.opacity(0.14), lineWidth: 0.75)
        )
    }
}
