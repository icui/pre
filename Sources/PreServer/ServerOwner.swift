#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Dispatch
import Foundation
import PreAgents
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
    /// Finished runs whose outcome no client has seen. Output and exit status live only in this
    /// process, so these keep it from retiring.
    private var unseen: Set<ProcessRunID> = []
    /// Runs whose client saw them finish, or closed them before they did.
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
    /// Chat turns and the agent processes behind them.
    private let chats: HostChats
    /// Host path and starting snapshot per run, reported in `RunInfo` for path mapping and results.
    private var runWorktreePaths: [ProcessRunID: String] = [:]
    private var runStartSnapshots: [ProcessRunID: CommitID] = [:]
    /// Finished chat turns whose result is still being saved.
    private var savingChats: [ProcessRunID: (worktree: Identity<Worktree>, task: Task<Void, Never>)] = [:]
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
    /// Synced checkouts shared by runs in the same worktree.
    private var checkouts: [Identity<Worktree>: Checkout] = [:]
    /// The latest sync of, or commit in, each workspace's synced folder, while it runs.
    private var syncing: [Identity<Workspace>: Task<Void, Never>] = [:]
    /// The latest worktree being made, committed, cleaned or deleted in each workspace, while it runs.
    private var worktreeWork: [Identity<Workspace>: Task<ServerMessage.Reply, Error>] = [:]
    /// Worktrees whose files Pre itself is changing now. Chats there wait.
    private var changing: [Identity<Worktree>: Task<ServerMessage.Reply, Error>] = [:]
    /// Commits being made in worktrees with their hooks, by worktree ID.
    private var commits: [String: AccountCommit] = [:]
    /// The same for worktrees with one for each branch.
    private var branchCommits: [Branch: AccountCommit] = [:]
    private let log: (String) -> Void

    private struct Branch: Hashable {
        let workspace: Identity<Workspace>
        let name: String
    }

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
        /// When the last piece of an unfinished upload or clone moved. An abandoned one stops
        /// counting as pending work after `sessionTimeout`.
        var lastTransfer: ContinuousClock.Instant?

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
        chats = HostChats(home: store.home)
        self.expectedUID = expectedUID
        self.lockFD = lockFD
        self.listenFD = listenFD
        self.log = log
        service = ExecutionService(capabilities: [.task, .terminal, .agent])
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
        let transfers = connections.values.filter { $0.lastTransfer.map { now - $0 < sessionTimeout } ?? false }.count
        return OwnerStatus(release: release, version: ServerProtocol.serverVersion, protocolVersion: ServerProtocol.version,
                           pid: getpid(), activeRuns: active, sessions: sessions,
                           pendingWork: pendingWork + transfers, unfetchedResults: unseen.count)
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
            switch request.op {
            case .beginClone, .exportCommits, .exportBranchCommits, .readClone, .upload: connection.lastTransfer = .now
            // These use what was uploaded.
            case .importSnapshot, .startChat, .chatInput: connection.lastTransfer = nil
            default: break
            }
            if let workspace = connection.workspace, request.op.isAsyncOperation {
                // Async work suspends; replies to later requests may arrive first.
                pendingWork += 1
                Task { [weak self] in
                    guard let self else { return }
                    let reply = await Self.reply { try await self.handleAsync(request.op, in: workspace, on: connection) }
                    self.pendingWork -= 1
                    self.respond(request, reply, to: connection)
                }
                continue
            }
            if case .retire = request.op, connection.workspace == nil {
                retire(request.id, on: connection)
                continue
            }
            if case .stopAll(let confirmed) = request.op, connection.workspace == nil {
                send(.reply(id: request.id, reply: stopAll(confirmed, asking: connection.id)), to: connection)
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

    private func handleAsync(_ op: ServerRequest.Operation, in workspace: Identity<Workspace>, on connection: Connection) async throws -> ServerMessage.Reply {
        switch op {
        case .beginClone(let source):
            connection.clone = try await Task.detached { try HostClone().export(source) }.value
            return .ok
        case .haves:
            return .commits(list: try await store.haves(workspace))
        case .importSnapshot(let transfer, let baseline, let size, let folder):
            return .project(try await store.importSnapshot(transfer, baseline: baseline, size: size, folder: folder, in: workspace))
        case .checkFolder(let path, let moving):
            return .folderCheck(try await store.check(folder: path, moving: moving, for: workspace))
        case .syncedFolder(let host):
            return .syncedFolder(try await store.syncedFolder(host: host, in: workspace))
        case .syncFolder(let host, let snapshot, let branch, let replacing):
            let folder = try await inTurn(workspace) {
                try await self.waitToChangeSyncedFolder(of: workspace)
                return try await self.store.sync(snapshot, branch: branch, host: host, replacing: replacing, in: workspace)
            }
            // A task in a folder with host changes starts from those too, so it's captured then.
            checkouts[folder.worktree.id] = folder.changes == nil && folder.commit == nil
                ? Checkout(path: folder.path, snapshot: snapshot, tree: folder.worktree) : nil
            return .syncedFolder(folder)
        case .moveSyncedFolder(let host, let requested):
            let folder = try await inTurn(workspace) {
                try await self.store.moveSyncedFolder(to: requested, host: host, in: workspace)
            }
            // The next task finds its new place and captures it.
            checkouts[folder.worktree.id] = nil
            chats.endProcesses(in: folder.worktree.id)
            return .syncedFolder(folder)
        case .keepOnHost(let host, let files):
            let folder = try await inTurn(workspace) {
                try await self.waitToChangeSyncedFolder(of: workspace)
                return try await self.store.keepOnHost(files, host: host, in: workspace)
            }
            // The folder now has changes of its own, so the next task captures it.
            checkouts[folder.worktree.id] = nil
            return .syncedFolder(folder)
        case .importCommit(let transfer, let commit, let size, let folder):
            return .project(try await store.importCommit(transfer, commit: commit, size: size, folder: folder, in: workspace))
        case .createWorktree(let host, let commit, let names, let baseBranch):
            return try await worktreeInTurn(workspace) {
                .hostWorktree(try await self.store.createWorktree(at: commit, names: names, baseBranch: baseBranch, host: host, in: workspace))
            }
        case .commitWorktree(let id, let revision, let message, let author, let skippingHooks):
            guard commits[id] == nil else { throw ServerFailure.git(message: "Another commit is being made in this worktree. Try again when it’s done.") }
            let run = AccountCommit()
            commits[id] = run
            defer { commits[id] = nil }
            // Hooks can take minutes, so other worktrees don't wait for them.
            return try await worktreeInTurn(workspace, changing: id, holdsOthers: false) {
                .commitResult(try await self.store.commit(id, revision: revision, message: message, author: author, skippingHooks: skippingHooks,
                                                          environment: await self.resolvedHostEnvironment(), run: run, in: workspace))
            }
        case .settleHookAdditions(let id, let commit, let undoing):
            return try await worktreeInTurn(workspace, changing: id) {
                try await self.store.settleHookAdditions(id, commit: commit, undoing: undoing, in: workspace)
                return .ok
            }
        case .checkSyncedCommit(let revision, let paths):
            return .syncedCommitCheck(try await store.checkSyncedCommit(revision, paths: paths, environment: await resolvedHostEnvironment(), in: workspace))
        case .commitSyncedFolder(let revision, let leavingOut, let message, let author, let signingOff, let skippingHooks):
            guard let folder = store.syncedWorktree(workspace) else { throw ServerFailure.notPrepared }
            let id = folder.value.uuidString.lowercased(), run = AccountCommit()
            guard commits[id] == nil else { throw ServerFailure.git(message: "Another commit is being made in the synced copy. Try again when it’s done.") }
            commits[id] = run
            defer { commits[id] = nil }
            // The next task starts from the new commit, so it's captured then.
            checkouts[folder] = nil
            return .commitResult(try await inTurn(workspace) {
                try await self.waitToChangeSyncedFolder(of: workspace)
                return try await self.store.commitSyncedFolder(revision, leavingOut: Set(leavingOut), message: message, author: author, signingOff: signingOff,
                                                               skippingHooks: skippingHooks, environment: await self.resolvedHostEnvironment(), run: run, in: workspace)
            })
        case .undoSyncedCommit(let commit):
            try await inTurn(workspace) {
                try await self.waitToChangeSyncedFolder(of: workspace)
                try await self.store.undoSyncedCommit(commit, in: workspace)
            }
            return .ok
        case .checkMerge(let id, let target):
            return try await worktreeInTurn(workspace, changing: id) {
                try self.refuseWhileTaskRuns(in: id)
                return .mergeCheck(try await self.store.checkMerge(id, target: target, in: workspace))
            }
        case .mergeBase(let id, let target, let author, let reconnecting):
            return try await worktreeInTurn(workspace, changing: id) {
                try self.refuseWhileTaskRuns(in: id)
                return .mergeCheck(try await self.store.mergeBase(id, target: target, author: author, reconnecting: reconnecting, in: workspace))
            }
        case .cancelMerge(let id):
            return try await worktreeInTurn(workspace, changing: id) {
                try self.refuseWhileTaskRuns(in: id)
                try await self.store.cancelMerge(id, in: workspace)
                return .ok
            }
        case .exportCommits(let id, let commit, let haves):
            connection.clone = try await store.exportCommits(of: id, commit: commit, excluding: haves, in: workspace)
            return .ok
        case .cleanWorktree(let id):
            return try await worktreeInTurn(workspace, changing: id) {
                try await self.store.clean(id, in: workspace)
                return .ok
            }
        case .removeIdleFolders:
            return try await worktreeInTurn(workspace) {
                try await self.store.removeIdleFolders(in: workspace)
                return .ok
            }
        case .start(let worktree, let task):
            guard worktree.workspace == workspace else { throw ServerFailure.wrongWorkspace }
            return .run(info: try await startTask(worktree, task: task))
        case .startChat(let worktree, let account, let turn):
            guard worktree.workspace == workspace else { throw ServerFailure.wrongWorkspace }
            return .run(info: try await startChat(worktree, account: account, turn: turn))
        case .startTerminal(let worktree, let columns, let rows):
            guard worktree.workspace == workspace else { throw ServerFailure.wrongWorkspace }
            let path = try await store.verifiedPath(worktree)
            // A terminal can edit files in this worktree, so any cached preparation snapshot is stale.
            checkouts[worktree.id] = nil
            let info = try startTerminal(worktree, path: path, columns: columns, rows: rows)
            return .run(info: info)
        case .reviewWorktree(let id, let run, let cursor, let paths, let omitsBefore):
            return .worktreeChanges(try await store.changes(id, run: run, after: cursor, paths: paths,
                                                            omitsBefore: omitsBefore, in: workspace))
        case .listChanges(let id):
            return .changeList(try await store.changeList(id, in: workspace))
        case .chatChanges(let id, let run, let cursor):
            await savingChats[run]?.task.value
            return .worktreeChanges(try await store.runChanges(run, in: id, after: cursor, workspace))
        case .worktrees:
            // One that ends meanwhile may have been read before the files its hooks added were recorded.
            let before = Set(commits.keys)
            var list = try await store.worktrees(workspace)
            for index in list.indices { list[index].isCommitting = before.contains(list[index].id) || commits[list[index].id] != nil }
            return .worktrees(list: list)
        case .agentModels(let rawProvider, let executable, let profile):
            guard let provider = AgentProvider(rawValue: rawProvider) else {
                throw ServerFailure.invalidRequest(message: "Unknown agent provider: \(rawProvider)")
            }
            let environment = await resolvedHostEnvironment()
            let models = try await chats.agentModels(provider: provider, executable: executable,
                                                     profileName: profile, environment: environment)
            return .agentModels(data: try models.map { try JSONEncoder().encode($0) })
        case .agentUsage(let rawProvider, let executable, let profile):
            guard let provider = AgentProvider(rawValue: rawProvider) else {
                throw ServerFailure.invalidRequest(message: "Unknown agent provider: \(rawProvider)")
            }
            let environment = await resolvedHostEnvironment()
            let resolved = try HostAgentProfiles.resolve(name: profile, home: store.home)
            let snapshot = try await chats.agentUsage(provider: provider, executable: executable,
                                                      profile: resolved, environment: environment)
            return .agentUsage(data: try snapshot.map { try JSONEncoder().encode($0) },
                               configFolder: resolved?.rawConfigFolder(for: rawProvider))
        case .agentSkills(let rawProvider, let executable, let profile, let worktree):
            guard let provider = AgentProvider(rawValue: rawProvider) else {
                throw ServerFailure.invalidRequest(message: "Unknown agent provider: \(rawProvider)")
            }
            let environment = await resolvedHostEnvironment()
            let resolved = try HostAgentProfiles.resolve(name: profile, home: store.home)
            // Without a synced folder yet, only the account's own skills.
            let folder = try? await store.folder(of: worktree, in: workspace)
            let skills = try await chats.agentSkills(provider: provider, executable: executable, profile: resolved,
                                                     folder: folder, environment: environment)
            return .agentSkills(data: try skills.map { try JSONEncoder().encode($0.map(HostSkill.init)) })
        case .readFile(let requested, let worktree, let offset):
            let path: String
            if requested.hasPrefix("/") {
                path = requested
            } else if requested.hasPrefix("~/") {
                path = store.home + requested.dropFirst()
            } else {
                guard let folder = try await store.folder(of: worktree, in: workspace) else {
                    throw ServerFailure.invalidRequest(message: "There’s no synced copy on the host.")
                }
                path = folder + "/" + requested
            }
            let file = try await Task.detached { try HostFileReader.read(path, name: requested, offset: offset) }.value
            return .file(data: file.data, isTruncated: file.isTruncated, stamp: file.stamp)
        case .readForRevert(let id, let path):
            guard let folder = try await store.folder(of: id, in: workspace) else { throw ServerFailure.notPrepared }
            let target = try await Task.detached { try HostFileReverter.read(path, in: folder) }.value
            if case .unavailable = target { return .revertTarget(target) }
            // The run's versions come from Git without the file's own line endings, even when it's gone now.
            return .revertTarget(try await store.checksOutWithCRLF(path, in: folder)
                ? .unavailable(reason: "Git converts its line endings on the host.") : target)
        case .revertFile(let id, let path, let expected, let contents):
            let write = {
                guard let folder = try await self.store.folder(of: id, in: workspace) else { throw ServerFailure.notPrepared }
                try await Task.detached { try HostFileReverter.write(contents, to: path, expecting: expected, in: folder) }.value
            }
            if let synced = store.syncedWorktree(workspace), synced.value.uuidString.lowercased() == id {
                try await inTurn(workspace) {
                    try await self.waitToChangeSyncedFolder(of: workspace)
                    try await write()
                }
            } else {
                _ = try await worktreeInTurn(workspace, changing: id) {
                    try await write()
                    return .ok
                }
            }
            // The next task starts from the reverted file, so it's captured then.
            if let worktree = UUID(uuidString: id) { checkouts[Identity(worktree)] = nil }
            return .ok
        case .removeWorktree(let id, let discardingChanges):
            let removed = UUID(uuidString: id).map { Identity<Worktree>($0) }
            return try await worktreeInTurn(workspace, changing: id) {
                try await self.store.remove(id, discardingChanges: discardingChanges, in: workspace) { [chats = self.chats] in
                    if let removed { await chats.endProcesses(in: removed) }
                }
                self.forgetCheckout(id)
                if let removed { self.chats.endProcesses(in: removed) }
                return .ok
            }
        case .listBranchWorktrees(let measuringSize):
            // As for `worktrees`.
            let before = Set(branchCommits.keys)
            var list = try await onceMade(in: workspace, isSettled: { $0.allSatisfy { $0.problem == nil } }) { try await self.store.branchStatuses(workspace) }
            // Nothing waits for this. A folder deleted meanwhile just measures smaller.
            if measuringSize, !list.isEmpty { list = try await store.inBranches(of: workspace) { [list] in await $0.measured(list) } }
            for index in list.indices {
                let branch = Branch(workspace: workspace, name: list[index].branch)
                list[index].isCommitting = before.contains(branch) || branchCommits[branch] != nil
            }
            return .branchWorktrees(list: list)
        case .ensureBranchWorktree(let branch, let commit, let root, let project):
            let id = try await branchID(branch, in: workspace)
            return try await worktreeInTurn(workspace, changing: id, refusesEditing: false) {
                .ensuredBranchWorktree(try await self.store.ensureBranch(branch, at: commit, root: root, project: project, isBusy: { @MainActor id in
                    self.isTaskRunning(in: id) || UUID(uuidString: id).map { self.chats.isEditing(Identity($0)) } ?? false
                }, in: workspace))
            }
        case .resetBranchWorktree(let branch, let commit, let state):
            return try await branchInTurn(branch, workspace, refusingTasks: true) {
                .branchWorktree(try await self.store.inBranches(of: workspace) { try await $0.reset(branch, to: commit, seen: state) })
            }
        case .mergeIntoBranchWorktree(let branch, let commit, let source, let author):
            return try await branchInTurn(branch, workspace, refusingTasks: true) {
                .branchMerge(try await self.store.inBranches(of: workspace) { try await $0.merge(commit, of: source, into: branch, author: author) })
            }
        case .cancelBranchMerge(let branch):
            return try await branchInTurn(branch, workspace, refusingTasks: true) {
                try await self.store.inBranches(of: workspace) { try await $0.cancelMerge(branch) }
                return .ok
            }
        case .listBranchChanges(let branch):
            return .changeList(try await onceMade(in: workspace) { try await self.store.inBranches(of: workspace) { try await $0.changeList(branch) } })
        case .reviewBranch(let branch, let cursor, let paths, let omitsBefore):
            return .worktreeChanges(try await onceMade(in: workspace) {
                try await self.store.inBranches(of: workspace) { try await $0.changesBatch(branch, after: cursor, limitingTo: paths, omitsBefore: omitsBefore) }
            })
        case .commitBranch(let branch, let revision, let message, let author, let signingOff, let skippingHooks):
            let key = Branch(workspace: workspace, name: branch), run = AccountCommit()
            guard branchCommits[key] == nil else { throw ServerFailure.git(message: "Another commit is being made on the host’s “\(branch)”. Try again when it’s done.") }
            branchCommits[key] = run
            defer { branchCommits[key] = nil }
            return try await branchInTurn(branch, workspace, holdsOthers: false) {
                .commitResult(try await self.store.commitBranch(branch, revision: revision, message: message, author: author, signingOff: signingOff, skippingHooks: skippingHooks,
                                                                environment: await self.resolvedHostEnvironment(), run: run, in: workspace))
            }
        case .settleBranchHookAdditions(let branch, let commit, let undoing):
            return try await branchInTurn(branch, workspace) {
                try await self.store.inBranches(of: workspace) { try await $0.settleHookAdditions(branch, commit: commit, undoing: undoing) }
                return .ok
            }
        case .exportBranchCommits(let branch, let commit, let haves):
            connection.clone = try await store.exportBranch(branch, commit: commit, excluding: haves, in: workspace)
            return .ok
        case .cleanBranchWorktree(let branch):
            return try await branchInTurn(branch, workspace) {
                try await self.store.inBranches(of: workspace) { try await $0.clean(branch) }
                return .ok
            }
        case .removeBranchWorktree(let branch, let haves, let discardingWork):
            return try await branchInTurn(branch, workspace) {
                try await self.store.removeBranch(branch, haves: haves, discardingWork: discardingWork, in: workspace) { @MainActor id in
                    self.forgetCheckout(id)
                    if let id = UUID(uuidString: id) { self.chats.endProcesses(in: Identity(id)) }
                }
                return .ok
            }
        default:
            throw ServerFailure.invalidRequest(message: "not a Git operation")
        }
    }

    /// Change a workspace's synced folder one request at a time: each sync compares it with what the
    /// one before wrote, where that left it.
    private func inTurn<T: Sendable>(_ workspace: Identity<Workspace>, _ body: @escaping () async throws -> T) async throws -> T {
        let previous = syncing[workspace]
        let work = Task {
            await previous?.value
            return try await body()
        }
        let done = Task { _ = await work.result }
        syncing[workspace] = done
        defer { if syncing[workspace] == done { syncing[workspace] = nil } }
        return try await work.value
    }

    /// Only what works in the synced folder holds it. Worktrees are apart from it.
    private func waitToChangeSyncedFolder(of workspace: Identity<Workspace>) async throws {
        guard let folder = store.syncedWorktree(workspace) else { return }
        guard !chats.isEditing(folder) else { throw ServerFailure.folderHeld }
        await waitForSavedChats(in: folder)
        guard !chats.isEditing(folder) else { throw ServerFailure.folderHeld }
    }

    /// Make or change a workspace's worktrees one request at a time. `changing` names the one whose files
    /// change, which no editing chat may be using unless `body` looks for one itself, with `refusesEditing` off.
    /// Without `holdsOthers`, only that one's next request waits.
    private func worktreeInTurn(_ workspace: Identity<Workspace>, changing id: String? = nil, holdsOthers: Bool = true,
                                refusesEditing: Bool = true, _ body: @escaping () async throws -> ServerMessage.Reply) async throws -> ServerMessage.Reply {
        let previous = worktreeWork[workspace]
        let worktree = id.flatMap { UUID(uuidString: $0) }.map { Identity<Worktree>($0) }
        let same = worktree.flatMap { changing[$0] }
        let work = Task {
            _ = await previous?.result
            _ = await same?.result
            if let worktree {
                guard !refusesEditing || !self.chats.isEditing(worktree) else { throw ServerFailure.folderHeld }
                await self.waitForSavedChats(in: worktree)
                guard !refusesEditing || !self.chats.isEditing(worktree) else { throw ServerFailure.folderHeld }
            }
            return try await body()
        }
        if holdsOthers { worktreeWork[workspace] = work }
        if let worktree { changing[worktree] = work }
        defer {
            if worktreeWork[workspace] == work { worktreeWork[workspace] = nil }
            if let worktree, changing[worktree] == work { changing[worktree] = nil }
        }
        return try await work.value
    }

    private func isTaskRunning(in id: String) -> Bool {
        runs.values.contains { $0.kind == .task && ProjectStore.worktreeID($0.worktree) == id && (try? service.result($0.id)) == nil }
    }

    /// Read something about branch worktrees. While Git still checks one out it has no record yet, and looks like a folder Pre didn't
    /// make. So a failure, or a result that isn't settled, counts only once it's read again with no worktree being made.
    private func onceMade<T: Sendable>(in workspace: Identity<Workspace>, isSettled: (T) -> Bool = { _ in true },
                                       _ read: @escaping () async throws -> T) async throws -> T {
        if let result = try? await read(), isSettled(result) { return result }
        var result: T?
        _ = try await worktreeInTurn(workspace) {
            result = try await read()
            return .ok
        }
        guard let result else { throw ServerFailure.notPrepared }
        return result
    }

    private func branchID(_ branch: String, in workspace: Identity<Workspace>) async throws -> String? {
        try await onceMade(in: workspace) { try await self.store.inBranches(of: workspace) { try await $0.id(of: branch) } }
    }

    /// Change the worktree of `branch` in turn. A new one has no ID yet, and nothing can be running there.
    private func branchInTurn(_ branch: String, _ workspace: Identity<Workspace>, refusingTasks: Bool = false, holdsOthers: Bool = true,
                              _ body: @escaping () async throws -> ServerMessage.Reply) async throws -> ServerMessage.Reply {
        let id = try await branchID(branch, in: workspace)
        return try await worktreeInTurn(workspace, changing: id, holdsOthers: holdsOthers) {
            if refusingTasks, let id { try self.refuseWhileTaskRuns(in: id) }
            return try await body()
        }
    }

    private func refuseWhileTaskRuns(in id: String) throws {
        if isTaskRunning(in: id) { throw ServerFailure.git(message: "A task is running in this worktree. Try again when it’s done.") }
    }

    /// A worktree that was removed takes no new runs. One that already
    /// ran keeps its entry.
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
        case .hello, .status, .retire, .stopAll, .lookup:
            throw ServerFailure.alreadyGreeted
        case .planRequest:
            throw ServerFailure.alreadyGreeted
        case .planAccess(let token, let enabled):
            if enabled {
                // A client that lost its connection grants the same access again over the next one.
                if planClients[token] != connection.id { revokePlan(token) }
                planClients[token] = connection.id
            } else {
                guard planClients[token] == connection.id else { return .unknown }
                revokePlan(token)
            }
            return .ok
        case .planAnswer(let ticket, let data):
            guard let call = planCalls[ticket], planClients[call.token] == connection.id else { return .unknown }
            finishPlanCall(ticket, data: data)
            return .ok
        case .ping:
            return .ok
        case .previewClone(let path):
            return .cloneSource(source: try HostClone().preview(path))
        case .readClone:
            guard let file = connection.clone else { throw ServerFailure.invalidRequest(message: "Nothing to read") }
            let data = try file.read(upToCount: ServerProtocol.maxChunk) ?? Data()
            if data.isEmpty {
                connection.clone = nil
                connection.lastTransfer = nil
            }
            return .cloneChunk(data: data)
        case .upload(let transfer, let chunk):
            try store.append(chunk, to: transfer, in: workspace)
            return .ok
        case .startDirectoryTerminal(let directory, let columns, let rows):
            let info = try startDirectoryTerminal(try hostFolder(directory), in: workspace, columns: columns, rows: rows)
            return .run(info: info)
        case .chatInput(let id, let input):
            _ = try authorized(id, in: workspace)
            guard let input = try? JSONDecoder().decode(HostChatInput.self, from: input) else {
                throw ServerFailure.invalidRequest(message: "unreadable chat input")
            }
            var images: [UUID: Data] = [:]
            if case .steer(_, let sent) = input { images = try takeImages(sent, in: workspace) }
            try chats.input(input, to: id, images: images)
            return .ok
        case .closeChat(let session):
            chats.close(session: session, in: workspace)
            return .ok
        case .cancelCommit(let id):
            guard store.hasWorktree(id, in: workspace) else { throw ServerFailure.notPrepared }
            commits[id]?.cancel()
            return .ok
        case .cancelBranchCommit(let branch):
            branchCommits[Branch(workspace: workspace, name: branch)]?.cancel()
            return .ok
        case .importCommit, .createWorktree, .commitWorktree, .commitSyncedFolder, .undoSyncedCommit, .settleHookAdditions, .mergeBase, .cancelMerge, .cleanWorktree, .removeIdleFolders,
             .checkMerge, .checkSyncedCommit, .exportCommits, .beginClone, .haves, .checkFolder, .importSnapshot, .syncedFolder, .syncFolder, .moveSyncedFolder, .keepOnHost, .start,
             .startTerminal, .startChat, .agentModels, .agentUsage, .agentSkills, .worktrees, .reviewWorktree, .listChanges, .chatChanges, .readFile, .readForRevert, .revertFile, .removeWorktree,
             .listBranchWorktrees, .ensureBranchWorktree, .resetBranchWorktree, .mergeIntoBranchWorktree, .cancelBranchMerge, .listBranchChanges, .reviewBranch, .commitBranch,
             .settleBranchHookAdditions, .exportBranchCommits, .cleanBranchWorktree, .removeBranchWorktree:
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
                unseen.remove(id)
                // A task's output stays to be looked at again. A chat's client keeps the reply.
                if run.kind != .task {
                    service.close(id)
                    runs[id] = nil
                    terminalStates[id] = nil
                    runWorktreePaths[id] = nil
                }
            } else {
                try service.stop(id)
                if discardResult && run.kind != .terminal { acknowledged.insert(id) }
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
            guard let inherited = store.lease(worktree) else { throw ServerFailure.worktreeInUse }
            terminal = try HostTerminal(directory: path, home: store.home,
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
            terminal = try HostTerminal(directory: path, home: store.home,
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

    private func startTask(_ worktree: Worktree, task spec: RemoteTaskSpec) async throws -> RunInfo {
        try check(spec)

        let path: String
        let startSnapshot: CommitID
        if let checkout = checkouts[worktree.id], checkout.tree == worktree, WorktreeFiles.isDirectory(checkout.path) {
            path = checkout.path
            startSnapshot = checkout.snapshot
        } else {
            // A shell used it or the host has its own changes there: verify ownership, capture its starting revision without cleaning or resetting it.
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
            guard let inherited = store.lease(worktree) else { throw ServerFailure.worktreeInUse }
            hostTask = try HostTask(spec: spec, worktreePath: path,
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
                // Capture starts whether or not anyone is attached, before anyone hears the run finished.
                // It counts as work until done, so an upgrade can't cut it short.
                self.pendingWork += 1
                self.captureState[id] = .capturing
                Task { [weak self] in
                    guard let self else { return }
                    defer { self.pendingWork -= 1 }
                    let result = await Result { try await self.store.capture(checkout: path, snapshot: startSnapshot, run: id,
                                                                            in: worktree.workspace) }
                    await self.store.end(id, in: worktree)
                    withExtendedLifetime(lease) {}
                    switch result {
                    case .success(let commit): self.captureState[id] = .ready(commit)
                    case .failure(let error): self.captureState[id] = .failed(String(describing: error))
                    }
                    if !self.acknowledged.contains(id) { self.unseen.insert(id) }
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

    // MARK: Chats

    private func takeImages(_ images: [HostChatTurn.Image], in workspace: Identity<Workspace>) throws -> [UUID: Data] {
        try images.reduce(into: [:]) { $0[$1.attachment] = try store.takeUpload($1.transfer, size: $1.size, in: workspace) }
    }

    private func startChat(_ worktree: Worktree, account: AgentAccountBinding, turn: Data) async throws -> RunInfo {
        guard let turn = try? JSONDecoder().decode(HostChatTurn.self, from: turn) else {
            throw ServerFailure.invalidRequest(message: "unreadable chat turn")
        }
        let workspace = worktree.workspace
        let images = try takeImages(turn.images, in: workspace)
        // Refused before anything else happens; `prepare` checks again when it uses the profile.
        _ = try HostChats.profile(for: account, provider: turn.provider, home: store.home)
        let environment = await resolvedHostEnvironment()
        var path: String
        var start: CommitID?
        // Only the synced folder waits for syncs, and a worktree for Pre's own work in it.
        func isChanging() -> Bool {
            changing[worktree.id] != nil || (syncing[workspace] != nil && store.syncedWorktree(workspace) == worktree.id)
        }
        repeat {
            // One that already began finishes first. From here on an editing turn holds the next one.
            while isChanging() {
                if let work = changing[worktree.id] { _ = await work.result } else { await syncing[workspace]?.value }
                await Task.yield()
            }
            await waitForSavedChats(in: worktree.id)
            path = try await store.verifiedPath(worktree)
            // What the turn is compared with afterwards, so earlier turns' edits aren't counted as its own.
            // A folder that can't be captured doesn't hold up the message; its changes are then unavailable.
            start = try? await store.captureFiles(at: path, in: workspace)
        } while isChanging()
        let id = ProcessRunID()
        let lease = try store.begin(id, label: "Chat", in: worktree)
        let prepared: HostChats.Prepared
        do {
            prepared = try chats.prepare(id, turn, account: account, in: worktree, path: path, environment: environment, images: images)
        } catch {
            Task { await store.end(id, in: worktree) }
            throw error
        }
        // The agent may change files, so the next task captures the folder as it is.
        checkouts[worktree.id] = nil
        let run = try service.start(id: id, in: worktree, kind: .agent, account: account) { [path, start] _, emit in
            chats.start(id, prepared, in: worktree, account: account, emit: { event in
                if let data = try? JSONEncoder().encode(event.boundedForHost) { emit(.agent(data)) }
            }, approvals: { [weak self] in
                try? self?.service.setApprovals($0, for: id)
            }, finish: { [weak self] outcome in
                guard let self else { return }
                checkouts[worktree.id] = nil
                pendingWork += 1
                savingChats[id] = (worktree.id, Task {
                    if let start {
                        _ = try? await self.store.capture(checkout: path, snapshot: start, run: id, in: workspace)
                    }
                    await self.store.end(id, in: worktree)
                    withExtendedLifetime(lease) {}
                    self.savingChats[id] = nil
                    self.pendingWork -= 1
                })
                // The reply is kept only here until a client has it.
                if !acknowledged.contains(id) { unseen.insert(id) }
                emit(.finished(outcome))
            })
        }
        runWorktreePaths[id] = path
        runs[id] = run
        return snapshot(run)
    }

    /// Wait until finished chat turns in `worktree` have captured their files, so a sync or the
    /// next turn doesn't change the folder while they read it.
    private func waitForSavedChats(in worktree: Identity<Worktree>) async {
        while let pending = savingChats.values.first(where: { $0.worktree == worktree })?.task {
            await pending.value
        }
    }

    private func snapshot(_ run: ExecutionRun, gap: Bool = false) -> RunInfo {
        RunInfo(run: run, outcome: try? service.result(run.id), capture: captureState[run.id] ?? .waiting,
                cursor: (try? service.cursor(run.id)) ?? 0, gap: gap,
                approvals: (try? service.approvals(run.id)) ?? [], questions: chats.waitingQuestions(run.id), terminal: terminalStates[run.id],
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

    /// End every run and chat process, drop their results and disconnect every other client, unless work is
    /// pending or the runs differ from what the person confirmed. Runs end and are captured asynchronously; `status` shows when.
    private func stopAll(_ confirmed: OwnerStatus, asking: Int) -> ServerMessage.Reply {
        let current = status(asking: asking)
        guard current.pid == confirmed.pid, current.canStopAll, current.activeRuns == confirmed.activeRuns,
              current.unfetchedResults == confirmed.unfetchedResults else { return .status(owner: current) }
        log("stopping \(current.activeRuns) runs for another release")
        acknowledged.formUnion(runs.keys)
        unseen.removeAll()
        for id in runs.keys where (try? service.result(id)) == nil { try? service.stop(id) }
        // Agent processes outlive their turns, and their MCP helpers hold connections.
        chats.shutdown()
        for connection in connections.values where connection.id != asking { disconnect(connection, discardingOutput: true) }
        return .ok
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
        chats.shutdown()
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
        case .upload, .importCommit, .createWorktree, .commitWorktree, .commitSyncedFolder, .undoSyncedCommit, .settleHookAdditions, .mergeBase, .cancelMerge, .cleanWorktree, .removeIdleFolders,
             .importSnapshot, .syncFolder, .moveSyncedFolder, .keepOnHost, .start, .startChat, .chatInput, .startTerminal, .startDirectoryTerminal, .stop, .revertFile, .removeWorktree,
             .ensureBranchWorktree, .resetBranchWorktree, .mergeIntoBranchWorktree, .cancelBranchMerge, .commitBranch, .settleBranchHookAdditions, .cleanBranchWorktree, .removeBranchWorktree: true
        default: false
        }
    }

    /// Operations that run asynchronously (Git, process starts, and CLI probes).
    var isAsyncOperation: Bool {
        switch self {
        case .importCommit, .createWorktree, .commitWorktree, .commitSyncedFolder, .undoSyncedCommit, .settleHookAdditions, .mergeBase, .cancelMerge, .cleanWorktree, .removeIdleFolders,
             .checkMerge, .checkSyncedCommit, .exportCommits, .beginClone, .haves, .checkFolder, .importSnapshot, .syncedFolder, .syncFolder, .moveSyncedFolder, .keepOnHost, .start, .startChat, .startTerminal,
             .agentModels, .agentUsage, .agentSkills, .worktrees, .reviewWorktree, .listChanges, .chatChanges, .readFile, .readForRevert, .revertFile, .removeWorktree,
             .listBranchWorktrees, .ensureBranchWorktree, .resetBranchWorktree, .mergeIntoBranchWorktree, .cancelBranchMerge, .listBranchChanges, .reviewBranch, .commitBranch,
             .settleBranchHookAdditions, .exportBranchCommits, .cleanBranchWorktree, .removeBranchWorktree: true
        default: false
        }
    }
}
