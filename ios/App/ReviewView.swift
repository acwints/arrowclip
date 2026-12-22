import AVFoundation
import ArrowclipCore
import SwiftUI

final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

struct ReviewView: View {
    let id: Clip.ID
    @Environment(Studio.self) private var studio
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var playback = Playback()
    @State private var draft: CreatorEdit?
    @State private var trim: ClosedRange<Double>?
    @State private var saved = false
    @State private var confirmsDelete = false
    @State private var isLinking = false
    @State private var showsSignIn = false
    @State private var offersNewLink = false
    @Environment(Account.self) private var account
    @EnvironmentObject private var sharing: HostedSharing

    private var clip: Clip? { studio.clips.first { $0.id == id } }

    var body: some View {
        VStack(spacing: 14) {
            if draft == nil { header }
            stage
            if draft != nil {
                // Keeps the whole video, captions included, above the sheet.
                Color.clear.containerRelativeFrame(.vertical) { height, _ in height * 0.5 }
            } else if let clip {
                Group {
                    if let trim { trimmer(clip, range: trim) } else { actions(clip) }
                }
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.night)
        .foregroundStyle(Theme.onNight)
        .task {
            guard let clip else { return }
            if studio.status[id] == nil { studio.prepare(clip, copy: false) }
            await playback.load(clip)
        }
        .onChange(of: clip?.edit) { if let clip { playback.show(clip.edit) } }
        .onChange(of: clip?.trim) { if let clip { playback.range = clip.trim } }
        .onChange(of: draft) { if let draft { playback.show(draft) } }
        .onDisappear { playback.stop() }
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: draft == nil)
        .sheet(isPresented: .init(get: { draft != nil }, set: { if !$0 { finishCaptions() } })) {
            if let clip { CaptionsView(edit: .init(get: { draft ?? clip.edit }, set: { draft = $0 }), clip: clip, playback: playback) }
        }
        .confirmationDialog("Delete This Video?", isPresented: $confirmsDelete, titleVisibility: .visible) {
            if let clip { DeleteButtons(clip: clip) { dismiss() } }
        }
        .alert("This Video’s Link Was Turned Off", isPresented: $offersNewLink) {
            Button("Copy New Link") { copyLink(replacingRevoked: true) }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $showsSignIn) {
            SignInView {
                showsSignIn = false
                copyLink()
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sensoryFeedback(.success, trigger: studio.copied) { _, new in new == id }
        .sensoryFeedback(.success, trigger: studio.copiedLink) { _, new in new == id }
        .problemAlert(studio)
    }

    private var header: some View {
        HStack {
            Button("Close", systemImage: "xmark") { dismiss() }
            Spacer()
            Button("Delete", systemImage: "trash") { confirmsDelete = true }
        }
        .labelStyle(.iconOnly)
        .font(.system(size: 17, weight: .semibold))
        .buttonStyle(HeaderButtonStyle())
        .opacity(trim == nil ? 1 : 0)
        .disabled(trim != nil)
    }

    private struct HeaderButtonStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.foregroundStyle(Theme.onNight).frame(width: 44, height: 44)
                .background(Theme.nightRaised, in: Circle()).opacity(configuration.isPressed ? 0.6 : 1)
        }
    }

