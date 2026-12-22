import CoreGraphics
import Foundation

public enum CaptureFormat: String, Codable, CaseIterable, Hashable, Sendable {
    case wide, portrait, custom
}

public enum VideoGeometry {
    private static let portraitAspect: CGFloat = 9.0 / 16.0
    public static let minCustomSize = CGSize(width: 240, height: 180)

    /// Keeps the selected capture frame inside the usable screen area.
    public static func captureFrame(format: CaptureFormat, in bounds: CGRect, center: CGPoint? = nil) -> CGRect {
        guard !bounds.isEmpty else { return bounds }
        switch format {
        case .wide:
            return bounds
        case .portrait:
            let height = min(bounds.height, bounds.width / portraitAspect)
            let width = height * portraitAspect
            let x = min(max((center?.x ?? bounds.midX) - width / 2, bounds.minX), bounds.maxX - width)
            let y = min(max((center?.y ?? bounds.midY) - height / 2, bounds.minY), bounds.maxY - height)
            return CGRect(x: x, y: y, width: width, height: height)
        case .custom:
            let width = min(bounds.width, max(minCustomSize.width, (bounds.width * 0.65).rounded()))
            let height = min(bounds.height, max(minCustomSize.height, (bounds.height * 0.70).rounded()))
            let x = min(max((center?.x ?? bounds.midX) - width / 2, bounds.minX), bounds.maxX - width)
            let y = min(max((center?.y ?? bounds.midY) - height / 2, bounds.minY), bounds.maxY - height)
            return CGRect(x: x, y: y, width: width, height: height)
        }
    }

    /// Clamps a user-drawn custom capture rectangle inside `bounds` with a safe minimum size.
    public static func clampCustomFrame(_ rect: CGRect, in bounds: CGRect) -> CGRect {
        guard !bounds.isEmpty else { return bounds }
        let standardized = rect.standardized
        let minW = min(minCustomSize.width, bounds.width)
        let minH = min(minCustomSize.height, bounds.height)
        let width = min(bounds.width, max(minW, standardized.width.rounded()))
        let height = min(bounds.height, max(minH, standardized.height.rounded()))
        let x = min(max(standardized.minX.rounded(), bounds.minX), bounds.maxX - width)
        let y = min(max(standardized.minY.rounded(), bounds.minY), bounds.maxY - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }

    /// Converts an AppKit screen rectangle to ScreenCaptureKit's display-local, top-left coordinates.
    public static func sourceRect(displayFrame: CGRect, captureFrame: CGRect) -> CGRect? {
        let clipped = displayFrame.intersection(captureFrame)
        guard !clipped.isEmpty else { return nil }
        return CGRect(
            x: clipped.minX - displayFrame.minX,
            y: displayFrame.maxY - clipped.maxY,
            width: clipped.width,
            height: clipped.height
        )
    }

    /// Pixel size of the recorded video for a display: its backing size, scaled down to at most `maxWidth`,
    /// with even dimensions (H.264 requires them) and a floor of 320×240.
    public static func size(
        points: CGSize, scale: CGFloat, format: CaptureFormat = .wide, maxWidth: CGFloat = 1920
    ) -> (width: Int, height: Int) {
        let rawW = points.width * scale
        let rawH = points.height * scale
        if format == .portrait {
            // A multiple of 18×32 preserves 9:16 with even encoder dimensions.
            let units = max(18, Int(min(rawW / 18, rawH / 32, maxWidth / 18, 60).rounded(.down)))
            return (units * 18, units * 32)
        }
        let longest = format == .custom ? max(rawW, rawH) : rawW
        let downscale = longest > maxWidth ? maxWidth / longest : 1.0
        let width = max(320, (Int((rawW * downscale).rounded()) / 2) * 2)
        let height = max(240, (Int((rawH * downscale).rounded()) / 2) * 2)
        return (width, height)
    }
}

/// Places the webcam and captions in the recorded region rather than the whole display.
public struct CaptureOverlayLayout {
    public let captionFrame: CGRect
    public let captionFontSize: CGFloat
    public let captionLineLimit: Int
    public let captionHorizontalPadding: CGFloat
    public let captionVerticalPadding: CGFloat

