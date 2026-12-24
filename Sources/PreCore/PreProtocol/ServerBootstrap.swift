import Foundation

/// A host platform as `uname -s` and `uname -m` name it (`Darwin/arm64`, `Linux/x86_64`).
public struct ServerPlatform: Codable, Hashable, Sendable, CustomStringConvertible {
    public let os: String
    public let arch: String

    public init(os: String, arch: String) {
        self.os = os
        self.arch = arch
    }

    public var description: String { "\(os)/\(arch)" }
}

/// One packaged `pre-server` executable.
public struct ServerArtifact: Codable, Equatable, Sendable {
    public let platform: ServerPlatform
    /// File name beside the manifest.
    public let file: String
    /// Lowercase hex SHA-256 of the file.
    public let sha256: String
    public let size: Int
    /// Installation folder name on the host: `<version>-<first 12 digest digits>`, so every
    /// build installs once and two builds never share a folder.
    public let release: String

    public init(platform: ServerPlatform, file: String, sha256: String, size: Int, release: String) {
        self.platform = platform
        self.file = file
        self.sha256 = sha256
        self.size = size
        self.release = release
    }
}

/// `manifest.json` beside the packaged artifacts in each client: the supported OS and CPU pairs
/// and their digests. `scripts/package-server.sh` writes it.
public struct ServerManifest: Codable, Equatable, Sendable {
    public static let fileName = "manifest.json"
    public let version: String
    public let protocolVersion: Int
    public let artifacts: [ServerArtifact]

    public init(version: String, protocolVersion: Int, artifacts: [ServerArtifact]) {
        self.version = version
        self.protocolVersion = protocolVersion
        self.artifacts = artifacts
    }

    public func artifact(for platform: ServerPlatform) -> ServerArtifact? {
        artifacts.first { $0.platform == platform }
    }

    /// Decode and check every value that reaches a remote shell command.
    public static func decode(_ data: Data) throws -> ServerManifest {
        let manifest = try JSONDecoder().decode(ServerManifest.self, from: data)
        for artifact in manifest.artifacts {
            let safe = [artifact.platform.os, artifact.platform.arch, artifact.release, artifact.file]
                .allSatisfy { !$0.isEmpty && $0.utf8.allSatisfy(Self.isSafeByte) }
            let hex = artifact.sha256.utf8.count == 64
                && artifact.sha256.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
            guard safe, hex, !artifact.file.contains("/"),
                  artifact.release == installID(version: manifest.version, sha256: artifact.sha256) else {
                throw ServerConnectError.damagedArtifact("the packaged server manifest has an invalid entry for \(artifact.platform)")
            }
        }
        return manifest
    }

    public static func installID(version: String, sha256: String) -> String {
        "\(version)-\(sha256.prefix(12))"
    }

    /// Letters, digits, `.`, `_` and `-`: nothing a shell or path would interpret.
    public static func isSafeByte(_ byte: UInt8) -> Bool {
        (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
            || byte == 0x2E || byte == 0x5F || byte == 0x2D
    }
}

/// The SSH bootstrap both clients follow, whatever their SSH transport. Each step is one remote
/// command run by the account's login shell; the commands avoid `'`, `\`, `!` and newlines so
/// sh, bash, zsh, fish and csh pass them to `/bin/sh` unchanged.
///
/// 1. `connectCommand`: prints one probe line, then, only when the installed copy for the host's
///    platform has the manifest digest, execs `pre-server bridge` (or `mcp`). The bridge writes one
///    `ActivationReport` line; after `ready` the `ServerMessage` stream follows.
/// 2. On `.missing`, `installCommand` with the artifact on standard input: upload to a private
///    temporary file, verify the digest, then rename into `~/.pre/server/versions/<release>/`.
///    Then repeat step 1 once. A second mismatch is a damaged artifact.
///
/// Every executable comes from the versioned folder in the account's home, never a project.
public enum ServerBootstrap {
    public static let contract = 1
    public static let probePrefix = "pre-bootstrap \(contract) "
    public static let installPrefix = "pre-install \(contract) "
    public static let versionsPath = ".pre/server/versions"

