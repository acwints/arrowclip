import Foundation

public enum CreatorLayout: String, CaseIterable, Codable, Sendable {
    case screen, bubble, split, framed

    public var usesCamera: Bool { self == .bubble || self == .split }

    /// What a shortcut records: the webcam bubble when the camera is on, otherwise just the screen.
    public static func standard(camera: Bool) -> CreatorLayout { camera ? .bubble : .screen }

    public static func bubbleOrigin(in frame: CGRect, diameter: CGFloat) -> CGPoint {
        let safe = safeRegion(in: frame)
        return CGPoint(x: safe.minX, y: safe.maxY - diameter)
    }

    public static func cameraRegion(in frame: CGRect) -> CGRect {
        frame.divided(atDistance: (frame.height * 0.36).rounded(), from: .maxYEdge).slice
    }

    /// Conservative guide for vertical feeds. Leave the interaction rail and description clear.
    public static func safeRegion(in frame: CGRect) -> CGRect {
        guard frame.height > frame.width else { return frame.insetBy(dx: frame.width * 0.05, dy: frame.height * 0.08) }
        return CGRect(x: frame.minX + frame.width * 0.07, y: frame.minY + frame.height * 0.21,
                      width: frame.width * 0.77, height: frame.height * 0.68)
    }
}

public struct CaptionCue: Codable, Equatable, Sendable, Identifiable {
    public var id = UUID()
    public var start: Double
    public var end: Double
    public var text: String

    public init(start: Double, end: Double, text: String) {
        self.start = start
        self.end = end
        self.text = text
    }

    public static func timestamp(_ seconds: Double, separator: String = ".") -> String {
        let ms = Int((seconds * 1000).rounded())
        return String(format: "%02d:%02d:%02d%@%03d", ms / 3600000, ms / 60000 % 60, ms / 1000 % 60, separator, ms % 1000)
    }
}

/// Times are relative to the original movie, including after a non-destructive trim.
public struct CreatorEdit: Codable, Equatable, Sendable {
    public enum Style: String, CaseIterable, Codable, Sendable { case classic, bold, highlight }
    public enum Position: String, CaseIterable, Codable, Sendable { case top, middle, bottom }
    public enum Background: String, CaseIterable, Codable, Sendable { case none, midnight, ocean, plum }
    public var style: Style = .classic
    public var position: Position = .bottom
    public var background: Background
    public var captionsEnabled = true
    public var cues: [CaptionCue]

    public init(layout: CreatorLayout, cues: [CaptionCue], captionsEnabled: Bool = true) {
        self.captionsEnabled = captionsEnabled
        background = layout == .framed ? .midnight : .none
        self.cues = cues
    }

    public var needsRender: Bool { background != .none || (captionsEnabled && !cues.isEmpty) }

    public func isValid(duration: Double) -> Bool {
        var previous = 0.0
        for cue in cues {
            guard cue.start >= previous, cue.end <= duration, cue.start < cue.end,
                  !cue.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            previous = cue.end
        }
        return true
    }

    /// Insert in a gap or divide the cue under the playhead without discarding its text.
    public mutating func insertCaption(at time: Double, duration: Double) -> UUID? {
        guard time.isFinite, time >= 0, time < duration, isValid(duration: duration) else { return nil }
        let index = cues.firstIndex { $0.start >= time } ?? cues.count
        var end = min(time + 2, index < cues.count ? cues[index].start : duration)
        if index > 0, cues[index - 1].end > time {
            guard time - cues[index - 1].start >= 0.05 else { return nil }
            end = cues[index - 1].end
        }
        guard end - time >= 0.05 else { return nil }
        if index > 0 { cues[index - 1].end = min(time, cues[index - 1].end) }
        let cue = CaptionCue(start: time, end: end, text: "")
        cues.insert(cue, at: index)
        return cue.id
    }

    public func subtitles(trim: ClosedRange<Double>?, webVTT: Bool) -> String {
        let offset = trim?.lowerBound ?? 0
        let limit = trim?.upperBound ?? .infinity
        var result = webVTT ? "WEBVTT\n\n" : ""
        var number = 0
        for cue in cues {
            let start = max(offset, cue.start) - offset
            let end = min(limit, cue.end) - offset
            guard (end * 1000).rounded() > (start * 1000).rounded() else { continue }
            let separator = webVTT ? "." : ","
            number += 1
            if !webVTT { result += "\(number)\n" }
            result += CaptionCue.timestamp(start, separator: separator) + " --> " + CaptionCue.timestamp(end, separator: separator) + "\n"
            let text = cue.text.split(whereSeparator: \.isNewline).joined(separator: " ")
            result += text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;") + "\n\n"
        }
        return result
    }
}

/// Recognizers replace their most recent partial result as more speech arrives.
public struct CaptionTimeline: Sendable {
    private var final: [CaptionCue] = []
    private var partial: [CaptionCue] = []

    public init() {}

    public mutating func receive(_ words: [CaptionCue], isFinal: Bool) {
        partial = words
        if isFinal {
            final.append(contentsOf: words)
            partial.removeAll()
        }
    }

    public func phrases(offset: Double, duration: Double) -> [CaptionCue] {
        var cues: [CaptionCue] = []
        for word in final + partial {
            let text = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, word.start.isFinite, word.end.isFinite, word.end + offset > 0 else { continue }
            let start = max(0, word.start + offset)
            let end = min(duration, max(start + 0.12, word.end + offset))
            guard start < end else { continue }
            if var last = cues.last {
                if start - last.end < 0.55, end - last.start <= 3.2, last.text.count + text.count < 44,
                   last.text.last.map({ !".!?。！？".contains($0) }) == true {
                    last.text += " " + text
                    last.end = max(last.end, end)
                    cues[cues.count - 1] = last
                    continue
                }
                guard start > last.start else { continue }
                cues[cues.count - 1].end = min(start, last.end + 0.18)
            }
            cues.append(CaptionCue(start: start, end: end, text: text))
        }
        if let last = cues.last { cues[cues.count - 1].end = min(duration, last.end + 0.3) }
        return cues
    }
}
