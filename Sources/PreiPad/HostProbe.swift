#if os(iOS)
import EditorCore
import Foundation
import PreCore
import PreHostClient
import PreSSH
#if canImport(PreGit)
import PreGit
#endif

/// `-PreiPadHostProbe key|run` (simulator checks only, see docs/TEMPORARY.md), driven by
/// scripts/verify-ipad-ssh.sh. `key` writes this iPad's public key to
/// `Library/Application Support/HostProbe/device_key.pub` for the script to authorize on the test
/// hosts. `run` reads `HostProbe/config.json` (hosts, a host for the refused-port check and a
/// variant server build for sharing and upgrading), runs `EmbeddedHostChecks` with the device key
/// and writes `HostProbe/result.json`.
@MainActor
enum HostProbe {
    struct Config: Decodable {
        var hosts: [EmbeddedHostChecks.Host]
        var refusedHost: String
        var user: String
    }

    static var folder: URL { .applicationSupportDirectory.appending(path: "HostProbe", directoryHint: .isDirectory) }

    static func runIfRequested() {
        guard let mode = UserDefaults.standard.string(forKey: "PreiPadHostProbe") else { return }
        Task { @MainActor in
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                if mode == "retrieval" {
                    try checkRetrieval()
                    return
                }
                let key = try DeviceSSHKey.loadOrCreate()
                switch mode {
                case "key":
                    try Data((key.publicKeyLine + "\n").utf8).write(to: folder.appending(path: "device_key.pub"))
                case "run":
                    try await run(key)
                case "transfer":
                    try await runTransfer(key)
                default:
                    break
                }
            } catch {
                try? Data("{\"error\": \"\(error)\"}".utf8).write(to: folder.appending(path: "result.json"))
            }
        }
    }

    /// Device-side file and receipt behavior, independent of host authentication.
    private static func checkRetrieval() throws {
        let scratch = folder.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratch) }
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let local = scratch.appending(path: "file")
        let missing = scratch.appending(path: "deleted")
        let original = Data("one\ntwo\nthree\n".utf8)
        let newer = Data("one\ntwo\nlocal\n".utf8)
        try newer.write(to: local)
        try original.write(to: missing)
        var result = WorktreeChanges(baseline: "base", revision: "first")
        result.files["file"] = .init(before: original, after: Data("host\ntwo\nthree\n".utf8))
        result.files["added"] = .init(before: nil, after: original, afterExecutable: true)
        result.files["deleted"] = .init(before: original, after: nil)
        result.files["../outside"] = .init(before: nil, after: original)
        func preview() throws -> ChangeRetrieval {
            try ChangeRetrieval(result: result, root: scratch, drafts: [:], key: "probe", position: 0, storage: scratch)
        }
        let first = try preview()
        try first.apply(["file"], latest: result, drafts: [:])
        guard try Data(contentsOf: local) == Data("host\ntwo\nlocal\n".utf8) else {
            throw GitSnapshot.Failure.refused("Merge lost local edits.")
        }
        try newer.write(to: local)
        let resumed = try preview()
        guard resumed.items.map(\.id) == ["added", "deleted"] else {
            throw GitSnapshot.Failure.refused("Unexpected remaining paths.")
        }
        try resumed.apply(["added", "deleted"], latest: result, drafts: [:])
        guard try Data(contentsOf: local) == newer, !FileManager.default.fileExists(atPath: missing.path),
              try Data(contentsOf: scratch.appending(path: "added")) == original,
              (try FileManager.default.attributesOfItem(atPath: scratch.appending(path: "added").path)[.posixPermissions] as? Int ?? 0) & 0o100 != 0,
              try preview().items.isEmpty else { throw GitSnapshot.Failure.refused("Unexpected retrieval result.") }
        try Data("retrieval and executable mode passed".utf8).write(to: folder.appending(path: "retrieval.txt"))
    }

    private static func run(_ key: SSHClientKey) async throws {
        let result = folder.appending(path: "result.json")
        try? FileManager.default.removeItem(at: result)
        let config = try JSONDecoder().decode(Config.self, from: Data(contentsOf: folder.appending(path: "config.json")))
        let artifacts = try ServerArtifacts.bundled()
        let variant = try ServerArtifacts(folder: folder.appending(path: "variant"))
        let scratch = folder.appending(path: "scratch")
        let log: (String) -> Void = { NSLog("[HostProbe] %@", $0) }
        var reports: [EmbeddedHostChecks.Report] = []
        for host in config.hosts {
            reports.append(await EmbeddedHostChecks.run(host, key: key, artifacts: artifacts, variant: variant, scratch: scratch, log: log))
        }
        reports.append(await EmbeddedHostChecks.network(user: config.user, refusedHost: config.refusedHost, key: key,
                                                        artifacts: artifacts, scratch: scratch, log: log))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(reports).write(to: result)
    }

    struct TransferHostResult: Codable {
        var host: String
        var emptyCheckout: String, emptyFolder: String
        var emptyWorktree: String
        var checkout: String, folder: String
        var worktree: String
        var incrementalWorktree: String
        var snapshot: String
        var head: String
        var coldBytes: Int
        var repeatBytes: Int
        var incrementalBytes: Int
        var corruptRefused: Bool
        var localUnchanged: Bool
    }

    private static func runTransfer(_ key: SSHClientKey) async throws {
        #if canImport(PreGit)
        let resultFile = folder.appending(path: "transfer-result.json")
        try? FileManager.default.removeItem(at: resultFile)
        let config = try JSONDecoder().decode(Config.self, from: Data(contentsOf: folder.appending(path: "config.json")))
        let artifacts = try ServerArtifacts.bundled()
        let knownHosts = KnownHostsFile(url: folder.appending(path: "known_hosts"))
        let fm = FileManager.default

        let sig = GitSignature(name: "T", email: "t@example.com")
        let emptyDir = folder.appending(path: "ipad-empty-\(UUID().uuidString.prefix(6))")
        let repoDir = folder.appending(path: "ipad-app-\(UUID().uuidString.prefix(6))")
        defer {
            try? fm.removeItem(at: emptyDir)
            try? fm.removeItem(at: repoDir)
        }

        // 1. Newly initialized repository with staged + untracked, no commits.
        try fm.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        try EmbeddedGitTransfer.initialize(emptyDir)
        try Data("x\n".utf8).write(to: emptyDir.appending(path: "x.txt"))
        try Data("y\n".utf8).write(to: emptyDir.appending(path: "y.txt"))
        try GitRepository.open(at: emptyDir).stage(["x.txt"])
        let emptyPreview = try EmbeddedGitTransfer.preview(workspace: emptyDir)
        let emptyBaseline = try EmbeddedGitTransfer.capture(emptyPreview, untracked: ["y.txt"])

        // 2. Repository with history, partial staging, rename, deletion, untracked, ignored, .pre, draft, external symlink.
        try fm.createDirectory(at: repoDir, withIntermediateDirectories: true)
        let repo = try GitRepository.create(at: repoDir, initialBranch: "main")
        func writeFile(_ text: String, _ rel: String) throws {
            let url = repoDir.appending(path: rel)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        try writeFile("a1\n", "a.txt")
        try writeFile("b1\n", "b.txt")
        try writeFile("old\n", "old.txt")
        try writeFile("gone\n", "gone.txt")
        try writeFile("s3cret\n", "docs/secret.txt")
        try writeFile("build/\n", ".gitignore")
        try fm.createSymbolicLink(atPath: repoDir.appending(path: "link-out").path, withDestinationPath: "../outside.txt")
        try repo.stage(["a.txt", "b.txt", "old.txt", "gone.txt", "docs/secret.txt", ".gitignore", "link-out"])
        _ = try repo.commit(message: "one", author: sig)
        try fm.removeItem(at: repoDir.appending(path: "docs/secret.txt"))
        try repo.stage(["docs/secret.txt"])
        _ = try repo.commit(message: "two", author: sig)
        try writeFile("a2\n", "a.txt")
        try repo.stage(["a.txt"])
        _ = try repo.commit(message: "three", author: sig)

        // Working changes: partial stage on b.txt, rename old.txt -> new.txt, delete gone.txt, untracked, ignored, .pre.
        try writeFile("b2\n", "b.txt")
        try repo.stage(["b.txt"])
        try writeFile("b3\n", "b.txt")
        try fm.moveItem(at: repoDir.appending(path: "old.txt"), to: repoDir.appending(path: "new.txt"))
        try repo.stage(["old.txt", "new.txt"])
        try fm.removeItem(at: repoDir.appending(path: "gone.txt"))
        try writeFile("keep\n", "keep.txt")
        try writeFile("skip\n", "skip.txt")
        try writeFile("obj\n", "build/out.o")
        try writeFile("{}\n", ".pre/settings.json")

        let statusBefore = try repo.status()
        let preview = try EmbeddedGitTransfer.preview(workspace: repoDir, drafts: ["a.txt", "build/out.o"])
        let summary = try EmbeddedGitTransfer.summary(of: preview)
        guard preview.problems.isEmpty, summary.commits == 3, summary.unpushed == 3,
              preview.drafts == ["a.txt"], summary.externalLinks == ["link-out"] else {
            throw GitSnapshot.Failure.refused("unexpected iPad preview: problems=\(preview.problems) commits=\(summary.commits) drafts=\(preview.drafts) links=\(summary.externalLinks)")
        }
        let baseline = try EmbeddedGitTransfer.capture(preview, untracked: ["keep.txt"], drafts: ["a.txt": Data("a-draft\n".utf8)])

        var results: [TransferHostResult] = []
        for host in config.hosts {
            let dest = EmbeddedSSHDestination(user: host.user, host: host.host, port: host.port, key: key, trustedKeys: knownHosts)
            if knownHosts.entries(for: dest.keyName).isEmpty {
                let offer = try await EmbeddedSSHTransport.fetchHostKey(user: host.user, host: host.host, port: host.port)
                try knownHosts.trust(offer)
            }
            let transport = EmbeddedSSHTransport(dest)

            // Empty history repo
            let emptyWorkspace = Identity<Workspace>()
            let emptyConn = try await HostConnection.open(over: transport, artifacts: artifacts, workspace: emptyWorkspace)
            let emptyReport = try await emptyConn.send(emptyBaseline, folder: "~/pre-ipad-probe-empty") { haves in
                try EmbeddedGitTransfer.bundle(emptyBaseline, excluding: haves, root: emptyDir)
            }
            let emptyWT = try await emptyConn.prepare(Worktree(workspace: emptyWorkspace, host: .init()), baseline: emptyBaseline).path
            emptyConn.close()

            // Full repo: cold, repeat (0 bytes), corrupt (refused), incremental
            let workspace = Identity<Workspace>()
            let conn = try await HostConnection.open(over: transport, artifacts: artifacts, workspace: workspace)
            let cold = try await conn.send(baseline, folder: "~/pre-ipad-probe-app") { haves in
                try EmbeddedGitTransfer.bundle(baseline, excluding: haves, root: repoDir)
            }
            let wt = try await conn.prepare(Worktree(workspace: workspace, host: .init()), baseline: baseline).path

            let repeated = try await conn.send(baseline, folder: "~/pre-ipad-probe-app") { haves in
                try EmbeddedGitTransfer.bundle(baseline, excluding: haves, root: repoDir)
            }

            // Corrupt bundle check
            var corruptRefused = false
            do {
                let badTransfer = UUID()
                let fake = Data("# v2 git bundle\ncorrupt".utf8)
                try await conn.call(.upload(transfer: badTransfer, chunk: fake))
                _ = try await conn.call(.importSnapshot(transfer: badTransfer, baseline: baseline, size: fake.count, folder: "~/pre-ipad-probe-app"))
            } catch {
                corruptRefused = true
            }

            // Incremental edit
            try writeFile("b4\n", "b.txt")
            let editedPreview = try EmbeddedGitTransfer.preview(workspace: repoDir)
            let editedBaseline = try EmbeddedGitTransfer.capture(editedPreview)
            let inc = try await conn.send(editedBaseline, folder: "~/pre-ipad-probe-app") { haves in
                try EmbeddedGitTransfer.bundle(editedBaseline, excluding: haves, root: repoDir)
            }
            let incWT = try await conn.prepare(Worktree(workspace: workspace, host: .init()), baseline: editedBaseline).path
            conn.close()

            // Restore b.txt so second host sees the same state
            try writeFile("b3\n", "b.txt")
            let statusAfter = try repo.status()
            results.append(TransferHostResult(
                host: host.name,
                emptyCheckout: emptyReport.project.path, emptyFolder: emptyReport.project.folder,
                emptyWorktree: emptyWT,
                checkout: cold.project.path, folder: cold.project.folder,
                worktree: wt,
                incrementalWorktree: incWT,
                snapshot: baseline.snapshot.value,
                head: baseline.head?.value ?? "",
                coldBytes: cold.bytes,
                repeatBytes: repeated.bytes,
                incrementalBytes: inc.bytes,
                corruptRefused: corruptRefused,
                localUnchanged: statusAfter == statusBefore
            ))
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(results).write(to: resultFile)
        #else
        throw GitSnapshot.Failure.refused("PreGit is not compiled into this build.")
        #endif
    }
}
#endif
