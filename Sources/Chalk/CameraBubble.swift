@preconcurrency import AVFoundation
import AppKit
import ChalkCore
import CoreImage
import Vision

/// Round, draggable webcam preview shown in the bottom-right of the recorded display.
/// It is an ordinary on-screen window, so the screen recording captures it.
/// Frames are mirrored; optionally the person is shown on black and a logo is drawn near the top.
@MainActor
final class CameraBubble: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    private var session: AVCaptureSession?
    private var renderer: CameraFrameRenderer?
    private let sessionQueue = DispatchQueue(label: "chalk.camera")
    private var placement: (layout: CaptureOverlayLayout, showCaptions: Bool)?

    func show(
        in captureFrame: CGRect, format: CaptureFormat, showCaptions: Bool,
        creatorLayout: CreatorLayout? = nil, level: NSWindow.Level, backdrop: Bool, studioLight: Bool, logoPath: String?
    ) async -> Bool {
        guard panel == nil else { return true }
        guard await Permissions.request(.video), let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device) else { return false }

        let session = AVCaptureSession()
        if creatorLayout == .split, session.canSetSessionPreset(.hd1280x720) {
            session.sessionPreset = .hd1280x720
        } else {
            session.sessionPreset = session.canSetSessionPreset(.vga640x480) ? .vga640x480 : .medium
        }
        guard session.canAddInput(input) else { return false }
        session.addInput(input)

        let layout = CaptureOverlayLayout(frame: captureFrame, format: format)
        let split = creatorLayout == .split
        let diameter = layout.cameraFrame(avoidingCaptions: false).width
        let origin = creatorLayout == .bubble ? CreatorLayout.bubbleOrigin(in: captureFrame, diameter: diameter) : nil
        let rect = split ? CreatorLayout.cameraRegion(in: captureFrame)
            : layout.cameraFrame(avoidingCaptions: showCaptions, origin: origin)
        let win = BubblePanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        win.level = level
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = !split
        win.ignoresMouseEvents = split
        win.isMovableByWindowBackground = true
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        let view = BubbleView(frame: NSRect(origin: .zero, size: rect.size))
        view.wantsLayer = true
        let layer = view.layer!
        layer.cornerRadius = split ? 0 : rect.width / 2
        layer.masksToBounds = true
        layer.borderWidth = split ? 0 : min(3, rect.width * 0.022)
        layer.borderColor = NSColor.white.withAlphaComponent(0.9).cgColor
        layer.backgroundColor = NSColor.black.cgColor

        let videoLayer = CALayer()
        videoLayer.frame = view.bounds
        videoLayer.contentsGravity = .resizeAspectFill
        layer.addSublayer(videoLayer)

        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.alwaysDiscardsLateVideoFrames = true
        guard session.canAddOutput(output) else { return false }
        session.addOutput(output)
        let renderer = CameraFrameRenderer(layer: videoLayer, split: split, backdrop: backdrop, studioLight: studioLight, logo: logoPath.flatMap(Self.loadLogo))
        output.setSampleBufferDelegate(renderer, queue: renderer.queue)

        win.contentView = view
        panel = win
        placement = split ? nil : (layout, showCaptions)
        win.delegate = self
        win.orderFrontRegardless()
        self.session = session
        self.renderer = renderer
        sessionQueue.async { session.startRunning() }
        return true
    }

    func hide() {
        panel?.delegate = nil
        panel?.orderOut(nil)
        panel = nil
        placement = nil
        if let s = session { sessionQueue.async { s.stopRunning() } }
        session = nil
        renderer = nil
    }

    func windowDidMove(_ notification: Notification) {
        guard let panel, notification.object as? NSPanel === panel, let placement else { return }
        let original = panel.frame.origin
        let safe = placement.layout.cameraFrame(avoidingCaptions: placement.showCaptions, origin: original).origin
        if original.x.rounded() != safe.x.rounded() || original.y.rounded() != safe.y.rounded() {
            panel.setFrameOrigin(safe)
        }
    }

    /// Any image NSImage can read (PNG, PDF, SVG); drawn as-is, so use a light logo on a transparent background.
    private static func loadLogo(_ path: String) -> CGImage? {
        let url: URL
        if path == Config.wonLogo {
            guard let bundled = Bundle.main.url(forResource: "won-ai", withExtension: "png") else {
                Log.write("camera: bundled WON.ai logo missing")
                return nil
            }
            url = bundled
        } else {
            url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
        }
        guard let image = NSImage(contentsOf: url) else {
            Log.write("camera: could not read logo at \(url.path)")
            return nil
        }
        var rect = CGRect(origin: .zero, size: image.size)
        return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

}

