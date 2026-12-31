import AuthenticationServices
import BackgroundTasks
import CryptoKit
import Observation
import OSLog
import SwiftUI

/// The shared sharing code logs through this name on the Mac too.
enum Log {
    private static let logger = Logger(subsystem: "com.winteradvisory.arrowclip", category: "app")
    static func write(_ message: String) { logger.notice("\(message, privacy: .private)") }
}

extension HostedShareAPI {
    private struct Session: Decodable { let token: String }

    func signInWithApple(identityToken: String, code: String, nonce: String, name: PersonNameComponents?) async throws {
        var body = ["identityToken": identityToken, "authorizationCode": code, "nonce": nonce]
        body["givenName"] = name?.givenName
        body["familyName"] = name?.familyName
        setToken(try decode(Session.self, from: await request("phone/apple", method: "POST", body: body)).token)
    }

    func finishGoogle(code: String, verifier: String) async throws {
        let data = try await request("phone/session", method: "POST", body: ["code": code, "verifier": verifier])
        setToken(try decode(Session.self, from: data).token)
    }

    /// How many times other people played a shared video. Nil while it uploads.
    func views(_ id: UUID) async throws -> Int? {
        struct Recording: Decodable { let viewCount: Int? }
        let data = try await request("view-recording", method: "POST", body: ["recordingId": id.uuidString.lowercased()])
        return try decode(Recording.self, from: data).viewCount
    }

    func deleteAccount() async throws {
        _ = try await request("account", method: "DELETE")
        setToken(nil)
    }
}

/// One Google sign-in in the system browser. Only the app holding `verifier` can use the code that comes back.
struct GoogleSignIn {
    let verifier = SignInSecret.make()
    let state = SignInSecret.make()

    var url: URL {
        HostedShareAPI.origin.appendingPathComponent("api/phone/google").appending(queryItems: [
            URLQueryItem(name: "challenge", value: SignInSecret.challenge(verifier)), URLQueryItem(name: "state", value: state),
        ])
    }

    func code(from callback: URL) throws -> String {
        let values = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func value(_ name: String) -> String? { values.first { $0.name == name }?.value }
        guard callback.scheme == "arrowclip", callback.host == "auth", value("state") == state else {
            throw HostedShareFailure(message: "Sign-in could not be verified. Try again.")
        }
        guard let code = value("code") else {
            throw HostedShareFailure(message: value("error") == "google_email_verification_required"
                ? "Use a verified Gmail or Google Workspace account." : "Google sign-in did not finish. Try again.")
        }
        return code
    }
}

enum SignInSecret {
    static func make() -> String {
        base64URL(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
    }
    static func challenge(_ verifier: String) -> String { base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))) }
    static func hex(_ value: String) -> String { SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined() }
    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

/// Who is signed in. RootView shows WelcomeView until someone is.
@MainActor @Observable
final class Account {
    private(set) var email: String?
    private(set) var workspaces: [HostedWorkspace] = []
    private(set) var workspace: UUID?
    @ObservationIgnored let sharing: HostedSharing
    @ObservationIgnored private let defaults: UserDefaults

    init(sharing: HostedSharing, defaults: UserDefaults = .standard) {
        self.sharing = sharing
        self.defaults = defaults
        // The Keychain outlives a deleted app. A new install starts signed out.
        if !defaults.bool(forKey: "installed") {
            HostedSession.save(nil)
            defaults.set(true, forKey: "installed")
        }
        email = sharing.account == nil ? nil : defaults.string(forKey: "hostedEmail")
    }

    var isSignedIn: Bool { email != nil }
    /// People who would lose a workspace if this account were deleted.
    var teammates: Int { workspaces.filter { $0.role == "owner" }.reduce(0) { $0 + max(0, ($1.memberCount ?? 1) - 1) } }

    func signInWithApple(_ authorization: ASAuthorization, nonce: String) async throws {
        guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
              let token = credential.identityToken.flatMap({ String(data: $0, encoding: .utf8) }),
              let code = credential.authorizationCode.flatMap({ String(data: $0, encoding: .utf8) }) else {
            throw HostedShareFailure(message: "Apple did not return your sign-in details. Try again.")
        }
        try await sharing.api.signInWithApple(identityToken: token, code: code, nonce: nonce, name: credential.fullName)
        defaults.set(credential.user, forKey: "appleUser")
        try await refresh()
    }

