import AVFoundation
import ArrowclipCore
import ReplayKit
import SwiftUI

struct RecordView: View {
    @Environment(Studio.self) private var studio
    @Environment(Camera.self) private var camera
    @Environment(\.scenePhase) private var phase
    @State private var mode = RecordMode.camera
    @State private var folder: URL?
    @State private var showsLibrary = false

    var body: some View {
        @Bindable var studio = studio
        VStack(spacing: 14) {
            stage
            Picker("Record", selection: $mode) {
                ForEach(RecordMode.allCases, id: \.self) { Text($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 220)
            .opacity(camera.isBusy ? 0 : 1)
            .disabled(camera.isBusy)
            controls
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.night)
        .overlay { if studio.isImporting { importing } }
        .task {
            camera.onInterrupted = { stop() }
            await camera.start()
            try? await SpeechCaptions.prepare()
        }
        .onChange(of: phase, initial: true) { _, phase in
            switch phase {
            case .active:
                studio.becameActive()
                Task { await studio.collectScreenRecordings() }
                if camera.access == .granted, studio.open == nil { Task { await camera.start() } }
            case .background:
                if camera.isRecording { stop() } else { camera.pause() }
            default: break
            }
        }
        .onChange(of: studio.open == nil) { _, isClosed in
            // The camera and microphone are off while a video is open.
            if isClosed { Task { await camera.start() } } else { camera.pause() }
        }
        .onChange(of: studio.open?.id) { _, id in if id != nil { showsLibrary = false } }
        .onChange(of: RecordRequest.shared.mode, initial: true) { _, asked in
            guard let asked else { return }
            RecordRequest.shared.mode = nil
            guard !camera.isBusy else { return }
            mode = asked
            showsLibrary = false
            studio.open = nil
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: camera.isRecording)
        .sheet(isPresented: $showsLibrary) { LibraryView() }
        .fullScreenCover(item: $studio.open) { clip in ReviewView(id: clip.id) }
        .alert("Something Went Wrong", isPresented: .init(get: { camera.problem != nil }, set: { if !$0 { camera.problem = nil } })) {
        } message: { Text(camera.problem ?? "") }
        .problemAlert(studio, isActive: studio.open == nil && !showsLibrary)
    }

    @ViewBuilder private var stage: some View {
        ZStack {
            Theme.nightRaised
            switch (mode, camera.access) {
            case (.screen, _): ScreenStage()
            case (.camera, .denied): denied
            case (.camera, _):
                CameraPreview(feed: camera.feed)
                CameraOverlay()
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Theme.stage, style: .continuous))
        .aspectRatio(9 / 16, contentMode: .fit)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var denied: some View {
        VStack(spacing: 16) {
            Text("Camera and Microphone Are Off").font(Theme.display(22)).multilineTextAlignment(.center)
            Button("Open Settings") { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) }
                .buttonStyle(PrimaryButtonStyle())
        }
        .foregroundStyle(Theme.onNight)
        .padding(28)
    }

    private var controls: some View {
        HStack {
            Button { showsLibrary = true } label: { LibraryThumbnail(clip: studio.clips.first) }
                .accessibilityLabel("Library")
                .opacity(camera.isBusy ? 0 : 1)
                .disabled(camera.isBusy)
            Spacer()
            if mode == .screen {
                BroadcastButton().frame(width: 76, height: 76).accessibilityLabel("Record Screen")
            } else {
                Button { if camera.isRecording { stop() } else { record() } } label: {
                    RecordShape(isRecording: camera.isRecording, isBusy: camera.isFinishing)
                }
                .buttonStyle(.plain)
                .disabled(camera.access != .granted || camera.isFinishing)
                .accessibilityLabel(camera.isRecording ? "Stop Recording" : "Record")
            }
            Spacer()
            Button { Task { await camera.flip() } } label: {
                Image(systemName: "arrow.triangle.2.circlepath.camera")
                    .font(.system(size: 20, weight: .medium))
                    .frame(width: 52, height: 52)
                    .background(Theme.nightRaised, in: Circle())
            }
            .foregroundStyle(Theme.onNight)
            .accessibilityLabel("Switch Camera")
            .opacity(camera.isBusy || mode == .screen ? 0 : 1)
            .disabled(camera.isBusy || mode == .screen)
        }
        .padding(.horizontal, 12)
    }

    private var importing: some View {
        ProgressView("Adding Captions")
            .font(Theme.body(15, weight: .medium))
            .controlSize(.large)
            .padding(28)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: Theme.stage, style: .continuous))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.night.opacity(0.6))
    }

    private func record() {
        do {
            let made = try studio.store.makeFolder()
            folder = made
            try camera.record(to: made.appendingPathComponent(RecordingStore.videoName))
        } catch { camera.problem = error.localizedDescription }
    }

    private func stop() {
        guard let folder else { return }
        self.folder = nil
        let background = UIApplication.shared.beginBackgroundTask()
        Task {
            defer { UIApplication.shared.endBackgroundTask(background) }
            do {
                let result = try await camera.stop()
                studio.open = try await studio.add(folder, duration: result.duration, source: "Camera", captions: result.captions)
            } catch {
                try? FileManager.default.removeItem(at: folder)
                camera.problem = error.localizedDescription
            }
            if phase == .background { camera.pause() }
        }
    }
}

