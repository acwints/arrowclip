import AppKit
import SwiftUI

@MainActor
final class HostedShareWindow: NSObject, NSWindowDelegate {
    private let api = HostedShareAPI()
    private var window: NSWindow?
    private let receipts = HostedReceipts()
    var protectedFolder: URL? { model?.video.deletingLastPathComponent() }
    private var model: HostedShareModel?

    @discardableResult
    func show(video: URL, createdAt: Date, title: String? = nil, ownedDirectory: URL? = nil) -> Bool {
        guard window == nil || model?.video == video else {
            NSApp.activate(ignoringOtherApps: true)
            window?.makeKeyAndOrderFront(nil)
            return false
        }
        if window == nil {
            let model = HostedShareModel(api: api, receipts: receipts, video: video, createdAt: createdAt, title: title, ownedDirectory: ownedDirectory)
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 460, height: 396),
                styleMask: [.titled, .closable], backing: .buffered, defer: false
            )
            window.title = "Share Recording"
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.contentView = NSHostingView(rootView: HostedShareView(model: model) { [weak window] in
                window?.close()
            }.tint(ArrowclipTheme.signalText))
            window.backgroundColor = NSColor(ArrowclipTheme.paper)
            window.center()
            self.window = window
            self.model = model
            model.loadWorkspaces()
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        return true
    }

    // Keep an in-flight upload alive without capturing the share sheet or
    // replacing a subsequent recording on the clipboard.
    func hideForRecording() {
        guard let model else { return }
        model.backgrounded = true
        window?.orderOut(nil)
    }

    func restoreAfterRecording() {
        guard model?.backgrounded == true else { return }
        model?.backgrounded = false
        window?.orderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard notification.object as? NSWindow === window else { return }
        model?.dismiss()
        model = nil
        window = nil
    }
}

/// Cache the server ID, never the viewing token. A workspace change, account
/// switch, trim, or changed source must never return another clip's link.
struct HostedSource: Hashable {
    let user: String
    let workspace: UUID
    let video: URL
    let byteCount: Int
    let modifiedAt: Date
}

@MainActor
final class HostedReceipts {
    var recordings: [HostedSource: UUID] = [:]
}

struct HostedDraft {
    let id: UUID
    var finishing = false
    // A missing finish response may mean the server already saved the video.
    var discardableID: UUID? { finishing ? nil : id }
}

@MainActor
private final class HostedShareModel: ObservableObject {
    enum Step { case loading, signIn, browser, email, code, workspace, uploading, shared }

    @Published private(set) var step: Step = .loading
    @Published private(set) var busy = false
    @Published private(set) var error: String?
    @Published private(set) var workspaces: [HostedWorkspace] = []
    @Published private(set) var draft: HostedDraft?
    @Published private(set) var account: HostedUser?
    @Published private(set) var needsNewLink = false
    @Published private var file: VideoFile?
    private let receipts: HostedReceipts
    var backgrounded = false {
        didSet {
            if backgrounded {
                copied = false
                autoCopy = false
            }
        }
    }
    private var autoCopy = true
    @Published private(set) var link: URL?
    @Published private(set) var copied = false
    @Published private(set) var progress: Double = 0
    @Published private(set) var signInMethods: HostedSignInMethods?
    @Published private(set) var browserCode = ""
    @Published var email = ""
    @Published var code = ""
    @Published var title: String
    @Published var workspaceName = ""
    @Published var selectedWorkspace: UUID? {
        didSet { needsNewLink = false; error = nil }
    }

    var workspace: HostedWorkspace? { workspaces.first { $0.id == selectedWorkspace } }
    private var source: HostedSource? {
        guard let account, let selectedWorkspace, let file else { return nil }
        return HostedSource(user: account.id, workspace: selectedWorkspace, video: video,
                            byteCount: file.byteCount, modifiedAt: file.modifiedAt)
    }
    private var recording: UUID? { source.flatMap { receipts.recordings[$0] } }
    var uploaded: Bool { recording != nil }

    var actionTitle: String {
        if needsNewLink { return "Create New Link" }
        if uploaded { return "Copy Link" }
        return draft == nil ? "Upload and Copy Link" : "Retry and Copy Link"
    }

    let video: URL
    let ownedDirectory: URL?
    private let api: HostedShareAPI
    private var task: Task<Void, Never>?
    private var dismissed = false

    private struct VideoFile: Equatable {
        let byteCount: Int
        let modifiedAt: Date
    }

