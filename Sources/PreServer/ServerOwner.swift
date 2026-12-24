#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Dispatch
import Foundation
import PreExecution

/// The persistent per-user owner. It holds the runtime lock, listens on the private socket and
/// keeps runs alive across client disconnects. Everything runs on the main queue.
@MainActor
public final class ServerOwner {
    public let runtime: RuntimeDirectory
    /// The installation this owner runs from (`Installation.release`).
    public let release: String
    /// Called after the owner retired on request, idle, with its socket and lock released.
    public var onRetire: (() -> Void)?
    /// Git operations and result captures in flight; they count as work, so `retire` refuses.
    private var pendingWork = 0
    /// Runs whose result was captured and not yet fetched; they keep the owner from retiring.
    private var unfetched: Set<ProcessRunID> = []
    /// Finished runs whose client already received completion and won't call `retrieve`.
    private var acknowledged: Set<ProcessRunID> = []
    private let expectedUID: uid_t
    private let sessionTimeout: Duration
    private let store: ProjectStore
    private let service: ExecutionService
    private var lockFD: Int32
    private var listenFD: Int32
    private var acceptSource: DispatchSourceRead?
    private var connections: [Int: Connection] = [:]
    private var nextConnection = 0
    private var runs: [ProcessRunID: ExecutionRun] = [:]
    /// Connections streaming each run. One service observer fans out to all of them.
    private var watchers: [ProcessRunID: Set<Int>] = [:]
    private let instance = UUID()
    private var captureState: [ProcessRunID: RunInfo.Capture] = [:]
    /// Shells still running.
    private var terminals: [ProcessRunID: HostTerminal] = [:]
    /// Each terminal's last state, kept after it ends.
    private var terminalStates: [ProcessRunID: TerminalState] = [:]
    /// Running noninteractive tasks.
    private var tasks: [ProcessRunID: HostTask] = [:]
    /// Host path and starting snapshot per run, reported in `RunInfo` for path mapping and results.
    private var runWorktreePaths: [ProcessRunID: String] = [:]
    private var runStartSnapshots: [ProcessRunID: CommitID] = [:]
    /// Cached login-shell environment for the host account.
    private var hostEnvironment: [String: String]?
    private var envCaptureTask: Task<[String: String], Never>?

    // The owner is private to one SSH account. Reserve before suspending for Git.
    private struct Receipt {
        let workspace: Identity<Workspace>
        var reply: ServerMessage.Reply = .pending
    }
    private var receipts: [UUID: Receipt] = [:]
    private var completed: [UUID] = []

    private func respond(_ request: ServerRequest, _ reply: ServerMessage.Reply, to connection: Connection) {
        if request.op.recordsOutcome, connection.workspace != nil, receipts[request.operationID]?.reply == .pending {
            receipts[request.operationID]?.reply = reply
            completed.append(request.operationID)
            if completed.count > 4096 { receipts[completed.removeFirst()] = nil }
        }
        send(.reply(id: request.id, reply: reply), to: connection)
    }
    /// Prepared checkouts shared by runs in the same worktree.
    private var checkouts: [Identity<Worktree>: Checkout] = [:]
    /// Worktrees being built, so a retried `prepare` can't build the same one twice.
    private var preparing: Set<Identity<Worktree>> = []
    /// The latest sync of each workspace's synced folder, while it runs.
    private var syncing: [Identity<Workspace>: Task<SyncedFolder, Error>] = [:]
    /// Result capture, started on the host when a run ends whether or not anyone is attached.
    private var captures: [ProcessRunID: Task<CommitID, Error>] = [:]
    private let log: (String) -> Void

    private struct Checkout {
        let path: String
        let snapshot: CommitID
        let tree: Worktree
    }

    @MainActor private final class Connection {
        let id: Int
        let channel: DispatchIO
        var clone: FileHandle?
        var buffer = Data()
        var workspace: Identity<Workspace>?
        var open = true
        /// Bytes handed to the channel and not yet written.
        var pending = 0
        /// When the client last sent anything; greeted sessions ping every `heartbeatInterval`.
        var lastHeard = ContinuousClock.now

        init(id: Int, channel: DispatchIO) {
            self.id = id
            self.channel = channel
        }
    }

