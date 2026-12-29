import Combine
import Foundation
import PreCore

/// A shell running on a host, as this device remembers it.
public struct HostTerminalRecord: Codable, Equatable, Sendable, Identifiable {
    public static let idPrefix = "terminal:host:"

    public let hostID: UUID
    public let hostName: String
    /// The server process that owns it. Another one never knows this shell.
    public let instance: UUID
    public let run: ExecutionRun
    /// The folder it was opened in.
    public let path: String
    public let place: HostPlace
    /// Set in a worktree.
    public let worktree: ChosenWorktree?

    /// With a `worktree`, `place` is that.
    public init(hostID: UUID, hostName: String, instance: UUID, run: ExecutionRun, path: String, place: HostPlace, worktree: ChosenWorktree? = nil) {
        self.hostID = hostID
        self.hostName = hostName
        self.instance = instance
        self.run = run
        self.path = path
        self.place = worktree == nil ? place : .worktree
        self.worktree = worktree
    }

    /// "nuc", or "nuc · quiet-harbor" in a worktree.
    public var placeTitle: String { worktree.map { "\(hostName) · \($0.branch)" } ?? hostName }

    public var id: String { Self.idPrefix + run.id.rawValue.uuidString }
}

/// The host terminals this device has open, by project, so they're still listed after a relaunch.
public struct HostTerminalStore: Codable, Equatable, Sendable {
    private var projects: [String: [HostTerminalRecord]] = [:]

    public init() {}

    public static func url(in folder: URL) -> URL { folder.appending(path: "HostTerminals.json", directoryHint: .notDirectory) }

    public static func load(from url: URL) -> HostTerminalStore {
        (try? JSONDecoder().decode(HostTerminalStore.self, from: Data(contentsOf: url))) ?? HostTerminalStore()
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }

    public func records(for project: String) -> [HostTerminalRecord] { projects[project] ?? [] }

    public mutating func add(_ record: HostTerminalRecord, for project: String) {
        guard !records(for: project).contains(where: { $0.id == record.id }) else { return }
        projects[project, default: []].append(record)
    }

    public mutating func remove(_ id: String, for project: String) {
        let rest = records(for: project).filter { $0.id != id }
        projects[project] = rest.isEmpty ? nil : rest
    }
}

/// This device's end of one host terminal, for either app's terminal view. The shell belongs to
/// Pre Server: losing the connection, sleeping or quitting only detaches. Reattaching continues
/// after the last output shown. What's typed is sent at most once and never held for later.
@MainActor
public final class RemoteTerminal: ObservableObject {
    public enum State: Equatable, Sendable {
        case detached
        case connecting
        case attached
        /// Trying again by itself, with the reason.
        case waiting(String)
        /// Nothing happens until Retry.
        case stopped(String)
        case ended(ProcessOutcome)
        /// The host no longer has it.
        case lost(String)
    }

    /// The host's profile is gone from this device, so there's no address to reach it at.
    public struct HostRemoved: Error { public init() {} }

    public let record: HostTerminalRecord
    @Published public private(set) var state: State = .detached { didSet { if state != oldValue { onStateChange?() } } }
    /// Directory, size and foreground command, as the host last reported them.
    @Published public private(set) var terminal: TerminalState? {
        didSet {
            guard terminal != oldValue else { return }
            if oldValue?.foreground != nil, terminal?.foreground == nil { scheduleWorkEnded() }
            onStateChange?()
        }
    }
    /// Something the person should know: missing output, or input that wasn't or may not have been sent.
    @Published public var notice: String?

    /// Output for the emulator. For replayed output, `isReplay` is true, and the emulator's
    /// automatic answers to queries in it must be dropped: the program asked long ago.
    public var onOutput: ((Data, _ isReplay: Bool) -> Void)?
    /// Wraps replayed output with the remote terminal's dimensions so the emulator processes it
    /// at the width it was produced for before reflowing to the view's current size.
    public var onReplay: ((_ columns: Int, _ rows: Int, _ body: () -> Void) -> Void)?
    /// Earlier output is gone: clear the emulator before the output that follows.
    public var onReset: (() -> Void)?
    public var onStateChange: (() -> Void)?
    /// A command may have finished, or the shell ended, so files on the host may have changed.
    public var onWorkEnded: (() -> Void)?

    private let open: () async throws -> HostConnection
    /// The connection the shell was started over, used for the first attach.
    private var initial: HostConnection?
    private var controller: ReconnectController<HostConnection>?
    private var cursor = 0
    private var size: (columns: Int, rows: Int)?
    private var lostReason: String?
    private var stopReason: String?
    private var ending: CheckedContinuation<Void, Never>?
    private var workEnded: Task<Void, Never>?
    /// The device waking or its network changing, for as long as this terminal is listed.
    public var wakes: AnyCancellable?

