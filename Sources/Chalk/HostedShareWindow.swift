import AppKit
import SwiftUI

@MainActor
final class HostedShareWindow: NSObject, NSWindowDelegate {
    private let sharing: HostedSharing
    private var window: NSWindow?
    private var model: HostedShareModel?

    init(sharing: HostedSharing) { self.sharing = sharing }

    /// Signs in and picks a workspace. `copyLink` runs once sharing is ready; without it this only manages the account.
    func show(copyLink: (() -> Void)? = nil) {
        if window == nil {
            let model = HostedShareModel(sharing: sharing, copyLink: copyLink) { [weak self] in self?.window?.close() }
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 440, height: 280),
                styleMask: [.titled, .closable], backing: .buffered, defer: false
            )
            window.title = "Sharing"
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
        } else if let copyLink {
            model?.copyLink = copyLink
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    // Keep a sign-in going without capturing its window.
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

@MainActor
private final class HostedShareModel: ObservableObject {
    enum Step { case loading, signIn, browser, email, code, workspace }

    @Published private(set) var step: Step = .loading
    @Published private(set) var busy = false
    @Published private(set) var error: String?
    @Published private(set) var workspaces: [HostedWorkspace] = []
    @Published private(set) var account: HostedUser?
    @Published private(set) var signInMethods: HostedSignInMethods?
    @Published private(set) var browserCode = ""
    @Published var email = ""
    @Published var code = ""
    @Published var selectedWorkspace: UUID?
    @Published var copyLink: (() -> Void)?
    var backgrounded = false

    var workspace: HostedWorkspace? { workspaces.first { $0.id == selectedWorkspace } }

    private let sharing: HostedSharing
    private var api: HostedShareAPI { sharing.api }
    private let close: () -> Void
    private var task: Task<Void, Never>?
    private var dismissed = false

    init(sharing: HostedSharing, copyLink: (() -> Void)?, close: @escaping () -> Void) {
        self.sharing = sharing
        self.copyLink = copyLink
        self.close = close
    }

    func loadWorkspaces() {
        run { try await self.refreshWorkspaces() }
    }

    func signOut() {
        run {
            self.step = .loading
            self.clearAccount()
            await self.sharing.signOut()
            try await self.refreshWorkspaces()
        }
    }

    private func clearAccount() {
        account = nil
        selectedWorkspace = nil
        workspaces = []
        email = ""
        code = ""
    }

    /// Save the choice, then copy the link that was asked for.
    func finish() {
        guard let account, let workspace, !workspace.paused else { return }
        sharing.select(workspace.id, for: account.id)
        let copyLink = copyLink
        close()
        copyLink?()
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
                try await self.refreshWorkspaces(afterSignIn: true)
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
            try await self.refreshWorkspaces(afterSignIn: true)
        }
    }

    func changeEmail() {
        code = ""
        error = nil
        step = .email
    }

    private func refreshWorkspaces(afterSignIn: Bool = false) async throws {
        step = .loading
        do {
            let user = try await api.account()
            var listed = try await api.workspaces()
            if listed.isEmpty { listed = [try await api.createWorkspace(name: nil)] }
            try Task.checkCancellation()
            workspaces = listed
            account = user
            if workspace == nil {
                selectedWorkspace = HostedWorkspace.preferred(listed, previous: sharing.workspace(for: user.id))
            }
            step = .workspace
            // Someone who just signed in to copy a link has nothing left to decide.
            if afterSignIn, copyLink != nil, listed.count == 1 { finish() }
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

    func dismiss() {
        dismissed = true
        task?.cancel()
    }

    private func run(_ operation: @escaping @MainActor () async throws -> Void) {
        guard task == nil else { return }
        busy = true
        error = nil
        task = Task {
            defer {
                busy = false
                task = nil
            }
            do {
                try await operation()
            } catch let failure {
                guard !dismissed else { return }
                error = (failure as? HostedShareFailure)?.message ?? "Could not connect to Arrowclip. Try again."
            }
        }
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
                        Text(model.copyLink == nil ? "Sign in to share recordings with a link."
                             : "Sign in once to share recordings with a link. Anyone with a link can watch its video.")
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
                }
            }
            if let error = model.error {
                Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button("Cancel", action: close)
                    .keyboardShortcut(.cancelAction)
                primaryButton.buttonStyle(ArrowclipActionStyle())
            }
        }
        .font(ArrowclipTheme.body(14))
        .foregroundStyle(ArrowclipTheme.ink)
        .padding(24)
        .frame(minWidth: 400, minHeight: 200)
    }

    private var shareDetails: some View {
        Group {
            HStack {
                Text(model.account?.email ?? "").lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("Sign Out", action: model.signOut)
            }
            if model.workspaces.count == 1, let workspace = model.workspaces.first {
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
                Text("Anyone with a link can watch its video.")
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
            Button(model.copyLink == nil ? "Save" : "Copy Link", action: model.finish)
                .keyboardShortcut(.defaultAction)
                .disabled(model.busy || model.workspace?.paused != false)
        case .loading:
            if model.error != nil {
                Button("Retry", action: model.loadWorkspaces)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.busy)
            }
        case .browser:
            EmptyView()
        }
    }
}
