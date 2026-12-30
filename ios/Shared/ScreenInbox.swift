import Foundation

/// Where the broadcast extension leaves finished screen recordings for the app.
enum ScreenInbox {
    static let group = "group.com.winteradvisory.arrowclip"
    static let partialExtension = "partial"

    static var folder: URL? {
        guard let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        let folder = root.appendingPathComponent("Inbox", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Finished recordings, oldest first. One that iOS cut short keeps its fragments, so it is picked up once it goes quiet.
    static func waiting(in folder: URL, now: Date = .now) -> [URL] {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
        func modified(_ url: URL) -> Date {
            (try? url.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast
        }
        return files.filter { file in
            file.pathExtension == "mov"
                || (file.pathExtension == partialExtension && now.timeIntervalSince(modified(file)) > 60)
        }.sorted { modified($0) < modified($1) }
    }

    /// Renames a recording to count this try, so one whose import was cut short is found again on the next launch.
    /// Returns nil after three tries, so a movie that crashes the import cannot do it forever.
    static func claim(_ file: URL) -> URL? {
        let name = file.deletingPathExtension().lastPathComponent
        let parts = name.components(separatedBy: ".try")
        let tries = parts.count == 2 ? Int(parts[1]) ?? 0 : 0
        guard tries < 3 else { return nil }
        let claimed = file.deletingLastPathComponent().appendingPathComponent("\(parts[0]).try\(tries + 1).mov")
        do { try FileManager.default.moveItem(at: file, to: claimed) } catch { return nil }
        return claimed
    }
}
