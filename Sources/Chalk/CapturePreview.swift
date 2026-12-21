import AppKit
import Carbon.HIToolbox
import ChalkCore

/// A local framing guide and live countdown that comes down before ScreenCaptureKit starts.
@MainActor
final class CapturePreview: NSObject {
    private let panel: CapturePreviewPanel
    private let guide: CaptureGuideView
    private let screenArea: CGRect
    private let usableArea: CGRect
    private let onChooseLayout: () -> Void
    private let onStartNow: () -> Void
    private let onCancel: () -> Void
    private let onFormatChanged: (CaptureFormat) -> Void
    private let onAdjusted: () -> Void
    private let onDragChanged: (Bool) -> Void
    private let formats = NSSegmentedControl(labels: ["Desktop", "Portrait", "Custom"], trackingMode: .selectOne, target: nil, action: nil)
    private let layouts = NSSegmentedControl(labels: CreatorLayout.allCases.map { $0.rawValue.capitalized },
                                             trackingMode: .selectOne, target: nil, action: nil)
    private(set) var creatorLayout: CreatorLayout?
    private let startNow = NSButton(title: "Start Now", target: nil, action: nil)
    private let controls = NSStackView()
    private let toolbar = NSVisualEffectView()
    private let countdown = NSTextField(labelWithString: "")
    private let countdownBadge = NSVisualEffectView()
    private let hintLabel = NSTextField(labelWithString: "")
    private let hintBadge = NSVisualEffectView()
    private var format: CaptureFormat
    private var center: CGPoint
    private var customFrame: CGRect
    private var captureFrame: CGRect
    private var isClosed = false

    var currentFormat: CaptureFormat { format }
    var currentCaptureFrame: CGRect { captureFrame }

    var windowIDs: Set<CGWindowID> {
        panel.windowNumber > 0 ? [CGWindowID(panel.windowNumber)] : []
    }

    init(
        screen: NSScreen,
        format: CaptureFormat,
        initialCustomFrame: CGRect? = nil,
        chooseLayout: Bool,
        onChooseLayout: @escaping () -> Void,
        onStartNow: @escaping () -> Void,
        onCancel: @escaping () -> Void,
        onFormatChanged: @escaping (CaptureFormat) -> Void,
        onAdjusted: @escaping () -> Void,
        onDragChanged: @escaping (Bool) -> Void
    ) {
        let full = screen.frame
        let visible = full.intersection(screen.visibleFrame)
        let usable = visible.isEmpty ? full : visible
        screenArea = full
        usableArea = usable
        self.format = format
        creatorLayout = chooseLayout ? .screen : nil
        self.onChooseLayout = onChooseLayout
        self.onStartNow = onStartNow
        self.onCancel = onCancel
        self.onFormatChanged = onFormatChanged
        self.onAdjusted = onAdjusted
        self.onDragChanged = onDragChanged
        center = CGPoint(x: usable.midX, y: usable.midY)
        if let initialCustomFrame {
            customFrame = VideoGeometry.clampCustomFrame(initialCustomFrame, in: full)
        } else {
            customFrame = VideoGeometry.captureFrame(format: .custom, in: usable)
        }
        captureFrame = format == .custom ? customFrame : VideoGeometry.captureFrame(format: format, in: usable)
        guide = CaptureGuideView(frame: CGRect(origin: .zero, size: full.size))
        panel = CapturePreviewPanel(
            contentRect: full,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        super.init()

        panel.setFrame(full, display: false)
        panel.title = "Recording Preview"
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 11)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = guide
        panel.onCancel = { [weak self] in self?.cancelPressed() }

        guide.onMove = { [weak self] point in self?.move(to: point) }
        guide.onResize = { [weak self] localRect in self?.resizeCustom(to: localRect) }
        guide.onDragChanged = { [weak self] dragging in
            guard let self, !self.isClosed else { return }
            self.onDragChanged(dragging)
        }
        guide.onNudge = { [weak self] in
            guard let self, !self.isClosed else { return }
            self.onAdjusted()
        }
        configureControls()
        updateFrame()
    }

