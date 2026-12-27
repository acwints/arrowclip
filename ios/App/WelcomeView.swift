import AuthenticationServices
import SwiftUI

/// The splash, then the camera for someone signed in, or sign-in for everyone else.
struct RootView: View {
    @Environment(Account.self) private var account
    @Environment(Camera.self) private var camera
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isSplashing = true

    var body: some View {
        ZStack {
            // Starts under the splash, so the camera is ready when it clears.
            if account.isSignedIn { RecordView().accessibilityHidden(isSplashing) }
            if isSplashing || !account.isSignedIn {
                WelcomeView(isSplashing: isSplashing).transition(.opacity).zIndex(1)
            }
        }
        .animation(reduceMotion ? .easeOut(duration: 0.2) : .smooth(duration: 0.45), value: isSplashing)
        .animation(.easeOut(duration: 0.3), value: account.isSignedIn)
        .onChange(of: account.isSignedIn) { _, isSignedIn in if !isSignedIn { camera.pause() } }
        .task {
            try? await Task.sleep(for: .seconds(0.9))
            isSplashing = false
        }
    }
}

/// Continues the launch screen, which shows only the dot: the arrow leaves it, then the mark makes room for Apple and
/// Google at equal weight.
private struct WelcomeView: View {
    let isSplashing: Bool
    @Environment(Account.self) private var account
    @Environment(\.webAuthenticationSession) private var browser
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var arrow = 0.0
    @State private var nonce = ""
    @State private var isBusy = false
    @State private var problem: String?

    private var asksToSignIn: Bool { !isSplashing && !account.isSignedIn }

    var body: some View {
        ZStack {
            Theme.record
            VStack(spacing: 0) {
                mark
                if asksToSignIn {
                    Text("Arrowclip").font(Theme.display(44, relativeTo: .largeTitle)).foregroundStyle(.white)
                        .lineLimit(1).minimumScaleFactor(0.6)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.bottom, 180)
                        // Waits for the mark to clear the space.
                        .transition(.opacity.animation(.easeOut(duration: 0.3).delay(reduceMotion ? 0 : 0.25)))
                }
            }
            .padding(.horizontal, 24)
        }
        // The launch image is centered in the whole screen.
        .ignoresSafeArea()
        .overlay(alignment: .bottom) { if asksToSignIn { signIn.transition(.opacity) } }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .onAppear { withAnimation(reduceMotion ? nil : .easeOut(duration: 0.45).delay(0.1)) { arrow = 1 } }
    }

    private var mark: some View {
        ZStack {
            MarkDot().fill(.white)
            MarkArrow().trim(from: 0, to: arrow)
                .stroke(.white, style: StrokeStyle(lineWidth: 14.4, lineCap: .round, lineJoin: .round))
                .opacity(arrow == 0 ? 0 : 1)
            MarkHead().trim(from: 0.5 - arrow / 2, to: 0.5 + arrow / 2)
                .stroke(.white, style: StrokeStyle(lineWidth: 14.4, lineCap: .round, lineJoin: .round))
                .opacity(arrow == 0 ? 0 : 1)
        }
        .frame(width: 160, height: 160)
        .accessibilityHidden(true)
    }

    private var signIn: some View {
        VStack(spacing: 12) {
            if let problem {
                Text(problem).font(Theme.body(16, weight: .medium)).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 6)
            }
            VStack(spacing: 12) {
                SignInWithAppleButton(.continue) { request in
                    nonce = SignInSecret.make()
                    request.requestedScopes = [.fullName, .email]
                    request.nonce = SignInSecret.hex(nonce)
                } onCompletion: { result in
                    finish { try await account.signInWithApple(result.get(), nonce: nonce) }
                }
                .signInWithAppleButtonStyle(.white)
                .frame(height: 54)
                .clipShape(Theme.controlShape)
                Button { finish { try await account.signInWithGoogle(browser) } } label: {
                    HStack(spacing: 8) {
                        Image("GoogleMark").resizable().scaledToFit().frame(width: 18, height: 18).accessibilityHidden(true)
                        Text("Continue with Google").font(.system(size: 20, weight: .medium)).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .background(.white, in: Theme.controlShape)
                }
                .buttonStyle(.plain)
            }
            .opacity(isBusy ? 0.5 : 1)
            .overlay { if isBusy { ProgressView().controlSize(.large).tint(Theme.night) } }
            .disabled(isBusy)
            HStack(spacing: 28) {
                Link("Privacy", destination: AccountLinks.privacy).frame(minHeight: 44)
                Link("Support", destination: AccountLinks.support).frame(minHeight: 44)
            }
            .font(Theme.body(15, weight: .medium))
        }
        // White is too faint on this red at text size.
        .foregroundStyle(Theme.night)
        .tint(Theme.night)
        .padding(.horizontal, 24)
        .padding(.bottom, 4)
    }

    private func finish(_ signIn: @escaping () async throws -> Void) {
        isBusy = true
        problem = nil
        Task {
            defer { isBusy = false }
            do {
                try await signIn()
            } catch let error as ASAuthorizationError where error.code == .canceled {
            } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            } catch let failure as HostedShareFailure {
                problem = failure.message
            } catch is ASAuthorizationError {
                problem = "Apple sign-in did not finish. Check that this iPhone is signed in to an Apple Account."
            } catch {
                problem = "Couldn’t connect to Arrowclip. Try again."
            }
        }
    }
}

// The app icon's mark, on its 100-point grid.
private func onGrid(_ rect: CGRect, _ x: CGFloat, _ y: CGFloat) -> CGPoint {
    CGPoint(x: rect.minX + x * rect.width / 100, y: rect.minY + y * rect.height / 100)
}

private struct MarkDot: Shape {
    func path(in rect: CGRect) -> Path {
        let start = onGrid(rect, 21.5, 60.5), end = onGrid(rect, 39.5, 78.5)
        return Path(ellipseIn: CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y))
    }
}

private struct MarkArrow: Shape {
    func path(in rect: CGRect) -> Path {
        Path { $0.move(to: onGrid(rect, 47, 53)); $0.addLine(to: onGrid(rect, 70, 30)) }
    }
}

private struct MarkHead: Shape {
    func path(in rect: CGRect) -> Path {
        Path { $0.addLines([onGrid(rect, 44.5, 30), onGrid(rect, 70, 30), onGrid(rect, 70, 55.5)]) }
    }
}
