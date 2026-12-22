import AVFoundation
import ImageIO
import ReplayKit

/// Records the whole phone screen, other apps included. iOS gives this extension about 50 MB,
/// so it only encodes; captions and mixing happen in the app.
final class SampleHandler: RPBroadcastSampleHandler {
    private let lock = NSLock()
    private var writer: AVAssetWriter?
    private var video: AVAssetWriterInput?
    private var microphone: AVAssetWriterInput?
    private var appAudio: AVAssetWriterInput?
    private var partial: URL?
    private var failed = false

    override func processSampleBuffer(_ sample: CMSampleBuffer, with type: RPSampleBufferType) {
        lock.lock()
        defer { lock.unlock() }
        guard !failed, CMSampleBufferDataIsReady(sample) else { return }
        switch type {
        case .video:
            if writer == nil {
                do { try start(with: sample) } catch { return fail(error) }
            }
            append(sample, to: video)
        case .audioMic: append(sample, to: microphone)
        case .audioApp: append(sample, to: appAudio)
        @unknown default: break
        }
    }

    override func broadcastFinished() {
        lock.lock()
        defer { lock.unlock() }
        guard let writer, let partial, writer.status == .writing else { return }
        [video, microphone, appAudio].forEach { $0?.markAsFinished() }
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        _ = done.wait(timeout: .now() + 8)
        if writer.status == .completed {
            try? FileManager.default.moveItem(at: partial, to: partial.deletingPathExtension().appendingPathExtension("mov"))
        }
    }

    private func append(_ sample: CMSampleBuffer, to input: AVAssetWriterInput?) {
        guard let writer, let input else { return }
        if writer.status == .failed { return fail(writer.error) }
        if input.isReadyForMoreMediaData { input.append(sample) }
    }

    private func fail(_ error: Error?) {
        failed = true
        finishBroadcastWithError(NSError(domain: "Arrowclip", code: 1, userInfo: [
            NSLocalizedFailureReasonErrorKey: error?.localizedDescription ?? "The screen recording stopped.",
        ]))
    }

    private func start(with sample: CMSampleBuffer) throws {
        guard let format = CMSampleBufferGetFormatDescription(sample), let inbox = ScreenInbox.folder else {
            throw CocoaError(.fileNoSuchFile)
        }
        let url = inbox.appendingPathComponent(UUID().uuidString).appendingPathExtension(ScreenInbox.partialExtension)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieFragmentInterval = CMTime(seconds: 4, preferredTimescale: 600)

        let size = CMVideoFormatDescriptionGetDimensions(format)
        let scale = min(1, 1080 / Double(min(size.width, size.height)))
        func even(_ value: Int32) -> Int { Int(Double(value) * scale / 2) * 2 }
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: even(size.width),
            AVVideoHeightKey: even(size.height),
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 8_000_000,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
        ])
        let raw = CMGetAttachment(sample, key: RPVideoSampleOrientationKey as CFString, attachmentModeOut: nil) as? NSNumber
        switch raw.flatMap({ CGImagePropertyOrientation(rawValue: $0.uint32Value) }) {
        case .left: video.transform = CGAffineTransform(rotationAngle: -.pi / 2)
        case .right: video.transform = CGAffineTransform(rotationAngle: .pi / 2)
        case .down: video.transform = CGAffineTransform(rotationAngle: .pi)
        default: break
        }
        // The app tells the voice track from app sound by its single channel.
        let inputs = [video, Self.audio(channels: 1), Self.audio(channels: 2)]
        for input in inputs {
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else { throw CocoaError(.featureUnsupported) }
            writer.add(input)
        }
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sample))
        self.writer = writer
        (self.video, microphone, appAudio) = (inputs[0], inputs[1], inputs[2])
        partial = url
    }

    private static func audio(channels: Int) -> AVAssetWriterInput {
        AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVNumberOfChannelsKey: channels,
            AVSampleRateKey: 44_100,
            AVEncoderBitRateKey: 64_000 * channels,
        ])
    }
}