    func signInWithGoogle(_ session: WebAuthenticationSession) async throws {
        let signIn = GoogleSignIn()
        let callback = try await session.authenticate(using: signIn.url, callback: .customScheme("arrowclip"), additionalHeaderFields: [:])
        try await sharing.api.finishGoogle(code: signIn.code(from: callback), verifier: signIn.verifier)
        defaults.removeObject(forKey: "appleUser")
        try await refresh()
    }

    /// Reads the account and picks a workspace, making the first one for a new account.
    func refresh() async throws {
        do {
            let user = try await sharing.api.account()
            var list = try await sharing.api.workspaces()
            if list.isEmpty { list = [try await sharing.api.createWorkspace(name: nil)] }
            workspaces = list
            workspace = HostedWorkspace.preferred(list, previous: sharing.workspace(for: user.id))
            sharing.select(workspace, for: user.id)
            defaults.set(user.email, forKey: "hostedEmail")
            email = user.email
        } catch let failure as HostedShareFailure where failure.status == 401 {
            clear()
            throw failure
        }
    }

    func choose(_ id: UUID) {
        guard let user = sharing.account else { return }
        workspace = id
        sharing.select(id, for: user)
    }

    /// The server ended this session.
    func expired() { clear() }

    func signOut() async {
        clear()
        await sharing.signOut()
    }

    func delete() async throws {
        try await sharing.api.deleteAccount()
        sharing.forgetAccount()
        clear()
    }

    /// Someone can turn off Sign in with Apple for this app in Settings.
    func checkApple() async {
        guard isSignedIn, let user = defaults.string(forKey: "appleUser"),
              let state = try? await ASAuthorizationAppleIDProvider().credentialState(forUserID: user), state == .revoked else { return }
        await signOut()
    }

    private func clear() {
        for key in ["hostedEmail", "appleUser"] { defaults.removeObject(forKey: key) }
        email = nil
        workspaces = []
        workspace = nil
    }
}

/// Keeps uploads running after the person leaves the app, with progress shown by the system.
@MainActor
final class BackgroundUploads {
    private static let identifier = "com.winteradvisory.arrowclip.upload"
    private let sharing: HostedSharing
    private var isRequested = false
    private var assertion = UIBackgroundTaskIdentifier.invalid

    init(_ sharing: HostedSharing) {
        self.sharing = sharing
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.identifier, using: .main) { [weak self] task in
            MainActor.assumeIsolated {
                guard let self, let task = task as? BGContinuedProcessingTask else { return task.setTaskCompleted(success: false) }
                self.follow(task)
            }
        }
        sharing.onUpload = { [weak self] in self?.begin() }
    }

    private func begin() {
        if assertion == .invalid {
            // Covers a short upload, and iPhones where the longer task is refused.
            assertion = UIApplication.shared.beginBackgroundTask { [weak self] in self?.endAssertion() }
            Task {
                while sharing.isUploading { try? await Task.sleep(for: .seconds(1)) }
                endAssertion()
            }
        }
        guard !isRequested, UIApplication.shared.applicationState == .active else { return }
        let request = BGContinuedProcessingTaskRequest(identifier: Self.identifier, title: "Uploading Video", subtitle: "Shared Link")
        request.strategy = .fail
        do {
            try BGTaskScheduler.shared.submit(request)
            isRequested = true
        } catch { Log.write("share: no background upload time: \(error)") }
    }

    private func follow(_ task: BGContinuedProcessingTask) {
        var isExpired = false
        task.expirationHandler = { DispatchQueue.main.async { isExpired = true } }
        task.progress.totalUnitCount = 1000
        Task {
            while sharing.isUploading, !isExpired {
                task.progress.completedUnitCount = max(task.progress.completedUnitCount, Int64((sharing.overallProgress ?? 0) * 990))
                try? await Task.sleep(for: .milliseconds(500))
            }
            if !isExpired { task.progress.completedUnitCount = 1000 }
            task.setTaskCompleted(success: !isExpired)
            isRequested = false
        }
    }

    private func endAssertion() {
        guard assertion != .invalid else { return }
        UIApplication.shared.endBackgroundTask(assertion)
        assertion = .invalid
    }
}
