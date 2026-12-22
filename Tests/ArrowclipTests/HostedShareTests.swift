import Foundation
import XCTest
@testable import Arrowclip

final class HostedShareTests: XCTestCase {
    private let objectURL = URL(string: "https://storage.example.test/video?partNumber=2")!

    func testResumeSendsOnlyMissingByteRanges() throws {
        let plan = UploadPlan(complete: false, partSize: 8, parts: [
            .init(number: 2, url: objectURL),
            .init(number: 3, url: objectURL),
        ])

        let chunks = try plan.missingParts(byteCount: 19, origin: HostedShareAPI.origin)

        XCTAssertEqual(chunks.map(\.offset), [8, 16])
        XCTAssertEqual(chunks.map(\.count), [8, 3])
    }

    func testRejectsDuplicateAndOutOfBoundsParts() {
        for numbers in [[2, 2], [0], [3], [Int.max]] {
            let plan = UploadPlan(complete: false, partSize: 8, parts: numbers.map {
                .init(number: $0, url: objectURL)
            })
            XCTAssertThrowsError(try plan.missingParts(byteCount: 16, origin: HostedShareAPI.origin))
        }
    }

    func testProductionRejectsInsecureStorageURL() {
        let url = URL(string: "http://storage.example.test/video")!
        let plan = UploadPlan(complete: false, partSize: 8, parts: [.init(number: 1, url: url)])

        XCTAssertThrowsError(try plan.missingParts(byteCount: 16, origin: HostedShareAPI.origin))
    }

    func testBrowserSignInOpensOnlyTheMatchingArrowclipConnection() throws {
        let origin = HostedShareAPI.origin
        let matchingURL = origin.appendingPathComponent("app/").absoluteString + "?user_code=ABCD-1234"
        for (url, valid) in [
            (matchingURL, true),
            ("https://other.example/app/?user_code=ABCD-1234", false),
            ("https://arrowclip.com/app/?user_code=ABCD-1234&returnTo=https://other.example", false),
            ("https://arrowclip.com/app/?user_code=OTHER", false),
        ] {
            let data = try JSONSerialization.data(withJSONObject: [
                "device_code": "secret", "user_code": "ABCD-1234", "verification_uri_complete": url,
                "expires_in": 600, "interval": 5,
            ])
            let signIn = try JSONDecoder().decode(HostedBrowserSignIn.self, from: data)
            XCTAssertEqual((try? signIn.browserURL(for: origin))?.absoluteString, valid ? matchingURL : nil)
        }
    }

    func testWorkspaceSelectionSkipsPausedWorkspacesAndHonorsPriorChoice() {
        let expired = HostedWorkspace(id: UUID(), name: "Expired", role: "owner", access: "paused")
        let trial = HostedWorkspace(id: UUID(), name: "Trial", role: "owner", access: "trial")
        let team = HostedWorkspace(id: UUID(), name: "Team", role: "member", access: "active")
        let available = [expired, trial, team]
        XCTAssertEqual(HostedWorkspace.preferred(available, previous: expired.id), team.id)
        XCTAssertEqual(HostedWorkspace.preferred(available, previous: nil), team.id)
        XCTAssertEqual(HostedWorkspace.preferred(available, previous: trial.id), trial.id)
        XCTAssertEqual(HostedWorkspace.preferred([expired], previous: nil), expired.id)
        XCTAssertNil(HostedWorkspace.preferred([], previous: nil))
        XCTAssertNil(team.billingURL)
        XCTAssertEqual(expired.billingURL?.absoluteString,
                       "https://arrowclip.com/app/?workspace=\(expired.id.uuidString.lowercased())&view=billing")
    }

    @MainActor
    func testLinkIsReusedOnlyForTheSameFileAccountAndWorkspace() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let video = folder.appendingPathComponent("video.mp4")
        try Data("first".utf8).write(to: video)
        let file = try HostedSharing.VideoFile(video)
        let workspace = UUID()
        let receipt = HostedSharing.Receipt(id: UUID(), user: "member", workspace: workspace,
                                            byteCount: file.byteCount, modifiedAt: file.modifiedAt, title: "Clip")
        try HostedSharing.write([receipt], in: folder)
        let saved = try XCTUnwrap(HostedSharing.receipts(in: folder).first)

        XCTAssertEqual(saved, receipt)
        XCTAssertTrue(saved.matches(user: "member", workspace: workspace, file: file))
        XCTAssertFalse(saved.matches(user: "owner", workspace: workspace, file: file))
        XCTAssertFalse(saved.matches(user: "member", workspace: UUID(), file: file))
        try Data("edited".utf8).write(to: video, options: .atomic)
        XCTAssertFalse(saved.matches(user: "member", workspace: workspace, file: try HostedSharing.VideoFile(video)))
    }

    func testOnlySignedSessionCookieCanRestoreEmailLogin() {
        let origin = HostedShareAPI.origin
        let signed = "__Secure-arrowclip.session_token=abc.sig%2B%2F%3D; Path=/; Secure; HttpOnly; SameSite=Lax"
        XCTAssertEqual(HostedShareAPI.signedSession(cookie: signed, origin: origin), "abc.sig+/=")
        XCTAssertNil(HostedShareAPI.signedSession(cookie: "arrowclip.session_token=abc.def", origin: origin))
        XCTAssertNil(HostedShareAPI.signedSession(cookie: "__Secure-arrowclip.session_token=abc; Secure", origin: origin))
    }

    func testReleaseCheckAcceptsStableVersionTagsOnly() {
        XCTAssertEqual(ReleaseCheck.version(tag: "v0.3.10"), "0.3.10")
        for tag in ["", "v0.3.", "v1.0.0-beta", "v1.0.0/other"] {
            XCTAssertNil(ReleaseCheck.version(tag: tag))
        }
    }
}
