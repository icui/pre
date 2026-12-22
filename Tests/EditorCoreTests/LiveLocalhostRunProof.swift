import Darwin
import EditorCore
import Foundation
import Testing

/// Opt-in proof over real localhost SSH (`PRE_LIVE_SSH=1`, step 38). Needs Remote Login, the
/// key `~/.ssh/pre_localhost_ed25519` authorized for localhost, and `scripts/package-server.sh`
/// having packaged `build/server`. Sends a snapshot, disconnects while a fixture run edits a file,
/// reattaches, reviews and applies; then rejection and a concurrent local edit. Prints
/// `[PROOF]` timing and byte lines on a clone of this repository.
@MainActor
@Suite("Live localhost run proof", .serialized)
struct LiveLocalhostRunProof {
    static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    nonisolated static let enabled = ProcessInfo.processInfo.environment["PRE_LIVE_SSH"] == "1"

    private let scratch: URL
    private let destination: SSHDestination

    init() throws {
        scratch = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath()
            .appending(path: "pre-proof-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let knownHosts = scratch.appending(path: "known_hosts")
        if Self.enabled { try SSHDestination.writeLocalhostKnownHosts(to: knownHosts) }
        destination = SSHDestination(
            user: NSUserName(), host: "localhost",
            identityFile: NSHomeDirectory() + "/.ssh/pre_localhost_ed25519",
            knownHostsFile: knownHosts.path)
    }

    /// What `scripts/package-server.sh` packaged.
    static func artifacts() throws -> ServerArtifacts {
        try ServerArtifacts(folder: repoRoot.appending(path: "build/server"))
    }

    /// A disposable clone of this repository: representative history, files and size.
    private func cloneRepository() async throws -> URL {
        let repo = scratch.appending(path: "repo-\(UUID().uuidString.prefix(6))")
        try await sh("git", "clone", "--quiet", "--no-hardlinks", Self.repoRoot.path, repo.path)
        return repo
    }

    @discardableResult
    private func sh(_ args: String..., in folder: URL? = nil) async throws -> String {
        let output = await ProcessRunner.shared.run(ProcessRequest(executable: args[0], arguments: Array(args.dropFirst()),
                                                                   workingDirectory: folder), timeout: 120)
        guard output.outcome.isSuccess else { throw SnapshotTransfer.Failure.git(output.stderrText) }
        return output.stdoutText
    }

    private func append(_ text: String, to file: URL) throws {
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }

    private func tree(_ workspace: Identity<Workspace>) -> Worktree {
        Worktree(workspace: workspace, host: .init())
    }

    /// Fixture: wait, then append a line to `file` in the host checkout.
    private static func fixture(_ file: String, wait: Double) -> [String] {
        ["/bin/sh", "-c", "echo started; sleep \(wait); printf 'Edited on the host by the run.\\n' >> \"$1\"; echo done", "sh", file]
    }

    private func waitForFinish(_ connection: HostConnection, run: ProcessRunID) async throws -> [ExecutionEvent] {
        var events: [ExecutionEvent] = []
        var finished = false
        connection.onEvent = { id, event in
            guard id == run else { return }
            events.append(event)
            if case .finished = event { finished = true }
        }
        let info = try await connection.call(.attach(run: run))
        let deadline = Date().addingTimeInterval(30)
        while !finished, Date() < deadline { try await Task.sleep(for: .milliseconds(50)) }
        _ = info
        return events
    }

    @Test(.enabled(if: enabled), .timeLimit(.minutes(5)))
    func applyAfterReconnectThenRejectAndConcurrentEdit() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        let repo = try await cloneRepository()
        let file = "DESIGN.md"
        let fileURL = repo.appending(path: file)
        let workspace = Identity<Workspace>()

        // Content changed after the preview, with the same M status, is refused.
        try append("Previewed.\n", to: fileURL)
        let stale = try await GitTransfer.preview(workspace: repo)
        try append("Edited after the preview.\n", to: fileURL)
        await #expect(throws: SnapshotTransfer.Failure.refused("Files changed after the preview. Preview again.")) {
            try await GitTransfer.capture(stale)
        }

        // Approve one tracked edit.
        try append("Local edit before the run.\n", to: fileURL)
        let plan = try await GitTransfer.preview(workspace: repo)
        #expect(plan.unstaged == [GitTransfer.Change(status: "M", path: file)] && plan.staged.isEmpty)
        let snapshot = try await GitTransfer.capture(plan)
        #expect(try await SnapshotTransfer.state(repo) == plan.state)

