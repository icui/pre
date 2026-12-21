@testable import PreExecution
import Darwin
import Foundation
import Testing
@testable import EditorCore

@Suite struct ProcessRunnerTests {
    @Test func keptOpenStdinTakesWritesUntilClosed() async {
        let request = ProcessRequest(executable: "/bin/cat", stdin: Data("first\n".utf8), keepsStdinOpen: true)
        let buffered = ProcessRunner().startBuffered(request)
        buffered.run.writeStdin(Data("second\n".utf8))
        try? await Task.sleep(for: .milliseconds(100))
        buffered.run.writeStdin(Data("third\n".utf8))
        buffered.run.closeStdin()
        buffered.run.writeStdin(Data("dropped\n".utf8))
        let output = await buffered.wait(timeout: 10)
        #expect(output.outcome == .exited(0))
        #expect(output.stdoutText == "first\nsecond\nthird\n")
    }

    private func makeSpacedDirectory() throws -> URL {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("pre runner \(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("workspace with spaces", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    private func writeExecutableScript(_ body: String, named name: String, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try body.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    private func isAlive(_ pid: pid_t) -> Bool {
        if Darwin.kill(pid, 0) == 0 { return true }
        return errno != ESRCH
    }

    @Test func lineDecoderHandlesSplitUTF8InvalidBytesCRLFAndPartialTail() {
        var decoder = LineStreamDecoder()
        // "café 🎉\r\n" split mid-UTF-8 sequence across two chunks.
        let line1 = Data("café 🎉\r\n".utf8)
        let splitAt = 5 // right inside the 2-byte UTF-8 sequence for 'é'
        let first = decoder.append(Data(line1[..<splitAt]))
        #expect(first.isEmpty)
        let second = decoder.append(Data(line1[splitAt...]))
        #expect(second == ["café 🎉"])

        // Invalid UTF-8 bytes followed by newline, then a partial line without newline.
        var mixed = Data([0xFF, 0xFE])
        mixed.append(Data("ok\npartial tail".utf8))
        let third = decoder.append(mixed)
        #expect(third == ["\u{FFFD}\u{FFFD}ok"])

        let tail = decoder.finish()
        #expect(tail == "partial tail")
        let emptyTail = decoder.finish()
        #expect(emptyTail == nil)
    }

    @Test func streamsStdoutStderrPartialTailInvalidUTF8AndVerbatimArgumentsInSpacedFolder() async throws {
        let dir = try makeSpacedDirectory()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }

        let script = try writeExecutableScript("""
        #!/bin/sh
        printf 'cwd=%s\\n' "$(pwd)"
        printf 'arg1=%s\\n' "$1"
        printf 'arg2=%s\\n' "$2"
        printf 'env=%s\\n' "$PRE_CUSTOM_VAR"
        printf 'err line 1\\n' >&2
        printf '\\377\\376bad-utf8\\n'
        printf 'err partial' >&2
        printf 'out partial'
        """, named: "emit script.sh", in: dir)

        let events = MainActorEventCollector()
        let request = ProcessRequest(
            executable: script.path,
            arguments: ["two words", "; echo $HOME"],
            workingDirectory: dir,
            environmentAdditions: ["PRE_CUSTOM_VAR": "from-test"]
        )

        let run = ProcessRunner.shared.start(request) { event in
            events.append(event)
        }
        let outcome = await run.wait()
        // Let any final queued main-actor delivery complete.
        await events.waitForFinished()

        #expect(outcome == .exited(0))
        let collected = await events.snapshot()
        let runIDs = Set(collected.map(\.runID))
        #expect(runIDs == [run.id])

        let stdoutLines = collected.compactMap { event -> String? in
            if case .line(.stdout, let line) = event.kind { return line }
            return nil
        }
        let stderrLines = collected.compactMap { event -> String? in
            if case .line(.stderr, let line) = event.kind { return line }
            return nil
        }

        #expect(stdoutLines.count == 6)
        #expect(stdoutLines[0].hasSuffix("workspace with spaces"))
        #expect(stdoutLines[0] == "cwd=\(dir.standardizedFileURL.path)")
        #expect(stdoutLines[1] == "arg1=two words")
        #expect(stdoutLines[2] == "arg2=; echo $HOME")
        #expect(stdoutLines[3] == "env=from-test")
        #expect(stdoutLines[4] == "\u{FFFD}\u{FFFD}bad-utf8")
        #expect(stdoutLines[5] == "out partial")

        #expect(stderrLines == ["err line 1", "err partial"])
        #expect(collected.last?.kind == .finished(.exited(0)))
    }