    func show() {
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(guide)
    }

    func setFormat(_ newFormat: CaptureFormat) {
        guard !isClosed, format != newFormat else { return }
        format = newFormat
        formats.selectedSegment = Self.segment(for: format)
        updateFrame()
        panel.makeFirstResponder(guide)
        onFormatChanged(format)
    }

    func showCountdown(_ seconds: Int) {
        guard !isClosed else { return }
        hintBadge.isHidden = true
        countdown.stringValue = String(seconds)
        countdown.setAccessibilityLabel("Recording starts in \(seconds) \(seconds == 1 ? "second" : "seconds")")
        positionCountdownBadge()
        countdownBadge.isHidden = false
    }

    func hideCountdown() {
        guard !isClosed else { return }
        countdownBadge.isHidden = true
    }

    func showCustomHint() {
        guard !isClosed else { return }
        countdownBadge.isHidden = true
        hintLabel.stringValue = "Drag to draw or resize · Return to start"
        positionHintBadge()
        hintBadge.isHidden = false
    }

    func hideHint() {
        guard !isClosed else { return }
        hintBadge.isHidden = true
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true
        panel.orderOut(nil)
    }

    @objc private func startNowPressed() {
        guard !isClosed else { return }
        onStartNow()
    }

    @objc private func cancelPressed() {
        guard !isClosed else { return }
        onCancel()
    }

    @objc private func formatChanged() {
        guard !isClosed else { return }
        let selected = Self.format(for: formats.selectedSegment)
        guard selected != format else {
            panel.makeFirstResponder(guide)
            return
        }
        format = selected
        updateFrame()
        panel.makeFirstResponder(guide)
        onFormatChanged(format)
    }

    private func move(to localPoint: CGPoint) {
        guard !isClosed else { return }
        if format == .portrait {
            center = CGPoint(x: localPoint.x + screenArea.minX, y: localPoint.y + screenArea.minY)
            updateFrame()
        } else if format == .custom {
            let screenCenter = CGPoint(x: localPoint.x + screenArea.minX, y: localPoint.y + screenArea.minY)
            let moved = CGRect(
                x: screenCenter.x - customFrame.width / 2,
                y: screenCenter.y - customFrame.height / 2,
                width: customFrame.width,
                height: customFrame.height
            )
            customFrame = VideoGeometry.clampCustomFrame(moved, in: screenArea)
            updateFrame()
        }
    }

    private func resizeCustom(to localRect: CGRect) {
        guard !isClosed, format == .custom else { return }
        let screenRect = localRect.offsetBy(dx: screenArea.minX, dy: screenArea.minY)
        customFrame = VideoGeometry.clampCustomFrame(screenRect, in: screenArea)
        updateFrame()
    }

    @objc private func showLayouts(_ sender: NSButton) {
        guard !isClosed, creatorLayout == nil else { return }
        onChooseLayout()
        hideHint()
        creatorLayout = .screen
        sender.isHidden = true
        layouts.isHidden = false
        startNow.title = "Record"
        updateFrame()
        panel.makeFirstResponder(guide)
    }

    @objc private func layoutChanged() {
        guard CreatorLayout.allCases.indices.contains(layouts.selectedSegment) else { return }
        creatorLayout = CreatorLayout.allCases[layouts.selectedSegment]
        if creatorLayout == .split { setFormat(.portrait) }
        updateFrame()
        panel.makeFirstResponder(guide)
    }

    private func updateFrame() {
        if creatorLayout == .split && format != .portrait {
            creatorLayout = .screen
            layouts.selectedSegment = 0
        }
        guide.creatorLayout = creatorLayout
        if format == .custom {
            customFrame = VideoGeometry.clampCustomFrame(customFrame, in: screenArea)
            captureFrame = customFrame
        } else {
            captureFrame = VideoGeometry.captureFrame(format: format, in: usableArea, center: center)
            if format == .portrait { center = CGPoint(x: captureFrame.midX, y: captureFrame.midY) }
        }
        let local = captureFrame.offsetBy(dx: -screenArea.minX, dy: -screenArea.minY)
        guide.captureFrame = local
        guide.mode = format == .custom ? .custom : (format == .portrait ? .portrait : .fixed)
        if !countdownBadge.isHidden { positionCountdownBadge() }
        if !hintBadge.isHidden { positionHintBadge() }
    }

