import AppKit
import ArrowclipCore
import XCTest
@testable import Arrowclip

final class LibraryTests: XCTestCase {
    private var info: RecordingInfo {
        RecordingInfo(createdAt: Date(), durationSeconds: 78, sourceApp: "Safari", sourceBundleID: "",
                      sourceWindowTitle: "Workspace", transcript: "Original words")
    }

    func testSearchUsesSavedCaptionsAndRetainsSourceAfterRename() {
        var info = info
        info.originalCaptions = [CaptionCue(start: 0, end: 4, text: "Original words")]
        var clip = LibraryClip(id: URL(fileURLWithPath: "/clip"), info: info,
                               details: RecordingLibraryDetails(title: "Launch video"))
        XCTAssertTrue(clip.matches("original"))
        clip.details.creator = CreatorEdit(layout: .screen, cues: [
            CaptionCue(start: 0, end: 2, text: "Updated"),
            CaptionCue(start: 2, end: 4, text: "caption")
        ])
        for query in ["", "LAUNCH", "Safari", "workspace", "updated caption"] {
            XCTAssertTrue(clip.matches(query), query)
        }
        XCTAssertFalse(clip.matches("original"))
        clip.details.creator?.cues = []
        XCTAssertEqual(clip.transcript, "")
    }

    func testPosterDurationUsesTrim() {
        var clip = LibraryClip(id: URL(fileURLWithPath: "/clip"), info: info, details: RecordingLibraryDetails())
        XCTAssertEqual(clip.length, 78)
        clip.details.trimStart = 12.5
        clip.details.trimEnd = 30
        XCTAssertEqual(clip.length, 17.5)
        clip.details.trimEnd = 10
        XCTAssertEqual(clip.length, 78)
    }

    func testPlaybackClock() {
        XCTAssertEqual(PlaybackClock.string(59.95), "0:59")
        XCTAssertEqual(PlaybackClock.string(60), "1:00")
        XCTAssertEqual(PlaybackClock.string(3723), "1:02:03")
        for invalid in [Double.nan, .infinity, -1] {
            XCTAssertEqual(PlaybackClock.string(invalid), "0:00")
        }
    }

    @MainActor func testClosingInspectorAllowsFinalReadsWithoutReopeningDraft() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let model = LibraryModel(store: RecordingStore(root: root)) { _ in false }
        model.selection = root
        let original = CreatorEdit(layout: .screen, cues: [])
        model.draft = original
        let binding = try XCTUnwrap(model.inspectorDraft)
        binding.wrappedValue.style = .highlight
        XCTAssertEqual(model.draft?.style, .highlight)
        model.draft = nil
        XCTAssertNil(model.inspectorDraft)
        XCTAssertEqual(binding.wrappedValue.captionsEnabled, original.captionsEnabled)
        binding.wrappedValue.style = .bold
        XCTAssertNil(model.draft)
    }

    @MainActor func testLibraryStartsInGridAndPersistsActionsWithoutSelecting() async throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RecordingStore(root: root)
        let folder = try store.makeFolder(date: info.createdAt)
        try Data().write(to: folder.appendingPathComponent(RecordingStore.videoName))
        try store.finish(folder: folder, info: info, contactSheetJPEG: nil)
        let model = LibraryModel(store: store) { _ in XCTFail("Unexpected share"); return false }
        model.refresh()
        XCTAssertNil(model.selection)
        model.rename("  Tutorial  ", clip: try XCTUnwrap(model.clips.first))
        model.toggleKeep(try XCTUnwrap(model.clips.first))
        model.refresh()
        let clip = try XCTUnwrap(model.clips.first)
        XCTAssertEqual(clip.title, "Tutorial")
        XCTAssertTrue(clip.details.isKept)
        XCTAssertNil(model.selection)
        XCTAssertNil(model.error)
    }
}
