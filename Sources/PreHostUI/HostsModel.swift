import Combine
import Foundation
import Network
import PreCore
import PreHostClient
import PreWorkspaceUI

/// What differs between the Mac and the iPad when reaching a host: the transport, who an address
/// reaches and where trusted keys live. Everything else in Settings › Hosts is shared.
@MainActor
public protocol HostBackend: AnyObject {
    /// Who the address really reaches, shown as the host's identity (`user@host`, `via` a jump).
    func reaches(_ profile: ExecutionHostProfile) async throws -> String
    /// Host key fingerprints already known for the profile's host.
    func knownFingerprints(_ profile: ExecutionHostProfile) async -> [String]
    /// `stopping` is the busy owner whose jobs the person confirmed ending.
    func open(_ profile: ExecutionHostProfile, workspace: Identity<Workspace>, stopping: OwnerStatus?,
              progress: @escaping (HostConnection.Stage) -> Void) async throws -> HostConnection
    /// Connect only far enough to receive the host's key, offering no credential.
    func fetchHostKey(_ profile: ExecutionHostProfile) async throws -> HostKeyOffer
    func trust(_ offer: HostKeyOffer) throws
    /// Whether Pre's own file holds a key for the profile's host.
    func isTrustedInPre(_ profile: ExecutionHostProfile) async -> Bool
    /// Remove the host's keys from Pre's own file.
    func forgetTrustedKey(_ profile: ExecutionHostProfile) async throws
    /// Where to check the host's own key before trusting it, in the trust prompt.
    var hostKeyHint: String { get }
}

extension HostBackend {
    public func open(_ profile: ExecutionHostProfile, workspace: Identity<Workspace>,
                     progress: @escaping (HostConnection.Stage) -> Void) async throws -> HostConnection {
        try await open(profile, workspace: workspace, stopping: nil, progress: progress)
    }
}

/// This device's execution hosts (Settings › Hosts) and the connection to each. App-wide, so
/// hosts can be set up with no folder open; each workspace chooses its own. Losing a connection never touches editing.
@MainActor
public final class HostsModel: ObservableObject {
    @Published public private(set) var list: ExecutionHostList
    @Published public private(set) var saveError: String?
    /// True when the active network interface is in Low Data Mode / constrained.
    public private(set) var isNetworkConstrained = false
    public let backend: any HostBackend
    /// A workspace's choice that runs nowhere remote: "This Mac", or nil on iPad (no local execution).
    public let localTarget: String?
    private let listURL: URL
    private var sessions: [UUID: HostSession] = [:]
    private let wakes = PassthroughSubject<Void, Never>()
    private let pathMonitor = NWPathMonitor()

    public init(listURL: URL, backend: any HostBackend, localTarget: String?) {
        self.listURL = listURL
        self.backend = backend
        self.localTarget = localTarget
        list = ExecutionHostList.load(from: listURL)
        if !FileManager.default.fileExists(atPath: listURL.path) { save() }
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            let constrained = path.isConstrained
            DispatchQueue.main.async {
                self?.isNetworkConstrained = constrained
                // The network came back or moved to another interface: don't sit out the backoff.
                if satisfied { self?.noteWake() }
            }
        }
        pathMonitor.start(queue: .global(qos: .utility))
    }

    public func session(_ profile: ExecutionHostProfile) -> HostSession {
        if let session = sessions[profile.id] {
            if session.profile != profile { session.profile = profile }
            return session
        }
        let session = HostSession(profile: profile, device: list.device, backend: backend)
        sessions[profile.id] = session
        return session
    }

    public func add(_ profile: ExecutionHostProfile) {
        list.hosts.append(profile)
        save()
    }

    public func remove(_ id: UUID) {
        sessions.removeValue(forKey: id)?.disconnect()
        list.hosts.removeAll { $0.id == id }
        save()
    }

    /// The device woke or the app came back to the foreground: retry waiting connections now.
    public func noteWake() {
        for session in sessions.values { session.noteWake() }
        wakes.send()
    }

    /// This device's end of a host terminal, with a connection of its own, reaching the host as it's set up in Settings now.
    public func terminal(_ record: HostTerminalRecord, initial: HostConnection? = nil) -> RemoteTerminal {
        let terminal = RemoteTerminal(record, initial: initial) { [weak self] in
            guard let self, let host = list.hosts.first(where: { $0.id == record.hostID }) else { throw RemoteTerminal.HostRemoved() }
            return try await backend.open(host, workspace: record.run.worktree.workspace) { _ in }
        }
        terminal.wakes = wakes.sink { [weak terminal] in terminal?.noteWake() }
        return terminal
    }

    /// This device's end of a remote task run, reaching the host as it's set up in Settings now.
    public func remoteTask(_ record: HostTaskRecord, initial: HostConnection? = nil, after cursor: Int = 0) -> RemoteTask {
        let task = RemoteTask(record, initial: initial, after: cursor) { [weak self] in
            guard let self, let host = list.hosts.first(where: { $0.id == record.hostID }) else { throw RemoteTask.HostRemoved() }
            return try await backend.open(host, workspace: record.run.worktree.workspace) { _ in }
        }
        task.wakes = wakes.sink { [weak task] in task?.noteWake() }
        return task
    }

    private func save() {
        do {
            try list.save(to: listURL)
            saveError = nil
        } catch {
            saveError = "Couldn't save the host list: \(error.localizedDescription)"
        }
    }
}

