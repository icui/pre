import Foundation

/// One execution host this device can connect to.
public struct ExecutionHostProfile: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var address: SSHDestination.Address

    public init(id: UUID = UUID(), name: String, address: SSHDestination.Address) {
        self.id = id
        self.name = name
        self.address = address
    }
}

/// This device's execution hosts and the one it runs on (`nil` is This Mac), kept in
/// `execution-hosts.json` beside the device's settings. Hosts are per device, never per repository.
public struct ExecutionHostList: Codable, Equatable, Sendable {
    public var hosts: [ExecutionHostProfile] = []
    public var selected: UUID?
    /// Identifies this device to Pre Server when no workspace is involved (connection checks).
    public var device = Identity<Workspace>()

    public init() {}

    public static func url(in folder: URL = AppSupport.folder()) -> URL {
        folder.appending(path: "execution-hosts.json")
    }

    /// Pre's own known-hosts file: keys the person trusted in Pre, used after their own files.
    public static func trustedKeysURL(in folder: URL = AppSupport.folder()) -> URL {
        folder.appending(path: "known_hosts")
    }

    public static func load(from url: URL = url()) -> ExecutionHostList {
        guard let data = try? Data(contentsOf: url), let list = try? JSONDecoder().decode(ExecutionHostList.self, from: data) else {
            return ExecutionHostList()
        }
        return list
    }

    public func save(to url: URL = url()) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    public var selectedHost: ExecutionHostProfile? {
        hosts.first { $0.id == selected }
    }
}

/// Host aliases named in the user's SSH configuration.
public enum SSHConfigAliases {
    /// Concrete `Host` names from `~/.ssh/config` and the files it includes, in file order.
    /// Patterns (`*`, `?`, `!`) are skipped: they aren't destinations.
    public static func list(config: URL = URL(fileURLWithPath: NSHomeDirectory()).appending(path: ".ssh/config")) -> [String] {
        var seen = Set<String>()
        var names: [String] = []
        var visited = Set<String>()
        func read(_ file: URL, depth: Int) {
            guard depth < 8, visited.insert(file.standardizedFileURL.path).inserted,
                  let text = try? String(contentsOf: file, encoding: .utf8) else { return }
            for rawLine in text.split(whereSeparator: \.isNewline) {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                guard !line.hasPrefix("#"), let keyEnd = line.firstIndex(where: { $0 == " " || $0 == "\t" || $0 == "=" }) else { continue }
                let key = line[..<keyEnd].lowercased()
                let words = line[keyEnd...].split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "=" }).map {
                    String($0).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                }
                switch key {
                case "host":
                    for word in words where !word.contains(where: { "*?!".contains($0) }) && SSHDestination.isSafeName(word) {
                        if seen.insert(word).inserted { names.append(word) }
                    }
                case "include":
                    for pattern in words {
                        for path in expand(pattern, relativeTo: config.deletingLastPathComponent()) {
                            read(URL(fileURLWithPath: path), depth: depth + 1)
                        }
                    }
                default:
                    continue
                }
            }
        }
        read(config, depth: 0)
        return names
    }

    private static func expand(_ pattern: String, relativeTo folder: URL) -> [String] {
        var path = pattern
        if path.hasPrefix("~/") { path = NSHomeDirectory() + path.dropFirst(1) }
        if !path.hasPrefix("/") { path = folder.appending(path: path).path }
        var result = glob_t()
        defer { globfree(&result) }
        guard glob(path, 0, nil, &result) == 0 else { return [] }
        return (0..<Int(result.gl_pathc)).compactMap { result.gl_pathv[$0].map { String(cString: $0) } }.sorted()
    }
}

/// Who an address really reaches, as SSH resolves it: shown as the host's identity.
public struct SSHHostIdentity: Equatable, Sendable {
    public var user: String
    public var hostname: String
    public var port: Int
    /// `ProxyJump` from the alias's configuration.
    public var jump: String?
    /// The name its host keys are filed under (`HostKeyAlias`, else the host name; `[name]:port`
    /// off port 22).
    public var keyName: String
    /// The user's known-hosts files for this host.
    public var userKnownHostsFiles: [String]

    public var summary: String {
        "\(user)@\(hostname)" + (port == 22 ? "" : ":\(port)") + (jump.map { " via \($0)" } ?? "")
    }

