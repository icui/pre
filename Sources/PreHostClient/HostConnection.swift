import CryptoKit
import Foundation
import PreAgents
import PreCore

/// What one transfer did, for the person and for timing records.
public struct HostTransferReport: Equatable, Sendable {
    /// Bundle bytes sent (0 when the host already had every object).
    public let bytes: Int
    public let project: HostProject

    public init(bytes: Int, project: HostProject) {
        self.bytes = bytes
        self.project = project
    }
}

public enum HostConnectionError: Error, Equatable, LocalizedError {
    case uncertain(UUID)
    case closed(String)
    case failure(ServerFailure)
    case unexpected(String)

    public var errorDescription: String? {
        switch self {
        case .uncertain(let id):
            "Outcome unknown for operation \(id). Pre hasn’t repeated it. Check the host before deciding whether to try again."
        case .closed(let detail): "The connection to Pre Server closed. \(detail)"
        case .failure(.git(let message)), .failure(.worktreeHasWork(let message)), .failure(.folderUnavailable(let message)): message
        case .failure(.folderHeld): "An agent is editing files there, so newer local edits aren’t included."
        case .failure(.agentProfilesChanged): "The agent profiles on the host changed meanwhile. Try again."
        case .failure(.invalidRequest(let message)): message
        case .failure(let failure): "Pre Server refused: \(failure)"
        case .unexpected(let detail): "Unexpected reply from Pre Server: \(detail)"
        }
    }
}

public enum HostFileDownloadError: Error, Equatable, LocalizedError {
    case tooLarge(size: Int64, limit: Int64)
    case changed

    public var errorDescription: String? {
        switch self {
        case .tooLarge(let size, let limit):
            "It’s \(size.formatted(.byteCount(style: .memory))). Pre previews files on a host up to \(limit.formatted(.byteCount(style: .memory)))."
        case .changed: "The file changed while Pre was reading it."
        }
    }
}

/// One session to Pre Server, bound to one workspace, over any `ServerTransport`. Closing it (or
/// losing the network) leaves the server and its runs alive; a new connection reattaches by run ID.
@MainActor
public final class HostConnection {
    public private(set) var bytesSent = 0
    public private(set) var bytesReceived = 0
    public var isOpen: Bool { replacement?.isOpen ?? channelOpen }
    private var channelOpen = true
    public private(set) var info: ServerInfo?
    /// The installed server this connection runs: its platform and release.
    public private(set) var artifact: ServerArtifact?
    /// True while checking a mutation whose acknowledgement was lost.
    public var onRecovery: ((Bool) -> Void)?
    public var onEvent: ((ProcessRunID, ExecutionEvent) -> Void)?
    private var planHandlers: [UUID: (String) -> Data?] = [:]

    /// Pass the `token` of an earlier grant to move it here after its connection was lost.
    @discardableResult
    public func grantPlanAccess(_ token: UUID = UUID(), _ handle: @escaping (String) -> Data?) async throws -> UUID {
        if let replacement { return try await replacement.grantPlanAccess(token, handle) }
        guard case .ok = try await call(.planAccess(token: token, enabled: true)) else {
            throw HostConnectionError.unexpected("planAccess")
        }
        planHandlers[token] = handle
        return token
    }

    public func revokePlanAccess(_ token: UUID) {
        if let replacement { replacement.revokePlanAccess(token); return }
        planHandlers[token] = nil
        post(.planAccess(token: token, enabled: false)) { _ in }
    }

    /// An attached terminal's directory or foreground command changed.
    public var onTerminal: ((ProcessRunID, TerminalState) -> Void)?
    /// Called once when the session ends, with its last error output.
    public var onClose: ((String) -> Void)?

    /// Stages of `open`, for progress text.
    public enum Stage: Equatable, Sendable {
        case connecting
        case installing(ServerArtifact)
        case starting
    }

    private enum Phase {
        case probe(skipped: Int)
        case activation
        case stream
    }

    private var channel: (any ServerChannel)?
    private var phase = Phase.probe(skipped: 0)
    private var manifest: ServerManifest?
    private var bootstrap: CheckedContinuation<ServerBootstrap.Probe, Error>?
    private var probed: ServerBootstrap.Probe?
    private var stalled = false
    private var buffer = Data()
    private var stderr = Data()
    private var nextID = 0
    private var pending: [Int: (Result<ServerMessage.Reply, Error>) -> Void] = [:]