    init(api: HostedShareAPI, receipts: HostedReceipts, video: URL, createdAt: Date, title: String?, ownedDirectory: URL?) {
        self.api = api
        self.receipts = receipts
        self.video = video
        self.ownedDirectory = ownedDirectory
        self.title = title ?? "Screen Recording · \(createdAt.formatted(date: .abbreviated, time: .shortened))"
    }

    deinit {
        if let ownedDirectory { try? FileManager.default.removeItem(at: ownedDirectory) }
    }

    func loadWorkspaces() {
        run {
            try await self.refreshWorkspaces()
        }
    }

    func signOut() {
        run {
            self.step = .loading
            self.clearAccount()
            await self.api.signOut()
            try await self.refreshWorkspaces()
        }
    }

    private func clearAccount() {
        account = nil
        selectedWorkspace = nil
        workspaces = []
        email = ""
        code = ""
        link = nil
        copied = false
    }

    func openBrowserSignIn() {
        run {
            let signIn = try await self.api.beginBrowserSignIn()
            try Task.checkCancellation()
            self.browserCode = signIn.userCode
            self.step = .browser
            do {
                guard NSWorkspace.shared.open(signIn.verificationUriComplete) else {
                    throw HostedShareFailure(message: "Could not open your browser. Try again.")
                }
                try await self.api.finishBrowserSignIn(signIn)
                try await self.refreshWorkspaces()
            } catch {
                self.step = .signIn
                throw error
            }
        }
    }