    /// Take the runtime lock and start listening. Returns `nil` when another owner holds the lock.
    /// `expectedUID` is the only peer accepted; it defaults to this process's own account.
    /// Projects live under `<home>/.pre/server/projects` (see `ProjectStore`).
    public static func start(runtime: RuntimeDirectory, home: String, release: String = Installation.unpackaged,
                             expectedUID: uid_t = getuid(), sessionTimeout: Duration = ServerProtocol.sessionTimeout,
                             log: @escaping (String) -> Void = { _ in }) throws -> ServerOwner? {
        let lock = open(runtime.lockPath, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw RuntimeDirectoryError.system("open \(runtime.lockPath)", errno: errno) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            close(lock)
            if code == EWOULDBLOCK { return nil }
            throw RuntimeDirectoryError.system("flock \(runtime.lockPath)", errno: code)
        }
        // Holding the lock means any socket entry is stale. Remove only a socket, never a file.
        var info = stat()
        if lstat(runtime.socketPath, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFSOCK else {
                close(lock)
                throw RuntimeDirectoryError.unsafe(runtime.socketPath, reason: "not a socket")
            }
            unlink(runtime.socketPath)
        }
        let listener: Int32
        do { listener = try UnixSocket.listening(at: runtime.socketPath) } catch { close(lock); throw error }
        let owner = ServerOwner(runtime: runtime, home: home, release: release, expectedUID: expectedUID,
                                sessionTimeout: sessionTimeout, lockFD: lock, listenFD: listener, log: log)
        owner.listen()
        return owner
    }

    private init(runtime: RuntimeDirectory, home: String, release: String, expectedUID: uid_t,
                 sessionTimeout: Duration, lockFD: Int32, listenFD: Int32, log: @escaping (String) -> Void) {
        self.runtime = runtime
        self.sessionTimeout = sessionTimeout
        self.release = release
        store = ProjectStore(home: home, uid: expectedUID)
        self.expectedUID = expectedUID
        self.lockFD = lockFD
        self.listenFD = listenFD
        self.log = log
        service = ExecutionService(capabilities: [.task, .terminal])
        // Warm the host login-shell environment in the background so the first task starts fast.
        let envHome = home
        envCaptureTask = Task.detached { HostEnvironment.capture(home: envHome) }
    }

    public var info: ServerInfo {
        ServerInfo(instance: instance, release: release, version: ServerProtocol.serverVersion, protocolVersion: ServerProtocol.version,
                   capabilities: service.capabilities.sorted { $0.rawValue < $1.rawValue }, pid: getpid())
    }

    /// Release and busy state, as seen by `asking` (not counted as a session).
    func status(asking: Int?) -> OwnerStatus {
        // A run whose outcome is missing (or unreadable) is still working.
        let active = runs.keys.filter { (try? service.result($0)) == nil }.count
        // A greeted client that stopped pinging is gone or suspended; it no longer holds back an
        // upgrade (retiring closes it, and it reconnects when it comes back). MCP helpers never
        // greet; they run on this host and their connection closes when they exit.
        let now = ContinuousClock.now
        let sessions = connections.values.filter { connection in
            connection.id != asking && (connection.workspace == nil || now - connection.lastHeard < sessionTimeout)
        }.count
        return OwnerStatus(release: release, version: ServerProtocol.serverVersion, protocolVersion: ServerProtocol.version,
                           pid: getpid(), activeRuns: active, sessions: sessions,
                           pendingWork: pendingWork, unfetchedResults: unfetched.count)
    }