    /// A shell expression setting `h` to the SHA-256 of `$1`-like path in `file`, or `none`.
    private static func digest(_ file: String) -> String {
        "if command -v sha256sum >/dev/null 2>&1; then h=$(sha256sum < \(file)); else h=$(shasum -a 256 < \(file)); fi; h=\"${h%% *}\""
    }

    /// Every folder from `~/.pre` down to the release, as shell words. None may be a symbolic link:
    /// the installation must not land in a project or another account's tree through one.
    private static func chain(_ release: String) -> String {
        ["\"$HOME/.pre\"", "\"$HOME/.pre/server\"", "\"$HOME/\(versionsPath)\"", "\"$HOME/\(versionsPath)/\(release)\""]
            .joined(separator: " ")
    }

    /// `/bin/sh -c '<script>'`, safe in any login shell (see the type comment).
    static func wrap(_ script: String) -> String {
        precondition(!script.contains("'") && !script.contains("\\") && !script.contains("!") && !script.contains("\n"))
        return "/bin/sh -c '\(script)'"
    }

    /// Probe, then exec `pre-server <entry>` from the verified installation.
    /// `stopping` has the bridge first end everything on the busy owner the person confirmed.
    public static func connectCommand(_ manifest: ServerManifest, entry: String = "bridge", stopping: OwnerStatus? = nil) -> String {
        precondition(["bridge", "mcp"].contains(entry))
        let argument = stopping.flatMap { try? JSONEncoder().encode($0) }.map { " " + $0.base64EncodedString() } ?? ""
        let cases = manifest.artifacts.map { "\($0.platform.os)/\($0.platform.arch)) r=\($0.release); s=\($0.sha256);;" }
        let script = [
            "umask 077",
            "p=\"$(uname -s)/$(uname -m)\"",
            "case \"$p\" in \(cases.joined(separator: " ")) *) r=;; esac",
            "if [ -z \"$r\" ]; then echo \"\(probePrefix)platform=$p unsupported\"; exit 0; fi",
            "f=\"$HOME/\(versionsPath)/$r/pre-server\"",
            "h=none",
            "for x in \(chain("$r")) \"$f\"; do if [ -L \"$x\" ]; then h=link; fi; done",
            "if [ \"$h\" = none ] && [ -f \"$f\" ]; then \(digest("\"$f\"")); fi",
            "echo \"\(probePrefix)platform=$p release=$r installed=$h\"",
            // Marks the release as in use, so a new owner's pruning keeps it.
            "if [ \"$h\" = \"$s\" ]; then touch \"$HOME/\(versionsPath)/$r\" 2>/dev/null; exec \"$f\" \(entry)\(argument); fi",
            "exit 0"
        ].joined(separator: "; ")
        return wrap(script)
    }

    /// Read the artifact from standard input and install it atomically once verified.
    public static func installCommand(_ artifact: ServerArtifact) -> String {
        let script = [
            "umask 077",
            "d=\"$HOME/\(versionsPath)/\(artifact.release)\"",
            "for x in \(chain(artifact.release)); do if [ -L \"$x\" ]; then echo \"\(installPrefix)unsafe=$x\"; exit 73; fi; done",
            "mkdir -p \"$d\" || exit 70",
            // Uploads interrupted more than an hour ago.
            "find \"$d\" -name \".upload.*\" -mmin +60 -exec rm -f {} + 2>/dev/null",
            "t=$(mktemp \"$d/.upload.XXXXXX\") || exit 70",
            "if cat > \"$t\"; then :; else rm -f \"$t\"; exit 71; fi",
            digest("\"$t\""),
            "if [ \"$h\" = \"\(artifact.sha256)\" ] && chmod 700 \"$t\" && mv -f \"$t\" \"$d/pre-server\"; then echo \"\(installPrefix)installed=$h\"; exit 0; fi",
            "rm -f \"$t\"",
            "echo \"\(installPrefix)damaged=$h\"",
            "exit 72"
        ].joined(separator: "; ")
        return wrap(script)
    }

    public enum Probe: Equatable, Sendable {
        case unsupported(platform: String)
        /// The installed copy matches; the bridge follows.
        case installed(ServerArtifact)
        /// Not installed, or a different digest (`found`).
        case missing(ServerArtifact, found: String?)
    }

    /// Parse the probe line. Lines a login script prints before it are the caller's to skip.
    public static func parseProbe(_ line: String, manifest: ServerManifest) throws -> Probe {
        guard line.hasPrefix(probePrefix) else { throw ServerConnectError.incompatible("unexpected bootstrap reply: \(line.prefix(200))") }
        var fields: [String: String] = [:]
        var flags: Set<String> = []
        for word in line.dropFirst(probePrefix.count).split(separator: " ") {
            if let equals = word.firstIndex(of: "=") {
                fields[String(word[..<equals])] = String(word[word.index(after: equals)...])
            } else {
                flags.insert(String(word))
            }
        }
        guard let platform = fields["platform"] else { throw ServerConnectError.incompatible("bootstrap reply without a platform") }
        if flags.contains("unsupported") { return .unsupported(platform: platform) }
        guard let artifact = manifest.artifacts.first(where: { $0.release == fields["release"] }),
              artifact.platform.description == platform, let installed = fields["installed"] else {
            throw ServerConnectError.incompatible("bootstrap reply for an unknown release: \(line.prefix(200))")
        }
        if installed == artifact.sha256 { return .installed(artifact) }
        return .missing(artifact, found: installed == "none" ? nil : installed)
    }

    /// Check the install command's output line.
    public static func checkInstall(_ output: String, exitStatus: Int32?, artifact: ServerArtifact) throws {
        let line = output.split(separator: "\n").last { $0.hasPrefix(installPrefix) }.map(String.init)
        if exitStatus == 0, line == installPrefix + "installed=" + artifact.sha256 { return }
        if let line, line.hasPrefix(installPrefix + "unsafe=") {
            throw ServerConnectError.serverFailed("refusing to install through the symbolic link \(line.dropFirst(installPrefix.count + 7))")
        }
        if let line, line.hasPrefix(installPrefix + "damaged=") {
            throw ServerConnectError.damagedArtifact("the uploaded server for \(artifact.platform) arrived with a different digest")
        }
        throw ServerConnectError.incompatible("could not install the server (exit \(exitStatus.map(String.init) ?? "?")): \(output.suffix(300))")
    }
}