    private func positionCountdownBadge() {
        let badgeWidth: CGFloat = 78
        let textHeight = ceil(countdown.fittingSize.height)
        let badgeHeight = textHeight + 16
        countdown.frame = CGRect(x: 0, y: 8, width: badgeWidth, height: textHeight)
        countdownBadge.frame = CGRect(
            x: guide.captureFrame.midX - badgeWidth / 2,
            y: guide.captureFrame.midY - badgeHeight / 2,
            width: badgeWidth, height: badgeHeight
        )
    }

    private func positionHintBadge() {
        let size = hintLabel.fittingSize
        let padX: CGFloat = 14
        let padY: CGFloat = 8
        let width = ceil(size.width) + padX * 2
        let height = ceil(size.height) + padY * 2
        hintLabel.frame = CGRect(x: padX, y: padY, width: ceil(size.width), height: ceil(size.height))
        hintBadge.frame = CGRect(
            x: guide.captureFrame.midX - width / 2,
            y: guide.captureFrame.midY - height / 2,
            width: width, height: height
        )
    }

    private func configureControls() {
        formats.setAccessibilityLabel("Recording Format")
        formats.segmentDistribution = .fillEqually
        for index in 0..<formats.segmentCount {
            formats.setWidth(82, forSegment: index)
        }
        formats.selectedSegment = Self.segment(for: format)
        formats.target = self
        formats.action = #selector(formatChanged)
        startNow.target = self
        startNow.action = #selector(startNowPressed)
        startNow.bezelStyle = .rounded
        startNow.keyEquivalent = "\r"
        panel.defaultButtonCell = startNow.cell as? NSButtonCell
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelPressed))
        cancel.bezelStyle = .rounded
        cancel.keyEquivalent = "\u{1b}"

        controls.orientation = .horizontal
        controls.alignment = .centerY
        controls.spacing = 10
        controls.detachesHiddenViews = true
        controls.addArrangedSubview(formats)
        if creatorLayout == nil {
            let choose = NSButton(title: "Layouts…", target: self, action: #selector(showLayouts(_:)))
            choose.bezelStyle = .rounded
            choose.toolTip = "Choose a layout and edit captions after recording"
            controls.addArrangedSubview(choose)
        } else {
            startNow.title = "Record"
        }
        layouts.isHidden = creatorLayout == nil
        layouts.selectedSegment = 0
        layouts.target = self
        layouts.action = #selector(layoutChanged)
        layouts.setAccessibilityLabel("Recording layout")
        layouts.setToolTip("Camera above the screen in portrait", forSegment: 2)
        layouts.setToolTip("Inset video with an editable background", forSegment: 3)
        controls.addArrangedSubview(layouts)
        controls.addArrangedSubview(cancel)
        controls.addArrangedSubview(startNow)
        applyMaterial(to: toolbar)
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        controls.translatesAutoresizingMaskIntoConstraints = false
        toolbar.addSubview(controls)
        guide.addSubview(toolbar)
        let usableLocal = usableArea.offsetBy(dx: -screenArea.minX, dy: -screenArea.minY)
        NSLayoutConstraint.activate([
            controls.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor, constant: 12),
            controls.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor, constant: -12),
            controls.topAnchor.constraint(equalTo: toolbar.topAnchor, constant: 9),
            controls.bottomAnchor.constraint(equalTo: toolbar.bottomAnchor, constant: -9),
            toolbar.centerXAnchor.constraint(equalTo: guide.centerXAnchor, constant: usableLocal.midX - guide.bounds.midX),
            toolbar.topAnchor.constraint(equalTo: guide.topAnchor, constant: guide.bounds.maxY - usableLocal.maxY + 16)
        ])

        countdown.font = .monospacedDigitSystemFont(ofSize: 48, weight: .semibold)
        countdown.alignment = .center
        applyMaterial(to: countdownBadge)
        countdownBadge.addSubview(countdown)
        guide.addSubview(countdownBadge)
        countdownBadge.isHidden = true

        hintLabel.font = .systemFont(ofSize: 13, weight: .medium)
        hintLabel.alignment = .center
        applyMaterial(to: hintBadge)
        hintBadge.addSubview(hintLabel)
        guide.addSubview(hintBadge)
        hintBadge.isHidden = true
    }

    private func applyMaterial(to background: NSVisualEffectView) {
        background.material = .hudWindow
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 12
        background.layer?.masksToBounds = true
    }

    private static func segment(for format: CaptureFormat) -> Int {
        switch format {
        case .wide: return 0
        case .portrait: return 1
        case .custom: return 2
        }
    }

    private static func format(for segment: Int) -> CaptureFormat {
        switch segment {
        case 1: return .portrait
        case 2: return .custom
        default: return .wide
        }
    }
}

