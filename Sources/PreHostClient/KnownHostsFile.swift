import CryptoKit
import Foundation

/// Pre's own known-hosts file as the embedded SSH client reads and writes it: plain
/// `name key-type base64` lines in OpenSSH's format, never hashed. Comma-separated names match
/// exactly; hashed names, wildcards and markers (`@cert-authority`, `@revoked`) are skipped, so a
/// copied-in line Pre doesn't understand never verifies a host.
public struct KnownHostsFile: Sendable {
    public struct Entry: Equatable, Sendable {
        public let names: [String]
        public let keyType: String
        /// The key's SSH wire encoding, base64.
        public let key: String

        public init(names: [String], keyType: String, key: String) {
            self.names = names
            self.keyType = keyType
            self.key = key
        }

        public var line: String { "\(names.joined(separator: ",")) \(keyType) \(key)" }

        /// `ED25519 SHA256:…`, as `ssh-keygen -l` shows it.
        public var fingerprint: String {
            KnownHostsFile.fingerprint(keyType: keyType, base64: key)
        }
    }

    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func entries() -> [Entry] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.split(whereSeparator: \.isNewline).compactMap { Self.parse(String($0)) }
    }

    /// Keys filed under `name` (`host`, or `[host]:port` off port 22).
    public func entries(for name: String) -> [Entry] {
        entries().filter { $0.names.contains(name) }
    }

    public static func parse(_ line: String) -> Entry? {
        let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard fields.count >= 3, !fields[0].hasPrefix("#"), !fields[0].hasPrefix("@"), !fields[0].hasPrefix("|"),
              Data(base64Encoded: fields[2]) != nil else { return nil }
        let names = fields[0].split(separator: ",").map(String.init).filter { !$0.contains(where: { "*?!".contains($0) }) }
        return names.isEmpty ? nil : Entry(names: names, keyType: fields[1], key: fields[2])
    }

    /// Add `offer`'s lines, owner-only.
    public func trust(_ offer: HostKeyOffer) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        if !existing.isEmpty && !existing.hasSuffix("\n") { existing += "\n" }
        let added = offer.lines.hasSuffix("\n") ? offer.lines : offer.lines + "\n"
        try Data((existing + added).utf8).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Remove every key filed under `name`.
    public func forget(_ name: String) throws {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        let kept = text.split(whereSeparator: \.isNewline).filter { line in
            guard let entry = Self.parse(String(line)) else { return true }
            return !entry.names.contains(name)
        }
        try Data((kept.joined(separator: "\n") + (kept.isEmpty ? "" : "\n")).utf8)
            .write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// `SHA256:` and the unpadded base64 SHA-256 of the key blob, with OpenSSH's type label.
    public static func fingerprint(keyType: String, base64: String) -> String {
        guard let blob = Data(base64Encoded: base64) else { return "\(label(keyType)) (unreadable)" }
        let digest = Data(SHA256.hash(data: blob)).base64EncodedString().replacingOccurrences(of: "=", with: "")
        return "\(label(keyType)) SHA256:\(digest)"
    }

    public static func label(_ keyType: String) -> String {
        switch keyType {
        case "ssh-ed25519": "ED25519"
        case "ssh-rsa", "rsa-sha2-256", "rsa-sha2-512": "RSA"
        case _ where keyType.hasPrefix("ecdsa-sha2-"): "ECDSA"
        default: keyType.uppercased()
        }
    }
}