/// Why connecting to Pre Server failed, and what to do about it. Shared by the Mac and iPad
/// transports so both recover the same way.
public enum ServerConnectError: Error, Equatable, Sendable, CustomStringConvertible {
    /// No known key for the host yet: Pre can show the key it offers for the person to trust.
    case unknownHostKey(String)
    /// The host offered a key other than the one known for it.
    case hostIdentity(String)
    case authentication(String)
    case unsupportedPlatform(String)
    /// Unexpected output, or a bootstrap or protocol version this client does not speak.
    case incompatible(String)
    case damagedArtifact(String)
    /// The host refused to start the server (an unsafe runtime folder, say).
    case serverFailed(String)
    /// An owner with another protocol version is working and was left alone.
    case busy(owner: OwnerStatus, requested: String)
    /// An owner may be running but could not be judged, so it was left alone.
    case uncertain(String)
    case network(String)
    /// No progress before the deadline.
    case stalled(String)
    /// Uploading the server didn't finish in time. Not retried on its own: each try sends the
    /// whole server again, so a slow link would upload it over and over.
    case uploadTimedOut(String)
    /// An open session ended.
    case closed(String)

    public enum Recovery: Sendable { case retryAutomatically, waitForRetry, stop }

    public var recovery: Recovery {
        switch self {
        case .network, .stalled, .closed: .retryAutomatically
        case .busy, .uncertain, .uploadTimedOut: .waitForRetry
        case .unknownHostKey, .hostIdentity, .authentication, .unsupportedPlatform, .incompatible, .damagedArtifact, .serverFailed: .stop
        }
    }

