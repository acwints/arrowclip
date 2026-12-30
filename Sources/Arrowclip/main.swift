import AppKit
import Carbon.HIToolbox
import ArrowclipCore
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let session = RecordingSession()
    private let hotkeys = Hotkeys()
    private lazy var onboarding = OnboardingWindowController(
        onStartRecording: { [weak self] in self?.session.toggle(format: .wide) },
        onOpenLibrary: { [weak self] in self?.openLibrary() }
    )
    private lazy var settings = SettingsWindowController { [weak self] in
        self?.onboarding.show(reason: .welcome)
    }
    private let sharing = HostedSharing()
    private lazy var hostedShare = HostedShareWindow(sharing: sharing)
    private lazy var library = LibraryWindow(store: session.store, sharing: sharing, record: { [weak self] in
        guard let self, !self.session.isBusy else { return false }
        self.newRecording()
        return self.session.isActive
    }) { [weak self] folder in
        await self?.copyLink(for: folder) ?? false
    }
    private var item: NSStatusItem!
    private var updateTask: Task<Void, Never>?
    private let updateItem = NSMenuItem(title: "Check for Updates…", action: #selector(checkUpdates), keyEquivalent: "")

    private let recordItem = NSMenuItem(title: "Record Desktop", action: #selector(toggleDesktopRecording), keyEquivalent: "a")
    private let portraitItem = NSMenuItem(title: "Record Portrait (9:16)", action: #selector(togglePortraitRecording), keyEquivalent: "s")
    private let newRecordingItem = NSMenuItem(title: "Record…", action: #selector(newRecording), keyEquivalent: "")
    private let customItem = NSMenuItem(title: "Record Custom Area", action: #selector(toggleCustomRecording), keyEquivalent: "d")
    private let drawItem = NSMenuItem(title: "Draw Mode", action: #selector(toggleDraw), keyEquivalent: "d")
    private let discardItem = NSMenuItem(title: "Discard Recording", action: #selector(discard), keyEquivalent: "")
    private let transcriptItem = NSMenuItem(title: "Copy Last Transcript", action: #selector(copyTranscript), keyEquivalent: "")
    private let editItem = NSMenuItem(title: "Edit Last Recording…", action: #selector(editLastRecording), keyEquivalent: "")
    private let shareItem = NSMenuItem(title: "Copy Link", action: #selector(shareLastRecording), keyEquivalent: "l")
    private let uploadItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let loginItem = NSMenuItem(title: "Open at Login", action: #selector(toggleLogin), keyEquivalent: "")

    private enum HotkeyID: UInt32 { case recordDesktop = 1, recordPortrait, stop, draw, escape, link }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Paths.ensure()

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = ArrowclipIdentity.menuBarIcon()
        item.button?.toolTip = "Arrowclip"

        let menu = NSMenu()
        menu.delegate = self
        // Otherwise AppKit turns every item with an action back on when the menu opens.
        menu.autoenablesItems = false
        uploadItem.isEnabled = false
        menu.addItem(withTitle: "Open Library", action: #selector(openLibrary), keyEquivalent: "1").target = self
        menu.addItem(.separator())
        recordItem.keyEquivalentModifierMask = [.option, .shift]
        portraitItem.keyEquivalentModifierMask = [.option, .shift]
        customItem.keyEquivalentModifierMask = [.option, .shift]
        drawItem.keyEquivalentModifierMask = [.option, .shift]
        for it in [newRecordingItem, recordItem, portraitItem, customItem, drawItem, discardItem] {
            it.target = self
            menu.addItem(it)
        }
        menu.addItem(.separator())
        transcriptItem.target = self
        menu.addItem(transcriptItem)
        editItem.target = self
        menu.addItem(editItem)
        shareItem.target = self
        shareItem.keyEquivalentModifierMask = [.option, .shift]
        menu.addItem(shareItem)
        menu.addItem(uploadItem)
        menu.addItem(withTitle: "Open Workspace…", action: #selector(openWorkspace), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Open Recordings Folder", action: #selector(openRecordings), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Setup Guide…", action: #selector(openOnboarding), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "Sharing Account…", action: #selector(openSharingAccount), keyEquivalent: "").target = self
        updateItem.target = self
        menu.addItem(updateItem)
        loginItem.target = self
        menu.addItem(loginItem)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Arrowclip", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        configureMainMenu()

        session.protectedFolders = { [weak self] in self?.sharing.uploadingFolders ?? [] }
        sharing.onMessage = { [weak self] message in
            // Messages would show up in a recording.
            guard let self, !self.session.isBusy else { return }
            self.session.showToast(message)
        }
        sharing.folders = { [weak self] in self?.session.store.recordings() ?? [] }
        sharing.resumeUploads()
        session.onIdle = { [weak self] in
            self?.hostedShare.restoreAfterRecording()
            self?.library.restoreAfterRecording()
        }
        session.onActiveChanged = { [weak self] active in self?.recordingChanged(active) }
        session.onRecordingSaved = { [weak self] folder in
            self?.library.recordingSaved(folder)
        }
        session.onPermissionRequired = { [weak self] in
            self?.onboarding.show(reason: .missingScreenRecording)
        }

        if UserDefaults.standard.bool(forKey: PermissionMonitor.resumeOnboardingKey) {
            onboarding.show(reason: .resumedAfterRelaunch)
        }

        hotkeys.register(id: HotkeyID.recordDesktop.rawValue, keyCode: kVK_ANSI_A, modifiers: optionKey | shiftKey) { [weak self] in
            self?.session.toggle(format: .wide)
        }
        hotkeys.register(id: HotkeyID.recordPortrait.rawValue, keyCode: kVK_ANSI_S, modifiers: optionKey | shiftKey) { [weak self] in
            self?.session.toggle(format: .portrait)
        }
        hotkeys.register(id: HotkeyID.stop.rawValue, keyCode: kVK_ANSI_A, modifiers: controlKey | shiftKey) { [weak self] in
            self?.session.finish()
        }
        hotkeys.register(id: HotkeyID.link.rawValue, keyCode: kVK_ANSI_L, modifiers: optionKey | shiftKey) { [weak self] in
            self?.shareLastRecording()
        }
        hotkeys.register(id: HotkeyID.draw.rawValue, keyCode: kVK_ANSI_D, modifiers: optionKey | shiftKey) { [weak self] in
            guard let self else { return }
            if self.session.canDraw {
                self.session.toggleDrawMode()
            } else {
                self.session.toggle(format: .custom)
            }
        }
    }

    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        let launch = NSAppleEventManager.shared().currentAppleEvent?.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))
        return launch?.enumCodeValue != OSType(keyAELaunchedAsLogInItem)
    }

    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        if onboarding.isVisible { return true }
        if PermissionMonitor.shouldShowOnLaunch {
            onboarding.show(reason: .welcome)
        } else {
            openLibrary()
        }
        return true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !session.isActive { openLibrary() }
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if sharing.isUploading {
            let alert = NSAlert()
            alert.messageText = "A shared recording is still uploading."
            alert.informativeText = "Its link won’t play until the upload finishes. It resumes the next time you open Arrowclip."
            alert.addButton(withTitle: "Keep Uploading")
            alert.addButton(withTitle: "Quit")
            NSApp.activate()
            if alert.runModal() == .alertFirstButtonReturn { return .terminateCancel }
        }
        guard session.isBusy else { return .terminateNow }
        let waiting = session.finishForQuit {
            sender.reply(toApplicationShouldTerminate: true)
        }
        return waiting ? .terminateLater : .terminateNow
    }

    private func configureMainMenu() {
        let main = NSMenu()
        let arrowclip = NSMenuItem()
        let appMenu = NSMenu(title: "Arrowclip")
        appMenu.addItem(withTitle: "Open Library", action: #selector(openLibrary), keyEquivalent: "1").target = self
        appMenu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Arrowclip", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        arrowclip.submenu = appMenu
        main.addItem(arrowclip)

        let edit = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.submenu = editMenu
        main.addItem(edit)

        let window = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.submenu = windowMenu
        main.addItem(window)
        NSApp.mainMenu = main
        NSApp.windowsMenu = windowMenu
    }

    func menuWillOpen(_ menu: NSMenu) {
        let busy = session.isBusy
        updateItem.isEnabled = !busy && updateTask == nil
        recordItem.title = session.recordMenuTitle
        recordItem.isEnabled = session.isActive || !busy
        portraitItem.isHidden = busy
        customItem.isHidden = busy
        newRecordingItem.isHidden = busy
        drawItem.isHidden = !session.canDraw
        drawItem.isEnabled = session.canDraw
        drawItem.state = session.isDrawModeLocked ? .on : .off
        discardItem.isHidden = !session.canDraw
        transcriptItem.isEnabled = !busy && lastTranscript() != nil
        shareItem.isEnabled = !busy && latestRecording() != nil
        editItem.isEnabled = shareItem.isEnabled
        uploadItem.isHidden = !sharing.isUploading
        uploadItem.title = "Uploading \(Int((sharing.overallProgress ?? 0) * 100))%"
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    /// Esc cancels preparation or stops recording, and works normally when idle.
    private func recordingChanged(_ active: Bool) {
        item.button?.contentTintColor = session.canDraw ? .systemRed : nil
        if active {
            onboarding.close()
            updateTask?.cancel()
            hostedShare.hideForRecording()
            library.pausePlayback()
            hotkeys.register(id: HotkeyID.escape.rawValue, keyCode: kVK_Escape, modifiers: 0) { [weak self] in
                self?.session.finish()
            }
        } else {
            hotkeys.unregister(id: HotkeyID.escape.rawValue)
        }
    }

    private func lastTranscript() -> String? {
        guard let folder = session.store.recordings().first, let info = session.store.info(at: folder) else { return nil }
        let text = info.transcript(edited: session.store.libraryDetails(at: folder).creator)
        return text.isEmpty ? nil : text
    }

    private func latestRecording() -> (folder: URL, info: RecordingInfo)? {
        guard let folder = session.store.recordings().first,
              let recording = session.store.info(at: folder) else { return nil }
        let file = folder.appendingPathComponent(RecordingStore.videoName)
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return (folder, recording)
    }

    @objc private func newRecording() { session.prepareRecording() }
    @objc private func toggleDesktopRecording() {
        if session.isActive { session.finish() } else { session.toggle(format: .wide) }
    }
    @objc private func togglePortraitRecording() { session.toggle(format: .portrait) }
    @objc private func toggleCustomRecording() { session.toggle(format: .custom) }
    @objc private func toggleDraw() { session.toggleDrawMode() }
    @objc private func discard() { session.cancel() }

    @objc private func copyTranscript() {
        guard !session.isBusy, let text = lastTranscript() else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc private func shareLastRecording() {
        guard !session.isBusy, let recording = latestRecording() else { return }
        Task { await copyLink(for: recording.folder) }
    }

    /// Copies a viewing link and leaves the upload running. Returns false when nothing was copied.
    @discardableResult
    private func copyLink(for folder: URL, replacingRevoked: Bool = false) async -> Bool {
        guard let info = session.store.info(at: folder) else { return false }
        let details = session.store.libraryDetails(at: folder)
        // Messages would show up in a recording.
        let toast = { [session] (message: String) in if !session.isBusy { session.showToast(message) } }
        let latest = latestRecording()?.folder
        toast(RenderedClip.ready(in: folder, recipe: .init(info: info, details: details)) == nil
            ? "Preparing video…" : "Creating link…")
        do {
            let file = try await RenderedClip.file(in: folder, info: info, details: details)
            // Window titles can be private, so they never become the public title.
            let date = info.createdAt.formatted(date: .abbreviated, time: .shortened)
            let clip = HostedSharing.Clip(
                folder: folder, file: file, title: details.title ?? "Screen Recording · \(date)",
                duration: LibraryClip(id: folder, info: info, details: details).length
            )
            let url = try await sharing.link(for: clip, replacingRevoked: replacingRevoked)
            guard latestRecording()?.folder == latest else {
                // A newer recording is on the clipboard now; leave it there.
                toast("Link ready — copy it again")
                return false
            }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.absoluteString, forType: .string)
            toast(sharing.progress[folder.lastPathComponent] == nil ? "Link copied" : "Link copied — uploading")
            return true
        } catch HostedSharing.LinkError.setup {
            hostedShare.show { [weak self] in Task { await self?.copyLink(for: folder) } }
        } catch HostedSharing.LinkError.revoked {
            let alert = NSAlert()
            alert.messageText = "This recording’s link no longer works."
            alert.addButton(withTitle: "Create New Link")
            alert.addButton(withTitle: "Cancel")
            NSApp.activate()
            if alert.runModal() == .alertFirstButtonReturn { return await copyLink(for: folder, replacingRevoked: true) }
        } catch {
            Log.write("share: \(error)")
            toast((error as? HostedShareFailure)?.message ?? "Couldn’t create a link. Check your connection.")
        }
        return false
    }

    @objc private func editLastRecording() {
        guard !session.isBusy, let recording = latestRecording() else { return }
        library.edit(recording.folder)
    }

    @objc private func checkUpdates() {
        guard updateTask == nil, !session.isBusy else { return }
        updateTask = Task {
            defer { updateTask = nil }
            await ReleaseCheck.check()
        }
    }

    @objc private func openSharingAccount() { hostedShare.show() }

    @objc private func openWorkspace() {
        NSWorkspace.shared.open(HostedShareAPI.origin.appendingPathComponent("app/"))
    }

    @objc private func openRecordings() {
        let root = session.store.root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        NSWorkspace.shared.open(root)
    }

    @objc private func openLibrary() {
        guard !session.isActive else { return }
        library.show()
    }

    @objc private func openOnboarding() { onboarding.show(reason: .welcome) }

    @objc private func openSettings() { settings.show() }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            Log.write("login item: \(error)")
        }
    }
}

MainActor.assumeIsolated {
    EarlierVersion.adopt()
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