/// Mirrors each camera frame and crops it to a square. Studio light brightens the person and dims the
/// room; the backdrop replaces the room with black. A logo, if set, is drawn near the top.
private final class CameraFrameRenderer: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "chalk.camera.frames", qos: .userInitiated)
    private weak var layer: CALayer?
    private let split: Bool
    private let backdrop: Bool
    private let studioLight: Bool
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let logoSource: CGImage?
    private var logo: (side: CGFloat, image: CIImage)?
    private let segmentation: VNGeneratePersonSegmentationRequest = {
        let r = VNGeneratePersonSegmentationRequest()
        r.qualityLevel = .balanced
        r.outputPixelFormat = kCVPixelFormatType_OneComponent8
        return r
    }()

    init(layer: CALayer, split: Bool, backdrop: Bool, studioLight: Bool, logo: CGImage?) {
        self.layer = layer
        self.split = split
        self.backdrop = backdrop
        self.studioLight = studioLight
        self.logoSource = logo
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        var image = CIImage(cvPixelBuffer: pixels)
        let full = image.extent

        if backdrop || studioLight, let composed = compose(image, pixels: pixels) {
            image = composed
        }
        // Mirror, then crop the centre square so the circle shows exactly what is composed here.
        image = image.transformed(by: CGAffineTransform(scaleX: -1, y: 1).translatedBy(x: -full.width, y: 0))
        let side = min(full.width, full.height)
        let crop = split ? full : CGRect(x: (full.width - side) / 2, y: (full.height - side) / 2, width: side, height: side)
        image = image.cropped(to: crop)

        if let mark = logoImage(side: side) {
            let x = crop.midX - mark.extent.width / 2
            let y = crop.maxY - side * 0.11 - mark.extent.height
            image = mark.transformed(by: CGAffineTransform(translationX: x, y: y)).composited(over: image)
        }

        guard let cg = context.createCGImage(image, from: crop) else { return }
        DispatchQueue.main.async { [weak layer] in
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.contents = cg
            CATransaction.commit()
        }
    }

    private func logoImage(side: CGFloat) -> CIImage? {
        if let logo, logo.side == side { return logo.image }
        guard let src = logoSource, src.width > 0 else { return nil }
        let scale = side * 0.34 / CGFloat(src.width)
        let img = CIImage(cgImage: src).transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        logo = (side, img)
        return img
    }

    /// Separates the person from the background, then brightens the person and dims the room
    /// (studio light) and/or replaces the room with black (backdrop).
    private func compose(_ image: CIImage, pixels: CVPixelBuffer) -> CIImage? {
        let handler = VNImageRequestHandler(cvPixelBuffer: pixels, options: [:])
        guard (try? handler.perform([segmentation])) != nil,
              let maskBuffer = segmentation.results?.first?.pixelBuffer else { return nil }
        let extent = image.extent
        let mask = CIImage(cvPixelBuffer: maskBuffer)
            .transformed(by: CGAffineTransform(
                scaleX: extent.width / CGFloat(CVPixelBufferGetWidth(maskBuffer)),
                y: extent.height / CGFloat(CVPixelBufferGetHeight(maskBuffer))
            ))
            .clampedToExtent()
            .applyingGaussianBlur(sigma: 2)
            .cropped(to: extent)

        var person = image
        if studioLight {
            person = image
                .applyingFilter("CIHighlightShadowAdjust", parameters: ["inputShadowAmount": 0.55, "inputHighlightAmount": 0.9])
                .applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: 0.3])
                .applyingFilter("CIVibrance", parameters: ["inputAmount": 0.12])
                .cropped(to: extent)
        }
        let background: CIImage
        if backdrop {
            background = CIImage(color: .black).cropped(to: extent)
        } else {
            background = image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: -0.45])
        }
        return person.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: background,
            kCIInputMaskImageKey: mask,
        ])
    }
}

private final class BubblePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class BubbleView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
}
