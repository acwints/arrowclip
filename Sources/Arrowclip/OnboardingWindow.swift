import AppKit
import SwiftUI

@MainActor
final class OnboardingWindowController: NSObject, NSWindowDelegate {
    private let onStartRecording: () -> Void
    private let onOpenLibrary: () -> Void
    private var window: NSWindow?
    private var monitor: PermissionMonitor?

    init(onStartRecording: @escaping () -> Void, onOpenLibrary: @escaping () -> Void) {
        self.onStartRecording = onStartRecording
        self.onOpenLibrary = onOpenLibrary
    }

    var isVisible: Bool { window?.isVisible == true }

    func show(reason: OnboardingReason = .welcome) {
        UserDefaults.standard.removeObject(forKey: PermissionMonitor.resumeOnboardingKey)

        if let existing = window {
            monitor?.startMonitoring()
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let monitor = PermissionMonitor()
        monitor.startMonitoring()
        if reason == .resumedAfterRelaunch && !monitor.screenRecording {
            monitor.relaunchDidNotGrant = true
        }
        self.monitor = monitor

        let view = OnboardingView(
            monitor: monitor,
            reason: reason,
            onStartRecording: { [weak self] in
                PermissionMonitor.markOnboardingCompleted()
                self?.close()
                self?.onStartRecording()
            },
            onOpenLibrary: { [weak self] in
                PermissionMonitor.markOnboardingCompleted()
                self?.close()
                self?.onOpenLibrary()
            }
        )

        let controller = NSHostingController(rootView: view)
        controller.sizingOptions = [.intrinsicContentSize, .preferredContentSize]

        let window = NSWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.title = "Welcome to Arrowclip"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setContentSize(controller.view.fittingSize)
        window.center()

        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        monitor?.stopMonitoring()
        monitor = nil
        window = nil
    }
}

enum OnboardingReason {
    case welcome
    case missingScreenRecording
    case resumedAfterRelaunch
}

private struct OnboardingView: View {
    @ObservedObject var monitor: PermissionMonitor
    let reason: OnboardingReason
    let onStartRecording: () -> Void
    let onOpenLibrary: () -> Void

    private static let coral = ArrowclipTheme.coral

    private var headline: String {
        if monitor.screenRecording && reason == .resumedAfterRelaunch {
            return "Screen Recording Connected"
        }
        if reason == .missingScreenRecording && !monitor.screenRecording {
            return "Allow Screen Recording"
        }
        return "Welcome to Arrowclip"
    }

    private var subtitle: String {
        if monitor.screenRecording {
            return "You’re ready to record, draw as you talk, and share a link."
        }
        return "Grant access once so you can start recording with a single shortcut."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.top, 28)
                .padding(.horizontal, 28)
                .padding(.bottom, 20)

            VStack(spacing: 10) {
                screenRecordingRow
                microphoneRow
                cameraRow
                if monitor.needsSeparateSpeechPermission {
                    speechRow
                }
            }
            .padding(.horizontal, 24)

            shortcutsBar
                .padding(.horizontal, 24)
                .padding(.top, 16)

            Spacer(minLength: 16)

            Divider()

