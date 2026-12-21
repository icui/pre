import CryptoKit
import Darwin
import EditorCore
import Foundation
import Testing

/// The SSH bootstrap contract and the shared recovery fixtures (`Fixtures/ServerBootstrap`),
/// which the iPad transport must pass too. The bootstrap commands run here through real login
/// shells against a scratch home, with a stand-in executable.
@MainActor
@Suite struct ServerBootstrapTests {
    static let fixtures = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/ServerBootstrap")
    static let local = ServerPlatform(os: "Darwin", arch: "arm64")

    private struct Recovery: Decodable {
        struct SSH: Decodable { let name: String; let exitStatus: Int32; let stderr: String; let expect: String }
        struct Activation: Decodable { let name: String; let report: ActivationReport; let expect: String? }
        struct Reconnect: Decodable {
            let name: String; let jitter: Double; let outcomes: [String]; let expectDelays: [Double]; let expectFinal: String
        }
        let ssh: [SSH]
        let activation: [Activation]
        let reconnect: [Reconnect]
    }

    private func recovery() throws -> Recovery {
        try JSONDecoder().decode(Recovery.self, from: Data(contentsOf: Self.fixtures.appending(path: "recovery.json")))
    }

    private static func kind(_ error: ServerConnectError) -> String {
        switch error {
        case .unknownHostKey: "unknownHostKey"
        case .hostIdentity: "hostIdentity"
        case .authentication: "authentication"
        case .unsupportedPlatform: "unsupportedPlatform"
        case .incompatible: "incompatible"
        case .damagedArtifact: "damagedArtifact"
        case .serverFailed: "serverFailed"
        case .busy: "busy"
        case .uncertain: "uncertain"
        case .network: "network"
        case .stalled: "stalled"
        case .uploadTimedOut: "uploadTimedOut"
        case .closed: "closed"
        }
    }

    private static func error(_ kind: String) -> ServerConnectError {
        let owner = OwnerStatus(release: "r", version: "v", protocolVersion: 3, pid: 1, activeRuns: 1, sessions: 0, pendingWork: 0, unfetchedResults: 0)
        return switch kind {
        case "unknownHostKey": .unknownHostKey("")
        case "hostIdentity": .hostIdentity("")
        case "authentication": .authentication("")
        case "incompatible": .incompatible("")
        case "busy": .busy(owner: owner, requested: "s")
        case "uncertain": .uncertain("")
        case "stalled": .stalled("")
        case "closed": .closed("")
        default: .network("")
        }
    }

    // MARK: Fixtures

    @Test func sshFailuresClassify() throws {
        for sample in try recovery().ssh {
            #expect(Self.kind(.ssh(exitStatus: sample.exitStatus, stderr: sample.stderr)) == sample.expect, "\(sample.name)")
        }
    }

    @Test func activationReportsClassify() throws {
        for sample in try recovery().activation {
            #expect(ServerConnectError.activation(sample.report).map(Self.kind) == sample.expect, "\(sample.name)")
        }
    }

    /// Each scenario's outcomes in order, with the delays slept between them and the final state.
    @Test func reconnectScenarios() async throws {
        final class Log: @unchecked Sendable { var delays: [Double] = [] }
        for scenario in try recovery().reconnect {
            var outcomes = scenario.outcomes[...]
            let log = Log()
            let controller = ReconnectController<Int>(
                connect: {
                    let next = outcomes.popFirst() ?? "network"
                    if next == "ok" { return 1 }
                    throw Self.error(next)
                },
                discard: { _ in },
                classify: { $0 as? ServerConnectError ?? .closed("") },
                sleep: { delay in log.delays.append(Double(delay.components.seconds) + Double(delay.components.attoseconds) / 1e18) },
                jitter: { scenario.jitter })
            controller.start()
            for _ in 0..<200 {
                switch controller.state {
                case .connected, .stopped, .needsRetry: break
                default: await Task.yield(); continue
                }
                break
            }
            let final = switch controller.state {
            case .connected: "connected"
            case .stopped: "stopped"
            case .needsRetry: "needsRetry"
            default: "\(controller.state)"
            }
            #expect(final == scenario.expectFinal, "\(scenario.name)")
            #expect(log.delays == scenario.expectDelays, "\(scenario.name)")
        }
    }

