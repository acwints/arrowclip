import Foundation

struct HostedWorkspace: Decodable, Identifiable, Sendable {
    let id: UUID
    let name: String
    let role: String
    let access: String
    var memberCount: Int? = nil

    private enum CodingKeys: String, CodingKey {
        case id, name, role, access
        case memberCount = "member_count"
    }

    var paused: Bool { access == "paused" }
    var billingURL: URL? {
        guard role == "owner" else { return nil }
        return URL(string: "/app/?workspace=\(id.uuidString.lowercased())&view=billing", relativeTo: HostedShareAPI.origin)?.absoluteURL
    }

    static func preferred(_ list: [Self], previous: UUID?) -> UUID? {
        let usable = list.filter { !$0.paused }
        return usable.first { $0.id == previous }?.id
            ?? usable.first { $0.access == "active" }?.id
            ?? usable.first?.id ?? list.first?.id
    }
}

struct HostedUser: Decodable, Sendable {
    let id: String
    let email: String
}

struct HostedShareFailure: LocalizedError {
    var status: Int? = nil
    var code: String? = nil
    let message: String
    var errorDescription: String? { message }
}

struct HostedSignInMethods: Decodable, Sendable {
    let google: Bool
    let emailCode: Bool
}

struct HostedBrowserSignIn: Decodable, Sendable {
    let deviceCode: String
    let userCode: String
    let verificationUriComplete: URL
    let expiresIn: Int
    let interval: Int

    private enum CodingKeys: String, CodingKey {
        case deviceCode = "device_code"
        case userCode = "user_code"
        case verificationUriComplete = "verification_uri_complete"
        case expiresIn = "expires_in"
        case interval
    }

    func browserURL(for origin: URL) throws -> URL {
        guard let url = URLComponents(url: verificationUriComplete, resolvingAgainstBaseURL: false),
              url.scheme == origin.scheme, url.host == origin.host, url.port == origin.port,
              url.user == nil, url.password == nil, url.path == "/app/", url.fragment == nil,
              url.queryItems == [URLQueryItem(name: "user_code", value: userCode)] else {
            throw HostedShareFailure(message: "Arrowclip returned an invalid sign-in link. Try again.")
        }
        return verificationUriComplete
    }
}

