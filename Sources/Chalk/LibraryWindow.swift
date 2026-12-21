import AppKit
import AVKit
import ChalkCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class LibraryWindow: NSObject, NSWindowDelegate {
    typealias Share = (URL, Date, String?, URL?) throws -> Void

    private let store: RecordingStore
    private let share: Share
    private var window: NSWindow?
    private var model: LibraryModel?

    init(store: RecordingStore, share: @escaping Share) {
        self.store = store
        self.share = share
    }

    func show() {
        if window == nil {
            let model = LibraryModel(store: store, share: share)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1040, height: 670),
                styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false
            )
            window.title = "Arrowclip Library"
            window.contentMinSize = NSSize(width: 860, height: 470)
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.contentView = NSHostingView(rootView: LibraryView(model: model))
            window.center()
            window.setFrameAutosaveName("Arrowclip Library")
            model.window = window
            self.model = model
            self.window = window
        }
        model?.refresh()
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
    }

    func recordingSaved(_ folder: URL, creator: Bool) {
        if creator { show() }
        model?.refresh(selecting: folder)
        if creator, model?.selected?.id.path == folder.path { model?.beginEditing() }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard let model, let draft = model.draft, draft != model.selected?.creator else { return true }
        let alert = NSAlert()
        alert.messageText = "Discard unsaved caption and layout edits?"
        alert.addButton(withTitle: "Keep Editing")
        alert.addButton(withTitle: "Discard")
        return alert.runModal() == .alertSecondButtonReturn
    }

    func pausePlayback() { model?.player.pause() }

    func windowWillClose(_ notification: Notification) {
        model?.player.pause()
        model?.window = nil
        model = nil
        window = nil
        NSApp.setActivationPolicy(.accessory)
    }
}

private struct LibraryClip: Identifiable {
    let id: URL
    let info: RecordingInfo
    var details: RecordingLibraryDetails

    var original: CreatorEdit? {
        info.creatorLayout.map { CreatorEdit(layout: $0, cues: info.originalCaptions ?? []) }
    }
    var creator: CreatorEdit? { details.creator ?? original }
    var video: URL { id.appendingPathComponent(RecordingStore.videoName) }
    var thumbnail: URL { id.appendingPathComponent(RecordingStore.contactSheetName) }
    var title: String {
        if let title = details.title, !title.isEmpty { return title }
        let window = info.sourceWindowTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !window.isEmpty { return window }
        return info.sourceApp.isEmpty || info.sourceApp == "Screen" ? "Screen Recording" : info.sourceApp
    }
}

@MainActor
private final class LibraryModel: ObservableObject {
    @Published private(set) var clips: [LibraryClip] = []
    @Published var selection: URL? { didSet { if oldValue != selection { loadSelection() } } }
    @Published private(set) var duration: Double?
    @Published private(set) var isTrimming = false
    @Published private(set) var work: String?
    @Published private(set) var copied = false
    @Published var error: String?
    @Published var draft: CreatorEdit?
    private var previewTask: Task<Void, Never>?

    let player = AVPlayer()
    let playerView = AVPlayerView()
    weak var window: NSWindow?

    private let store: RecordingStore
    private let share: LibraryWindow.Share
    private var load: Task<Void, Never>?
    private var copiedReset: Task<Void, Never>?
    private var copiedTempDirectory: URL?

    init(store: RecordingStore, share: @escaping LibraryWindow.Share) {
        self.store = store
        self.share = share
        playerView.player = player
        playerView.controlsStyle = .floating
        playerView.videoGravity = .resizeAspect
        playerView.showsFrameSteppingButtons = true
        playerView.showsSharingServiceButton = false
        playerView.allowsVideoFrameAnalysis = false
    }

    var selected: LibraryClip? { clips.first { $0.id == selection } }
    var hasTrim: Bool { selected.map { trim(for: $0.details) != nil } ?? false }
    var isBusy: Bool { work != nil || isTrimming || draft != nil }

    func refresh(selecting folder: URL? = nil) {
        clips = store.recordings().compactMap { folder in
            guard let info = store.info(at: folder),
                  FileManager.default.fileExists(atPath: folder.appendingPathComponent(RecordingStore.videoName).path) else { return nil }
            return LibraryClip(id: folder, info: info, details: store.libraryDetails(at: folder))
        }
        if let folder, !isBusy, let clip = clips.first(where: { $0.id.path == folder.path }) {
            selection = clip.id
        } else if selected == nil {
            selection = clips.first?.id
        }
    }