    func sendCode() {
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines)
        run {
            try await self.api.sendCode(email: email)
            try Task.checkCancellation()
            self.email = email
            self.step = .code
        }
    }

    func signIn() {
        let digits = trimmedCode
        run {
            try await self.api.signIn(email: self.email, code: digits)
            self.code = ""
            try await self.refreshWorkspaces()
        }
    }

    func changeEmail() {
        code = ""
        error = nil
        step = .email
    }

    private func refreshWorkspaces() async throws {
        step = .loading
        do {
            let user = try await api.account()
            let listed = try await api.workspaces()
            try Task.checkCancellation()
            let current = try readVideoFile()
            if draft != nil, file != current || user.id != account?.id || !listed.contains(where: { $0.id == selectedWorkspace }) {
                discardDraft()
            }
            workspaces = listed
            account = user
            file = current
            let saved = UserDefaults.standard.string(forKey: "lastHostedWorkspace.\(user.id)").flatMap(UUID.init(uuidString:))
            if let selectedWorkspace, listed.contains(where: { $0.id == selectedWorkspace }) {
                self.selectedWorkspace = selectedWorkspace
            } else {
                selectedWorkspace = HostedWorkspace.preferred(listed, previous: saved)
            }
            step = .workspace
        } catch let failure as HostedShareFailure where failure.status == 401 {
            clearAccount()
            let available = try await api.signInMethods()
            try Task.checkCancellation()
            signInMethods = available
            step = available.google || !available.emailCode ? .signIn : .email
        }
    }

    private var trimmedCode: String { code.trimmingCharacters(in: .whitespacesAndNewlines) }

    var canSignIn: Bool {
        trimmedCode.utf8.count == 6 && trimmedCode.utf8.allSatisfy { (48...57).contains($0) }
    }

    var canUpload: Bool {
        let label = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = workspaceName.trimmingCharacters(in: .whitespacesAndNewlines)
        return workspace?.paused != true && (uploaded || (1...200).contains(label.unicodeScalars.count))
            && (selectedWorkspace != nil || (1...100).contains(name.unicodeScalars.count))
    }

    func upload() {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = workspaceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let existingOnly = uploaded && !needsNewLink
        autoCopy = true
        run {
            let file = try self.readVideoFile()
            guard file.byteCount <= HostedShareAPI.maxVideoBytes else {
                throw HostedShareFailure(message: "This recording is over the 1 GB upload limit.")
            }
            guard self.file == file else {
                self.discardDraft()
                self.file = file
                self.needsNewLink = false
                self.link = nil
                self.step = .workspace
                throw HostedShareFailure(message: "The local recording changed. Check it before sharing.")
            }
            self.step = .uploading
            self.progress = self.uploaded ? 1 : 0
            self.link = nil
            self.copied = false
            do {
                if self.selectedWorkspace == nil {
                    let created = try await self.api.createWorkspace(name: name)
                    self.workspaces = [created]
                    self.selectedWorkspace = created.id
                }
                guard let source = self.source else { throw HostedShareFailure(message: "Select a workspace.") }
                let id: UUID
                if let recorded = self.recording {
                    id = recorded
                } else {
                    id = try await self.saveRecording(source, title: title)
                    self.receipts.recordings[source] = id
                    self.draft = nil
                }
                try Task.checkCancellation()
                UserDefaults.standard.set(source.workspace.uuidString, forKey: "lastHostedWorkspace.\(source.user)")
                let link = try await self.api.shareLink(id, existingOnly: existingOnly)
                try Task.checkCancellation()
                self.needsNewLink = false
                self.link = link
                self.step = .shared
                if self.autoCopy { self.copyLink() }
            } catch let failure as HostedShareFailure where failure.status == 401 {
                self.discardDraft()
                self.clearAccount()
                try await self.refreshWorkspaces()
                throw HostedShareFailure(message: "Your session expired. Sign in again to share.")
            } catch let failure as HostedShareFailure where failure.status == 402 {
                try await self.refreshWorkspaces()
                if self.workspace?.paused != true { throw failure }
            } catch let failure as HostedShareFailure where failure.status == 409 && existingOnly {
                self.needsNewLink = true
                self.step = .workspace
                throw HostedShareFailure(message: "The viewing link is no longer available. Create a new link to share again.")
            } catch {
                if let failure = error as? HostedShareFailure, failure.status == 404, let source = self.source {
                    self.receipts.recordings[source] = nil
                    self.draft = nil
                    self.needsNewLink = false
                    try await self.refreshWorkspaces()
                } else {
                    self.step = .workspace
                }
                throw error
            }
        }
    }

    private func saveRecording(_ source: HostedSource, title: String) async throws -> UUID {
        let id: UUID
        if let draft {
            id = draft.id
        } else {
            let preview = await HostedVideoPreview.read(video)
            id = try await api.createRecording(in: source.workspace, title: title,
                                               byteCount: source.byteCount, duration: preview.duration)
            draft = HostedDraft(id: id)
            if let poster = preview.poster { try? await api.uploadPoster(id, bytes: poster) }
        }
        try await api.uploadRecording(id, file: video, byteCount: source.byteCount) { [weak self] value in
            await self?.updateProgress(value)
        }
        guard try readVideoFile() == file else {
            discardDraft()
            throw HostedShareFailure(message: "The local recording changed during upload. Start a new upload.")
        }
        try Task.checkCancellation()
        draft?.finishing = true
        try await api.finishRecording(id)
        return id
    }

    private func readVideoFile() throws -> VideoFile {
        var currentVideo = video
        currentVideo.removeAllCachedResourceValues()
        guard let file = try? currentVideo.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .contentModificationDateKey]),
              file.isRegularFile == true, let byteCount = file.fileSize, byteCount > 0,
              let modifiedAt = file.contentModificationDate else {
            throw HostedShareFailure(message: "The local recording is missing.")
        }
        return VideoFile(byteCount: byteCount, modifiedAt: modifiedAt)
    }

    private func updateProgress(_ value: Double) { progress = value }

    private func copyLink() {
        guard let link else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        copied = pasteboard.setString(link.absoluteString, forType: .string)
    }

    func dismiss() {
        dismissed = true
        task?.cancel()
        discardDraft()
    }

    private func run(_ operation: @escaping @MainActor () async throws -> Void) {
        guard task == nil else { return }
        busy = true
        error = nil
        task = Task {
            defer {
                busy = false
                task = nil
                if dismissed { discardDraft() }
            }
            do {
                try await operation()
            } catch let failure {
                guard !dismissed else { return }
                error = (failure as? HostedShareFailure)?.message ?? "Could not complete sharing. Try again."
            }
        }
    }

    private func discardDraft() {
        let pending = draft?.discardableID
        draft = nil
        guard let draftID = pending else { return }
        // The upload task might be cancelled; discarding needs a separate request.
        Task { [api] in try? await api.discardRecording(draftID) }
    }
}