/// One host's connection: Pre Server installed and started through the shared bootstrap, kept
/// by `ReconnectController` (backoff, wake, Retry after a busy or uncertain owner).
@MainActor
public final class HostSession: ObservableObject {
    public typealias State = ReconnectController<HostConnection>.State

    @Published public var profile: ExecutionHostProfile
    @Published public private(set) var state: State = .idle
    @Published public private(set) var stage: String?
    /// Who the address reaches, once resolved.
    @Published public private(set) var reaches: String?
    @Published public private(set) var fingerprints: [String] = []
    @Published public private(set) var info: ServerInfo?
    @Published public private(set) var artifact: ServerArtifact?
    /// A key fetched for the person to check before trusting it.
    @Published public private(set) var offered: HostKeyOffer?
    @Published public private(set) var keyProblem: String?
    @Published public private(set) var fetchingKey = false
    /// After a changed key: Pre's own file holds the old key, which Forget removes.
    @Published public private(set) var changedKeyTrustedInPre = false
    /// Where new projects' worktrees go on this host, for every device.
    @Published public private(set) var worktreeLocation: String?
    @Published public private(set) var locationProblem: String?
    /// The host's command-line tools, once asked for on this connection.
    @Published public private(set) var toolReport: HostToolReport?
    @Published public private(set) var toolProblem: String?
    @Published public private(set) var isCheckingTools = false

    public let backend: any HostBackend
    private let device: Identity<Workspace>
    private var controller: ReconnectController<HostConnection>?

    public init(profile: ExecutionHostProfile, device: Identity<Workspace>, backend: any HostBackend) {
        self.profile = profile
        self.device = device
        self.backend = backend
    }

    /// The open connection, for work on the host.
    public var connection: HostConnection? { controller?.connection }

    public var isActive: Bool {
        switch state {
        case .connecting, .waiting, .connected: true
        default: false
        }
    }

    /// `stopping` ends everything on the busy owner the person confirmed. Only the first attempt
    /// asks for it, so a reconnect never repeats it.
    public func connect(stopping: OwnerStatus? = nil) {
        var once = stopping
        disconnect()
        offered = nil
        keyProblem = nil
        let controller = ReconnectController<HostConnection>(
            connect: { [weak self] in
                guard let self else { throw CancellationError() }
                let stopping = once
                once = nil
                return try await self.open(stopping: stopping)
            },
            discard: { connection in
                connection.onClose = nil
                connection.close()
            },
            classify: Self.classify)
        controller.onStateChange = { [weak self, weak controller] state in
            guard let self else { return }
            self.state = state
            if state == .connected, let connection = controller?.connection {
                info = connection.info
                artifact = connection.artifact
                stage = nil
                readLocation { try await $0.worktreePlaces() }
            } else if case .connecting = state {
                // Keep the last stage text until the attempt reports its own.
            } else {
                stage = nil
            }
            if state != .connected { forgetDetails() }
            changedKeyTrustedInPre = false
            if case .stopped(.hostIdentity) = state {
                let profile = self.profile
                Task { [weak self] in
                    guard let self else { return }
                    let held = await backend.isTrustedInPre(profile)
                    if case .stopped(.hostIdentity) = self.state { changedKeyTrustedInPre = held }
                }
            }
        }
        self.controller = controller
        controller.start()
    }

    /// Close the session. Work on the host keeps running.
    public func disconnect() {
        if let connection = controller?.connection {
            connection.onClose = nil
            connection.close()
        }
        controller?.onStateChange = nil
        controller?.cancel()
        controller = nil
        state = .idle
        stage = nil
        forgetDetails()
    }

    /// What the last connection said about the host.
    private func forgetDetails() {
        (info, worktreeLocation, locationProblem) = (nil, nil, nil)
        (toolReport, toolProblem, isCheckingTools) = (nil, nil, false)
    }