actor HostedShareAPI {
    static let origin = URL(string: "https://arrowclip.com")!
    static let maxVideoBytes = 1024 * 1024 * 1024

    private let origin: URL
    private let api: URLSession
    private let storage: URLSession
    private lazy var sessionToken: String? = origin == Self.origin ? HostedSession.read() : nil

    func setToken(_ token: String?) {
        sessionToken = token
        if origin == Self.origin { HostedSession.save(token) }
    }

    func signOut() async {
        // Forget the local session even if the remote session has expired or the Mac is offline.
        let token = sessionToken
        setToken(nil)
        if let token {
            _ = try? await request("auth/sign-out", method: "POST", body: [:], revoking: token)
        }
    }

    func account() async throws -> HostedUser {
        struct Session: Decodable { let user: HostedUser }
        guard let sessionToken else { throw HostedShareFailure(status: 401, message: "Sign in to continue.") }
        let data = try await request("auth/get-session")
        guard let session = try decode(Session?.self, from: data) else {
            if self.sessionToken == sessionToken { setToken(nil) }
            throw HostedShareFailure(status: 401, message: "Sign in to continue.")
        }
        return session.user
    }

    init(origin: URL = HostedShareAPI.origin) {
        self.origin = origin
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForRequest = 30
        api = URLSession(configuration: configuration, delegate: StopRedirects(), delegateQueue: nil)

        let storageConfiguration = URLSessionConfiguration.ephemeral
        storageConfiguration.httpShouldSetCookies = false
        storageConfiguration.httpCookieStorage = nil
        storageConfiguration.urlCredentialStorage = nil
        storageConfiguration.timeoutIntervalForRequest = 120
        storage = URLSession(configuration: storageConfiguration, delegate: StopRedirects(), delegateQueue: nil)
    }

    func sendCode(email: String) async throws {
        _ = try await request("auth/email-otp/send-verification-otp", method: "POST",
                              body: ["email": email, "type": "sign-in"])
    }

    func signIn(email: String, code: String) async throws {
        _ = try await request("auth/sign-in/email-otp", method: "POST", body: ["email": email, "otp": code])
    }

    func signInMethods() async throws -> HostedSignInMethods {
        do {
            return try decode(HostedSignInMethods.self, from: await request("oauth/providers"))
        } catch let failure as HostedShareFailure where failure.status == 404 {
            return HostedSignInMethods(google: false, emailCode: true)
        }
    }

    func beginBrowserSignIn() async throws -> HostedBrowserSignIn {
        let data = try await request("auth/device/code", method: "POST", body: ["client_id": "arrowclip-mac"])
        let signIn = try decode(HostedBrowserSignIn.self, from: data)
        _ = try signIn.browserURL(for: origin)
        guard !signIn.deviceCode.isEmpty, !signIn.userCode.isEmpty,
              (1...900).contains(signIn.expiresIn), (1...60).contains(signIn.interval) else {
            throw HostedShareFailure(message: "Arrowclip returned invalid sign-in details. Try again.")
        }
        return signIn
    }

    func finishBrowserSignIn(_ signIn: HostedBrowserSignIn) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(signIn.expiresIn)
        var interval = signIn.interval
        while clock.now + .seconds(interval) < deadline {
            try await Task.sleep(for: .seconds(interval))
            do {
                let data = try await request("auth/device/token", method: "POST", body: [
                    "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
                    "device_code": signIn.deviceCode,
                    "client_id": "arrowclip-mac",
                ])
                let token = try decode(DeviceToken.self, from: data).accessToken
                guard !token.isEmpty else {
                    throw HostedShareFailure(message: "Arrowclip returned an invalid session. Sign in again.")
                }
                try Task.checkCancellation()
                setToken(token)
                return
            } catch let failure as HostedShareFailure {
                switch failure.code {
                case "authorization_pending": continue
                case "slow_down": interval += 5
                case "expired_token": throw HostedShareFailure(message: "This sign-in code expired. Start a new sign-in.")
                case "access_denied": throw HostedShareFailure(message: "The browser declined this sign-in. Try again.")
                default: throw failure
                }
            }
        }
        throw HostedShareFailure(message: "This sign-in code expired. Start a new sign-in.")
    }

    func workspaces() async throws -> [HostedWorkspace] {
        try decode([HostedWorkspace].self, from: await request("workspaces"))
    }

    /// Without a name, the server names it after the account.
    func createWorkspace(name: String?) async throws -> HostedWorkspace {
        let data = try await request("workspaces", method: "POST", body: name.map { ["name": $0] } ?? [:])
        return HostedWorkspace(id: try decode(UUID.self, from: data), name: name ?? "My Workspace", role: "owner", access: "trial")
    }

    func createRecording(in workspace: UUID, title: String, byteCount: Int, duration: Double?) async throws -> UUID {
        var body: [String: Any] = ["title": title, "contentType": "video/mp4", "byteSize": byteCount]
        body["durationSeconds"] = duration
        let data = try await request("workspaces/\(workspace.uuidString.lowercased())/recordings", method: "POST", body: body)
        return try decode(NewRecording.self, from: data).id
    }

    func uploadPoster(_ id: UUID, bytes: Data) async throws {
        struct Poster: Decodable { let url: URL }
        let data = try await request(recordingPath(id, action: "poster"), method: "POST", body: ["byteSize": bytes.count])
        let url = try decode(Poster.self, from: data).url
        guard url.scheme == "https", url.host != nil, url.user == nil, url.password == nil else { return }
        var put = URLRequest(url: url)
        put.httpMethod = "PUT"
        put.setValue(String(bytes.count), forHTTPHeaderField: "Content-Length")
        _ = try await storage.upload(for: put, from: bytes)
    }

    func uploadRecording(
        _ id: UUID, file: URL, byteCount: Int,
        progress: @Sendable (Double) async -> Void
    ) async throws {
        let data = try await request(recordingPath(id, action: "upload"), method: "POST", body: [:])
        let plan = try decode(UploadPlan.self, from: data)
        if plan.complete {
            await progress(1)
            return
        }

        let parts = try plan.missingParts(byteCount: byteCount, origin: origin)
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        var sent = byteCount - parts.reduce(0) { $0 + $1.count }
        await progress(Double(sent) / Double(byteCount))

        for part in parts {
            try Task.checkCancellation()
            try input.seek(toOffset: UInt64(part.offset))
            guard let bytes = try input.read(upToCount: part.count), bytes.count == part.count else {
                throw HostedShareFailure(message: "The local recording changed during upload. Choose the recording again.")
            }
            var request = URLRequest(url: part.url)
            request.httpMethod = "PUT"
            request.setValue(String(bytes.count), forHTTPHeaderField: "Content-Length")
            let (_, response) = try await storage.upload(for: request, from: bytes)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw HostedShareFailure(message: "A video part could not be uploaded. Try again to resume.")
            }
            sent += bytes.count
            await progress(Double(sent) / Double(byteCount))
        }
    }

    func finishRecording(_ id: UUID) async throws {
        _ = try await request(recordingPath(id, action: "finish"), method: "POST", body: [:])
    }

    func shareLink(_ id: UUID, existingOnly: Bool) async throws -> URL {
        let data = try await request(recordingPath(id, action: "share"), method: "POST", body: ["existingOnly": existingOnly])
        let token = try decode(String.self, from: data)
        guard token.utf8.count == 64,
              token.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              let url = URL(string: "v/\(token)", relativeTo: origin)?.absoluteURL else {
            throw HostedShareFailure(message: "Arrowclip returned an invalid viewing link. Try again.")
        }
        return url
    }

    func discardRecording(_ id: UUID) async throws {
        _ = try await request("recordings/\(id.uuidString.lowercased())", method: "DELETE")
    }

    private func recordingPath(_ id: UUID, action: String) -> String {
        "recordings/\(id.uuidString.lowercased())/\(action)"
    }

    func request(_ path: String, method: String = "GET", body: [String: Any]? = nil, revoking: String? = nil) async throws -> Data {
        try Task.checkCancellation()
        var request = URLRequest(url: origin.appendingPathComponent("api").appendingPathComponent(path))
        request.httpMethod = method
        request.setValue(origin.absoluteString, forHTTPHeaderField: "Origin")
        let token = revoking ?? sessionToken
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await api.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw HostedShareFailure(message: "Could not connect to Arrowclip. Try again.")
        }
        guard (200..<300).contains(http.statusCode) else {
            if http.statusCode == 401, let token, sessionToken == token { setToken(nil) }
            let detail = try? JSONDecoder().decode(ServerFailure.self, from: data)
            throw HostedShareFailure(
                status: http.statusCode,
                code: detail?.error,
                message: detail?.message ?? detail?.errorDescription ?? detail?.error
                    ?? "Arrowclip could not complete the request. Try again."
            )
        }
        if path == "auth/sign-in/email-otp" {
            try Task.checkCancellation()
            guard let cookie = http.value(forHTTPHeaderField: "Set-Cookie"),
                  let signed = Self.signedSession(cookie: cookie, origin: origin) else {
                throw HostedShareFailure(message: "Could not save the sign-in session. Sign in again.")
            }
            setToken(signed)
        }
        return data
    }

    static func signedSession(cookie: String, origin: URL) -> String? {
        let name = origin.scheme == "https" ? "__Secure-arrowclip.session_token" : "arrowclip.session_token"
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": cookie], for: origin)
        guard let value = cookies.first(where: { $0.name == name })?.value.removingPercentEncoding,
              value.split(separator: ".").count == 2, !value.contains(where: { $0.isWhitespace || $0.isNewline })
        else { return nil }
        return value
    }

    func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw HostedShareFailure(message: "Arrowclip returned an unexpected response. Try again.")
        }
    }

    private struct NewRecording: Decodable { let id: UUID }
    private struct DeviceToken: Decodable {
        let accessToken: String
        private enum CodingKeys: String, CodingKey { case accessToken = "access_token" }
    }
    private struct ServerFailure: Decodable {
        let message: String?
        let error: String?
        let errorDescription: String?
        private enum CodingKeys: String, CodingKey {
            case message, error
            case errorDescription = "error_description"
        }
    }
}