    public init(_ record: HostTerminalRecord, initial: HostConnection? = nil, open: @escaping () async throws -> HostConnection) {
        self.record = record
        self.initial = initial
        self.open = open
    }

    /// Open a shell in `worktree` (the synced folder is one to the host) over `connection`. A lost reply is looked up, never repeated.
    public static func start(in worktree: Worktree, path: String, place: HostPlace, chosen: ChosenWorktree? = nil, host: ExecutionHostProfile, over connection: HostConnection,
                             columns: Int = 80, rows: Int = 24) async throws -> HostTerminalRecord {
        guard case .run(let info) = try await connection.performOnce(.startTerminal(worktree: worktree, columns: columns, rows: rows)),
              let instance = connection.info?.instance else { throw HostConnectionError.unexpected("startTerminal") }
        return HostTerminalRecord(hostID: host.id, hostName: host.name, instance: instance, run: info.run, path: path, place: place, worktree: chosen)
    }

    /// Open a shell directly in `directory` on `host` (empty string uses `$HOME`).
    public static func start(inDirectory directory: String, host: ExecutionHostProfile, over connection: HostConnection,
                             columns: Int = 80, rows: Int = 24) async throws -> HostTerminalRecord {
        guard case .run(let info) = try await connection.performOnce(.startDirectoryTerminal(directory: directory, columns: columns, rows: rows)),
              let instance = connection.info?.instance else { throw HostConnectionError.unexpected("startDirectoryTerminal") }
        let resolved = info.terminal?.directory ?? directory
        return HostTerminalRecord(hostID: host.id, hostName: host.name, instance: instance, run: info.run, path: resolved, place: .hostFolder)
    }

    // MARK: Connection

    public var isOver: Bool {
        switch state {
        case .ended, .lost: true
        default: false
        }
    }

    /// Attach, or attach again. Does nothing while attached or trying.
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

    private func connectionChanged(_ next: ReconnectController<HostConnection>.State, _ from: ReconnectController<HostConnection>?) {
        guard let from, from === controller, !isOver else { return }
        switch next {
        case .idle, .cancelled: state = .detached
        case .connecting: state = .connecting
        case .waiting(_, _, let error): state = .waiting(error.description)
        case .needsRetry(let error): state = .stopped(error.description)
        case .stopped(let error): state = lostReason.map { .lost($0) } ?? .stopped(stopReason ?? error.description)
        case .connected:
            // It may have closed between attaching and now, when nobody was listening for it.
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
            stopReason = "\(record.hostName) is no longer in Settings › Hosts. The shell may still be running there."
            throw error
        }
        initial = nil
        guard connection.info?.instance == record.instance else {
            connection.close()
            lostReason = "Pre Server restarted on \(record.hostName), which ended this shell."
            throw ServerConnectError.incompatible("restarted")
        }
        // Events can arrive before the attach reply says where the replay ends.
        var early: [(sequence: Int, event: ExecutionEvent)]? = []
        connection.onEvent = { [weak self, weak connection] run, event in
            guard let self, let connection, run == record.run.id else { return }
            let sequence = connection.cursors[run] ?? 0
            if early != nil { early?.append((sequence, event)) } else { receive(event, sequence, isReplay: false) }
        }
        connection.onTerminal = { [weak self] run, state in
            if let self, run == record.run.id { terminal = state }
        }
        connection.onClose = { [weak self] detail in self?.controller?.connectionLost(HostConnectionError.closed(detail)) }
        let info: RunInfo
        do {
            info = try await connection.resume(record.run, after: cursor)
        } catch {
            connection.onClose = nil
            connection.close()
            if case HostConnectionError.failure(.unknownRun) = error { lostReason = "This shell ended on \(record.hostName)." }
            throw error
        }
        terminal = info.terminal ?? terminal
        if info.gap {
            onReset?()
            notice = "Some earlier output is missing: the host keeps the last 2 MB."
        }
        let replay = early ?? []
        early = nil
        let feedReplay = {
            for item in replay { self.receive(item.event, item.sequence, isReplay: item.sequence <= info.cursor) }
        }
        if !replay.isEmpty, let remoteSize = info.terminal, remoteSize.columns > 0, remoteSize.rows > 0, let onReplay {
            onReplay(remoteSize.columns, remoteSize.rows, feedReplay)
        } else {
            feedReplay()
        }
        if let size, info.outcome == nil {
            // A full-screen program repaints on a size change, which also mends a cut-off replay.
            if info.gap, size.rows > 1 { connection.post(.resize(run: record.run.id, columns: size.columns, rows: size.rows - 1)) { _ in } }
            connection.post(.resize(run: record.run.id, columns: size.columns, rows: size.rows)) { _ in }
        }
        return connection
    }

