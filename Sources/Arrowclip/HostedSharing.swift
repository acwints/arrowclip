import ArrowclipCore
import Foundation

/// Hands out a viewing link right away and uploads the video behind it. Unfinished uploads resume at launch.
@MainActor
final class HostedSharing: ObservableObject {
    struct Clip {
        let folder: URL
        let file: URL
        let title: String
        let duration: Double
    }

    /// Kept beside the recording. Holds the server's ID, never the viewing link.
    struct Receipt: Codable, Equatable {
        let id: UUID
        let user: String
        let workspace: UUID
        let byteCount: Int
        let modifiedAt: Date
        let title: String
        var linked = false
        var uploaded = false

        func matches(user: String, workspace: UUID, file: VideoFile) -> Bool {
            self.user == user && self.workspace == workspace && byteCount == file.byteCount && modifiedAt == file.modifiedAt
        }
    }

    struct VideoFile: Equatable {
        let byteCount: Int
        let modifiedAt: Date

        init(_ url: URL) throws {
            var url = url
            url.removeAllCachedResourceValues()
            guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
                  let size = values.fileSize, size > 0, let date = values.contentModificationDate else {
                throw HostedShareFailure(message: "The local recording is missing.")
            }
            guard size <= HostedShareAPI.maxVideoBytes else {
                throw HostedShareFailure(message: "This recording is over the 1 GB upload limit.")
            }
            byteCount = size
            modifiedAt = date
        }
    }

    enum LinkError: Error {
        /// Needs sign-in, a workspace or billing.
        case setup
        /// The link was turned off or expired, so only make another when asked.
        case revoked
    }

    nonisolated static let receiptsName = "links.json"

    /// Upload progress by recording folder name.
    @Published private(set) var progress: [String: Double] = [:]
    var onMessage: ((String) -> Void)?
    /// An upload is starting, so the app can ask the system for time to finish it.
    var onUpload: (() -> Void)?
    /// Every recording folder, to find unfinished uploads.
    var folders: () -> [URL] = { [] }

    let api: HostedShareAPI
    private let defaults: UserDefaults
    private let retryDelay: Double
    private var uploads: [UUID: (folder: URL, task: Task<Void, Never>)] = [:]
    private var linking: [String: Task<URL, Error>] = [:]

    init(api: HostedShareAPI = HostedShareAPI(), defaults: UserDefaults = .standard, retryDelay: Double = 2) {
        self.api = api
        self.defaults = defaults
        self.retryDelay = retryDelay
    }

    var isUploading: Bool { !uploads.isEmpty }
    var uploadingFolders: [URL] { uploads.values.map(\.folder) }
    var overallProgress: Double? {
        progress.isEmpty ? nil : progress.values.reduce(0, +) / Double(progress.count)
    }

    // MARK: - Account

    var account: String? {
        get { defaults.string(forKey: "hostedAccount") }
        set { defaults.set(newValue, forKey: "hostedAccount") }
    }

    func workspace(for user: String) -> UUID? {
        defaults.string(forKey: "lastHostedWorkspace.\(user)").flatMap(UUID.init(uuidString:))
    }

    func select(_ workspace: UUID?, for user: String) {
        account = user
        defaults.set(workspace?.uuidString, forKey: "lastHostedWorkspace.\(user)")
        resumeUploads()
    }

    func signOut() async {
        for (_, upload) in uploads { upload.task.cancel() }
        account = nil
        await api.signOut()
    }

    /// The saved account and workspace, or the best available after signing in.
    private func destination(refresh: Bool) async throws -> (user: String, workspace: UUID) {
        if !refresh, let account, let workspace = workspace(for: account) { return (account, workspace) }
        let user = try await api.account().id
        var workspaces = try await api.workspaces()
        if workspaces.isEmpty { workspaces = [try await api.createWorkspace(name: nil)] }
        guard let id = HostedWorkspace.preferred(workspaces, previous: workspace(for: user)),
              workspaces.first(where: { $0.id == id })?.paused == false else { throw LinkError.setup }
        select(id, for: user)
        return (user, id)
    }

    // MARK: - Links