struct UploadPlan: Decodable {
    struct Part: Decodable {
        let number: Int
        let url: URL
    }

    struct Chunk {
        let url: URL
        let offset: Int
        let count: Int
    }

    let complete: Bool
    let partSize: Int
    let parts: [Part]

    func missingParts(byteCount: Int, origin: URL) throws -> [Chunk] {
        let invalid = HostedShareFailure(message: "Arrowclip returned invalid upload details. Try again.")
        guard (1...HostedShareAPI.maxVideoBytes).contains(byteCount), (1...16 * 1024 * 1024).contains(partSize),
              !parts.isEmpty, Set(parts.map(\.number)).count == parts.count else { throw invalid }
        let maxPartNumber = (byteCount - 1) / partSize + 1
        return try parts.map { part in
            // Only the local development origin may use unencrypted storage on loopback.
            let isLocal = origin.scheme == "http" && origin.host == "127.0.0.1"
                && part.url.scheme == "http" && part.url.host == "127.0.0.1"
            guard (1...maxPartNumber).contains(part.number),
                  part.url.user == nil, part.url.password == nil, part.url.host != nil,
                  (part.url.scheme == "https" || isLocal) else { throw invalid }
            let offset = (part.number - 1) * partSize
            return Chunk(url: part.url, offset: offset, count: min(partSize, byteCount - offset))
        }
    }
}

private final class StopRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
