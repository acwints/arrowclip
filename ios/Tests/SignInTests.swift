import XCTest
@testable import Arrowclip

final class SignInTests: XCTestCase {
    func testGoogleURLCarriesTheChallengeAndNotTheVerifier() throws {
        let signIn = GoogleSignIn()
        let url = signIn.url.absoluteString
        XCTAssertTrue(url.hasPrefix("https://arrowclip.com/api/phone/google?"))
        XCTAssertFalse(url.contains(signIn.verifier))
        XCTAssertEqual(signIn.verifier.count, 43)
        XCTAssertEqual(SignInSecret.challenge(signIn.verifier).count, 43)
        XCTAssertNotEqual(GoogleSignIn().verifier, signIn.verifier)
        // RFC 7636, appendix B.
        XCTAssertEqual(SignInSecret.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"), "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    func testCallbackNeedsThisSignInsState() throws {
        let signIn = GoogleSignIn()
        func callback(_ query: String, scheme: String = "arrowclip") -> URL { URL(string: "\(scheme)://auth?\(query)")! }
        XCTAssertEqual(try signIn.code(from: callback("state=\(signIn.state)&code=abc")), "abc")
        XCTAssertThrowsError(try signIn.code(from: callback("state=other&code=abc")))
        XCTAssertThrowsError(try signIn.code(from: callback("code=abc")))
        XCTAssertThrowsError(try signIn.code(from: callback("state=\(signIn.state)&code=abc", scheme: "https")))
        XCTAssertThrowsError(try signIn.code(from: callback("state=\(signIn.state)&error=google_email_verification_required"))) {
            XCTAssertEqual($0.localizedDescription, "Use a verified Gmail or Google Workspace account.")
        }
    }

    func testSessionRoundTripsThroughTheKeychain() {
        addTeardownBlock { HostedSession.save(nil) }
        HostedSession.save("one.signature")
        HostedSession.save("two.signature")
        XCTAssertEqual(HostedSession.read(), "two.signature")
        HostedSession.save(nil)
        XCTAssertNil(HostedSession.read())
    }

    /// The Keychain outlives a deleted app, so a new install must not find the old session.
    @MainActor func testNewInstallStartsSignedOut() throws {
        let suite = "SignInTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { defaults.removePersistentDomain(forName: suite); HostedSession.save(nil) }
        HostedSession.save("old.signature")
        let sharing = HostedSharing(defaults: defaults)
        XCTAssertFalse(Account(sharing: sharing, defaults: defaults).isSignedIn)
        XCTAssertNil(HostedSession.read())
        HostedSession.save("new.signature")
        _ = Account(sharing: sharing, defaults: defaults)
        XCTAssertEqual(HostedSession.read(), "new.signature")
    }
}
