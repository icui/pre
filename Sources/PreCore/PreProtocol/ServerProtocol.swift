import Foundation

/// Newline-delimited JSON over the owner socket (and the bridge's standard input and output).
/// The operation set is closed: run management and Git commit exchange for this session's
/// workspace, and reading one file a person opens. The only file write is `revertFile`, which a
/// person confirms, and there is no listing.
///
/// `status`, `retire` and `stopAll` (with `OwnerStatus` and `ActivationReport`) are the bootstrap
/// subset: every release must keep their wire shape unchanged, because a new bridge uses them to
/// judge an owner from another release before anything else is negotiated.
///
/// Raise `version` with every other change to the wire or its meaning, optional fields included:
/// a client works through a busy owner from another release when the versions match.
public enum ServerProtocol {
    public static let version = 55
    public static let serverVersion = "0.5.0-dev"
    /// Largest `upload` chunk, so every line stays under the owner's 4 MB limit.
    public static let maxChunk = 1024 * 1024
    /// The most of one file a single `readFile` returns, and all a text view shows.
    public static let maxFileRead = 1024 * 1024
    /// The largest file a client downloads, in `maxFileRead` pieces, to preview it.
    public static let maxFileDownload: Int64 = 50 * 1024 * 1024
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

/// Tells whether pieces read one after another came from the same version of a file.
public struct HostFileStamp: Codable, Equatable, Sendable {
    public let size: Int64
    public let inode: UInt64
    /// Nanoseconds since 1970.
    public let modified: Int64

    public init(size: Int64, inode: UInt64, modified: Int64) {
        self.size = size
        self.inode = inode
        self.modified = modified
    }
}

/// A file a chat turn changed, as it is before a revert.
public enum HostRevertTarget: Codable, Equatable, Sendable {
    case missing
    case contents(Data)
    /// Pre won't write there; the reason is shown to the person.
    case unavailable(reason: String)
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
        /// Bootstrap, before `hello` only: end every run and chat process on this account's owner, drop
        /// their results and disconnect every other client (reply `ok`), if no work is pending and the job counts are
        /// still what the person confirmed. Otherwise nothing stops (reply `status`).
        case stopAll(confirmed: OwnerStatus)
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
        /// Check a finished transfer's `size` and import the one commit it names, with its history, into this workspace's
        /// host repository (made in `~/.pre/projects` the first time) for a worktree to be at (reply `project`). With no
        /// upload, the repository must already hold the commit.
        case importCommit(transfer: UUID, commit: CommitID, size: Int)
        /// Start a noninteractive task in a verified managed worktree. The host captures its current state as the starting revision.
        case start(worktree: Worktree, task: RemoteTaskSpec)
        /// Open the account's login shell on a terminal in one of this workspace's managed
        /// worktrees, exactly as the worktree is. It runs until it exits or is stopped, whether or
        /// not anyone is attached.
        case startTerminal(worktree: Worktree, columns: Int, rows: Int)
        /// Open the account's login shell on a terminal in an existing directory on the host
        /// (not a managed worktree; no snapshot or result capture). Empty string uses `$HOME`.
        case startDirectoryTerminal(directory: String, columns: Int, rows: Int)
        /// Run one chat turn with the agent CLI installed on the host, in a managed worktree. `turn`
        /// is an encoded `HostChatTurn`. The host resolves `account`'s profile itself, and refuses one
        /// it doesn't have or whose folder is no longer the one named. The turn goes on without a client.
        case startChat(worktree: Worktree, account: AgentAccountBinding, turn: Data)
        /// Answer or steer a running chat turn with an encoded `HostChatInput`. Refused with
        /// `staleAnswer` when nothing in that session and account is waiting for it.
        case chatInput(run: ProcessRunID, input: Data)
        /// A chat was closed: end the process that holds its agent session, if it's idle.
        case closeChat(session: String)
        /// Type into a terminal. `ok` means the host took the bytes. Never sent twice: when the
        /// reply is lost, nobody knows whether they arrived.
        case input(run: ProcessRunID, data: Data)
        case resize(run: ProcessRunID, columns: Int, rows: Int)
        /// Runs in this session's workspace.
        case runs
        /// Trusted CLI profiles configured on this execution host (`~/.pre/agent-profiles.json`).
        case agentProfiles
        /// Available models reported by the host's installed CLI for `provider` (and optional `profile`).
        case agentModels(provider: String, executable: String? = nil, profile: String? = nil)
        /// Latest 5-hour and weekly rate-limit usage reported by the host's installed CLI for `provider` (and optional `profile`).
        case agentUsage(provider: String, executable: String? = nil, profile: String? = nil)
        /// The skills `provider`'s CLI has installed on this host for `profile`, including those in
        /// the worktree of `branch`, when there is one.
        case agentSkills(provider: String, executable: String? = nil, profile: String? = nil, branch: String? = nil)
        /// Look up command-line tools on the PATH that tasks and chats use here (with `profile`'s changes) and
        /// ask each for its version. `git` is the one Pre Server uses. `rereadingShell` runs the login shell again first, for a changed PATH.
        case tools(names: [String], profile: String? = nil, rereadingShell: Bool = false)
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
        /// Stopping a finished task tells the owner its outcome was seen, so it no longer holds back
        /// an upgrade. `discardResult` says so ahead of time for a task still running.
        case stop(run: ProcessRunID, discardResult: Bool = false)
        case previewClone(path: String)
        case beginClone(source: CloneSource)
        /// The next piece of what `beginClone` or `exportBranchCommits` made, empty at the end.
        case readClone
        /// What changed between a finished chat turn's start and its end. Waits for its result to be saved.
        case chatChanges(worktree: String, run: ProcessRunID, after: WorktreeChanges.Cursor? = nil)
        /// Read a piece, from `offset`, of one regular file the account can read, anywhere on the host, because a
        /// person opened it: `/…`, `~/…`, or a path in the worktree of `branch`. Never reachable
        /// by an agent: its plan connection doesn't greet.
        case readFile(path: String, branch: String? = nil, offset: Int64 = 0)
        /// A file in a branch's worktree as it is now, for working out what reverting a chat turn's change to it does (reply `revertTarget`).
        case readForRevert(branch: String, path: String)
        /// Put a file in a branch's worktree back to `contents`, or delete it when nil, because a person confirmed it. Nothing is
        /// written unless it still holds `expected` (nil: missing). Refused with `folderHeld` while a chat turn that may edit runs there.
        case revertFile(branch: String, path: String, expected: Data?, contents: Data?)
        // One worktree for each of the client's branches, on the same branch here. Git's own list decides which folder
        // holds a branch. When Pre's record of that folder is missing or can't be read, these name it and change nothing.

