import ArrowclipCore
import XCTest

final class RecordingStoreTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("arrowclip-tests-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    func testFolderNameFormat() {
        var c = DateComponents()
        c.year = 2026; c.month = 11; c.day = 30; c.hour = 9; c.minute = 5; c.second = 7
        let date = Calendar.current.date(from: c)!
        XCTAssertEqual(RecordingStore.folderName(for: date), "20261130-090507")
    }

    func testFinishWritesContractFiles() throws {
        let store = RecordingStore(root: root)
        let folder = try store.makeFolder()
        try Data("video".utf8).write(to: folder.appendingPathComponent(RecordingStore.videoName))
        let info = RecordingInfo(createdAt: Date(timeIntervalSince1970: 1_800_000_000), durationSeconds: 12.5,
                                 sourceApp: "Safari", sourceBundleID: "com.apple.Safari",
                                 sourceWindowTitle: "Docs", transcript: "hello world")
        try store.finish(folder: folder, info: info, contactSheetJPEG: Data([0xFF, 0xD8]))

        for name in ["recording.mp4", "transcript.txt", "contact-sheet.jpg", "recording.json"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path), name)
        }
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("transcript.txt"), encoding: .utf8), "hello world")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: folder.appendingPathComponent("recording.json"))) as! [String: Any]
        XCTAssertEqual(Set(json.keys), ["createdAt", "durationSeconds", "sourceApp", "sourceBundleID", "sourceWindowTitle", "transcript"])
        XCTAssertEqual(json["createdAt"] as? String, "2027-01-15T08:00:00Z")
        XCTAssertEqual(store.info(at: folder), info)
    }

    func testFinishWithoutContactSheetStillSavesRecording() throws {
        let store = RecordingStore(root: root)
        let folder = try store.makeFolder()
        let videoURL = folder.appendingPathComponent(RecordingStore.videoName)
        try Data("video".utf8).write(to: videoURL)
        let info = RecordingInfo(createdAt: Date(timeIntervalSince1970: 1_800_000_000), durationSeconds: 8.0,
                                 sourceApp: "Screen", sourceBundleID: "", sourceWindowTitle: "", transcript: "saved")
        try store.finish(folder: folder, info: info, contactSheetJPEG: nil)

        XCTAssertTrue(FileManager.default.fileExists(atPath: videoURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(RecordingStore.infoName).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent(RecordingStore.transcriptName).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent(RecordingStore.contactSheetName).path))
        XCTAssertEqual(store.recordings().map(\.lastPathComponent), [folder.lastPathComponent])
        XCTAssertEqual(store.info(at: folder), info)
    }

    func testPruneKeepsNewest() throws {
        let store = RecordingStore(root: root)
        for i in 0..<5 {
            let folder = root.appendingPathComponent("2026010\(i)-000000")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: folder.appendingPathComponent(RecordingStore.infoName))
        }
        let uploading = root.appendingPathComponent("20260100-000000")
        store.prune(keep: 2, protecting: [uploading])
        XCTAssertEqual(store.recordings().map(\.lastPathComponent), ["20260104-000000", "20260103-000000", "20260100-000000"])
        store.prune(keep: 2)
        XCTAssertEqual(store.recordings().map(\.lastPathComponent), ["20260104-000000", "20260103-000000"])
    }

    func testLibraryEditsPreserveOriginalFilesAndLegacyDefaults() throws {
        let store = RecordingStore(root: root)
        let folder = try store.makeFolder()
        let info = RecordingInfo(createdAt: Date(timeIntervalSince1970: 1_800_000_000), durationSeconds: 12.5,
                                 sourceApp: "Safari", sourceBundleID: "com.apple.Safari",
                                 sourceWindowTitle: "Docs", transcript: "hello world")
        let video = Data("original video".utf8)
        let videoURL = folder.appendingPathComponent(RecordingStore.videoName)
        try video.write(to: videoURL)
        try store.finish(folder: folder, info: info, contactSheetJPEG: Data())
        XCTAssertEqual(store.libraryDetails(at: folder), RecordingLibraryDetails())
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent(RecordingStore.libraryDetailsName).path))

        let edit = RecordingLibraryDetails(title: "Launch Preview", isKept: true, trimStart: 0.5, trimEnd: 8.5)
        try store.saveLibraryDetails(edit, at: folder)

        XCTAssertEqual(store.libraryDetails(at: folder), edit)
        XCTAssertEqual(store.recordings().map(\.lastPathComponent), [folder.lastPathComponent])
        XCTAssertEqual(store.info(at: folder), info)
        XCTAssertEqual(try Data(contentsOf: videoURL), video)
    }

    func testPruneProtectsKeptTrimmedAndUnreadableLibraryEdits() throws {
        let store = RecordingStore(root: root)
        var folders: [URL] = []
        for day in 1...6 {
            let folder = root.appendingPathComponent("2026010\(day)-000000")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: folder.appendingPathComponent(RecordingStore.infoName))
            folders.append(folder)
        }
        try store.saveLibraryDetails(RecordingLibraryDetails(isKept: true), at: folders[0])
        try store.saveLibraryDetails(RecordingLibraryDetails(trimStart: 0.5, trimEnd: 8.5), at: folders[1])
        let unreadableEdit = Data("malformed".utf8)
        let unreadableSidecar = folders[2].appendingPathComponent(RecordingStore.libraryDetailsName)
        try unreadableEdit.write(to: unreadableSidecar)

        store.prune(keep: 2)

        let expected = [folders[5], folders[4], folders[2], folders[1], folders[0]].map(\.lastPathComponent)
        XCTAssertEqual(store.recordings().map(\.lastPathComponent), expected)
        XCTAssertThrowsError(try store.saveLibraryDetails(RecordingLibraryDetails(title: "New Name"), at: folders[2]))
        XCTAssertEqual(try Data(contentsOf: unreadableSidecar), unreadableEdit)
    }

    func testNextCaptureFormatUsesTheNewestSavedRecording() throws {
        let store = RecordingStore(root: root)
        XCTAssertEqual(store.nextCaptureFormat, .wide)

        let first = Date(timeIntervalSince1970: 1_800_000_000)
        var info = RecordingInfo(createdAt: first, durationSeconds: 4, sourceApp: "Screen", sourceBundleID: "",
                                 sourceWindowTitle: "", transcript: "")
        try store.finish(folder: store.makeFolder(date: first), info: info, contactSheetJPEG: Data())
        XCTAssertEqual(store.nextCaptureFormat, .wide)

        info.createdAt = first.addingTimeInterval(10)
        info.captureFormat = .portrait
        try store.finish(folder: store.makeFolder(date: info.createdAt), info: info, contactSheetJPEG: Data())
        _ = try store.makeFolder(date: first.addingTimeInterval(20))
        XCTAssertEqual(store.nextCaptureFormat, .portrait)

        info.createdAt = first.addingTimeInterval(30)
        info.captureFormat = .wide
        try store.finish(folder: store.makeFolder(date: info.createdAt), info: info, contactSheetJPEG: Data())
        XCTAssertEqual(store.nextCaptureFormat, .wide)
    }

    func testCaptionPhraseKeepsLastWords() {
        let text = (1...20).map(String.init).joined(separator: " ")
        XCTAssertEqual(CaptionText.visiblePhrase(text), (7...20).map(String.init).joined(separator: " "))
    }
}
