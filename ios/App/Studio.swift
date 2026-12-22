import AVFoundation
import ArrowclipCore
import Observation
import Photos
import SwiftUI
import UniformTypeIdentifiers

struct Clip: Identifiable, Equatable {
    let folder: URL
    var info: RecordingInfo
    var details: RecordingLibraryDetails

    var id: String { folder.lastPathComponent }
    var video: URL { folder.appendingPathComponent(RecordingStore.videoName) }
    var thumbnail: URL { folder.appendingPathComponent("thumbnail.jpg") }
    var edit: CreatorEdit { details.creator ?? info.originalEdit }
    var trim: ClosedRange<Double> {
        guard let start = details.trimStart, let end = details.trimEnd, start < end else { return 0...info.durationSeconds }
        return start...end
    }
    var length: Double { trim.upperBound - trim.lowerBound }
}

/// Recordings on this phone and the finished copy of each.
@MainActor @Observable
final class Studio {
    enum Status: Equatable { case captioning, rendering, ready(URL), failed(String) }

    private(set) var clips: [Clip] = []
    private(set) var status: [Clip.ID: Status] = [:]
    /// The clip whose finished video is on the clipboard.
    private(set) var copied: Clip.ID?
    /// The clip whose viewing link is on the clipboard.
    private(set) var copiedLink: Clip.ID?
    private(set) var captionProblems: [Clip.ID: String] = [:]
    private(set) var isImporting = false
    var open: Clip?
    var problem: String?

    @ObservationIgnored let store: RecordingStore
    @ObservationIgnored private var work: [Clip.ID: Task<Void, Never>] = [:]
    @ObservationIgnored private var waitingToCopy: (id: Clip.ID, url: URL)?
    @ObservationIgnored let sharing: HostedSharing
    @ObservationIgnored private var pasteboardChange = -1
    @ObservationIgnored private let preferences: UserDefaults

    init(store: RecordingStore = RecordingStore(), sharing: HostedSharing? = nil, preferences: UserDefaults = .standard) {
        self.store = store
        self.sharing = sharing ?? HostedSharing()
        self.preferences = preferences
        let finished = Set(store.recordings().map(\.lastPathComponent))
        // Left behind when the app was closed mid-recording; the movie was never finished.
        for folder in (try? FileManager.default.contentsOfDirectory(at: store.root, includingPropertiesForKeys: nil)) ?? []
        where !finished.contains(folder.lastPathComponent) {
            try? FileManager.default.removeItem(at: folder)
        }
        clips = store.recordings().compactMap(load)
        self.sharing.folders = { store.recordings() }
        self.sharing.onMessage = { [weak self] in self?.problem = $0 }
    }

    private func load(_ folder: URL) -> Clip? {
        store.info(at: folder).map { Clip(folder: folder, info: $0, details: store.libraryDetails(at: folder)) }
    }

    // MARK: - Adding

    /// Saves the metadata for a movie already in `folder` and starts its finished copy.
    @discardableResult
    func add(_ folder: URL, duration: Double, source: String, captions: [CaptionCue]?) async throws -> Clip {
        var info = RecordingInfo(createdAt: .now, durationSeconds: duration, sourceApp: source, sourceBundleID: "",
                                 sourceWindowTitle: "", transcript: "", captureFormat: .portrait)
        info.creatorLayout = .screen
        info.originalCaptions = captions
        info.transcript = (captions ?? []).map(\.text).joined(separator: " ")
        var clip = Clip(folder: folder, info: info, details: RecordingLibraryDetails())
        if captions != nil { clip.details.creator = styled(info.originalEdit) }
        try store.finish(folder: folder, info: info, contactSheetJPEG: nil)
        try store.saveLibraryDetails(clip.details, at: folder)
        await Self.writeThumbnail(of: clip.video, to: clip.thumbnail)
        clips.insert(clip, at: 0)
        prepare(clip, copy: true)
        return clip
    }

