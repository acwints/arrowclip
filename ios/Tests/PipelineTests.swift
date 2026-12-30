import AVFoundation
import ArrowclipCore
import XCTest
@testable import Arrowclip

final class PipelineTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: folder) }

    /// What the broadcast extension leaves: one picture, a mono voice track and stereo app sound.
    func testScreenRecordingBecomesOneMovieWithOneMixedAudioTrack() async throws {
        let source = try await makeMovie("screen.mov", voices: [1, 2], transform: CGAffineTransform(rotationAngle: .pi / 2))
        let output = folder.appendingPathComponent("out.mp4")
        try await MovieImport.normalize(source, to: output)
        let asset = AVURLAsset(url: output)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        let video = try await asset.loadTracks(withMediaType: .video)
        XCTAssertEqual(audio.count, 1)
        XCTAssertEqual(video.count, 1)
        let transform = try await video[0].load(.preferredTransform)
        XCTAssertEqual(transform.b, 1, accuracy: 0.001)
        let seconds = try await asset.load(.duration).seconds
        XCTAssertEqual(seconds, 2, accuracy: 0.15)
    }

    func testMovieWithoutSoundImports() async throws {
        let output = folder.appendingPathComponent("out.mp4")
        try await MovieImport.normalize(try await makeMovie("silent.mov", voices: []), to: output)
        let tracks = try await AVURLAsset(url: output).load(.tracks)
        XCTAssertEqual(tracks.count, 1)
    }

    /// The finished copy has upright captions inside the area feeds keep clear, and nothing elsewhere.
    @MainActor func testFinishedCopyDrawsCaptionAndTrims() async throws {
        let original = folder.appendingPathComponent(RecordingStore.videoName)
        try FileManager.default.moveItem(at: try await makeMovie("clean.mov", voices: [1]), to: original)
        var info = RecordingInfo(createdAt: .now, durationSeconds: 2, sourceApp: "Camera", sourceBundleID: "", sourceWindowTitle: "", transcript: "")
        info.originalCaptions = [CaptionCue(start: 0, end: 2, text: "TTTTTTTT")]
        var details = RecordingLibraryDetails(trimStart: 0.5, trimEnd: 1.5)
        details.creator = info.originalEdit
        details.creator?.style = .highlight
        let copy = try await RenderedClip.file(in: folder, info: info, details: details)
        let seconds = try await AVURLAsset(url: copy).load(.duration).seconds
        XCTAssertEqual(seconds, 1, accuracy: 0.1)

        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: copy))
        let image = try await generator.image(at: CMTime(value: 1, timescale: 2)).image
        let pixels = Pixels(image)
        let safe = CreatorLayout.safeRegion(in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let yellow = pixels.rows { $0 > 180 && $1 > 150 && $2 < 120 }
        let top = image.height - Int(safe.maxY), bottom = image.height - Int(safe.minY)
        XCTAssertFalse(yellow.isEmpty)
        XCTAssertGreaterThanOrEqual(yellow.first ?? 0, top)
        XCTAssertLessThanOrEqual(yellow.last ?? 0, bottom + 2)
        // A capital T has its bar at the top, so upright text has more ink in the upper half.
        let dark = pixels.ink(in: yellow) { $0 < 90 && $1 < 90 && $2 < 90 }
        let half = dark.count / 2
        XCTAssertGreaterThan(dark.prefix(half).reduce(0, +), dark.suffix(half).reduce(0, +))
    }

    @MainActor func testStudioKeepsEditsAndCleansUpUnfinishedFolders() async throws {
        let store = RecordingStore(root: folder)
        let unfinished = try store.makeFolder(date: .distantPast)
        let defaults = UserDefaults(suiteName: UUID().uuidString)!
        let studio = Studio(store: store, preferences: defaults)
        XCTAssertFalse(FileManager.default.fileExists(atPath: unfinished.path))
        let made = try store.makeFolder()
        try FileManager.default.moveItem(at: try await makeMovie("clean.mov", voices: [1]), to: made.appendingPathComponent(RecordingStore.videoName))
        let clip = try await studio.add(made, duration: 2, source: "Camera", captions: [CaptionCue(start: 0, end: 1, text: "Helo"), CaptionCue(start: 1, end: 2, text: "there")])
        var edit = clip.edit
        edit.cues[0].text = "Hello"
        edit.cues[1].text = "  "
        edit.style = .bold
        studio.apply(edit, to: clip)
        studio.trim(try XCTUnwrap(studio.clips.first), to: 0.2...1.4)

        let reopened = try XCTUnwrap(Studio(store: store, preferences: defaults).clips.first)
        XCTAssertEqual(reopened.edit.cues.map(\.text), ["Hello"])
        XCTAssertEqual(reopened.edit.style, .bold)
        XCTAssertEqual(reopened.trim, 0.2...1.4)
        for _ in 0..<100 {
            if case .ready = studio.status[clip.id] { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard case .ready(let url) = studio.status[clip.id] else { return XCTFail("\(String(describing: studio.status[clip.id]))") }
        let seconds = try await AVURLAsset(url: url).load(.duration).seconds
        XCTAssertEqual(seconds, 1.2, accuracy: 0.1)
    }

    func testInboxWaitsForRecordingsStillBeingWritten() throws {
        for name in ["done.mov", "live.partial", "cut-short.partial"] { try Data([1]).write(to: folder.appendingPathComponent(name)) }
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-300)],
                                              ofItemAtPath: folder.appendingPathComponent("cut-short.partial").path)
        XCTAssertEqual(ScreenInbox.waiting(in: folder).map(\.lastPathComponent), ["cut-short.partial", "done.mov"])
    }

    func testInterruptedImportIsFoundAgainUntilItsThirdTry() throws {
        var file = folder.appendingPathComponent("recording.mov")
        try Data([1]).write(to: file)
        for _ in 1...3 {
            XCTAssertEqual(ScreenInbox.waiting(in: folder).map(\.lastPathComponent), [file.lastPathComponent])
            file = try XCTUnwrap(ScreenInbox.claim(file))
        }
        XCTAssertNil(ScreenInbox.claim(file))
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
    }

    // MARK: - Fixtures

    private func makeMovie(_ name: String, voices: [Int], transform: CGAffineTransform = .identity) async throws -> URL {
        let url = folder.appendingPathComponent(name)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 360, AVVideoHeightKey: 640,
        ])
        video.transform = transform
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: 360, kCVPixelBufferHeightKey as String: 640,
        ])
        writer.add(video)
        let sounds = voices.map { channels in
            AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: channels, AVEncoderBitRateKey: 64_000 * channels,
            ])
        }
        sounds.forEach { $0.expectsMediaDataInRealTime = true; writer.add($0) }
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for (input, channels) in zip(sounds, voices) {
            input.append(try tone(channels: channels, seconds: 2))
        }
        for frame in 0..<60 {
            while !video.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer)
            CVPixelBufferLockBaseAddress(buffer!, [])
            memset(CVPixelBufferGetBaseAddress(buffer!), 255, CVPixelBufferGetDataSize(buffer!))
            CVPixelBufferUnlockBaseAddress(buffer!, [])
            adaptor.append(buffer!, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30))
        }
        video.markAsFinished()
        sounds.forEach { $0.markAsFinished() }
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
        return url
    }

    private func tone(channels: Int, seconds: Double) throws -> CMSampleBuffer {
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 44_100, channels: AVAudioChannelCount(channels), interleaved: true)!
        let count = Int(seconds * 44_100)
        let samples = (0..<count * channels).map { Int16(8000 * sin(Double($0 / channels) * 0.06)) }
        let size = samples.count * 2
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: size, blockAllocator: nil, customBlockSource: nil,
                                           offsetToData: 0, dataLength: size, flags: 0, blockBufferOut: &block)
        CMBlockBufferReplaceDataBytes(with: samples, blockBuffer: block!, offsetIntoDestination: 0, dataLength: size)
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block!, formatDescription: format.formatDescription,
            sampleCount: count, presentationTimeStamp: .zero, packetDescriptions: nil, sampleBufferOut: &sample)
        return try XCTUnwrap(sample)
    }

    private struct Pixels {
        let width: Int, height: Int
        var bytes: [UInt8]
        init(_ image: CGImage) {
            width = image.width; height = image.height
            bytes = [UInt8](repeating: 0, count: width * height * 4)
            let context = CGContext(data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        private func count(_ y: Int, _ match: (UInt8, UInt8, UInt8) -> Bool) -> Int {
            (0..<width).filter { x in let i = (y * width + x) * 4; return match(bytes[i], bytes[i + 1], bytes[i + 2]) }.count
        }
        func rows(_ match: (UInt8, UInt8, UInt8) -> Bool) -> [Int] { (0..<height).filter { count($0, match) > 5 } }
        func ink(in rows: [Int], _ match: (UInt8, UInt8, UInt8) -> Bool) -> [Int] {
            rows.map { count($0, match) }.drop { $0 == 0 }.reversed().drop { $0 == 0 }.reversed()
        }
    }
}
