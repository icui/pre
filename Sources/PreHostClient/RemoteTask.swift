import Combine
import Foundation
import PreCore

/// A task running (or recently finished) on a remote execution host, as this device remembers it
/// so it can reconnect and retrieve output after a disconnect or relaunch.
public struct HostTaskRecord: Codable, Equatable, Sendable, Identifiable {
    public let hostID: UUID
    public let hostName: String
    /// The server process that owns this run.
    public let instance: UUID
    public let run: ExecutionRun
    /// The worktree it runs in, or nil for the synced folder.
    public let worktree: ChosenWorktree?
    /// The folder's path on the host, used to map compiler output paths back to the local workspace.
    public let worktreePath: String
    /// The task label and command shown in the UI.
    public let label: String
    public let command: String
    /// Working directory relative to the workspace root (nil for workspace root).
    public let relativeCWD: String?
    /// Local baseline snapshot sent to the host.
    public let baselineSnapshot: CommitID?
    /// Files the host had its own version of in the synced folder, so lines reported there may not
    /// match the ones here.
    public let hostFiles: [String]
    public let startedAt: Date

    public init(hostID: UUID, hostName: String, instance: UUID, run: ExecutionRun, worktree: ChosenWorktree? = nil, worktreePath: String,
                label: String, command: String, relativeCWD: String? = nil,
                baselineSnapshot: CommitID? = nil, hostFiles: [String] = [], startedAt: Date = Date()) {
        self.hostID = hostID
        self.hostName = hostName
        self.instance = instance
        self.run = run
        self.worktree = worktree
        self.worktreePath = worktreePath
        self.label = label
        self.command = command
        self.relativeCWD = relativeCWD
        self.baselineSnapshot = baselineSnapshot
        self.hostFiles = hostFiles
        self.startedAt = startedAt
    }

    public var id: ProcessRunID { run.id }
}

/// Persists remote task records per project so either app can retrieve a run after disconnecting.
public struct HostTaskStore: Codable, Equatable, Sendable {
    private var projects: [String: [HostTaskRecord]] = [:]

    public init() {}

    public static func url(in folder: URL) -> URL { folder.appending(path: "HostTasks.json", directoryHint: .notDirectory) }

    public static func load(from url: URL) -> HostTaskStore {
        (try? JSONDecoder().decode(HostTaskStore.self, from: Data(contentsOf: url))) ?? HostTaskStore()
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    public func records(for project: String) -> [HostTaskRecord] { projects[project] ?? [] }

    public mutating func add(_ record: HostTaskRecord, for project: String) {
        var list = projects[project] ?? []
        list.removeAll { $0.id == record.id }
        list.append(record)
        // Keep the newest 20 remote task records per project.
        if list.count > 20 { list.removeFirst(list.count - 20) }
        projects[project] = list
    }

    public mutating func remove(_ id: ProcessRunID, for project: String) {
        let rest = records(for: project).filter { $0.id != id }
        projects[project] = rest.isEmpty ? nil : rest
    }
}

/// This device's end of one remote task run, shared by Mac and iPad. `RemoteChat` follows a chat
/// turn through it too.
/// Mirrors `RemoteTerminal`: losing the connection detaches without stopping the host build;
/// reconnecting resumes from the last delivered cursor so no output duplicates.
@MainActor
public final class RemoteTask: ObservableObject {
    public enum State: Equatable, Sendable {
        case detached
        case connecting
        case attached
        case waiting(String)
        case stopped(String)
        case ended(ProcessOutcome)
        case lost(String)
    }

    public struct HostRemoved: Error { public init() {} }

    public let record: HostTaskRecord
    @Published public private(set) var state: State = .detached { didSet { if state != oldValue { onStateChange?() } } }
    @Published public var notice: String?

    public var onEvent: ((ExecutionEvent) -> Void)?
    public var onStateChange: (() -> Void)?