    private let defaultCameraOrigin: CGPoint?
    private let cameraBounds: CGRect
    private let cameraDiameter: CGFloat
    private let gap: CGFloat

    public init(frame: CGRect, format: CaptureFormat) {
        let shortSide = min(frame.width, frame.height)
        let margin = min(24, shortSide * 0.055)
        let portrait = format == .portrait
        let bottomInset = min(70, frame.height * (portrait ? 0.075 : 0.095))
        let width = min(720, frame.width - 2 * margin)
        let fontSize = min(portrait ? 26 : 24, width * (portrait ? 0.052 : 0.068), frame.height * 0.055)
        let lineLimit = portrait ? 3 : 2
        let verticalPadding = min(12, shortSide * 0.028)
        let height = min(frame.height * 0.39, ceil(fontSize * 1.38 * CGFloat(lineLimit) + 2 * verticalPadding + 8))

        if portrait {
            // Match where captions are drawn in the video, clear of social controls.
            let safe = CreatorLayout.safeRegion(in: frame)
            captionFrame = CGRect(x: safe.minX, y: safe.minY, width: safe.width, height: height)
            defaultCameraOrigin = CreatorLayout.bubbleOrigin(in: frame, diameter: min(144, frame.width * 0.265, frame.height * 0.32))
        } else {
            captionFrame = CGRect(x: frame.midX - width / 2, y: frame.minY + bottomInset, width: width, height: height)
            defaultCameraOrigin = nil
        }
        captionFontSize = fontSize
        captionLineLimit = lineLimit
        captionHorizontalPadding = min(portrait ? 16 : 20, width * 0.028)
        captionVerticalPadding = verticalPadding
        cameraBounds = frame.insetBy(dx: margin, dy: margin)
        cameraDiameter = min(portrait ? 144 : 180, frame.width * (portrait ? 0.265 : 0.28), frame.height * 0.32)
        gap = min(12, shortSide * 0.032)
    }

    /// Where a dragged webcam comes to rest: against an edge it was dropped near, and clear of captions.
    public func settledCameraFrame(origin: CGPoint, avoidingCaptions: Bool) -> CGRect {
        var frame = cameraFrame(avoidingCaptions: false, origin: origin)
        let reach = cameraDiameter * 0.25
        if frame.minX - cameraBounds.minX < reach { frame.origin.x = cameraBounds.minX }
        else if cameraBounds.maxX - frame.maxX < reach { frame.origin.x = cameraBounds.maxX - cameraDiameter }
        if frame.minY - cameraBounds.minY < reach { frame.origin.y = cameraBounds.minY }
        else if cameraBounds.maxY - frame.maxY < reach { frame.origin.y = cameraBounds.maxY - cameraDiameter }
        return cameraFrame(avoidingCaptions: avoidingCaptions, origin: frame.origin)
    }

    public func cameraFrame(avoidingCaptions: Bool, origin: CGPoint? = nil) -> CGRect {
        let origin = origin ?? defaultCameraOrigin
        let maxX = cameraBounds.maxX - cameraDiameter
        let maxY = cameraBounds.maxY - cameraDiameter
        var frame = CGRect(
            x: min(max(origin?.x ?? maxX, cameraBounds.minX), maxX),
            y: min(max(origin?.y ?? cameraBounds.minY, cameraBounds.minY), maxY),
            width: cameraDiameter,
            height: cameraDiameter
        )
        if avoidingCaptions, frame.intersects(captionFrame.insetBy(dx: -gap, dy: -gap)) {
            frame.origin.y = captionFrame.maxY + gap
        }
        return frame
    }
}

/// How to try starting the screen stream, in order. Recording the microphone inside the stream gives the
/// video an audio track; if that fails (another app holding the mic, a device error), recording without it
/// still produces a video, and live captions keep their own microphone input.
public enum CaptureAttempt: Equatable, Sendable {
    case withStreamMic
    case withoutStreamMic

    public static func plan(micAuthorized: Bool) -> [CaptureAttempt] {
        micAuthorized ? [.withStreamMic, .withoutStreamMic] : [.withoutStreamMic]
    }

    public var recordsMic: Bool { self == .withStreamMic }
}
