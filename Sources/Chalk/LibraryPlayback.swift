import AVKit
import Combine
import SwiftUI

enum PlaybackClock {
    static func string(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < 1e9 else { return "0:00" }
        let time = Int(seconds)
        if time >= 3600 { return String(format: "%d:%02d:%02d", time / 3600, time / 60 % 60, time % 60) }
        return String(format: "%d:%02d", time / 60, time % 60)
    }
}

struct LibraryPlayback: View {
    @ObservedObject var model: LibraryModel
    let range: ClosedRange<Double>
    @State private var playhead = 0.0
    @State private var playing = false
    @State private var muted = false
    @State private var volume: Float = 1
    @State private var scrubbing = false
    @State private var resume = false
    @State private var speed: Float = 1
    private var player: AVPlayer { model.player }
    private var clock: some Publisher<Date, Never> {
        Timer.publish(every: 0.1, on: .main, in: .common).autoconnect()
    }

    var body: some View {
        VStack(spacing: 10) {
            GeometryReader { proxy in
                let width = min(proxy.size.width, proxy.size.height * model.aspect)
                let height = width / model.aspect
                PlayerSurface(view: model.playerView)
                    .frame(width: model.isTrimming ? proxy.size.width : width,
                           height: model.isTrimming ? proxy.size.height : height)
                    .background(ArrowclipTheme.night)
                    .clipShape(RoundedRectangle(cornerRadius: ArrowclipTheme.radius))
                    .overlay(RoundedRectangle(cornerRadius: ArrowclipTheme.radius).strokeBorder(ArrowclipTheme.outline))
                    .overlay {
                        if !model.isTrimming {
                            Color.clear.contentShape(Rectangle()).onTapGesture { toggle() }
                        }
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
            }
            if !model.isTrimming {
                controls
            }
        }
        .onAppear {
            muted = player.isMuted
            volume = player.volume
            speed = player.defaultRate
            updateClock()
        }
        .onReceive(clock) { _ in updateClock() }
    }

    private var controls: some View {
        VStack(spacing: 2) {
            HStack(spacing: 12) {
                Text(PlaybackClock.string(max(0, playhead - range.lowerBound)))
                Slider(value: Binding(get: { min(range.upperBound, max(range.lowerBound, playhead)) }, set: {
                    playhead = $0
                    seek($0)
                }), in: range) { editing in
                    scrubbing = editing
                    if editing {
                        resume = player.rate > 0
                        player.pause()
                    } else if resume {
                        player.play()
                    }
                }
                .tint(ArrowclipTheme.coral)
                .accessibilityLabel("Playback position")
                Text(PlaybackClock.string(range.upperBound - range.lowerBound))
            }
            .font(.system(size: 12, weight: .medium).monospacedDigit())
            .foregroundStyle(ArrowclipTheme.muted)

            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        if volume == 0 {
                            volume = 1
                            player.volume = volume
                            player.isMuted = false
                        } else {
                            player.isMuted.toggle()
                        }
                        muted = player.isMuted
                    } label: { Image(systemName: muted || volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill").frame(width: 40, height: 40) }
                    .help(muted || volume == 0 ? "Unmute" : "Mute")
                    ViewThatFits(in: .horizontal) {
                        Slider(value: Binding(get: { muted ? 0 : volume }, set: { value in
                            volume = value
                            player.volume = value
                            muted = false
                            player.isMuted = false
                        }), in: 0...1)
                        .frame(width: 86)
                        .tint(ArrowclipTheme.muted)
                        .accessibilityLabel("Volume")
                        Color.clear.frame(width: 0, height: 0)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 8) {
                    Button { seek(playhead - 10) } label: { Image(systemName: "gobackward.10").frame(width: 40, height: 40) }
                        .help("Back 10 seconds")
                    Button(action: toggle) {
                        Image(systemName: playing ? "pause.fill" : "play.fill")
                            .font(.system(size: 20)).frame(width: 40, height: 40)
                    }
                    .keyboardShortcut(.space, modifiers: [])
                    .help(playing ? "Pause" : "Play")
                    Button { seek(playhead + 10) } label: { Image(systemName: "goforward.10").frame(width: 40, height: 40) }
                        .help("Forward 10 seconds")
                }
                .font(.system(size: 17, weight: .medium))
                HStack(spacing: 8) {
                    Menu {
                        ForEach([Float(0.5), 0.75, 1, 1.25, 1.5, 2], id: \.self) { rate in
                            Button {
                                speed = rate
                                player.defaultRate = rate
                                if playing { player.rate = rate }
                            } label: {
                                if speed == rate { Label(speedLabel(rate), systemImage: "checkmark") }
                                else { Text(speedLabel(rate)) }
                            }
                        }
                    } label: { Text(speedLabel(speed)).fontWeight(.semibold).frame(width: 44) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Playback speed")
                    Button { model.window?.toggleFullScreen(nil) } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right").frame(width: 40, height: 40)
                    }
                    .help("Toggle full screen")
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .buttonStyle(.plain)
        }
    }

    private func speedLabel(_ rate: Float) -> String { rate.formatted() + "×" }

    private func updateClock() {
        guard !scrubbing else { return }
        let now = player.currentTime().seconds
        if now.isFinite { playhead = now }
        playing = player.rate > 0
    }

    private func toggle() {
        if player.rate > 0 { player.pause() }
        else {
            let time = player.currentTime().seconds
            if time >= range.upperBound - 0.02 || time < range.lowerBound { seek(range.lowerBound) }
            player.play()
        }
        updateClock()
    }

    private func seek(_ seconds: Double) {
        let time = min(range.upperBound, max(range.lowerBound, seconds))
        player.seek(to: CMTime(seconds: time, preferredTimescale: 60000), toleranceBefore: .zero, toleranceAfter: .zero)
    }
}

private struct PlayerSurface: NSViewRepresentable {
    let view: AVPlayerView
    func makeNSView(context: Context) -> AVPlayerView { view }
    func updateNSView(_ nsView: AVPlayerView, context: Context) {}
}