    private var stage: some View {
        PlayerSurface(player: playback.player)
            .aspectRatio(playback.aspect, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: Theme.stage, style: .continuous))
            .overlay {
                if !playback.isPlaying {
                    Image(systemName: "play.fill").font(.system(size: 26)).foregroundStyle(.white)
                        .frame(width: 68, height: 68).background(.black.opacity(0.5), in: Circle())
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { playback.toggle() }
            .accessibilityElement()
            .accessibilityLabel(playback.isPlaying ? "Pause" : "Play")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { playback.toggle() }
            .frame(maxHeight: .infinity)
    }

    private func actions(_ clip: Clip) -> some View {
        let status = studio.status[id]
        var file: URL?
        if case .ready(let url) = status { file = url }
        return VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button { studio.copy(clip) } label: {
                    HStack(spacing: 8) {
                        switch status {
                        case .captioning, .rendering:
                            ProgressView().tint(Theme.night)
                            Text(status == .captioning ? "Captioning" : "Finishing")
                        case .failed: Text("Try Again")
                        default:
                            Image(systemName: studio.copied == id ? "checkmark" : "doc.on.doc")
                            Text(studio.copied == id ? "Copied" : "Copy")
                        }
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(status == .captioning || status == .rendering)
                Button { copyLink() } label: {
                    HStack(spacing: 8) {
                        if isLinking { ProgressView().tint(Theme.onNight) } else {
                            Image(systemName: studio.copiedLink == id ? "checkmark" : "link")
                        }
                        Text(studio.copiedLink == id ? "Link Copied" : "Copy Link")
                    }
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(file == nil || isLinking)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            HStack(spacing: 4) {
                Button("Captions", systemImage: "captions.bubble") { draft = clip.edit }
                    .disabled(clip.info.originalCaptions == nil)
                Button("Trim", systemImage: "scissors") { trim = clip.trim }
                Button(saved ? "Saved" : "Save", systemImage: saved ? "checkmark" : "arrow.down.to.line") {
                    guard let file else { return }
                    Task { saved = await studio.saveToPhotos(file) }
                }
                .accessibilityLabel(saved ? "Saved to Photos" : "Save to Photos")
                .disabled(file == nil || saved)
                if let file {
                    ShareLink(item: file) { Label("Share", systemImage: "square.and.arrow.up") }
                } else {
                    Button("Share", systemImage: "square.and.arrow.up") {}.disabled(true)
                }
            }
            .labelStyle(ToolLabelStyle())
            .foregroundStyle(Theme.onNight)
            message(clip)
        }
        .onChange(of: status) { saved = false }
    }

    @ViewBuilder private func message(_ clip: Clip) -> some View {
        if case .failed(let reason) = studio.status[id] {
            Text(reason).font(Theme.body(14)).foregroundStyle(Theme.onNightMuted)
        } else if let problem = studio.captionProblems[id] {
            HStack {
                Text(problem).font(Theme.body(14)).foregroundStyle(Theme.onNightMuted)
                Button("Retry") { studio.prepare(clip, copy: true) }.font(Theme.body(14, weight: .semibold))
            }
        } else if let progress = sharing.progress[id] {
            Text("Uploading \(Int(progress * 100))%").font(Theme.body(14)).monospacedDigit().foregroundStyle(Theme.onNightMuted)
        }
    }

    private func copyLink(replacingRevoked: Bool = false) {
        guard !isLinking, let clip else { return }
        isLinking = true
        Task {
            defer { isLinking = false }
            do {
                try await studio.copyLink(clip, replacingRevoked: replacingRevoked)
            } catch HostedSharing.LinkError.setup {
                if sharing.account == nil {
                    account.expired()
                    showsSignIn = true
                } else {
                    studio.problem = "This workspace is paused, so it can’t make links."
                }
            } catch HostedSharing.LinkError.revoked {
                offersNewLink = true
            } catch {
                studio.problem = (error as? HostedShareFailure)?.message ?? "Couldn’t make a link. Check your connection."
            }
        }
    }

    private func trimmer(_ clip: Clip, range: ClosedRange<Double>) -> some View {
        VStack(spacing: 14) {
            TrimBar(url: clip.video, duration: clip.info.durationSeconds, playhead: playback.time,
                    range: .init(get: { range }, set: { new in
                        let edge = new.lowerBound != range.lowerBound ? new.lowerBound : new.upperBound
                        trim = new
                        playback.preview(at: edge)
                    }))
                .frame(height: 56)
            HStack {
                Button("Cancel") { endTrim(clip.trim) }
                    .frame(minWidth: 72, minHeight: 44, alignment: .leading)
                Spacer()
                Text(clock(range.upperBound - range.lowerBound)).monospacedDigit().foregroundStyle(Theme.onNightMuted)
                Spacer()
                Button("Done") {
                    studio.trim(clip, to: range)
                    endTrim(range)
                }
                .fontWeight(.semibold)
                .frame(minWidth: 72, minHeight: 44, alignment: .trailing)
            }
            .font(Theme.body(17))
            .foregroundStyle(Theme.onNight)
        }
    }

    private func endTrim(_ range: ClosedRange<Double>) {
        trim = nil
        playback.range = range
        playback.play()
    }

    private func finishCaptions() {
        if let draft, let clip { studio.apply(draft, to: clip) }
        draft = nil
    }
}

private struct PlayerSurface: UIViewRepresentable {
    let player: AVPlayer
    func makeUIView(context: Context) -> PlayerLayerView {
        let view = PlayerLayerView()
        view.playerLayer.player = player
        return view
    }
    func updateUIView(_ view: PlayerLayerView, context: Context) {}
}

/// Plays the original with the current captions drawn live, looping inside the trim.
@MainActor @Observable
final class Playback {
    let player = AVPlayer()
    private(set) var isPlaying = false
    private(set) var time = 0.0
    private(set) var aspect: CGFloat = 9 / 16
    var range = 0.0...0.0 { didSet { if range != oldValue { seek(range.lowerBound) } } }
    @ObservationIgnored private var asset: AVURLAsset?
    @ObservationIgnored private var edit: CreatorEdit?
    @ObservationIgnored private var observer: Any?
    @ObservationIgnored private var ended: NSObjectProtocol?
    @ObservationIgnored private var styling: Task<Void, Never>?

    func load(_ clip: Clip) async {
        try? AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP])
        try? AVAudioSession.sharedInstance().setActive(true)
        let asset = AVURLAsset(url: clip.video)
        self.asset = asset
        // Captions can arrive while the video loads, so what is shown at the end is the latest, not `clip`.
        edit = clip.edit
        range = clip.trim
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let (size, transform) = try? await track.load(.naturalSize, .preferredTransform) {
            let shown = CGRect(origin: .zero, size: size).applying(transform)
            if shown.height > 0 { aspect = shown.width / shown.height }
        }
        player.replaceCurrentItem(with: AVPlayerItem(asset: asset))
        player.actionAtItemEnd = .pause
        seek(range.lowerBound)
        if let edit { show(edit) }
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 20), queue: .main) { [weak self] now in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.time = now.seconds
                if self.isPlaying, now.seconds >= self.range.upperBound - 0.03 { self.seek(self.range.lowerBound) }
            }
        }
        ended = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isPlaying else { return }
                self.seek(self.range.lowerBound)
                self.player.play()
            }
        }
        play()
    }

    func show(_ edit: CreatorEdit) {
        self.edit = edit
        guard let asset else { return }
        styling?.cancel()
        styling = Task {
            let composition = try? await CreatorComposition.make(asset: asset, edit: edit)
            guard !Task.isCancelled else { return }
            player.currentItem?.videoComposition = composition
            // A paused player keeps its old frame until it is asked for a new one.
            if !isPlaying { seek(time) }
        }
    }

    func play() { isPlaying = true; player.play() }
    func pause() { isPlaying = false; player.pause() }
    func toggle() { isPlaying ? pause() : play() }

    func preview(at seconds: Double) {
        pause()
        seek(seconds)
    }

    private func seek(_ seconds: Double) {
        time = seconds
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func stop() {
        pause()
        styling?.cancel()
        if let observer { player.removeTimeObserver(observer) }
        if let ended { NotificationCenter.default.removeObserver(ended) }
        observer = nil
        ended = nil
        player.replaceCurrentItem(with: nil)
    }
}
