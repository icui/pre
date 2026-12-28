import Darwin
import EditorCore
import Foundation
import PreExecution
import PreHostClient
@testable import PreServer
import Testing

/// Host terminals end to end: a real owner in a scratch home, the shared client session, and a
/// transport that can drop, freeze or go offline like a suspended iPad or a lost network.
@MainActor
@Suite(.serialized) struct HostTerminalTests {
    private let home: String
    private let workspace = Identity<Workspace>()
    private let host = ExecutionHostProfile(name: "Scratch", address: .manual(user: "u", host: "h", port: 22, identityFile: "/k"))

    init() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "ht-" + UUID().uuidString.prefix(8))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        home = folder.resolvingSymlinksInPath().path
    }

    private func until(_ what: String, seconds: Double = 10, _ done: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(seconds)
        while !done() {
            guard ContinuousClock.now < end else { Issue.record("timed out: \(what)"); throw CancellationError() }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// An owner, a line to it, and a prepared copy of a one-file repository.
    private func setUp() async throws -> (owner: ServerOwner, line: SocketTransport, tree: Worktree, path: String) {
        let runtime = try RuntimeDirectory.prepare(home: home)
        let line = SocketTransport(path: runtime.socketPath)
        let owner = try #require(try ServerOwner.start(runtime: runtime, home: home, release: line.artifact.release))
        let repo = URL(fileURLWithPath: home + "/src")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: false)
        try await GitTransfer.initialize(repo)
        try Data("one\n".utf8).write(to: repo.appending(path: "file.txt"))
        let preview = try await GitTransfer.preview(workspace: repo)
        let baseline = try await GitTransfer.capture(preview, untracked: preview.untracked)
        let connection = try await line.open(workspace)
        defer { connection.close() }
        _ = try await connection.send(baseline, folder: "~/synced/src", root: repo)
        let folder = try await connection.syncFolder(host: host.id, to: baseline)
        return (owner, line, folder.worktree, folder.path)
    }

    private final class Screen {
        var text = "", live = "", resets = 0
    }

    private func terminal(_ record: HostTerminalRecord, _ line: SocketTransport, initial: HostConnection? = nil) -> (RemoteTerminal, Screen) {
        let terminal = RemoteTerminal(record, initial: initial) { try await line.open(workspace) }
        let screen = Screen()
        terminal.onOutput = { data, isReplay in
            let text = String(decoding: data, as: UTF8.self)
            screen.text += text
            if !isReplay { screen.live += text }
        }
        terminal.onReset = { screen.text = ""; screen.resets += 1 }
        return (terminal, screen)
    }

    private func type(_ text: String, _ terminal: RemoteTerminal) { terminal.send(Data(text.utf8)) }

    @Test func survivesDetachDropAndFreeze() async throws {
        defer { try? FileManager.default.removeItem(atPath: home) }
        let (owner, line, tree, path) = try await setUp()
        defer { owner.shutdown() }
        let connection = try await line.open(workspace)
        let record = try await RemoteTerminal.start(in: tree, path: path, place: .syncedFolder, host: host, over: connection)
        let (shell, screen) = terminal(record, line, initial: connection)
        shell.resize(columns: 100, rows: 31)
        shell.attach()
        try await until("attached") { shell.state == .attached }
        type("echo at=$PWD; stty size; tty\n", shell)
        try await until("directory and size") { screen.text.contains("at=\(path)") && screen.text.contains("31 100") }
        #expect(!screen.text.contains("not a tty"))
        shell.resize(columns: 90, rows: 20)
        type("stty size\n", shell)
        try await until("resized") { screen.text.contains("20 90") }

        // A job in the foreground, then this device goes away on purpose. The owner won't retire.
        type("cd /; sleep 60\n", shell)
        try await until("foreground") { shell.terminal?.foreground == "sleep" && shell.terminal?.directory == "/" }
        shell.detach()
        try await until("closed") { owner.status(asking: nil).sessions == 0 }
        #expect(owner.status(asking: nil).activeRuns == 1 && owner.status(asking: nil).isBusy)

        // A relaunched client knows only the record. Interrupt still reaches the job.
        let (again, second) = terminal(record, line)
        again.resize(columns: 90, rows: 20)
        again.attach()
        try await until("reattached") { again.state == .attached }
        #expect(second.text.contains("at=\(path)") && second.live.isEmpty && again.terminal?.foreground == "sleep")
        type("\u{3}", again)
        try await until("interrupted") { again.terminal?.foreground == nil }

        // The network drops, and stays down for a moment. Nothing typed meanwhile is sent later.
        line.isOffline = true
        line.dropAll()
        try await until("noticed") { again.state != .attached }
        type("echo off$((1+1))line\n", again)
        #expect(again.notice?.contains("wasn’t sent") == true)
        line.isOffline = false
        again.noteWake()
        try await until("back") { again.state == .attached }
        type("echo n=$((20+3))\n", again)
        try await until("output after") { second.text.contains("n=23") }
        #expect(!second.text.contains("off2line"))
        #expect(second.text.components(separatedBy: "at=\(path)").count == 2)

        // Suspended: the connection looks open but nothing moves. What was typed is reported, not resent.
        again.notice = nil
        line.freezeAll()
        type("echo x >> /tmp/none$((1+1))\u{15}", again)
        again.noteWake()
        try await until("probe gave up", seconds: 12) { again.state == .attached && again.notice != nil }
        #expect(again.notice?.contains("may not have arrived") == true)

        // Edits outlive the shell and its exit status arrives.
        type("cd \(path.replacingOccurrences(of: " ", with: "\\ ")) && echo two >> file.txt; exit 7\n", again)
        try await until("exited") { again.state == .ended(.exited(7)) }
        #expect(try String(contentsOfFile: path + "/file.txt", encoding: .utf8) == "one\ntwo\n")
        let after = try await line.open(workspace)
        defer { after.close() }
        try await until("released") { !WorktreeLease.isHeld(on: home + "/.pre/projects/\(workspace.value.uuidString.lowercased())/worktrees/\(tree.id.value.uuidString.lowercased())") }
        let status = try #require(try await after.worktrees().first)
        #expect(status.changedFiles == 1 && !status.inUse)
        await #expect(throws: HostConnectionError.self) { try await after.call(.removeWorktree(worktree: status.id, discardingChanges: false)) }
    }

    @Test func commandsReportThatWorkEnded() async throws {
        defer { try? FileManager.default.removeItem(atPath: home) }
        let (owner, line, tree, path) = try await setUp()
        defer { owner.shutdown() }
        let connection = try await line.open(workspace)
        let record = try await RemoteTerminal.start(in: tree, path: path, place: .syncedFolder, host: host, over: connection)
        let (shell, screen) = terminal(record, line, initial: connection)
        shell.attach()
        try await until("attached") { shell.state == .attached }
        type("echo rea''dy\r", shell)
        try await until("prompt") { screen.text.contains("ready") }
        try await Task.sleep(for: .seconds(1.5))
        var ended = 0
        shell.onWorkEnded = { ended += 1 }

        // Typing alone runs nothing. A redirect is over before the host could report it.
        type("echo two >> file.txt", shell)
        try await Task.sleep(for: .seconds(1.5))
        #expect(ended == 0)
        type("\r", shell)
        try await until("quick command") { ended == 1 }
        #expect(try String(contentsOfFile: path + "/file.txt", encoding: .utf8) == "one\ntwo\n")

        // A longer one counts when it ends, not while it runs.
        type("sleep 3\r", shell)
        try await until("foreground") { shell.terminal?.foreground == "sleep" }
        try await Task.sleep(for: .seconds(1.2))
        #expect(ended == 1)
        try await until("longer command") { ended == 2 }

        type("exit\r", shell)
        try await until("exited") { shell.isOver }
        #expect(ended == 3)
        try await Task.sleep(for: .seconds(1.2))
        #expect(ended == 3)
    }

    @Test func sharesATasksWorktreeAndLeavesItRunning() async throws {
        defer { try? FileManager.default.removeItem(atPath: home) }
        let (owner, line, tree, path) = try await setUp()
        defer { owner.shutdown() }
        let connection = try await line.open(workspace)
        guard case .run(let task) = try await connection.call(.start(worktree: tree, task: RemoteTaskSpec(argv: ["/bin/sh", "-c", "echo made > built.txt; sleep 60"]))) else {
            Issue.record("task"); return
        }
        let record = try await RemoteTerminal.start(in: tree, path: path, place: .syncedFolder, host: host, over: connection)
        let (shell, screen) = terminal(record, line, initial: connection)
        shell.attach()
        try await until("attached") { shell.state == .attached }
        type("cat built.txt file.txt\n", shell)
        try await until("task files") { screen.text.contains("made\r\none") }
        // Ends a shell with a job in the foreground too.
        type("sleep 50\n", shell)
        try await until("busy") { shell.terminal?.foreground == "sleep" }
        shell.detach()
        // Relaunched and never shown, it doesn't know about the job until it attaches.
        let (hidden, _) = terminal(record, line)
        #expect(hidden.terminal == nil)
        #expect(await hidden.end(confirmed: false) == .busy("sleep"))
        #expect(hidden.state == .attached && hidden.terminal?.foreground == "sleep")
        #expect(await hidden.end(confirmed: true) == .ended)
        guard case .ended = hidden.state else { Issue.record("\(hidden.state)"); return }

        let other = try await line.open(workspace)
        defer { other.close() }
        guard case .runs(let list) = try await other.call(.runs) else { Issue.record("runs"); return }
        #expect(list.first { $0.run == task.run }?.outcome == nil && list.contains { $0.run == task.run })
        _ = try await other.call(.stop(run: task.run.id))

        // Another project can neither open a shell here nor see this one.
        let stranger = try await line.open(Identity<Workspace>())
        defer { stranger.close() }
        await #expect(throws: HostConnectionError.self) { try await stranger.call(.startTerminal(worktree: tree, columns: 80, rows: 24)) }
        await #expect(throws: HostConnectionError.self) {
            try await stranger.call(.startTerminal(worktree: Worktree(id: tree.id, workspace: Identity(stranger.info!.instance), host: tree.host), columns: 80, rows: 24))
        }
    }

    @Test func longOutputSlowsDownAndMissingOutputIsFlagged() async throws {
        defer { try? FileManager.default.removeItem(atPath: home) }
        let (owner, line, tree, path) = try await setUp()
        defer { owner.shutdown() }
        let connection = try await line.open(workspace)
        let record = try await RemoteTerminal.start(in: tree, path: path, place: .syncedFolder, host: host, over: connection)
        let (shell, screen) = terminal(record, line, initial: connection)
        shell.attach()
        try await until("attached") { shell.state == .attached }
        // Far more than the 8 MB a slow client may have queued: it must arrive whole.
        type("head -c 12000000 /dev/zero | tr '\\0' a; echo; echo do$((1+1))ne\n", shell)
        try await until("all of it", seconds: 40) { screen.text.hasSuffix("do2ne\r\n") || screen.text.suffix(400).contains("do2ne\r\n") }
        #expect(screen.text.utf8.reduce(0) { $0 + ($1 == 0x61 ? 1 : 0) } >= 12_000_000 && screen.resets == 0)

        shell.detach()
        let (late, tail) = terminal(record, line)
        late.attach()
        try await until("reattached") { late.state == .attached }
        #expect(tail.resets == 1 && late.notice?.contains("missing") == true)
        #expect(tail.text.contains("do2ne") && tail.text.utf8.count <= 2 * 1024 * 1024 + 65536)
        #expect(await late.end(confirmed: false) == .ended)
    }
}

