import Foundation
import XCTest
@testable import Arrowclip

/// Shares a real video through the local hosted stack. Set ARROWCLIP_LOCAL_VIDEO to an MP4 to run it.
@MainActor
final class LiveSharingTests: XCTestCase {
    private let origin = URL(string: "http://127.0.0.1:5173")!

    func testLinkWorksBeforeTheUploadAndSurvivesEditsAndRestarts() async throws {
        guard let path = ProcessInfo.processInfo.environment["ARROWCLIP_LOCAL_VIDEO"] else {
            throw XCTSkip("Set ARROWCLIP_LOCAL_VIDEO to share a video locally")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let suite = "arrowclip-live-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let video = folder.appendingPathComponent("arrowclip.mp4")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: video)
        let original = try Data(contentsOf: video)
        let clip = HostedSharing.Clip(folder: folder, file: video, title: "Live sharing", duration: 1)

        let api = HostedShareAPI(origin: origin)
        let sharing = HostedSharing(api: api, defaults: defaults, retryDelay: 0.1)
        sharing.folders = { [folder] }

        do {
            _ = try await sharing.link(for: clip)
            XCTFail("Shared without an account")
        } catch HostedSharing.LinkError.setup {}
        try await signIn(api)

        // The link exists before the upload, and replacing the file doesn't change what was shared.
        let clock = ContinuousClock()
        let start = clock.now
        let link = try await sharing.link(for: clip)
        print("LIVE link took \(clock.now - start)")
        XCTAssertTrue(sharing.isUploading)
        let early = try await view(link)
        XCTAssertEqual(early["uploading"] as? Bool, true)
        let edited = original + Data(count: 8)
        try edited.write(to: video, options: .atomic)
        try await finish(sharing)
        let first = try await download(link)
        XCTAssertEqual(first, original)

        // The edited file gets its own link, and copying it again returns the same one.
        let second = try await sharing.link(for: clip)
        XCTAssertNotEqual(second, link)
        try await finish(sharing)
        let again = try await sharing.link(for: clip)
        XCTAssertEqual(again, second)
        XCTAssertFalse(sharing.isUploading)
        let changed = try await download(second)
        XCTAssertEqual(changed, edited)
        XCTAssertEqual(HostedSharing.receipts(in: folder).map(\.uploaded), [true, true])

        // An upload left behind by a quit resumes with only its receipt and snapshot.
        let user = try XCTUnwrap(sharing.account)
        let workspace = try XCTUnwrap(sharing.workspace(for: user))
        let file = try HostedSharing.VideoFile(video)
        let id = try await api.createRecording(in: workspace, title: "Resumed", byteCount: file.byteCount, duration: 1)
        let resumed = try await api.shareLink(id, existingOnly: false)
        var receipt = HostedSharing.Receipt(id: id, user: user, workspace: workspace, byteCount: file.byteCount,
                                            modifiedAt: file.modifiedAt, title: "Resumed")
        receipt.linked = true
        try FileManager.default.linkItem(at: video, to: HostedSharing.snapshot(receipt, in: folder))
        try HostedSharing.write([receipt], in: folder)
        let relaunched = HostedSharing(api: api, defaults: defaults, retryDelay: 0.1)
        relaunched.folders = { [folder] }
        relaunched.resumeUploads()
        XCTAssertTrue(relaunched.isUploading)
        try await finish(relaunched)
        let resumedVideo = try await download(resumed)
        XCTAssertEqual(resumedVideo, edited)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasPrefix(".upload") }
        XCTAssertEqual(leftovers, [])

        // A deleted recording gets a new link instead of an error.
        try await api.discardRecording(id)
        let replacement = try await relaunched.link(for: clip)
        XCTAssertNotEqual(replacement, resumed)
        try await finish(relaunched)
    }

    private func finish(_ sharing: HostedSharing) async throws {
        for _ in 0..<300 where sharing.isUploading { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertFalse(sharing.isUploading, "The upload did not finish")
    }

    private func signIn(_ api: HostedShareAPI) async throws {
        let email = "mac-\(UUID().uuidString.lowercased())@example.test"
        try await api.sendCode(email: email)
        for _ in 0..<50 {
            var search = URLComponents(string: "http://127.0.0.1:55434/api/v1/search")!
            search.queryItems = [URLQueryItem(name: "query", value: "to:\(email)")]
            let (data, _) = try await URLSession.shared.data(from: search.url!)
            let messages = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["messages"] as? [[String: Any]]
            if let id = messages?.first?["ID"] as? String {
                let (body, _) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:55434/api/v1/message/\(id)")!)
                let text = (try JSONSerialization.jsonObject(with: body) as? [String: Any])?["Text"] as? String ?? ""
                let code = try XCTUnwrap(text.range(of: "\\b\\d{6}\\b", options: .regularExpression))
                return try await api.signIn(email: email, code: String(text[code]))
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("No sign-in email arrived")
    }

    private func view(_ link: URL) async throws -> [String: Any] {
        var request = URLRequest(url: origin.appendingPathComponent("api/view-recording"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(origin.absoluteString, forHTTPHeaderField: "Origin")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["token": link.lastPathComponent])
        let (data, _) = try await URLSession.shared.data(for: request)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func download(_ link: URL) async throws -> Data {
        let shared = try await view(link)
        let url = try XCTUnwrap((shared["videoUrl"] as? String).flatMap(URL.init(string:)))
        return try await URLSession.shared.data(from: url).0
    }
}
