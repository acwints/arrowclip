import SwiftUI
import CoreText

/// Mac counterparts of the web workspace's paper, ink, night and coral roles in hosted/src/tokens.css.
enum ArrowclipTheme {
    private static func color(_ light: Int, _ dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }

    static let paper = color(0xfdfcfb, 0x191614)
    static let recess = color(0xf5f3ef, 0x262220)
    static let ink = color(0x1a1513, 0xfaf8f5)
    static let muted = color(0x57514c, 0xbfbab5)
    static let rule = color(0xdfdcd6, 0x453f3b)
    static let coral = color(0xf5493a, 0xff6858)
    static let signalText = color(0xb72117, 0xff8e82)
    static let selection = color(0xffe7df, 0x4c2825)
    static let night = color(0x171311, 0x171311)
    static let onNight = color(0xfaf8f5, 0xfaf8f5)
    static let outline = Color.primary.opacity(0.1)
    static let radius: CGFloat = 14
    static let controlRadius: CGFloat = 8

    // Register only for this process. SwiftPM development launches use the source directory.
    private static let loadFonts: Void = {
        let local = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Resources/Fonts")
        for file in ["bricolagegrotesque", "instrumentsans"] {
            let url = Bundle.main.url(forResource: file, withExtension: "ttf", subdirectory: "Fonts")
                ?? local.appendingPathComponent(file + ".ttf")
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }()

    static func display(_ size: CGFloat) -> Font {
        _ = loadFonts
        return .custom("Bricolage Grotesque", fixedSize: size).weight(.bold)
    }

    static func body(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
        _ = loadFonts
        return .custom("Instrument Sans", fixedSize: size).weight(weight)
    }
}

struct ArrowclipActionStyle: ButtonStyle {
    @Environment(\.isEnabled) var enabled
    var primary = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(ArrowclipTheme.body(14, weight: .semibold))
            .foregroundStyle(primary ? ArrowclipTheme.paper : ArrowclipTheme.ink)
            .padding(.horizontal, 14)
            .frame(minHeight: 36)
            .background(primary ? ArrowclipTheme.ink : ArrowclipTheme.recess,
                        in: RoundedRectangle(cornerRadius: ArrowclipTheme.controlRadius))
            .opacity(enabled ? (configuration.isPressed ? 0.76 : 1) : 0.48)
    }
}
