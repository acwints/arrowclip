#if targetEnvironment(simulator)
import AVFoundation
import ArrowclipCore

/// The simulator has no camera. `-demoVideo <path>` plays a movie through the real recording path instead.
final class SimulatedCamera: @unchecked Sendable {
    static let shared = UserDefaults.standard.string(forKey: "demoVideo").map { SimulatedCamera(url: URL(fileURLWithPath: $0)) }

    /// The simulator has no speech model either. `-demoCaptions "start|end|text;…"` stands in for it.
    static var captions: [CaptionCue]? {
        UserDefaults.standard.string(forKey: "demoCaptions")?.split(separator: ";").compactMap { line in
            let parts = line.split(separator: "|")
            guard parts.count == 3, let start = Double(parts[0]), let end = Double(parts[1]) else { return nil }
            return CaptionCue(start: start, end: end, text: String(parts[2]))
        }
    }

    let url: URL
    private let queue = DispatchQueue(label: "arrowclip.simulated")
    private var running = false

    init(url: URL) { self.url = url }

    func start(on target: DispatchQueue, _ deliver: @escaping @Sendable (CMSampleBuffer, Bool) -> Void) {
        queue.async { [self] in
            guard !running else { return }
            running = true
            play(from: CMClockGetTime(CMClockGetHostTimeClock())) { sample, isVideo in target.sync { deliver(sample, isVideo) } }
        }
    }

    private func play(from start: CMTime, _ deliver: @escaping @Sendable (CMSampleBuffer, Bool) -> Void) {
        let asset = AVURLAsset(url: url)
        guard let reader = try? AVAssetReader(asset: asset),
              let video = asset.tracks(withMediaType: .video).first, let audio = asset.tracks(withMediaType: .audio).first else { return }
        let frames = AVAssetReaderTrackOutput(track: video, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
        ])
        let sound = AVAssetReaderTrackOutput(track: audio, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
        ])
        reader.add(frames)
        reader.add(sound)
        reader.startReading()
        var nextFrame = frames.copyNextSampleBuffer()
        var nextSound = sound.copyNextSampleBuffer()
        while nextFrame != nil || nextSound != nil {
            let frameTime = nextFrame.map { CMSampleBufferGetPresentationTimeStamp($0) } ?? .positiveInfinity
            let soundTime = nextSound.map { CMSampleBufferGetPresentationTimeStamp($0) } ?? .positiveInfinity
            let isVideo = frameTime <= soundTime
            let due = start + min(frameTime, soundTime)
            let wait = (due - CMClockGetTime(CMClockGetHostTimeClock())).seconds
            if wait > 0 { Thread.sleep(forTimeInterval: wait) }
            if let sample = isVideo ? nextFrame : nextSound, let moved = Self.shift(sample, by: start) { deliver(moved, isVideo) }
            if isVideo { nextFrame = frames.copyNextSampleBuffer() } else { nextSound = sound.copyNextSampleBuffer() }
        }
        queue.async { [self] in play(from: CMClockGetTime(CMClockGetHostTimeClock()), deliver) }
    }

    private static func shift(_ sample: CMSampleBuffer, by offset: CMTime) -> CMSampleBuffer? {
        guard var timings = try? sample.sampleTimingInfos() else { return nil }
        for index in timings.indices {
            timings[index].presentationTimeStamp = timings[index].presentationTimeStamp + offset
            timings[index].decodeTimeStamp = .invalid
        }
        return try? CMSampleBuffer(copying: sample, withNewTiming: timings)
    }
}
#endif
