@testable import Arrowclip
import AVFoundation
import ArrowclipCore
import ImageIO
import XCTest

final class ClipExportTests: XCTestCase {
    func testCreatorRendersCaptionAtSourceTimeAfterTrimAndPreservesAudio() async throws {
        let folder = try makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("original.mp4")
        let output = folder.appendingPathComponent("creator.mp4")
        try await writePortraitMovie(to: source)
        let original = try Data(contentsOf: source)
        var edit = CreatorEdit(layout: .framed, cues: [CaptionCue(start: 0.8, end: 1.3, text: "Test clip")])
        edit.style = .highlight
        edit.background = .ocean
        try await ClipExport.export(source: source, to: output, trim: 0.6...1.8, creator: edit)
        let asset = AVURLAsset(url: output)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(audio.count, 1)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        func pixels(_ time: Double) async throws -> [UInt8] {
            let image = try await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)).image
            XCTAssertEqual(image.width, 64)
            XCTAssertEqual(image.height, 96)
            let ctx = try XCTUnwrap(CGContext(data: nil, width: 64, height: 96, bitsPerComponent: 8, bytesPerRow: 256,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 96))
            return Array(UnsafeBufferPointer(start: ctx.data?.assumingMemoryBound(to: UInt8.self), count: 64 * 96 * 4))
        }
        let visible = try await pixels(0.4)
        let hidden = try await pixels(1.0)
        XCTAssertGreaterThan(stride(from: 0, to: visible.count, by: 4).map { visible[$0] }.max() ?? 0, 160)
        XCTAssertLessThan(stride(from: 0, to: hidden.count, by: 4).map { hidden[$0] }.max() ?? 0, 110)
        XCTAssertGreaterThan(hidden[1], 50, "Framed background should be visible at the top left")
        XCTAssertEqual(try Data(contentsOf: source), original)
    }

    /// The screen is still, so no new frames arrive while the caption appears and clears.
    func testLiveCopyShowsCaptionsOnAStillScreen() async throws {
        let folder = try makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("copy.mp4")
        let copy = try LiveCopyWriter(url: url, width: 640, height: 360, recordAudio: false,
                                      edit: CreatorEdit(layout: .screen, cues: []))
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, 640, 360, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &buffer)
        let frame = try XCTUnwrap(buffer)
        CVPixelBufferLockBaseAddress(frame, [])
        memset(CVPixelBufferGetBaseAddress(frame), 0, CVPixelBufferGetDataSize(frame))
        CVPixelBufferUnlockBaseAddress(frame, [])
        func time(_ seconds: Double) -> CMTime { CMTime(seconds: 500 + seconds, preferredTimescale: 600) }
        copy.append(frame, at: time(0))
        try await Task.sleep(for: .milliseconds(100))
        copy.setCaption("Hello", at: time(1))
        try await Task.sleep(for: .milliseconds(100))
        copy.setCaption(nil, at: time(2))
        copy.append(frame, at: time(1.5)) // Arrives late; must not break the file.
        try await Task.sleep(for: .milliseconds(100))
        copy.append(frame, at: time(3))
        let finished = await copy.finish()
        XCTAssertTrue(finished)
        XCTAssertTrue(copy.showedCaption)
        let before = try await brightest(url, at: 0.5)
        let during = try await brightest(url, at: 1.5)
        let after = try await brightest(url, at: 2.5)
        XCTAssertLessThan(before, 60)
        XCTAssertGreaterThan(during, 180)
        XCTAssertLessThan(after, 60)
    }

    @MainActor func testPastedCopyFollowsEditsAndLeavesOriginalAlone() async throws {
        let root = try makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = RecordingStore(root: root)
        let folder = try store.makeFolder()
        let source = folder.appendingPathComponent(RecordingStore.videoName)
        let copy = folder.appendingPathComponent(RecordingStore.copyName)
        try await writePortraitMovie(to: source)
        let original = try Data(contentsOf: source)
        var info = RecordingInfo(createdAt: Date(timeIntervalSince1970: 1_700_000_000), durationSeconds: 2, sourceApp: "",
                                 sourceBundleID: "", sourceWindowTitle: "", transcript: "one")
        XCTAssertEqual(RenderedClip.ready(in: folder, recipe: .init(info: info, details: .init())), source)

        // The recorder already wrote a matching copy.
        info.creatorLayout = .screen
        info.originalCaptions = [CaptionCue(start: 0.1, end: 1.0 / 3, text: "one")]
        try store.finish(folder: folder, info: info, contactSheetJPEG: nil)
        XCTAssertNil(RenderedClip.ready(in: folder, recipe: .init(info: info, details: .init())))
        try Data("live copy".utf8).write(to: copy)
        try RenderedClip.markCurrent(in: folder, recipe: .init(info: info, details: .init()))
        let saved = try XCTUnwrap(store.info(at: folder))
        XCTAssertEqual(RenderedClip.ready(in: folder, recipe: .init(info: saved, details: .init())), copy)

        var details = RecordingLibraryDetails(trimStart: 0.5, trimEnd: 1.5)
        details.creator = CreatorEdit(layout: .framed, cues: [CaptionCue(start: 0.1, end: 1, text: "two")])
        XCTAssertNil(RenderedClip.ready(in: folder, recipe: .init(info: saved, details: details)))
        let edited = details
        async let first = RenderedClip.file(in: folder, info: saved, details: edited)
        async let second = RenderedClip.file(in: folder, info: saved, details: edited)
        let files = try await [first, second]
        XCTAssertEqual(files, [copy, copy])
        let length = try await AVURLAsset(url: copy).load(.duration).seconds
        XCTAssertEqual(length, 1, accuracy: 0.12)
        XCTAssertEqual(RenderedClip.ready(in: folder, recipe: .init(info: saved, details: details)), copy)
        XCTAssertNil(RenderedClip.ready(in: folder, recipe: .init(info: saved, details: .init())))
        XCTAssertEqual(try Data(contentsOf: source), original)
    }

    private func brightest(_ url: URL, at seconds: Double) async throws -> UInt8 {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let image = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
        let ctx = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                          bytesPerRow: image.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = try XCTUnwrap(ctx.data?.assumingMemoryBound(to: UInt8.self))
        return UnsafeBufferPointer(start: data, count: image.width * image.height).max() ?? 0
    }

    func testTrimExportsMP4WithAudioAndPortraitOrientation() async throws {
        let folder = try makeTemporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appendingPathComponent("original.mp4")
        let destination = folder.appendingPathComponent("trimmed.mp4")
        try await writePortraitMovie(to: source)
        let original = try Data(contentsOf: source)
        // A Save dialog may explicitly approve replacement of an existing file.
        try Data("old export".utf8).write(to: destination)

        do {
            try await ClipExport.export(source: source, to: destination, trim: 0...10)
            XCTFail("An out-of-bounds trim should fail")
        } catch {
            XCTAssertEqual(try Data(contentsOf: destination), Data("old export".utf8))
        }

        try await ClipExport.export(source: source, to: destination, trim: 0.37...1.37)
        let asset = AVURLAsset(url: destination)
        let duration = try await asset.load(.duration)
        let videos = try await asset.loadTracks(withMediaType: .video)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        let video = try XCTUnwrap(videos.first)
        let size = try await video.load(.naturalSize)
        let transform = try await video.load(.preferredTransform)
        let displaySize = CGRect(origin: .zero, size: size).applying(transform).size
        XCTAssertEqual(duration.seconds, 1, accuracy: 0.12)
        XCTAssertEqual(displaySize.width / displaySize.height, 64.0 / 96.0, accuracy: 0.01)
        XCTAssertEqual(audio.count, 1)
        let preview = await HostedVideoPreview.read(destination)
        XCTAssertEqual(try XCTUnwrap(preview.duration), duration.seconds, accuracy: 0.01)
        let poster = try XCTUnwrap(preview.poster)
        XCTAssertLessThanOrEqual(poster.count, 512 * 1024)
        let image = try XCTUnwrap(CGImageSourceCreateWithData(poster as CFData, nil))
        let frame = try XCTUnwrap(CGImageSourceCreateImageAtIndex(image, 0, nil))
        XCTAssertGreaterThan(frame.height, frame.width)
        XCTAssertEqual(try Data(contentsOf: source), original)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)), ["original.mp4", "trimmed.mp4"])
    }

    func testOriginalCopyProtectsSourceAndLinkedPaths() async throws {
        let folder = try makeTemporaryFolder()
        let fm = FileManager.default
        defer { try? fm.removeItem(at: folder) }
        let source = folder.appendingPathComponent("original.mp4")
        let symlink = folder.appendingPathComponent("symlink.mp4")
        let hardlink = folder.appendingPathComponent("hardlink.mp4")
        let destination = folder.appendingPathComponent("copy.mp4")
        let original = Data("original bytes".utf8)
        try original.write(to: source)
        try fm.createSymbolicLink(at: symlink, withDestinationURL: source)
        try fm.linkItem(at: source, to: hardlink)

        for protectedPath in [source, symlink, hardlink] {
            do {
                try await ClipExport.export(source: source, to: protectedPath, trim: nil)
                XCTFail("The original and paths pointing to it must be protected")
            } catch {
                XCTAssertEqual(try Data(contentsOf: protectedPath), original)
            }
        }

        try await ClipExport.export(source: source, to: destination, trim: nil)
        XCTAssertEqual(try Data(contentsOf: destination), original)
    }

    private func makeTemporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    private func writePortraitMovie(to url: URL) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 96, AVVideoHeightKey: 64,
        ])
        video.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 64, ty: 0)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 96, kCVPixelBufferHeightKey as String: 64,
        ])
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1,
        ])
        writer.add(video)
        writer.add(audio)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: .zero)

        let pool = try XCTUnwrap(adaptor.pixelBufferPool)
        var pixelBuffer: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer), kCVReturnSuccess)
        let frame = try XCTUnwrap(pixelBuffer)
        CVPixelBufferLockBaseAddress(frame, [])
        memset(CVPixelBufferGetBaseAddress(frame), 0, CVPixelBufferGetDataSize(frame))
        CVPixelBufferUnlockBaseAddress(frame, [])

        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 1, interleaved: true))
        let silence = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_000))
        silence.frameLength = 4_000
        memset(silence.int16ChannelData?[0], 0, Int(silence.frameLength) * MemoryLayout<Int16>.size)

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        var frameIndex = 0
        var audioIndex = 0
        while frameIndex < 24 || audioIndex < 24 {
            let canWriteVideo = frameIndex < 24 && video.isReadyForMoreMediaData
            let canWriteAudio = audioIndex < 24 && audio.isReadyForMoreMediaData
            guard clock.now < deadline, writer.status == .writing else {
                XCTFail("Fixture writer stopped at frame \(frameIndex) and audio packet \(audioIndex)")
                writer.cancelWriting()
                throw writer.error ?? CocoaError(.fileWriteUnknown)
            }
            if canWriteVideo {
                let time = CMTime(value: Int64(frameIndex), timescale: 12)
                guard adaptor.append(frame, withPresentationTime: time) else {
                    throw writer.error ?? CocoaError(.fileWriteUnknown)
                }
                frameIndex += 1
                if frameIndex == 24 { video.markAsFinished() }
            }
            if canWriteAudio {
                let time = CMTime(value: Int64(audioIndex), timescale: 12)
                guard audio.append(try audioSample(silence, at: time)) else {
                    throw writer.error ?? CocoaError(.fileWriteUnknown)
                }
                audioIndex += 1
                if audioIndex == 24 { audio.markAsFinished() }
            }
            if !canWriteVideo, !canWriteAudio {
                try await clock.sleep(for: .milliseconds(10))
            }
        }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    private func audioSample(_ buffer: AVAudioPCMBuffer, at time: CMTime) throws -> CMSampleBuffer {
        var sample: CMSampleBuffer?
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 48_000),
                                        presentationTimeStamp: time, decodeTimeStamp: .invalid)
        XCTAssertEqual(CMSampleBufferCreate(allocator: kCFAllocatorDefault, dataBuffer: nil, dataReady: false,
                                           makeDataReadyCallback: nil, refcon: nil,
                                           formatDescription: buffer.format.formatDescription,
                                           sampleCount: Int(buffer.frameLength), sampleTimingEntryCount: 1,
                                           sampleTimingArray: &timing, sampleSizeEntryCount: 0,
                                           sampleSizeArray: nil, sampleBufferOut: &sample), noErr)
        let output = try XCTUnwrap(sample)
        XCTAssertEqual(CMSampleBufferSetDataBufferFromAudioBufferList(
            output, blockBufferAllocator: kCFAllocatorDefault, blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: 0, bufferList: buffer.audioBufferList
        ), noErr)
        XCTAssertEqual(CMSampleBufferSetDataReady(output), noErr)
        return output
    }
}
