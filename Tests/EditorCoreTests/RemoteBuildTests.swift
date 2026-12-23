import Darwin
import Foundation
import PreCore
import PreExecution
import PreHostClient
@testable import EditorCore
@testable import PreServer
import Testing

@Suite(.serialized)
@MainActor
struct RemoteBuildTests {
    private let home = FileManager.default.temporaryDirectory
        .appendingPathComponent("pre-rb-\(UUID().uuidString.prefix(8))").path

    private func git(_ args: String..., in folder: String) async throws -> String {
        let output = await ProcessRunner.shared.run(ProcessRequest(
            executable: "/usr/bin/git", arguments: Array(args), workingDirectory: URL(fileURLWithPath: folder),
            environmentAdditions: ["GIT_AUTHOR_NAME": "T", "GIT_AUTHOR_EMAIL": "t@t",
                                   "GIT_COMMITTER_NAME": "T", "GIT_COMMITTER_EMAIL": "t@t"]))
        guard output.outcome.isSuccess else { throw ServerFailure.git(message: output.stderrText) }
        return output.stdoutText
    }

    private func makeRepo(_ name: String, files: [String: String]) async throws -> URL {
        let repo = URL(fileURLWithPath: home + "/" + name)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try await git("init", "--quiet", "--initial-branch=main", in: repo.path)
        for (rel, content) in files {
            let url = repo.appending(path: rel)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(content.utf8).write(to: url)
        }
        try await git("add", "-A", in: repo.path)
        try await git("commit", "--quiet", "-m", "initial", in: repo.path)
        return repo
    }