        /// Every branch with a worktree here, as it is now (reply `branchWorktrees`). `measuringSize` reads every file's size,
        /// which can take a while.
        case listBranchWorktrees(measuringSize: Bool = false)
        /// Where new projects' worktrees go on this account, and every project's folder (reply `worktreePlaces`).
        case worktreePlaces
        /// Put new projects' folders in `location` from now on (reply `worktreePlaces`, or `folderUnavailable`).
        case setWorktreeLocation(String)
        /// Make this workspace a project here if it isn't one, and put its new worktrees in `folder`. Existing ones stay where they are.
        /// `initialCommit` lets other devices find it (reply `worktreePlaces`, or `folderUnavailable`).
        case setProjectFolder(folder: String, initialCommit: CommitID?)
        /// The worktree of `branch`, made at `<project folder>/<branch>` the first time (`folderUnavailable` when it can't
        /// go there). `commit` is the client's tip, already imported. One that's only behind it and has nothing uncommitted is
        /// fast-forwarded. Any other stays as it is, and the reply says how the two stand (reply `ensuredBranchWorktree`).
        case ensureBranchWorktree(branch: String, commit: CommitID, checkout: WorkspaceCheckout? = nil)
        /// Make the worktree exactly `commit`, dropping its other commits, uncommitted files and any merge in progress. Ignored
        /// files and `.pre` stay. `state` is `BranchWorktreeStatus.state` as the person saw it, and nothing happens once it
        /// differs. Refused as `commitBranch` is, and while a task runs there (reply `branchWorktree`).
        case resetBranchWorktree(branch: String, commit: CommitID, state: String)
        /// Merge an imported commit of the client's branch `source`, which can be `branch` itself, into the worktree, which must have
        /// nothing uncommitted. Conflicts stay there in a merge in progress. Refused as a reset is (reply `branchMerge`).
        case mergeIntoBranchWorktree(branch: String, commit: CommitID, source: String, author: GitIdentity)
        /// Apply an imported commit's change on top of the worktree's last commit, on the same terms (reply `branchMerge`).
        case cherryPickIntoBranchWorktree(branch: String, commit: CommitID, author: GitIdentity)
        /// Give every file there the version an imported commit has, uncommitted. `state` and refusals are as for a reset.
        case restoreBranchWorktree(branch: String, commit: CommitID, state: String)
        /// Drop a merge or cherry-pick in progress there with everything done to resolve it.
        case cancelBranchMerge(branch: String)
        /// Put the files an imported `commit` changes from its parent into the worktree, uncommitted. The parent must be the last commit
        /// there. Nothing is written when a file there has other changes. Refused as a reset is.
        case moveEditsIntoBranch(branch: String, commit: CommitID)
        /// Its uncommitted files, without contents (reply `changeList`).
        case listBranchChanges(branch: String)
        /// The contents of those, one batch per request (reply `worktreeChanges`).
        case reviewBranch(branch: String, after: WorktreeChanges.Cursor? = nil, paths: Set<String>? = nil, omitsBefore: Bool = false)
        /// Commit what `listBranchChanges` showed at `revision`, except the files in `leavingOut`, with the hooks active there, without the
        /// checking ones when `skippingHooks`. `amending` is the last commit there when it's replaced (reply `commitResult`). Refused with `folderHeld` while a chat turn that may edit runs there,
        /// and when files changed since or another branch is checked out.
        case commitBranch(branch: String, revision: CommitID, leavingOut: Set<String>, amending: CommitID?, message: String, author: GitIdentity, signingOff: Bool, skippingHooks: Bool)
        /// End the commit being made there with its hooks, if there is one. `commitBranch` then replies.
        case cancelBranchCommit(branch: String)
        /// Take the last commit, which has to be `commit`, off the branch there and keep every edit. Refused as a reset is.
        case undoBranchCommit(branch: String, commit: CommitID)
        /// Keep a commit hooks added files to, or undo it and keep every edit. Refused once `commit` isn't the last one.
        case settleBranchHookAdditions(branch: String, commit: CommitID, undoing: Bool)
        /// Bundle `commit` of a branch and its history as `refs/pre/commits/<commit>`, without what the client has in `haves`.
        /// `readClone` then returns it in pieces (reply `ok`). Also works when Pre's record of its folder is lost.
        case exportBranchCommits(branch: String, commit: CommitID, haves: [CommitID])
        /// Delete its ignored files, such as build caches, but nothing in `.pre`. Refused while it's in use.
        case cleanBranchWorktree(branch: String)
        /// Delete the worktree and its branch here. Refused while it's in use and, unless `discardingWork`, when it has anything
        /// uncommitted, saved chats or settings, or commits that none of `haves`, which the client has, contain (`worktreeHasWork`).
        case removeBranchWorktree(branch: String, haves: [CommitID], discardingWork: Bool)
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
    /// Git operations in flight (snapshot import, checkout, result capture), and clients in the
    /// middle of an upload or clone.
    public let pendingWork: Int
    /// Finished runs whose outcome no client has seen yet. The owner keeps output and exit status
    /// only in memory, so retiring would lose them.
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