private final class CapturePreviewPanel: NSPanel {
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

private final class CaptureGuideView: NSView {
    enum Mode { case fixed, portrait, custom }

    private enum DragAction {
        case move(offset: CGPoint)
        case drawNew(anchor: CGPoint)
        case resize(edges: EdgeSet, initial: CGRect, start: CGPoint)
    }

    private struct EdgeSet: OptionSet {
        let rawValue: Int
        static let left = EdgeSet(rawValue: 1 << 0)
        static let right = EdgeSet(rawValue: 1 << 1)
        static let bottom = EdgeSet(rawValue: 1 << 2)
        static let top = EdgeSet(rawValue: 1 << 3)
    }

    var creatorLayout: CreatorLayout? { didSet { needsDisplay = true } }
    var captureFrame: CGRect = .zero {
        didSet { if captureFrame != oldValue { updateGuide() } }
    }
    var mode: Mode = .fixed {
        didSet {
            switch mode {
            case .fixed:
                toolTip = nil
            case .portrait:
                toolTip = "Drag the portrait frame or move it with the arrow keys."
            case .custom:
                toolTip = "Drag corners or edges to resize, drag inside to move, or drag outside to draw a new region."
            }
            if mode != oldValue { updateGuide() }
        }
    }
    var onMove: ((CGPoint) -> Void)?
    var onResize: ((CGRect) -> Void)?
    var onDragChanged: ((Bool) -> Void)?
    var onNudge: (() -> Void)?

