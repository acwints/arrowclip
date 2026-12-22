import AppKit
import Combine
import ArrowclipCore
import SwiftUI

@MainActor
final class LiveCaptions {
    private final class State: ObservableObject { @Published var text = "" }
    private struct CaptionView: View {
        @ObservedObject var state: State
        let layout: CaptureOverlayLayout

        var body: some View {
            Text(state.text)
                .font(.system(size: layout.captionFontSize, weight: .semibold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineLimit(layout.captionLineLimit)
                .minimumScaleFactor(0.8)
                .truncationMode(.head)
                .padding(.horizontal, layout.captionHorizontalPadding)
                .padding(.vertical, layout.captionVerticalPadding)
                .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 12))
                .opacity(state.text.isEmpty ? 0 : 1)
                .padding(4)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
    }
    private let state = State()
    /// The phrase to draw into the video, or nil when it clears.
    var onChange: ((String?) -> Void)?
    private var isActive = false
    private var panel: NSPanel?
    private var hide: DispatchWorkItem?

    func prepare(captureFrame: CGRect, format: CaptureFormat) {
        close()
        let layout = CaptureOverlayLayout(frame: captureFrame, format: format)
        let window = NSPanel(
            contentRect: layout.captionFrame,
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        window.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 12)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        window.contentView = NSHostingView(rootView: CaptionView(state: state, layout: layout))
        panel = window
        isActive = true
    }

    /// Captions still reach the video; only the on-screen preview goes away.
    func closePreview() {
        panel?.orderOut(nil)
        panel = nil
    }

    /// Register the empty preview before ScreenCaptureKit enumerates windows to exclude.
    func registerPreview() -> CGWindowID? {
        guard let panel else { return nil }
        panel.orderFrontRegardless()
        return panel.windowNumber > 0 ? CGWindowID(panel.windowNumber) : nil
    }

    func update(_ text: String) {
        let phrase = CaptionText.visiblePhrase(text)
        guard !phrase.isEmpty, isActive else { return }
        hide?.cancel()
        state.text = phrase
        panel?.orderFrontRegardless()
        onChange?(phrase)
        let item = DispatchWorkItem { [weak self] in
            self?.panel?.orderOut(nil)
            self?.onChange?(nil)
        }
        hide = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.5, execute: item)
    }

    func close() {
        hide?.cancel()
        hide = nil
        isActive = false
        panel?.orderOut(nil)
        panel = nil
        state.text = ""
    }
}
