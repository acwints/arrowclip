@preconcurrency import AVFoundation
import ArrowclipCore
import Speech

/// On-device captions for live samples or a finished file. Audio never leaves the phone.
/// Samples appended before the recognizer is ready wait in order, so the first words are kept.
final class SpeechCaptions: @unchecked Sendable {
    enum Failure: LocalizedError {
        case unavailable
        var errorDescription: String? { "Captions aren’t available for this language." }
    }

    private struct Sample: @unchecked Sendable { let buffer: CMSampleBuffer }

    private let samples: AsyncStream<Sample>
    private let input: AsyncStream<Sample>.Continuation
    private let onPhrase: @Sendable (String) -> Void
    private let lock = NSLock()
    private var timeline = CaptionTimeline()
    private var run: Task<Void, Error>?

    init(onPhrase: @escaping @Sendable (String) -> Void = { _ in }) {
        (samples, input) = AsyncStream<Sample>.makeStream()
        self.onPhrase = onPhrase
    }

    func start() {
        run = Task { [self] in try await recognize() }
    }

    func append(_ sample: CMSampleBuffer) { input.yield(Sample(buffer: sample)) }

    /// Ends the audio and waits for the last words. `offset` is when the first sample starts in the movie.
    func finish(offset: Double, duration: Double) async throws -> [CaptionCue] {
        input.finish()
        try await run?.value
        return lock.withLock { timeline.phrases(offset: offset, duration: duration) }
    }

    func cancel() {
        input.finish()
        run?.cancel()
    }

    /// Downloads the speech model ahead of the first recording.
    static func prepare() async throws { try await install(module().any) }

    static func transcribe(_ asset: AVAsset) async throws -> [CaptionCue] {
        #if targetEnvironment(simulator)
        if let captions = SimulatedCamera.captions {
            let duration = try await asset.load(.duration).seconds
            return captions.filter { $0.end <= duration }
        }
        #endif
        let tracks = try await asset.loadTracks(withMediaType: .audio)
        guard let track = try await voiceTrack(in: tracks) else { return [] }
        let duration = try await asset.load(.duration).seconds
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
        ])
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        let captions = SpeechCaptions()
        captions.start()
        var offset: Double?
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            guard CMSampleBufferGetNumSamples(sample) > 0 else { continue }
            if offset == nil { offset = CMSampleBufferGetPresentationTimeStamp(sample).seconds }
            captions.append(sample)
        }
        return try await captions.finish(offset: offset ?? 0, duration: duration)
    }

    /// Screen recordings keep the voice in a mono track next to stereo app sound.
    private static func voiceTrack(in tracks: [AVAssetTrack]) async throws -> AVAssetTrack? {
        var spoken: [AVAssetTrack] = []
        for track in tracks where try await track.load(.timeRange).duration.seconds > 0.2 { spoken.append(track) }
        for track in spoken where spoken.count > 1 {
            let formats = try await track.load(.formatDescriptions)
            if formats.first?.audioStreamBasicDescription?.mChannelsPerFrame == 1 { return track }
        }
        return spoken.first
    }

    // MARK: - Recognition

    private enum Module {
        case speech(SpeechTranscriber), dictation(DictationTranscriber)
        var any: any SpeechModule {
            switch self {
            case .speech(let module): module
            case .dictation(let module): module
            }
        }
    }

    /// Older iPhones don't have the newer model; dictation covers them.
    private static func module() async throws -> Module {
        if SpeechTranscriber.isAvailable {
            var locale = await SpeechTranscriber.supportedLocale(equivalentTo: .current)
            if locale == nil { locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) }
            if let locale {
                return .speech(SpeechTranscriber(locale: locale, transcriptionOptions: [],
                                                 reportingOptions: [.volatileResults, .fastResults], attributeOptions: [.audioTimeRange]))
            }
        }
        var locale = await DictationTranscriber.supportedLocale(equivalentTo: .current)
        if locale == nil { locale = await DictationTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) }
        guard let locale else { throw Failure.unavailable }
        return .dictation(DictationTranscriber(locale: locale, contentHints: [], transcriptionOptions: [.punctuation],
                                               reportingOptions: [.volatileResults], attributeOptions: [.audioTimeRange]))
    }

    private static func install(_ module: any SpeechModule) async throws {
        guard await AssetInventory.status(forModules: [module]) != .installed else { return }
        // No request means the model is already on the device, even while the status still says "supported".
        try await AssetInventory.assetInstallationRequest(supporting: [module])?.downloadAndInstall()
    }

    private func recognize() async throws {
        let module = try await Self.module()
        try await Self.install(module.any)
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module.any]) else { throw Failure.unavailable }
        let analyzer = SpeechAnalyzer(modules: [module.any],
                                      options: .init(priority: .userInitiated, modelRetention: .lingering))
        try await analyzer.prepareToAnalyze(in: format)

        let results = Task { [self] in
            switch module {
            case .speech(let transcriber):
                for try await result in transcriber.results { receive(result.text, range: result.range, isFinal: result.isFinal) }
            case .dictation(let transcriber):
                for try await result in transcriber.results { receive(result.text, range: result.range, isFinal: result.isFinal) }
            }
        }
        defer { results.cancel() }
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        try await analyzer.start(inputSequence: stream)
        let converter = PCMConverter(format: format)
        for await sample in samples {
            if let buffer = converter.convert(sample.buffer) { continuation.yield(AnalyzerInput(buffer: buffer)) }
        }
        if let buffer = converter.flush() { continuation.yield(AnalyzerInput(buffer: buffer)) }
        continuation.finish()
        if Task.isCancelled {
            await analyzer.cancelAndFinishNow()
            return
        }
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        try await results.value
    }

    private func receive(_ text: AttributedString, range: CMTimeRange, isFinal: Bool) {
        let phrase = String(text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !phrase.isEmpty else { return }
        var words: [CaptionCue] = []
        for run in text.runs {
            let token = String(text[run.range].characters)
            if let time = run.audioTimeRange {
                words.append(CaptionCue(start: time.start.seconds, end: time.end.seconds, text: token))
            } else if !words.isEmpty {
                words[words.count - 1].text += token
            }
        }
        if words.isEmpty { words = [CaptionCue(start: range.start.seconds, end: range.end.seconds, text: phrase)] }
        lock.withLock { timeline.receive(words, isFinal: isFinal) }
        onPhrase(phrase)
    }
}

/// Turns capture samples into the recognizer's format, following changes such as AirPods connecting.
private final class PCMConverter {
    private let target: AVAudioFormat
    private var converter: AVAudioConverter?

    init(format: AVAudioFormat) { target = format }

    func convert(_ sample: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let description = CMSampleBufferGetFormatDescription(sample) else { return nil }
        let format = AVAudioFormat(cmAudioFormatDescription: description)
        let frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sample))
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames),
                                                           into: buffer.mutableAudioBufferList) == noErr else { return nil }
        if converter?.inputFormat != format { converter = AVAudioConverter(from: format, to: target) }
        return output(buffer)
    }

    func flush() -> AVAudioPCMBuffer? { output(nil) }

    private func output(_ buffer: AVAudioPCMBuffer?) -> AVAudioPCMBuffer? {
        guard let converter else { return nil }
        let ratio = target.sampleRate / converter.inputFormat.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer?.frameLength ?? 4096) * ratio) + 256
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        var pending = buffer
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            guard let next = pending else {
                status.pointee = buffer == nil ? .endOfStream : .noDataNow
                return nil
            }
            pending = nil
            status.pointee = .haveData
            return next
        }
        return error == nil && out.frameLength > 0 ? out : nil
    }
}
