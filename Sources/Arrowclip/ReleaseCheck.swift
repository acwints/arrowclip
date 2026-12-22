import AppKit

/// A user-initiated check only. Downloads go through the project's release page.
enum ReleaseCheck {
    private struct Release: Decodable {
        let tag_name: String
    }

    static func version(tag: String) -> String? {
        let pieces = tag.dropFirst().split(separator: ".", omittingEmptySubsequences: false)
        guard tag.first == "v", pieces.count == 3,
              pieces.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } })
        else { return nil }
        return pieces.joined(separator: ".")
    }

    @MainActor
    static func check() async {
        let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let endpoint = URL(string: "https://api.github.com/repos/acwints/arrowclip/releases/latest")!
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let result = try? await session.data(for: URLRequest(url: endpoint, timeoutInterval: 12))
        let release = result.flatMap { try? JSONDecoder().decode(Release.self, from: $0.0) }
        guard !Task.isCancelled else { return }

        let alert = NSAlert()
        if let current, let release, let latest = version(tag: release.tag_name) {
            if latest.compare(current, options: .numeric) != .orderedDescending {
                alert.messageText = "Arrowclip \(current) is up to date."
                alert.addButton(withTitle: "OK")
                alert.runModal()
                return
            }
            alert.messageText = "Arrowclip \(latest) is available."
            alert.informativeText = "Quit Arrowclip \(current) before replacing it in Applications."
        } else {
            alert.messageText = "Could not check for updates."
            alert.informativeText = "Check the latest release on GitHub."
        }
        alert.addButton(withTitle: "View Release")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.open(URL(string: "https://github.com/acwints/arrowclip/releases/latest")!)
        }
    }
}
