import AppKit
import EditorCore
import Network

/// This Mac's execution hosts (Settings › Hosts) and the connection to each. App-wide, so a host
/// can be chosen and checked with no folder open. Connections run on their own SSH processes;
/// losing one never touches editing.
@MainActor
final class ExecutionHostsModel: ObservableObject {
    static let shared = ExecutionHostsModel()

    @Published private(set) var list: ExecutionHostList
    @Published private(set) var saveError: String?
    private var sessions: [UUID: HostSession] = [:]
    private let pathMonitor = NWPathMonitor()
    let trustedKeys = ExecutionHostList.trustedKeysURL()

    private init() {
        list = ExecutionHostList.load()
        if !FileManager.default.fileExists(atPath: ExecutionHostList.url().path) { save() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ExecutionHostsModel.shared.noteWake() }
        }
        pathMonitor.pathUpdateHandler = { path in
            let satisfied = path.status == .satisfied
            DispatchQueue.main.async {
                let model = ExecutionHostsModel.shared
                // The network came back or moved to another interface: don't sit out the backoff.
                if satisfied { model.noteWake() }
            }
        }
        pathMonitor.start(queue: .global(qos: .utility))
    }

    var selected: ExecutionHostProfile? { list.selectedHost }

    /// At launch: reconnect to the host this Mac runs on.
    func connectSelected() {
        if let host = list.selectedHost { session(host).connect() }
    }

    func session(_ profile: ExecutionHostProfile) -> HostSession {
        if let session = sessions[profile.id] {
            if session.profile != profile { session.profile = profile }
            return session
        }
        let session = HostSession(profile: profile, device: list.device, trustedKeys: trustedKeys)
        sessions[profile.id] = session
        return session
    }

    /// Run on `id` (nil: This Mac). Connects to the chosen host and disconnects the previous one,
    /// so only the host shown as the target holds a session.
    func select(_ id: UUID?) {
        guard id != list.selected else { return }
        if let previous = list.selectedHost { sessions[previous.id]?.disconnect() }
        list.selected = id
        save()
        if let host = list.selectedHost { session(host).connect() }
    }

    func add(_ profile: ExecutionHostProfile) {
        list.hosts.append(profile)
        save()
    }

    func rename(_ id: UUID, to name: String) {
        guard let index = list.hosts.firstIndex(where: { $0.id == id }) else { return }
        list.hosts[index].name = name
        save()
    }

    func remove(_ id: UUID) {
        sessions.removeValue(forKey: id)?.disconnect()
        list.hosts.removeAll { $0.id == id }
        if list.selected == id { list.selected = nil }
        save()
    }

    func noteWake() {
        for session in sessions.values { session.noteWake() }
    }

    /// Aliases from `~/.ssh/config` not added yet.
    func availableAliases() -> [String] {
        let added = Set(list.hosts.compactMap { host -> String? in
            if case .alias(let alias) = host.address { return alias }
            return nil
        })
        return SSHConfigAliases.list().filter { !added.contains($0) }
    }

    private func save() {
        do {
            try list.save()
            saveError = nil
        } catch {
            saveError = "Couldn't save the host list: \(error.localizedDescription)"
        }
    }
}

/// One host's connection: Pre Server installed and started through the shared bootstrap, kept
/// by `ReconnectController` (backoff, wake, Retry after a busy or uncertain owner).
@MainActor
final class HostSession: ObservableObject {
    typealias State = ReconnectController<HostConnection>.State

    @Published var profile: ExecutionHostProfile
    @Published private(set) var state: State = .idle
    @Published private(set) var stage: String?
    @Published private(set) var identity: SSHHostIdentity?
    @Published private(set) var fingerprints: [String] = []
    @Published private(set) var info: ServerInfo?
    @Published private(set) var artifact: ServerArtifact?
    /// A key fetched for the person to check before trusting it.
    @Published private(set) var offered: HostKeys.Offered?
    @Published private(set) var keyProblem: String?
    @Published private(set) var fetchingKey = false
    /// After a changed key: Pre's own file holds the old key, which Forget removes.
    @Published private(set) var changedKeyTrustedInPre = false

    private let device: Identity<Workspace>
    private let trustedKeys: URL
    private var controller: ReconnectController<HostConnection>?

    init(profile: ExecutionHostProfile, device: Identity<Workspace>, trustedKeys: URL) {
        self.profile = profile
        self.device = device
        self.trustedKeys = trustedKeys
    }