    func add(movie source: URL, from name: String) async {
        isImporting = true
        defer { isImporting = false }
        var folder: URL?
        do {
            let made = try store.makeFolder()
            folder = made
            let video = made.appendingPathComponent(RecordingStore.videoName)
            // Captions read the source because its voice track is still separate there.
            async let captions = try? SpeechCaptions.transcribe(AVURLAsset(url: source))
            try await MovieImport.normalize(source, to: video)
            let duration = try await AVURLAsset(url: video).load(.duration).seconds
            open = try await add(made, duration: duration, source: name, captions: await captions)
            try? FileManager.default.removeItem(at: source)
        } catch {
            if let folder { try? FileManager.default.removeItem(at: folder) }
            problem = error.localizedDescription
        }
    }

    /// Picks up screen recordings the broadcast extension finished.
    func collectScreenRecordings() async {
        guard !isImporting, let inbox = ScreenInbox.folder else { return }
        for file in ScreenInbox.waiting(in: inbox) {
            // Moved first, so a recording that can't be read isn't tried again on every launch.
            let movie = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mov")
            guard (try? FileManager.default.moveItem(at: file, to: movie)) != nil else { continue }
            await add(movie: movie, from: "Screen")
        }
    }

    // MARK: - Finished copy

    /// Captions, then the rendered video, then the clipboard. A newer call for the same clip replaces this one.
    func prepare(_ clip: Clip, copy: Bool) {
        let previous = work[clip.id]
        previous?.cancel()
        if copied == clip.id { copied = nil }
        // The link shows the version from before this edit.
        if copiedLink == clip.id { copiedLink = nil }
        status[clip.id] = clip.info.originalCaptions == nil ? .captioning : .rendering
        let background = UIApplication.shared.beginBackgroundTask()
        work[clip.id] = Task {
            defer { UIApplication.shared.endBackgroundTask(background) }
            await previous?.value
            guard !Task.isCancelled else { return }
            var clip = clips.first { $0.id == clip.id } ?? clip
            do {
                if clip.info.originalCaptions == nil {
                    do { clip = try await caption(clip) } catch is CancellationError { throw CancellationError() } catch {
                        captionProblems[clip.id] = error.localizedDescription
                    }
                    status[clip.id] = .rendering
                }
                let url = try await RenderedClip.file(in: clip.folder, info: clip.info, details: clip.details)
                try Task.checkCancellation()
                status[clip.id] = .ready(url)
                if copy { put(url, id: clip.id) }
            } catch {
                if !Task.isCancelled { status[clip.id] = .failed(error.localizedDescription) }
            }
        }
    }

    private func caption(_ clip: Clip) async throws -> Clip {
        captionProblems[clip.id] = nil
        var clip = clip
        let cues = try await SpeechCaptions.transcribe(AVURLAsset(url: clip.video))
        clip.info.originalCaptions = cues
        clip.info.transcript = cues.map(\.text).joined(separator: " ")
        clip.details.creator = styled(clip.info.originalEdit)
        try store.finish(folder: clip.folder, info: clip.info, contactSheetJPEG: nil)
        try save(clip)
        return clip
    }

    func copy(_ clip: Clip) {
        if case .ready(let url) = status[clip.id] { put(url, id: clip.id) } else { prepare(clip, copy: true) }
    }