    public private(set) var cursors: [ProcessRunID: Int] = [:]
    private var reopen: (() async throws -> HostConnection)?
    private var policy = ReconnectPolicy()
    private var replacement: HostConnection?
    private var closedByClient = false

    private init() {}

    /// Connect, installing the matching packaged server first when the host lacks it, and greet
    /// for `workspace`. Throws `ServerConnectError`; see `ReconnectController` for what to do next.
    public static func open(over transport: any ServerTransport, artifacts: ServerArtifacts, workspace: Identity<Workspace>,
                            policy: ReconnectPolicy = .init(), stopping: OwnerStatus? = nil,
                            progress: @escaping (Stage) -> Void = { _ in }) async throws -> HostConnection {
        try transport.validate()
        var installed = false
        while true {
            try Task.checkCancellation()
            progress(.connecting)
            let connection = HostConnection()
            switch try await connection.bootstrap(transport, manifest: artifacts.manifest, stopping: stopping, stall: policy.stallTimeout) {
            case .unsupported(let platform):
                throw ServerConnectError.unsupportedPlatform(platform)
            case .missing(let artifact, _):
                guard !installed else {
                    throw ServerConnectError.damagedArtifact("the host's copy for \(artifact.platform) still differs after installing it")
                }
                try Task.checkCancellation()
                progress(.installing(artifact))
                try await ServerInstaller.install(artifact, data: try artifacts.data(for: artifact), over: transport)
                installed = true
            case .installed(let artifact):
                try Task.checkCancellation()
                progress(.starting)
                try await connection.greet(workspace, stall: policy.stallTimeout)
                connection.artifact = artifact
                connection.policy = policy
                connection.reopen = {
                    try await open(over: transport, artifacts: artifacts, workspace: workspace, policy: policy)
                }
                connection.startHeartbeat()
                return connection
            }
        }
    }