    public var description: String {
        switch self {
        case .unknownHostKey(let detail): "This host's key isn't known yet, so its identity can't be verified. \(detail)"
        case .hostIdentity(let detail):
            "The host's key doesn't match the one known for it, so Pre won't connect. If the host was reinstalled, "
                + "remove the old key from the known hosts file that holds it (yours, or the key trusted in Pre) and connect again. \(detail)"
        case .authentication(let detail): "The host refused the SSH key. \(detail)"
        case .unsupportedPlatform(let platform): "Pre Server isn't available for \(platform)."
        case .incompatible(let detail): "The host answered in a way this version of Pre doesn't understand. \(detail)"
        case .damagedArtifact(let detail): "The server files are damaged: \(detail)."
        case .serverFailed(let detail): "Pre Server couldn't start on the host: \(detail)"
        case .busy(let owner, _):
            "Another version of Pre Server (\(owner.release)) is still busy on this host with \(Self.work(owner)). "
                + (owner.canStopAll ? "Finish that work from the Pre that started it and Retry, or stop everything from this host's settings in Pre."
                                    : "Finish that work or disconnect the other copy of Pre, then Retry.")
        case .uncertain(let detail): "Couldn't tell whether Pre Server on this host is still working (\(detail)). Nothing was stopped; Retry later."
        case .network(let detail): "Couldn't reach the host. \(detail)"
        case .stalled(let detail): "The connection stopped responding (\(detail))."
        case .uploadTimedOut(let detail):
            "Installing Pre Server on the host didn't finish in time (\(detail)). Retry on a faster connection."
        case .closed(let detail): "The connection to the host closed. \(detail)"
        }
    }

    private static func work(_ owner: OwnerStatus) -> String {
        var parts: [String] = []
        if owner.activeRuns > 0 { parts.append("\(owner.activeRuns) running job\(owner.activeRuns == 1 ? "" : "s")") }
        if owner.sessions > 0 { parts.append("\(owner.sessions) open session\(owner.sessions == 1 ? "" : "s")") }
        if owner.pendingWork > 0 { parts.append("transfers in progress") }
        if owner.unfetchedResults > 0 {
            parts.append("\(owner.unfetchedResults) finished job\(owner.unfetchedResults == 1 ? "" : "s") whose results haven't been fetched")
        }
        return parts.isEmpty ? "work" : parts.joined(separator: " and ")
    }

    /// Classify an `ssh` exit. 255 is ssh's own failure; its message says which. Anything else is
    /// the remote command's status, which the bootstrap commands never produce on their own.
    public static func ssh(exitStatus: Int32?, stderr: String) -> ServerConnectError {
        guard exitStatus == 255 else { return remoteExit(exitStatus, stderr: stderr) }
        let text = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = String(text.split(separator: "\n").last ?? "")
        let lower = text.lowercased()
        if lower.contains("remote host identification has changed") || lower.contains("has changed and you have requested strict checking") {
            return .hostIdentity(detail)
        }
        if lower.contains("host key is known for") && lower.contains("requested strict checking") {
            return .unknownHostKey(detail)
        }
        if lower.contains("host key verification failed")
            || lower.contains("no matching host key") {
            return .hostIdentity(detail)
        }
        if lower.contains("permission denied") || lower.contains("too many authentication failures")
            || lower.contains("load key") || lower.contains("no such identity") {
            return .authentication(detail)
        }
        if lower.contains("no route to host") {
            // Also what macOS reports when Local Network access is denied to the app running ssh.
            return .network(detail + ". If the host is on your local network, check that Pre is allowed under System Settings › Privacy & Security › Local Network.")
        }
        return .network(detail.isEmpty ? "ssh failed" : detail)
    }

    /// The remote command ended before the bootstrap answered, with this status (nil: a signal).
    public static func remoteExit(_ status: Int32?, stderr: String) -> ServerConnectError {
        let text = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = String(text.split(separator: "\n").last ?? "")
        return text.isEmpty ? .closed("the remote command ended (\(status.map(String.init) ?? "signal"))") : .incompatible(detail)
    }

    /// The bridge's first line, as an error unless `ready`.
    public static func activation(_ report: ActivationReport) -> ServerConnectError? {
        switch report {
        case .ready: nil
        case .busy(let owner, let requested): .busy(owner: owner, requested: requested)
        case .uncertain(let reason): .uncertain(reason)
        case .failed(let reason): .serverFailed(reason)
        }
    }
}

extension ServerConnectError: LocalizedError {
    public var errorDescription: String? { description }
}