    private func put(_ url: URL, id: Clip.ID) {
        // iOS ignores clipboard changes from the background, so this waits for the app to return.
        guard UIApplication.shared.applicationState == .active else { return waitingToCopy = (id, url) }
        if url.isFileURL {
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return }
            UIPasteboard.general.setData(data, forPasteboardType: UTType.mpeg4Movie.identifier)
        } else {
            UIPasteboard.general.string = url.absoluteString
        }
        pasteboardChange = UIPasteboard.general.changeCount
        copied = url.isFileURL ? id : nil
        copiedLink = url.isFileURL ? nil : id
    }

    /// Uploads the finished copy and puts its viewing link on the clipboard while the upload runs.
    func copyLink(_ clip: Clip, replacingRevoked: Bool = false) async throws {
        guard case .ready(let file) = status[clip.id] else { return }
        let date = clip.info.createdAt.formatted(date: .abbreviated, time: .shortened)
        let url = try await sharing.link(for: .init(folder: clip.folder, file: file, title: "Video · \(date)", duration: clip.length),
                                         replacingRevoked: replacingRevoked)
        if status[clip.id] == .ready(file) { put(url, id: clip.id) }
    }

    func becameActive() {
        if let waiting = waitingToCopy {
            waitingToCopy = nil
            if !waiting.url.isFileURL || FileManager.default.fileExists(atPath: waiting.url.path) { put(waiting.url, id: waiting.id) }
        } else if copied != nil || copiedLink != nil, UIPasteboard.general.changeCount != pasteboardChange {
            copied = nil
            copiedLink = nil
        }
    }

    // MARK: - Editing

    private func styled(_ edit: CreatorEdit) -> CreatorEdit {
        var edit = edit
        edit.style = preferences.string(forKey: "captionStyle").flatMap(CreatorEdit.Style.init) ?? edit.style
        edit.position = preferences.string(forKey: "captionPosition").flatMap(CreatorEdit.Position.init) ?? edit.position
        return edit
    }

    func apply(_ edit: CreatorEdit, to clip: Clip) {
        var clip = clip
        var edit = edit
        edit.cues.removeAll { $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        preferences.set(edit.style.rawValue, forKey: "captionStyle")
        preferences.set(edit.position.rawValue, forKey: "captionPosition")
        guard edit != clip.edit else { return }
        clip.details.creator = edit
        commit(clip)
    }

    func trim(_ clip: Clip, to range: ClosedRange<Double>) {
        var clip = clip
        let whole = range.lowerBound < 0.05 && range.upperBound > clip.info.durationSeconds - 0.05
        clip.details.trimStart = whole ? nil : range.lowerBound
        clip.details.trimEnd = whole ? nil : range.upperBound
        guard clip != clips.first(where: { $0.id == clip.id }) else { return }
        commit(clip)
    }

    private func commit(_ clip: Clip) {
        do {
            try save(clip)
            prepare(clip, copy: true)
        } catch { problem = error.localizedDescription }
    }

    private func save(_ clip: Clip) throws {
        try store.saveLibraryDetails(clip.details, at: clip.folder)
        if let index = clips.firstIndex(where: { $0.id == clip.id }) { clips[index] = clip }
        if open?.id == clip.id { open = clip }
    }

    func hasLink(_ clip: Clip) -> Bool {
        HostedSharing.receipts(in: clip.folder).contains { $0.linked && $0.user == sharing.account }
    }

    /// Keeps the video here when its link could not be turned off.
    func deleteWithLink(_ clip: Clip) async {
        do {
            try await sharing.remove(clip.folder, deletingHosted: true)
            delete(clip)
        } catch { problem = "The link could not be turned off, so nothing was deleted. Check your connection and try again." }
    }

    func delete(_ clip: Clip) {
        let running = work.removeValue(forKey: clip.id)
        running?.cancel()
        clips.removeAll { $0.id == clip.id }
        status[clip.id] = nil
        if open?.id == clip.id { open = nil }
        if waitingToCopy?.id == clip.id { waitingToCopy = nil }
        Task {
            await running?.value
            try? await sharing.remove(clip.folder, deletingHosted: false)
            try? FileManager.default.removeItem(at: clip.folder)
        }
    }

    func saveToPhotos(_ url: URL) async -> Bool {
        guard await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized else {
            problem = "Allow Arrowclip to add videos in Settings › Privacy & Security › Photos."
            return false
        }
        do {
            try await PHPhotoLibrary.shared().performChanges { PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url) }
            return true
        } catch {
            problem = error.localizedDescription
            return false
        }
    }

    private static func writeThumbnail(of video: URL, to destination: URL) async {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: video))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 540, height: 960)
        guard let image = try? await generator.image(at: CMTime(seconds: 0.4, preferredTimescale: 600)).image else { return }
        try? UIImage(cgImage: image).jpegData(compressionQuality: 0.8)?.write(to: destination, options: .atomic)
    }
}

/// A video chosen from Photos, copied out before the picker's file goes away.
struct PickedMovie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let copy = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + "." + received.file.pathExtension)
            try FileManager.default.copyItem(at: received.file, to: copy)
            return PickedMovie(url: copy)
        }
    }
}