    @Test func closesStdinByDefaultAndDeliversExplicitStdin() async throws {
        // With stdin == nil, `/bin/cat` should get immediate EOF instead of hanging.
        let closedResult = await ProcessRunner.shared.run(
            ProcessRequest(executable: "/bin/cat"),
            timeout: 2.0
        )
        #expect(closedResult.outcome == .exited(0))
        #expect(closedResult.stdout.isEmpty)

        // With explicit stdin data, `/bin/cat` echoes it back and exits cleanly.
        let payload = Data("hello stdin\nline two".utf8)
        let echoResult = await ProcessRunner.shared.run(
            ProcessRequest(executable: "/bin/cat", stdin: payload),
            timeout: 2.0
        )
        #expect(echoResult.outcome == .exited(0))
        #expect(echoResult.stdout == payload)
    }

    @Test func reportsNonZeroExitAndMissingExecutable() async {
        let nonZero = await ProcessRunner.shared.run(
            ProcessRequest(executable: "/bin/sh", arguments: ["-c", "echo oops >&2; exit 42"])
        )
        #expect(nonZero.outcome == .exited(42))
        #expect(nonZero.stderrLines == ["oops"])

        let missing = await ProcessRunner.shared.run(
            ProcessRequest(executable: "pre-definitely-missing-executable-\(UUID().uuidString)")
        )
        let isLaunchFailure: Bool
        if case .failedToLaunch = missing.outcome {
            isLaunchFailure = true
        } else {
            isLaunchFailure = false
        }
        #expect(isLaunchFailure)
    }

    @Test func cancellationTerminatesParentAndStubbornChildProcessGroupInSpacedFolder() async throws {
        let dir = try makeSpacedDirectory()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }

        // Child ignores SIGTERM so a plain SIGTERM to the parent would leave it alive;
        // process-group cancellation must escalate to SIGKILL and terminate both.
        let script = try writeExecutableScript("""
        #!/bin/sh
        echo "parent=$$"
        echo "stderr ready" >&2
        /bin/sh -c 'trap "" TERM; echo "child=$$"; while true; do sleep 1; done' &
        wait
        """, named: "spawn child.sh", in: dir)

        let events = MainActorEventCollector()
        let request = ProcessRequest(
            executable: script.path,
            workingDirectory: dir,
            terminationGracePeriod: 0.2
        )

        let run = ProcessRunner.shared.start(request) { event in
            events.append(event)
        }

        let childPID = try await events.waitForChildPID(timeoutSeconds: 3.0)
        let parentPID = try #require(run.pid)

        #expect(isAlive(parentPID))
        #expect(isAlive(childPID))

        run.cancel()
        let outcome = await run.wait()
        await events.waitForFinished()

        #expect(outcome == .cancelled)
        #expect(!isAlive(parentPID))
        #expect(!isAlive(childPID))

