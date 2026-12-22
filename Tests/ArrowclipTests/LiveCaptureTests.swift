import AVFoundation
import ArrowclipCore
import ScreenCaptureKit
import XCTest
@testable import Arrowclip

/// Records the real screen for a few seconds. Set ARROWCLIP_LIVE_OUTPUT to a folder to run it.
final class LiveCaptureTests: XCTestCase {
    func testScreenRecordingWritesOriginalAndCaptionedCopyTogether() async throws {
        guard let path = ProcessInfo.processInfo.environment["ARROWCLIP_LIVE_OUTPUT"] else {
            throw XCTSkip("Set ARROWCLIP_LIVE_OUTPUT to record the screen")
        }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        let original = folder.appendingPathComponent(RecordingStore.videoName)
        let copy = folder.appendingPathComponent(RecordingStore.copyName)
        for file in [original, copy] { try? FileManager.default.removeItem(at: file) }

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let display = try XCTUnwrap(content.displays.first)
        let config = SCStreamConfiguration()
        config.width = 1280
        config.height = 720
        config.queueDepth = 8
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        let collector = try StreamFrameCollector(outputURL: original, copyURL: copy, width: 1280, height: 720,
                                                 recordAudio: false, edit: CreatorEdit(layout: .screen, cues: []))
        let stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: config, delegate: collector)
        try stream.addStreamOutput(collector, type: .screen, sampleHandlerQueue: collector.sampleQueue)
        try await stream.startCapture()
        try await Task.sleep(for: .seconds(2))
        collector.setCaption("Captions appear while recording")
        try await Task.sleep(for: .seconds(2))
        collector.setCaption(nil)
        try await Task.sleep(for: .seconds(1))
        try await stream.stopCapture()
        let clock = ContinuousClock()
        let start = clock.now
        let result = await collector.finish()
        print("LIVE finish took \(clock.now - start)")
        XCTAssertTrue(result.wroteVideo)
        XCTAssertTrue(result.wroteCopy)
        XCTAssertTrue(result.copyHasCaptions)
        for file in [original, copy] {
            let duration = try await AVURLAsset(url: file).load(.duration).seconds
            print("LIVE \(file.lastPathComponent) \(duration)s")
            XCTAssertGreaterThan(duration, 1.5)
        }
    }
}
