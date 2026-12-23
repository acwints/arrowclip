import SwiftUI

@main
struct ArrowclipApp: App {
    @State private var studio: Studio
    @State private var camera = Camera()
    @State private var account: Account
    @StateObject private var sharing: HostedSharing
    private let uploads: BackgroundUploads
    @Environment(\.scenePhase) private var phase

    init() {
        let sharing = Self.makeSharing()
        _sharing = StateObject(wrappedValue: sharing)
        _studio = State(initialValue: Studio(sharing: sharing))
        _account = State(initialValue: Account(sharing: sharing))
        uploads = BackgroundUploads(sharing)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(studio)
                .environment(camera)
                .environment(account)
                .environmentObject(sharing)
                .tint(Theme.coral)
                .task { await useLocalServer() }
        }
        .onChange(of: phase, initial: true) { _, phase in
            guard phase == .active else { return }
            sharing.resumeUploads()
            // Signing out would end a recording.
            if !camera.isBusy { Task { await account.checkApple() } }
        }
    }

    #if DEBUG
    /// `-hostedOrigin http://127.0.0.1:55439 -hostedToken <session>` signs in to a local server.
    private static func makeSharing() -> HostedSharing {
        guard let origin = UserDefaults.standard.string(forKey: "hostedOrigin").flatMap(URL.init(string:)) else { return HostedSharing() }
        return HostedSharing(api: HostedShareAPI(origin: origin))
    }
    private func useLocalServer() async {
        guard let token = UserDefaults.standard.string(forKey: "hostedToken") else { return }
        await sharing.api.setToken(token)
        try? await account.refresh()
    }
    #else
    private static func makeSharing() -> HostedSharing { HostedSharing() }
    private func useLocalServer() async {}
    #endif
}
