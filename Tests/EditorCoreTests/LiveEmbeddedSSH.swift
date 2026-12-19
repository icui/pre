import CryptoKit
import EditorCore
import Foundation
import PreSSH
import Testing

/// Opt-in check of step 23's embedded SSH client on the Mac (`PRE_LIVE_EMBEDDED=1`), against
/// localhost with `~/.ssh/pre_localhost_ed25519` (authorized with `restrict,from="127.0.0.1,::1"`).
/// Runs the same `EmbeddedHostChecks` the iPad simulator probe runs, and compares the observed
/// error kinds with `recovery.json`, recorded from OpenSSH. Needs `build/server`. Prints `[EMBEDDED]` lines.
@MainActor
@Suite("Live embedded SSH", .serialized)
struct LiveEmbeddedSSH {
    nonisolated static let enabled = ProcessInfo.processInfo.environment["PRE_LIVE_EMBEDDED"] == "1"
    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let scratch = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().appending(path: "pre-live-embedded")

    /// The seed of an unencrypted OpenSSH Ed25519 private key file (`openssh-key-v1`).
    static func readKey(_ url: URL) throws -> SSHClientKey {
        let text = try String(contentsOf: url, encoding: .utf8)
        let body = text.split(separator: "\n").filter { !$0.hasPrefix("-----") }.joined()
        var data = try #require(Data(base64Encoded: body))
        let magic = Data("openssh-key-v1\0".utf8)
        try #require(data.prefix(magic.count) == magic)
        data = data.dropFirst(magic.count)
        func uint32() throws -> Int {
            try #require(data.count >= 4)
            let value = data.prefix(4).reduce(0) { $0 << 8 | Int($1) }
            data = data.dropFirst(4)
            return value
        }
        func string() throws -> Data {
            let length = try uint32()
            try #require(data.count >= length)
            let value = Data(data.prefix(length))
            data = data.dropFirst(length)
            return value
        }
        try #require(try string() == Data("none".utf8), "encrypted keys aren't supported here")
        _ = try string(); _ = try string()
        try #require(try uint32() == 1)
        _ = try string()
        data = try string()
        _ = try uint32(); _ = try uint32()
        try #require(try string() == Data("ssh-ed25519".utf8))
        _ = try string()
        let secret = try string()
        return SSHClientKey(try Curve25519.Signing.PrivateKey(rawRepresentation: secret.prefix(32)))
    }

    struct Recovery: Decodable {
        struct Sample: Decodable { let name: String; let expect: String? }
        let ssh: [Sample]
        let activation: [Sample]
    }

    /// The observed kinds against the OpenSSH fixtures with the same names.
    static func compare(_ reports: [EmbeddedHostChecks.Report]) throws {
        let fixtures = try JSONDecoder().decode(Recovery.self, from: Data(contentsOf: repoRoot.appending(path: "Tests/EditorCoreTests/Fixtures/ServerBootstrap/recovery.json")))
        for sample in fixtures.ssh + fixtures.activation {
            for report in reports {
                guard let observed = report.scenarios[sample.name] else { continue }
                let expected = sample.expect ?? "ready"
                #expect(observed == expected, "\(report.host) \(sample.name): \(observed) vs OpenSSH \(expected)")
                print("[EMBEDDED] \(report.host) \(sample.name): embedded \(observed), OpenSSH \(expected)")
            }
        }
    }

    @Test(.enabled(if: enabled))
    func localhost() async throws {
        let key = try Self.readKey(URL(fileURLWithPath: NSHomeDirectory() + "/.ssh/pre_localhost_ed25519"))
        let packaged = try ServerArtifacts(folder: Self.repoRoot.appending(path: "build/server"))
        let variant = try await LiveServerDeploy.variant(of: packaged)
        let log: (String) -> Void = { print("[EMBEDDED] \($0)") }
        let host = EmbeddedHostChecks.Host(name: "localhost", user: NSUserName(), host: "localhost", platform: "Darwin/arm64")
        let report = await EmbeddedHostChecks.run(host, key: key, artifacts: packaged, variant: variant, scratch: Self.scratch, log: log)
        let network = await EmbeddedHostChecks.network(user: NSUserName(), refusedHost: "localhost", key: key, artifacts: packaged,
                                                       scratch: Self.scratch, log: log)
        let etc = await ProcessRunner.shared.run(ProcessRequest(executable: "/usr/bin/ssh-keygen", arguments: ["-lf", "/etc/ssh/ssh_host_ed25519_key.pub"]), timeout: 10)
        let etcPrint = String(etc.stdoutText.split(separator: " ")[1])
        #expect(report.offeredFingerprints.contains { $0.hasSuffix(etcPrint) }, "\(report.offeredFingerprints) vs /etc/ssh \(etcPrint)")
        for check in report.checks + network.checks { #expect(check.ok, "\(check.name): \(check.detail)") }
        try Self.compare([report, network])
    }
}