    /// Run the probe command; for an installed copy, wait for the bridge's activation report too.
    private func bootstrap(_ transport: any ServerTransport, manifest: ServerManifest, stopping: OwnerStatus?, stall: Duration) async throws -> ServerBootstrap.Probe {
        self.manifest = manifest
        channel = transport.start(ServerBootstrap.connectCommand(manifest, stopping: stopping)) { [weak self] event in
            self?.handle(event)
        }
        let watchdog = Task { [weak self] in
            try await Task.sleep(for: stall)
            self?.stall()
        }
        defer { watchdog.cancel() }
        // Cancel ends the session at once instead of waiting for a reply or the stall limit.
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // The session may have ended already (a refused connection reports at once).
                if isOpen { bootstrap = continuation } else { continuation.resume(throwing: endError ?? ServerConnectError.closed(lastError)) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancelAttempt() }
        }
    }

    private var endError: ServerConnectError?

    private func cancelAttempt() {
        resumeBootstrap(throwing: CancellationError())
        close()
    }

    private func greet(_ workspace: Identity<Workspace>, stall: Duration) async throws {
        let watchdog = Task { [weak self] in
            try await Task.sleep(for: stall)
            self?.stall()
        }
        defer { watchdog.cancel() }
        let reply: ServerMessage.Reply
        do {
            reply = try await withTaskCancellationHandler {
                try await call(.hello(protocolVersion: ServerProtocol.version, workspace: workspace))
            } onCancel: {
                Task { @MainActor [weak self] in self?.close() }
            }
        } catch {
            close()
            if Task.isCancelled { throw CancellationError() }
            if case HostConnectionError.failure(.unsupportedProtocol) = error {
                throw ServerConnectError.incompatible("the server speaks another protocol version")
            }
            if case HostConnectionError.closed(let detail) = error {
                throw stalled ? ServerConnectError.stalled("no greeting from the server") : ServerConnectError.closed(detail)
            }
            throw ServerConnectError.incompatible(error.localizedDescription)
        }
        // A busy owner from another release is used as is when it speaks this protocol version.
        guard case .hello(let info) = reply, info.protocolVersion == ServerProtocol.version else {
            close()
            throw ServerConnectError.incompatible("the server speaks another protocol version")
        }
        self.info = info
    }

    private func stall() {
        guard isOpen, bootstrap != nil || !pending.isEmpty else { return }
        stalled = true
        resumeBootstrap(throwing: ServerConnectError.stalled("no answer from the host within the time limit"))
        close()
    }

    private func resumeBootstrap(with probe: ServerBootstrap.Probe) {
        bootstrap?.resume(returning: probe)
        bootstrap = nil
    }

    private func resumeBootstrap(throwing error: Error) {
        bootstrap?.resume(throwing: error)
        bootstrap = nil
    }

    /// Send one request and wait for its reply. A failure reply throws.
    @discardableResult
    public func call(_ op: ServerRequest.Operation, operationID: UUID = UUID()) async throws -> ServerMessage.Reply {
        let reply = try await withCheckedThrowingContinuation { continuation in
            post(op, operationID: operationID) { continuation.resume(with: $0) }
        }
        if case .unknown = reply {
            if case .lookup(let key) = op { throw HostConnectionError.uncertain(key) }
            throw HostConnectionError.uncertain(operationID)
        }
        if case .failure(let reason) = reply { throw HostConnectionError.failure(reason) }
        return reply
    }

    /// Send one request now, in call order, and hand its raw reply to `completion`. A connection
    /// that closes first completes it with `.closed`: whether the host acted on it is unknown.
    public func post(_ op: ServerRequest.Operation, operationID: UUID = UUID(),
                     completion: @escaping (Result<ServerMessage.Reply, Error>) -> Void) {
        if let replacement { return replacement.post(op, operationID: operationID, completion: completion) }
        guard isOpen, let channel else { return completion(.failure(HostConnectionError.closed(lastError))) }
        nextID += 1
        do {
            let line = try LineCodec.encode(ServerRequest(id: nextID, op: op, operationID: operationID, instance: info?.instance))
            bytesSent += line.count
            pending[nextID] = completion
            channel.write(line)
        } catch { completion(.failure(error)) }
    }

    private var heartbeat: Task<Void, Never>?

    /// Ping while open, so the host keeps counting this session (see `ServerProtocol.sessionTimeout`).
    private func startHeartbeat() {
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: ServerProtocol.heartbeatInterval)
                guard let self, isOpen, !Task.isCancelled else { return }
                _ = try? await call(.ping)
            }
        }
    }

    /// End a run that was just started but isn't wanted anymore, then close.
    public func abandon(_ run: ProcessRunID) async {
        _ = try? await performOnce(.stop(run: run, discardResult: true))
        close()
    }

    /// End the session. Runs keep going on the host.
    public func close() {
        planHandlers.removeAll()
        closedByClient = true
        replacement?.close()
        channel?.close()
    }

    /// Reuse the original SSH endpoint, account and workspace. Never follow an owner restart.
    public func reconnect() async throws -> HostConnection {
        guard let reopen, let expected = info?.instance else { throw HostConnectionError.closed(lastError) }
        var attempt = 0
        while true {
            try Task.checkCancellation()
            guard !closedByClient else { throw CancellationError() }
            do {
                let fresh = try await reopen()
                guard !closedByClient, !Task.isCancelled else { fresh.close(); throw CancellationError() }
                guard fresh.info?.instance == expected else {
                    fresh.close()
                    throw HostConnectionError.closed("Pre Server restarted. The previous run state is unknown.")
                }
                return fresh
            } catch let error as ServerConnectError where error.recovery == .retryAutomatically {
                try await Task.sleep(for: policy.delay(afterFailures: attempt, jitter: .random(in: 0..<1)))
                attempt += 1
            }
        }
    }

    /// Restore a stream from the last event actually delivered, independently of other runs.
    /// The owner validates the run in this session's workspace and its bound account before replay.
    public func resume(_ run: ExecutionRun, after cursor: Int) async throws -> RunInfo {
        guard case .run(let state) = try await call(.attach(run: run.id, after: cursor, expectedAccount: run.account)),
              state.run == run else { throw HostConnectionError.unexpected("run identity") }
        cursors[run.id] = max(cursor, cursors[run.id, default: 0])
        return state
    }

    /// Lists the trusted CLI profiles configured on this execution host (`~/.pre/agent-profiles.json`).
    public func agentProfiles() async throws -> [HostAgentProfile] {
        guard case .agentProfiles(let list) = try await call(.agentProfiles) else {
            throw HostConnectionError.unexpected("agentProfiles")
        }
        return list
    }

    /// Replaces the trusted CLI profiles configured on this execution host, if they are still `replacing`.
    public func saveAgentProfiles(_ profiles: [HostAgentProfile], replacing: [HostAgentProfile]) async throws -> [HostAgentProfile] {
        guard case .agentProfiles(let list) = try await call(.saveAgentProfiles(profiles: profiles, replacing: replacing)) else {
            throw HostConnectionError.unexpected("agentProfiles")
        }
        return list
    }

    /// Lists models offered by `provider`'s installed CLI on this execution host, or `nil` when unavailable.
    /// An empty array means the host explicitly has no model catalog yet (e.g. missing Codex cache).
    public func agentModels(
        for provider: AgentProvider,
        executable: String? = nil,
        profile: String? = nil
    ) async throws -> [AgentModelOption]? {
        guard case .agentModels(let data) = try await call(
            .agentModels(provider: provider.rawValue, executable: executable, profile: profile)
        ) else {
            throw HostConnectionError.unexpected("agentModels")
        }
        guard let data else { return nil }
        return try JSONDecoder().decode([AgentModelOption].self, from: data)
    }

    /// Reads 5-hour and weekly rate-limit usage from `provider`'s installed CLI on this execution host.
    public func agentUsage(
        for provider: AgentProvider,
        executable: String? = nil,
        account: AgentAccountBinding,
        onProfilesChanged: ([HostAgentProfile]) -> Void = { _ in }
    ) async throws -> (account: AgentAccountBinding, snapshot: AgentRateLimitSnapshot?) {
        guard case .host(let hostID) = account.target else { throw HostConnectionError.unexpected("local account") }
        guard case .agentUsage(let data, let folder) = try await call(
            .agentUsage(provider: provider.rawValue, executable: executable, profile: account.profileName)
        ) else {
            throw HostConnectionError.unexpected("agentUsage")
        }
        // The profile may have moved on another device. Only the probe's own folder identifies its result.
        let actual = AgentAccountBinding.host(hostID, profile: account.profileName, configFolder: folder)
        if actual != account, let profiles = try? await agentProfiles() {
            onProfilesChanged(profiles)
        }
        return (actual, try data.map { try JSONDecoder().decode(AgentRateLimitSnapshot.self, from: $0) })
    }

    /// Lists the skills `provider`'s CLI has installed on this host, or `nil` when it couldn't say.
    public func agentSkills(for provider: AgentProvider, executable: String? = nil, profile: String? = nil,
                            in worktree: String? = nil) async throws -> [HostSkill]? {
        guard case .agentSkills(let data) = try await call(
            .agentSkills(provider: provider.rawValue, executable: executable, profile: profile, worktree: worktree)
        ) else {
            throw HostConnectionError.unexpected("agentSkills")
        }
        return try data.map { try JSONDecoder().decode([HostSkill].self, from: $0) }
    }

    private func reconnectForLookup() async throws -> HostConnection {
        let fresh = try await reconnect()
        fresh.onEvent = { [weak self, weak fresh] run, event in
            guard let self, let fresh, self.replacement === fresh else { return }
            self.cursors[run] = fresh.cursors[run]
            self.onEvent?(run, event)
        }
        fresh.onTerminal = { [weak self, weak fresh] run, state in
            guard let self, let fresh, self.replacement === fresh else { return }
            self.onTerminal?(run, state)
        }
        fresh.onClose = { [weak self, weak fresh] detail in
            guard let self, let fresh, self.replacement === fresh else { return }
            self.onClose?(detail)
        }
        replacement = fresh
        return fresh
    }

    /// A dropped acknowledgement is never permission to repeat a mutation.
    public func performOnce(_ op: ServerRequest.Operation, operationID key: UUID = UUID()) async throws -> ServerMessage.Reply {
        try Task.checkCancellation()
        do { return try await call(op, operationID: key) }
        catch HostConnectionError.closed {
            onRecovery?(true)
            defer { onRecovery?(false) }
            do {
                var fresh = try await reconnectForLookup()
                var pendingReplies = 0
                var lostLookups = 0
                while true {
                    try Task.checkCancellation()
                    guard !closedByClient else { throw CancellationError() }
                    do {
                        let reply = try await fresh.call(.lookup(operation: key))
                        if reply != .pending { return reply }
                    } catch HostConnectionError.closed {
                        // A pending reply confirms connectivity. Back off only for consecutive losses.
                        if lostLookups > 0 {
                            try await Task.sleep(for: policy.delay(afterFailures: lostLookups - 1, jitter: .random(in: 0..<1)))
                        }
                        lostLookups += 1
                        fresh = try await reconnectForLookup()
                        continue
                    }
                    lostLookups = 0
                    let delay = policy.delay(afterFailures: pendingReplies, jitter: .random(in: 0..<1))
                    try await Task.sleep(for: min(.seconds(2), delay))
                    pendingReplies += 1
                }
            } catch is CancellationError { throw CancellationError() }
            catch HostConnectionError.failure(let reason) { throw HostConnectionError.failure(reason) }
            catch { throw HostConnectionError.uncertain(key) }
        }
    }

    /// Send the baseline's objects the host's repository for this workspace doesn't have yet and
    /// import them there. `folder` is where this workspace's synced folder goes. `check` runs
    /// before each step on the host and can stop there by throwing.
    public func send(_ baseline: GitBaseline, folder: String, check: () throws -> Void = {},
                     makeBundle: ([CommitID]) async throws -> Data?) async throws -> HostTransferReport {
        try await send(check: check, makeBundle: makeBundle) { .importSnapshot(transfer: $0, baseline: baseline, size: $1, folder: folder) }
    }

    /// Send one commit with its history, for worktrees to start from or merge. No file as it is here goes with it. `folder` is
    /// where the synced folder would go, for worktrees with generated names beside it.
    public func send(commit: CommitID, folder: String? = nil, check: () throws -> Void = {},
                     makeBundle: ([CommitID]) async throws -> Data?) async throws -> HostTransferReport {
        try await send(check: check, makeBundle: makeBundle) { .importCommit(transfer: $0, commit: commit, size: $1, folder: folder) }
    }

    private func send(check: () throws -> Void, makeBundle: ([CommitID]) async throws -> Data?,
                      importing: (UUID, Int) -> ServerRequest.Operation) async throws -> HostTransferReport {
        guard case .commits(let haves) = try await call(.haves) else { throw HostConnectionError.unexpected("haves") }
        let bundle = try await makeBundle(haves) ?? Data()
        let transfer = UUID()
        var offset = 0
        while offset < bundle.count {
            let end = min(offset + ServerProtocol.maxChunk, bundle.count)
            try check()
            _ = try await performOnce(.upload(transfer: transfer, chunk: bundle.subdata(in: offset..<end)))
            offset = end
        }
        try check()
        guard case .project(let host) = try await performOnce(importing(transfer, bundle.count)) else { throw HostConnectionError.unexpected("import") }
        return HostTransferReport(bytes: bundle.count, project: host)
    }

    // MARK: Worktrees

    /// Make a worktree at a sent commit on the first of `names` that's free on the host.
    public func createWorktree(host: UUID, at commit: CommitID, names: [String], baseBranch: String) async throws -> HostWorktree {
        guard case .hostWorktree(let made) = try await performOnce(.createWorktree(host: Identity(host), commit: commit, names: names,
                                                                                  baseBranch: baseBranch)) else {
            throw HostConnectionError.unexpected("createWorktree")
        }
        return made
    }

    /// Commit what `listChanges` showed at `revision` on the worktree's branch, with the hooks active there.
    public func commitWorktree(_ id: String, revision: CommitID, message: String, author: GitIdentity, skippingHooks: Bool) async throws -> HostCommitResult {
        guard case .commitResult(let result) = try await performOnce(.commitWorktree(worktree: id, revision: revision, message: message, author: author,
                                                                                     skippingHooks: skippingHooks)) else {
            throw HostConnectionError.unexpected("commitWorktree")
        }
        return result
    }

    /// What to ask before committing what `listChanges` showed at `revision` in the synced folder.
    public func checkSyncedCommit(_ revision: CommitID, paths: Set<String>?) async throws -> SyncedCommitCheck {
        guard case .syncedCommitCheck(let check) = try await call(.checkSyncedCommit(revision: revision, paths: paths)) else {
            throw HostConnectionError.unexpected("checkSyncedCommit")
        }
        return check
    }

    /// Commit it there, with the hooks active there.
    public func commitSyncedFolder(_ revision: CommitID, leavingOut: Set<String>, message: String, author: GitIdentity, signingOff: Bool,
                                   skippingHooks: Bool) async throws -> HostCommitResult {
        guard case .commitResult(let result) = try await performOnce(.commitSyncedFolder(revision: revision, leavingOut: leavingOut.sorted(), message: message,
                                                                                        author: author, signingOff: signingOff, skippingHooks: skippingHooks)) else {
            throw HostConnectionError.unexpected("commitSyncedFolder")
        }
        return result
    }

    public func undoSyncedCommit(_ commit: CommitID) async throws { try await confirm(.undoSyncedCommit(commit: commit)) }

    public func cancelCommit(in id: String) async throws {
        guard case .ok = try await call(.cancelCommit(worktree: id)) else { throw HostConnectionError.unexpected("cancelCommit") }
    }

    public func settleHookAdditions(in id: String, commit: CommitID, undoing: Bool) async throws {
        try await confirm(.settleHookAdditions(worktree: id, commit: commit, undoing: undoing))
    }

    /// Whether the worktree merges cleanly with a sent commit of the branch it started from.
    public func checkMerge(_ id: String, target: CommitID) async throws -> HostMergeCheck {
        guard case .mergeCheck(let check) = try await call(.checkMerge(worktree: id, target: target)) else { throw HostConnectionError.unexpected("checkMerge") }
        return check
    }

    /// Merge a sent commit into the worktree. Conflicts stay there to resolve.
    public func mergeBase(into id: String, target: CommitID, author: GitIdentity, reconnecting: CommitID?) async throws -> HostMergeCheck {
        guard case .mergeCheck(let check) = try await performOnce(.mergeBase(worktree: id, target: target, author: author, reconnecting: reconnecting)) else {
            throw HostConnectionError.unexpected("mergeBase")
        }
        return check
    }

    public func cancelMerge(in id: String) async throws { try await confirm(.cancelMerge(worktree: id)) }

    /// Write a bundle of `commit`, on the worktree's own branch or made last in the synced folder, to `destination`, without what's reachable from `haves`.
    public func downloadCommits(of worktree: String, at commit: CommitID, excluding haves: [CommitID], to destination: URL) async throws {
        try await download(.exportCommits(worktree: worktree, commit: commit, haves: haves), to: destination)
    }

    /// Write the bundle that `export` opens on the host to `destination`.
    func download(_ export: ServerRequest.Operation, to destination: URL) async throws {
        guard case .ok = try await call(export) else { throw HostConnectionError.unexpected("exportCommits") }
        try Data().write(to: destination)
        let file = try FileHandle(forWritingTo: destination)
        defer { try? file.close() }
        while true {
            try Task.checkCancellation()
            guard case .cloneChunk(let data) = try await call(.readClone) else { throw HostConnectionError.unexpected("commits") }
            if data.isEmpty { return }
            try file.write(contentsOf: data)
        }
    }

    /// Delete a worktree's ignored files.
    public func cleanWorktree(_ id: String) async throws { try await confirm(.cleanWorktree(worktree: id)) }

    public func removeWorktree(_ id: String, discardingChanges: Bool) async throws {
        try await confirm(.removeWorktree(worktree: id, discardingChanges: discardingChanges))
    }

    public func removeIdleFolders() async throws { try await confirm(.removeIdleFolders) }

    func confirm(_ op: ServerRequest.Operation) async throws {
        guard case .ok = try await performOnce(op) else { throw HostConnectionError.unexpected("worktree") }
    }

    /// Whether this workspace's synced folder can be `path`, or be moved there.
    public func checkFolder(_ path: String, moving: Bool = false) async throws -> HostFolderCheck {
        guard case .folderCheck(let check) = try await call(.checkFolder(path: path, moving: moving)) else { throw HostConnectionError.unexpected("checkFolder") }
        return check
    }

    /// The start of a file on the host a person opened: `/…`, `~/…`, or a path in `worktree`, or in the
    /// synced folder without one.
    public func readFile(_ path: String, in worktree: String? = nil) async throws -> (data: Data, isTruncated: Bool) {
        guard case .file(let data, let isTruncated, _) = try await call(.readFile(path: path, worktree: worktree)) else { throw HostConnectionError.unexpected("readFile") }
        return (data, isTruncated)
    }

    /// Write all of a file on the host to `destination`, a piece at a time, or throw when it's larger
    /// than `limit` or changes meanwhile. `progress` hears the part received, from 0 to 1.
    public func downloadFile(_ path: String, in worktree: String? = nil, to destination: URL, limit: Int64 = ServerProtocol.maxFileDownload,
                             progress: (Double) -> Void) async throws {
        let file = try FileHandle(forWritingTo: destination)
        defer { try? file.close() }
        var received: Int64 = 0, first: HostFileStamp?
        while true {
            try Task.checkCancellation()
            guard case .file(let data, let isTruncated, let stamp) = try await call(.readFile(path: path, worktree: worktree, offset: received)) else {
                throw HostConnectionError.unexpected("readFile")
            }
            guard stamp == first ?? stamp else { throw HostFileDownloadError.changed }
            first = stamp
            received += Int64(data.count)
            guard max(stamp.size, received) <= limit else { throw HostFileDownloadError.tooLarge(size: max(stamp.size, received), limit: limit) }
            try file.write(contentsOf: data)
            guard isTruncated else { return }
            progress(min(1, Double(received) / Double(max(stamp.size, 1))))
        }
    }

    /// A file in a worktree as it is now, before a revert.
    public func readForRevert(_ path: String, in worktree: String) async throws -> HostRevertTarget {
        guard case .revertTarget(let target) = try await call(.readForRevert(worktree: worktree, path: path)) else { throw HostConnectionError.unexpected("readForRevert") }
        return target
    }

    /// Put a file in a worktree back to `contents`, or delete it when nil, if it still holds `expected`.
    public func revertFile(_ path: String, in worktree: String, from expected: Data?, to contents: Data?) async throws {
        try await confirm(.revertFile(worktree: worktree, path: path, expected: expected, contents: contents))
    }

    /// This workspace's synced folder as it is, or nil before its first sync.
    public func syncedFolder(host: UUID) async throws -> SyncedFolder? {
        guard case .syncedFolder(let folder) = try await call(.syncedFolder(host: Identity(host))) else {
            throw HostConnectionError.unexpected("syncedFolder")
        }
        return folder
    }

    /// Bring the synced folder to a sent baseline. `replacing` is what the person agreed to lose
    /// there. The reply's `changes` were kept, and nothing at all was written when `isPaused`.
    public func syncFolder(host: UUID, to baseline: GitBaseline, replacing: HostReplacement = .init()) async throws -> SyncedFolder {
        guard case .syncedFolder(let folder?) = try await performOnce(.syncFolder(host: Identity(host), snapshot: baseline.snapshot,
                                                                                 branch: baseline.branch, replacing: replacing)) else {
            throw HostConnectionError.unexpected("syncFolder")
        }
        return folder
    }

    /// Count `files`, by path with the version both sides have, as the host's own changes.
    public func keepOnHost(_ files: [String: String], host: UUID) async throws {
        guard case .syncedFolder(.some) = try await performOnce(.keepOnHost(host: Identity(host), files: files)) else { throw HostConnectionError.unexpected("keepOnHost") }
    }

    /// Move the synced folder to `folder` with everything in it.
    public func moveSyncedFolder(host: UUID, to folder: String) async throws -> SyncedFolder {
        guard case .syncedFolder(let moved?) = try await performOnce(.moveSyncedFolder(host: Identity(host), folder: folder)) else {
            throw HostConnectionError.unexpected("moveSyncedFolder")
        }
        return moved
    }

    /// Start a noninteractive task in a verified worktree on the host. A lost start reply is
    /// reconciled via `lookup` so a duplicate build is never started.
    public func startTask(_ worktree: Worktree, task: RemoteTaskSpec) async throws -> RunInfo {
        guard case .run(let info) = try await performOnce(.start(worktree: worktree, task: task)) else {
            throw HostConnectionError.unexpected("start")
        }
        return info
    }

    /// This project's managed worktrees on the host.
    public func worktrees() async throws -> [ManagedWorktreeStatus] {
        guard case .worktrees(let list) = try await call(.worktrees) else { throw HostConnectionError.unexpected("worktrees") }
        return list
    }

    private var lastError: String {
        String(decoding: stderr.suffix(2000), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func handle(_ event: ServerChannelEvent) {
        guard channelOpen else { return }
        switch event {
        case .stdout(let data): receive(data)
        case .stderr(let data): stderr.append(data)
        case .end(let end): finished(end)
        }
    }

    private func receive(_ data: Data) {
        bytesReceived += data.count
        buffer.append(data)
        for line in LineCodec.takeLines(&buffer) {
            switch phase {
            case .probe(let skipped):
                let text = String(decoding: line, as: UTF8.self)
                guard text.hasPrefix(ServerBootstrap.probePrefix), let manifest else {
                    // A login script's output; only so much of it.
                    phase = .probe(skipped: skipped + 1)
                    if skipped >= 50 { fail(ServerConnectError.incompatible("no bootstrap reply from the host")) }
                    continue
                }
                do {
                    let probe = try ServerBootstrap.parseProbe(text, manifest: manifest)
                    if case .installed = probe { phase = .activation; probed = probe } else { resumeBootstrap(with: probe) }
                } catch { fail(error) }
            case .activation:
                guard let report = try? JSONDecoder().decode(ActivationReport.self, from: line) else {
                    fail(ServerConnectError.incompatible("unreadable activation report"))
                    return
                }
                if let error = ServerConnectError.activation(report) { fail(error); return }
                phase = .stream
                if let probed { resumeBootstrap(with: probed) }
            case .stream:
                guard !line.isEmpty, let message = try? JSONDecoder().decode(ServerMessage.self, from: line) else { continue }
                switch message {
                case .reply(let id, let reply): pending.removeValue(forKey: id)?(.success(reply))
                case .event(let run, let sequence, let event):
                    guard isOpen, sequence > cursors[run, default: 0] else { continue }
                    cursors[run] = sequence
                    onEvent?(run, event)
                case .planCall(let token, let ticket, let line):
                    let data = planHandlers[token]?(line)
                    let bounded = data.flatMap { $0.count <= ServerProtocol.maxChunk ? $0 : nil }
                    post(.planAnswer(ticket: ticket, data: bounded)) { _ in }
                case .terminal(let run, let state): onTerminal?(run, state)
                }
            }
        }
    }

    private func fail(_ error: Error) {
        resumeBootstrap(throwing: error)
        close()
    }

    private func finished(_ end: ServerChannelEnd) {
        guard channelOpen else { return }
        planHandlers.removeAll()
        channelOpen = false
        heartbeat?.cancel()
        let error: ServerConnectError = switch end {
        case .failed(let error): error
        case .exited(0): .incompatible("the host ended the session without a bootstrap reply")
        case .exited(let status): .remoteExit(status, stderr: lastError)
        case .closed: .closed("the session was closed")
        }
        endError = error
        resumeBootstrap(throwing: error)
        let detail: String = switch end {
        case .failed(let error): error.description
        default: lastError.isEmpty ? "\(end)" : lastError
        }
        let unanswered = pending
        pending = [:]
        for id in unanswered.keys.sorted() { unanswered[id]?(.failure(HostConnectionError.closed(detail))) }
        onClose?(detail)
    }
}

/// Uploads one packaged server through the bootstrap's install command.
@MainActor
public enum ServerInstaller {
    public static func install(_ artifact: ServerArtifact, data: Data, over transport: any ServerTransport) async throws {
        try transport.validate()
        // Generous for slow links; a stuck upload ends and counts as a stall.
        let limit = Duration.seconds(60) + .seconds(Double(data.count) / (256 * 1024))
        let output = await transport.run(ServerBootstrap.installCommand(artifact), input: data, limit: limit)
        // Cancelling ends the upload; nothing is installed from a partial upload.
        try Task.checkCancellation()
        switch output.end {
        case .failed(.stalled(let detail)): throw ServerConnectError.uploadTimedOut(detail)
        case .failed(let error): throw error
        case .exited(let status): try ServerBootstrap.checkInstall(output.stdout, exitStatus: status, artifact: artifact)
        case .closed: throw ServerConnectError.closed("the upload's session was closed")
        }
    }
}

/// The packaged servers a client carries: `manifest.json` and one executable per supported
/// platform (`scripts/package-server.sh`).
public struct ServerArtifacts: Sendable {
    public let folder: URL
    public let manifest: ServerManifest

    public init(folder: URL, manifest: ServerManifest? = nil) throws {
        self.folder = folder
        if let manifest {
            self.manifest = manifest
        } else {
            self.manifest = try ServerManifest.decode(Data(contentsOf: folder.appending(path: ServerManifest.fileName)))
        }
    }

    /// The copy inside this app (`Contents/Resources/Server` on the Mac, `Server` on the iPad).
    public static func bundled(_ bundle: Bundle = .main) throws -> ServerArtifacts {
        guard let resources = bundle.resourceURL else { throw ServerConnectError.damagedArtifact("this app has no resources folder") }
        return try ServerArtifacts(folder: resources.appending(path: "Server"))
    }

    /// The artifact's bytes, refused unless they match the manifest.
    public func data(for artifact: ServerArtifact) throws -> Data {
        let data = try Data(contentsOf: folder.appending(path: artifact.file))
        guard data.count == artifact.size, SHA256.hash(data: data).hexString == artifact.sha256 else {
            throw ServerConnectError.damagedArtifact("the packaged server for \(artifact.platform) doesn't match its manifest")
        }
        return data
    }
}

extension Sequence where Element == UInt8 {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}
