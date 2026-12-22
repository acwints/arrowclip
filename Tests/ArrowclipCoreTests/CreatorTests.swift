import ArrowclipCore
import XCTest

final class CreatorTests: XCTestCase {
    func testTimelineReplacesPartialAndRespectsPausesAndStartOffset() {
        var timeline = CaptionTimeline()
        timeline.receive([CaptionCue(start: 0, end: 0.4, text: "wrong")], isFinal: false)
        timeline.receive([CaptionCue(start: 0, end: 0.4, text: "One"),
                          CaptionCue(start: 0.41, end: 0.6, text: "two.")], isFinal: true)
        timeline.receive([CaptionCue(start: 1.5, end: 2, text: "three")], isFinal: false)
        let cues = timeline.phrases(offset: -0.2, duration: 1.6)
        XCTAssertEqual(cues.map(\.text), ["One two.", "three"])
        XCTAssertEqual(cues.first?.start, 0)
        XCTAssertEqual(cues.last?.start, 1.3)
        XCTAssertEqual(cues.last?.end, 1.6)
        XCTAssertTrue(CreatorEdit(layout: .screen, cues: cues).isValid(duration: 1.6))
    }

    func testInsertionAndValidation() {
        var edit = CreatorEdit(layout: .framed, cues: [CaptionCue(start: 1, end: 2, text: "first")])
        XCTAssertTrue(edit.needsRender)
        XCTAssertNil(edit.insertCaption(at: 1, duration: 3))
        XCTAssertNotNil(edit.insertCaption(at: 1.5, duration: 3))
        XCTAssertFalse(edit.isValid(duration: 3))
        edit.cues[1].text = "second"
        XCTAssertEqual(edit.cues[0].end, 1.5)
        XCTAssertTrue(edit.isValid(duration: 3))
        edit.cues[1].start = 1.4
        XCTAssertFalse(edit.isValid(duration: 3))
        edit.cues[1].start = 2
        XCTAssertFalse(edit.isValid(duration: 3))
        edit.cues[1].start = .nan
        XCTAssertFalse(edit.isValid(duration: 3))
    }

    func testSubtitlesUseTrimmedTimeAndEscapeMarkup() {
        let edit = CreatorEdit(layout: .screen, cues: [
            CaptionCue(start: 0, end: 1, text: "omit"),
            CaptionCue(start: 1.5, end: 2.24, text: "A & B"),
            CaptionCue(start: 2.3, end: 4, text: "<end>")
        ])
        XCTAssertEqual(edit.subtitles(trim: 2...3, webVTT: false),
                       "1\n00:00:00,000 --> 00:00:00,240\nA &amp; B\n\n2\n00:00:00,300 --> 00:00:01,000\n&lt;end&gt;\n\n")
        XCTAssertTrue(edit.subtitles(trim: 2...3, webVTT: true).hasPrefix("WEBVTT\n\n00:00:00.000 --> 00:00:00.240"))
        XCTAssertEqual(CaptionCue.timestamp(3599.9999), "01:00:00.000")
    }

    func testEditsSurviveCleanupAndPreserveOriginal() throws {
        let store = RecordingStore(root: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: store.root) }
        let folder = try store.makeFolder()
        var info = RecordingInfo(createdAt: Date(), durationSeconds: 2, sourceApp: "App", sourceBundleID: "",
                                 sourceWindowTitle: "", transcript: "old")
        info.creatorLayout = .split
        info.originalCaptions = [CaptionCue(start: 0.2, end: 1, text: "old")]
        try store.finish(folder: folder, info: info, contactSheetJPEG: nil)
        var details = RecordingLibraryDetails()
        details.creator = CreatorEdit(layout: .split, cues: [CaptionCue(start: 0.2, end: 1, text: "new")])
        try store.saveLibraryDetails(details, at: folder)
        store.prune(keep: 0)
        XCTAssertEqual(store.info(at: folder)?.originalCaptions, info.originalCaptions)
        XCTAssertEqual(store.libraryDetails(at: folder), details)
    }

    func testPortraitRegionsRespectScreenOrigin() {
        let portrait = CGRect(x: -720, y: 240, width: 540, height: 960)
        let camera = CreatorLayout.cameraRegion(in: portrait)
        XCTAssertEqual(camera.maxY, portrait.maxY)
        XCTAssertEqual(camera.width, portrait.width)
        let safe = CreatorLayout.safeRegion(in: portrait)
        XCTAssertTrue(portrait.contains(safe))
        XCTAssertLessThan(safe.maxX, portrait.maxX - 70)
        XCTAssertGreaterThan(safe.minY, portrait.minY + 180)
    }

    func testCaptionsBurnedIntoOlderRecordingsStaySearchable() {
        var info = RecordingInfo(createdAt: Date(), durationSeconds: 2, sourceApp: "", sourceBundleID: "",
                                 sourceWindowTitle: "", transcript: "spoken")
        XCTAssertFalse(info.originalEdit.needsRender)
        XCTAssertEqual(info.transcript(edited: info.originalEdit), "spoken")
        info.originalCaptions = [CaptionCue(start: 0, end: 1, text: "spoken")]
        XCTAssertTrue(info.originalEdit.needsRender)
        XCTAssertEqual(info.transcript(edited: CreatorEdit(layout: .screen, cues: [])), "")
        info.captionsEnabled = false
        XCTAssertFalse(info.originalEdit.needsRender)
    }
}