    /// Wake skips the wait; Retry after a busy owner tries again; Cancel stops; a lost connection
    /// reconnects at once.
    @Test func wakeRetryCancelAndLoss() async throws {
        var attempts = 0
        var succeed = false
        let controller = ReconnectController<Int>(
            connect: {
                attempts += 1
                if succeed { return attempts }
                throw ServerConnectError.network("down")
            },
            discard: { _ in },
            classify: { $0 as? ServerConnectError ?? .closed("") },
            jitter: { 1 })
        controller.start()
        try await waitFor { if case .waiting = controller.state { true } else { false } }
        #expect(controller.state == .waiting(attempt: 1, delay: .seconds(1), error: .network("down")))
        // The real one-second sleep is cut short by wake.
        succeed = true
        controller.noteWake()
        try await waitFor { controller.state == .connected }
        #expect(attempts == 2)

        controller.connectionLost(HostConnectionError.closed("reset"))
        // Classified as closed: reconnects at once.
        try await waitFor { controller.state == .connected }
        #expect(attempts == 3)

        succeed = false
        controller.connectionLost(ServerConnectError.busy(
            owner: OwnerStatus(release: "a", version: "v", protocolVersion: 3, pid: 1, activeRuns: 1, sessions: 0, pendingWork: 0, unfetchedResults: 0),
            requested: "b"))
        if case .needsRetry = controller.state {} else { Issue.record("expected needsRetry, got \(controller.state)") }
        controller.retry()
        try await waitFor { if case .waiting = controller.state { true } else { false } }
        controller.cancel()
        #expect(controller.state == .cancelled)
        let before = attempts
        try await Task.sleep(for: .seconds(1.3))
        #expect(attempts == before)
    }

    private func waitFor(_ condition: () -> Bool) async throws {
        for _ in 0..<300 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("condition not reached")
    }

    // MARK: Shell contract

    private struct Scratch {
        let home: URL
        let artifacts: URL
    }