    /// Ask `ssh -G` (which reads configuration only and never connects) how an alias resolves.
    public static func resolve(_ address: SSHDestination.Address) async throws -> SSHHostIdentity {
        switch address {
        case .manual(let user, let host, let port, _):
            let home = NSHomeDirectory()
            return SSHHostIdentity(user: user, hostname: host, port: port, jump: nil, keyName: keyName(host, port: port),
                                   userKnownHostsFiles: [home + "/.ssh/known_hosts", home + "/.ssh/known_hosts2"])
        case .alias(let alias):
            guard SSHDestination.isSafeName(alias) else { throw ServerConnectError.incompatible("“\(alias)” isn't a usable SSH alias.") }
            let output = await ProcessRunner.shared.run(ProcessRequest(executable: "/usr/bin/ssh", arguments: ["-G", "--", alias]), timeout: 10)
            guard output.outcome.isSuccess else {
                throw ServerConnectError.incompatible("Your SSH configuration for “\(alias)” can't be read: \(output.stderrText.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
            return try parse(output.stdoutText)
        }
    }

    /// `ssh -G` output: one lowercase key and its value per line.
    public static func parse(_ text: String) throws -> SSHHostIdentity {
        var values: [String: String] = [:]
        for line in text.split(separator: "\n") {
            guard let space = line.firstIndex(of: " ") else { continue }
            let key = String(line[..<space])
            if values[key] == nil { values[key] = String(line[line.index(after: space)...]) }
        }
        guard let user = values["user"], let hostname = values["hostname"], let port = values["port"].flatMap(Int.init) else {
            throw ServerConnectError.incompatible("ssh -G gave no user, host name or port")
        }
        let jump = values["proxyjump"].flatMap { $0 == "none" ? nil : $0 }
        let alias = values["hostkeyalias"].flatMap { $0 == "none" ? nil : $0 }
        // Space-separated; a path with a space can't be told apart, which only affects the
        // fingerprint shown, never verification (ssh reads its own configuration for that).
        let files = values["userknownhostsfile"].map { $0.split(separator: " ").map(String.init) } ?? []
        return SSHHostIdentity(user: user, hostname: hostname, port: port, jump: jump,
                               keyName: alias ?? keyName(hostname, port: port), userKnownHostsFiles: files)
    }

    static func keyName(_ host: String, port: Int) -> String {
        port == 22 ? host : "[\(host)]:\(port)"
    }
}

/// Host keys: what's already trusted for a host, and fetching an unknown one for the person to
/// check and trust in Pre.
public enum HostKeys {
    /// `ED25519 SHA256:…` for each key known for the host, from the user's files, the system's and
    /// Pre's own, in that order.
    public static func fingerprints(for identity: SSHHostIdentity, trusted: URL) async -> [String] {
        let files = identity.userKnownHostsFiles + ["/etc/ssh/ssh_known_hosts", "/etc/ssh/ssh_known_hosts2", trusted.path]
        var result: [String] = []
        for file in files where FileManager.default.fileExists(atPath: file) {
            for line in await lookup(identity.keyName, in: file) where !result.contains(line) { result.append(line) }
        }
        return result
    }

    private static func lookup(_ name: String, in file: String) async -> [String] {
        let output = await ProcessRunner.shared.run(ProcessRequest(executable: "/usr/bin/ssh-keygen", arguments: ["-F", name, "-l", "-f", file]), timeout: 10)
        return output.stdoutText.split(separator: "\n").compactMap { line in
            guard !line.hasPrefix("#") else { return nil }
            let words = line.split(separator: " ")
            return words.count >= 3 ? "\(words[words.count - 2]) \(words[words.count - 1])" : nil
        }
    }

    /// A key the host offered, not yet trusted.
    public struct Offered: Equatable, Sendable {
        /// `known_hosts` lines as ssh recorded them.
        public let lines: String
        public let fingerprints: [String]
    }

    /// Connect only far enough to receive the host's key (every authentication method off, so no
    /// credential is offered), recording it in a scratch file rather than any known-hosts file.
    public static func fetch(_ destination: SSHDestination) async throws -> Offered {
        try destination.validate()
        let folder = FileManager.default.temporaryDirectory.appending(path: "pre-hostkey-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let scratch = folder.appending(path: "known_hosts")
        let overrides = [
            "-o", "StrictHostKeyChecking=accept-new", "-o", "UserKnownHostsFile=\"\(scratch.path)\"", "-o", "GlobalKnownHostsFile=/dev/null",
            "-o", "ControlPath=none", "-o", "PubkeyAuthentication=no", "-o", "PasswordAuthentication=no",
            "-o", "KbdInteractiveAuthentication=no", "-o", "HostbasedAuthentication=no", "-o", "GSSAPIAuthentication=no"
        ]
        let output = await ProcessRunner.shared.run(ProcessRequest(executable: "/usr/bin/ssh", arguments: destination.arguments(running: "true", overrides: overrides)), timeout: 30)
        try Task.checkCancellation()
        guard let lines = try? String(contentsOf: scratch, encoding: .utf8), !lines.isEmpty else {
            throw ServerConnectError.ssh(exitStatus: 255, stderr: output.stderrText)
        }
        let listed = await ProcessRunner.shared.run(ProcessRequest(executable: "/usr/bin/ssh-keygen", arguments: ["-l", "-f", scratch.path]), timeout: 10)
        let fingerprints = listed.stdoutText.split(separator: "\n").compactMap { line -> String? in
            let words = line.split(separator: " ")
            guard words.count >= 2, let type = words.last else { return nil }
            return "\(type.trimmingCharacters(in: CharacterSet(charactersIn: "()"))) \(words[1])"
        }
        return Offered(lines: lines, fingerprints: fingerprints)
    }

    /// Whether Pre's own file holds a key for the host.
    public static func isTrusted(_ identity: SSHHostIdentity, in file: URL) async -> Bool {
        guard FileManager.default.fileExists(atPath: file.path) else { return false }
        return !(await lookup(identity.keyName, in: file.path)).isEmpty
    }

    /// Remove the host's keys from Pre's own file (after the host was reinstalled, say).
    public static func forget(_ identity: SSHHostIdentity, in file: URL) async throws {
        let output = await ProcessRunner.shared.run(ProcessRequest(executable: "/usr/bin/ssh-keygen", arguments: ["-R", identity.keyName, "-f", file.path]), timeout: 10)
        guard output.outcome.isSuccess else { throw ServerConnectError.incompatible(output.stderrText) }
        try? FileManager.default.removeItem(atPath: file.path + ".old")
    }

    /// Add an offered key to Pre's own known-hosts file.
    public static func trust(_ offered: Offered, in file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var existing = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        if !existing.isEmpty && !existing.hasSuffix("\n") { existing += "\n" }
        let added = offered.lines.hasSuffix("\n") ? offered.lines : offered.lines + "\n"
        try Data((existing + added).utf8).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
