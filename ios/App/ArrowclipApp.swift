import SwiftUI

@main
struct ArrowclipApp: App {
    @State private var studio = Studio()
    @State private var camera = Camera()

    var body: some Scene {
        WindowGroup {
            RecordView()
                .environment(studio)
                .environment(camera)
                .tint(Theme.coral)
        }
    }
}
