import Foundation

/// Newline-delimited JSON over the owner socket (and the bridge's standard input and output).
/// The operation set is closed: run management and Git snapshot exchange for this session's
/// workspace. There is no file read, write or listing.
///
/// `status` and `retire` (with `OwnerStatus` and `ActivationReport`) are the bootstrap subset:
/// every release must keep their wire shape unchanged, because a new bridge uses them to judge
/// an owner from another release before anything else is negotiated.
public enum ServerProtocol {
    public static let version = 17
    public static let serverVersion = "0.5.0-dev"
    /// Largest `upload` chunk and `retrieve` bundle, so every line stays under the owner's 4 MB limit.
    public static let maxChunk = 1024 * 1024
    /// Largest `input` a client sends in one request.
    public static let maxInput = 64 * 1024
    /// How often a greeted client sends `ping`.
    public static let heartbeatInterval: Duration = .seconds(15)
    /// A greeted session silent this long stops counting as busy (an iPad suspended in the
    /// background, or a connection the network dropped without the host noticing).
    public static let sessionTimeout: Duration = .seconds(45)
}

/// A full Git object ID in lowercase hex.
public struct CommitID: Hashable, Codable, Sendable, CustomStringConvertible {
    public let value: String

    public init(_ value: String) throws {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard [40, 64].contains(text.utf8.count), text.utf8.allSatisfy({ (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }) else {
            throw ExecutionError.invalidPath(value)
        }
        self.value = text
    }

    public init(from decoder: Decoder) throws {
        try self.init(decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }

    public var description: String { value }
}

/// One connection is one session for one workspace. `hello` binds it; every later request
/// is checked against that workspace.
public struct ServerRequest: Codable, Equatable, Sendable {
    public let id: Int
    public let operationID: UUID
    public let instance: UUID?
    public let op: Operation

    public enum Operation: Codable, Equatable, Sendable {
        /// Bootstrap, before `hello` only: the owner's release and whether it is busy.
        case status
        /// Bootstrap, before `hello` only: exit if idle (reply `retiring`), else reply `status`.
        case retire
        case hello(protocolVersion: Int, workspace: Identity<Workspace>)
        /// After `hello`, every `heartbeatInterval`: keeps the session counted as busy (reply `ok`).
        case ping
        // Only a greeted client can grant/revoke a chat or answer a forwarded request.
        case planAccess(token: UUID, enabled: Bool)
        case planAnswer(ticket: UUID, data: Data?)
        case planRequest(token: UUID, line: String)
        /// Commits the host's checkout of this workspace already holds (branch, snapshot and
        /// result tips), so the client sends only missing objects. Empty before the first transfer.
        case haves
        /// Append up to `ServerProtocol.maxChunk` bytes of a Git bundle to a pending transfer.
        case upload(transfer: UUID, chunk: Data)
        /// Check a finished transfer's `size`, import its objects into this workspace's host
        /// checkout (made under `~/Pre Workspaces/<project>` the first time) and keep the baseline
        /// under a private ref. The bundle must name `refs/pre/snapshots/<snapshot>`. With no
        /// upload, the checkout must already hold the baseline's commits.
        case importSnapshot(transfer: UUID, baseline: GitBaseline, size: Int, project: String)
        /// Rebuild an imported baseline's HEAD, staged state and working files in an isolated
        /// checkout for `worktree`, and verify them before replying `prepared`.
        case prepare(worktree: Worktree, snapshot: CommitID)
        /// This workspace's synced folder as it is, or nil before its first sync.
        case syncedFolder(host: Identity<ExecutionHost>)
        /// Bring the workspace's synced folder to an imported baseline, making it the first time and
        /// afterwards writing only files that differ, also while shells and tasks use it. Ignored
        /// files stay. Files changed on the host are kept and reported, unless `replacing` names
        /// exactly those versions. Nothing is written after a commit or branch switch there, or
        /// when HEAD or `branch` (the client's) changed while a file differs on both sides.
        case syncFolder(host: Identity<ExecutionHost>, snapshot: CommitID, branch: String?, replacing: HostReplacement)
        /// Start a noninteractive task in a verified managed worktree (either freshly prepared or
        /// an existing live worktree). When `live` is true, the host always verifies the worktree
        /// and captures its current starting revision without using any cached preparation snapshot.
        case start(worktree: Worktree, task: RemoteTaskSpec, live: Bool = false)
        /// Open the account's login shell on a terminal in one of this workspace's managed
        /// worktrees, exactly as the worktree is. It runs until it exits or is stopped, whether or
        /// not anyone is attached.
        case startTerminal(worktree: Worktree, columns: Int, rows: Int)
        /// Open the account's login shell on a terminal in an existing directory on the host
        /// (not a managed worktree; no snapshot or result capture). Empty string uses `$HOME`.
        case startDirectoryTerminal(directory: String, columns: Int, rows: Int)
        /// Start a noninteractive task in one of the host's own folders, as it is. No snapshot is
        /// sent and no result captured.
        case startDirectoryTask(directory: String, task: RemoteTaskSpec)
        /// The branch checked out in a folder on the host (reply `branch`).
        case folderBranch(directory: String)
        /// Type into a terminal. `ok` means the host took the bytes. Never sent twice: when the
        /// reply is lost, nobody knows whether they arrived.
        case input(run: ProcessRunID, data: Data)
        case resize(run: ProcessRunID, columns: Int, rows: Int)
        /// Runs in this session's workspace.
        case runs
        /// Trusted CLI profiles configured on this execution host (`~/.pre/agent-profiles.json`).
        case agentProfiles
        /// Replace the trusted CLI profiles configured on this execution host. Refused with
        /// `agentProfilesChanged` when the host's list is no longer `replacing`, the list the edit started from.
        case saveAgentProfiles(profiles: [HostAgentProfile], replacing: [HostAgentProfile])
        /// Replay retained output, then stream live events for this run on this connection.
        /// When `expectedAccount` is set, reattachment is refused if the run is bound to another account.
        case attach(run: ProcessRunID, after: Int = 0, expectedAccount: AgentAccountBinding? = nil)
        case lookup(operation: UUID)
        case detach(run: ProcessRunID)
        /// End a run. A terminal hangs up, as when its window closes; one that already ended is
        /// forgotten with its output.
        /// Closing a task also acknowledges its eventual result, even before cancellation completes.
        case stop(run: ProcessRunID, discardResult: Bool = false)
        case cloneProjects
        case previewClone(path: String)
        case beginClone(source: CloneSource)
        case readClone
        /// The result the host captured when the run ended, as a bundle relative to its snapshot.
        case retrieve(run: ProcessRunID)
        /// This workspace's managed worktrees, with the runs that used each and what holds it.
        case worktrees
        /// Keep a worktree until it's removed on purpose, or release it (Keep, and any hold from
        /// opening it in another app on the host).
        case reviewWorktree(worktree: String, run: ProcessRunID?)
        case keepWorktree(worktree: String, keep: Bool)
        /// Delete a worktree and its files. Refused while it's in use or held and, unless
        /// `discardingChanges`, when it holds anything worth keeping (`worktreeHasWork`).
        case removeWorktree(worktree: String, discardingChanges: Bool)
        /// Turn a worktree into an ordinary one on the host, on a new branch at `base`, which must
        /// still be its HEAD.
        case promoteWorktree(worktree: String, branch: String, base: CommitID?)
    }

    public init(id: Int, op: Operation, operationID: UUID = UUID(), instance: UUID? = nil) {
        self.operationID = operationID
        self.instance = instance
        self.id = id
        self.op = op
    }
}

public struct ServerInfo: Codable, Equatable, Sendable {
    /// The installation the owner runs from (see `ServerManifest.installID`).
    public let release: String
    public let version: String
    public let protocolVersion: Int
    public let instance: UUID
    public let capabilities: [RunKind]
    public let pid: Int32

    public init(instance: UUID, release: String, version: String, protocolVersion: Int, capabilities: [RunKind], pid: Int32) {
        self.release = release
        self.version = version
        self.protocolVersion = protocolVersion
        self.instance = instance
        self.capabilities = capabilities
        self.pid = pid
    }
}

/// What a running owner reports to `status`. Frozen bootstrap shape: add nothing, rename nothing.
public struct OwnerStatus: Codable, Equatable, Sendable {
    public let release: String
    public let version: String
    public let protocolVersion: Int
    public let pid: Int32
    /// Runs that have not finished.
    public let activeRuns: Int
    /// Other open connections (MCP helpers, and client sessions heard from within
    /// `ServerProtocol.sessionTimeout`), not counting the one asking.
    public let sessions: Int
    /// Git operations in flight (snapshot import, checkout, result capture).
    public let pendingWork: Int
    /// Finished runs whose captured result no client has fetched yet. The owner keeps run records
    /// only in memory, so retiring would make them unreachable.
    public let unfetchedResults: Int

    public init(release: String, version: String, protocolVersion: Int, pid: Int32,
                activeRuns: Int, sessions: Int, pendingWork: Int, unfetchedResults: Int) {
        self.release = release
        self.version = version
        self.protocolVersion = protocolVersion
        self.pid = pid
        self.activeRuns = activeRuns
        self.sessions = sessions
        self.pendingWork = pendingWork
        self.unfetchedResults = unfetchedResults
    }

    public var isBusy: Bool { activeRuns > 0 || sessions > 0 || pendingWork > 0 || unfetchedResults > 0 }
}

/// The first line `pre-server bridge` (and `mcp`) writes, before any `ServerMessage`. Frozen
/// bootstrap shape. Only `ready` is followed by the protocol stream; the others end the session.
public enum ActivationReport: Codable, Equatable, Sendable {
    /// Connected to an owner from the bridge's own installation.
    case ready(owner: OwnerStatus)
    /// An owner from another release is working; it was left running.
    case busy(owner: OwnerStatus, requested: String)
    /// An owner may exist but could not be judged (no answer, unknown reply, stuck lock). It was
    /// left alone.
    case uncertain(reason: String)
    /// The host refused to start an owner (an unsafe runtime folder, say).
    case failed(reason: String)
}

/// An unanswered request survives output eviction. Only its issuing run, session and account can resolve it.
public struct RunApproval: Codable, Equatable, Sendable {
    public let id: String
    public let summary: String
    public let detail: String?
    public let account: AgentAccountBinding?
    public let sessionID: String?

    public init(id: String, summary: String, detail: String? = nil,
                account: AgentAccountBinding? = nil, sessionID: String? = nil) {
        self.id = id
        self.summary = summary
        self.detail = detail
        self.account = account
        self.sessionID = sessionID
    }

    /// Whether this approval is still valid for the given account and session.
    public func isValid(for expectedAccount: AgentAccountBinding?, sessionID expectedSessionID: String?) -> Bool {
        if let account, account != expectedAccount { return false }
        if let sessionID, let expectedSessionID, sessionID != expectedSessionID { return false }
        return true
    }
}

/// What a terminal is doing now.
public struct TerminalState: Codable, Equatable, Sendable {
    public var columns: Int
    public var rows: Int
    /// The shell's working directory on the host.
    public var directory: String
    /// The command holding the foreground, or nil at the shell's prompt.
    public var foreground: String?

    public init(columns: Int, rows: Int, directory: String, foreground: String? = nil) {
        self.columns = columns
        self.rows = rows
        self.directory = directory
        self.foreground = foreground
    }
}

public struct RunInfo: Codable, Equatable, Sendable {
    public let run: ExecutionRun
    public let outcome: ProcessOutcome?

    public enum Capture: Codable, Equatable, Sendable {
        case waiting, capturing, ready(CommitID), failed(String)
    }
    public let approvals: [RunApproval]
    public let capture: Capture
    public let cursor: Int
    public let gap: Bool
    /// For terminals only.
    public let terminal: TerminalState?
    /// The worktree's path on the host, so clients map output paths back to the source workspace.
    public let worktreePath: String?
    /// The starting revision captured when the run began.
    public let startSnapshot: CommitID?

    public init(run: ExecutionRun, outcome: ProcessOutcome?, capture: Capture = .waiting,
                cursor: Int = 0, gap: Bool = false, approvals: [RunApproval] = [], terminal: TerminalState? = nil,
                worktreePath: String? = nil, startSnapshot: CommitID? = nil) {
        self.terminal = terminal
        self.worktreePath = worktreePath
        self.startSnapshot = startSnapshot
        self.approvals = approvals
        self.capture = capture
        self.cursor = cursor
        self.gap = gap
        self.run = run
        self.outcome = outcome
    }
}

/// What the host runs for a remote task. Paths and tool availability resolve in the execution copy
/// using the host account's login-shell environment; `cwd`, when set, is relative to the worktree root.
public struct RemoteTaskSpec: Codable, Equatable, Hashable, Sendable {
    public let label: String
    public let command: String
    public let args: [String]
    /// Working directory relative to the worktree root, or nil for the worktree root itself.
    public let cwd: String?
    public let env: [String: String]
    /// False runs `command` directly (resolved on the host's PATH or inside the worktree);
    /// true runs via the host's shell (`<shell> -c <command> [-- args...]`).
    public let shell: Bool

    public init(label: String, command: String, args: [String] = [], cwd: String? = nil,
                env: [String: String] = [:], shell: Bool = false) {
        self.label = label
        self.command = command
        self.args = args
        self.cwd = cwd
        self.env = env
        self.shell = shell
    }

    /// Direct execution from an argument vector (command + arguments).
    public init(label: String? = nil, argv: [String], cwd: String? = nil, env: [String: String] = [:]) {
        let cmd = argv.first ?? ""
        self.init(label: label ?? (cmd as NSString).lastPathComponent,
                  command: cmd, args: Array(argv.dropFirst()), cwd: cwd, env: env, shell: false)
    }
}

/// Result of preparing a worktree on the host.
public struct PreparedWorktree: Codable, Equatable, Sendable {
    public let worktree: Worktree
    public let path: String

    public init(worktree: Worktree, path: String) {
        self.worktree = worktree
        self.path = path
    }
}

/// A run's captured result: a commit whose parent is the snapshot it started from.
public struct RunResult: Codable, Equatable, Sendable {
    public let snapshot: CommitID
    public let result: CommitID
    /// `git bundle` holding `result` and everything missing relative to `snapshot`.
    public let bundle: Data

    public init(snapshot: CommitID, result: CommitID, bundle: Data) {
        self.snapshot = snapshot
        self.result = result
        self.bundle = bundle
    }
}

public enum ServerFailure: Error, Codable, Equatable, Sendable {
    case helloRequired
    case alreadyGreeted
    case unsupportedProtocol(version: Int)
    /// A run that does not exist or belongs to another workspace. The two are indistinguishable.
    case unknownRun(run: ProcessRunID)
    case wrongWorkspace
    /// This connection already streams the run.
    case alreadyAttached(run: ProcessRunID)
    case unsupported(kind: RunKind)
    case invalidRequest(message: String)
    /// No prepared checkout for this worktree.
    case notPrepared
    /// The worktree already has a checkout or a run; a retried request never starts a second one.
    case worktreeInUse
    /// The run has not finished, or its result could not be captured.
    case noResult(message: String)
    case git(message: String)
    /// The worktree holds changes, a review or a Keep that only a confirmed removal may delete.
    case worktreeHasWork(message: String)
    /// Another device saved agent profiles since this client last read them. Nothing was written.
    case agentProfilesChanged
}

public enum ServerMessage: Codable, Equatable, Sendable {
    case reply(id: Int, reply: Reply)
    case planCall(token: UUID, ticket: UUID, line: String)
    case event(run: ProcessRunID, sequence: Int, event: ExecutionEvent)
    /// An attached terminal's directory or foreground command changed.
    case terminal(run: ProcessRunID, state: TerminalState)

    public enum Reply: Codable, Equatable, Sendable {
        case planResult(data: Data?)
        case pending
        case unknown
        case cloneProjects(paths: [String])
        case cloneSource(source: CloneSource)
        case cloneChunk(data: Data)
        case status(owner: OwnerStatus)
        case retiring
        case hello(info: ServerInfo)
        case run(info: RunInfo)
        case runs(list: [RunInfo])
        case agentProfiles(list: [HostAgentProfile])
        case commits(list: [CommitID])
        case project(HostProject)
        case prepared(PreparedWorktree)
        case syncedFolder(SyncedFolder?)
        /// Nil when the folder isn't a repository. A detached HEAD gives its short commit.
        case branch(name: String?)
        case result(RunResult)
        case worktrees(list: [ManagedWorktreeStatus])
        /// Where a promoted worktree went.
        case worktreeChanges(WorktreeChanges)
        case promoted(path: String)
        case ok
        case failure(reason: ServerFailure)
    }
}

public enum LineCodec {
    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(value)
        data.append(0x0A)
        return data
    }

    /// Split complete lines off `buffer`, leaving any partial line behind.
    public static func takeLines(_ buffer: inout Data) -> [Data] {
        var lines: [Data] = []
        var start = buffer.startIndex
        while let newline = buffer[start...].firstIndex(of: 0x0A) {
            lines.append(buffer[start..<newline])
            start = buffer.index(after: newline)
        }
        if start > buffer.startIndex { buffer = Data(buffer[start...]) }
        return lines
    }
}

public struct CloneSource: Codable, Equatable, Sendable {
    public let path: String
    public let identity: String
    public let branch: String

    public init(path: String, identity: String, branch: String) {
        self.path = path
        self.identity = identity
        self.branch = branch
    }
}
