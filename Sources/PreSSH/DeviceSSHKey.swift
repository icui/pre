import CryptoKit
import Foundation
import Security

/// This device's own SSH key: Ed25519, made on the device and kept only in its Keychain
/// (available after first unlock, so reconnecting works while locked; never synced or restored
/// to another device). Only the public key leaves it, for the person to add to a host's
/// `authorized_keys`.
public enum DeviceSSHKey {
    static let service = "dev.ccui.pre.ssh"
    static let account = "device-ed25519"

    public enum KeyError: Error, LocalizedError {
        case keychain(OSStatus)

        public var errorDescription: String? {
            switch self {
            case .keychain(let status):
                "The Keychain refused the SSH key (\(SecCopyErrorMessageString(status, nil).map { $0 as String } ?? "error \(status)"))."
            }
        }
    }

    private static var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account,
         kSecUseDataProtectionKeychain: true]
    }

    /// The key, or nil when the device has none yet.
    public static func load() throws -> SSHClientKey? {
        var item: CFTypeRef?
        var search = query
        search[kSecReturnData] = true
        let status = SecItemCopyMatching(search as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw KeyError.keychain(status) }
        return SSHClientKey(try Curve25519.Signing.PrivateKey(rawRepresentation: data))
    }

    /// The key, made and stored first when the device has none.
    public static func loadOrCreate() throws -> SSHClientKey {
        if let key = try load() { return key }
        let key = Curve25519.Signing.PrivateKey()
        var item = query
        item[kSecValueData] = key.rawRepresentation
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        item[kSecAttrSynchronizable] = false
        item[kSecAttrLabel] = "Pre SSH key"
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeyError.keychain(status) }
        return SSHClientKey(key)
    }
}
