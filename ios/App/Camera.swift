@preconcurrency import AVFoundation
import ArrowclipCore
import Observation
import UIKit

/// The camera and microphone. Recording is always 1080 × 1920 so the preview is exactly what is saved.
@MainActor @Observable
final class Camera {
    enum Access { case unknown, granted, denied }

    static let size = CGSize(width: 1080, height: 1920)
    private(set) var access = Access.unknown
    private(set) var startedAt: Date?
    private(set) var isFinishing = false
    private(set) var phrase = ""
    private(set) var position = AVCaptureDevice.Position.front
    var problem: String?
    /// Called when a call, another app or the camera itself ends the recording.
    @ObservationIgnored var onInterrupted: (() -> Void)?
    @ObservationIgnored let feed = CaptureFeed()
    @ObservationIgnored private var recording: MovieRecording?
    @ObservationIgnored private var captions: SpeechCaptions?
    @ObservationIgnored private var clearPhrase: Task<Void, Never>?

    var isRecording: Bool { startedAt != nil }
    var isBusy: Bool { isRecording || isFinishing }

    init() {
        for name in [AVCaptureSession.wasInterruptedNotification, AVCaptureSession.runtimeErrorNotification] {
            NotificationCenter.default.addObserver(forName: name, object: feed.session, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isRecording else { return }
                    self.onInterrupted?()
                }
            }
        }
    }

    func start() async {
        #if targetEnvironment(simulator)
        access = .granted
        #else
        let video = await AVCaptureDevice.requestAccess(for: .video)
        let audio = await AVCaptureDevice.requestAccess(for: .audio)
        access = video && audio ? .granted : .denied
        #endif
        guard access == .granted else { return }
        let position = position
        do { try await feed.run(position: position) } catch { problem = error.localizedDescription }
    }

    func pause() { if !isBusy { feed.pause() } }

    func flip() async {
        guard !isBusy else { return }
        position = position == .front ? .back : .front
        do { try await feed.run(position: position) } catch { problem = error.localizedDescription }
    }

    func record(to url: URL) throws {
        guard !isBusy else { return }
        let captions = SpeechCaptions { [weak self] phrase in
            Task { @MainActor in self?.show(phrase) }
        }
        let recording = try MovieRecording(url: url, size: Self.size, captions: captions)
        captions.start()
        self.captions = captions
        self.recording = recording
        feed.setRecording(recording)
        startedAt = .now
        #if targetEnvironment(simulator)
        for cue in SimulatedCamera.captions ?? [] {
            Task {
                try? await Task.sleep(for: .seconds(cue.start))
                show(cue.text)
            }
        }
        #endif
        UIApplication.shared.isIdleTimerDisabled = true
    }

    /// Captions are nil when the recognizer couldn't run; the file is read again in that case.
    func stop() async throws -> (duration: Double, captions: [CaptionCue]?) {
        guard let recording, let captions, isRecording else { throw CancellationError() }
        startedAt = nil
        isFinishing = true
        phrase = ""
        defer {
            isFinishing = false
            self.recording = nil
            self.captions = nil
            UIApplication.shared.isIdleTimerDisabled = false
        }
        await feed.endRecording()
        do { try await recording.finish() } catch {
            captions.cancel()
            throw error
        }
        let duration = recording.duration
        let offset = recording.audioOffset
        // A model that is still downloading shouldn't hold up the video, even if it ignores being canceled.
        let cues: [CaptionCue]? = await withCheckedContinuation { done in
            var waiting: CheckedContinuation<[CaptionCue]?, Never>? = done
            func answer(_ cues: [CaptionCue]?) {
                waiting?.resume(returning: cues)
                waiting = nil
            }
            Task { answer(try? await captions.finish(offset: offset, duration: duration)) }
            Task {
                try? await Task.sleep(for: .seconds(4))
                if waiting != nil { captions.cancel() }
                answer(nil)
            }
        }
        return (duration, cues)
    }

    private func show(_ text: String) {
        guard isRecording else { return }
        phrase = CaptionText.visiblePhrase(text)
        clearPhrase?.cancel()
        clearPhrase = Task {
            try? await Task.sleep(for: .seconds(2.5))
            if !Task.isCancelled { phrase = "" }
        }
    }
}

/// Owns the capture session and hands samples to the current recording on one queue.
final class CaptureFeed: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    enum Failure: LocalizedError {
        case noCamera
        var errorDescription: String? { "The camera isn’t available." }
    }

    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "arrowclip.capture", qos: .userInitiated)
    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private var camera: AVCaptureDeviceInput?
    private var recording: MovieRecording?

    func run(position: AVCaptureDevice.Position) async throws {
        #if targetEnvironment(simulator)
        SimulatedCamera.shared?.start(on: queue) { [weak self] in self?.deliver($0, isVideo: $1) }
        #else
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    try self.configure(position: position)
                    if !self.session.isRunning { self.session.startRunning() }
                    done.resume()
                } catch { done.resume(throwing: error) }
            }
        }
        #endif
    }

    func pause() { queue.async { if self.session.isRunning { self.session.stopRunning() } } }

    func setRecording(_ recording: MovieRecording) { queue.async { self.recording = recording } }

    /// Returns once every sample already captured has been written.
    func endRecording() async {
        await withCheckedContinuation { done in
            queue.async {
                self.recording = nil
                done.resume()
            }
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        deliver(sample, isVideo: output === videoOutput)
    }

    private func deliver(_ sample: CMSampleBuffer, isVideo: Bool) {
        if isVideo { recording?.appendVideo(sample) } else { recording?.appendAudio(sample) }
    }

    private func configure(position: AVCaptureDevice.Position) throws {
        guard camera?.device.position != position else { return }
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position) else { throw Failure.noCamera }
        let input = try AVCaptureDeviceInput(device: device)
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if let camera { session.removeInput(camera) }
        session.sessionPreset = .high
        guard session.canAddInput(input) else { throw Failure.noCamera }
        session.addInput(input)
        camera = input
        if session.canSetSessionPreset(.hd1920x1080) { session.sessionPreset = .hd1920x1080 }

        if session.outputs.isEmpty {
            if let microphone = AVCaptureDevice.default(for: .audio) {
                let input = try AVCaptureDeviceInput(device: microphone)
                if session.canAddInput(input) { session.addInput(input) }
            }
            videoOutput.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
            for output in [videoOutput, audioOutput] as [AVCaptureOutput] where session.canAddOutput(output) { session.addOutput(output) }
            videoOutput.setSampleBufferDelegate(self, queue: queue)
            audioOutput.setSampleBufferDelegate(self, queue: queue)
        }
        // The saved video isn't mirrored, so text and logos read correctly.
        if let connection = videoOutput.connection(with: .video) {
            if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
            if connection.isVideoStabilizationSupported { connection.preferredVideoStabilizationMode = .standard }
        }
        try device.lockForConfiguration()
        let frame = CMTime(value: 1, timescale: 30)
        if device.activeFormat.videoSupportedFrameRateRanges.contains(where: { $0.minFrameRate <= 30 && $0.maxFrameRate >= 30 }) {
            device.activeVideoMinFrameDuration = frame
        }
        if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
        if device.isExposureModeSupported(.continuousAutoExposure) { device.exposureMode = .continuousAutoExposure }
        device.unlockForConfiguration()
    }
}
