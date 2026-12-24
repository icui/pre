import Darwin
import EditorCore
import Foundation
import Testing

/// Opt-in check of host terminals over real SSH (`PRE_LIVE_HOSTS=1`, `PRE_LIVE_ALIAS`, default
/// `nuc`; `mac` also runs a task beside the terminal). Killing the `ssh` client stands in for a
/// lost network and stopping it for a suspended device. Needs `build/server`. Removes the
/// project it sends and stops the server it used.
@MainActor
@Suite("Live host terminal")
struct LiveHostTerminal {
    nonisolated static let environment = ProcessInfo.processInfo.environment

    private func until(_ what: String, seconds: Double = 20, _ done: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(seconds)
        while !done() {
            guard ContinuousClock.now < end else { Issue.record("timed out: \(what)"); throw CancellationError() }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private func local(_ executable: String, _ arguments: [String]) async -> ProcessOutput {
        await ProcessRunner.shared.run(ProcessRequest(executable: executable, arguments: arguments), timeout: 60)
    }

    /// Signals this test's own `ssh` clients.
    private func signalSSH(_ signal: Int32) async {
        let out = await local("/usr/bin/pgrep", ["-P", "\(getpid())", "-x", "ssh"]).stdoutText
        for pid in out.split(separator: "\n").compactMap({ pid_t($0) }) { kill(pid, signal) }
    }

    @Test(.enabled(if: environment["PRE_LIVE_HOSTS"] == "1"), .timeLimit(.minutes(3)))
    func attachDropSuspendAndExit() async throws {
        let alias = Self.environment["PRE_LIVE_ALIAS"] ?? "nuc"
        let artifacts = try ServerArtifacts(folder: LiveServerDeploy.repoRoot.appending(path: "build/server"))
        let scratch = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: "pre-live-terminal-\(UUID().uuidString.prefix(8).lowercased())")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let destination = SSHDestination(address: .alias(alias), knownHosts: .system(trusted: scratch.path + "-known"))
        func remote(_ command: String) async -> String {
            await local("/usr/bin/ssh", destination.arguments(running: command)).stdoutText
        }
        func log(_ text: String) { print("[TERMINAL] \(alias): \(text)") }

        let repo = scratch.appending(path: scratch.lastPathComponent)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: false)
        try await GitTransfer.initialize(repo)
        try Data("one\n".utf8).write(to: repo.appending(path: "file.txt"))
        let baseline = try await GitTransfer.capture(try await GitTransfer.preview(workspace: repo), untracked: ["file.txt"], drafts: [:])

        let workspace = Identity<Workspace>()
        let open = { try await HostConnection.open(destination, artifacts: artifacts, workspace: workspace) }
        let connection = try await open()
        let platform = try #require(connection.artifact?.platform)
        let release = try #require(connection.artifact?.release)
        let checkout = try await connection.send(baseline, project: repo.lastPathComponent, root: repo).project.path
        let cleanup = """
        pkill -f '[v]ersions/\(release)/pre-server serve'; sleep 0.5; rm -rf '\(checkout)' '\(checkout)-worktrees'; python3 -c "import json,os; p=os.path.expanduser('~/.pre/workspaces.json'); d=json.load(open(p)); d['projects']=[e for e in d.get('projects',[]) if e.get('path')!='\(checkout)']; json.dump(d,open(p,'w'),indent=2,sort_keys=True); os.chmod(p,0o600)"
        """
        do {
            let tree = Worktree(workspace: workspace, host: .init())
            let path = try await connection.prepare(tree, baseline: baseline).path
            var task: ExecutionRun?
            if connection.info?.capabilities.contains(.task) == true {
                guard case .run(let info) = try await connection.call(.start(worktree: tree, task: RemoteTaskSpec(argv: ["/bin/sh", "-c", "echo made > built.txt; sleep 90"]))) else {
                    Issue.record("task"); throw CancellationError()
                }
                task = info.run
            }
            let profile = ExecutionHostProfile(name: alias, address: .alias(alias))
            let record = try await RemoteTerminal.start(in: tree, path: path, place: .worktree, host: profile, over: connection, columns: 100, rows: 31)
            let shell = RemoteTerminal(record, initial: connection, open: open)
            var text = ""
            shell.onOutput = { data, _ in text += String(decoding: data, as: UTF8.self) }
            func type(_ line: String) { shell.send(Data(line.utf8)) }
            shell.resize(columns: 100, rows: 31)
            shell.attach()
            try await until("attached") { shell.state == .attached }
            type("echo at=$PWD on=$(hostname); stty size; cat *.txt\n")
            let name = await remote("hostname").trimmingCharacters(in: .whitespacesAndNewlines)
            try await until("host, folder, size") { text.contains("at=\(path) on=\(name)") && text.contains("31 100") }
            if task != nil { try await until("task's files") { text.contains("made") } }
            log("at \(path) on \(name), 100x31")

            // A counter in the foreground, a size change, and a dead network for a while.
            type("i=0; while [ $i -lt 400 ]; do i=$((i+1)); echo \"c$i.\"; sleep 0.1; done; stty size\n")
            try await until("counting") { text.contains("c5.") }
            try await until("foreground") { shell.terminal?.foreground != nil }
            shell.resize(columns: 90, rows: 20)
            await signalSSH(SIGKILL)
            try await until("noticed the drop") { shell.state != .attached }
            try await until("reattached") { shell.state == .attached }
            log("killed ssh; reattached, foreground \(shell.terminal?.foreground ?? "none")")

            await signalSSH(SIGSTOP)
            try await Task.sleep(for: .seconds(4))
            shell.noteWake()
            type("x")
            try await until("gave up on the stopped line") { shell.notice != nil }
            try await until("reattached after suspension") { shell.state == .attached }
            #expect(shell.notice?.contains("may not have arrived") == true)
            log("stopped ssh for 4 s; reattached with: \(shell.notice ?? "")")

            // Another build of the server finds the shell and leaves it alone.
            let other = try await LiveServerDeploy.variant(of: artifacts)
            defer { try? FileManager.default.removeItem(at: other.folder) }
            do {
                try await HostConnection.open(destination, artifacts: other, workspace: workspace).close()
                Issue.record("a busy owner was replaced")
            } catch ServerConnectError.busy(let owner, _) {
                #expect(owner.activeRuns >= 1)
                log("upgrade refused while busy")
            }
            if let extra = other.manifest.artifact(for: platform)?.release { _ = await remote("rm -rf ~/.pre/server/versions/'\(extra)'") }

            // Detached on purpose while it counts, then nothing is missing or repeated.
            shell.detach()
            try await Task.sleep(for: .seconds(2))
            shell.attach()
            try await until("resize seen after the job", seconds: 40) { text.contains("20 90") }
            for i in 1...400 where text.components(separatedBy: "c\(i).").count != 2 { Issue.record("c\(i) missing or repeated"); break }
            try await until("prompt") { shell.terminal?.foreground == nil }

            type("\u{15}sleep 80\n")
            try await until("job") { shell.terminal?.foreground == "sleep" }
            type("\u{3}")
            try await until("interrupted") { shell.terminal?.foreground == nil }
            type("echo two >> file.txt; exit 7\n")
            try await until("exit") { shell.state == .ended(.exited(7)) }
            log("400 lines once each, interrupt, exit 7")

            let after = try await open()
            defer { after.close() }
            let kept = await remote("cat '\(path)/file.txt'")
            #expect(kept == "one\ntwo\n")
            let status = try #require(try await after.worktrees().first)
            #expect(status.kept && (status.changedFiles ?? 0) >= 1)
            if let task {
                guard case .runs(let runs) = try await after.call(.runs) else { throw CancellationError() }
                #expect(runs.contains { $0.run == task && $0.outcome == nil })
                _ = try await after.call(.stop(run: task.id))
                log("task beside it still running")
            }
            log("edits kept: \(status.summary)")
            _ = await remote(cleanup)
        } catch {
            _ = await remote(cleanup)
            throw error
        }
    }
}
