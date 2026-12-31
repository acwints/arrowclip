import ArrowclipCore
import WidgetKit
import XCTest
@testable import Arrowclip

final class WidgetTests: XCTestCase {
    override func tearDown() { _ = WidgetSnapshot.write(nil) }

    private func clip(_ id: String = "20261230-151200", words: String = "Hello there") -> Clip {
        let info = RecordingInfo(createdAt: Date(timeIntervalSince1970: 1_798_000_000), durationSeconds: 42, sourceApp: "Camera", sourceBundleID: "", sourceWindowTitle: "", transcript: words)
        return Clip(folder: URL.temporaryDirectory.appendingPathComponent(id), info: info, details: RecordingLibraryDetails(trimStart: 2, trimEnd: 12))
    }

    private func source(_ clip: Clip?, user: String?) -> WidgetSync.Source {
        .init(clip: clip, user: user, isActive: true, isUploading: false, isLinkCopied: false)
    }

    func testSnapshotFollowsTheNewestVideoAndIsClearedOnSignOut() async {
        let sync = WidgetSync(), api = HostedShareAPI(origin: URL(string: "http://127.0.0.1:1")!)
        await sync.update(source(clip(), user: "me"), api: api)
        XCTAssertEqual(WidgetSnapshot.read()?.video?.seconds, 10)
        XCTAssertEqual(WidgetSnapshot.read()?.video?.words, "Hello there")
        await sync.update(source(nil, user: "me"), api: api)
        XCTAssertEqual(WidgetSnapshot.read(), WidgetSnapshot())
        await sync.update(source(clip(), user: nil), api: api)
        XCTAssertNil(WidgetSnapshot.read())
    }

    func testAnUpdateCancelledBySignOutWritesNothing() async {
        let sync = WidgetSync(), api = HostedShareAPI(origin: URL(string: "http://127.0.0.1:1")!), late = source(clip(), user: "me")
        let task = Task {
            while !Task.isCancelled { await Task.yield() }
            await sync.update(late, api: api)
        }
        task.cancel()
        await task.value
        XCTAssertNil(WidgetSnapshot.read())
    }

    func testViewsBelongToOneLink() {
        let link = UUID()
        var old = WidgetSync.video(clip(), link: link, old: nil)
        old.views = 12
        XCTAssertEqual(WidgetSync.video(clip(), link: link, old: old).views, 12)
        XCTAssertNil(WidgetSync.video(clip(), link: UUID(), old: old).views)
        XCTAssertNil(WidgetSync.video(clip(), link: nil, old: old).views)
        XCTAssertNil(WidgetSync.video(clip("other"), link: link, old: old).views)
    }

    func testOnlyAChangedSnapshotIsWritten() {
        let snapshot = WidgetSnapshot(video: WidgetSync.video(clip(), link: nil, old: nil))
        XCTAssertTrue(WidgetSnapshot.write(snapshot))
        XCTAssertFalse(WidgetSnapshot.write(snapshot))
        XCTAssertTrue(WidgetSnapshot.write(nil))
        XCTAssertFalse(WidgetSnapshot.write(nil))
    }

    func testALockedSnapshotIsTriedAgainAndIsNotASignOut() throws {
        XCTAssertNil(try WidgetSnapshot.decode(errSecItemNotFound, nil))
        XCTAssertThrowsError(try WidgetSnapshot.decode(errSecInteractionNotAllowed, nil))
        XCTAssertThrowsError(try WidgetSnapshot.decode(errSecSuccess, Data("{".utf8)))

        let now = Date(timeIntervalSince1970: 1_798_000_000)
        let locked = VideoEntry.timeline(from: now) { try WidgetSnapshot.decode(errSecInteractionNotAllowed, nil) }
        XCTAssertEqual(locked.entries.map(\.isReadable), [false])
        XCTAssertNil(locked.entries[0].snapshot)
        XCTAssertEqual(locked.policy, .after(now.addingTimeInterval(300)))
        let signedOut = VideoEntry.timeline(from: now) { nil }
        XCTAssertEqual(signedOut.entries.map(\.isReadable), [true])
        XCTAssertEqual(signedOut.policy, .never)
    }

    func testDayChangesAtLocalMidnight() throws {
        for zone in ["America/New_York", "Asia/Tokyo"] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
            let recorded = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 23, minute: 30)))
            var video = WidgetSync.video(clip(), link: nil, old: nil)
            video.date = recorded
            let entries = VideoEntry.timeline(WidgetSnapshot(video: video), from: recorded.addingTimeInterval(60), calendar: calendar)
            XCTAssertEqual(entries.dropFirst().map { calendar.component(.hour, from: $0.date) }, [0, 0])
            XCTAssertEqual(entries[1].day(of: video, calendar: calendar), "Yesterday")
            XCTAssertNotEqual(entries[2].day(of: video, calendar: calendar), "Yesterday")
            XCTAssertEqual(VideoEntry.timeline(nil, from: recorded, calendar: calendar).count, 1)
        }
    }
}
