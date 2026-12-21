@preconcurrency import AVFoundation
import AppKit
import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import ChalkCore
import ScreenCaptureKit

struct FinishedRecording: Sendable {
    var videoURL: URL
    var contactSheetJPEG: Data?
    var durationSeconds: Double
    var transcript: String
    var cues: [CaptionCue]
}

/// Screen + drawing + microphone recorder built on ScreenCaptureKit and AVAssetWriter. While recording it keeps
/// up to 6 distinct keyframes (`KeyframeSelector`) for the contact sheet and runs on-device transcription.
@MainActor
final class ScreenRecorder {
    private(set) var isRecording = false
    private var isStarting = false
    private var startedAt: Date?
    private var outputURL: URL?
    private var stream: SCStream?
    private var collector: StreamFrameCollector?
    private let audio = LiveTranscriber()
    private let captions = LiveCaptions()
    private var transcript = TranscriptAccumulator()
    private var timeline = CaptionTimeline()
    private var videoStart: TimeInterval = 0
    private var recordedAudioTrack = false

    var onCaptionError: ((String) -> Void)?
    /// ScreenCaptureKit ended the stream on its own (sharing stopped from the menu bar, display disconnected).
    var onStreamStopped: (() -> Void)?

    func start(
        outputURL url: URL,
        showCaptions: Bool,
        creator: Bool,
        format: CaptureFormat,
        displayID: CGDirectDisplayID?,
        displayFrame: CGRect,
        captureFrame: CGRect,
        backingScale: CGFloat,
        excludedWindowIDs: Set<CGWindowID>
    ) async -> Bool {
        guard !isRecording, !isStarting else { return false }
        isStarting = true
        defer { isStarting = false }

        timeline = CaptionTimeline()
        audio.onWords = nil
        let micAuthorized = await Permissions.request(.audio)
        var captionWindowID: CGWindowID?
        if micAuthorized, showCaptions {
            captions.prepare(captureFrame: captureFrame, format: format)
            if creator { captionWindowID = captions.registerPreview() }
        }
        guard let displayID,
              let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false),
              let display = content.displays.first(where: { $0.displayID == displayID }),
              let screen = NSScreen.screens.first(where: {
                  ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
              }),
              screen.frame == displayFrame,
              let sourceRect = VideoGeometry.sourceRect(displayFrame: displayFrame, captureFrame: captureFrame) else {
            captions.close()
            Log.write("recorder: selected display unavailable or changed before capture")
            return false
        }

        // Start captions before the stream so the first words are not lost or late.
        if micAuthorized {
            // If the preview cannot be excluded, keep it hidden rather than baking in uneditable text.
            if creator, !content.windows.contains(where: { $0.windowID == captionWindowID }) {
                captions.close()
            }
            startTranscription(creator: creator)
        }

        let dockLayer = Int(CGWindowLevelForKey(.dockWindow))
        let excludeDock = format != .custom
        let excludedWindows = content.windows.filter {
            excludedWindowIDs.contains($0.windowID) || $0.windowID == captionWindowID
                || (excludeDock && $0.owningApplication?.bundleIdentifier == "com.apple.dock" && $0.windowLayer == dockLayer)
        }
        let filter = SCContentFilter(display: display, excludingWindows: excludedWindows)
        filter.includeMenuBar = format == .custom

        let size = VideoGeometry.size(points: sourceRect.size, scale: backingScale, format: format)

