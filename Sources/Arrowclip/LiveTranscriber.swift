@preconcurrency import AVFoundation
import Foundation
import Speech
import ArrowclipCore

/// On-device streaming microphone transcription: macOS 26+ `SpeechAnalyzer` / `SpeechTranscriber`, falling back
/// to on-device `SFSpeechRecognizer` on macOS 15.
/// Adapted from Scrawl (`kitlangton/scrawl`, `helper/LiveTranscribe.swift`, MIT License).
/// Runs completely locally on Apple Silicon with zero cloud audio cost.
@MainActor
final class LiveTranscriber {
    var onWords: (([CaptionCue], Bool) -> Void)?
    private(set) var audioStart: TimeInterval?
    var onTranscript: ((String) -> Void)?
    /// Fired for partial/in-progress phrases so short recordings never miss the last spoken words on stop.
    var onVolatileTranscript: ((String) -> Void)?
    var onStatus: ((String?) -> Void)?
    private(set) var isRunning = false

    private var runTask: Task<Void, Never>?
    private var engine: AVAudioEngine?
    /// Ends the audio input of the running recognizer (SpeechAnalyzer stream or SFSpeech request).
    private var finishInput: (() -> Void)?
    /// Resumes the SFSpeech wait so stopping can never hang on a callback that does not arrive.
    private var endLegacyWait: (() -> Void)?
    private var legacyTask: SFSpeechRecognitionTask?