    private let open: () async throws -> HostConnection
    private var initial: HostConnection?
    private var controller: ReconnectController<HostConnection>?
    /// The last event this device has.
    public private(set) var cursor: Int
    /// Connected, or connected again, with everything before it replayed.
    public var onConnect: ((HostConnection, RunInfo) -> Void)?
    /// The host's platform, known since the first connection.
    public private(set) var platform: ServerPlatform?
    /// The open connection, while attached.
    public var connection: HostConnection? { state == .attached ? controller?.connection.flatMap { $0.isOpen ? $0 : nil } : nil }
    /// The host was taken off Settings › Hosts, so retrying can't help.
    public private(set) var isHostRemoved = false
    private var lostReason: String?
    private var stopReason: String?
    public var wakes: AnyCancellable?

    public init(_ record: HostTaskRecord, initial: HostConnection? = nil, after cursor: Int = 0, open: @escaping () async throws -> HostConnection) {
        self.record = record
        self.initial = initial
        self.cursor = cursor
        self.open = open
    }

    /// Start a task on the host over `connection`. A lost reply is reconciled via `lookup`, never duplicated.
    /// `chosen` is set in a worktree on a branch of its own.
    public static func start(in worktree: Worktree, chosen: ChosenWorktree? = nil, path: String, spec: RemoteTaskSpec, command: String,
                             host: ExecutionHostProfile, baselineSnapshot: CommitID? = nil,
                             hostFiles: [String] = [],
                             over connection: HostConnection) async throws -> HostTaskRecord {
        let info = try await connection.startTask(worktree, task: spec)
        return try record(info, worktree: chosen, path: path, spec: spec, command: command, host: host, baselineSnapshot: baselineSnapshot,
                          hostFiles: hostFiles, over: connection)
    }

    private static func record(_ info: RunInfo, worktree: ChosenWorktree?, path: String, spec: RemoteTaskSpec, command: String, host: ExecutionHostProfile,
                               baselineSnapshot: CommitID?, hostFiles: [String], over connection: HostConnection) throws -> HostTaskRecord {
        guard let instance = connection.info?.instance else { throw HostConnectionError.unexpected("start") }
        return HostTaskRecord(
            hostID: host.id,
            hostName: host.name,
            instance: instance,
            run: info.run,
            worktree: worktree,
            worktreePath: info.worktreePath ?? path,
            label: spec.label,
            command: command,
            relativeCWD: spec.cwd,
            baselineSnapshot: baselineSnapshot,
            hostFiles: hostFiles
        )
    }

    public var isOver: Bool {
        switch state {
        case .ended, .lost: true
        default: false
        }
    }

    public func attach() {
        guard !isOver else { return }
        if let controller, state != .detached { return controller.retry() }
        let controller = ReconnectController<HostConnection>(
            connect: { [weak self] in
                guard let self else { throw CancellationError() }
                return try await self.connect()
            },
            discard: { $0.onClose = nil; $0.close() },
            classify: { error in
                if let error = error as? ServerConnectError { return error }
                if case HostConnectionError.closed(let detail) = error { return .closed(detail) }
                return .incompatible(error.localizedDescription)
            })
        controller.onStateChange = { [weak self, weak controller] in self?.connectionChanged($0, controller) }
        self.controller = controller
        controller.start()
    }

    public func retry() {
        guard !isOver else { return }
        if let controller { controller.retry() } else { attach() }
    }

    public func noteWake() {
        controller?.noteWake()
    }

    /// Ask the host to cancel the task's process group. Returns nil on success, or an error
    /// message if the host could not be reached so the UI doesn't falsely mark the run stopped.
    @discardableResult
    public func stop(discardResult: Bool = false) async -> String? {
        guard !isOver else { return nil }
        do {
            if let connection = controller?.connection, connection.isOpen {
                guard case .ok = try await connection.performOnce(.stop(run: record.run.id, discardResult: discardResult)) else {
                    throw HostConnectionError.unexpected("stop")
                }
                return nil
            }
            let fresh = try await open()
            defer { fresh.close() }
            guard fresh.info?.instance == record.instance else {
                return "Pre Server restarted on \(record.hostName)."
            }
            guard case .ok = try await fresh.performOnce(.stop(run: record.run.id, discardResult: discardResult)) else {
                throw HostConnectionError.unexpected("stop")
            }
            return nil
        } catch {
            let reason = "Couldn’t stop on \(record.hostName): \(error.localizedDescription)"
            notice = reason
            onStateChange?()
            return reason
        }
    }