        for attempt in CaptureAttempt.plan(micAuthorized: micAuthorized) {
            if await startStream(attempt, url: url, filter: filter, sourceRect: sourceRect, size: size, creator: creator) {
                videoStart = ProcessInfo.processInfo.systemUptime
                startedAt = Date()
                outputURL = url
                recordedAudioTrack = attempt.recordsMic
                isRecording = true
                Log.write("recorder: started \(size.width)x\(size.height) mp4 audio=\(attempt.recordsMic)")
                return true
            }
        }
        stopTranscription()
        return false
    }

    /// One attempt at starting the screen stream. A half-started stream can keep the microphone open in
    /// replayd, so a failed attempt always stops it.
    private func startStream(
        _ attempt: CaptureAttempt, url: URL, filter: SCContentFilter, sourceRect: CGRect, size: (width: Int, height: Int), creator: Bool
    ) async -> Bool {
        try? FileManager.default.removeItem(at: url)
        let cfg = SCStreamConfiguration()
        cfg.width = size.width
        cfg.height = size.height
        cfg.sourceRect = sourceRect
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        cfg.queueDepth = 5
        cfg.showsCursor = true
        cfg.pixelFormat = kCVPixelFormatType_32BGRA
        cfg.captureMicrophone = attempt.recordsMic

        var pending: SCStream?
        do {
            let col = try StreamFrameCollector(outputURL: url, width: size.width, height: size.height, recordAudio: attempt.recordsMic, creator: creator)
            col.onStreamError = { [weak self, weak col] error in
                Task { @MainActor in
                    guard let self, let col, self.collector === col else { return }
                    self.streamDidStop(error)
                }
            }
            let scStream = SCStream(filter: filter, configuration: cfg, delegate: col)
            pending = scStream
            try scStream.addStreamOutput(col, type: .screen, sampleHandlerQueue: col.sampleQueue)
            if attempt.recordsMic {
                try scStream.addStreamOutput(col, type: .microphone, sampleHandlerQueue: col.sampleQueue)
            }
            try await scStream.startCapture()
            stream = scStream
            collector = col
            return true
        } catch {
            Log.write("recorder: start failed (\(attempt)): \(error)")
            if let pending { try? await pending.stopCapture() }
            try? FileManager.default.removeItem(at: url)
            return false
        }
    }

    private func streamDidStop(_ error: Error) {
        guard isRecording else { return }
        Log.write("recorder: stream stopped by the system: \(error)")
        onStreamStopped?()
    }

    private func stopTranscription() {
        audio.stop()
        captions.close()
    }

    private func startTranscription(creator: Bool) {
        transcript = TranscriptAccumulator()
        if creator {
            audio.onWords = { [weak self] words, final in
                self?.timeline.receive(words, isFinal: final)
            }
        }
        audio.onTranscript = { [weak self] line in
            guard let self else { return }
            self.transcript.final(line)
            self.captions.update(line)
        }
        audio.onVolatileTranscript = { [weak self] partial in
            guard let self else { return }
            self.transcript.volatile(partial)
            self.captions.update(partial)
        }
        audio.onStatus = { [weak self] message in
            if let message { self?.onCaptionError?("Live captions unavailable: \(message)") }
        }
        audio.start()
    }

    func noteAnnotationChanged() {
        collector?.markAnnotationDirty()
    }

    func stop() async -> FinishedRecording? {
        guard isRecording, let col = collector, let url = outputURL else { return nil }
        isRecording = false
        let duration = max(0.2, Date().timeIntervalSince(startedAt ?? Date()))

        await audio.stopAndFlush(maxWaitMs: 450)
        // Leave a few frames for the final speech update before ending screen capture.
        try? await Task.sleep(nanoseconds: 250_000_000)
        let scStream = stream
        stream = nil
        collector = nil
        outputURL = nil
        startedAt = nil

        if let scStream {
            try? await scStream.stopCapture()
        }

        captions.close()
        let result = await col.finish()
        let hadAudio = recordedAudioTrack
        recordedAudioTrack = false
        var text = transcript.text
        transcript = TranscriptAccumulator()

        guard result.wroteVideo, FileManager.default.fileExists(atPath: url.path) else {
            try? FileManager.default.removeItem(at: url)
            Log.write("recorder: stop produced no video frames")
            return nil
        }

        // If live transcription missed a short clip, transcribe the finished file's audio track.
        var offset = (audio.audioStart ?? videoStart) - videoStart
        if text.isEmpty && hadAudio {
            offset = 0
            text = await LiveTranscriber.transcribeMediaFile(url, timeoutSeconds: 3.0) { [weak self] words in
                self?.timeline.receive(words, isFinal: true)
            }
        }

        let frames = result.keyframes
        let sheetJPEG: Data?
        if !frames.isEmpty,
           let sheet = FrameImages.buildContactSheet(frames: frames, maxWidth: 1280),
           let encoded = FrameImages.encodeJPEG(sheet, maxDimension: 1280, quality: 0.78) {
            sheetJPEG = encoded
        } else {
            Log.write("recorder: failed to encode contact sheet — saving video without contact sheet")
            sheetJPEG = nil
        }

        Log.write("recorder: finished \(String(format: "%.1fs", duration)) \(frames.count) keyframes transcript=\(text.count)c -> \(url.lastPathComponent)")
        let mediaDuration: Double?
        if audio.onWords != nil {
            mediaDuration = try? await AVURLAsset(url: url).load(.duration).seconds
        } else {
            mediaDuration = nil
        }
        let length = mediaDuration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? duration
        var cues = timeline.phrases(offset: offset, duration: length)
        if audio.onWords != nil, cues.isEmpty, !text.isEmpty {
            // File recovery may only provide plain text. Seed editable phrases across the clip.
            let words = text.split(whereSeparator: \.isWhitespace)
            let interval = length / Double(max(1, words.count))
            var fallback = CaptionTimeline()
            fallback.receive(words.enumerated().map { index, word in
                CaptionCue(start: Double(index) * interval, end: Double(index + 1) * interval, text: String(word))
            }, isFinal: true)
            cues = fallback.phrases(offset: 0, duration: length)
        }
        return FinishedRecording(videoURL: url, contactSheetJPEG: sheetJPEG, durationSeconds: length, transcript: text, cues: cues)
    }

    func discard() {
        guard isRecording else { return }
        isRecording = false
        stopTranscription()
        transcript = TranscriptAccumulator()
        let scStream = stream
        let col = collector
        let url = outputURL
        stream = nil
        collector = nil
        outputURL = nil
        startedAt = nil

        Task {
            if let scStream { try? await scStream.stopCapture() }
            col?.cancel()
            if let url { try? FileManager.default.removeItem(at: url) }
        }
    }
}

