import AVFoundation

/// One movie being written from live samples. Use only on the capture queue until `finish`.
final class MovieRecording: @unchecked Sendable {
    let url: URL
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let audio: AVAssetWriterInput?
    private let captions: SpeechCaptions
    private var started: CMTime?
    private var ended = CMTime.zero
    /// When the first spoken sample starts, relative to the first frame.
    private(set) var audioOffset = 0.0
    private var heardAudio = false
    /// Stabilized frames arrive later than the sound recorded with them, so early sound waits for the first frame.
    private var waitingAudio: [CMSampleBuffer] = []

    var duration: Double { started.map { (ended - $0).seconds } ?? 0 }
    var failed: Bool { writer.status == .failed }

    init(url: URL, size: CGSize, captions: SpeechCaptions) throws {
        self.url = url
        self.captions = captions
        (writer, video, audio) = try MovieWriter.make(url: url, width: Int(size.width), height: Int(size.height),
                                                      recordAudio: true, bitRate: 14_000_000, audioBitRate: 128_000, forSharing: false)
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    func appendVideo(_ sample: CMSampleBuffer) {
        guard writer.status == .writing else { return }
        let time = CMSampleBufferGetPresentationTimeStamp(sample)
        if started == nil {
            writer.startSession(atSourceTime: time)
            started = time
            waitingAudio.forEach(appendAudio)
            waitingAudio = []
        }
        if video.isReadyForMoreMediaData, video.append(sample) { ended = time }
    }

    func appendAudio(_ sample: CMSampleBuffer) {
        guard writer.status == .writing else { return }
        guard let started else { return waitingAudio.append(sample) }
        let time = CMSampleBufferGetPresentationTimeStamp(sample)
        guard time >= started else { return }
        if !heardAudio {
            heardAudio = true
            audioOffset = (time - started).seconds
        }
        captions.append(sample)
        if let audio, audio.isReadyForMoreMediaData { audio.append(sample) }
    }

    func finish() async throws {
        guard started != nil, writer.status == .writing else {
            let error = writer.error
            if writer.status == .writing { writer.cancelWriting() }
            throw error ?? CocoaError(.fileWriteUnknown)
        }
        video.markAsFinished()
        audio?.markAsFinished()
        // Sound past the last frame would play over a frozen picture.
        writer.endSession(atSourceTime: ended + CMTime(value: 1, timescale: 30))
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }
}
