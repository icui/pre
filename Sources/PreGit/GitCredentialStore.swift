import Foundation
import Security

/// HTTPS credentials for embedded Git in the Keychain, one item per server
/// (`GitRemoteURL.credentialKey`, such as `https://github.com`). Items stay on this device
/// (`AfterFirstUnlockThisDeviceOnly`) and are separate from execution host sessions and their SSH keys.
public struct GitCredentialStore: Sendable {
    public let service: String

    public init(service: String = "dev.ccui.pre.git") {
        self.service = service
    }

    /// The stored credential for the server `url` names.
    public func credential(for url: String) -> GitCredential? {
        guard let key = GitRemoteURL.credentialKey(url) else { return nil }
        var query = baseQuery(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(GitCredential.self, from: data)
    }

    /// Stores or replaces the credential for the server `url` names.
    public func save(_ credential: GitCredential, for url: String) throws {
        guard let key = GitRemoteURL.credentialKey(url) else { return }
        let data = try JSONEncoder().encode(credential)
        // The user name also goes in kSecAttrGeneric, so listing reads attributes only, never secrets.
        let attributes: [String: Any] = [kSecValueData as String: data, kSecAttrGeneric as String: Data(credential.user.utf8)]
        var status = SecItemUpdate(baseQuery(key) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = baseQuery(key)
            item.merge(attributes) { $1 }
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            item[kSecAttrLabel as String] = "Pre Git (\(key))"
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Self.error(status, "save") }
    }

    /// Removes the credential stored under `key`.
    public func remove(key: String) throws {
        let status = SecItemDelete(baseQuery(key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.error(status, "remove") }
    }

    /// Every server with a stored credential, sorted, with its user name.
    public func entries() -> [(key: String, user: String)] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]
        query[kSecUseDataProtectionKeychain as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let items = result as? [[String: Any]] else { return [] }
        return items.compactMap { item in
            guard let key = item[kSecAttrAccount as String] as? String else { return nil }
            return (key, (item[kSecAttrGeneric as String] as? Data).map { String(decoding: $0, as: UTF8.self) } ?? "")
        }.sorted { $0.key < $1.key }
    }

    private func baseQuery(_ key: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: key, kSecUseDataProtectionKeychain as String: true]
    }

    private static func error(_ status: OSStatus, _ action: String) -> NSError {
        let message = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
        return NSError(domain: NSOSStatusErrorDomain, code: Int(status),
                       userInfo: [NSLocalizedDescriptionKey: "Couldn’t \(action) the Git credential in the Keychain: \(message)"])
    }
}
