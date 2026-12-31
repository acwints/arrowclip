import AppIntents
import Foundation
import Observation
import Security

/// What the widget shows. The app writes it to the shared Keychain group; signed out, there is none.
struct WidgetSnapshot: Codable, Equatable {
    struct Video: Codable, Equatable {
        let id: String
        var words: String
        var seconds: Double
        var date: Date
        /// The server's ID for the shared copy, not its viewing link.
        var link: UUID?
        var views: Int?
        var thumbnail: Data?
    }

    var video: Video?

    static func url(for id: String) -> URL { URL(string: "arrowclip://video/\(id)")! }

    private static let query: [String: Any] = {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: "com.winteradvisory.arrowclip.widget"]
        query[kSecAttrAccessGroup as String] = Bundle.main.object(forInfoDictionaryKey: "SharedKeychainGroup")
        return query
    }()

    struct Unreadable: Error {}

    static func read() -> WidgetSnapshot? { try? load() }

    /// Nil when signed out. Throws when there may be one but it cannot be read, as after a restart until the first unlock.
    static func load() throws -> WidgetSnapshot? {
        var request = query
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        return try decode(status, result as? Data)
    }

    static func decode(_ status: OSStatus, _ data: Data?) throws -> WidgetSnapshot? {
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data else { throw Unreadable() }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    /// Returns whether the saved snapshot changed.
    static func write(_ snapshot: WidgetSnapshot?) -> Bool {
        guard snapshot != read() else { return false }
        SecItemDelete(query as CFDictionary)
        guard let snapshot, let data = try? JSONEncoder().encode(snapshot) else { return true }
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}

enum RecordMode: String, CaseIterable, AppEnum {
    case camera = "Camera", screen = "Screen"

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Mode"
    static let caseDisplayRepresentations: [RecordMode: DisplayRepresentation] = [.camera: "Camera", .screen: "Screen"]
}

/// Where a Record button outside the app asks to go. RecordView takes it once someone is signed in.
@MainActor @Observable
final class RecordRequest {
    static let shared = RecordRequest()
    var mode: RecordMode?
}

struct RecordIntent: AppIntent {
    static let title: LocalizedStringResource = "Record"
    static let supportedModes: IntentModes = .foreground

    @Parameter(title: "Mode", default: .camera) var mode: RecordMode

    init() {}
    init(_ mode: RecordMode) { self.mode = mode }

    @MainActor func perform() async throws -> some IntentResult {
        RecordRequest.shared.mode = mode
        return .result()
    }
}