    private func loadSelection() {
        load?.cancel()
        previewTask?.cancel()
        draft = nil
        copiedReset?.cancel()
        copied = false
        player.pause()
        player.replaceCurrentItem(with: nil)
        duration = nil
        isTrimming = false
        guard let clip = selected else { return }
        let asset = AVURLAsset(url: clip.video, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        load = Task { [weak self] in
            do {
                let (length, playable) = try await asset.load(.duration, .isPlayable)
                try Task.checkCancellation()
                guard let self else { return }
                guard playable, length.seconds.isFinite, length.seconds > 0 else {
                    self.draft = nil
                    self.error = "This recording can’t be played."
                    return
                }
                let item = AVPlayerItem(asset: asset)
                item.videoComposition = try await CreatorComposition.make(asset: asset, edit: clip.creator)
                try Task.checkCancellation()
                self.duration = length.seconds
                self.player.replaceCurrentItem(with: item)
                self.applyTrim(to: item)
            } catch {
                guard !Task.isCancelled else { return }
                self?.draft = nil
                self?.error = "Couldn’t open the recording."
            }
        }
    }

    func beginEditing() {
        guard !isBusy, let edit = selected?.creator else { return }
        player.pause()
        draft = edit
    }

    func preview(_ edit: CreatorEdit) {
        previewTask?.cancel()
        guard let item = player.currentItem else { return }
        previewTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(120))
                let composition = try await CreatorComposition.make(asset: item.asset, edit: edit)
                try Task.checkCancellation()
                guard let self, self.player.currentItem === item else { return }
                item.videoComposition = composition
                if self.player.rate == 0, item.currentTime().isNumeric {
                    _ = await self.player.seek(to: item.currentTime(), toleranceBefore: .zero, toleranceAfter: .zero)
                }
            } catch {
                if !Task.isCancelled { self?.error = "Couldn’t preview this layout." }
            }
        }
    }

    func finishEditing(saveChanges: Bool) {
        guard var clip = selected, let draft else { return }
        if saveChanges {
            guard let duration, draft.isValid(duration: duration) else { return }
            clip.details.creator = draft == clip.original ? nil : draft
            guard save(clip) else { return }
        }
        self.draft = nil
        if let edit = clip.creator { preview(edit) }
    }

    func exportCaptions(webVTT: Bool) {
        guard let clip = selected, let edit = clip.creator, let window else { return }
        let text = edit.subtitles(trim: trim(for: clip.details), webVTT: webVTT)
        guard !text.isEmpty, text != "WEBVTT\n\n" else {
            error = "No captions in the selected range."
            return
        }
        let panel = NSSavePanel()
        let ext = webVTT ? "vtt" : "srt"
        panel.allowedContentTypes = [UTType(filenameExtension: ext) ?? .plainText]
        panel.nameFieldStringValue = "Captions." + ext
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do { try Data(text.utf8).write(to: url, options: .atomic) }
            catch { self?.error = error.localizedDescription }
        }
    }

    func rename(_ value: String) {
        guard var clip = selected else { return }
        let title = value.trimmingCharacters(in: .whitespacesAndNewlines)
        clip.details.title = title.isEmpty ? nil : title
        save(clip)
    }

    func toggleKeep() {
        guard var clip = selected else { return }
        clip.details.isKept.toggle()
        save(clip)
    }

    func beginTrim() {
        guard let item = player.currentItem, let duration, !isBusy else { return }
        guard playerView.canBeginTrimming else {
            error = "Trimming isn’t available for this recording."
            return
        }
        player.pause()
        isTrimming = true
        playerView.beginTrimming { [weak self, weak item] result in
            Task { @MainActor in
                guard let self, let item, self.player.currentItem === item, var clip = self.selected else { return }
                self.isTrimming = false
                if result == .okButton {
                    let start = self.clamp(item.reversePlaybackEndTime.seconds, to: duration, fallback: 0)
                    let end = self.clamp(item.forwardPlaybackEndTime.seconds, to: duration, fallback: duration)
                    if end > start {
                        let isFullLength = start == 0 && end >= duration
                        clip.details.trimStart = isFullLength ? nil : start
                        clip.details.trimEnd = isFullLength ? nil : end
                        self.save(clip)
                    } else {
                        self.error = "Move the trim handles farther apart."
                    }
                }
                self.applyTrim(to: item)
            }
        }
    }

    func resetTrim() {
        guard var clip = selected else { return }
        clip.details.trimStart = nil
        clip.details.trimEnd = nil
        save(clip)
        if let item = player.currentItem { applyTrim(to: item) }
    }

    private func trim(for details: RecordingLibraryDetails) -> ClosedRange<Double>? {
        guard let duration, let start = details.trimStart, let end = details.trimEnd,
              start.isFinite, end.isFinite, start >= 0, start < min(end, duration) else { return nil }
        return start...min(end, duration)
    }

    private func applyTrim(to item: AVPlayerItem) {
        let range = selected.flatMap { trim(for: $0.details) }
        item.reversePlaybackEndTime = range.map { CMTime(seconds: $0.lowerBound, preferredTimescale: 60_000) } ?? .invalid
        item.forwardPlaybackEndTime = range.map { CMTime(seconds: $0.upperBound, preferredTimescale: 60_000) } ?? .invalid
        player.seek(to: item.reversePlaybackEndTime.isValid ? item.reversePlaybackEndTime : .zero,
                    toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func clamp(_ seconds: Double, to duration: Double, fallback: Double) -> Double {
        seconds.isFinite ? min(duration, max(0, seconds)) : fallback
    }

    @discardableResult
    private func save(_ clip: LibraryClip) -> Bool {
        guard let index = clips.firstIndex(where: { $0.id == clip.id }) else { return false }
        do {
            try store.saveLibraryDetails(clip.details, at: clip.id)
            clips[index] = clip
            return true
        } catch {
            self.error = "Couldn’t save changes to this recording."
            return false
        }
    }

    func export() {
        guard let clip = selected, let window, duration != nil, !isBusy else { return }
        let range = trim(for: clip.details)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        let title = clip.title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        panel.nameFieldStringValue = String(title.prefix(70)) + (range == nil ? ".mp4" : " (Trimmed).mp4")
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let destination = panel.url, let self else { return }
            self.work = "Exporting MP4…"
            Task {
                defer { self.work = nil }
                do {
                    try await ClipExport.export(source: clip.video, to: destination, trim: range, creator: clip.creator)
                } catch {
                    self.error = error.localizedDescription
                }
            }
        }
    }

    func copySelection() {
        guard let clip = selected, duration != nil, !isBusy else { return }
        let range = trim(for: clip.details)
        if range == nil, clip.creator?.needsRender != true {
            placeOnClipboard(clip.video)
            return
        }

        work = "Preparing Video…"
        Task {
            defer { work = nil }
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent("arrowclip-copy-\(UUID().uuidString)", isDirectory: true)
            let output = directory.appendingPathComponent(RecordingStore.videoName)
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                try await ClipExport.export(source: clip.video, to: output, trim: range, creator: clip.creator)
                if let previous = copiedTempDirectory { try? FileManager.default.removeItem(at: previous) }
                copiedTempDirectory = directory
                placeOnClipboard(output)
            } catch {
                try? FileManager.default.removeItem(at: directory)
                self.error = error.localizedDescription
            }
        }
    }

    private func placeOnClipboard(_ url: URL) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([url as NSURL])
        copied = true
        copiedReset?.cancel()
        copiedReset = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.8))
            guard !Task.isCancelled else { return }
            self?.copied = false
        }
    }

    func shareSelection() {
        guard let clip = selected, duration != nil, !isBusy else { return }
        player.pause()
        let range = trim(for: clip.details)
        if range == nil, clip.creator?.needsRender != true {
            do {
                try share(clip.video, clip.info.createdAt, clip.details.title, nil)
            } catch {
                self.error = error.localizedDescription
            }
            return
        }

        work = "Preparing Video…"
        Task {
            defer { work = nil }
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            let output = directory.appendingPathComponent(RecordingStore.videoName)
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
                var handedOff = false
                defer { if !handedOff { try? FileManager.default.removeItem(at: directory) } }
                try await ClipExport.export(source: clip.video, to: output, trim: range, creator: clip.creator)
                guard window != nil else { return }
                try share(output, clip.info.createdAt, clip.details.title, directory)
                handedOff = true
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

private struct LibraryView: View {
    @ObservedObject var model: LibraryModel
    @State private var query = ""
    @State private var isRenaming = false
    @State private var name = ""

    private var visibleClips: [LibraryClip] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return query.isEmpty ? model.clips : model.clips.filter { $0.title.localizedStandardContains(query) }
    }

    var body: some View {
        HSplitView {
            if let draft = Binding($model.draft), let duration = model.duration, let original = model.selected?.original {
                CreatorInspector(edit: draft, original: original, duration: duration, player: model.player,
                                 preview: model.preview, finish: model.finishEditing)
                    .frame(minWidth: 330, idealWidth: 350, maxWidth: 460)
            } else {
                sidebar.frame(minWidth: 220, idealWidth: 272, maxWidth: 360)
            }
            if let clip = model.selected {
                editor(clip).frame(minWidth: 470, maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("No Recordings", systemImage: "film")
                    .frame(minWidth: 470, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .alert("Rename Recording", isPresented: $isRenaming) {
            TextField("Name", text: $name)
            Button("Cancel", role: .cancel) {}
            Button("Save") { model.rename(name) }
        }
        .alert("Recording", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK", role: .cancel) { model.error = nil }
        } message: {
            Text(model.error ?? "")
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Search Recordings", text: $query)
                .textFieldStyle(.roundedBorder)
                .disabled(model.isTrimming)
                .padding(.horizontal, 12)
                .padding(.top, 12)
            List(selection: $model.selection) {
                ForEach(visibleClips) { clip in
                    HStack(spacing: 10) {
                        thumbnail(clip)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(clip.title).fontWeight(.medium).lineLimit(1)
                            Text(clip.info.createdAt.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if clip.details.isKept {
                            Image(systemName: "pin.fill").font(.caption)
                                .accessibilityLabel("Kept")
                        }
                    }
                    .frame(minHeight: 42)
                    .tag(clip.id)
                }
            }
            .listStyle(.sidebar)
            .disabled(model.isBusy)
            .overlay {
                if visibleClips.isEmpty, !model.clips.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
    }

    private func thumbnail(_ clip: LibraryClip) -> some View {
        Group {
            if let image = NSImage(contentsOf: clip.thumbnail) {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "film").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(width: 48, height: 34)
        .background(.quaternary)
        .clipShape(.rect(cornerRadius: 5))
        .accessibilityHidden(true)
    }

    private func editor(_ clip: LibraryClip) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(clip.title).font(.title3.weight(.semibold)).lineLimit(1).help(clip.title)
                Spacer(minLength: 8)
                if clip.creator != nil, model.draft == nil {
                    Button("Captions", systemImage: "captions.bubble", action: model.beginEditing)
                        .help("Edit captions and background")
                        .disabled(model.duration == nil)
                    Menu {
                        Button("Export SRT…") { model.exportCaptions(webVTT: false) }
                        Button("Export WebVTT…") { model.exportCaptions(webVTT: true) }
                    } label: {
                        Label("Export Captions", systemImage: "square.and.arrow.up").labelStyle(.iconOnly)
                    }
                    .fixedSize()
                    .disabled(model.duration == nil || clip.creator?.cues.isEmpty == true)
                }
                Button(clip.details.isKept ? "Unkeep" : "Keep", systemImage: clip.details.isKept ? "pin.slash" : "pin") {
                    model.toggleKeep()
                }
                .help(clip.details.isKept ? "Unkeep This Recording" : "Keep This Recording")
                Button("Rename…", systemImage: "pencil") {
                    name = clip.title
                    isRenaming = true
                }
            }
            .disabled(model.isBusy)

            PlayerSurface(view: model.playerView)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
                .clipShape(.rect(cornerRadius: 9))

            if let work = model.work {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(work)
                }
            } else if model.draft == nil {
                HStack(spacing: 8) {
                    Button("Trim…", systemImage: "scissors", action: model.beginTrim)
                    if model.hasTrim { Button("Reset Trim", action: model.resetTrim) }
                    Spacer(minLength: 6)
                    Button(model.copied ? "Copied" : "Copy File", systemImage: model.copied ? "checkmark" : "doc.on.doc", action: model.copySelection)
                        .help("Copy local MP4 file to clipboard")
                    Button("Export MP4…", action: model.export)
                    Button("Share Link…", systemImage: "link", action: model.shareSelection)
                        .buttonStyle(.borderedProminent)
                        .help("Upload to Arrowclip and copy a viewing link")
                }
                .disabled(model.duration == nil || model.isBusy)
            }
        }
        .padding(16)
    }
}

private struct PlayerSurface: NSViewRepresentable {
    let view: AVPlayerView

    func makeNSView(context: Context) -> AVPlayerView { view }
    func updateNSView(_ nsView: AVPlayerView, context: Context) {}
}