    private func receive(_ event: ExecutionEvent, _ sequence: Int, isReplay: Bool) {
        cursor = max(cursor, sequence)
        switch event {
        case .pty(let data), .output(_, let data): onOutput?(data, isReplay)
        case .agent: break
        case .finished(let outcome):
            state = .ended(outcome)
            workEnded?.cancel()
            onWorkEnded?()
            ending?.resume()
            ending = nil
            // Seen: let the host drop its copy of the output, once this delivery is over.
            Task {
                if let connection = controller?.connection { _ = try? await connection.call(.stop(run: record.run.id)) }
                closeConnection()
            }
        }
    }

    /// The host looks for a foreground command twice a second, so by now it has reported one that's
    /// still running; that one's end schedules this again. Commands in quick succession count once.
    private func scheduleWorkEnded() {
        workEnded?.cancel()
        workEnded = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self, !isOver, terminal?.foreground == nil else { return }
            onWorkEnded?()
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

    /// Leave the shell running on the host: the app quits, or the device suspends it.
    public func detach() {
        // One that's over still tells the host it was seen, then closes by itself.
        guard !isOver else { return }
        closeConnection()
        state = .detached
    }

    /// The device woke or came back to the foreground. A connection that died meanwhile can look
    /// open for a while, so ask instead of waiting for it to time out.
    public func noteWake() {
        controller?.noteWake()
        guard state == .attached, let controller, let connection = controller.connection else { return }
        var answered = false
        connection.post(.ping) { _ in answered = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self, weak connection] in
            guard !answered, let self, let connection, self.controller?.connection === connection else { return }
            // Its `onClose` reconnects, after unanswered input has been reported.
            connection.close()
        }
    }

    public enum EndResult: Equatable, Sendable {
        case ended
        /// Nothing was stopped: this command is running, and the person hasn't agreed to end it.
        case busy(String)
        /// The host couldn't be reached: the shell may still be running there.
        case unreachable
    }

    /// Hang up the shell on the host. Unless `confirmed`, a running command stops it from doing
    /// so. That's checked once attached: before, a terminal not shown since launch looks idle.
    public func end(confirmed: Bool) async -> EndResult {
        if isOver { return .ended }
        // Not shown since launch, or detached: attach first.
        if state == .detached { attach() }
        for _ in 0..<150 where state == .detached || state == .connecting { try? await Task.sleep(for: .milliseconds(100)) }
        if isOver { return .ended }
        guard state == .attached, let connection = controller?.connection else { return .unreachable }
        if !confirmed, let command = terminal?.foreground { return .busy(command) }
        do { _ = try await connection.call(.stop(run: record.run.id)) } catch { return isOver ? .ended : .unreachable }
        guard !isOver else { return .ended }
        // The host kills what ignores the hangup after 2 s.
        let limit = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            self?.ending?.resume()
            self?.ending = nil
        }
        await withCheckedContinuation { ending = $0 }
        limit.cancel()
        if !isOver { detach() }
        return .ended
    }

    // MARK: Input

    /// Send what the person typed or pasted. Without a connection it's refused, not queued:
    /// by the time it arrived, the shell could be doing something else.
    public func send(_ data: Data) {
        guard state == .attached, let connection = controller?.connection else {
            if !isOver { notice = "Not connected to \(record.hostName). What you typed wasn’t sent." }
            return
        }
        // Return may run a command too quick for the host to report, such as `rm` or a redirect.
        if data.contains(where: { $0 == 0x0D || $0 == 0x0A }), terminal?.foreground == nil { scheduleWorkEnded() }
        var rest = data[...]
        while !rest.isEmpty {
            let chunk = Data(rest.prefix(ServerProtocol.maxInput))
            rest = rest.dropFirst(chunk.count)
            connection.post(.input(run: record.run.id, data: chunk)) { [weak self] result in
                guard let self, !isOver else { return }
                switch result {
                case .success(.ok): break
                case .success(.failure): notice = "The terminal isn’t taking input. Some of it wasn’t sent."
                case .success, .failure:
                    notice = "The connection dropped while sending. Your last input may not have arrived, and Pre didn’t send it again."
                }
            }
        }
    }

    /// The view's size in characters, now or when it next attaches.
    public func resize(columns: Int, rows: Int) {
        guard columns > 0, rows > 0, size.map({ $0 != (columns, rows) }) ?? true else { return }
        size = (columns, rows)
        if state == .attached { controller?.connection?.post(.resize(run: record.run.id, columns: columns, rows: rows)) { _ in } }
    }
}