    private var dragAction: DragAction?
    private let handleGrabRadius: CGFloat = 12

    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)
        // Slightly fill the opening so transparent-window hit testing can start a drag inside it.
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.015).cgColor)
        ctx.fill(bounds)
        ctx.addRect(bounds)
        ctx.addRect(captureFrame)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.45).cgColor)
        ctx.drawPath(using: .eoFill)
        ctx.setLineWidth(2)
        ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
        ctx.stroke(captureFrame.insetBy(dx: 1, dy: 1))

        if let layout = creatorLayout {
            ctx.saveGState()
            if layout.usesCamera {
                let bubble = CaptureOverlayLayout(frame: captureFrame, format: mode == .portrait ? .portrait : .wide)
                let diameter = bubble.cameraFrame(avoidingCaptions: false).width
                let origin = CreatorLayout.bubbleOrigin(in: captureFrame, diameter: diameter)
                let area = layout == .split ? CreatorLayout.cameraRegion(in: captureFrame)
                    : bubble.cameraFrame(avoidingCaptions: true, origin: origin)
                ctx.setFillColor(NSColor.black.withAlphaComponent(0.76).cgColor)
                if layout == .split { ctx.fill(area) } else { ctx.fillEllipse(in: area) }
                let camera = NSImage(systemSymbolName: "video.fill", accessibilityDescription: nil)
                camera?.draw(in: CGRect(x: area.midX - 14, y: area.midY - 10, width: 28, height: 20))
            }
            ctx.setLineWidth(1.5)
            ctx.setLineDash(phase: 0, lengths: [6, 4])
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.85).cgColor)
            ctx.setShadow(offset: .zero, blur: 2, color: NSColor.black.cgColor)
            ctx.stroke(CreatorLayout.safeRegion(in: captureFrame))
            ctx.restoreGState()
        }
        if mode == .custom {
            drawHandles(in: ctx)
            drawDimensionPill()
        }
    }

    private func drawHandles(in ctx: CGContext) {
        let points: [CGPoint] = [
            CGPoint(x: captureFrame.minX, y: captureFrame.minY),
            CGPoint(x: captureFrame.midX, y: captureFrame.minY),
            CGPoint(x: captureFrame.maxX, y: captureFrame.minY),
            CGPoint(x: captureFrame.minX, y: captureFrame.midY),
            CGPoint(x: captureFrame.maxX, y: captureFrame.midY),
            CGPoint(x: captureFrame.minX, y: captureFrame.maxY),
            CGPoint(x: captureFrame.midX, y: captureFrame.maxY),
            CGPoint(x: captureFrame.maxX, y: captureFrame.maxY),
        ]
        let size: CGFloat = 10
        let half = size / 2
        for pt in points {
            let cx = min(max(pt.x, bounds.minX + half), bounds.maxX - half)
            let cy = min(max(pt.y, bounds.minY + half), bounds.maxY - half)
            let rect = CGRect(x: cx - half, y: cy - half, width: size, height: size)
            let path = CGPath(roundedRect: rect, cornerWidth: 3, cornerHeight: 3, transform: nil)
            ctx.addPath(path)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillPath()
            ctx.addPath(path)
            ctx.setLineWidth(1.5)
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.strokePath()
        }
    }

    private func drawDimensionPill() {
        let w = Int(captureFrame.width.rounded())
        let h = Int(captureFrame.height.rounded())
        let text = "\(w) × \(h)"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let str = NSAttributedString(string: text, attributes: attrs)
        let textSize = str.size()
        let padX: CGFloat = 8
        let padY: CGFloat = 4
        let pillW = ceil(textSize.width) + padX * 2
        let pillH = ceil(textSize.height) + padY * 2
        let y = captureFrame.minY >= pillH + 10 ? captureFrame.minY - pillH - 8 : captureFrame.minY + 10
        let x = min(max(captureFrame.midX - pillW / 2, 8), bounds.maxX - pillW - 8)
        let pill = CGRect(x: x, y: y, width: pillW, height: pillH)
        let path = NSBezierPath(roundedRect: pill, xRadius: 6, yRadius: 6)
        NSColor.black.withAlphaComponent(0.72).setFill()
        path.fill()
        str.draw(at: CGPoint(x: pill.minX + padX, y: pill.minY + padY))
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        switch mode {
        case .fixed:
            break
        case .portrait:
            addCursorRect(captureFrame, cursor: .openHand)
        case .custom:
            addCursorRect(bounds, cursor: .crosshair)
            let inner = captureFrame.insetBy(dx: handleGrabRadius, dy: handleGrabRadius)
            if inner.width > 0, inner.height > 0 {
                addCursorRect(inner, cursor: .openHand)
            }
            let r = handleGrabRadius
            addCursorRect(CGRect(x: captureFrame.minX - r, y: captureFrame.minY + r, width: r * 2, height: max(0, captureFrame.height - r * 2)), cursor: .resizeLeftRight)
            addCursorRect(CGRect(x: captureFrame.maxX - r, y: captureFrame.minY + r, width: r * 2, height: max(0, captureFrame.height - r * 2)), cursor: .resizeLeftRight)
            addCursorRect(CGRect(x: captureFrame.minX + r, y: captureFrame.minY - r, width: max(0, captureFrame.width - r * 2), height: r * 2), cursor: .resizeUpDown)
            addCursorRect(CGRect(x: captureFrame.minX + r, y: captureFrame.maxY - r, width: max(0, captureFrame.width - r * 2), height: r * 2), cursor: .resizeUpDown)
        }
    }

    private func hitEdges(at point: CGPoint) -> EdgeSet {
        let r = handleGrabRadius
        let expanded = captureFrame.insetBy(dx: -r, dy: -r)
        guard expanded.contains(point) else { return [] }
        var edges: EdgeSet = []
        if abs(point.x - captureFrame.minX) <= r { edges.insert(.left) }
        else if abs(point.x - captureFrame.maxX) <= r { edges.insert(.right) }
        if abs(point.y - captureFrame.minY) <= r { edges.insert(.bottom) }
        else if abs(point.y - captureFrame.maxY) <= r { edges.insert(.top) }
        return edges
    }

    override func mouseDown(with event: NSEvent) {
        guard mode != .fixed else { return }
        let point = convert(event.locationInWindow, from: nil)
        window?.makeFirstResponder(self)

        switch mode {
        case .fixed:
            return
        case .portrait:
            let offset = captureFrame.contains(point)
                ? CGPoint(x: captureFrame.midX - point.x, y: captureFrame.midY - point.y)
                : .zero
            dragAction = .move(offset: offset)
        case .custom:
            let edges = hitEdges(at: point)
            if !edges.isEmpty {
                dragAction = .resize(edges: edges, initial: captureFrame, start: point)
            } else if captureFrame.contains(point) {
                let offset = CGPoint(x: captureFrame.midX - point.x, y: captureFrame.midY - point.y)
                dragAction = .move(offset: offset)
            } else {
                dragAction = .drawNew(anchor: point)
            }
        }
        onDragChanged?(true)
        if case .move = dragAction {
            mouseDragged(with: event)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragAction else { return }
        let point = convert(event.locationInWindow, from: nil)
        switch dragAction {
        case .move(let offset):
            onMove?(CGPoint(x: point.x + offset.x, y: point.y + offset.y))
        case .drawNew(let anchor):
            let raw = CGRect(
                x: min(anchor.x, point.x),
                y: min(anchor.y, point.y),
                width: abs(point.x - anchor.x),
                height: abs(point.y - anchor.y)
            )
            onResize?(raw)
        case .resize(let edges, let initial, let start):
            let dx = point.x - start.x
            let dy = point.y - start.y
            let minW = min(VideoGeometry.minCustomSize.width, bounds.width)
            let minH = min(VideoGeometry.minCustomSize.height, bounds.height)
            var minX = initial.minX
            var maxX = initial.maxX
            var minY = initial.minY
            var maxY = initial.maxY
            if edges.contains(.left) { minX = min(max(bounds.minX, initial.minX + dx), maxX - minW) }
            if edges.contains(.right) { maxX = max(min(bounds.maxX, initial.maxX + dx), minX + minW) }
            if edges.contains(.bottom) { minY = min(max(bounds.minY, initial.minY + dy), maxY - minH) }
            if edges.contains(.top) { maxY = max(min(bounds.maxY, initial.maxY + dy), minY + minH) }
            onResize?(CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY))
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard dragAction != nil else { return }
        dragAction = nil
        onDragChanged?(false)
    }

    override func keyDown(with event: NSEvent) {
        guard mode != .fixed else { super.keyDown(with: event); return }
        let resize = mode == .custom && event.modifierFlags.contains(.shift)
        switch Int(event.keyCode) {
        case kVK_LeftArrow: adjust(dx: -12, dy: 0, resize: resize)
        case kVK_RightArrow: adjust(dx: 12, dy: 0, resize: resize)
        case kVK_UpArrow: adjust(dx: 0, dy: 12, resize: resize)
        case kVK_DownArrow: adjust(dx: 0, dy: -12, resize: resize)
        default: super.keyDown(with: event)
        }
    }

    private func adjust(dx: CGFloat, dy: CGFloat, resize: Bool) {
        if resize {
            let next = CGRect(
                x: captureFrame.minX,
                y: captureFrame.minY,
                width: captureFrame.width + dx,
                height: captureFrame.height + dy
            )
            onResize?(next)
        } else {
            onMove?(CGPoint(x: captureFrame.midX + dx, y: captureFrame.midY + dy))
        }
        onNudge?()
    }

    private func updateGuide() {
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }
}