        var connection = try await HostConnection.open(destination, artifacts: try Self.artifacts(), workspace: workspace)
        let project = try await connection.send(snapshot, project: "pre", root: repo).project
        defer { Self.forget(project) }
        let worktree = tree(workspace)
        _ = try await connection.prepare(worktree, baseline: snapshot)
        guard case .run(let started) = try await connection.call(.start(worktree: worktree, argv: Self.fixture(file, wait: 2))) else {
            Issue.record("start failed"); return
        }
        // Disconnect while it runs. A retried start on the same checkout never runs twice.
        connection.close()
        try await Task.sleep(for: .milliseconds(300))
        connection = try await HostConnection.open(destination, artifacts: try Self.artifacts(), workspace: workspace)
        await #expect(throws: HostConnectionError.failure(.worktreeInUse)) {
            try await connection.call(.start(worktree: worktree, argv: Self.fixture(file, wait: 0)))
        }
        guard case .runs(let listed) = try await connection.call(.runs) else { Issue.record("runs"); return }
        #expect(listed.map(\.run.id) == [started.run.id])

        let events = try await waitForFinish(connection, run: started.run.id)
        let output = events.compactMap { if case .output(.stdout, let data) = $0 { String(decoding: data, as: UTF8.self) } else { nil } }.joined()
        #expect(output == "started\ndone\n")
        #expect(events.last == .finished(.exited(0)))

        let result = try await connection.retrieveResult(started.run.id, root: repo)
        let patch = try await SnapshotTransfer.patch(result, root: repo)
        #expect(patch.contains("+Edited on the host by the run."))
        #expect(!patch.contains("+Local edit before the run."))
        guard case .ready = try await SnapshotTransfer.check(result, baseline: snapshot, root: repo) else {
            Issue.record("expected ready"); return
        }
        #expect(try await SnapshotTransfer.apply(result, baseline: snapshot, root: repo) == [file])
        let applied = try String(contentsOf: fileURL, encoding: .utf8)
        #expect(applied.hasSuffix("Local edit before the run.\nEdited on the host by the run.\n"))
        #expect(applied.components(separatedBy: "Edited on the host by the run.").count == 2)
        #expect(try await SnapshotTransfer.check(result, baseline: snapshot, root: repo) == .alreadyApplied)
        await #expect(throws: SnapshotTransfer.Failure.self) { try await SnapshotTransfer.apply(result, baseline: snapshot, root: repo) }
        // No index, HEAD, branch, tag, remote or remote-configuration change.
        #expect(try await SnapshotTransfer.state(repo) == plan.state)

        // Rejection: nothing written, private refs dropped.
        let rejectPlan = try await GitTransfer.preview(workspace: repo)
        let rejectSnapshot = try await GitTransfer.capture(rejectPlan)
        let rejectBytes = try await connection.send(rejectSnapshot, project: "pre", root: repo).bytes
        let rejectTree = tree(workspace)
        _ = try await connection.prepare(rejectTree, baseline: rejectSnapshot)
        guard case .run(let rejectRun) = try await connection.call(.start(worktree: rejectTree, argv: Self.fixture(file, wait: 0.2))) else {
            Issue.record("start failed"); return
        }
        _ = try await waitForFinish(connection, run: rejectRun.run.id)
        let rejected = try await connection.retrieveResult(rejectRun.run.id, root: repo)
        let before = try Data(contentsOf: fileURL)
        await SnapshotTransfer.release(run: rejectRun.run.id, baseline: rejectSnapshot, root: repo)
        #expect(try Data(contentsOf: fileURL) == before)
        #expect(try await sh("git", "for-each-ref", SnapshotTransfer.resultRef(rejectRun.run.id), in: repo).isEmpty)
        _ = rejected
        print("[PROOF] incremental snapshot after apply: \(rejectBytes) bytes")

        // A concurrent local edit: refused, both versions kept.
        let racePlan = try await GitTransfer.preview(workspace: repo)
        let raceSnapshot = try await GitTransfer.capture(racePlan)
        _ = try await connection.send(raceSnapshot, project: "pre", root: repo).bytes
        let raceTree = tree(workspace)
        _ = try await connection.prepare(raceTree, baseline: raceSnapshot)
        guard case .run(let raceRun) = try await connection.call(.start(worktree: raceTree, argv: Self.fixture(file, wait: 1))) else {
            Issue.record("start failed"); return
        }
        try append("Concurrent local edit.\n", to: fileURL)
        _ = try await waitForFinish(connection, run: raceRun.run.id)
        let raced = try await connection.retrieveResult(raceRun.run.id, root: repo)
        guard case .changedBase(let reasons) = try await SnapshotTransfer.check(raced, baseline: raceSnapshot, root: repo) else {
            Issue.record("expected changed base"); return
        }
        #expect(reasons == ["\(file) changed locally since the snapshot."])
        let local = try Data(contentsOf: fileURL)
        await #expect(throws: SnapshotTransfer.Failure.self) { try await SnapshotTransfer.apply(raced, baseline: raceSnapshot, root: repo) }
        #expect(try Data(contentsOf: fileURL) == local)
        #expect(String(decoding: local, as: UTF8.self).hasSuffix("Concurrent local edit.\n"))
        #expect(try await sh("git", "rev-parse", SnapshotTransfer.resultRef(raceRun.run.id), in: repo)
            .hasPrefix(raced.result.value))
        #expect(try await sh("git", "show", "\(raced.result.value):\(file)", in: repo)
            .hasSuffix("Edited on the host by the run.\n"))
        #expect(try await SnapshotTransfer.state(repo) == plan.state)
        connection.close()
    }

    /// Cold: a new workspace, so the host has no objects. Warm: the same workspace again, with
    /// its previous snapshot as a base and the SSH and owner already started once.
    @Test(.enabled(if: enabled), .timeLimit(.minutes(10)))
    func baselineTimings() async throws {
        defer { try? FileManager.default.removeItem(at: scratch) }
        let repo = try await cloneRepository()
        let files = try await sh("git", "ls-files", in: repo).split(separator: "\n").count
        let size = try await sh("git", "count-objects", "-vH", in: repo)
            .split(separator: "\n").first { $0.hasPrefix("size-pack") } ?? ""
        print("[PROOF] checkout: \(files) tracked files, \(size)")

        for edit in [false, true] {
            let workspace = Identity<Workspace>()
            for temperature in ["cold", "warm"] {
                if edit { try append("Edit \(temperature).\n", to: repo.appending(path: "DESIGN.md")) }
                let clock = ContinuousClock()
                var marks: [(String, Duration)] = []
                var last = clock.now
                func mark(_ name: String) { let now = clock.now; marks.append((name, now - last)); last = now }

                let plan = try await GitTransfer.preview(workspace: repo); mark("preview")
                let snapshot = try await GitTransfer.capture(plan); mark("capture")
                let connection = try await HostConnection.open(destination, artifacts: try Self.artifacts(), workspace: workspace); mark("connect")
                let report = try await connection.send(snapshot, project: "pre", root: repo); mark("transfer")
                let bundle = report.bytes
                let worktree = tree(workspace)
                _ = try await connection.prepare(worktree, baseline: snapshot); mark("prepare")
                guard case .run(let run) = try await connection.call(.start(worktree: worktree, argv: ["/usr/bin/true"])) else {
                    Issue.record("start failed"); return
                }
                _ = try await waitForFinish(connection, run: run.run.id); mark("run")
                let result = try await connection.retrieveResult(run.run.id, root: repo); mark("retrieve")
                _ = try await SnapshotTransfer.check(result, baseline: snapshot, root: repo); mark("check")
                let total = marks.reduce(Duration.zero) { $0 + $1.1 }
                let phases = marks.map { "\($0.0) \(Self.ms($0.1))" }.joined(separator: ", ")
                print("[PROOF] \(edit ? "one-file edit" : "unchanged") \(temperature): total \(Self.ms(total)); \(phases); "
                      + "bundle \(bundle) B, result \(result.bundle.count) B, ssh sent \(connection.bytesSent) B, "
                      + "received \(connection.bytesReceived) B")
                connection.close()
                await SnapshotTransfer.release(run: run.run.id, baseline: snapshot, root: repo)
                if temperature == "warm" { Self.forget(report.project) }
            }
        }
    }

    /// Remove a host checkout this proof made (it runs on this account) and its registration.
    static func forget(_ project: HostProject) {
        try? FileManager.default.removeItem(atPath: project.path)
        try? FileManager.default.removeItem(atPath: project.path + "-worktrees")
        let registry = URL(fileURLWithPath: NSHomeDirectory() + "/.pre/workspaces.json")
        guard let data = try? Data(contentsOf: registry),
              var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let projects = object["projects"] as? [[String: Any]] else { return }
        object["projects"] = projects.filter { $0["path"] as? String != project.path }
        if let updated = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) {
            try? updated.write(to: registry, options: .atomic)
        }
    }

    private static func ms(_ duration: Duration) -> String {
        let (seconds, attoseconds) = duration.components
        return "\(seconds * 1000 + attoseconds / 1_000_000_000_000_000) ms"
    }
}
