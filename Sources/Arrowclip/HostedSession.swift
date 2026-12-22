import Foundation
import Security

/// This device's signed session, separate from the browser session. The recorder
/// does not touch Keychain until the user copies a link or an upload needs to resume.
enum HostedSession {
    #if os(iOS)
    private static let service = "com.winteradvisory.arrowclip.hosted"
    #else
    private static let service = "com.winteradvisory.arrowclip.mac.hosted"
    #endif

    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "arrowclip.com",
        ]
    }

    static func read() -> String? {
        var request = query
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Stay signed in for this launch if the user declines Keychain access.
    static func save(_ token: String?) {
        guard let token else {
            SecItemDelete(query as CFDictionary)
            return
        }
        let attributes = [kSecValueData as String: Data(token.utf8)]
        if SecItemUpdate(query as CFDictionary, attributes as CFDictionary) == errSecItemNotFound {
            var item = query
            item[kSecAttrLabel as String] = "Arrowclip"
            #if os(iOS)
            // Never leaves this iPhone in a backup. Uploads can still read it while the screen is locked.
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            #endif
            item[kSecValueData as String] = attributes[kSecValueData as String]
            SecItemAdd(item as CFDictionary, nil)
        }
    }
}