    private func mtime(_ path: String) -> timespec? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return info.st_mtimespec
    }

    private func waitForFinish(_ connection: HostConnection, run id: ProcessRunID) async throws -> (String, ProcessOutcome) {
        var output = ""
        var finished: ProcessOutcome?
        connection.onEvent = { run, event in
            guard run == id else { return }
            switch event {
            case .output(_, let data), .pty(let data): output += String(decoding: data, as: UTF8.self)
            case .finished(let outcome): finished = outcome
            }
        }
        _ = try await connection.call(.attach(run: id, after: 0))
        for _ in 0..<200 where finished == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        let outcome = try #require(finished)
        // Acknowledge completion so the host clears unfetchedResults and doesn't block upgrades.
        _ = try? await connection.call(.stop(run: id))
        return (output, outcome)
    }

    // MARK: Reusable build worktree, cache preservation, concurrent builds, edit protection

    @Test func reusableBuildWorktreePreservesCachesMtimesAndProtectsEdits() async throws {
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: home) }
        let runtime = try RuntimeDirectory.prepare(home: home)
        let owner = try #require(try ServerOwner.start(runtime: runtime, home: home, release: "test-1"))
        defer { owner.shutdown() }
        let store = ProjectStore(home: home, uid: getuid())
        let workspace = Identity<Workspace>()
        let repo = try await makeRepo("app", files: [
            ".gitignore": ".build/\n",
            "a.txt": "alpha\n",
            "b.txt": "beta\n"
        ])

        func sendBaseline() async throws -> GitBaseline {
            let baseline = try await GitTransfer.capture(try await GitTransfer.preview(workspace: repo))
            let haves = try await store.haves(workspace)
            let bundle = try await GitTransfer.bundle(baseline, excluding: haves, root: repo) ?? Data()
            let transfer = UUID()
            if !bundle.isEmpty { try store.append(bundle, to: transfer, in: workspace) }
            _ = try await store.importSnapshot(transfer, baseline: baseline, size: bundle.count, name: "app",
                                                 in: workspace, keeping: [])
            return baseline
        }

        // 1. First reusable prepare creates a fresh worktree.
        let b1 = try await sendBaseline()
        let p1 = try await store.prepare(Worktree(workspace: workspace, host: .init()), snapshot: b1.snapshot, reusable: true)
        #expect(!p1.reused)
        // Populate an ignored build cache inside the worktree.
        let cacheDir = p1.path + "/.build"
        try FileManager.default.createDirectory(atPath: cacheDir, withIntermediateDirectories: true)
        try Data("cached-obj\n".utf8).write(to: URL(fileURLWithPath: cacheDir + "/cache.o"))
        let aMtime1 = try #require(mtime(p1.path + "/a.txt"))
        let bMtime1 = try #require(mtime(p1.path + "/b.txt"))

        // 2. Unchanged rebuild reuses the same worktree, preserves cache, touches 0 source files.
        try await Task.sleep(for: .milliseconds(50))
        let p2 = try await store.prepare(Worktree(workspace: workspace, host: .init()), snapshot: b1.snapshot, reusable: true)
        #expect(p2.reused && p2.path == p1.path && p2.worktree.id == p1.worktree.id)
        #expect(try String(contentsOfFile: cacheDir + "/cache.o", encoding: .utf8) == "cached-obj\n")
        let aMtime2 = try #require(mtime(p2.path + "/a.txt"))
        let bMtime2 = try #require(mtime(p2.path + "/b.txt"))
        #expect(aMtime1.tv_sec == aMtime2.tv_sec && aMtime1.tv_nsec == aMtime2.tv_nsec)
        #expect(bMtime1.tv_sec == bMtime2.tv_sec && bMtime1.tv_nsec == bMtime2.tv_nsec)

        // 3. One-file edit rebuild reuses the worktree, preserves cache, touches ONLY the changed file.
        try await Task.sleep(for: .milliseconds(50))
        try Data("alpha-v2\n".utf8).write(to: repo.appending(path: "a.txt"))
        let b2 = try await sendBaseline()
        let p3 = try await store.prepare(Worktree(workspace: workspace, host: .init()), snapshot: b2.snapshot, reusable: true)
        #expect(p3.reused && p3.path == p1.path)
        #expect(try String(contentsOfFile: p3.path + "/a.txt", encoding: .utf8) == "alpha-v2\n")
        #expect(try String(contentsOfFile: cacheDir + "/cache.o", encoding: .utf8) == "cached-obj\n")
        let bMtime3 = try #require(mtime(p3.path + "/b.txt"))
        #expect(bMtime1.tv_sec == bMtime3.tv_sec && bMtime1.tv_nsec == bMtime3.tv_nsec)

        // 4. Concurrent build while p1 is leased allocates a fresh worktree.
        let lease = try store.begin(ProcessRunID(), label: "build-1", in: p3.worktree)
        let pConcurrent = try await store.prepare(Worktree(workspace: workspace, host: .init()), snapshot: b2.snapshot, reusable: true)
        #expect(!pConcurrent.reused && pConcurrent.path != p1.path)
        withExtendedLifetime(lease) {}

        // 5. Unexpected host edit in p1 protects it from reuse; next prepare allocates fresh worktree.
        try Data("host-hand-edit\n".utf8).write(to: URL(fileURLWithPath: p1.path + "/b.txt"))
        // Mark pConcurrent non-clean too so we verify neither dirty worktree is reused.
        try Data("other-edit\n".utf8).write(to: URL(fileURLWithPath: pConcurrent.path + "/b.txt"))
        let pFresh = try await store.prepare(Worktree(workspace: workspace, host: .init()), snapshot: b2.snapshot, reusable: true)
        #expect(!pFresh.reused && pFresh.path != p1.path && pFresh.path != pConcurrent.path)
        #expect(try String(contentsOfFile: p1.path + "/b.txt", encoding: .utf8) == "host-hand-edit\n")
        #expect(try String(contentsOfFile: pFresh.path + "/b.txt", encoding: .utf8) == "beta\n")
    }

    // MARK: Explicit live worktree build preserves agent edits and captures starting revision

    @Test func explicitLiveWorktreeBuildPreservesEditsAndCapturesStartSnapshot() async throws {
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: home) }
        let runtime = try RuntimeDirectory.prepare(home: home)
        let owner = try #require(try ServerOwner.start(runtime: runtime, home: home, release: "test-1"))
        defer { owner.shutdown() }
        let store = ProjectStore(home: home, uid: getuid())
        let workspace = Identity<Workspace>()
        let repo = try await makeRepo("agent-proj", files: ["main.txt": "original\n"])
        let baseline = try await GitTransfer.capture(try await GitTransfer.preview(workspace: repo))
        let bundle = try #require(try await GitTransfer.bundle(baseline, excluding: [], root: repo))
        let transfer = UUID()
        try store.append(bundle, to: transfer, in: workspace)
        _ = try await store.importSnapshot(transfer, baseline: baseline, size: bundle.count, name: "agent-proj",
                                             in: workspace, keeping: [])

        // Prepare a worktree, then simulate an agent edit in place.
        let agentTree = Worktree(workspace: workspace, host: .init())
        let prepared = try await store.prepare(agentTree, snapshot: baseline.snapshot, reusable: false)
        try Data("agent-edit\n".utf8).write(to: URL(fileURLWithPath: prepared.path + "/main.txt"))
        try Data("agent-new\n".utf8).write(to: URL(fileURLWithPath: prepared.path + "/agent.txt"))

        // Start a build directly in the existing worktree via a fresh ServerOwner (simulating live join).
        let starting = try await store.captureStartingState(at: prepared.path, in: workspace)
        #expect(starting != baseline.snapshot)
        // Verify agent edits were never cleaned or reset.
        #expect(try String(contentsOfFile: prepared.path + "/main.txt", encoding: .utf8) == "agent-edit\n")
        #expect(try String(contentsOfFile: prepared.path + "/agent.txt", encoding: .utf8) == "agent-new\n")
    }

    // MARK: Diagnostic path mapping and stale-revision flagging

    @Test func diagnosticMappingAndStaleFlagging() throws {
        let localRoot = URL(fileURLWithPath: home + "/workspace", isDirectory: true)
        let srcFile = localRoot.appending(path: "Sources/App.swift")
        try FileManager.default.createDirectory(at: srcFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("let x = 1\n".utf8).write(to: srcFile)
        defer { try? FileManager.default.removeItem(atPath: home) }

        let remoteRoot = "/home/dev/Pre Workspaces/workspace-worktrees/.pre/abcd1234"
        let mapping = OutputPathMapping(remoteRoot: remoteRoot, localRoot: localRoot)
        let runID = ProcessRunID()
        var output = TaskRunOutput(runID: runID, entryID: "build:1", taskLabel: "Build",
                                   workingDirectory: localRoot, workspaceRoot: localRoot, pathMapping: mapping)
        let compilerOutput = """
        \(remoteRoot)/Sources/App.swift:12:5: error: cannot find 'foo' in scope
        /usr/include/stdio.h:42:1: note: host system header should not map locally
        Sources/App.swift:20:3: warning: unused variable
        """
        let found = output.receive(.output(.stderr, Data((compilerOutput + "\n").utf8)))
        #expect(found.count == 2)
        #expect(found[0].fileURL == FileNode.canonical(srcFile) && found[0].line == 12 && found[0].column == 5 && found[0].severity == .error)
        #expect(found[1].fileURL == FileNode.canonical(srcFile) && found[1].line == 20 && found[1].column == 3 && found[1].severity == .warning)

        var problems = WindowProblems()
        problems.append(found, for: "build:1", taskLabel: "Build")
        #expect(problems.all.allSatisfy { !$0.isStale })
        problems.updateStaleFiles([srcFile], for: "build:1")
        #expect(problems.all.allSatisfy { $0.isStale })
    }

    // MARK: HostTask PATH resolution, shell mode, relative cwd validation and process-group cancellation

    @Test func hostTaskResolvesCwdAndCancelsProcessGroup() async throws {
        let dir = URL(fileURLWithPath: home + "/task-wt", isDirectory: true)
        let sub = dir.appending(path: "sub", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: home) }

        #expect(throws: (any Error).self) {
            _ = try HostTask.resolveWorkingDirectory("../escape", in: dir.path)
        }
        #expect(throws: HostTask.Failure.self) {
            _ = try HostTask.resolveWorkingDirectory("/tmp", in: dir.path)
        }
        let resolvedSub = try HostTask.resolveWorkingDirectory("sub", in: dir.path)
        #expect(resolvedSub.hasSuffix("/sub"))

        let lease = try #require(WorktreeLease.take(on: dir.path))
        let env = HostEnvironment.fallback(home: home, shell: "/bin/sh")
        // Spawn a parent that starts a child in the same process group, then cancel.
        let pidFile = dir.path + "/child.pid"
        let spec = RemoteTaskSpec(
            label: "cancel-test",
            command: "sleep 30 & echo $! > '\(pidFile)'; echo ready; wait",
            shell: true
        )
        let task = try HostTask(spec: spec, worktreePath: dir.path, worktreeID: "wt1", home: home,
                                baseEnvironment: env, lease: lease)
        var stdout = ""
        var outcome: ProcessOutcome?
        task.onOutput = { _, data in stdout += String(decoding: data, as: UTF8.self) }
        task.onExit = { outcome = $0 }

        for _ in 0..<100 where !stdout.contains("ready") {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(stdout.contains("ready"))
        task.cancel()
        for _ in 0..<200 where outcome == nil {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(outcome == .cancelled)
        if let pidStr = try? String(contentsOfFile: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           let childPID = pid_t(pidStr) {
            try await Task.sleep(for: .milliseconds(100))
            #expect(kill(childPID, 0) != 0 && errno == ESRCH)
        }
    }

    // MARK: Review regression tests (shell args, concurrent prepare reservation, live startSnapshot, stubborn child escalation, HostTaskStore)

    @Test func reviewRegressionsShellArgsReservationLiveSnapshotAndEscalation() async throws {
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: home) }
        let runtime = try RuntimeDirectory.prepare(home: home)
        let owner = try #require(try ServerOwner.start(runtime: runtime, home: home, release: "test-rev"))
        defer { owner.shutdown() }

        let dir = URL(fileURLWithPath: home + "/shell-wt", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let lease = try #require(WorktreeLease.take(on: dir.path))
        let env = HostEnvironment.fallback(home: home, shell: "/bin/sh")

        // 1. Remote shell: true task passes args through (matching local TaskResolver).
        do {
            let spec = RemoteTaskSpec(label: "echo-args", command: "printf '%s|%s'", args: ["one", "two three"], shell: true)
            let task = try HostTask(spec: spec, worktreePath: dir.path, worktreeID: "wt1", home: home,
                                    baseEnvironment: env, lease: lease)
            var out = ""
            var done: ProcessOutcome?
            task.onOutput = { _, d in out += String(decoding: d, as: UTF8.self) }
            task.onExit = { done = $0 }
            for _ in 0..<100 where done == nil { try await Task.sleep(for: .milliseconds(20)) }
            #expect(done == .exited(0))
            #expect(out == "one|two three")
        }

        // 2. Stubborn background child that traps SIGTERM and redirects stdout/stderr to /dev/null
        // is still SIGKILLed after 2s even when parent exits early and HostTask is deallocated.
        do {
            let pidFile = dir.path + "/stubborn.pid"
            let spec = RemoteTaskSpec(
                label: "stubborn",
                command: "(trap '' TERM; sleep 30) >/dev/null 2>&1 & echo $! > '\(pidFile)'; echo ready; sleep 5",
                shell: true
            )
            var task: HostTask? = try HostTask(spec: spec, worktreePath: dir.path, worktreeID: "wt1", home: home,
                                               baseEnvironment: env, lease: lease)
            var out = ""
            var done: ProcessOutcome?
            task?.onOutput = { _, d in out += String(decoding: d, as: UTF8.self) }
            task?.onExit = { outcome in
                done = outcome
                task = nil // Simulate ServerOwner releasing HostTask immediately on exit.
            }
            for _ in 0..<100 where !out.contains("ready") { try await Task.sleep(for: .milliseconds(20)) }
            task?.cancel()
            for _ in 0..<100 where done == nil { try await Task.sleep(for: .milliseconds(20)) }
            #expect(done == .cancelled)
            #expect(task == nil)
            let pidStr = try String(contentsOfFile: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
            let childPID = try #require(pid_t(pidStr))
            // Wait past the 2s escalation grace period.
            try await Task.sleep(for: .milliseconds(2300))
            #expect(kill(childPID, 0) != 0 && errno == ESRCH)
        }

        // 3 & 4. Concurrent prepare(reusable: true) reservation + live build startSnapshot via ServerOwner.
        let workspace = Identity<Workspace>()
        let repo = try await makeRepo("rev-proj", files: ["file.txt": "v1\n"])
        let b1 = try await GitTransfer.capture(try await GitTransfer.preview(workspace: repo))
        let bundle1 = try #require(try await GitTransfer.bundle(b1, excluding: [], root: repo))
        try Data("v2\n".utf8).write(to: repo.appending(path: "file.txt"))
        let b2 = try await GitTransfer.capture(try await GitTransfer.preview(workspace: repo))
        let bundle2 = try #require(try await GitTransfer.bundle(b2, excluding: [], root: repo))

        // Connect two sessions over the local Unix socket via a minimal helper.
        func openSocket() throws -> FileHandle {
            let fd = try UnixSocket.connected(to: runtime.socketPath)
            return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        }
        func rpc(_ handle: FileHandle, _ id: Int, _ op: ServerRequest.Operation, instance: UUID? = nil) async throws -> ServerMessage.Reply {
            let line = try LineCodec.encode(ServerRequest(id: id, op: op, instance: instance))
            return try await Task.detached {
                try handle.write(contentsOf: line)
                var buf = Data()
                while true {
                    let chunk = handle.availableData
                    buf.append(chunk)
                    for raw in LineCodec.takeLines(&buf) where !raw.isEmpty {
                        let msg = try JSONDecoder().decode(ServerMessage.self, from: raw)
                        if case .reply(let rid, let reply) = msg, rid == id { return reply }
                    }
                }
            }.value
        }

        let c1 = try openSocket()
        let c2 = try openSocket()
        guard case .hello(let info1) = try await rpc(c1, 1, .hello(protocolVersion: ServerProtocol.version, workspace: workspace)),
              case .hello(let info2) = try await rpc(c2, 1, .hello(protocolVersion: ServerProtocol.version, workspace: workspace)) else {
            Issue.record("hello failed"); return
        }
        let t1 = UUID(), t2 = UUID()
        _ = try await rpc(c1, 2, .upload(transfer: t1, chunk: bundle1), instance: info1.instance)
        _ = try await rpc(c1, 3, .importSnapshot(transfer: t1, baseline: b1, size: bundle1.count, project: "rev-proj"), instance: info1.instance)
        _ = try await rpc(c2, 2, .upload(transfer: t2, chunk: bundle2), instance: info2.instance)
        _ = try await rpc(c2, 3, .importSnapshot(transfer: t2, baseline: b2, size: bundle2.count, project: "rev-proj"), instance: info2.instance)

        // Device 1 prepares a reusable worktree (reserved until start).
        guard case .prepared(let prep1) = try await rpc(c1, 4, .prepare(worktree: Worktree(workspace: workspace, host: .init()), snapshot: b1.snapshot, reusable: true), instance: info1.instance) else {
            Issue.record("prep1 failed"); return
        }
        // Device 2 prepares a reusable worktree BEFORE Device 1 starts -> must NOT reuse prep1!
        guard case .prepared(let prep2) = try await rpc(c2, 4, .prepare(worktree: Worktree(workspace: workspace, host: .init()), snapshot: b2.snapshot, reusable: true), instance: info2.instance) else {
            Issue.record("prep2 failed"); return
        }
        #expect(prep1.path != prep2.path && !prep2.reused)
        #expect(try String(contentsOfFile: prep1.path + "/file.txt", encoding: .utf8) == "v1\n")
        #expect(try String(contentsOfFile: prep2.path + "/file.txt", encoding: .utf8) == "v2\n")

        // Edit prep1 in place (simulating a joined terminal/agent edit), then start with live: true.
        // ServerOwner already cached prep1 in `checkouts`, but live: true must capture a fresh startSnapshot!
        try Data("live-agent-edit\n".utf8).write(to: URL(fileURLWithPath: prep1.path + "/file.txt"))
        guard case .run(let liveInfo) = try await rpc(c1, 5, .start(worktree: prep1.worktree, task: RemoteTaskSpec(label: "check", command: "cat", args: ["file.txt"]), live: true), instance: info1.instance) else {
            Issue.record("live start failed"); return
        }
        #expect(liveInfo.startSnapshot != nil && liveInfo.startSnapshot != b1.snapshot)
        #expect(try String(contentsOfFile: prep1.path + "/file.txt", encoding: .utf8) == "live-agent-edit\n")

        // 5. HostTaskStore round-trip persistence & rerun replacement cleanup.
        let storeURL = URL(fileURLWithPath: home + "/HostTasks.json")
        var taskStore = HostTaskStore()
        let record1 = HostTaskRecord(hostID: UUID(), hostName: "nuc", instance: info1.instance, run: liveInfo.run,
                                     worktreePath: prep1.path, label: "check", command: "cat file.txt")
        taskStore.add(record1, for: "/tmp/proj")
        let rerun = ExecutionRun(id: ProcessRunID(), worktree: prep1.worktree, kind: .task)
        let record2 = HostTaskRecord(hostID: record1.hostID, hostName: "nuc", instance: info1.instance, run: rerun,
                                     worktreePath: prep1.path, label: "check", command: "cat file.txt")
        taskStore.remove(record1.run.id, for: "/tmp/proj")
        taskStore.add(record2, for: "/tmp/proj")
        try taskStore.save(to: storeURL)
        let loaded = HostTaskStore.load(from: storeURL)
        #expect(loaded.records(for: "/tmp/proj") == [record2])

        // 6. Acknowledging a finished task clears unfetchedResults so upgrades aren't blocked.
        for _ in 0..<100 where owner.status(asking: nil).activeRuns > 0 || owner.status(asking: nil).pendingWork > 0 {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(owner.status(asking: nil).unfetchedResults == 1)
        _ = try await rpc(c1, 6, .stop(run: liveInfo.run.id), instance: info1.instance)
        #expect(owner.status(asking: nil).unfetchedResults == 0)

        // 7. RemoteTask.stop() while offline returns an error instead of falsely succeeding.
        let offlineTask = RemoteTask(record2, initial: nil) {
            throw ServerConnectError.network("offline")
        }
        let stopErr = await offlineTask.stop(discardResult: true)
        #expect(stopErr != nil && offlineTask.notice != nil && !offlineTask.isOver)

        // Closing an active build disconnects before the result arrives. No second acknowledgement is needed.
        let slow = RemoteTaskSpec(label: "slow", command: "sleep", args: ["30"])
        guard case .run(let running) = try await rpc(c2, 5, .start(worktree: prep2.worktree, task: slow, live: false),
                                                     instance: info2.instance) else {
            Issue.record("slow start failed"); return
        }
        #expect(owner.status(asking: nil).activeRuns == 1)
        let close = ServerRequest.Operation.stop(run: running.run.id, discardResult: true)
        #expect(try await rpc(c2, 6, close, instance: info2.instance) == .ok)
        try c2.close()
        for _ in 0..<200 where owner.status(asking: nil).activeRuns > 0 || owner.status(asking: nil).pendingWork > 0 {
            try await Task.sleep(for: .milliseconds(25))
        }
        let status = owner.status(asking: nil)
        #expect(status.activeRuns == 0 && status.pendingWork == 0 && status.unfetchedResults == 0)
    }

    // MARK: Opt-in live matrix on macOS (localhost) and Linux (nuc)

    /// `PRE_LIVE_HOSTS=1 PRE_LIVE_ALIAS=localhost|nuc scripts/test.sh --filter liveRemoteBuildMatrix`
    /// Exercises real compiler incremental rebuilds (first, unchanged, 1-file), source commit
    /// inspection without GitHub, cancellation, command changes, concurrent builds, host edit
    /// protection, explicit live worktree build, lost start reply reconciliation, and warm
    /// startup timing. Cleans up all remote state on exit.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["PRE_LIVE_HOSTS"] == "1"), .timeLimit(.minutes(5)))
    func liveRemoteBuildMatrix() async throws {
        defer { try? FileManager.default.removeItem(atPath: home) }
        let alias = ProcessInfo.processInfo.environment["PRE_LIVE_ALIAS"] ?? "nuc"
        let artifacts = try ServerArtifacts(folder: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "build/server"))
        let destination: SSHDestination
        if alias == "localhost" {
            let known = URL(fileURLWithPath: home + "/known")
            try SSHDestination.writeLocalhostKnownHosts(to: known)
            destination = SSHDestination(address: .manual(user: NSUserName(), host: "localhost", port: 22,
                                                          identityFile: NSHomeDirectory() + "/.ssh/pre_localhost_ed25519"),
                                         knownHosts: .only(known.path))
        } else {
            destination = SSHDestination(address: .alias(alias), knownHosts: .system(trusted: home + "/known"))
        }
        func remote(_ command: String) async throws -> String {
            let out = await ProcessRunner.shared.run(ProcessRequest(executable: "/usr/bin/ssh", arguments: destination.arguments(running: command)), timeout: 30)
            guard out.outcome.isSuccess else { throw GitSnapshot.Failure.git(out.stderrText + out.stdoutText) }
            return out.stdoutText
        }

        let name = "pre-live-build-\(UUID().uuidString.prefix(8).lowercased())"
        let repo = try await makeRepo(name, files: [
            ".gitignore": "build/\n",
            "Makefile": """
            all: build/app
            build/app: build/main.o build/helper.o
            \t@mkdir -p build
            \tcc -o build/app build/main.o build/helper.o
            build/main.o: main.c helper.h
            \t@mkdir -p build
            \t@echo "COMPILING main.c"
            \tcc -c main.c -o build/main.o
            build/helper.o: helper.c helper.h
            \t@mkdir -p build
            \t@echo "COMPILING helper.c"
            \tcc -c helper.c -o build/helper.o
            """,
            "helper.h": "int helper_value(void);\n",
            "helper.c": "#include \"helper.h\"\nint helper_value(void) { return 41; }\n",
            "main.c": "#include <stdio.h>\n#include \"helper.h\"\nint main(void) { printf(\"val=%d\\n\", helper_value()); return 0; }\n"
        ])
        let headCommit = try await git("rev-parse", "HEAD", in: repo.path).trimmingCharacters(in: .whitespacesAndNewlines)

        let workspace = Identity<Workspace>()
        let connection = try await HostConnection.open(destination, artifacts: artifacts, workspace: workspace)
        defer { connection.close() }
        #expect(connection.info?.capabilities.contains(.task) == true)

        let b1 = try await GitTransfer.capture(try await GitTransfer.preview(workspace: repo))
        let report = try await connection.send(b1, project: name, root: repo)
        let checkout = report.project.path
        let cleanup = """
        rm -rf '\(checkout)' '\(checkout)-worktrees'; python3 -c "import json,os; p=os.path.expanduser('~/.pre/workspaces.json'); d=json.load(open(p)); d['projects']=[e for e in d.get('projects',[]) if e.get('path')!='\(checkout)']; json.dump(d,open(p,'w'),indent=2,sort_keys=True); os.chmod(p,0o600)"
        """

        do {
            // 1. First build: compiles both main.c and helper.c.
            let p1 = try await connection.prepare(Worktree(workspace: workspace, host: .init()), baseline: b1, reusable: true)
            #expect(!p1.reused)
            let run1 = try await connection.startTask(p1.worktree, task: RemoteTaskSpec(label: "make", command: "make"))
            let (out1, res1) = try await waitForFinish(connection, run: run1.run.id)
            #expect(res1 == .exited(0))
            #expect(out1.contains("COMPILING main.c") && out1.contains("COMPILING helper.c"))

            // 2. Source commit inspection without a GitHub remote.
            let gitRun = try await connection.startTask(p1.worktree, task: RemoteTaskSpec(label: "rev", command: "git", args: ["rev-parse", "HEAD"]))
            let (gitOut, gitRes) = try await waitForFinish(connection, run: gitRun.run.id)
            #expect(gitRes == .exited(0) && gitOut.trimmingCharacters(in: .whitespacesAndNewlines) == headCommit)

            // 3. Unchanged rebuild: reuses worktree + cache, compiles 0 files!
            let p2 = try await connection.prepare(Worktree(workspace: workspace, host: .init()), baseline: b1, reusable: true)
            #expect(p2.reused && p2.path == p1.path)
            let run2 = try await connection.startTask(p2.worktree, task: RemoteTaskSpec(label: "make", command: "make"))
            let (out2, res2) = try await waitForFinish(connection, run: run2.run.id)
            #expect(res2 == .exited(0))
            #expect(!out2.contains("COMPILING main.c") && !out2.contains("COMPILING helper.c"))

            // 4. One-file rebuild: edit helper.c -> compiles ONLY helper.c, NOT main.c!
            try Data("#include \"helper.h\"\nint helper_value(void) { return 42; }\n".utf8).write(to: repo.appending(path: "helper.c"))
            let b2 = try await GitTransfer.capture(try await GitTransfer.preview(workspace: repo))
            _ = try await connection.send(b2, project: name, root: repo)
            let p3 = try await connection.prepare(Worktree(workspace: workspace, host: .init()), baseline: b2, reusable: true)
            #expect(p3.reused && p3.path == p1.path)
            let run3 = try await connection.startTask(p3.worktree, task: RemoteTaskSpec(label: "make", command: "make"))
            let (out3, res3) = try await waitForFinish(connection, run: run3.run.id)
            #expect(res3 == .exited(0))
            #expect(out3.contains("COMPILING helper.c") && !out3.contains("COMPILING main.c"))

            // 5. Warm startup timing: dispatch of approved, prepared run to host process start ack (3 trials).
            var startTimings: [Double] = []
            for _ in 0..<3 {
                let t0 = ContinuousClock.now
                let started = try await connection.startTask(p3.worktree, task: RemoteTaskSpec(label: "run", command: "./build/app"))
                let dt = t0.duration(to: .now)
                let ms = Double(dt.components.seconds) * 1000.0 + Double(dt.components.attoseconds) / 1e15
                startTimings.append(ms)
                let (appOut, appRes) = try await waitForFinish(connection, run: started.run.id)
                #expect(appRes == .exited(0) && appOut.contains("val=42"))
            }
            print("[BUILD-TIMING] \(alias) warm start ack ms: \(startTimings.map { String(format: "%.1f", $0) }.joined(separator: ", "))")

            // 6. Cancellation & concurrent build allocation.
            let slow = try await connection.startTask(p3.worktree, task: RemoteTaskSpec(label: "slow", command: "sleep", args: ["30"]))
            let pConcurrent = try await connection.prepare(Worktree(workspace: workspace, host: .init()), baseline: b2, reusable: true)
            #expect(!pConcurrent.reused && pConcurrent.path != p3.path)
            _ = try await connection.call(.stop(run: slow.run.id))
            let (_, cancelRes) = try await waitForFinish(connection, run: slow.run.id)
            #expect(cancelRes == .cancelled)

            // 7. Missing executable reports clean error.
            await #expect(throws: HostConnectionError.self) {
                _ = try await connection.startTask(p3.worktree, task: RemoteTaskSpec(label: "bad", command: "definitely-not-a-real-binary-xyz"))
            }

            // 8. Explicit live worktree build: agent edit in place survives and is built.
            _ = try await remote("printf '#include \"helper.h\"\\nint helper_value(void) { return 99; }\\n' > '\(pConcurrent.path)/helper.c'")
            let liveRun = try await connection.startTask(pConcurrent.worktree, task: RemoteTaskSpec(label: "live", command: "make && ./build/app", shell: true))
            let (liveOut, liveRes) = try await waitForFinish(connection, run: liveRun.run.id)
            #expect(liveRes == .exited(0) && liveOut.contains("val=99"))
            #expect(try await remote("cat '\(pConcurrent.path)/helper.c'").contains("return 99"))

            // 9. Protection of host edits across reruns: pConcurrent is dirty, so reusable prepare won't touch it.
            let pClean = try await connection.prepare(Worktree(workspace: workspace, host: .init()), baseline: b2, reusable: true)
            #expect(pClean.path != pConcurrent.path)
            #expect(try await remote("cat '\(pConcurrent.path)/helper.c'").contains("return 99"))

            // 10. Lost start reply reconciliation without duplicate build.
            let opKey = UUID()
            let counterFile = pClean.path + "/.build/count"
            _ = try await remote("mkdir -p '\(pClean.path)/.build' && rm -f '\(counterFile)'")
            let spec = RemoteTaskSpec(label: "once", command: "echo x >> '\(counterFile)'", shell: true)
            guard case .run(let onceRun) = try await connection.call(.start(worktree: pClean.worktree, task: spec), operationID: opKey) else {
                Issue.record("start"); return
            }
            // Re-sending same opKey returns .unknown (never runs a second time); lookup returns the same run.
            #expect(try await connection.call(.lookup(operation: opKey)) == .run(info: onceRun))
            _ = try await waitForFinish(connection, run: onceRun.run.id)
            let lines = try await remote("wc -l < '\(counterFile)'").trimmingCharacters(in: .whitespacesAndNewlines)
            #expect(lines == "1")

            _ = try? await remote(cleanup)
        } catch {
            _ = try? await remote(cleanup)
            throw error
        }
    }
}