        let collected = await events.snapshot()
        let stderrLines = collected.compactMap { event -> String? in
            if case .line(.stderr, let line) = event.kind { return line }
            return nil
        }
        #expect(stderrLines.contains("stderr ready"))
        #expect(collected.last?.kind == .finished(.cancelled))
    }

    @Test @MainActor func workspaceTrackerIgnoresLateExitFromSupersededRun() async {
        let tracker = WorkspaceProcessTracker()
        let run1 = ProcessRunner.shared.start(
            ProcessRequest(executable: "/bin/sleep", arguments: ["5"], terminationGracePeriod: 0.1)
        ) { _ in }
        tracker.register(run1, slot: "build")

        let run2 = ProcessRunner.shared.start(
            ProcessRequest(executable: "/bin/echo", arguments: ["newer"])
        ) { _ in }
        tracker.register(run2, slot: "build", cancelPreviousInSlot: true)

        let outcome1 = await run1.wait()
        let outcome2 = await run2.wait()

        #expect(outcome1 == .cancelled)
        #expect(outcome2 == .exited(0))

        // Suppose run2 finishes and updates the slot first, then run1's late exit arrives.
        let applied2 = tracker.finish(run2.id, outcome: outcome2, slot: "build")
        let applied1 = tracker.finish(run1.id, outcome: outcome1, slot: "build")

        #expect(applied2)
        #expect(!applied1)
        #expect(tracker.state(forSlot: "build") == .finished(.exited(0)))
        #expect(tracker.state(for: run1.id) == .finished(.cancelled))
        #expect(!tracker.hasRunningProcesses)
    }

    @Test func discardingRunHandleStillDeliversOutputAndCompletion() async throws {
        // Discard `ProcessRun` returned by `startRaw` (e.g. `/bin/sleep 0.05`).
        let rawOutcome: ProcessOutcome = try await withCheckedThrowingContinuation { continuation in
            let resumed = LockedFlag()
            _ = ProcessRunner.shared.startRaw(
                ProcessRequest(executable: "/bin/sleep", arguments: ["0.05"]),
                onData: { _, _ in },
                onFinished: { outcome in
                    if resumed.setIfFalse() {
                        continuation.resume(returning: outcome)
                    }
                }
            )
            Task {
                try? await Task.sleep(for: .seconds(2))
                if resumed.setIfFalse() {
                    continuation.resume(throwing: TimeoutError())
                }
            }
        }
        #expect(rawOutcome == .exited(0))

        // Discard `ProcessRun` returned by `start(_:onEvent:)`.
        let events = MainActorEventCollector()
        _ = ProcessRunner.shared.start(
            ProcessRequest(executable: "/bin/sh", arguments: ["-c", "sleep 0.05; echo alive"])
        ) { event in
            events.append(event)
        }
        await events.waitForFinished()
        let collected = await events.snapshot()
        let lines = collected.compactMap { event -> String? in
            if case .line(.stdout, let line) = event.kind { return line }
            return nil
        }
        #expect(lines == ["alive"])
        #expect(collected.last?.kind == .finished(.exited(0)))
    }

    @Test func resolvesRelativeExecutableAndRelativePathAgainstWorkingDirectory() async throws {
        // Exact case from review: `./sh` with `/bin` as working directory.
        let binSh = await ProcessRunner.shared.run(
            ProcessRequest(
                executable: "./sh",
                arguments: ["-c", "echo from-bin-sh"],
                workingDirectory: URL(fileURLWithPath: "/bin")
            )
        )
        #expect(binSh.outcome == .exited(0))
        #expect(binSh.stdoutLines == ["from-bin-sh"])

        let dir = try makeSpacedDirectory()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }

        let scriptsDir = dir.appendingPathComponent("scripts", isDirectory: true)
        let localBin = dir.appendingPathComponent("local bin", isDirectory: true)
        try FileManager.default.createDirectory(at: scriptsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: localBin, withIntermediateDirectories: true)

        _ = try writeExecutableScript("#!/bin/sh\necho relative-script\n", named: "test.sh", in: scriptsDir)
        _ = try writeExecutableScript("#!/bin/sh\necho relative-path-tool\n", named: "mytool", in: localBin)

        let relScript = await ProcessRunner.shared.run(
            ProcessRequest(executable: "./scripts/test.sh", workingDirectory: dir)
        )
        #expect(relScript.outcome == .exited(0))
        #expect(relScript.stdoutLines == ["relative-script"])

        let relPathTool = await ProcessRunner.shared.run(
            ProcessRequest(
                executable: "mytool",
                workingDirectory: dir,
                environment: ["PATH": "./local bin:/usr/bin"]
            )
        )
        #expect(relPathTool.outcome == .exited(0))
        #expect(relPathTool.stdoutLines == ["relative-path-tool"])
    }

    @Test func cancellationAfterLeaderExitStillKillsDescendantThatClosesPipesOnSIGTERM() async throws {
        let dir = try makeSpacedDirectory()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }

        // Leader exits immediately while child stays alive holding stdout open.
        // On SIGTERM, the child closes stdout/stderr (triggering pipe EOF) but keeps looping;
        // cancellation must still wait for SIGKILL and confirm the child is dead before completing.
        let script = try writeExecutableScript("""
        #!/bin/sh
        /bin/sh -c 'trap "exec 1>&- 2>&-" TERM; echo "child=$$"; while true; do sleep 1; done' &
        exit 0
        """, named: "leader exits early.sh", in: dir)

        let events = MainActorEventCollector()
        let run = ProcessRunner.shared.start(
            ProcessRequest(
                executable: script.path,
                workingDirectory: dir,
                terminationGracePeriod: 0.2
            )
        ) { event in
            events.append(event)
        }

        let childPID = try await events.waitForChildPID(timeoutSeconds: 3.0)
        let parentPID = try #require(run.pid)

        // Wait until the leader has exited and been reaped while child is still alive.
        let deadline = Date().addingTimeInterval(2.0)
        while isAlive(parentPID) && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(!isAlive(parentPID))
        #expect(isAlive(childPID))

        run.cancel()
        let outcome = await run.wait()
        await events.waitForFinished()

        #expect(outcome == .cancelled)
        #expect(!isAlive(childPID))
    }

    @Test @MainActor func cancelAllAndWaitBlocksUntilStubbornProcessGroupExits() async throws {
        let dir = try makeSpacedDirectory()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }

        let script = try writeExecutableScript("""
        #!/bin/sh
        /bin/sh -c 'trap "" TERM; echo "child=$$"; while true; do sleep 1; done' &
        wait
        """, named: "quit stubborn.sh", in: dir)

        let tracker = WorkspaceProcessTracker()
        let events = MainActorEventCollector()
        let run = ProcessRunner.shared.start(
            ProcessRequest(
                executable: script.path,
                workingDirectory: dir,
                terminationGracePeriod: 0.2
            )
        ) { event in
            events.append(event)
        }
        tracker.register(run)

        let childPID = try await events.waitForChildPID(timeoutSeconds: 3.0)
        let parentPID = try #require(run.pid)
        #expect(isAlive(parentPID))
        #expect(isAlive(childPID))

        await tracker.cancelAllAndWait()
        #expect(!isAlive(parentPID))
        #expect(!isAlive(childPID))
    }

    @Test func deferredEnvironmentProviderWaitsForEnvironmentAndSupportsPreLaunchCancel() async throws {
        let dir = try makeSpacedDirectory()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }

        _ = try writeExecutableScript("""
        #!/bin/sh
        echo "var=$PRE_DEFERRED_VAR"
        """, named: "deferred-tool", in: dir)

        let events = MainActorEventCollector()
        let run = ProcessRunner.shared.start(
            ProcessRequest(executable: "deferred-tool", workingDirectory: dir),
            environmentProvider: {
                try? await Task.sleep(for: .milliseconds(80))
                return ["PATH": dir.path, "PRE_DEFERRED_VAR": "from-login-shell"]
            }
        ) { event in
            events.append(event)
        }

        let outcome = await run.wait()
        await events.waitForFinished()
        #expect(outcome == .exited(0))
        let collected = await events.snapshot()
        let lines = collected.compactMap { event -> String? in
            if case .line(.stdout, let line) = event.kind { return line }
            return nil
        }
        #expect(lines == ["var=from-login-shell"])

        // Cancelling before the provider resolves must cancel immediately without launching.
        let marker = dir.appendingPathComponent("should-not-exist")
        let cancelledRun = ProcessRunner.shared.start(
            ProcessRequest(executable: "/usr/bin/touch", arguments: [marker.path]),
            environmentProvider: {
                try? await Task.sleep(for: .seconds(5))
                return ["PATH": "/usr/bin:/bin"]
            }
        ) { _ in }
        cancelledRun.cancel()
        let cancelOutcome = await cancelledRun.wait()
        #expect(cancelOutcome == .cancelled)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    @Test @MainActor func drainActiveRunsAndCancelAndWaitFinishStubbornChildAfterTrackerDrop() async throws {
        let dir = try makeSpacedDirectory()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }

        let script = try writeExecutableScript("""
        #!/bin/sh
        /bin/sh -c 'trap "" TERM; echo "child=$$"; while true; do sleep 1; done' &
        wait
        """, named: "drain child.sh", in: dir)

        let events = MainActorEventCollector()
        var tracker: WorkspaceProcessTracker? = WorkspaceProcessTracker()
        let run = ProcessRunner.shared.start(
            ProcessRequest(executable: script.path, workingDirectory: dir, terminationGracePeriod: 0.2)
        ) { event in
            events.append(event)
        }
        tracker?.register(run)

        let childPID = try await events.waitForChildPID(timeoutSeconds: 3.0)
        let parentPID = try #require(run.pid)

        // Simulate window close handing off cancelling runs and releasing the window tracker,
        // followed immediately by app quit awaiting those draining runs.
        let draining = tracker?.drainActiveRuns() ?? []
        tracker = nil
        #expect(draining.count == 1)

        let finishedInTime = await ProcessRunner.cancelAndWait(draining, timeout: 3.0)
        #expect(finishedInTime)
        #expect(!isAlive(parentPID))
        #expect(!isAlive(childPID))
    }

    @Test @MainActor func startBufferedIsTrackableAndCancellableForFullLifetime() async throws {
        let dir = try makeSpacedDirectory()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }

        let tracker = WorkspaceProcessTracker()
        let buffered = ProcessRunner.shared.startBuffered(
            ProcessRequest(executable: "/bin/sleep", arguments: ["10"], workingDirectory: dir, terminationGracePeriod: 0.1),
            environmentProvider: {
                try? await Task.sleep(for: .milliseconds(30))
                return ["PATH": "/usr/bin:/bin"]
            }
        )
        tracker.register(buffered.run)
        #expect(tracker.hasRunningProcesses)

        let waitTask = Task {
            await buffered.wait()
        }

        // Cancel through the workspace tracker (as window close or app quit would).
        let draining = tracker.drainActiveRuns()
        let output = await waitTask.value
        tracker.finish(buffered.run.id, outcome: output.outcome)
        _ = await ProcessRunner.cancelAndWait(draining, timeout: 2.0)

        #expect(output.outcome == .cancelled)
        #expect(!tracker.hasRunningProcesses)
    }

    @Test func cancelAndWaitReleasesAtTimeoutEvenIfRunHasLongerGracePeriod() async throws {
        let dir = try makeSpacedDirectory()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }

        let script = try writeExecutableScript("""
        #!/bin/sh
        trap "" TERM
        echo "child=$$"
        while true; do sleep 1; done
        """, named: "long grace.sh", in: dir)

        let events = MainActorEventCollector()
        let run = ProcessRunner.shared.start(
            ProcessRequest(executable: script.path, workingDirectory: dir, terminationGracePeriod: 5.0)
        ) { event in
            events.append(event)
        }
        _ = try await events.waitForChildPID(timeoutSeconds: 3.0)
        let pid = try #require(run.pid)

        let start = Date()
        let finishedInTime = await ProcessRunner.cancelAndWait([run], timeout: 0.2)
        let elapsed = Date().timeIntervalSince(start)

        // Clean up the test process immediately so it doesn't linger.
        _ = Darwin.kill(-pid, SIGKILL)
        _ = await run.wait()

        #expect(!finishedInTime)
        #expect(elapsed < 1.5)
    }

    @Test func workingDirectorySetsPWDAndOverridesStalePWDFromBaseEnvironment() async throws {
        let dir = try makeSpacedDirectory()
        defer { try? FileManager.default.removeItem(at: dir.deletingLastPathComponent()) }

        // Run `/usr/bin/env` directly (not a shell, which might rewrite PWD itself) with a stale PWD
        // in the base environment to confirm `validateAndSpawn` sets PWD to the working directory.
        let output = await ProcessRunner.shared.run(
            ProcessRequest(
                executable: "/usr/bin/env",
                workingDirectory: dir,
                environment: ["PATH": "/usr/bin:/bin", "PWD": "/stale/home/dir"]
            )
        )
        #expect(output.outcome == .exited(0))
        #expect(output.stdoutLines.contains("PWD=\(dir.standardizedFileURL.path)"))
        #expect(!output.stdoutLines.contains("PWD=/stale/home/dir"))

        // Explicit `environmentAdditions["PWD"]` still wins if a caller intentionally sets it.
        let explicit = await ProcessRunner.shared.run(
            ProcessRequest(
                executable: "/usr/bin/env",
                workingDirectory: dir,
                environment: ["PATH": "/usr/bin:/bin", "PWD": "/stale/home/dir"],
                environmentAdditions: ["PWD": "/explicit/override"]
            )
        )
        #expect(explicit.outcome == .exited(0))
        #expect(explicit.stdoutLines.contains("PWD=/explicit/override"))
    }

    @Test func runnerTracksActiveRunsUntilCompletion() async {
        let runner = ProcessRunner()
        let run = runner.start(
            ProcessRequest(executable: "/bin/sleep", arguments: ["5"], terminationGracePeriod: 0.1)
        ) { _ in }

        let activeIDs = runner.activeRuns.map(\.id)
        #expect(activeIDs == [run.id])

        let finishedInTime = await ProcessRunner.cancelAndWait(runner.activeRuns, timeout: 2.0)
        #expect(finishedInTime)
        #expect(runner.activeRuns.isEmpty)
    }

    @Test @MainActor func workspaceTrackerBoundsFinishedStateHistoryWithoutEvictingActiveRuns() async {
        let tracker = WorkspaceProcessTracker(maxFinishedHistory: 2)
        let active = ProcessRunner.shared.start(
            ProcessRequest(executable: "/bin/sleep", arguments: ["5"], terminationGracePeriod: 0.1)
        ) { _ in }
        tracker.register(active)

        let r1 = ProcessRunner.shared.start(ProcessRequest(executable: "/usr/bin/git", arguments: ["--version"])) { _ in }
        let r2 = ProcessRunner.shared.start(ProcessRequest(executable: "/usr/bin/git", arguments: ["--version"])) { _ in }
        let r3 = ProcessRunner.shared.start(ProcessRequest(executable: "/usr/bin/git", arguments: ["--version"])) { _ in }
        tracker.register(r1)
        tracker.register(r2)
        tracker.register(r3)

        let o1 = await r1.wait()
        let o2 = await r2.wait()
        let o3 = await r3.wait()

        tracker.finish(r1.id, outcome: o1)
        tracker.finish(r2.id, outcome: o2)
        // Duplicate finish must not double-append or evict r1 prematurely.
        tracker.finish(r2.id, outcome: o2)
        #expect(tracker.state(for: r1.id) == .finished(.exited(0)))
        #expect(tracker.state(for: r2.id) == .finished(.exited(0)))

        // Third finished run evicts oldest (r1) while keeping r2, r3, and active.
        tracker.finish(r3.id, outcome: o3)
        #expect(tracker.state(for: r1.id) == nil)
        #expect(tracker.state(for: r2.id) == .finished(.exited(0)))
        #expect(tracker.state(for: r3.id) == .finished(.exited(0)))
        #expect(tracker.state(for: active.id) == .running)
        #expect(tracker.runningIDs == [active.id])
        #expect(tracker.hasRunningProcesses)

        await tracker.cancelAllAndWait()
        tracker.finish(active.id, outcome: .cancelled)
        #expect(!tracker.hasRunningProcesses)

        // maxFinishedHistory == 0 removes finished IDs immediately.
        let unbuffered = WorkspaceProcessTracker(maxFinishedHistory: 0)
        let r4 = ProcessRunner.shared.start(ProcessRequest(executable: "/usr/bin/git", arguments: ["--version"])) { _ in }
        unbuffered.register(r4)
        let o4 = await r4.wait()
        unbuffered.finish(r4.id, outcome: o4)
        #expect(unbuffered.state(for: r4.id) == nil)
    }

    @Test func reapingAlreadyReapedChildReportsExitStatusUnavailableInsteadOfSuccess() async throws {
        // Spawn a trivial child and reap it synchronously before attaching, so the controller's
        // Darwin.waitpid(pid, ..., WNOHANG) genuinely hits ECHILD.
        var childPID: pid_t = 0
        var argv: [UnsafeMutablePointer<CChar>?] = [strdup("/usr/bin/true"), nil]
        defer { for ptr in argv where ptr != nil { free(ptr) } }
        let spawnResult = posix_spawn(&childPID, "/usr/bin/true", nil, nil, &argv, nil)
        try #require(spawnResult == 0)

        var status: Int32 = 0
        while Darwin.waitpid(childPID, &status, 0) == -1 && errno == EINTR {}

        var outFDs: [Int32] = [-1, -1]
        var errFDs: [Int32] = [-1, -1]
        try #require(Darwin.pipe(&outFDs) == 0)
        try #require(Darwin.pipe(&errFDs) == 0)
        Darwin.close(outFDs[1])
        Darwin.close(errFDs[1])

        let controller = ProcessRunController(
            id: ProcessRunID(),
            gracePeriod: 0.1,
            onData: { _, _ in },
            onFinished: { _ in }
        )
        controller.attach(pid: childPID, stdoutReadFD: outFDs[0], stderrReadFD: errFDs[0])

        let outcome = await controller.wait()
        #expect(outcome == .exitStatusUnavailable("waitpid returned ECHILD"))
        #expect(!outcome.isSuccess)
        #expect(outcome.exitCode == nil)
    }
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    func setIfFalse() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if flag { return false }
        flag = true
        return true
    }
}

