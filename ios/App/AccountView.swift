import SwiftUI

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
            settings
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
