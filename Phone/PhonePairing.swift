import Foundation
import Security

/// Store the whole library as one device-only Keychain item. An unsuccessful
/// update must never turn an inaccessible or unreadable library into an empty one.
enum PhonePairing {
    enum Failure: Error { case locked, storage }
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: Bundle.main.bundleIdentifier ?? "org.pocketdesk.client",
        kSecAttrAccount as String: "desktop"
    ]
    static let bootstrap = URL.documentsDirectory.appendingPathComponent("pair.json")

    static func load() throws -> MacLibrary {
        var request = query
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return MacLibrary() }
        if status == errSecInteractionNotAllowed { throw Failure.locked }
        guard status == errSecSuccess, let bytes = result as? Data else { throw Failure.storage }
        let defaults = UserDefaults.standard
        let library = try MacLibrary.decode(bytes, legacyName: defaults.string(forKey: "macName"),
                                            legacyDisplay: defaults.string(forKey: "preferredDisplay"))
        if (try? Pairing.read(bytes)) != nil {
            try save(library)
            defaults.removeObject(forKey: "macName")
            defaults.removeObject(forKey: "preferredDisplay")
        }
        return library
    }

    static func save(_ library: MacLibrary) throws {
        let attributes: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(library),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let item = query.merging(attributes) { _, value in value }
            status = SecItemAdd(item as CFDictionary, nil)
        }
        if status == errSecInteractionNotAllowed { throw Failure.locked }
        guard status == errSecSuccess else { throw Failure.storage }
    }

    static func stagedPair() throws -> Pairing? {
        guard FileManager.default.fileExists(atPath: bootstrap.path) else { return nil }
        return try Pairing.read(Data(contentsOf: bootstrap))
    }
}