/// `HostConnection`'s bootstrap answered locally, then the owner's socket.
@MainActor
final class SocketTransport: ServerTransport {
    let artifact: ServerArtifact
    private let manifest: ServerManifest
    private let path: String
    private var channels: [Channel] = []
    var isOffline = false

    init(path: String) {
        self.path = path
        let digest = String(repeating: "ab", count: 32)
        let version = ServerProtocol.serverVersion
        let json = """
        {"artifacts":[{"file":"f","platform":{"arch":"arm64","os":"Darwin"},"release":"\(version)-\(digest.prefix(12))","sha256":"\(digest)","size":1}],"protocolVersion":\(ServerProtocol.version),"version":"\(version)"}
        """
        manifest = try! JSONDecoder().decode(ServerManifest.self, from: Data(json.utf8))
        artifact = manifest.artifacts[0]
    }

    func open(_ workspace: Identity<Workspace>) async throws -> HostConnection {
        try await HostConnection.open(over: self, artifacts: ServerArtifacts(folder: URL(fileURLWithPath: "/"), manifest: manifest), workspace: workspace)
    }

    func dropAll() { channels.forEach { $0.end(.failed(.network("dropped"))) }; channels = [] }
    func freezeAll() { channels.forEach { $0.isFrozen = true }; channels = [] }

