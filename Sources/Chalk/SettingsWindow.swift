import AppKit
import SwiftUI

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let onOpenOnboarding: () -> Void
    private var window: NSWindow?
    private var monitor: PermissionMonitor?

    init(onOpenOnboarding: @escaping () -> Void) {
        self.onOpenOnboarding = onOpenOnboarding
    }

    func show() {
        if let existing = window {
            monitor?.startMonitoring()
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let monitor = PermissionMonitor()
        monitor.startMonitoring()
        self.monitor = monitor

        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 460),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        w.title = "Arrowclip Settings"
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.contentView = NSHostingView(rootView: SettingsView(monitor: monitor, onOpenOnboarding: onOpenOnboarding))
        w.center()
        window = w
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        monitor?.stopMonitoring()
        monitor = nil
        window = nil
    }
}

private struct SettingsView: View {
    @State private var config = Config.load()
    @ObservedObject var monitor: PermissionMonitor
    let onOpenOnboarding: () -> Void

    var body: some View {
        Form {
            Section("Camera") {
                Toggle("Show Camera in Recordings", isOn: $config.camera)
                HStack {
                    Text("Preset")
                    Spacer()
                    if config.usesWonPreset {
                        Text("WON.ai").foregroundStyle(.secondary)
                    } else {
                        Button("Use WON.ai") { config.applyWonPreset() }
                    }
                }
                .disabled(!config.camera)
                Toggle("Studio Light", isOn: $config.studioLight)
                    .disabled(!config.camera)
                Toggle("Black Background", isOn: $config.blackBackground)
                    .disabled(!config.camera)
                HStack {
                    Text("Logo")
                    Spacer()
                    Text(config.logoPath.map { $0 == Config.wonLogo ? "WON.ai" : ($0 as NSString).lastPathComponent } ?? "None")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("Choose…", action: chooseLogo)
                    if config.logoPath != nil {
                        Button("Remove") { config.logoPath = nil }
                    }
                }
                .disabled(!config.camera)
            }
            Section("Captions") {
                Toggle("Show Live Captions While Recording", isOn: $config.liveCaptions)
            }
            Section("Permissions") {
                HStack {
                    Text("Screen Recording")
                    Spacer()
                    if monitor.screenRecording {
                        Label("Allowed", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    } else if monitor.awaitedScreenRecording {
                        Button("Relaunch") { monitor.relaunchApp() }
                        Button("Open Settings") { monitor.openSystemSettings(pane: "Privacy_ScreenCapture") }
                    } else {
                        Button("Allow") { monitor.requestScreenRecording() }
                    }
                }
                SettingsPermissionRow(title: "Microphone", state: monitor.microphone, action: monitor.requestMicrophone)
                SettingsPermissionRow(title: "Camera", state: monitor.camera, action: monitor.requestCamera)
                if monitor.needsSeparateSpeechPermission {
                    SettingsPermissionRow(title: "Speech Recognition", state: monitor.speech, action: monitor.requestSpeech)
                }
                HStack {
                    Spacer()
                    Button("Open Setup Guide…", action: onOpenOnboarding)
                        .buttonStyle(.link)
                }
            }
        }
        .formStyle(.grouped)
        .tint(ArrowclipTheme.signalText)
        .scrollContentBackground(.hidden)
        .background(ArrowclipTheme.paper)
        .frame(width: 440)
        .onChange(of: config) { _, new in new.save() }
    }

    private func chooseLogo() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .pdf, .svg, .jpeg]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            config.logoPath = url.path
        }
    }
}

private struct SettingsPermissionRow: View {
    let title: String
    let state: PermissionState
    let action: () -> Void

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            switch state {
            case .granted:
                Label("Allowed", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case .notDetermined:
                Button("Allow", action: action)
            case .denied:
                Button("Open System Settings", action: action)
            }
        }
    }
}