    func start() {
        guard !isRunning else { return }
        isRunning = true
        audioStart = nil
        onStatus?(nil)

        runTask = Task { [weak self] in
            guard let self else { return }
            let granted = await Permissions.request(.audio)
            guard granted, !Task.isCancelled else {
                self.isRunning = false
                if !granted {
                    self.onStatus?("Grant Microphone access to Arrowclip in System Settings")
                    Log.write("captions: microphone permission denied")
                }
                return
            }

            var usedModern = false
            #if compiler(>=6.2)
            if #available(macOS 26, *) {
                do {
                    try await self.runSpeechAnalyzer()
                    usedModern = true
                } catch is CancellationError {
                    usedModern = true
                } catch {
                    Log.write("captions SpeechAnalyzer unavailable (\(error.localizedDescription)) — falling back to SFSpeechRecognizer")
                    self.cleanupEngine()
                }
            }
            #endif

            if !usedModern, !Task.isCancelled {
                do {
                    try await self.runSFSpeechRecognizer()
                } catch is CancellationError {
                    // Expected on stop.
                } catch {
                    Log.write("captions SFSpeechRecognizer error: \(error)")
                    self.onStatus?(error.localizedDescription)
                }
            }

            self.cleanupEngine()
            self.isRunning = false
        }
    }

    func stop() {
        isRunning = false
        cleanupEngine()
        legacyTask?.cancel()
        legacyTask = nil
        endLegacyWait?()
        runTask?.cancel()
        runTask = nil
    }

    /// Gracefully ends mic capture and lets the recognizer flush the last spoken words (up to ~550ms)
    /// before tearing down, so short 3-10s recordings always capture the full spoken sentence.
    func stopAndFlush(maxWaitMs: UInt64 = 550) async {
        guard isRunning else { return }
        isRunning = false
        cleanupEngine()
        if let task = runTask {
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await task.value }
                group.addTask { try? await Task.sleep(nanoseconds: maxWaitMs * 1_000_000) }
                _ = await group.next()
                task.cancel()
                group.cancelAll()
            }
            task.cancel()
        }
        legacyTask?.cancel()
        legacyTask = nil
        endLegacyWait?()
        runTask = nil
    }

    private func cleanupEngine() {
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            self.engine = nil
        }
        finishInput?()
        finishInput = nil
    }

    private static func requestSpeechRecognitionAccess() async -> Bool {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized:
            return true
        case .notDetermined:
            return await withCheckedContinuation { cont in
                SFSpeechRecognizer.requestAuthorization { status in
                    cont.resume(returning: status == .authorized)
                }
            }
        default:
            return false
        }
    }

    private func runSFSpeechRecognizer() async throws {
        guard await Self.requestSpeechRecognitionAccess() else {
            throw NSError(domain: "Arrowclip.LiveTranscriber", code: 10, userInfo: [
                NSLocalizedDescriptionKey: "Grant Speech Recognition access to Arrowclip in System Settings"
            ])
        }
        guard let recognizer = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.isAvailable else {
            throw NSError(domain: "Arrowclip.LiveTranscriber", code: 11, userInfo: [
                NSLocalizedDescriptionKey: "SFSpeechRecognizer is unavailable"
            ])
        }

        // Audio never leaves the Mac: without on-device support there are no captions.
        guard recognizer.supportsOnDeviceRecognition else {
            throw NSError(domain: "Arrowclip.LiveTranscriber", code: 12, userInfo: [
                NSLocalizedDescriptionKey: "On-device speech recognition is not available for this language"
            ])
        }
        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.requiresOnDeviceRecognition = true
        finishInput = { req.endAudio() }

        let audioEngine = AVAudioEngine()
        let inputNode = audioEngine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw NSError(domain: "Arrowclip.LiveTranscriber", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "No active microphone input format"
            ])
        }
        self.engine = audioEngine

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            req.append(buffer)
        }
        audioEngine.prepare()
        try Task.checkCancellation()
        audioStart = ProcessInfo.processInfo.systemUptime
        try audioEngine.start()
        Log.write("captions: live SFSpeechRecognizer started (on-device)")

        let timed = onWords != nil
        let wait = OnceSignal()
        endLegacyWait = { wait.fire() }
        defer { endLegacyWait = nil }
        await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                wait.onFire { cont.resume() }
                self.legacyTask = recognizer.recognitionTask(with: req) { [weak self] result, err in
                    let text = result?.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let words = timed ? result?.bestTranscription.segments.map {
                        CaptionCue(start: $0.timestamp, end: $0.timestamp + $0.duration, text: $0.substring)
                    } ?? [] : []
                    let isFinal = result?.isFinal ?? false
                    let hasError = err != nil
                    Task { @MainActor [weak self] in
                        if !text.isEmpty {
                            self?.onWords?(words, isFinal)
                            if isFinal {
                                self?.onTranscript?(text)
                            } else {
                                self?.onVolatileTranscript?(text)
                            }
                        }
                        if isFinal || hasError { wait.fire() }
                    }
                }
            }
        } onCancel: {
            wait.fire()
        }
    }

    /// Post-stop backup transcription directly from a recorded `.mp4` file (uses on-device `SFSpeechRecognizer`).
    static func transcribeMediaFile(_ url: URL, timeoutSeconds: Double = 3.0,
                                    onWords: (([CaptionCue]) -> Void)? = nil) async -> String {
        guard await requestSpeechRecognitionAccess() else { return "" }
        guard let recognizer = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US")),
              recognizer.isAvailable else {
            return ""
        }
        guard recognizer.supportsOnDeviceRecognition else { return "" }
        let req = SFSpeechURLRecognitionRequest(url: url)
        req.shouldReportPartialResults = true
        req.requiresOnDeviceRecognition = true

        let run = FileRecognition()
        let result = await withCheckedContinuation { (cont: CheckedContinuation<String, Never>) in
            run.onFinish { cont.resume(returning: $0) }
            run.task = recognizer.recognitionTask(with: req) { result, err in
                let text = result?.bestTranscription.formattedString.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let words = result?.bestTranscription.segments.map {
                    CaptionCue(start: $0.timestamp, end: $0.timestamp + $0.duration, text: $0.substring)
                } ?? []
                let isFinal = result?.isFinal ?? false
                let hasError = err != nil
                Task { @MainActor in
                    if !text.isEmpty { run.best = text; run.words = words }
                    if isFinal || hasError { run.finish() }
                }
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                run.finish()
            }
        }
        onWords?(run.words)
        return result
    }

    #if compiler(>=6.2)
    @available(macOS 26, *)
    private func runSpeechAnalyzer() async throws {
        guard SpeechTranscriber.isAvailable else {
            throw NSError(domain: "Arrowclip.LiveTranscriber", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "On-device SpeechTranscriber is unavailable on this Mac"
            ])
        }

        let supported = await SpeechTranscriber.supportedLocales
        let preferred = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current)
        let locale: Locale
        if let preferred, supported.contains(where: { $0.identifier(.bcp47) == preferred.identifier(.bcp47) }) {
            locale = preferred
        } else if let english = supported.first(where: { $0.language.languageCode == .english }) {
            locale = english
        } else if let first = supported.first {
            locale = first
        } else {
            throw NSError(domain: "Arrowclip.LiveTranscriber", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "No supported on-device speech locale found"
            ])
        }

        let transcriber = SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [.volatileResults, .fastResults],
            attributeOptions: onWords == nil ? [] : [.audioTimeRange]
        )

        let status = await AssetInventory.status(forModules: [transcriber])
        if status != .installed {
            if let installRequest = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                Log.write("captions: downloading on-device speech model for \(locale.identifier)")
                try await installRequest.downloadAndInstall()
            } else {
                throw NSError(domain: "Arrowclip.LiveTranscriber", code: 3, userInfo: [
                    NSLocalizedDescriptionKey: "On-device speech model for \(locale.identifier) is not installed"
                ])
            }
        }

        let audioEngine = AVAudioEngine()
        let inputNode = audioEngine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw NSError(domain: "Arrowclip.LiveTranscriber", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "No active microphone input format"
            ])
        }

        let targetFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) ?? inputFormat
        let converter: AVAudioConverter? = (targetFormat == inputFormat)
            ? nil
            : AVAudioConverter(from: inputFormat, to: targetFormat)

        let (stream, cont) = AsyncStream<AnalyzerInput>.makeStream()
        self.engine = audioEngine
        self.finishInput = { cont.finish() }

        let analyzer = SpeechAnalyzer(
            modules: [transcriber],
            options: SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .lingering)
        )
        try await analyzer.prepareToAnalyze(in: targetFormat)

        let resultsTask = Task { [weak self] in
            do {
                for try await result in transcriber.results {
                    let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { continue }
                    var words: [CaptionCue] = []
                    for run in result.text.runs {
                        let token = String(result.text[run.range].characters)
                        if let time = run.audioTimeRange {
                            words.append(CaptionCue(start: time.start.seconds, end: time.end.seconds, text: token))
                        } else if !words.isEmpty {
                            words[words.count - 1].text += token
                        }
                    }
                    if words.isEmpty {
                        words = [CaptionCue(start: result.range.start.seconds, end: result.range.end.seconds, text: text)]
                    }
                    let isFinal = result.isFinal
                    self?.onWords?(words, isFinal)
                    await MainActor.run {
                        if isFinal {
                            self?.onTranscript?(text)
                        } else {
                            self?.onVolatileTranscript?(text)
                        }
                    }
                }
            } catch is CancellationError {
                // Expected on stop.
            } catch {
                Log.write("captions results error: \(error)")
            }
        }

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { buffer, _ in
            guard let converted = Self.convertBuffer(buffer, using: converter, to: targetFormat) else { return }
            cont.yield(AnalyzerInput(buffer: converted))
        }

        audioEngine.prepare()
        try Task.checkCancellation()
        audioStart = ProcessInfo.processInfo.systemUptime
        try audioEngine.start()
        Log.write("captions: live on-device transcription started (\(locale.identifier))")

        defer {
            resultsTask.cancel()
        }
        try await analyzer.start(inputSequence: stream)
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        await resultsTask.value
    }

    private nonisolated static func convertBuffer(
        _ buffer: AVAudioPCMBuffer,
        using converter: AVAudioConverter?,
        to format: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        guard let converter else { return buffer }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 64
        guard let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var provided = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if provided {
                status.pointee = .noDataNow
                return nil
            }
            provided = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, out.frameLength > 0 else { return nil }
        return out
    }
    #endif
}

/// Runs a closure exactly once, whichever caller fires first.
@MainActor
private final class OnceSignal: Sendable {
    private var fired = false
    private var action: (() -> Void)?

    func onFire(_ action: @escaping () -> Void) {
        if fired { action() } else { self.action = action }
    }

    nonisolated func fire() {
        Task { @MainActor in self.fireNow() }
    }

    private func fireNow() {
        guard !fired else { return }
        fired = true
        action?()
        action = nil
    }
}

/// State for one file transcription: the best text so far, the task, and a single completion.
@MainActor
private final class FileRecognition {
    var best = ""
    var words: [CaptionCue] = []
    var task: SFSpeechRecognitionTask?
    private var completion: ((String) -> Void)?

    func onFinish(_ completion: @escaping (String) -> Void) { self.completion = completion }

    func finish() {
        guard let completion else { return }
        self.completion = nil
        task?.cancel()
        completion(best)
    }
}
