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
    private let expectedUID: uid_t
    private let workingDirectory: String
    private let service: ExecutionService
    private var lockFD: Int32
    private var listenFD: Int32
    private var acceptSource: DispatchSourceRead?
    private var connections: [Int: Connection] = [:]
    private var nextConnection = 0
    private var runs: [ProcessRunID: ExecutionRun] = [:]
    /// Connections streaming each run. One service observer fans out to all of them.
    private var watchers: [ProcessRunID: Set<Int>] = [:]
    /// While attach replays history, events go only to the attaching connection.
    private var replayTarget: Int?
    private let log: (String) -> Void

    @MainActor private final class Connection {
        let id: Int
        let channel: DispatchIO
        var buffer = Data()
        var workspace: Identity<Workspace>?
        var open = true
        /// Bytes handed to the channel and not yet written.
        var pending = 0

        init(id: Int, channel: DispatchIO) {
            self.id = id
            self.channel = channel
        }
    }

    /// Take the runtime lock and start listening. Returns `nil` when another owner holds the lock.
    /// `expectedUID` is the only peer accepted; it defaults to this process's own account.
    public static func start(runtime: RuntimeDirectory, workingDirectory: String,
                             expectedUID: uid_t = getuid(),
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
        let owner = ServerOwner(runtime: runtime, workingDirectory: workingDirectory, expectedUID: expectedUID,
                                lockFD: lock, listenFD: listener, log: log)
        owner.listen()
        return owner
    }

    private init(runtime: RuntimeDirectory, workingDirectory: String, expectedUID: uid_t,
                 lockFD: Int32, listenFD: Int32, log: @escaping (String) -> Void) {
        self.runtime = runtime
        self.workingDirectory = workingDirectory
        self.expectedUID = expectedUID
        self.lockFD = lockFD
        self.listenFD = listenFD
        self.log = log
        #if os(macOS)
        service = ExecutionService(capabilities: [.task])
        #else
        service = ExecutionService(capabilities: [])
        #endif
    }

    public var info: ServerInfo {
        ServerInfo(version: ServerProtocol.serverVersion, protocolVersion: ServerProtocol.version,
                   capabilities: service.capabilities.sorted { $0.rawValue < $1.rawValue }, pid: getpid())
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

    private func receive(_ bytes: Data, on connection: Connection) {
        connection.buffer.append(bytes)
        guard connection.buffer.count < 4 * 1024 * 1024 else {
            send(.reply(id: 0, reply: .failure(reason: .invalidRequest(message: "request too large"))), to: connection)
            disconnect(connection)
            return
        }
        for line in LineCodec.takeLines(&connection.buffer) where connection.open && !line.isEmpty {
            guard let request = try? JSONDecoder().decode(ServerRequest.self, from: line) else {
                // Unknown operations (a file read, say) fail here. Echo the id when it is readable.
                struct Envelope: Decodable { let id: Int }
                let id = (try? JSONDecoder().decode(Envelope.self, from: line))?.id ?? 0
                send(.reply(id: id, reply: .failure(reason: .invalidRequest(message: "unknown or malformed request"))),
                     to: connection)
                continue
            }
            let reply: ServerMessage.Reply
            do { reply = try handle(request.op, on: connection) } catch let failure as ServerFailure {
                reply = .failure(reason: failure)
            } catch {
                reply = .failure(reason: .invalidRequest(message: String(describing: error)))
            }
            send(.reply(id: request.id, reply: reply), to: connection)
        }
    }

    private func handle(_ op: ServerRequest.Operation, on connection: Connection) throws -> ServerMessage.Reply {
        if case .hello(let version, let workspace) = op {
            guard connection.workspace == nil else { throw ServerFailure.alreadyGreeted }
            guard version == ServerProtocol.version else { throw ServerFailure.unsupportedProtocol(version: version) }
            connection.workspace = workspace
            return .hello(info: info)
        }
        guard let workspace = connection.workspace else { throw ServerFailure.helloRequired }
        switch op {
        case .hello:
            throw ServerFailure.alreadyGreeted
        case .start(let worktree, let argv):
            guard worktree.workspace == workspace else { throw ServerFailure.wrongWorkspace }
            return .run(info: try start(worktree, argv: argv))
        case .runs:
            return .runs(list: runs.values.filter { $0.worktree.workspace == workspace }
                .map { RunInfo(run: $0, outcome: try? service.result($0.id)) })
        case .attach(let id):
            let run = try authorized(id, in: workspace)
            guard watchers[id]?.contains(connection.id) != true else { throw ServerFailure.alreadyAttached(run: id) }
            replayTarget = connection.id
            defer { replayTarget = nil }
            _ = try service.reattach(id) { [weak self] event in self?.deliver(event, for: id) }
            if try service.result(id) == nil { watchers[id, default: []].insert(connection.id) }
            return .run(info: RunInfo(run: run, outcome: try service.result(id)))
        case .detach(let id):
            _ = try authorized(id, in: workspace)
            unwatch(id, by: connection.id)
            return .ok
        case .stop(let id):
            _ = try authorized(id, in: workspace)
            try service.stop(id)
            return .ok
        }
    }

    private func authorized(_ id: ProcessRunID, in workspace: Identity<Workspace>) throws -> ExecutionRun {
        guard let run = runs[id], run.worktree.workspace == workspace else { throw ServerFailure.unknownRun(run: id) }
        return run
    }

    private func start(_ worktree: Worktree, argv: [String]) throws -> RunInfo {
        guard service.capabilities.contains(.task) else { throw ServerFailure.unsupported(kind: .task) }
        guard let executable = argv.first, executable.hasPrefix("/") else {
            throw ServerFailure.invalidRequest(message: "argv[0] must be an absolute path")
        }
        #if os(macOS)
        // Placeholder: tasks run in the account's home until step 38 gives each worktree its own
        // isolated checkout. Don't accept a client-supplied folder here (human, 2026-12-18).
        let request = ProcessRequest(executable: executable, arguments: Array(argv.dropFirst()),
                                     workingDirectory: URL(fileURLWithPath: workingDirectory, isDirectory: true))
        let run = try service.startTask(request, in: worktree)
        runs[run.id] = run
        return RunInfo(run: run, outcome: try service.result(run.id))
        #else
        throw ServerFailure.unsupported(kind: .task)
        #endif
    }

    private func deliver(_ event: ExecutionEvent, for id: ProcessRunID) {
        let targets = replayTarget.map { [$0] } ?? Array(watchers[id] ?? [])
        if case .finished = event, replayTarget == nil { watchers[id] = nil }
        for target in targets { if let connection = connections[target] { send(.event(run: id, event: event), to: connection) } }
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
                if done { connection.pending -= line.count }
                if error != 0 { self?.disconnect(connection) }
            }
        }
    }

    /// A closed client leaves its runs running; only its live observers go.
    private func disconnect(_ connection: Connection, discardingOutput: Bool = false) {
        guard connection.open else { return }
        connection.open = false
        for (run, ids) in watchers where ids.contains(connection.id) { unwatch(run, by: connection.id) }
        connections[connection.id] = nil
        connection.channel.close(flags: discardingOutput ? .stop : [])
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