    var isActive: Bool {
        switch state {
        case .connecting, .waiting, .connected: true
        default: false
        }
    }

    func connect() {
        disconnect()
        offered = nil
        keyProblem = nil
        let controller = ReconnectController<HostConnection>(
            connect: { [weak self] in
                guard let self else { throw CancellationError() }
                return try await self.open()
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
            } else if case .connecting = state {
                // Keep the last stage text until the attempt reports its own.
            } else {
                stage = nil
            }
            if state != .connected { info = nil }
            changedKeyTrustedInPre = false
            if case .stopped(.hostIdentity) = state, let identity {
                Task { [weak self] in
                    guard let self else { return }
                    let held = await HostKeys.isTrusted(identity, in: trustedKeys)
                    if case .stopped(.hostIdentity) = self.state { changedKeyTrustedInPre = held }
                }
            }
        }
        self.controller = controller
        controller.start()
    }

    /// Close the session. Work on the host keeps running.
    func disconnect() {
        if let connection = controller?.connection {
            connection.onClose = nil
            connection.close()
        }
        controller?.onStateChange = nil
        controller?.cancel()
        controller = nil
        state = .idle
        stage = nil
        info = nil
    }

    /// Stop trying (while connecting or waiting to retry).
    func cancel() {
        controller?.cancel()
    }

    func retry() {
        if let controller { controller.retry() } else { connect() }
    }

    func noteWake() {
        controller?.noteWake()
    }

    private func open() async throws -> HostConnection {
        stage = "Connecting…"
        let artifacts = try ServerArtifacts.bundled()
        let identity = try await SSHHostIdentity.resolve(profile.address)
        self.identity = identity
        fingerprints = await HostKeys.fingerprints(for: identity, trusted: trustedKeys)
        let destination = SSHDestination(address: profile.address, knownHosts: .system(trusted: trustedKeys.path))
        let connection = try await HostConnection.open(destination, artifacts: artifacts, workspace: device) { [weak self] stage in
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

    private static func classify(_ error: Error) -> ServerConnectError {
        if let error = error as? ServerConnectError { return error }
        if case HostConnectionError.closed(let detail) = error { return .closed(detail) }
        return .incompatible(error.localizedDescription)
    }

    /// Fetch the key the host offers, for an unknown host.
    func fetchKey() async {
        fetchingKey = true
        keyProblem = nil
        defer { fetchingKey = false }
        do {
            offered = try await HostKeys.fetch(SSHDestination(address: profile.address, knownHosts: .system(trusted: trustedKeys.path)))
        } catch {
            keyProblem = "Couldn't get the host's key: \(error.localizedDescription)"
        }
    }

    func trustOffered() {
        guard let offered else { return }
        do {
            try HostKeys.trust(offered, in: trustedKeys)
            self.offered = nil
            connect()
        } catch {
            keyProblem = "Couldn't save the key: \(error.localizedDescription)"
        }
    }

    /// Remove the old key trusted in Pre, then connect again: the host's new key is then shown
    /// for the person to check.
    func forgetTrustedKey() async {
        guard let identity else { return }
        do {
            try await HostKeys.forget(identity, in: trustedKeys)
            connect()
        } catch {
            keyProblem = "Couldn't remove the key: \(error.localizedDescription)"
        }
    }

    func dismissOffered() {
        offered = nil
    }

    /// One line for the state, with the error when there is one.
    var statusText: String {
        switch state {
        case .idle: "Not connected"
        case .connecting(let attempt): (stage ?? "Connecting…") + (attempt > 1 ? " (attempt \(attempt))" : "")
        case .waiting(_, let delay, let error):
            "\(Self.sentence(error.description)) Trying again in \(Int(delay.components.seconds.clamped(to: 1...))) s."
        case .connected: "Connected"
        case .needsRetry(let error), .stopped(let error): error.description
        case .cancelled: "Cancelled"
        }
    }

    private static func sentence(_ text: String) -> String {
        text.hasSuffix(".") || text.hasSuffix(")") ? text : text + "."
    }

    var stoppedError: ServerConnectError? {
        switch state {
        case .stopped(let error), .needsRetry(let error): error
        default: nil
        }
    }
}

private extension Comparable {
    func clamped(to range: PartialRangeFrom<Self>) -> Self { max(self, range.lowerBound) }
}