    /// Returns as soon as the link exists; the upload continues in the background.
    func link(for clip: Clip, replacingRevoked: Bool = false) async throws -> URL {
        let key = clip.folder.lastPathComponent
        if let current = linking[key] { return try await current.value }
        let task = Task { try await makeLink(for: clip, replacingRevoked: replacingRevoked) }
        linking[key] = task
        defer { linking[key] = nil }
        do {
            return try await task.value
        } catch let failure as HostedShareFailure where failure.status == 401 {
            account = nil
            throw LinkError.setup
        } catch let failure as HostedShareFailure where failure.status == 402 {
            throw LinkError.setup
        }
    }

    private func makeLink(for clip: Clip, replacingRevoked: Bool) async throws -> URL {
        let file = try VideoFile(clip.file)
        let saved = try await destination(refresh: false)
        if let receipt = Self.receipts(in: clip.folder).last(where: {
            $0.matches(user: saved.user, workspace: saved.workspace, file: file)
        }) {
            do {
                let url = try await api.shareLink(receipt.id, existingOnly: receipt.linked && !replacingRevoked)
                update(receipt, in: clip.folder) { $0.linked = true }
                if !receipt.uploaded { startUpload(receipt, in: clip.folder) }
                return url
            } catch let failure as HostedShareFailure where failure.status == 409 && receipt.linked && !replacingRevoked {
                throw LinkError.revoked
            } catch let failure as HostedShareFailure where failure.status == 404 || failure.status == 409 {
                forget(receipt, in: clip.folder)
            }
        }

        var target = saved
        let id: UUID
        do {
            id = try await create(clip, file: file, in: target.workspace)
        } catch let failure as HostedShareFailure where failure.status == 404 || failure.status == 402 {
            // The saved workspace is gone or paused; another may still work.
            target = try await destination(refresh: true)
            id = try await create(clip, file: file, in: target.workspace)
        }
        let receipt = Receipt(id: id, user: target.user, workspace: target.workspace, byteCount: file.byteCount,
                              modifiedAt: file.modifiedAt, title: clip.title)
        do {
            // Editing replaces the file, so upload from a second name for the version being shared.
            let snapshot = Self.snapshot(receipt, in: clip.folder)
            do { try FileManager.default.linkItem(at: clip.file, to: snapshot) }
            catch { try FileManager.default.copyItem(at: clip.file, to: snapshot) }
            guard try VideoFile(snapshot).byteCount == file.byteCount else {
                throw HostedShareFailure(message: "The recording changed. Copy the link again.")
            }
            try Self.write(Self.receipts(in: clip.folder) + [receipt], in: clip.folder)
        } catch {
            forget(receipt, in: clip.folder)
            Task { [api] in try? await api.discardRecording(id) }
            throw error
        }
        defer { startUpload(receipt, in: clip.folder) }
        let url = try await api.shareLink(id, existingOnly: false)
        update(receipt, in: clip.folder) { $0.linked = true }
        return url
    }

    private func create(_ clip: Clip, file: VideoFile, in workspace: UUID) async throws -> UUID {
        try await api.createRecording(in: workspace, title: String(clip.title.prefix(200)),
                                      byteCount: file.byteCount, duration: clip.duration)
    }

    // MARK: - Uploads

    func resumeUploads() {
        guard let account else { return }
        for folder in folders() {
            for receipt in Self.receipts(in: folder) where !receipt.uploaded && receipt.user == account {
                startUpload(receipt, in: folder)
            }
        }
    }