    /// `rereadingShell` also finds tools in folders added to the host's PATH since Pre Server started.
    func checkTools(_ names: [String], rereadingShell: Bool) {
        guard let connection, !isCheckingTools else { return }
        isCheckingTools = true
        toolProblem = nil
        Task { [weak self, id = profile.id] in
            let result: Result<HostToolReport, any Error>
            do {
                result = .success(try await HostToolStore.shared.check(names, on: id, profile: nil, over: connection, rereadingShell: rereadingShell))
            } catch { result = .failure(error) }
            guard let self, self.connection === connection else { return }
            isCheckingTools = false
            switch result {
            case .success(let report): toolReport = report
            case .failure(let error): toolProblem = error.localizedDescription
            }
        }
    }

    public func setWorktreeLocation(_ location: String) { readLocation { try await $0.setWorktreeLocation(location) } }

    private func readLocation(_ places: @escaping (HostConnection) async throws -> HostWorktreePlaces) {
        guard let connection else { return }
        locationProblem = nil
        Task { [weak self] in
            do {
                let location = try await places(connection).location
                if self?.connection === connection { self?.worktreeLocation = location }
            } catch { if self?.connection === connection { self?.locationProblem = error.localizedDescription } }
        }
    }

    /// Stop trying (while connecting or waiting to retry).
    public func cancel() {
        controller?.cancel()
    }

    public func retry() {
        if let controller { controller.retry() } else { connect() }
    }

    public func noteWake() {
        controller?.noteWake()
    }

    private func open(stopping: OwnerStatus?) async throws -> HostConnection {
        stage = "Connecting…"
        reaches = try await backend.reaches(profile)
        fingerprints = await backend.knownFingerprints(profile)
        let connection = try await backend.open(profile, workspace: device, stopping: stopping) { [weak self] stage in
            switch stage {
            case .connecting: self?.stage = "Connecting…"
            case .installing(let artifact): self?.stage = "Installing Pre Server for \(artifact.platform)…"
            case .starting: self?.stage = "Starting Pre Server…"
            }
        }
        connection.onClose = { [weak self] detail in
            self?.controller?.connectionLost(HostConnectionError.closed(detail))
        }
        return connection
    }

    public static func classify(_ error: Error) -> ServerConnectError {
        if let error = error as? ServerConnectError { return error }
        if case HostConnectionError.closed(let detail) = error { return .closed(detail) }
        return .incompatible(error.localizedDescription)
    }

    /// Fetch the key the host offers, for an unknown host.
    public func fetchKey() async {
        fetchingKey = true
        keyProblem = nil
        defer { fetchingKey = false }
        do {
            offered = try await backend.fetchHostKey(profile)
        } catch {
            guard !Task.isCancelled else { return }
            keyProblem = "Couldn't get the host's key: \(error.localizedDescription)"
        }
    }

    public func trustOffered() {
        guard let offered else { return }
        do {
            try backend.trust(offered)
            self.offered = nil
            connect()
        } catch {
            keyProblem = "Couldn't save the key: \(error.localizedDescription)"
        }
    }

    /// Remove the old key trusted in Pre, then connect again: the host's new key is then shown
    /// for the person to check.
    public func forgetTrustedKey() async {
        do {
            try await backend.forgetTrustedKey(profile)
            connect()
        } catch {
            keyProblem = "Couldn't remove the key: \(error.localizedDescription)"
        }
    }

    public func dismissOffered() {
        offered = nil
    }

    /// One line for the state, with the error when there is one.
    public var statusText: String {
        switch state {
        case .idle: "Not connected"
        case .connecting(let attempt): (stage ?? "Connecting…") + (attempt > 1 ? " (attempt \(attempt))" : "")
        case .waiting(_, let delay, let error):
            "\(Self.sentence(error.description)) Trying again in \(max(Int(delay.components.seconds), 1)) s."
        case .connected: "Connected"
        case .needsRetry(let error), .stopped(let error): error.description
        case .cancelled: "Cancelled"
        }
    }

    private static func sentence(_ text: String) -> String {
        text.hasSuffix(".") || text.hasSuffix(")") ? text : text + "."
    }

    /// The busy owner this Pre can't use, which `connect(stopping:)` can clear.
    public var stoppableOwner: OwnerStatus? {
        guard case .busy(let owner, _) = stoppedError, owner.canStopAll else { return nil }
        return owner
    }

    public var stoppedError: ServerConnectError? {
        switch state {
        case .stopped(let error), .needsRetry(let error): error
        default: nil
        }
    }
}