    private func scratch() throws -> Scratch {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appending(path: "pre-boot-\(UUID().uuidString.prefix(8))")
        let home = root.appending(path: "home"), artifacts = root.appending(path: "artifacts")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: artifacts, withIntermediateDirectories: true)
        return Scratch(home: home, artifacts: artifacts)
    }

    /// A stand-in server that prints its arguments, with a manifest for `platforms`.
    private func manifest(in folder: URL, platforms: [ServerPlatform], body: String = "echo \"stand-in $1\"") throws -> ServerManifest {
        let data = Data("#!/bin/sh\n\(body)\n".utf8)
        let sha = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        var artifacts: [ServerArtifact] = []
        for platform in platforms {
            let file = "pre-server-\(platform.os)-\(platform.arch)"
            try data.write(to: folder.appending(path: file))
            artifacts.append(ServerArtifact(platform: platform, file: file, sha256: sha, size: data.count,
                                            release: ServerManifest.installID(version: "9.9.9-test", sha256: sha)))
        }
        let manifest = ServerManifest(version: "9.9.9-test", protocolVersion: ServerProtocol.version, artifacts: artifacts)
        try JSONEncoder().encode(manifest).write(to: folder.appending(path: ServerManifest.fileName))
        return manifest
    }

    /// Run `command` the way sshd does: `<login shell> -c <command>`, with `HOME` set.
    private func remote(_ shell: String, _ command: String, home: URL, stdin: Data? = nil) async -> ProcessOutput {
        await ProcessRunner.shared.run(ProcessRequest(executable: shell, arguments: ["-c", command],
                                                      environment: ["HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"],
                                                      stdin: stdin), timeout: 30)
    }

    @Test(arguments: ["/bin/sh", "/bin/bash", "/bin/zsh", "/bin/csh"])
    func installThenReuseThroughLoginShell(_ shell: String) async throws {
        let scratch = try scratch()
        defer { try? FileManager.default.removeItem(at: scratch.home.deletingLastPathComponent()) }
        let manifest = try manifest(in: scratch.artifacts, platforms: [Self.local, ServerPlatform(os: "Linux", arch: "x86_64")])
        let artifacts = try ServerArtifacts(folder: scratch.artifacts)
        let artifact = try #require(manifest.artifact(for: Self.local))
        let connect = ServerBootstrap.connectCommand(manifest)

        // Clean host: nothing installed, nothing executed.
        var output = await remote(shell, connect, home: scratch.home)
        #expect(output.outcome.isSuccess)
        #expect(try ServerBootstrap.parseProbe(output.stdoutText.trimmingCharacters(in: .newlines), manifest: manifest)
                == .missing(artifact, found: nil))

        output = await remote(shell, ServerBootstrap.installCommand(artifact), home: scratch.home, stdin: try artifacts.data(for: artifact))
        try ServerBootstrap.checkInstall(output.stdoutText, exitStatus: output.outcome.exitCode, artifact: artifact)
        let installed = scratch.home.appending(path: ".pre/server/versions/\(artifact.release)/pre-server")
        var info = stat()
        #expect(lstat(installed.path, &info) == 0 && info.st_mode & 0o777 == 0o700)
        #expect(stat(installed.deletingLastPathComponent().path, &info) == 0 && info.st_mode & 0o777 == 0o700)

        // Installed: the probe line, then the server itself runs.
        output = await remote(shell, connect, home: scratch.home)
        let lines = output.stdoutText.split(separator: "\n").map(String.init)
        #expect(try ServerBootstrap.parseProbe(lines[0], manifest: manifest) == .installed(artifact))
        #expect(lines.dropFirst() == ["stand-in bridge"])
        output = await remote(shell, ServerBootstrap.connectCommand(manifest, entry: "mcp"), home: scratch.home)
        #expect(output.stdoutText.hasSuffix("stand-in mcp\n"))
    }

    @Test func damagedCopiesAndUploadsAreRefused() async throws {
        let scratch = try scratch()
        defer { try? FileManager.default.removeItem(at: scratch.home.deletingLastPathComponent()) }
        let manifest = try manifest(in: scratch.artifacts, platforms: [Self.local])
        let artifacts = try ServerArtifacts(folder: scratch.artifacts)
        let artifact = try #require(manifest.artifact(for: Self.local))
        let good = try artifacts.data(for: artifact)
        let connect = ServerBootstrap.connectCommand(manifest)
        let installed = scratch.home.appending(path: ".pre/server/versions/\(artifact.release)/pre-server")

        // A corrupted upload never replaces anything and leaves no temporary file.
        var output = await remote("/bin/sh", ServerBootstrap.installCommand(artifact), home: scratch.home, stdin: good + Data("x".utf8))
        #expect(output.outcome.exitCode == 72)
        #expect(throws: ServerConnectError.self) {
            try ServerBootstrap.checkInstall(output.stdoutText, exitStatus: output.outcome.exitCode, artifact: artifact)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: installed.deletingLastPathComponent().path).isEmpty)

        // A damaged installed copy is reported with its digest and never run.
        output = await remote("/bin/sh", ServerBootstrap.installCommand(artifact), home: scratch.home, stdin: good)
        #expect(output.outcome.isSuccess)
        try Data("#!/bin/sh\necho tampered\n".utf8).write(to: installed)
        output = await remote("/bin/sh", connect, home: scratch.home)
        guard case .missing(_, let found?) = try ServerBootstrap.parseProbe(output.stdoutText.trimmingCharacters(in: .newlines),
                                                                             manifest: manifest) else {
            Issue.record("expected a damaged copy: \(output.stdoutText)"); return
        }
        #expect(found != artifact.sha256)
        #expect(!output.stdoutText.contains("tampered"))

        // A link in its place is not followed.
        try FileManager.default.removeItem(at: installed)
        try FileManager.default.createSymbolicLink(at: installed, withDestinationURL: scratch.artifacts.appending(path: artifact.file))
        output = await remote("/bin/sh", connect, home: scratch.home)
        #expect(try ServerBootstrap.parseProbe(output.stdoutText.trimmingCharacters(in: .newlines), manifest: manifest)
                == .missing(artifact, found: "link"))
        #expect(!output.stdoutText.contains("stand-in"))

        // A linked folder anywhere in the chain (here into a project) is neither run nor written through.
        let project = scratch.home.deletingLastPathComponent().appending(path: "project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let versions = scratch.home.appending(path: ".pre/server/versions")
        try FileManager.default.removeItem(at: versions)
        try FileManager.default.createSymbolicLink(at: versions, withDestinationURL: project)
        output = await remote("/bin/sh", connect, home: scratch.home)
        #expect(try ServerBootstrap.parseProbe(output.stdoutText.trimmingCharacters(in: .newlines), manifest: manifest)
                == .missing(artifact, found: "link"))
        output = await remote("/bin/sh", ServerBootstrap.installCommand(artifact), home: scratch.home, stdin: good)
        #expect(output.outcome.exitCode == 73)
        #expect(throws: ServerConnectError.self) {
            try ServerBootstrap.checkInstall(output.stdoutText, exitStatus: output.outcome.exitCode, artifact: artifact)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: project.path).isEmpty)

        // The client refuses its own damaged artifact before uploading.
        try Data("changed".utf8).write(to: scratch.artifacts.appending(path: artifact.file))
        #expect(throws: ServerConnectError.self) { try artifacts.data(for: artifact) }
    }

    @Test func unsupportedPlatformsAndBadManifests() async throws {
        let scratch = try scratch()
        defer { try? FileManager.default.removeItem(at: scratch.home.deletingLastPathComponent()) }
        let manifest = try manifest(in: scratch.artifacts, platforms: [ServerPlatform(os: "Linux", arch: "aarch64")])
        let output = await remote("/bin/sh", ServerBootstrap.connectCommand(manifest), home: scratch.home)
        #expect(try ServerBootstrap.parseProbe(output.stdoutText.trimmingCharacters(in: .newlines), manifest: manifest)
                == .unsupported(platform: "Darwin/arm64"))
        #expect(!FileManager.default.fileExists(atPath: scratch.home.appending(path: ".pre/server/versions").path))

        // Values that would reach a shell or path are checked when the manifest loads.
        let artifact = try #require(manifest.artifacts.first)
        for bad in [ServerArtifact(platform: artifact.platform, file: "x;rm", sha256: artifact.sha256, size: 1, release: artifact.release),
                    ServerArtifact(platform: artifact.platform, file: "x", sha256: artifact.sha256, size: 1, release: "../evil"),
                    ServerArtifact(platform: ServerPlatform(os: "Linux'", arch: "x"), file: "x", sha256: artifact.sha256, size: 1,
                                   release: artifact.release)] {
            let data = try JSONEncoder().encode(ServerManifest(version: manifest.version, protocolVersion: 3, artifacts: [bad]))
            #expect(throws: ServerConnectError.self) { try ServerManifest.decode(data) }
        }
        // Noise and unknown releases are not mistaken for a probe.
        #expect(throws: ServerConnectError.self) { try ServerBootstrap.parseProbe("Welcome to nuc", manifest: manifest) }
        #expect(throws: ServerConnectError.self) {
            try ServerBootstrap.parseProbe(ServerBootstrap.probePrefix + "platform=Linux/aarch64 release=other installed=none", manifest: manifest)
        }
    }
}
