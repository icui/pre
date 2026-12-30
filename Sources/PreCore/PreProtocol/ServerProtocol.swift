import Foundation

/// Newline-delimited JSON over the owner socket (and the bridge's standard input and output).
/// The operation set is closed: run management and Git snapshot exchange for this session's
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
    public static let version = 48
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
        /// Check a finished transfer's `size`, import its objects into this workspace's host
        /// repository (made in `~/.pre/projects` the first time) and keep the baseline
        /// under a private ref. The bundle must name `refs/pre/snapshots/<snapshot>`. With no
        /// upload, the repository must already hold the baseline's commits. `folder` is where the person
        /// put the synced folder (`folderUnavailable` when it can't go there); worktrees go beside it.
        case importSnapshot(transfer: UUID, baseline: GitBaseline, size: Int, folder: String)
        /// Whether this workspace's synced folder can be `path` (`/…` or `~/…`), or with `moving`,
        /// whether the one it has can go there. Makes nothing.
        case checkFolder(path: String, moving: Bool = false)
        /// This workspace's synced folder as it is, or nil before its first sync.
        case syncedFolder(host: Identity<ExecutionHost>)
        /// Bring the workspace's synced folder to an imported baseline, making it the first time and
        /// afterwards writing only files that differ, also while shells and tasks use it. Ignored
        /// files stay. Files changed on the host are kept and reported, unless `replacing` names
        /// exactly those versions. Nothing is written after a commit or branch switch there, or
        /// when HEAD or `branch` (the client's) changed while a file differs on both sides. Commits made there
        /// that follow the client's are named in `HostChanges.commits`, and once the client's history has
        /// them they count as synced. Refused
        /// with `folderHeld` while a chat turn that may edit runs there.
        case syncFolder(host: Identity<ExecutionHost>, snapshot: CommitID, branch: String?, replacing: HostReplacement)
        /// Move the workspace's synced folder to `folder` on the same disk, with everything in it.
        /// Refused while anything uses it (reply `syncedFolder`).
        case moveSyncedFolder(host: Identity<ExecutionHost>, folder: String)
        /// Make files the client also has the host's own changes. `files` names the version both sides
        /// have, as `HostFile.version` does. The version last agreed on becomes the last commit's, so
        /// the client can go back to that without the next sync undoing the change here. Writes no
        /// files, and changes nothing unless every file matches and could be retrieved again.
        /// Refused with `folderHeld` as `syncFolder` is (reply `syncedFolder`).
        case keepOnHost(host: Identity<ExecutionHost>, files: [String: String])
        /// Check a finished transfer's `size` and import the one commit it names, with its history, for a
        /// worktree to start from. Makes the repository as `importSnapshot` does and keeps `folder` as
        /// the synced folder's place, but makes nothing there (reply `project`). `ensureBranchWorktree` needs no `folder`.
        case importCommit(transfer: UUID, commit: CommitID, size: Int, folder: String?)
        /// Make a worktree at an imported commit on the first of `names` that's free here, in an idle
        /// folder when there is one. `baseBranch` is the client's branch it starts from (reply `hostWorktree`).
        case createWorktree(host: Identity<ExecutionHost>, commit: CommitID, names: [String], baseBranch: String)
        /// Commit everything `listChanges` showed at `revision`. Refused with `folderHeld` while a chat turn
        /// that may edit runs there, and when files changed since or another branch is checked out. Runs the hooks
        /// active there, without the checking ones when `skippingHooks` (reply `commitResult`).
        case commitWorktree(worktree: String, revision: CommitID, message: String, author: GitIdentity, skippingHooks: Bool)
        /// What to ask before committing everything `listChanges` showed at `revision` in the synced folder (reply `syncedCommitCheck`).
        /// `paths` are the client's uncommitted and unsaved files, sent when the list was cut off.
        case checkSyncedCommit(revision: CommitID, paths: Set<String>?)
        /// Commit what `listChanges` showed at `revision` in the synced folder, except `leavingOut`, on top of the client's
        /// commit. Files only the client edited are left out too. Refused as `commitWorktree` is, and while the client has
        /// staged changes. Until the client has the commit, `syncFolder` writes nothing and names it (reply `commitResult`).
        case commitSyncedFolder(revision: CommitID, leavingOut: [String], message: String, author: GitIdentity, signingOff: Bool, skippingHooks: Bool)
        /// Take back the commit `commitSyncedFolder` made, which must still be the latest, and keep every edit.
        case undoSyncedCommit(commit: CommitID)
        /// End the commit being made in a worktree with its hooks, if there is one. `commitWorktree` then replies.
        case cancelCommit(worktree: String)
        /// Keep a commit hooks added files to, or undo it and keep every edit. Refused once `commit` isn't the last one.
        case settleHookAdditions(worktree: String, commit: CommitID, undoing: Bool)
        /// Bundle `commit`, on the branch the worktree was made with or made in the synced folder (by Pre or not), and its history as
        /// `refs/pre/commits/<commit>`, without what the client has in `haves`. Refused once another branch or none
        /// is checked out there. `readClone` then returns it in pieces (reply `ok`).
        case exportCommits(worktree: String, commit: CommitID, haves: [CommitID])
        /// Whether the worktree's latest commit merges cleanly with `target`, an imported commit of the client's branch
        /// it started from. Changes no file or branch. Refused with `folderHeld` while a chat turn that may edit runs
        /// there, and while a task runs or another branch is checked out (reply `mergeCheck`).
        case checkMerge(worktree: String, target: CommitID)
        /// Merge `target` into the worktree, which must have nothing uncommitted. Conflicts stay there in a merge in
        /// progress. Refused as `checkMerge` is (reply `mergeCheck`).
        /// For a split branch, `reconnecting` is the expected host tip and target is the device tip.
        case mergeBase(worktree: String, target: CommitID, author: GitIdentity, reconnecting: CommitID?)
        /// Drop a merge in progress there with everything done to resolve it.
        case cancelMerge(worktree: String)
        /// Delete a worktree's ignored files, such as build caches, but nothing in `.pre`. Refused while it's in use.
        case cleanWorktree(worktree: String)
        /// Delete this workspace's idle worktree folders.
        case removeIdleFolders
        /// Start a noninteractive task in a verified managed worktree. Unless it was just synced,
        /// the host captures its current state as the starting revision.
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
        /// `worktree`, or in this workspace's synced folder without one.
        case agentSkills(provider: String, executable: String? = nil, profile: String? = nil, worktree: String? = nil)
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
        /// The next piece of what `beginClone` or `exportCommits` made, empty at the end.
        case readClone
        /// This workspace's managed worktrees, with the runs that used each and what holds it.
        case worktrees
        /// Its text changes since the last sync, or those a run left, one batch per request.
        case reviewWorktree(worktree: String, run: ProcessRunID?, after: WorktreeChanges.Cursor? = nil,
                            paths: Set<String>? = nil, omitsBefore: Bool = false)
        /// The files a retained worktree changed since its baseline, without contents.
        case listChanges(worktree: String)
        /// What changed between a finished chat turn's start and its end. Waits for its result to be saved.
        case chatChanges(worktree: String, run: ProcessRunID, after: WorktreeChanges.Cursor? = nil)
        /// Read a piece, from `offset`, of one regular file the account can read, anywhere on the host, because a
        /// person opened it: `/…`, `~/…`, or a path in `worktree`, or in this workspace's synced folder without one. Never reachable
        /// by an agent: its plan connection doesn't greet.
        case readFile(path: String, worktree: String? = nil, offset: Int64 = 0)
        /// A file in a worktree as it is now, for working out what reverting a chat turn's change to it does (reply `revertTarget`).
        case readForRevert(worktree: String, path: String)
        /// Put a file in a worktree back to `contents`, or delete it when nil, because a person confirmed it. Nothing is
        /// written unless it still holds `expected` (nil: missing). Refused with `folderHeld` while a chat turn that may edit runs there.
        case revertFile(worktree: String, path: String, expected: Data?, contents: Data?)
        /// Delete a worktree and its files. Refused while it's in use and, unless
        /// `discardingChanges`, when it holds anything worth keeping (`worktreeHasWork`). One made with a
        /// branch loses that too, and its folder is kept idle with its other ignored files while
        /// fewer than two are.
        case removeWorktree(worktree: String, discardingChanges: Bool)

        // One worktree for each of the client's branches, on the same branch here. Git's own list decides which folder
        // holds a branch. When Pre's record of that folder is missing or can't be read, these name it and change nothing.

        /// Every branch with a worktree here, as it is now (reply `branchWorktrees`). `measuringSize` reads every file's size,
        /// which can take a while.
        case listBranchWorktrees(measuringSize: Bool = false)
        /// The worktree of `branch`, made at `<root>/<project>-worktrees/<branch>` the first time (`folderUnavailable` when it can't
        /// go there). `commit` is the client's tip, already imported. One that's only behind it and has nothing uncommitted is
        /// fast-forwarded. Any other stays as it is, and the reply says how the two stand (reply `ensuredBranchWorktree`).
        case ensureBranchWorktree(branch: String, commit: CommitID, root: String, project: String)
        /// Make the worktree exactly `commit`, dropping its other commits, uncommitted files and any merge in progress. Ignored
        /// files and `.pre` stay. `state` is `BranchWorktreeStatus.state` as the person saw it, and nothing happens once it
        /// differs. Refused as `commitBranch` is, and while a task runs there (reply `branchWorktree`).
        case resetBranchWorktree(branch: String, commit: CommitID, state: String)
        /// Merge an imported commit of the client's branch `source`, which can be `branch` itself, into the worktree, which must have
        /// nothing uncommitted. Conflicts stay there in a merge in progress. Refused as a reset is (reply `branchMerge`).
        case mergeIntoBranchWorktree(branch: String, commit: CommitID, source: String, author: GitIdentity)
        /// Drop a merge in progress there with everything done to resolve it.
        case cancelBranchMerge(branch: String)
        /// Its uncommitted files, without contents (reply `changeList`).
        case listBranchChanges(branch: String)
        /// The contents of those, one batch per request (reply `worktreeChanges`).
        case reviewBranch(branch: String, after: WorktreeChanges.Cursor? = nil, paths: Set<String>? = nil, omitsBefore: Bool = false)
        /// Commit everything `listBranchChanges` showed at `revision`, as `commitWorktree` does (reply `commitResult`).
        case commitBranch(branch: String, revision: CommitID, message: String, author: GitIdentity, signingOff: Bool, skippingHooks: Bool)
        /// End the commit being made there with its hooks, if there is one. `commitBranch` then replies.
        case cancelBranchCommit(branch: String)
        /// Keep a commit hooks added files to, or undo it and keep every edit. Refused once `commit` isn't the last one.
        case settleBranchHookAdditions(branch: String, commit: CommitID, undoing: Bool)
        /// Bundle `commit` of a branch as `exportCommits` does. Also works when Pre's record of its folder is lost.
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
    /// The worktree already has a checkout or a run; a retried request never starts a second one.
    case worktreeInUse
    case git(message: String)
    /// The worktree holds changes or a review that only a confirmed removal may delete.
    case worktreeHasWork(message: String)
    /// The synced folder can't be where it was meant to go. Nothing was made.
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
        case folderCheck(HostFolderCheck)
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
        case commits(list: [CommitID])
        case project(HostProject)
        case syncedFolder(SyncedFolder?)
        case hostWorktree(HostWorktree)
        case mergeCheck(HostMergeCheck)
        case commitResult(HostCommitResult)
        case syncedCommitCheck(SyncedCommitCheck)
        case worktrees(list: [ManagedWorktreeStatus])
        case branchWorktrees(list: [BranchWorktreeStatus])
        case branchWorktree(BranchWorktreeStatus)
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
