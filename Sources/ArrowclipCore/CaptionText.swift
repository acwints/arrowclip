import Foundation

public enum CaptionText {
    public static func visiblePhrase(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).suffix(14).joined(separator: " ")
    }
}
