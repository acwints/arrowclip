import AppKit

/// Versions up to 0.5.0 stored recordings and settings under the app's first name.
enum EarlierVersion {
    static let bundleID = "io.github.acwints.chalk"
    private static let folderName = "Chalk"

    /// Runs before anything reads settings or recordings.
    @MainActor
    static func adopt() {
        // Its open recording must not move from under it. The next launch moves the files.
        guard NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty else { return }
        let old = Paths.support.deletingLastPathComponent().appendingPathComponent(folderName, isDirectory: true)
        let failures = move(from: old, to: Paths.support)
        for failure in failures { Log.write("earlier version: \(failure)") }
        adoptDefaults(from: UserDefaults(suiteName: bundleID)?.persistentDomain(forName: bundleID) ?? [:], to: .standard)
    }

    /// Moves everything that does not already exist at the destination. Nothing is overwritten or deleted.
    static func move(from old: URL, to new: URL) -> [String] {
        let files = FileManager.default
        guard files.fileExists(atPath: old.path) else { return [] }
        do {
            if !files.fileExists(atPath: new.path) {
                try files.moveItem(at: old, to: new)
                let log = new.appendingPathComponent("chalk.log")
                if files.fileExists(atPath: log.path) {
                    try files.moveItem(at: log, to: new.appendingPathComponent(Paths.log.lastPathComponent))
                }
                return []
            }
            var failures: [String] = []
            for item in try files.contentsOfDirectory(at: old, includingPropertiesForKeys: nil) {
                let target = new.appendingPathComponent(item.lastPathComponent)
                do {
                    if !files.fileExists(atPath: target.path) {
                        try files.moveItem(at: item, to: target)
                    } else if item.lastPathComponent == "Recordings" {
                        failures += move(from: item, to: target)
                    }
                } catch {
                    failures.append("\(item.lastPathComponent): \(error)")
                }
            }
            return failures
        } catch {
            return ["\(error)"]
        }
    }

    static func adoptDefaults(from old: [String: Any], to defaults: UserDefaults) {
        let adopted = "adoptedEarlierVersion"
        guard !old.isEmpty, !defaults.bool(forKey: adopted) else { return }
        for (key, value) in old where defaults.object(forKey: key) == nil { defaults.set(value, forKey: key) }
        defaults.set(true, forKey: adopted)
    }
}