    /// Close the SSH session while leaving the task running on the host.
    public func detach() {
        guard !isOver else { return }
        closeConnection()
        state = .detached
    }

    private func connectionChanged(_ next: ReconnectController<HostConnection>.State, _ from: ReconnectController<HostConnection>?) {
        guard let from, from === controller, !isOver else { return }
        switch next {
        case .idle, .cancelled: state = .detached
        case .connecting: state = .connecting
        case .waiting(_, _, let error): state = .waiting(error.description)
        case .needsRetry(let error): state = .stopped(error.description)
        case .stopped(let error): state = lostReason.map { .lost($0) } ?? .stopped(stopReason ?? error.description)
        case .connected:
            guard let connection = from.connection, connection.isOpen else {
                DispatchQueue.main.async { from.connectionLost(HostConnectionError.closed("")) }
                return
            }
            state = .attached
        }
    }

    private func connect() async throws -> HostConnection {
        let connection: HostConnection
        stopReason = nil
        do {
            if let initial, initial.isOpen { connection = initial } else { connection = try await open() }
        } catch let error as HostRemoved {
            isHostRemoved = true
            stopReason = "\(record.hostName) is no longer in Settings › Hosts."
            throw error
        }
        initial = nil
        platform = connection.artifact?.platform ?? platform
        guard connection.info?.instance == record.instance else {
            connection.close()
            lostReason = "Pre Server restarted on \(record.hostName), which ended this run."
            throw ServerConnectError.incompatible("restarted")
        }
        var early: [(sequence: Int, event: ExecutionEvent)]? = []
        connection.onEvent = { [weak self, weak connection] run, event in
            guard let self, let connection, run == record.run.id else { return }
            let sequence = connection.cursors[run] ?? 0
            if early != nil { early?.append((sequence, event)) } else { receive(event, sequence, over: connection) }
        }
        connection.onClose = { [weak self] detail in self?.controller?.connectionLost(HostConnectionError.closed(detail)) }
        let info: RunInfo
        do {
            info = try await connection.resume(record.run, after: cursor)
        } catch {
            connection.onClose = nil
            connection.close()
            if case HostConnectionError.failure(.unknownRun) = error {
                lostReason = "This run is no longer on \(record.hostName)."
            }
            throw error
        }
        if info.gap {
            notice = "Some earlier output is missing: the host keeps the last 2 MB."
        }
        let replay = early ?? []
        early = nil
        for item in replay { receive(item.event, item.sequence, over: connection) }
        if !isOver { onConnect?(connection, info) }
        return connection
    }

    private func receive(_ event: ExecutionEvent, _ sequence: Int, over connection: HostConnection? = nil) {
        cursor = max(cursor, sequence)
        onEvent?(event)
        if case .finished(let outcome) = event {
            state = .ended(outcome)
            // Acknowledge completion on the active connection (even if `.finished` arrived during
            // `connect()` replay before `controller?.connection` is assigned) so the host clears
            // this run from its unseen ones and doesn't block future Pre Server upgrades.
            let target = connection ?? controller?.connection
            let runID = record.run.id
            Task {
                if let target, target.isOpen {
                    _ = try? await target.call(.stop(run: runID))
                    target.onClose = nil
                    target.close()
                }
                closeConnection()
            }
        }
    }

    private func closeConnection() {
        let connection = controller?.connection ?? initial
        controller?.onStateChange = nil
        controller?.cancel()
        controller = nil
        initial = nil
        connection?.onClose = nil
        connection?.close()
    }
}
