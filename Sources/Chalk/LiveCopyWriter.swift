@preconcurrency import AVFoundation
import ChalkCore
import CoreImage

/// Writes the captioned copy while the clean original is being recorded. Use only on the sample queue.
/// A failure here never affects the original; the copy is rendered afterwards instead.
final class LiveCopyWriter {
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let audio: AVAssetWriterInput?
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let renderer: CreatorComposition.Renderer
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let alwaysComposes: Bool
    private var caption: String?
    private var lastFrame: CVPixelBuffer?
    private var lastTime = CMTime.invalid
    private(set) var showedCaption = false

    init(url: URL, width: Int, height: Int, recordAudio: Bool, edit: CreatorEdit) throws {
        (writer, video, audio) = try MovieWriter.make(url: url, width: width, height: height,
                                                      recordAudio: recordAudio, bitRate: RenderedClip.bitRate)
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])
        renderer = CreatorComposition.Renderer(edit: edit)
        alwaysComposes = edit.background != .none
        writer.startWriting()
    }

    func append(_ frame: CVPixelBuffer, at time: CMTime) {
        if !lastTime.isValid { writer.startSession(atSourceTime: time) }
        lastFrame = frame
        write(frame, at: time)
    }

    /// The screen sends no frames while nothing on it changes, so a caption change draws its own.
    func setCaption(_ text: String?, at time: CMTime) {
        guard text != caption else { return }
        caption = text
        if let lastFrame { write(lastFrame, at: time) }
    }

    func appendAudio(_ sample: CMSampleBuffer) {
        guard lastTime.isValid, let audio, audio.isReadyForMoreMediaData else { return }
        audio.append(sample)
    }

    private func write(_ frame: CVPixelBuffer, at time: CMTime) {
        guard writer.status == .writing, !lastTime.isValid || time > lastTime, video.isReadyForMoreMediaData else { return }
        var output = frame
        if alwaysComposes || caption != nil {
            guard let pool = adaptor.pixelBufferPool else { return }
            var buffer: CVPixelBuffer?
            guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else { return }
            CVBufferPropagateAttachments(frame, buffer)
            let image = CIImage(cvPixelBuffer: frame)
            context.render(renderer.frame(image, caption: caption), to: buffer, bounds: image.extent,
                           colorSpace: image.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB))
            output = buffer
            if caption != nil { showedCaption = true }
        }
        if adaptor.append(output, withPresentationTime: time) { lastTime = time }
    }

    func finish() async -> Bool {
        lastFrame = nil
        guard lastTime.isValid, writer.status == .writing else {
            writer.cancelWriting()
            return false
        }
        video.markAsFinished()
        audio?.markAsFinished()
        await writer.finishWriting()
        return writer.status == .completed
    }

    func cancel() { writer.cancelWriting() }
}

enum MovieWriter {
    static func make(
        url: URL, width: Int, height: Int, recordAudio: Bool, bitRate: Int
    ) throws -> (AVAssetWriter, AVAssetWriterInput, AVAssetWriterInput?) {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitRate,
                AVVideoMaxKeyFrameIntervalKey: 120,
                AVVideoExpectedSourceFrameRateKey: 30,
                AVVideoAllowFrameReorderingKey: true,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            ],
        ])
        video.expectsMediaDataInRealTime = true
        if writer.canAdd(video) { writer.add(video) }
        guard recordAudio else { return (writer, video, nil) }
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVNumberOfChannelsKey: 1,
            AVSampleRateKey: 48_000,
            AVEncoderBitRateKey: 64_000,
        ])
        audio.expectsMediaDataInRealTime = true
        if writer.canAdd(audio) { writer.add(audio) }
        return (writer, video, audio)
    }
}
