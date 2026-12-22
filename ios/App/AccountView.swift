import AuthenticationServices
import SwiftUI

/// Apple and Google, at equal weight. `done` runs once an account is ready.
struct SignInView: View {
    var done: () -> Void = {}
    @Environment(Account.self) private var account
    @Environment(\.webAuthenticationSession) private var browser
    @State private var nonce = ""
    @State private var isBusy = false
    @State private var problem: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Sign In To Share A Link").font(Theme.display(26)).accessibilityAddTraits(.isHeader)
                Text("Videos you share by link are uploaded to your Arrowclip account. Anyone with the link can watch.")
                    .font(Theme.body(16)).foregroundStyle(Theme.onNightMuted)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 12) {
                    SignInWithAppleButton(.continue) { request in
                        nonce = SignInSecret.make()
                        request.requestedScopes = [.fullName, .email]
                        request.nonce = SignInSecret.hex(nonce)
                    } onCompletion: { result in
                        finish { try await account.signInWithApple(result.get(), nonce: nonce) }
                    }
                    .signInWithAppleButtonStyle(.white)
                    .frame(height: 52)
                    .clipShape(Capsule())
                    Button { finish { try await account.signInWithGoogle(browser) } } label: {
                        HStack(spacing: 8) {
                            Image("GoogleMark").resizable().scaledToFit().frame(width: 18, height: 18).accessibilityHidden(true)
                            Text("Continue with Google").font(.system(size: 20, weight: .medium)).lineLimit(1).minimumScaleFactor(0.7)
                        }
                        .foregroundStyle(.black)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(.white, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .opacity(isBusy ? 0.4 : 1)
                .overlay { if isBusy { ProgressView().controlSize(.large).tint(Theme.coral) } }
                .disabled(isBusy)
                .padding(.top, 6)
                if let problem {
                    Label(problem, systemImage: "exclamationmark.circle")
                        .font(Theme.body(15)).foregroundStyle(Theme.coral)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Link("Privacy", destination: AccountLinks.privacy)
                    .font(Theme.body(15)).foregroundStyle(Theme.onNightMuted)
                    .frame(minHeight: 44)
            }
            .foregroundStyle(Theme.onNight)
            .padding(24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(Theme.night)
    }

    private func finish(_ signIn: @escaping () async throws -> Void) {
        isBusy = true
        problem = nil
        Task {
            defer { isBusy = false }
            do {
                try await signIn()
                done()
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

enum AccountLinks {
    static let privacy = HostedShareAPI.origin.appendingPathComponent("privacy/")
    static let support = HostedShareAPI.origin.appendingPathComponent("support/")
}

struct AccountView: View {
    @Environment(Account.self) private var account
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsDelete = false
    @State private var isDeleting = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            Group {
                if account.isSignedIn { settings } else { SignInView() }
            }
            .navigationTitle("Account")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() }.disabled(isDeleting) }
            }
        }
        .interactiveDismissDisabled(isDeleting)
    }

    private var settings: some View {
        List {
            Group {
                Section {
                    LabeledContent("Email") { Text(account.email ?? "").textSelection(.enabled) }
                    if account.workspaces.count > 1 {
                        Picker("Workspace", selection: .init(get: { account.workspace }, set: { if let id = $0 { account.choose(id) } })) {
                            ForEach(account.workspaces) { Text($0.paused ? "\($0.name) (Paused)" : $0.name).tag(Optional($0.id)) }
                        }
                    }
                    Button("Sign Out") { Task { await account.signOut() } }.foregroundStyle(Theme.onNight)
                }
                Section {
                    Link("Privacy", destination: AccountLinks.privacy).foregroundStyle(Theme.onNight)
                    Link("Support", destination: AccountLinks.support).foregroundStyle(Theme.onNight)
                }
                Section {
                    Button(role: .destructive) { confirmsDelete = true } label: {
                        HStack {
                            Text("Delete Account")
                            if isDeleting { Spacer(); ProgressView() }
                        }
                    }
                    if let problem { Text(problem).font(.footnote).foregroundStyle(Theme.coral) }
                }
            }
            .listRowBackground(Theme.nightRaised)
        }
        .scrollContentBackground(.hidden)
        .background(Theme.night)
        .disabled(isDeleting)
        .task {
            do { try await account.refresh() } catch { if account.isSignedIn { problem = "Couldn’t connect to Arrowclip." } }
        }
        .alert("Delete Your Account?", isPresented: $confirmsDelete) {
            Button("Delete Account", role: .destructive) { delete() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your workspaces, uploaded videos and links are deleted\(account.teammates > 0 ? ", including for \(account.teammates) other \(account.teammates == 1 ? "person" : "people")" : ""). Any subscription ends now. This can’t be undone. Videos on this iPhone stay.")
        }
    }

    private func delete() {
        isDeleting = true
        problem = nil
        Task {
            defer { isDeleting = false }
            do { try await account.delete() } catch {
                problem = (error as? HostedShareFailure)?.message ?? "Couldn’t connect to Arrowclip. Nothing was deleted."
            }
        }
    }
}