private struct HostedShareView: View {
    @ObservedObject var model: HostedShareModel
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Group {
                switch model.step {
                case .loading:
                    if model.busy { ProgressView("Loading Workspace…") }
                case .signIn:
                    if model.signInMethods?.google == true {
                        Text("Sign in to upload this recording and copy a viewing link.")
                        if model.signInMethods?.emailCode == true {
                            Button("Use an Email Code", action: model.changeEmail)
                                .disabled(model.busy)
                        }
                    } else {
                        Text("Hosted sign-in is currently unavailable. Try again later.")
                    }
                case .browser:
                    ProgressView("Waiting for Browser Sign In…")
                    LabeledContent("Connection Code", value: model.browserCode)
                        .monospacedDigit()
                        .textSelection(.enabled)
                    Text("Match this code in your browser before connecting.")
                        .foregroundStyle(.secondary)
                case .email:
                    TextField("Email", text: $model.email)
                        .textContentType(.emailAddress)
                        .disabled(model.busy)
                case .code:
                    SecureField("Sign-In Code", text: $model.code)
                        .textContentType(.oneTimeCode)
                        .disabled(model.busy)
                    Button("Change Email", action: model.changeEmail)
                        .disabled(model.busy)
                case .workspace:
                    shareDetails
                case .uploading:
                    ProgressView(model.progress < 1 ? "Uploading video…" : "Creating viewing link…",
                                 value: model.progress, total: 1)
                    Text(model.title).lineLimit(2).foregroundStyle(.secondary)
                case .shared:
                    Text(model.title).lineLimit(2)
                    Text(model.copied ? "Link Copied" : "Viewing Link")
                        .font(ArrowclipTheme.display(18))
                    if let link = model.link {
                        Text(link.absoluteString)
                            .font(.callout.monospaced())
                            .lineLimit(2)
                            .textSelection(.enabled)
                    }
                }
            }
            if let error = model.error {
                Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button(model.step == .shared ? "Done" : "Cancel", action: close)
                    .keyboardShortcut(.cancelAction)
                primaryButton.buttonStyle(ArrowclipActionStyle())
            }
        }
        .font(ArrowclipTheme.body(14))
        .foregroundStyle(ArrowclipTheme.ink)
        .padding(24)
        .frame(minWidth: 400, minHeight: 240)
    }

    private var shareDetails: some View {
        Group {
            HStack {
                Text(model.account?.email ?? "").lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Sign Out", action: model.signOut)
            }
            .disabled(model.draft != nil)
            if model.uploaded {
                Text(model.title).lineLimit(1)
            } else {
                TextField("Recording Title", text: $model.title).disabled(model.draft != nil)
            }
            if model.workspaces.isEmpty {
                TextField("New Workspace Name", text: $model.workspaceName)
            } else if model.workspaces.count == 1, let workspace = model.workspaces.first {
                LabeledContent("Workspace", value: workspace.name)
            } else {
                ScrollView {
                    Picker("Workspace", selection: $model.selectedWorkspace) {
                        ForEach(model.workspaces) { workspace in
                            Text(workspace.paused ? "\(workspace.name) (Paused)" : workspace.name).tag(Optional(workspace.id))
                        }
                    }
                    .pickerStyle(.radioGroup)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 100)
                .disabled(model.draft != nil)
            }
            if let workspace = model.workspace, workspace.paused {
                HStack {
                    if let url = workspace.billingURL {
                        Text("Sharing paused")
                        Link("Open Billing", destination: url)
                    } else {
                        Text("Ask the workspace owner to resume sharing.")
                    }
                    Spacer()
                    Button("Refresh", action: model.loadWorkspaces)
                }
            } else {
                Text("Anyone with the viewing link can watch this video.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .disabled(model.busy)
    }

    @ViewBuilder
    private var primaryButton: some View {
        switch model.step {
        case .signIn:
            if model.signInMethods?.google == true {
                Button("Sign In with Google", action: model.openBrowserSignIn)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.busy)
            } else {
                Button("Retry", action: model.loadWorkspaces)
                    .disabled(model.busy)
            }
        case .email:
            Button("Email Sign-In Code", action: model.sendCode)
                .keyboardShortcut(.defaultAction)
                .disabled(model.busy || !model.email.contains("@"))
        case .code:
            Button("Sign In", action: model.signIn)
                .keyboardShortcut(.defaultAction)
                .disabled(model.busy || !model.canSignIn)
        case .workspace:
            Button(model.actionTitle, action: model.upload)
                .keyboardShortcut(.defaultAction)
                .disabled(model.busy || !model.canUpload)
        case .shared:
            Button("Copy Link", action: model.upload)
                .keyboardShortcut(.defaultAction)
        case .loading:
            if model.error != nil {
                Button("Retry", action: model.loadWorkspaces)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.busy)
            }
        case .browser, .uploading:
            EmptyView()
        }
    }
}