    /// `stopAll` can clear the way for another release, once the person confirms. Not while
    /// work is pending: a transfer would be cut off, and a finished task still being captured is in
    /// neither count yet.
    public var canStopAll: Bool { isBusy && pendingWork == 0 }
}

/// The first line `pre-server bridge` (and `mcp`) writes, before any `ServerMessage`. Frozen
/// bootstrap shape. Only `ready` is followed by the protocol stream; the others end the session.
public enum ActivationReport: Codable, Equatable, Sendable {
    /// Connected to an owner that speaks the bridge's protocol version.
    case ready(owner: OwnerStatus)
    /// An owner with another protocol version is working; it was left running.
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
    /// A chat turn's questions that wait for an answer, each an encoded `AgentUserInputRequest`.
    public let questions: [Data]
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
                cursor: Int = 0, gap: Bool = false, approvals: [RunApproval] = [], questions: [Data] = [], terminal: TerminalState? = nil,
                worktreePath: String? = nil, startSnapshot: CommitID? = nil) {
        self.terminal = terminal
        self.worktreePath = worktreePath
        self.startSnapshot = startSnapshot
        self.approvals = approvals
        self.questions = questions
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
    /// No such worktree on this host.
    case notPrepared
    /// Something is removing the worktree.
    case worktreeInUse
    case git(message: String)
    /// The worktree holds work that only a confirmed removal may delete.
    case worktreeHasWork(message: String)
    /// Worktrees can't be where they were meant to go. Nothing was made.
    case folderUnavailable(message: String)
    /// An agent is editing the folder, so it can't be updated or committed until its turn ends.
    case folderHeld
    /// The approval, question or turn this answers is over, or belongs to another session or account.
    case staleAnswer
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
        case cloneSource(source: CloneSource)
        case cloneChunk(data: Data)
        case status(owner: OwnerStatus)
        case retiring
        case hello(info: ServerInfo)
        case run(info: RunInfo)
        case runs(list: [RunInfo])
        case agentProfiles(list: [HostAgentProfile])
        case agentModels(data: Data?)
        case agentUsage(data: Data?, configFolder: String?)
        /// Encoded `[HostSkill]`, or nil when the CLI couldn't say.
        case agentSkills(data: Data?)
        case tools(HostToolReport)
        case commits(list: [CommitID])
        case project(HostProject)
        case commitResult(HostCommitResult)
        case branchWorktrees(list: [BranchWorktreeStatus])
        case branchWorktree(BranchWorktreeStatus)
        case worktreePlaces(HostWorktreePlaces)
        case ensuredBranchWorktree(EnsuredBranchWorktree)
        case branchMerge(BranchMergeResult)
        case worktreeChanges(WorktreeChanges)
        case changeList(HostChangeList)
        /// Up to `ServerProtocol.maxFileRead` bytes. `isTruncated` when the file has more after them.
        case file(data: Data, isTruncated: Bool, stamp: HostFileStamp)
        case revertTarget(HostRevertTarget)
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
