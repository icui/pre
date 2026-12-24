import Foundation
import PreCore

/// Where a host is, as this device reaches it.
public enum HostAddress: Codable, Hashable, Sendable {
    /// Mac: an alias from the user's `~/.ssh/config` (its host name, user, port, keys, agent and
    /// jump hosts apply).
    case alias(String)
    /// Mac: a destination that reads no SSH configuration and signs in with one key file.
    case manual(user: String, host: String, port: Int, identityFile: String)
    /// iPad: a destination that signs in with this device's own key (`DeviceSSHKey`).
    case device(user: String, host: String, port: Int)

    /// `user@host[:port]`, or the alias.
    public var summary: String {
        switch self {
        case .alias(let alias): "SSH alias \(alias)"
        case .manual(let user, let host, let port, let key):
            "\(user)@\(host)\(port == 22 ? "" : ":\(port)") · key \((key as NSString).abbreviatingWithTildeInPath)"
        case .device(let user, let host, let port): "\(user)@\(host)\(port == 22 ? "" : ":\(port)")"
        }
    }

    /// The name host keys are filed under in a known-hosts file: the host, or `[host]:port` off 22.
    public static func keyName(_ host: String, port: Int) -> String {
        port == 22 ? host : "[\(host)]:\(port)"
    }

    /// Letters, digits and `. _ - @ : % + [ ]`, not starting with `-`: never an ssh option or a
    /// shell word.
    public static func isSafeName(_ text: String) -> Bool {
        guard let first = text.utf8.first, first != UInt8(ascii: "-") else { return false }
        return text.utf8.allSatisfy { byte in
            ServerManifest.isSafeByte(byte) || "@:%+[]".utf8.contains(byte)
        }
    }
}

/// One execution host this device can connect to.
public struct ExecutionHostProfile: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var address: HostAddress

    public init(id: UUID = UUID(), name: String, address: HostAddress) {
        self.id = id
        self.name = name
        self.address = address
    }
}

/// This device's execution hosts and the one it runs on (`nil` is This Mac, or none on iPad), kept
/// in `execution-hosts.json` beside the device's settings. Hosts are per device, never per repository.
public struct ExecutionHostList: Codable, Equatable, Sendable {
    public var hosts: [ExecutionHostProfile] = []
    public var selected: UUID?
    /// Where new synced folders go on every host (`~/…` or `/…`), one per project. Nil until the
    /// person names it: Pre never picks a place itself.
    public var syncedFolders: String?
    /// Identifies this device to Pre Server when no workspace is involved (connection checks).
    public var device = Identity<Workspace>()

    public init() {}

    public static func url(in folder: URL) -> URL {
        folder.appending(path: "execution-hosts.json")
    }

    /// Pre's own known-hosts file: keys the person trusted in Pre.
    public static func trustedKeysURL(in folder: URL) -> URL {
        folder.appending(path: "known_hosts")
    }

    public static func load(from url: URL) -> ExecutionHostList {
        guard let data = try? Data(contentsOf: url), let list = try? JSONDecoder().decode(ExecutionHostList.self, from: data) else {
            return ExecutionHostList()
        }
        return list
    }

    public func save(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    /// A folder on a host, as typed, when it names one.
    public static func folder(_ typed: String) -> String? {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        while text.count > 1, text.hasSuffix("/") { text.removeLast() }
        return text == "~" || text.hasPrefix("~/") || (text.hasPrefix("/") && text != "/") ? text : nil
    }

    public var selectedHost: ExecutionHostProfile? {
        hosts.first { $0.id == selected }
    }
}

/// A key the host offered, not yet trusted.
public struct HostKeyOffer: Equatable, Sendable {
    /// `known_hosts` lines for the key.
    public let lines: String
    /// `ED25519 SHA256:…` for each.
    public let fingerprints: [String]

    public init(lines: String, fingerprints: [String]) {
        self.lines = lines
        self.fingerprints = fingerprints
    }
}