            footer
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
        }
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
        .background(ArrowclipTheme.paper)
        .animation(.spring(response: 0.32, dampingFraction: 0.85), value: monitor.screenRecording)
        .animation(.spring(response: 0.32, dampingFraction: 0.85), value: monitor.awaitedScreenRecording)
        .animation(.spring(response: 0.32, dampingFraction: 0.85), value: monitor.relaunchDidNotGrant)
        .animation(.spring(response: 0.32, dampingFraction: 0.85), value: monitor.microphone)
        .animation(.spring(response: 0.32, dampingFraction: 0.85), value: monitor.camera)
    }

    private var header: some View {
        HStack(spacing: 16) {
            ArrowclipMarkBadge()
                .frame(width: 52, height: 52)
            VStack(alignment: .leading, spacing: 4) {
                Text(headline)
                    .font(ArrowclipTheme.display(21))
                Text(subtitle)
                    .font(ArrowclipTheme.body(13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var screenRecordingRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                PermissionIcon(systemName: "rectangle.dashed.badge.record", granted: monitor.screenRecording, accent: Self.coral)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Screen Recording")
                            .font(ArrowclipTheme.body(14, weight: .semibold))
                        if !monitor.screenRecording {
                            Text("Required")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(ArrowclipTheme.signalText)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Self.coral.opacity(0.12), in: Capsule())
                        }
                    }
                    Text("Captures your screen and live on-screen drawings.")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if monitor.screenRecording {
                    AllowedBadge()
                } else if monitor.awaitedScreenRecording {
                    Button("Open Settings") {
                        monitor.openSystemSettings(pane: "Privacy_ScreenCapture")
                    }
                    .controlSize(.regular)
                } else {
                    Button("Allow") {
                        monitor.requestScreenRecording()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Self.coral)
                    .controlSize(.regular)
                }
            }

            if !monitor.screenRecording && monitor.relaunchDidNotGrant {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Already toggled on in System Settings? macOS can hold onto an older version’s permission after an update. Reset it once, then toggle Arrowclip back on.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button("Reset & Re-Allow") {
                            monitor.resetScreenRecordingPermission()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Self.coral)
                        .controlSize(.small)
                        Button("Open Settings") {
                            monitor.openSystemSettings(pane: "Privacy_ScreenCapture")
                        }
                        .controlSize(.small)
                        Spacer()
                        Button("Relaunch Now") {
                            monitor.relaunchApp()
                        }
                        .controlSize(.small)
                    }
                }
                .padding(10)
                .background(Self.coral.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else if !monitor.screenRecording && monitor.awaitedScreenRecording {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Toggle Arrowclip on in System Settings, then relaunch to apply.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 6)
                        Button("Relaunch Now") {
                            monitor.relaunchApp()
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Self.coral)
                        .controlSize(.small)
                    }
                    HStack {
                        Text("Already shows enabled in Settings?")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                        Button("Reset stale permission") {
                            monitor.resetScreenRecordingPermission()
                        }
                        .buttonStyle(.link)
                        .font(.system(size: 11))
                    }
                }
                .padding(10)
                .background(Self.coral.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    monitor.screenRecording ? Color.green.opacity(0.35) : Self.coral.opacity(0.28),
                    lineWidth: 1
                )
        )
    }

    private var microphoneRow: some View {
        PermissionCard(
            icon: "mic.fill",
            title: "Microphone",
            badge: "Recommended",
            description: "Records your voice and powers on-device live captions.",
            state: monitor.microphone,
            accent: Self.coral,
            action: monitor.requestMicrophone
        )
    }

    private var cameraRow: some View {
        PermissionCard(
            icon: "video.fill",
            title: "Camera",
            badge: "Optional",
            description: "Shows your webcam bubble in the corner of recordings.",
            state: monitor.camera,
            accent: Self.coral,
            action: monitor.requestCamera
        )
    }

    private var speechRow: some View {
        PermissionCard(
            icon: "captions.bubble.fill",
            title: "Speech Recognition",
            badge: "Optional",
            description: "Creates on-device live captions and transcripts.",
            state: monitor.speech,
            accent: Self.coral,
            action: monitor.requestSpeech
        )
    }

    private var shortcutsBar: some View {
        HStack(spacing: 0) {
            ShortcutChip(keys: "⌥⇧A", label: "Desktop")
            Spacer(minLength: 4)
            ShortcutChip(keys: "⌥⇧S", label: "Portrait")
            Spacer(minLength: 4)
            ShortcutChip(keys: "⌥⇧D", label: "Custom")
            Spacer(minLength: 4)
            ShortcutChip(keys: "⇧", label: "Draw")
            Spacer(minLength: 4)
            ShortcutChip(keys: "esc", label: "Stop")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(ArrowclipTheme.recess, in: RoundedRectangle(cornerRadius: ArrowclipTheme.controlRadius))
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if monitor.screenRecording {
                Label("All set to record", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.green)
            } else {
                Text("Screen Recording is required to record.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Open Library", action: onOpenLibrary)
                .buttonStyle(ArrowclipActionStyle(primary: false))
            Button("Record Now", action: onStartRecording)
                .buttonStyle(ArrowclipActionStyle())
                .disabled(!monitor.screenRecording)
                .keyboardShortcut(.defaultAction)
        }
    }
}

private struct PermissionCard: View {
    let icon: String
    let title: String
    let badge: String
    let description: String
    let state: PermissionState
    let accent: Color
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            PermissionIcon(systemName: icon, granted: state == .granted, accent: accent)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(ArrowclipTheme.body(14, weight: .semibold))
                    if state != .granted {
                        Text(badge)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                    }
                }
                Text(description)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            switch state {
            case .granted:
                AllowedBadge()
            case .notDetermined:
                Button("Allow", action: action)
                    .controlSize(.regular)
            case .denied:
                Button("Open Settings", action: action)
                    .controlSize(.regular)
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    state == .granted ? Color.green.opacity(0.3) : Color.primary.opacity(0.08),
                    lineWidth: 1
                )
        )
    }
}

private struct PermissionIcon: View {
    let systemName: String
    let granted: Bool
    let accent: Color

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(granted ? Color.green.opacity(0.14) : accent.opacity(0.12))
            Image(systemName: systemName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(granted ? Color.green : accent)
        }
        .frame(width: 34, height: 34)
    }
}

private struct AllowedBadge: View {
    var body: some View {
        Label("Allowed", systemImage: "checkmark.circle.fill")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.green)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.green.opacity(0.12), in: Capsule())
    }
}

private struct ShortcutChip: View {
    let keys: String
    let label: String

    var body: some View {
        HStack(spacing: 5) {
            Text(keys)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
                )
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
        }
    }
}

struct ArrowclipMarkBadge: View {
    private static let coral = ArrowclipTheme.coral

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            let tile = Path(roundedRect: rect, cornerRadius: size.width * 0.23, style: .continuous)
            context.fill(tile, with: .color(Self.coral))

            let dotR = 0.09 * size.width
            let dotCenter = CGPoint(x: 0.305 * size.width, y: 0.695 * size.height)
            context.fill(
                Path(ellipseIn: CGRect(x: dotCenter.x - dotR, y: dotCenter.y - dotR, width: dotR * 2, height: dotR * 2)),
                with: .color(.white)
            )

            var arrow = Path()
            arrow.move(to: CGPoint(x: 0.47 * size.width, y: 0.53 * size.height))
            arrow.addLine(to: CGPoint(x: 0.70 * size.width, y: 0.30 * size.height))
            arrow.move(to: CGPoint(x: 0.445 * size.width, y: 0.30 * size.height))
            arrow.addLine(to: CGPoint(x: 0.70 * size.width, y: 0.30 * size.height))
            arrow.addLine(to: CGPoint(x: 0.70 * size.width, y: 0.555 * size.height))
            context.stroke(
                arrow,
                with: .color(.white),
                style: StrokeStyle(lineWidth: 0.09 * size.width, lineCap: .round, lineJoin: .round)
            )
        }
    }
}
