import Foundation

/// Builds a recording's transcript from the speech recognizer's final and in-progress results.
/// Final results are appended (skipping an exact repeat of the previous one). The latest in-progress result
/// is kept separately and included at the end, so words spoken just before Stop are not lost.
public struct TranscriptAccumulator: Equatable, Sendable {
    public private(set) var parts: [String] = []
    public private(set) var pending: String = ""

    public init() {}

    public mutating func final(_ text: String) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        pending = ""
        if parts.last != cleaned { parts.append(cleaned) }
    }

    public mutating func volatile(_ text: String) {
        pending = text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var text: String {
        var all = parts
        if !pending.isEmpty, parts.last != pending { all.append(pending) }
        return all.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