    private func startUpload(_ receipt: Receipt, in folder: URL) {
        guard uploads[receipt.id] == nil else { return }
        let key = folder.lastPathComponent
        if progress[key] == nil { progress[key] = 0 }
        let task = Task {
            let activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,
                                                                 reason: "Uploading a shared recording")
            defer {
                ProcessInfo.processInfo.endActivity(activity)
                uploads[receipt.id] = nil
                if !uploads.values.contains(where: { $0.folder.lastPathComponent == key }) { progress[key] = nil }
            }
            await upload(receipt, in: folder)
        }
        uploads[receipt.id] = (folder, task)
        onUpload?()
    }

    private func upload(_ receipt: Receipt, in folder: URL) async {
        let file = Self.snapshot(receipt, in: folder)
        let key = folder.lastPathComponent
        var failures = 0
        var conflicts = 0
        if let poster = await HostedVideoPreview.poster(for: file) { try? await api.uploadPoster(receipt.id, bytes: poster) }
        while !Task.isCancelled {
            do {
                guard FileManager.default.fileExists(atPath: file.path) else {
                    return abandon(receipt, in: folder, "Couldn’t finish uploading “\(receipt.title)”. Copy a new link.")
                }
                try await api.uploadRecording(receipt.id, file: file, byteCount: receipt.byteCount) { [weak self] value in
                    await self?.setProgress(value, for: key)
                }
                try await api.finishRecording(receipt.id)
                update(receipt, in: folder) { $0.uploaded = true }
                try? FileManager.default.removeItem(at: file)
                return
            } catch let failure as HostedShareFailure where failure.status == 404 {
                return abandon(receipt, in: folder, "“\(receipt.title)” was deleted from your workspace, so its link won’t work.")
            } catch let failure as HostedShareFailure where failure.status == 401 || failure.status == 402 {
                if failure.status == 401 { account = nil }
                onMessage?(failure.status == 401 ? "Upload paused — copy the link again to sign in" : "Upload paused — check your workspace billing")
                return
            } catch let failure as HostedShareFailure where (400..<500).contains(failure.status ?? 0) && ![408, 429].contains(failure.status) {
                // A conflict can be a stale list of parts, so ask again before giving up.
                conflicts += 1
                if conflicts == 3 {
                    Task { [api] in try? await api.discardRecording(receipt.id) }
                    return abandon(receipt, in: folder, "Couldn’t finish uploading “\(receipt.title)”. Copy a new link.")
                }
            } catch {
                Log.write("share: upload interrupted: \(error)")
            }
            failures += 1
            if failures == 3 { onMessage?("Upload interrupted — it will keep trying") }
            try? await Task.sleep(for: .seconds(min(60, retryDelay * pow(2, Double(min(failures, 6) - 1)))))
        }
    }

    private func setProgress(_ value: Double, for key: String) {
        if progress[key] != nil { progress[key] = value }
    }

    private func abandon(_ receipt: Receipt, in folder: URL, _ message: String) {
        forget(receipt, in: folder)
        onMessage?(message)
    }

    // MARK: - Files

    static func snapshot(_ receipt: Receipt, in folder: URL) -> URL {
        folder.appendingPathComponent(".upload-\(receipt.id.uuidString.lowercased()).mp4")
    }

    nonisolated static func receipts(in folder: URL) -> [Receipt] {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent(receiptsName)) else { return [] }
        return (try? JSONDecoder().decode([Receipt].self, from: data)) ?? []
    }

    static func write(_ receipts: [Receipt], in folder: URL) throws {
        try JSONEncoder().encode(receipts).write(to: folder.appendingPathComponent(receiptsName), options: .atomic)
    }

    private func update(_ receipt: Receipt, in folder: URL, _ change: (inout Receipt) -> Void) {
        var receipts = Self.receipts(in: folder)
        guard let index = receipts.firstIndex(where: { $0.id == receipt.id }) else { return }
        change(&receipts[index])
        try? Self.write(receipts, in: folder)
    }

    /// Stops this recording's uploads. With `deletingHosted`, its uploaded copies and their links go too.
    func remove(_ folder: URL, deletingHosted: Bool) async throws {
        for receipt in Self.receipts(in: folder) {
            if deletingHosted, receipt.user == account {
                do { try await api.discardRecording(receipt.id) } catch let failure as HostedShareFailure where failure.status == 404 {}
            }
            forget(receipt, in: folder)
        }
    }

    /// After the account is deleted, nothing it uploaded exists any more.
    func forgetAccount() {
        for folder in folders() {
            for receipt in Self.receipts(in: folder) where receipt.user == account { forget(receipt, in: folder) }
        }
        account = nil
    }

    private func forget(_ receipt: Receipt, in folder: URL) {
        uploads[receipt.id]?.task.cancel()
        try? FileManager.default.removeItem(at: Self.snapshot(receipt, in: folder))
        try? Self.write(Self.receipts(in: folder).filter { $0.id != receipt.id }, in: folder)
    }
}
