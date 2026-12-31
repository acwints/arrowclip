import SwiftUI

@main
struct ArrowclipApp: App {
    @State private var studio: Studio
    @State private var camera = Camera()
    @State private var account: Account
    @StateObject private var sharing: HostedSharing
    private let uploads: BackgroundUploads
    private let widgets = WidgetSync()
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
                .task(id: widgetSource) { await widgets.update(widgetSource, api: sharing.api) }
                .onOpenURL { url in
                    guard !camera.isBusy, let clip = studio.clips.first(where: { WidgetSnapshot.url(for: $0.id) == url }) else { return }
                    studio.open = clip
                }
        }
        .backgroundTask(.appRefresh(WidgetSync.refreshTask)) {
            await widgets.scheduleRefresh()
            await widgets.update(widgetSource, api: sharing.api)
        }
        .onChange(of: phase, initial: true) { _, phase in
            if phase == .background { Task { await widgets.scheduleRefresh() } }
            guard phase == .active else { return }
            sharing.resumeUploads()
            // Signing out would end a recording.
            if !camera.isBusy { Task { await account.checkApple() } }
        }
    }

    private var widgetSource: WidgetSync.Source {
        let clip = studio.clips.first
        return .init(clip: clip, user: account.isSignedIn ? sharing.account : nil, isActive: phase == .active,
                     isUploading: clip.map { sharing.progress[$0.id] != nil } ?? false, isLinkCopied: clip != nil && studio.copiedLink == clip?.id)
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