private struct RecordShape: View {
    let isRecording: Bool
    let isBusy: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().stroke(Theme.onNight, lineWidth: 4)
            if isBusy {
                ProgressView().tint(Theme.onNight)
            } else {
                RoundedRectangle(cornerRadius: isRecording ? 8 : 31, style: .continuous)
                    .fill(Theme.coral)
                    .frame(width: isRecording ? 32 : 62, height: isRecording ? 32 : 62)
            }
        }
        .frame(width: 76, height: 76)
        .contentShape(Circle())
        .animation(reduceMotion ? nil : .snappy(duration: 0.25), value: isRecording)
    }
}

/// The timer, the live captions, and before recording the area feeds leave clear of their own buttons.
private struct CameraOverlay: View {
    @Environment(Camera.self) private var camera

    var body: some View {
        GeometryReader { space in
            let safe = CreatorLayout.safeRegion(in: CGRect(origin: .zero, size: space.size))
            // safeRegion counts up from the bottom; SwiftUI counts down from the top.
            let area = CGRect(x: safe.minX, y: space.size.height - safe.maxY, width: safe.width, height: safe.height)
            if !camera.isBusy {
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Theme.onNight.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [5, 5]))
                    .frame(width: area.width, height: area.height)
                    .offset(x: area.minX, y: area.minY)
                    .accessibilityHidden(true)
            }
            if !camera.phrase.isEmpty {
                Text(camera.phrase)
                    .font(.system(size: space.size.width * 0.052, weight: .semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.black.opacity(0.83), in: RoundedRectangle(cornerRadius: 8))
                    .frame(width: area.width, height: area.height, alignment: .bottom)
                    .offset(x: area.minX, y: area.minY)
            }
            if let start = camera.startedAt {
                TimelineView(.periodic(from: start, by: 1)) { context in
                    HStack(spacing: 6) {
                        Circle().fill(Theme.coral).frame(width: 8, height: 8)
                        Text(clock(context.date.timeIntervalSince(start))).monospacedDigit()
                    }
                    .font(.system(.subheadline, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.6), in: Capsule())
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 14)
            }
        }
    }
}

private struct ScreenStage: View {
    var body: some View {
        GeometryReader { space in
            ScrollView { content.frame(minHeight: space.size.height) }.scrollBounceBehavior(.basedOnSize)
        }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 18) {
            Image(systemName: "iphone.gen3.radiowaves.left.and.right").font(.system(size: 34, weight: .medium)).foregroundStyle(Theme.coral)
                .accessibilityHidden(true)
            Text("Record Your Screen").font(Theme.display(26))
            VStack(alignment: .leading, spacing: 12) {
                step(1, "Tap the red button and turn on the microphone.")
                step(2, "Tap Start Broadcast, then open any app.")
                step(3, "Stop from the top of the screen and come back here.")
            }
            .font(Theme.body(16))
            Text("The video stays on this iPhone.").font(Theme.body(14)).foregroundStyle(Theme.onNightMuted)
        }
        .foregroundStyle(Theme.onNight)
        .padding(26)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)").monospacedDigit().foregroundStyle(Theme.onNightMuted)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// iOS only starts a full-screen recording from its own button, so this places it over ours.
private struct BroadcastButton: View {
    var body: some View {
        RecordShape(isRecording: false, isBusy: false).overlay { Picker() }
    }

    private struct Picker: UIViewRepresentable {
        func makeUIView(context: Context) -> RPSystemBroadcastPickerView {
            let view = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 76, height: 76))
            view.preferredExtension = "com.winteradvisory.arrowclip.broadcast"
            view.showsMicrophoneButton = true
            for case let button as UIButton in view.subviews {
                button.setImage(nil, for: .normal)
                button.accessibilityLabel = "Record Screen"
            }
            return view
        }
        func updateUIView(_ view: RPSystemBroadcastPickerView, context: Context) {}
    }
}

private struct CameraPreview: UIViewRepresentable {
    let feed: CaptureFeed

    final class LayerView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    func makeUIView(context: Context) -> UIView {
        #if targetEnvironment(simulator)
        if let camera = SimulatedCamera.shared {
            let view = PlayerLayerView()
            let player = AVPlayer(url: camera.url)
            player.isMuted = true
            view.playerLayer.player = player
            view.playerLayer.videoGravity = .resizeAspectFill
            player.play()
            return view
        }
        #endif
        let view = LayerView()
        view.preview.videoGravity = .resizeAspectFill
        view.preview.session = feed.session
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}
}

private struct LibraryThumbnail: View {
    let clip: Clip?

    var body: some View {
        Group {
            if let clip, let image = UIImage(contentsOfFile: clip.thumbnail.path) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "rectangle.stack").font(.system(size: 20, weight: .medium)).foregroundStyle(Theme.onNight)
            }
        }
        .frame(width: 52, height: 52)
        .background(Theme.nightRaised)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

extension View {
    /// Only the front screen presents the alert; a covered one can't.
    func problemAlert(_ studio: Studio, isActive: Bool = true) -> some View {
        alert("Something Went Wrong", isPresented: .init(
            get: { isActive && studio.problem != nil }, set: { if !$0 { studio.problem = nil } }
        )) {} message: { Text(studio.problem ?? "") }
    }
}
