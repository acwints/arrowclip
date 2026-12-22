@preconcurrency import AVFoundation
import Foundation

enum Paths {
    static let support = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Arrowclip", isDirectory: true)
    static let config = support.appendingPathComponent("config.json")
    static let log = support.appendingPathComponent("arrowclip.log")

    static func ensure() {
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
    }
}

/// Settings, stored as JSON in `~/Library/Application Support/Arrowclip/config.json`.
struct Config: Codable, Equatable {
    /// Show the webcam bubble in the bottom-right corner of recordings.
    var camera = true
    /// Brighten the person and dim the room in the webcam bubble.
    var studioLight = true
    /// Replace the room behind the person with black.
    var blackBackground = false
    /// Optional image drawn near the top of the webcam bubble (light logo, transparent background).
    /// Either a file path or `Config.wonLogo` for the bundled WON.ai logo.
    var logoPath: String? = nil

    /// Marker for the WON.ai logo bundled with the app.
    static let wonLogo = "preset:won-ai"

    var usesWonPreset: Bool { blackBackground && logoPath == Self.wonLogo }

    mutating func applyWonPreset() {
        blackBackground = true
        logoPath = Self.wonLogo
    }
    /// Show captions while recording and add them to the video. They can be changed later in the Library.
    var liveCaptions = true

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Config()
        camera = try c.decodeIfPresent(Bool.self, forKey: .camera) ?? d.camera
        studioLight = try c.decodeIfPresent(Bool.self, forKey: .studioLight) ?? d.studioLight
        blackBackground = try c.decodeIfPresent(Bool.self, forKey: .blackBackground) ?? d.blackBackground
        logoPath = try c.decodeIfPresent(String.self, forKey: .logoPath)
        liveCaptions = try c.decodeIfPresent(Bool.self, forKey: .liveCaptions) ?? d.liveCaptions
    }

    static func load() -> Config {
        guard let data = try? Data(contentsOf: Paths.config),
              let c = try? JSONDecoder().decode(Config.self, from: data) else { return Config() }
        return c
    }

    func save() {
        Paths.ensure()
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(self).write(to: Paths.config, options: .atomic)
    }
}

enum Log {
    private static let queue = DispatchQueue(label: "arrowclip.log")

    static func write(_ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        queue.async {
            Paths.ensure()
            if let h = try? FileHandle(forWritingTo: Paths.log) {
                h.seekToEndOfFile()
                h.write(Data(line.utf8))
                try? h.close()
            } else {
                try? Data(line.utf8).write(to: Paths.log)
            }
        }
    }
}

/// Camera and microphone access: returns whether it is granted, asking the first time.
enum Permissions {
    static func request(_ media: AVMediaType) async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: media) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: media)
        default: return false
        }
    }
}