    func validate() throws {}
    func run(_ command: String, input: Data, limit: Duration) async -> ServerCommandOutput { .init(stdout: "", stderr: "", end: .closed) }

    func start(_ command: String, onEvent: @escaping @MainActor (ServerChannelEvent) -> Void) -> any ServerChannel {
        let fd = isOffline ? -1 : (try? UnixSocket.connected(to: path)) ?? -1
        let channel = Channel(fd, onEvent)
        guard fd >= 0 else { DispatchQueue.main.async { channel.end(.failed(.network("offline"))) }; return channel }
        channels.append(channel)
        let owner = OwnerStatus(release: artifact.release, version: "", protocolVersion: ServerProtocol.version, pid: 0,
                                activeRuns: 0, sessions: 0, pendingWork: 0, unfetchedResults: 0)
        let probe = "\(ServerBootstrap.probePrefix)platform=\(artifact.platform) release=\(artifact.release) installed=\(artifact.sha256)\n"
        DispatchQueue.main.async {
            onEvent(.stdout(Data(probe.utf8) + (try! LineCodec.encode(ActivationReport.ready(owner: owner)))))
            channel.read()
        }
        return channel
    }

    private final class Channel: ServerChannel {
        private let io: DispatchIO?
        private let onEvent: @MainActor (ServerChannelEvent) -> Void
        private var ended = false
        var isFrozen = false

        init(_ fd: Int32, _ onEvent: @escaping @MainActor (ServerChannelEvent) -> Void) {
            self.onEvent = onEvent
            io = fd < 0 ? nil : DispatchIO(type: .stream, fileDescriptor: fd, queue: .main) { _ in Darwin.close(fd) }
            io?.setLimit(lowWater: 1)
        }

        func read() {
            io?.read(offset: 0, length: .max, queue: .main) { [weak self] done, data, _ in
                MainActor.assumeIsolated {
                    guard let self, !self.ended, !self.isFrozen else { return }
                    if let data, !data.isEmpty { self.onEvent(.stdout(Data(data))) }
                    if done { self.end(.failed(.network("closed"))) }
                }
            }
        }

        func write(_ data: Data) {
            guard !ended, !isFrozen else { return }
            io?.write(offset: 0, data: data.withUnsafeBytes { DispatchData(bytes: $0) }, queue: .main) { _, _, _ in }
        }

        func end(_ end: ServerChannelEnd) {
            guard !ended else { return }
            ended = true
            io?.close(flags: .stop)
            onEvent(.end(end))
        }

        func close() { DispatchQueue.main.async { self.end(.closed) } }
    }
}
