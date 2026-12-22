@preconcurrency import AVFoundation
import AppKit
import CoreGraphics
import Speech

enum PermissionState: Equatable {
    case granted
    case notDetermined
    case denied
}

/// Live permission tracker shared by the onboarding walkthrough and Settings.
/// Refreshes whenever the app regains focus and polls gently while a permission window is visible.
@MainActor
final class PermissionMonitor: ObservableObject {
    static let resumeOnboardingKey = "arrowclip.resumeOnboardingAfterRelaunch"
    static let onboardingCompletedKey = "arrowclip.onboardingCompleted"

    @Published private(set) var screenRecording: Bool = false
    @Published private(set) var microphone: PermissionState = .notDetermined
    @Published private(set) var camera: PermissionState = .notDetermined
    @Published private(set) var speech: PermissionState = .notDetermined
    @Published var awaitedScreenRecording = false
    @Published var relaunchDidNotGrant = false

    private var timer: Timer?
    private var activeObserver: NSObjectProtocol?

    var needsSeparateSpeechPermission: Bool {
        if #available(macOS 26, *) { return false }
        return true
    }

    init() {
        refresh()
    }

    func startMonitoring() {
        refresh()
        if activeObserver == nil {
            activeObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in self?.refresh() }
            }
        }
        if timer == nil {
            let t = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in self?.refresh() }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }

    func stopMonitoring() {
        timer?.invalidate()
        timer = nil
        if let activeObserver {
            NotificationCenter.default.removeObserver(activeObserver)
            self.activeObserver = nil
        }
    }

    func refresh() {
        let screen = CGPreflightScreenCaptureAccess()
        if screenRecording != screen { screenRecording = screen }
        if screen {
            awaitedScreenRecording = false
            relaunchDidNotGrant = false
        }

        let mic = Self.mediaState(for: .audio)
        if microphone != mic { microphone = mic }

        let cam = Self.mediaState(for: .video)
        if camera != cam { camera = cam }

        let sp = Self.speechState()
        if speech != sp { speech = sp }
    }

    func requestScreenRecording() {
        // Ensure onboarding reopens automatically if macOS triggers "Quit & Reopen".
        UserDefaults.standard.set(true, forKey: Self.resumeOnboardingKey)
        awaitedScreenRecording = true
        relaunchDidNotGrant = false
        _ = CGRequestScreenCaptureAccess()
        openSystemSettings(pane: "Privacy_ScreenCapture")
        refresh()
    }

    /// Clears stale Screen Recording TCC rows (e.g. from an earlier signature/version) and re-requests access.
    func resetScreenRecordingPermission() {
        guard let bundleID = Bundle.main.bundleIdentifier else {
            requestScreenRecording()
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        process.arguments = ["reset", "ScreenCapture", bundleID]
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            Log.write("onboarding: tccutil reset failed: \(error)")
        }
        requestScreenRecording()
    }

    func requestMicrophone() {
        switch microphone {
        case .granted:
            return
        case .notDetermined:
            Task {
                _ = await AVCaptureDevice.requestAccess(for: .audio)
                self.refresh()
            }
        case .denied:
            openSystemSettings(pane: "Privacy_Microphone")
        }
    }

    func requestCamera() {
        switch camera {
        case .granted:
            return
        case .notDetermined:
            Task {
                _ = await AVCaptureDevice.requestAccess(for: .video)
                self.refresh()
            }
        case .denied:
            openSystemSettings(pane: "Privacy_Camera")
        }
    }

    func requestSpeech() {
        switch speech {
        case .granted:
            return
        case .notDetermined:
            SFSpeechRecognizer.requestAuthorization { [weak self] _ in
                Task { @MainActor [weak self] in self?.refresh() }
            }
        case .denied:
            openSystemSettings(pane: "Privacy_SpeechRecognition")
        }
    }

    func openSystemSettings(pane: String) {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") else { return }
        NSWorkspace.shared.open(url)
    }

    /// Spawns a fresh instance of this bundle so macOS applies newly granted Screen Recording access.
    func relaunchApp() {
        UserDefaults.standard.set(true, forKey: Self.resumeOnboardingKey)
        UserDefaults.standard.synchronize()
        let bundlePath = Bundle.main.bundleURL.path
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-n", bundlePath]
        do {
            try process.run()
            NSApp.terminate(nil)
        } catch {
            Log.write("onboarding: relaunch failed: \(error)")
        }
    }

    static func markOnboardingCompleted() {
        UserDefaults.standard.set(true, forKey: onboardingCompletedKey)
        UserDefaults.standard.removeObject(forKey: resumeOnboardingKey)
    }

    static var shouldShowOnLaunch: Bool {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: resumeOnboardingKey) {
            return true
        }
        if !CGPreflightScreenCaptureAccess() {
            return true
        }
        return !defaults.bool(forKey: onboardingCompletedKey)
    }

    private static func mediaState(for type: AVMediaType) -> PermissionState {
        switch AVCaptureDevice.authorizationStatus(for: type) {
        case .authorized: return .granted
        case .notDetermined: return .notDetermined
        default: return .denied
        }
    }

    private static func speechState() -> PermissionState {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return .granted
        case .notDetermined: return .notDetermined
        default: return .denied
        }
    }
}
