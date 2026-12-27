import SwiftUI

/// The night roles from hosted/src/tokens.css. The app is always dark, like the camera it opens on.
enum Theme {
    static let controlShape = RoundedRectangle(cornerRadius: 6, style: .continuous)
    private static func color(_ rgb: UInt32) -> Color {
        Color(red: Double(rgb >> 16 & 255) / 255, green: Double(rgb >> 8 & 255) / 255, blue: Double(rgb & 255) / 255)
    }

    static let night = color(0x171311)
    static let nightRaised = color(0x26211f)
    static let onNight = color(0xfaf8f5)
    static let onNightMuted = color(0xbfbab5)
    static let coral = color(0xff6858)
    /// The app icon's red, behind the launch and sign-in screens.
    static let record = color(0xf5493a)
    static let selection = color(0x4c2825)
    static let stage: CGFloat = 24

    static func display(_ size: CGFloat, relativeTo style: Font.TextStyle = .title2) -> Font {
        .custom("Bricolage Grotesque", size: size, relativeTo: style).weight(.bold)
    }

    static func body(_ size: CGFloat = 16, weight: Font.Weight = .regular, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom("Instrument Sans", size: size, relativeTo: style).weight(weight)
    }
}

/// The filled button on night surfaces.
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.body(17, weight: .semibold))
            .foregroundStyle(Theme.night)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(Theme.onNight, in: Theme.controlShape)
            .opacity(configuration.isPressed || !enabled ? 0.7 : 1)
    }
}

/// The quieter button beside the filled one.
struct SecondaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.body(17, weight: .semibold))
            .foregroundStyle(Theme.onNight)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(Theme.nightRaised, in: Theme.controlShape)
            .opacity(configuration.isPressed || !enabled ? 0.6 : 1)
    }
}

/// An icon over its label, for the row under the video.
struct ToolLabelStyle: LabelStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        VStack(spacing: 6) {
            configuration.icon.font(.system(size: 20, weight: .medium)).frame(height: 24)
            configuration.title.font(Theme.body(13, weight: .medium, relativeTo: .footnote)).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, minHeight: 56)
        .opacity(enabled ? 1 : 0.4)
        .contentShape(Rectangle())
    }
}

func clock(_ seconds: Double) -> String {
    let whole = Int(max(0, seconds.isFinite ? seconds : 0).rounded(.down))
    return whole >= 3600 ? String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
        : String(format: "%d:%02d", whole / 60, whole % 60)
}