// MARK: - SCStream -> AVAssetWriter + keyframes

/// Writes the video and picks keyframes. Mutable state is touched only on `sampleQueue`, except
/// `annotationDirty` and `finished`, which are guarded by `stateLock`.
private final class StreamFrameCollector: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let sampleQueue = DispatchQueue(label: "chalk.recorder.samples", qos: .userInitiated)

    private let writer: AVAssetWriter
    private let videoInput: AVAssetWriterInput
    private let audioInput: AVAssetWriterInput?
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    private let stateLock = NSLock()
    private var annotationDirty = false
    private var sessionStarted = false
    private var firstPTS: CMTime = .invalid
    private var wroteVideo = false
    private var finished = false

    private var keyframes = KeyframeSelector<CGImage>()

    /// Called on the sample queue when ScreenCaptureKit stops the stream with an error.
    var onStreamError: (@Sendable (Error) -> Void)?

    init(outputURL: URL, width: Int, height: Int, recordAudio: Bool, creator: Bool) throws {
        self.writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        self.writer.shouldOptimizeForNetworkUse = true
        let videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: creator ? 6_000_000 : 1_500_000,
                AVVideoMaxKeyFrameIntervalKey: 120,
                AVVideoExpectedSourceFrameRateKey: 30,
                AVVideoAllowFrameReorderingKey: true,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
        ]
        let vInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        vInput.expectsMediaDataInRealTime = true
        self.videoInput = vInput
        if writer.canAdd(vInput) { writer.add(vInput) }

        if recordAudio {
            let audioSettings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVNumberOfChannelsKey: 1,
                AVSampleRateKey: 48_000,
                AVEncoderBitRateKey: 64_000,
            ]
            let aInput = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
            aInput.expectsMediaDataInRealTime = true
            self.audioInput = aInput
            if writer.canAdd(aInput) { writer.add(aInput) }
        } else {
            self.audioInput = nil
        }

        super.init()
        writer.startWriting()
    }

    func markAnnotationDirty() {
        stateLock.lock()
        annotationDirty = true
        stateLock.unlock()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sampleBuffer.isValid, CMSampleBufferDataIsReady(sampleBuffer) else { return }

        stateLock.lock()
        let isDone = finished
        stateLock.unlock()
        guard !isDone else { return }

        switch type {
        case .screen: handleVideoSample(sampleBuffer)
        case .microphone: handleAudioSample(sampleBuffer)
        default: break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onStreamError?(error)
    }

    private func handleVideoSample(_ sampleBuffer: CMSampleBuffer) {
        // Skip idle/blank SCStream status frames.
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
           let statusRaw = attachments.first?[.status] as? Int,
           let status = SCFrameStatus(rawValue: statusRaw),
           status != .complete {
            return
        }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        guard pts.isValid else { return }

        if !sessionStarted {
            writer.startSession(atSourceTime: pts)
            firstPTS = pts
            sessionStarted = true
        }

        if videoInput.isReadyForMoreMediaData {
            if videoInput.append(sampleBuffer) {
                wroteVideo = true
            }
        }

        let elapsed = max(0, CMTimeGetSeconds(CMTimeSubtract(pts, firstPTS)))
        guard keyframes.wantsSample(at: elapsed),
              let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        stateLock.lock()
        let hadNewDrawing = annotationDirty
        annotationDirty = false
        stateLock.unlock()

        let ci = CIImage(cvPixelBuffer: pixelBuffer)
        guard let cgImage = ciContext.createCGImage(ci, from: ci.extent) else { return }
        keyframes.offer(at: elapsed, thumb: SceneDiff.thumbnail(from: cgImage), annotated: hadNewDrawing, frame: cgImage)
    }

    private func handleAudioSample(_ sampleBuffer: CMSampleBuffer) {
        guard sessionStarted, let audioInput, audioInput.isReadyForMoreMediaData else { return }
        _ = audioInput.append(sampleBuffer)
    }

    func finish() async -> (wroteVideo: Bool, keyframes: [(seconds: Double, image: CGImage)]) {
        await withCheckedContinuation { cont in
            sampleQueue.async { [self] in
                stateLock.lock()
                finished = true
                stateLock.unlock()

                if sessionStarted {
                    videoInput.markAsFinished()
                    audioInput?.markAsFinished()
                    let wrote = wroteVideo
                    let finalFrames = keyframes.finalize().map { (seconds: $0.seconds, image: $0.frame) }
                    writer.finishWriting {
                        cont.resume(returning: (wrote && self.writer.status == .completed, finalFrames))
                    }
                } else {
                    writer.cancelWriting()
                    cont.resume(returning: (false, []))
                }
            }
        }
    }

    func cancel() {
        sampleQueue.async { [self] in
            stateLock.lock()
            finished = true
            stateLock.unlock()
            writer.cancelWriting()
        }
    }
}
