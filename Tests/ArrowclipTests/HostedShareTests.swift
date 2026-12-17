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

    func testNeverDiscardAnUploadAfterFinishStartsEvenWhenResponseIsLost() {
        let id = UUID()
        var draft = HostedDraft(id: id)
        XCTAssertEqual(draft.discardableID, id)
        draft.finishing = true
        XCTAssertNil(draft.discardableID)
    }

    func testRecordingReceiptIsScopedToFileAccountAndWorkspace() {
        let url = URL(fileURLWithPath: "/tmp/video.mp4")
        let workspace = UUID()
        let date = Date()
        func source(_ user: String, _ workspace: UUID, _ time: Date) -> HostedSource {
            HostedSource(user: user, workspace: workspace, video: url, byteCount: 100, modifiedAt: time)
        }
        let receipt = [source("member", workspace, date): UUID()]
        XCTAssertNotNil(receipt[source("member", workspace, date)])
        XCTAssertNil(receipt[source("member", UUID(), date)])
        XCTAssertNil(receipt[source("owner", workspace, date)])
        XCTAssertNil(receipt[source("member", workspace, date.addingTimeInterval(1))])
    }

    func testOnlySignedSessionCookieCanRestoreEmailLogin() {
        let origin = HostedShareAPI.origin
        let signed = "__Secure-chalk.session_token=abc.sig%2B%2F%3D; Path=/; Secure; HttpOnly; SameSite=Lax"
        XCTAssertEqual(HostedShareAPI.signedSession(cookie: signed, origin: origin), "abc.sig+/=")
        XCTAssertNil(HostedShareAPI.signedSession(cookie: "chalk.session_token=abc.def", origin: origin))
        XCTAssertNil(HostedShareAPI.signedSession(cookie: "__Secure-chalk.session_token=abc; Secure", origin: origin))
    }

    func testReleaseCheckAcceptsStableVersionTagsOnly() {
        XCTAssertEqual(ReleaseCheck.version(tag: "v0.3.10"), "0.3.10")
        for tag in ["", "v0.3.", "v1.0.0-beta", "v1.0.0/other"] {
            XCTAssertNil(ReleaseCheck.version(tag: tag))
        }
    }
}