    private func listen() {
        let source = DispatchSource.makeReadSource(fileDescriptor: listenFD, queue: .main)
        source.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.acceptPending() } }
        source.resume()
        acceptSource = source
    }

    private func acceptPending() {
        let fd = accept(listenFD, nil, nil)
        guard fd >= 0 else { return }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        // The kernel reports the peer's account. Anyone else is dropped before reading a byte.
        guard let peer = UnixSocket.peerUID(fd), peer == expectedUID else {
            log("rejected peer uid \(UnixSocket.peerUID(fd).map(String.init) ?? "unknown")")
            close(fd)
            return
        }
        #if canImport(Darwin)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        #endif
        nextConnection += 1
        let id = nextConnection
        let channel = DispatchIO(type: .stream, fileDescriptor: fd, queue: .main) { _ in close(fd) }
        channel.setLimit(lowWater: 1)
        let connection = Connection(id: id, channel: channel)
        connections[id] = connection
        channel.read(offset: 0, length: Int.max, queue: .main) { [weak self] done, data, error in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let data, !data.isEmpty { self.receive(Data(data), on: connection) }
                if done { self.disconnect(connection) }
            }
        }
    }

    // No workspace lookup or plan storage here. A grant dies with the originating connection.
    private var planClients: [UUID: Int] = [:]
    private var planCalls: [UUID: (token: UUID, helper: Int, request: Int)] = [:]

    private func finishPlanCall(_ ticket: UUID, data: Data? = nil) {
        guard let call = planCalls.removeValue(forKey: ticket), let helper = connections[call.helper] else { return }
        send(.reply(id: call.request, reply: .planResult(data: data)), to: helper)
    }

    private func revokePlan(_ token: UUID) {
        planClients[token] = nil
        for (ticket, call) in planCalls where call.token == token { finishPlanCall(ticket) }
    }

    private func receive(_ bytes: Data, on connection: Connection) {
        connection.lastHeard = .now
        connection.buffer.append(bytes)
        guard connection.buffer.count < 4 * 1024 * 1024 else {
            send(.reply(id: 0, reply: .failure(reason: .invalidRequest(message: "request too large"))), to: connection)
            disconnect(connection)
            return
        }
        // A large upload line arrives in many reads; look for line ends only when one came in.
        guard bytes.contains(0x0A) else { return }
        for line in LineCodec.takeLines(&connection.buffer) where connection.open && !line.isEmpty {
            guard let request = try? JSONDecoder().decode(ServerRequest.self, from: line) else {
                // Unknown operations (a file read, say) fail here. Echo the id when it is readable.
                struct Envelope: Decodable { let id: Int }
                let id = (try? JSONDecoder().decode(Envelope.self, from: line))?.id ?? 0
                send(.reply(id: id, reply: .failure(reason: .invalidRequest(message: "unknown or malformed request"))),
                     to: connection)
                continue
            }
            if case .planRequest(let token, let line) = request.op {
                guard connection.workspace == nil, let id = planClients[token], let client = connections[id],
                      ContinuousClock.now - client.lastHeard < sessionTimeout,
                      line.utf8.count <= ServerProtocol.maxChunk else {
                    send(.reply(id: request.id, reply: .planResult(data: nil)), to: connection)
                    continue
                }
                let ticket = UUID()
                planCalls[ticket] = (token, connection.id, request.id)
                send(.planCall(token: token, ticket: ticket, line: line), to: client)
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(15))
                    self?.finishPlanCall(ticket)
                }
                continue
            }
            if let workspace = connection.workspace {
                guard request.instance == instance else {
                    send(.reply(id: request.id, reply: .unknown), to: connection)
                    continue
                }
                if case .lookup(let key) = request.op {
                    let receipt = receipts[key]
                    let reply = receipt?.workspace == workspace ? receipt?.reply : nil
                    send(.reply(id: request.id, reply: reply ?? .unknown), to: connection)
                    continue
                }
                if request.op.recordsOutcome {
                    guard receipts[request.operationID] == nil else {
                        send(.reply(id: request.id, reply: .unknown), to: connection)
                        continue
                    }
                    receipts[request.operationID] = Receipt(workspace: workspace)
                }
            }
            if let workspace = connection.workspace, request.op.isGitOperation {
                // Git work suspends; replies to later requests may arrive first.
                pendingWork += 1
                Task { [weak self] in
                    guard let self else { return }
                    let reply = await Self.reply { try await self.handleGit(request.op, in: workspace, on: connection) }
                    self.pendingWork -= 1
                    self.respond(request, reply, to: connection)
                }
                continue
            }
            if case .retire = request.op, connection.workspace == nil {
                retire(request.id, on: connection)
                continue
            }
            respond(request, Self.replySync { try handle(request.op, on: connection) }, to: connection)
        }
    }

    private static func replySync(_ body: () throws -> ServerMessage.Reply) -> ServerMessage.Reply {
        do { return try body() } catch let failure as ServerFailure { return .failure(reason: failure) }
        catch { return .failure(reason: .invalidRequest(message: String(describing: error))) }
    }

    private static func reply(_ body: () async throws -> ServerMessage.Reply) async -> ServerMessage.Reply {
        do { return try await body() } catch let failure as ServerFailure { return .failure(reason: failure) }
        catch { return .failure(reason: .invalidRequest(message: String(describing: error))) }
    }

    private func handleGit(_ op: ServerRequest.Operation, in workspace: Identity<Workspace>, on connection: Connection) async throws -> ServerMessage.Reply {
        switch op {
        case .beginClone(let source):
            let home = store.home
            connection.clone = try await Task.detached { try HostClone(home: home).export(source) }.value
            return .ok
        case .haves:
            return .commits(list: try await store.haves(workspace))
        case .importSnapshot(let transfer, let baseline, let size, let project):
            return .project(try await store.importSnapshot(transfer, baseline: baseline, size: size, name: project,
                                                           in: workspace, keeping: Set(checkouts.keys.map(\.value))))
        case .prepare(let worktree, let snapshot):
            guard worktree.workspace == workspace else { throw ServerFailure.wrongWorkspace }
            guard checkouts[worktree.id] == nil, !preparing.contains(worktree.id) else { throw ServerFailure.worktreeInUse }
            preparing.insert(worktree.id)
            defer { preparing.remove(worktree.id) }
            let prepared = try await store.prepare(worktree, snapshot: snapshot)
            checkouts[worktree.id] = Checkout(path: prepared.path, snapshot: snapshot, tree: worktree)
            return .prepared(prepared)
        case .syncedFolder(let host):
            return .syncedFolder(try await store.syncedFolder(host: host, in: workspace))
        case .syncFolder(let host, let snapshot, let branch, let replacing):
            // One at a time: each compares the folder with what the one before wrote.
            let previous = syncing[workspace]
            let work = Task {
                _ = await previous?.result
                return try await self.store.sync(snapshot, branch: branch, host: host, replacing: replacing, in: workspace)
            }
            syncing[workspace] = work
            defer { if syncing[workspace] == work { syncing[workspace] = nil } }
            let folder = try await work.value
            // A task in a folder with host changes starts from those too, so it's captured then.
            checkouts[folder.worktree.id] = folder.changes == nil
                ? Checkout(path: folder.path, snapshot: snapshot, tree: folder.worktree) : nil
            return .syncedFolder(folder)
        case .start(let worktree, let task, let live):
            guard worktree.workspace == workspace else { throw ServerFailure.wrongWorkspace }
            return .run(info: try await startTask(worktree, task: task, live: live))
        case .startDirectoryTask(let directory, let task):
            return .run(info: try await startDirectoryTask(directory, in: workspace, task: task))
        case .folderBranch(let directory):
            return .branch(name: await store.branch(of: try hostFolder(directory)))
        case .retrieve(let id):
            _ = try authorized(id, in: workspace)
            guard let capture = captures[id], let startSnapshot = runStartSnapshots[id] else {
                throw ServerFailure.noResult(message: "the run has not finished")
            }
            let result: CommitID
            do { result = try await capture.value } catch { throw ServerFailure.noResult(message: String(describing: error)) }
            let bundle = try await store.bundle(result: result, run: id, snapshot: startSnapshot, in: workspace)
            // Fetched, or too large for this path to ever deliver: either way it no longer holds the owner.
            unfetched.remove(id)
            guard bundle.count <= 2 * ServerProtocol.maxChunk else {
                throw ServerFailure.noResult(message: "the result is larger than this early transfer path allows")
            }
            return .result(RunResult(snapshot: startSnapshot, result: result, bundle: bundle))
        case .startTerminal(let worktree, let columns, let rows):
            guard worktree.workspace == workspace else { throw ServerFailure.wrongWorkspace }
            let path = try await store.verifiedPath(worktree)
            // A terminal can edit files in this worktree, so any cached preparation snapshot is stale.
            checkouts[worktree.id] = nil
            let info = try startTerminal(worktree, path: path, columns: columns, rows: rows)
            // Someone worked here by hand: it stays until they release or remove it.
            try? await store.keep(ProjectStore.worktreeID(worktree), true, in: workspace)
            return .run(info: info)
        case .reviewWorktree(let id, let run):
            return .worktreeChanges(try await store.changes(id, run: run, in: workspace))
        case .worktrees:
            return .worktrees(list: try await store.worktrees(workspace))
        case .keepWorktree(let id, let keep):
            try await store.keep(id, keep, in: workspace)
            return .ok
        case .removeWorktree(let id, let discardingChanges):
            try await store.remove(id, discardingChanges: discardingChanges, in: workspace)
            forgetCheckout(id)
            return .ok
        case .promoteWorktree(let id, let branch, let base):
            let path = try await store.promote(id, branch: branch, base: base, in: workspace)
            forgetCheckout(id)
            return .promoted(path: path)
        default:
            throw ServerFailure.invalidRequest(message: "not a Git operation")
        }
    }

    /// A worktree that was removed or promoted takes no new runs. One whose run ended keeps its
    /// snapshot here, so that run's captured result can still be fetched.
    private func forgetCheckout(_ id: String) {
        for (key, checkout) in checkouts where key.value.uuidString.lowercased() == id {
            if !runs.values.contains(where: { $0.worktree == checkout.tree }) { checkouts[key] = nil }
        }
    }

    private func handle(_ op: ServerRequest.Operation, on connection: Connection) throws -> ServerMessage.Reply {
        if case .status = op {
            guard connection.workspace == nil else { throw ServerFailure.alreadyGreeted }
            return .status(owner: status(asking: connection.id))
        }
        if case .hello(let version, let workspace) = op {
            guard connection.workspace == nil else { throw ServerFailure.alreadyGreeted }
            guard version == ServerProtocol.version else { throw ServerFailure.unsupportedProtocol(version: version) }
            connection.workspace = workspace
            return .hello(info: info)
        }
        guard let workspace = connection.workspace else { throw ServerFailure.helloRequired }
        switch op {
        case .hello, .status, .retire, .lookup:
            throw ServerFailure.alreadyGreeted
        case .planRequest:
            throw ServerFailure.alreadyGreeted
        case .planAccess(let token, let enabled):
            guard planClients[token] == nil || planClients[token] == connection.id else { return .unknown }
            if enabled { planClients[token] = connection.id } else { revokePlan(token) }
            return .ok
        case .planAnswer(let ticket, let data):
            guard let call = planCalls[ticket], planClients[call.token] == connection.id else { return .unknown }
            finishPlanCall(ticket, data: data)
            return .ok
        case .ping:
            return .ok
        case .cloneProjects:
            return .cloneProjects(paths: try HostClone(home: store.home).projects())
        case .previewClone(let path):
            return .cloneSource(source: try HostClone(home: store.home).preview(path))
        case .readClone:
            guard let file = connection.clone else { throw ServerFailure.invalidRequest(message: "No clone in progress") }
            let data = try file.read(upToCount: ServerProtocol.maxChunk) ?? Data()
            if data.isEmpty { connection.clone = nil }
            return .cloneChunk(data: data)
        case .upload(let transfer, let chunk):
            try store.append(chunk, to: transfer, in: workspace)
            return .ok
        case .startDirectoryTerminal(let directory, let columns, let rows):
            let info = try startDirectoryTerminal(try hostFolder(directory), in: workspace, columns: columns, rows: rows)
            return .run(info: info)
        case .beginClone, .haves, .importSnapshot, .prepare, .syncedFolder, .syncFolder, .start, .startDirectoryTask, .folderBranch,
             .retrieve, .startTerminal, .worktrees, .reviewWorktree, .keepWorktree, .removeWorktree, .promoteWorktree:
            throw ServerFailure.invalidRequest(message: "not a synchronous operation")
        case .runs:
            return .runs(list: runs.values.filter { $0.worktree.workspace == workspace }
                .map { snapshot($0) })
        case .agentProfiles:
            let stored = try HostAgentProfiles.load(home: store.home)
            return .agentProfiles(list: stored.profiles)
        case .saveAgentProfiles(let profiles, let replacing):
            let saved = try HostAgentProfiles.save(profiles, replacing: replacing, home: store.home, uid: expectedUID)
            return .agentProfiles(list: saved)
        case .attach(let id, let after, let expectedAccount):
            let run = try authorized(id, in: workspace)
            if let expectedAccount, run.account != expectedAccount {
                throw ServerFailure.invalidRequest(message: "Cannot reattach run under a different account.")
            }
            guard watchers[id]?.contains(connection.id) != true else { throw ServerFailure.alreadyAttached(run: id) }
            guard after >= 0, after <= (try service.cursor(id)) else {
                throw ServerFailure.invalidRequest(message: "Invalid run cursor")
            }
            let gap = try service.replay(id, after: after) { sequence, event in
                send(.event(run: id, sequence: sequence, event: event), to: connection)
            }
            if try service.result(id) == nil, connection.open {
                watchers[id, default: []].insert(connection.id)
                try service.observe(id) { [weak self] event in self?.deliver(event, for: id) }
            }
            return .run(info: snapshot(run, gap: gap))
        case .detach(let id):
            _ = try authorized(id, in: workspace)
            unwatch(id, by: connection.id)
            return .ok
        case .stop(let id, let discardResult):
            let run = try authorized(id, in: workspace)
            if try service.result(id) != nil {
                acknowledged.insert(id)
                unfetched.remove(id)
                if run.kind == .terminal {
                    service.close(id)
                    runs[id] = nil
                    terminalStates[id] = nil
                }
            } else {
                try service.stop(id)
                if discardResult && run.kind == .task { acknowledged.insert(id) }
            }
            return .ok
        case .input(let id, let data):
            _ = try authorized(id, in: workspace)
            guard data.count <= ServerProtocol.maxInput, terminals[id]?.write(data) == true else {
                throw ServerFailure.invalidRequest(message: "the terminal isn’t taking input")
            }
            return .ok
        case .resize(let id, let columns, let rows):
            _ = try authorized(id, in: workspace)
            try Self.checkSize(columns, rows)
            terminals[id]?.resize(columns: columns, rows: rows)
            terminalStates[id] = terminals[id]?.state ?? terminalStates[id]
            return .ok
        }
    }

    private static func checkSize(_ columns: Int, _ rows: Int) throws {
        guard (1...4096).contains(columns), (1...4096).contains(rows) else { throw ServerFailure.invalidRequest(message: "invalid terminal size") }
    }

    private func startTerminal(_ worktree: Worktree, path: String, columns: Int, rows: Int) throws -> RunInfo {
        try Self.checkSize(columns, rows)
        let id = ProcessRunID()
        // One hold for the owner, until the worktree's edits are noted, and one the shell inherits.
        let lease = try store.begin(id, label: "Terminal", in: worktree)
        let terminal: HostTerminal
        do {
            guard let inherited = WorktreeLease.take(on: path) else { throw ServerFailure.worktreeInUse }
            terminal = try HostTerminal(directory: path, worktree: ProjectStore.worktreeID(worktree), home: store.home,
                                        columns: columns, rows: rows, lease: inherited)
        } catch {
            Task { await store.end(id, in: worktree) }
            if let failure = error as? HostTerminal.Failure { throw ServerFailure.invalidRequest(message: failure.message) }
            throw error
        }
        let run = try service.start(id: id, in: worktree, kind: .terminal) { _, emit in
            terminal.onOutput = { emit(.pty($0)) }
            terminal.onExit = { [weak self] outcome in
                guard let self else { return }
                terminals[id] = nil
                pendingWork += 1
                Task {
                    let manager = try? self.store.manager(worktree.workspace)
                    try? await manager?.saveResult(id, in: ProjectStore.worktreeID(worktree))
                    await self.store.end(id, in: worktree)
                    withExtendedLifetime(lease) {}
                    self.pendingWork -= 1
                }
                emit(.finished(outcome))
            }
            return { terminal.hangUp() }
        }
        terminal.onState = { [weak self] state in
            guard let self else { return }
            terminalStates[id] = state
            for target in watchers[id] ?? [] {
                if let connection = connections[target] { send(.terminal(run: id, state: state), to: connection) }
            }
        }
        terminals[id] = terminal
        terminalStates[id] = terminal.state
        runs[id] = run
        return snapshot(run)
    }

    /// One of the host's own folders, the home folder when `directory` is empty.
    private func hostFolder(_ directory: String) throws -> String {
        let resolved = directory.isEmpty ? store.home : directory
        guard resolved.hasPrefix("/"), let path = WorktreeFiles.canonical(resolved), WorktreeFiles.isDirectory(path) else {
            throw ServerFailure.invalidRequest(message: "Folder not found on host: \(resolved)")
        }
        return path
    }

    private func startDirectoryTerminal(_ path: String, in workspace: Identity<Workspace>, columns: Int, rows: Int) throws -> RunInfo {
        try Self.checkSize(columns, rows)
        let id = ProcessRunID()
        let terminal: HostTerminal
        do {
            terminal = try HostTerminal(directory: path, worktree: nil, home: store.home,
                                        columns: columns, rows: rows, lease: nil)
        } catch {
            if let failure = error as? HostTerminal.Failure { throw ServerFailure.invalidRequest(message: failure.message) }
            throw error
        }
        let handle = Worktree(id: Identity(), workspace: workspace, host: Identity())
        let run = try service.start(id: id, in: handle, kind: .terminal) { _, emit in
            terminal.onOutput = { emit(.pty($0)) }
            terminal.onExit = { [weak self] outcome in
                guard let self else { return }
                terminals[id] = nil
                emit(.finished(outcome))
            }
            return { terminal.hangUp() }
        }
        terminal.onState = { [weak self] state in
            guard let self else { return }
            terminalStates[id] = state
            for target in watchers[id] ?? [] {
                if let connection = connections[target] { send(.terminal(run: id, state: state), to: connection) }
            }
        }
        terminals[id] = terminal
        terminalStates[id] = terminal.state
        runs[id] = run
        return snapshot(run)
    }

    // MARK: Slow terminal clients

    /// Output waits once this much is queued for a client, so a fast command slows down to what
    /// the network carries instead of losing the connection.
    private static let pauseAbove = 1024 * 1024, resumeBelow = 256 * 1024
    /// A client that takes nothing for this long no longer holds the terminal back.
    private static let stallLimit: Duration = .seconds(5)

    private func pauseIfBehind(_ id: ProcessRunID) {
        guard let terminal = terminals[id], terminal.pausedSince == nil,
              (watchers[id] ?? []).contains(where: { (connections[$0]?.pending ?? 0) > Self.pauseAbove }) else { return }
        terminal.pause()
        checkStall(id, pending: [:])
    }

    /// Drop attached clients whose queue hasn't moved since the last look.
    private func checkStall(_ id: ProcessRunID, pending last: [Int: Int]) {
        guard let since = terminals[id]?.pausedSince else { return }
        var now: [Int: Int] = [:]
        for target in watchers[id] ?? [] {
            guard let connection = connections[target] else { continue }
            if connection.pending > Self.resumeBelow, last[target] == connection.pending {
                log("dropped a terminal client that stopped reading")
                disconnect(connection, discardingOutput: true)
            } else {
                now[target] = connection.pending
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(Int(Self.stallLimit.components.seconds))) { [weak self] in
            guard let self, self.terminals[id]?.pausedSince == since else { return }
            self.checkStall(id, pending: now)
        }
    }

    private func resumeCaughtUp() {
        for (id, terminal) in terminals where terminal.pausedSince != nil {
            if (watchers[id] ?? []).allSatisfy({ (connections[$0]?.pending ?? 0) < Self.resumeBelow }) { terminal.unpause() }
        }
    }

    private func authorized(_ id: ProcessRunID, in workspace: Identity<Workspace>) throws -> ExecutionRun {
        guard let run = runs[id], run.worktree.workspace == workspace else { throw ServerFailure.unknownRun(run: id) }
        return run
    }

    private func resolvedHostEnvironment() async -> [String: String] {
        if let cached = hostEnvironment { return cached }
        if let pending = envCaptureTask {
            let captured = await pending.value
            hostEnvironment = captured
            envCaptureTask = nil
            return captured
        }
        let home = store.home
        let captured = await Task.detached { HostEnvironment.capture(home: home) }.value
        hostEnvironment = captured
        return captured
    }

    private func check(_ spec: RemoteTaskSpec) throws {
        guard service.capabilities.contains(.task) else { throw ServerFailure.unsupported(kind: .task) }
        guard !spec.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ServerFailure.invalidRequest(message: "task command must not be empty")
        }
    }

    /// Run a task in one of the host's own folders. Pre doesn't manage it, so there's no lease, and
    /// no result is captured.
    private func startDirectoryTask(_ directory: String, in workspace: Identity<Workspace>, task spec: RemoteTaskSpec) async throws -> RunInfo {
        try check(spec)
        let path = try hostFolder(directory)
        let environment = await resolvedHostEnvironment()
        let hostTask: HostTask
        do {
            hostTask = try HostTask(spec: spec, worktreePath: path, worktreeID: nil, home: store.home, baseEnvironment: environment, lease: nil)
        } catch let failure as HostTask.Failure {
            throw ServerFailure.invalidRequest(message: failure.message)
        }
        let handle = Worktree(id: Identity(), workspace: workspace, host: Identity())
        let run = try service.start(id: ProcessRunID(), in: handle, kind: .task) { id, emit in
            hostTask.onOutput = { stream, bytes in emit(.output(stream, bytes)) }
            hostTask.onExit = { [weak self] outcome in
                self?.tasks[id] = nil
                emit(.finished(outcome))
            }
            return { hostTask.cancel() }
        }
        tasks[run.id] = hostTask
        runWorktreePaths[run.id] = path
        runs[run.id] = run
        return snapshot(run)
    }

    private func startTask(_ worktree: Worktree, task spec: RemoteTaskSpec, live: Bool = false) async throws -> RunInfo {
        try check(spec)

        let path: String
        let startSnapshot: CommitID
        if !live, let checkout = checkouts[worktree.id], checkout.tree == worktree, WorktreeFiles.isDirectory(checkout.path) {
            path = checkout.path
            startSnapshot = checkout.snapshot
        } else {
            // Explicit build of an existing managed worktree (e.g. an agent or terminal worktree):
            // verify ownership, capture its starting revision without cleaning or resetting it.
            do {
                path = try await store.verifiedPath(worktree)
            } catch {
                throw ServerFailure.notPrepared
            }
            startSnapshot = try await store.captureStartingState(at: path, in: worktree.workspace)
        }

        let baseEnv = await resolvedHostEnvironment()
        let runID = ProcessRunID()
        let label = spec.label.isEmpty ? (spec.command as NSString).lastPathComponent : spec.label
        let lease = try store.begin(runID, label: label, in: worktree)
        let hostTask: HostTask
        do {
            guard let inherited = WorktreeLease.take(on: path) else { throw ServerFailure.worktreeInUse }
            hostTask = try HostTask(spec: spec, worktreePath: path, worktreeID: ProjectStore.worktreeID(worktree),
                                    home: store.home, baseEnvironment: baseEnv, lease: inherited)
        } catch {
            Task { await store.end(runID, in: worktree) }
            if let failure = error as? HostTask.Failure {
                throw ServerFailure.invalidRequest(message: failure.message)
            }
            throw error
        }

        let run = try service.start(id: runID, in: worktree, kind: .task) { id, emit in
            hostTask.onOutput = { stream, bytes in emit(.output(stream, bytes)) }
            hostTask.onExit = { [weak self] outcome in
                guard let self else { return }
                self.tasks[id] = nil
                // Capture starts before anyone hears the run finished, so `retrieve` always finds it.
                // It counts as work until done, so an upgrade can't cut it short.
                self.pendingWork += 1
                self.captureState[id] = .capturing
                self.captures[id] = Task { [weak self] in
                    guard let self else { throw CancellationError() }
                    defer { self.pendingWork -= 1 }
                    let result = await Result { try await self.store.capture(checkout: path, snapshot: startSnapshot, run: id,
                                                                            in: worktree.workspace) }
                    await self.store.end(id, in: worktree)
                    withExtendedLifetime(lease) {}
                    switch result {
                    case .success(let commit): self.captureState[id] = .ready(commit)
                    case .failure(let error): self.captureState[id] = .failed(String(describing: error))
                    }
                    let commit = try result.get()
                    if !self.acknowledged.contains(id) { self.unfetched.insert(id) }
                    return commit
                }
                emit(.finished(outcome))
            }
            return { hostTask.cancel() }
        }
        tasks[run.id] = hostTask
        runWorktreePaths[run.id] = path
        runStartSnapshots[run.id] = startSnapshot
        runs[run.id] = run
        return self.snapshot(run)
    }

    private func snapshot(_ run: ExecutionRun, gap: Bool = false) -> RunInfo {
        RunInfo(run: run, outcome: try? service.result(run.id), capture: captureState[run.id] ?? .waiting,
                cursor: (try? service.cursor(run.id)) ?? 0, gap: gap,
                approvals: (try? service.approvals(run.id)) ?? [], terminal: terminalStates[run.id],
                worktreePath: runWorktreePaths[run.id], startSnapshot: runStartSnapshots[run.id])
    }

    private func deliver(_ event: ExecutionEvent, for id: ProcessRunID) {
        guard let sequence = try? service.cursor(id) else { return }
        let targets = watchers[id] ?? []
        if case .finished = event { watchers[id] = nil }
        for target in targets {
            if let connection = connections[target] { send(.event(run: id, sequence: sequence, event: event), to: connection) }
        }
        pauseIfBehind(id)
    }

    private func unwatch(_ id: ProcessRunID, by connection: Int) {
        guard watchers[id]?.remove(connection) != nil, watchers[id]?.isEmpty == true else { return }
        watchers[id] = nil
        try? service.observe(id, with: nil)
    }

    /// A client that stops reading is dropped once 8 MB is queued for it, instead of growing the
    /// shared owner without bound. Runs keep going; reattaching replays the retained tail.
    private func send(_ message: ServerMessage, to connection: Connection) {
        guard connection.open, let line = try? LineCodec.encode(message) else { return }
        connection.pending += line.count
        guard connection.pending <= 8 * 1024 * 1024 else {
            log("dropped a connection that stopped reading")
            disconnect(connection, discardingOutput: true)
            return
        }
        let data = line.withUnsafeBytes { DispatchData(bytes: $0) }
        connection.channel.write(offset: 0, data: data, queue: .main) { [weak self] done, _, error in
            MainActor.assumeIsolated {
                if done {
                    connection.pending -= line.count
                    self?.resumeCaughtUp()
                }
                if error != 0 { self?.disconnect(connection) }
            }
        }
    }

    /// A closed client leaves its runs running; only its live observers go.
    private func disconnect(_ connection: Connection, discardingOutput: Bool = false) {
        guard connection.open else { return }
        connection.open = false
        for (token, id) in planClients where id == connection.id { revokePlan(token) }
        for (ticket, call) in planCalls where call.helper == connection.id { planCalls[ticket] = nil }
        for (run, ids) in watchers where ids.contains(connection.id) { unwatch(run, by: connection.id) }
        connections[connection.id] = nil
        resumeCaughtUp()
        connection.channel.close(flags: discardingOutput ? .stop : [])
    }

    /// Exit if idle: stop listening, reply, release the lock, then `onRetire`. Otherwise report
    /// the work that keeps it. Checked and done in one main-queue turn, so nothing slips in.
    private func retire(_ id: Int, on connection: Connection) {
        let current = status(asking: connection.id)
        guard !current.isBusy else {
            send(.reply(id: id, reply: .status(owner: current)), to: connection)
            return
        }
        log("retiring for another release")
        acceptSource?.cancel()
        acceptSource = nil
        if listenFD >= 0 { close(listenFD); listenFD = -1; unlink(runtime.socketPath) }
        guard connection.open, let line = try? LineCodec.encode(ServerMessage.reply(id: id, reply: .retiring)) else {
            finishRetiring()
            return
        }
        connection.channel.write(offset: 0, data: line.withUnsafeBytes { DispatchData(bytes: $0) }, queue: .main) { [weak self] done, _, _ in
            guard done else { return }
            MainActor.assumeIsolated { self?.finishRetiring() }
        }
    }

    private func finishRetiring() {
        guard lockFD >= 0 else { return }
        shutdown()
        onRetire?()
    }

    /// Stop listening and release the lock. Runs are left to the process exiting.
    public func shutdown() {
        acceptSource?.cancel()
        acceptSource = nil
        for connection in connections.values { disconnect(connection) }
        if listenFD >= 0 { close(listenFD); listenFD = -1; unlink(runtime.socketPath) }
        if lockFD >= 0 { close(lockFD); lockFD = -1 }
    }
}

extension ServerRequest.Operation {
    var recordsOutcome: Bool {
        switch self {
        case .upload, .importSnapshot, .prepare, .syncFolder, .start, .startDirectoryTask, .startTerminal, .startDirectoryTerminal, .stop, .keepWorktree, .removeWorktree, .promoteWorktree: true
        default: false
        }
    }

    /// Operations that run Git and reply asynchronously.
    var isGitOperation: Bool {
        switch self {
        case .beginClone, .haves, .importSnapshot, .prepare, .syncedFolder, .syncFolder, .start, .startDirectoryTask, .folderBranch, .retrieve, .startTerminal,
             .worktrees, .reviewWorktree, .keepWorktree, .removeWorktree, .promoteWorktree: true
        default: false
        }
    }
}
