import Foundation

/// Picks the frames for a recording's contact sheet: the first frame, frames where the screen changed
/// noticeably or a drawing was finished, and the final frame. While recording it keeps `maxFrames - 1`
/// frames (always the first, then the most recent changes) and reserves the last slot for the final frame.
public struct KeyframeSelector<Frame> {
    public typealias Keyframe = (seconds: Double, frame: Frame)

    public let maxFrames: Int
    /// Frames closer together than this are not sampled.
    public let minInterval: Double
    /// The final frame is only added if it is at least this much later than the last kept frame.
    public let finalFrameGap: Double

    public private(set) var kept: [Keyframe] = []
    private var latest: Keyframe?
    private var lastSampleTime: Double?
    private var lastThumb: LumaThumbnail?

    public init(maxFrames: Int = 6, minInterval: Double = 0.45, finalFrameGap: Double = 0.4) {
        precondition(maxFrames >= 2, "needs room for the first and the final frame")
        self.maxFrames = maxFrames
        self.minInterval = minInterval
        self.finalFrameGap = finalFrameGap
    }

    /// Whether a frame at time `t` should be sampled at all. Lets the caller skip making an image.
    public func wantsSample(at t: Double) -> Bool {
        guard let last = lastSampleTime else { return true }
        return t - last >= minInterval
    }

    /// Offers a sampled frame. `thumb` is its luma thumbnail (nil if it could not be made); `annotated`
    /// is true when a drawing was finished since the previous sample.
    public mutating func offer(at t: Double, thumb: LumaThumbnail?, annotated: Bool, frame: Frame) {
        lastSampleTime = t
        latest = (t, frame)

        let changed: Bool
        if let prev = lastThumb, let curr = thumb {
            changed = SceneDiff.isSignificantChange(from: prev, to: curr)
        } else {
            changed = false
        }
        if let thumb { lastThumb = thumb }

        guard kept.isEmpty || annotated || changed else { return }
        if kept.count >= maxFrames - 1 {
            // Keep the first frame and the most recent changes so the sheet spans the whole recording.
            kept.remove(at: 1)
        }
        kept.append((t, frame))
    }

    /// The contact-sheet frames in order, including the final frame when it adds something.
    public func finalize() -> [Keyframe] {
        var frames = kept
        if let latest {
            if let last = frames.last {
                if latest.seconds - last.seconds >= finalFrameGap { frames.append(latest) }
            } else {
                frames.append(latest)
            }
        }
        return frames
    }
}
