import Foundation

/// Metadata written next to each recording as `recording.json`.
public struct RecordingInfo: Codable, Equatable, Sendable {
    public var createdAt: Date
    public var durationSeconds: Double
    public var sourceApp: String
    public var sourceBundleID: String
    public var sourceWindowTitle: String
    public var transcript: String
    public var captureFormat: CaptureFormat?
    public var creatorLayout: CreatorLayout?
    /// Nil for recordings made before captions were kept separately; theirs are part of the video.
    public var originalCaptions: [CaptionCue]?
    public var captionsEnabled: Bool?

    public var originalEdit: CreatorEdit {
        CreatorEdit(layout: creatorLayout ?? .screen, cues: originalCaptions ?? [], captionsEnabled: captionsEnabled ?? true)
    }

    /// What was said, using corrected captions when there are any.
    public func transcript(edited: CreatorEdit?) -> String {
        guard let edited else { return transcript }
        let captions = edited.cues.map(\.text).joined(separator: " ")
        guard originalCaptions == nil else { return captions }
        return [transcript, captions].filter { !$0.isEmpty }.joined(separator: " ")
    }

    public init(createdAt: Date, durationSeconds: Double, sourceApp: String, sourceBundleID: String,
                sourceWindowTitle: String, transcript: String, captureFormat: CaptureFormat? = nil) {
        self.createdAt = createdAt
        self.durationSeconds = durationSeconds
        self.sourceApp = sourceApp
        self.sourceBundleID = sourceBundleID
        self.sourceWindowTitle = sourceWindowTitle
        self.transcript = transcript
        self.captureFormat = captureFormat
    }
}

/// User changes saved separately from the original recording and its capture metadata.
public struct RecordingLibraryDetails: Codable, Equatable, Sendable {
    public var title: String?
    public var isKept: Bool
    public var trimStart: Double?
    public var trimEnd: Double?
    public var creator: CreatorEdit?

    public init(title: String? = nil, isKept: Bool = false, trimStart: Double? = nil, trimEnd: Double? = nil) {
        self.title = title
        self.isKept = isKept
        self.trimStart = trimStart
        self.trimEnd = trimEnd
    }
}

/// On-disk layout of finished recordings. Other apps (Prefill) read this, so the names are a contract:
///
///     <root>/<yyyyMMdd-HHmmss>/recording.mp4
///                              transcript.txt
///                              contact-sheet.jpg
///                              recording.json
///                              library.json (when edited)
///                              arrowclip.mp4 (captions, background and trim applied; what gets pasted)
///                              arrowclip.json (the edits arrowclip.mp4 was made from)
public struct RecordingStore: Sendable {
    public static let videoName = "recording.mp4"
    public static let transcriptName = "transcript.txt"
    public static let contactSheetName = "contact-sheet.jpg"
    public static let infoName = "recording.json"
    public static let libraryDetailsName = "library.json"
    public static let copyName = "arrowclip.mp4"
    public static let copyRecipeName = "arrowclip.json"
    public static let keepLatest = 20

    public static var defaultRoot: URL {
        #if os(iOS)
        URL.applicationSupportDirectory.appendingPathComponent("Recordings", isDirectory: true)
        #else
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Arrowclip/Recordings", isDirectory: true)
        #endif
    }

    public let root: URL

    public init(root: URL = RecordingStore.defaultRoot) {
        self.root = root
    }

    public static func folderName(for date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f.string(from: date)
    }

    /// Creates a fresh folder for a recording that starts now and returns it.
    public func makeFolder(date: Date = Date()) throws -> URL {
        var name = Self.folderName(for: date)
        var url = root.appendingPathComponent(name, isDirectory: true)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            name = "\(Self.folderName(for: date))-\(n)"
            url = root.appendingPathComponent(name, isDirectory: true)
            n += 1
        }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Writes the transcript, optional contact sheet and metadata next to an already-written `recording.mp4`.
    public func finish(folder: URL, info: RecordingInfo, contactSheetJPEG: Data?) throws {
        try Data(info.transcript.utf8).write(to: folder.appendingPathComponent(Self.transcriptName), options: .atomic)
        if let contactSheetJPEG {
            try contactSheetJPEG.write(to: folder.appendingPathComponent(Self.contactSheetName), options: .atomic)
        }
        try Self.encoder.encode(info).write(to: folder.appendingPathComponent(Self.infoName), options: .atomic)
    }

    /// Finished recordings, newest first (folders that contain `recording.json`).
    public func recordings() -> [URL] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
            return []
        }
        return items
            .filter { fm.fileExists(atPath: $0.appendingPathComponent(Self.infoName).path) }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    public func info(at folder: URL) -> RecordingInfo? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(Self.infoName)) else { return nil }
        return try? Self.decoder.decode(RecordingInfo.self, from: data)
    }

    public func libraryDetails(at folder: URL) -> RecordingLibraryDetails {
        (try? readLibraryDetails(at: folder)) ?? RecordingLibraryDetails()
    }

    public func saveLibraryDetails(_ details: RecordingLibraryDetails, at folder: URL) throws {
        // Preserve existing user edits if their sidecar cannot be read.
        _ = try readLibraryDetails(at: folder)
        let sidecar = folder.appendingPathComponent(Self.libraryDetailsName)
        try Self.encoder.encode(details).write(to: sidecar, options: .atomic)
    }

    private func readLibraryDetails(at folder: URL) throws -> RecordingLibraryDetails {
        let sidecar = folder.appendingPathComponent(Self.libraryDetailsName)
        do {
            let data = try Data(contentsOf: sidecar)
            return try Self.decoder.decode(RecordingLibraryDetails.self, from: data)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return RecordingLibraryDetails()
        }
    }

    private func preservesOriginal(at folder: URL) -> Bool {
        guard let details = try? readLibraryDetails(at: folder) else { return true }
        return details.isKept || details.trimStart != nil || details.trimEnd != nil || details.creator != nil
    }

    public var nextCaptureFormat: CaptureFormat {
        recordings().first.flatMap { info(at: $0)?.captureFormat } ?? .wide
    }

    /// Retains kept or trimmed recordings and the newest `keep` other finished recordings.
    /// Unfinished folders older than an hour are also cleaned up.
    public func prune(keep: Int = RecordingStore.keepLatest, protecting folders: [URL] = []) {
        let fm = FileManager.default
        // A file URL from the library may have a different parent spelling (/var vs /private/var).
        let protected = Set(folders.map(\.lastPathComponent))
        let candidates = recordings().filter {
            !protected.contains($0.lastPathComponent) && !preservesOriginal(at: $0)
        }
        for old in candidates.dropFirst(keep) { try? fm.removeItem(at: old) }
        guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles]) else {
            return
        }
        for item in items where !fm.fileExists(atPath: item.appendingPathComponent(Self.infoName).path) {
            let created = (try? item.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            if Date().timeIntervalSince(created) > 3600, !preservesOriginal(at: item) {
                try? fm.removeItem(at: item)
            }
        }
    }

    public static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()

    public static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}