@MainActor
private final class MainActorEventCollector {
    private var events: [ProcessEvent] = []
    private var finishContinuations: [CheckedContinuation<Void, Never>] = []
    private var childPIDContinuations: [CheckedContinuation<pid_t, Error>] = []
    private var finished = false
    private var observedChildPID: pid_t?

    func append(_ event: ProcessEvent) {
        events.append(event)
        if case .line(.stdout, let line) = event.kind, line.hasPrefix("child="),
           let parsed = pid_t(line.dropFirst("child=".count)) {
            observedChildPID = parsed
            let pending = childPIDContinuations
            childPIDContinuations.removeAll()
            for continuation in pending {
                continuation.resume(returning: parsed)
            }
        }
        if case .finished = event.kind {
            finished = true
            let pending = finishContinuations
            finishContinuations.removeAll()
            for continuation in pending {
                continuation.resume()
            }
            let pidPending = childPIDContinuations
            childPIDContinuations.removeAll()
            for continuation in pidPending {
                continuation.resume(throwing: CancellationError())
            }
        }
    }

    func waitForFinished() async {
        if finished { return }
        await withCheckedContinuation { continuation in
            if finished {
                continuation.resume()
            } else {
                finishContinuations.append(continuation)
            }
        }
    }

    func waitForChildPID(timeoutSeconds: TimeInterval) async throws -> pid_t {
        if let observedChildPID { return observedChildPID }
        return try await withCheckedThrowingContinuation { continuation in
            if let observedChildPID {
                continuation.resume(returning: observedChildPID)
                return
            }
            childPIDContinuations.append(continuation)
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                guard self.observedChildPID == nil, !self.childPIDContinuations.isEmpty else { return }
                let pending = self.childPIDContinuations
                self.childPIDContinuations.removeAll()
                for item in pending {
                    item.resume(throwing: TimeoutError())
                }
            }
        }
    }

    func snapshot() -> [ProcessEvent] {
        events
    }
}

private struct TimeoutError: Error {}

/// Many short-lived processes at once: every run must complete. macOS can deliver a process's
/// exit event before `waitpid` can reap it, and a missed reap leaves `wait()` hanging forever.
@Suite struct ProcessRunnerReapTests {
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func increment() { lock.lock(); value += 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return value }
    }

    @Test func everyShortLivedRunCompletes() async throws {
        let runner = ProcessRunner()
        let total = 3000
        let finished = Counter()
        for batch in stride(from: 0, to: total, by: 50) {
            for _ in batch..<min(batch + 50, total) {
                let run = runner.startBuffered(ProcessRequest(executable: "/usr/bin/git", arguments: ["--version"]))
                Task.detached { _ = await run.wait(); finished.increment() }
            }
            // Keep at most a few hundred in flight, like a busy Git refresh.
            while batch + 50 - finished.count > 300 { try await Task.sleep(for: .milliseconds(5)) }
        }
        let deadline = Date().addingTimeInterval(30)
        while finished.count < total, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(finished.count == total, "\(total - finished.count) runs never completed")
    }
}
