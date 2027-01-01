import Combine
import EditorCore
import Foundation
import PreCore
import PreHostClient
import Synchronization

/// A branch's worktree on a host.
public struct HostBranchPlace: Hashable, Sendable {
    public let host: UUID
    public let branch: String

    public init(host: UUID, branch: String) {
        self.host = host
        self.branch = branch
    }
}

extension ChatPlace {
    /// Its branch's worktree on a host.
    public var hostBranch: HostBranchPlace? {
        guard let id = host.hostID, let branch else { return nil }
        return HostBranchPlace(host: id, branch: branch)
    }
}

/// What work on hosts reads from its window, and how it changes the checkout here.
@MainActor
public struct HostBranchContext {
    public typealias CheckoutChange = @MainActor (_ write: @escaping @Sendable (any GitService) async throws -> Void) async throws -> Void

    public let root: URL
    let service: any GitService
    /// The repository's default branch, when it's known.
    let defaultBranch: String?
    /// The base named in the current branch menu.
    let mergeBaseBranch: String?
    /// The host chosen for this workspace, where its commits are made. Nil when that's this device.
    let gitHost: UUID?
    /// What drafts commit messages for a host's files, if anything does.
    let drafting: HostCommitDrafting?
    /// Files with unsaved edits, by repository-relative path.
    let drafts: () -> Set<String>
    /// Runs a write that moves a branch or files here, and then shows the result.
    let changeCheckout: CheckoutChange
    /// Whether work on this device uses the checkout.
    let isBusy: () -> Bool
    /// Another checkout on this device that has the branch, if any.
    let holder: (_ branch: String) -> HostBranchContext?

    public init(root: URL, service: any GitService, defaultBranch: String? = nil, mergeBaseBranch: String? = nil, gitHost: UUID? = nil, drafting: HostCommitDrafting? = nil, drafts: @escaping () -> Set<String> = { [] },
                isBusy: @escaping () -> Bool = { false }, holder: @escaping (_ branch: String) -> HostBranchContext? = { _ in nil }, changeCheckout: CheckoutChange? = nil) {
        self.root = root
        self.service = service
        self.defaultBranch = defaultBranch
        self.mergeBaseBranch = mergeBaseBranch
        self.gitHost = gitHost
        self.drafting = drafting
        self.drafts = drafts
        self.isBusy = isBusy
        self.holder = holder
        self.changeCheckout = changeCheckout ?? { try await $0(service) }
    }

    /// The branch checked out here, or nil when there's none.
    func branch() async throws -> String? {
        let branch = try await service.status().branch
        return branch.isEmpty || branch == "(detached)" ? nil : branch
    }
}

/// A question a run or commit can't go on without, answered in `HostBranchReviewSheet`.
@MainActor
public final class HostBranchReview: ObservableObject, Identifiable {
    public enum Answer: Equatable, Sendable {
        case approve
        case undoCommit, keepCommit
        case commitOnHost, runAsItIs
        case commitAndRun, moveAndRun, runCommitted
        case mergeHostIntoLocal, mergeLocalIntoHost, resetHost
    }

    public enum Kind {
        /// First use of a host: this project's commits go there, in worktrees under a folder.
        case approve(GitTransfer.CommitPreview)
        case hookAdditions(HookAdditions)
        /// New commits here can't go to the host. `changes` are its uncommitted files, when those are in the way.
        case localCommits([String], hold: EnsuredBranchWorktree.Hold, changes: HostChangeList?)
        /// `canMergeHere` is false while another branch is checked out here.
        /// `mergesHere` is false when commits are made on that host.
        case diverged(HostBranchStanding, isHostClean: Bool, canMergeHere: Bool, mergesHere: Bool)
        /// Uncommitted files here. `problem` says why they can't be committed now.
        /// `moves` when commits are made on that host, so the files go there instead.
        case localEdits([GitChange], problem: String?, moves: Bool)
    }

    public let kind: Kind
    public let branch: String
    public let host: String
    /// The task, chat or terminal waiting for the answer.
    public let work: HostBranchSync.Work
    /// The project folder for worktrees, for `approve`.
    @Published public var folder = ""
    /// For `approve`: a project already on the host, or nil for one of its own.
    @Published public var project: Identity<Workspace>? { didSet { if project != oldValue { folder = options?.folder(of: project) ?? folder } } }
    public internal(set) var options: HostProjectOptions?
 var projectName: String?
    /// A project other devices use keeps its folder here, unless the host can't use it.
    var isFolderFixed: Bool { project != nil && problem == nil }
    @Published public var message = ""
    @Published public var signsOff = false
    @Published public var skipsHooks = false
    /// Why the last answer couldn't be carried out, with what Git or a hook printed.
    public internal(set) var problem: String?
    public internal(set) var output: String?
    /// Commits here are signed, and ones made on a host aren't.
    public internal(set) var signsHere = false
    private var answer: ((Answer?) -> Void)?

    init(_ kind: Kind, branch: String, host: String, work: HostBranchSync.Work, answer: @escaping (Answer?) -> Void) {
        self.kind = kind
        self.branch = branch
        self.host = host
        self.work = work
        self.answer = answer
    }

    /// The answers offered, the preferred one first.
    public var offers: [Answer] {
        switch kind {
        case .approve: [.approve]
        case .hookAdditions: [.undoCommit, .keepCommit]
        case .localCommits(_, _, let changes): changes == nil ? [.runAsItIs] : [.commitOnHost, .runAsItIs]
        case .diverged(_, _, _, let mergesHere): (mergesHere ? [.mergeHostIntoLocal] : []) + [.mergeLocalIntoHost, .resetHost]
        case .localEdits(_, let problem, let moves): problem == nil ? [moves ? .moveAndRun : .commitAndRun, .runCommitted] : [.runCommitted]
        }
    }

    public func canChoose(_ answer: Answer) -> Bool {
        switch (answer, kind) {
        case (.approve, _): ExecutionHostList.folder(folder) != nil
        case (.commitOnHost, _), (.commitAndRun, _): !GitCommit.isBlank(message)
        case (.mergeLocalIntoHost, .diverged(_, let isHostClean, _, _)): isHostClean
        case (.mergeHostIntoLocal, .diverged(_, _, let canMergeHere, _)): canMergeHere
        default: true
        }
    }

    /// Once: leaving the sheet any other way declines.
    public func finish(_ answer: Answer?) {
        self.answer?(answer)
        self.answer = nil
    }
}

/// Something to agree to before a host or this device loses or changes something.
@MainActor
public final class HostBranchQuestion: Identifiable {
    public enum Answer: Equatable, Sendable { case declined, accepted, alternative }

    public let title: String
    public let message: String
    public let button: String
    public let isDestructive: Bool
    /// Another way to go on.
    public let alternative: String?
    public let isAlternativeDestructive: Bool
    public let cancel: String
    private var answer: ((Answer) -> Void)?

    init(title: String, message: String, button: String, isDestructive: Bool, alternative: String?, isAlternativeDestructive: Bool, cancel: String,
         answer: @escaping (Answer) -> Void) {
        self.title = title
        self.message = message
        self.button = button
        self.isDestructive = isDestructive
        self.alternative = alternative
        self.isAlternativeDestructive = isAlternativeDestructive
        self.cancel = cancel
        self.answer = answer
    }

    /// Once: closing it any other way declines.
    public func finish(_ answer: Answer) {
        self.answer?(answer)
        self.answer = nil
    }
}

/// Runs this window's work on hosts in the one worktree each local branch has there (Mac and iPad). Only commits move, and how both
/// sides stand is worked out from Git each time.
@MainActor
public final class HostBranchSync: ObservableObject {
    /// What waits for a worktree, by its name.
    public enum Work: Equatable, Sendable {
        case task(String)
        case chat(String)
        case terminal
        /// Of this branch into the one checked out here.
        case merge(String)
        /// Of uncommitted files there.
        case move
        /// To the branch's commits or files there, such as a cherry-pick.
        case change

        var verb: String {
            switch self {
            case .task: "Run"
            case .chat: "Send"
            case .terminal: "Open"
            case .merge: "Merge"
            case .move: "Move"
            case .change: "Continue"
            }
        }
    }

    /// A worktree ready to use, over a connection the caller now owns.
    public struct Ready: Sendable {
        public let connection: HostConnection
        public let worktree: Worktree
        public let path: String
        public let branch: String
        public let root: URL
        /// The commit it's at, and its files that differ from that.
        public let commit: CommitID?
        public let hostFiles: [String]
        /// What isn't in it, in words.
        public let notice: String?
    }

    public enum Resolution: Sendable { case mergeHostIntoLocal, mergeLocalIntoHost, resetHost }

    struct Key: Hashable {
        let root: URL
        let host: UUID
    }

    @Published public internal(set) var review: HostBranchReview?
    @Published public internal(set) var question: HostBranchQuestion?
    /// Something that went wrong or that's good to know.
    @Published public var notice: (title: String, message: String)?
    /// Manage Host Worktrees, while it's open.
    @Published public var management: HostWorktreeManagement?
    /// What's happening now, by host.
    @Published public internal(set) var activity: [UUID: String] = [:]
    // Preparing a run can populate just one worktree before the first complete listing.
    @Published private var listedHosts: Set<Key> = []
    @Published private(set) var worktrees: [Key: [BranchWorktreeStatus]] = [:]
    /// By branch, as chats and merges compare others than the one checked out here.
    @Published private(set) var standings: [Key: [String: HostBranchStanding]] = [:]
    @Published private(set) var problems: [Key: String] = [:]
    /// Disk space all worktrees took when it was last measured.
    @Published var sizes: [Key: Int64] = [:]
    @Published private(set) var committing: Set<HostBranchPlace> = []
    /// The branch of the chat Changes was opened from. It has its section there even while another one is checked out here.
    @Published public var shown: HostBranchPlace?
    /// Runs finished on each host while this window watched.
    @Published var workEnded: [UUID: Int] = [:]
    /// Opens a new chat in a place with this written in it, and sends nothing.
    public var openChat: ((HostBranchPlace, String) -> Void)?
    /// Everything uncommitted in a worktree was just committed there, and the commit stays.
    public var onCommit: ((HostBranchPlace) -> Void)?

    let hosts: HostsModel
    let git: HostGit
    private let projectsURL: URL
    public var workspaceID: UUID?
    /// Names the project where its checkout’s folder is named by ID.
    public var projectName: String?

    private func bindingKey(_ workspace: UUID, _ host: UUID, _ project: Identity<Workspace>) -> String {
        "workspaceCheckout.\(workspace).\(host).\(project.value)"
    }

    func boundCheckout(_ workspace: UUID, root: URL, host: ExecutionHostProfile) throws -> WorkspaceCheckout? {
        let key = bindingKey(workspace, host.id, try project(root, host))
        return try UserDefaults.standard.data(forKey: key).map { try JSONDecoder().decode(WorkspaceCheckout.self, from: $0) }
    }

    func ensureWorkspace(_ branch: String, at commit: CommitID, root: URL, host: ExecutionHostProfile,
                         over connection: HostConnection) async throws -> EnsuredBranchWorktree {
        guard let workspaceID, try await git.transfers.checkout(root).branch == branch else {
            return try await connection.ensureBranchWorktree(branch, at: commit)
        }
        let key = bindingKey(workspaceID, host.id, try project(root, host))
        let binding = try boundCheckout(workspaceID, root: root, host: host)
        let result = try await connection.ensureBranchWorktree(branch, at: commit, checkout: binding)
        if let id = result.status.worktree {
            releaseCheckout(id, host: host.id, project: try project(root, host))
            UserDefaults.standard.set(try JSONEncoder().encode(WorkspaceCheckout(id: id, branch: branch)), forKey: key)
        }
        return result
    }

    /// A worktree belongs to one workspace. Another that had it, and has left its branch since, gets its own on its next run
    /// instead of moving this one away.
    private func releaseCheckout(_ id: Identity<Worktree>, host: UUID, project: Identity<Workspace>) {
        let defaults = UserDefaults.standard
        for (key, value) in defaults.dictionaryRepresentation()
        where key.hasPrefix("workspaceCheckout.") && key.hasSuffix(".\(host).\(project.value)") {
            guard let data = value as? Data, let bound = try? JSONDecoder().decode(WorkspaceCheckout.self, from: data), bound.id == id else { continue }
            defaults.removeObject(forKey: key)
        }
    }

    /// One at a time, as each may ask something.
    private var last: Task<Void, Never>?
    var lastAnswer = ContinuousClock.now - .seconds(1)

    /// `projects` keeps which hosts were approved.
    public init(hosts: HostsModel, git: HostGit, projects: URL = HostProjectIDs.defaultURL()) {
        self.hosts = hosts
        self.git = git
        projectsURL = projects
    }

    // MARK: What there is

    /// Every worktree on `host` as last listed.
    public func worktrees(root: URL, host: UUID) -> [BranchWorktreeStatus] { worktrees[Key(root: root, host: host)] ?? [] }
    public func status(of branch: String, root: URL, host: UUID) -> BranchWorktreeStatus? { worktrees(root: root, host: host).first { $0.branch == branch } }

    /// How a branch here stands with `host`, as of the last look.
    public func standing(of branch: String, root: URL, host: UUID) -> HostBranchStanding? {
        standings[Key(root: root, host: host)]?[branch]
    }

    public func problem(root: URL, host: UUID) -> String? { problems[Key(root: root, host: host)] }
    public func isCommitting(_ branch: String, on host: UUID) -> Bool { committing.contains(HostBranchPlace(host: host, branch: branch)) }

    /// Use the device comparison unless a worktree could contribute commits of its own.
    public func mergeHostStatus(in repo: GitWorkspace, on host: UUID) -> GitMergeHostStatus {
        let key = Key(root: repo.root, host: host)
        guard problems[key] == nil, let current = repo.checkedOutBranch else { return .init(mayHaveNewCommits: true) }
        let tree = status(of: current, root: repo.root, host: host)
        let hasChanges = (tree?.changedFiles ?? 0) > 0 || (tree?.stagedOnly ?? 0) > 0
        guard listedHosts.contains(key), let base = repo.baseRelation?.base else {
            return .init(mayHaveNewCommits: true, hasUncommittedChanges: hasChanges)
        }
        let mayHaveNewCommits = [current, base].contains { branch in
            guard let tree = status(of: branch, root: repo.root, host: host) else { return false }
            guard let head = tree.head else { return true }
            if head.value == repo.status.oid { return false }
            guard let known = standing(of: branch, root: repo.root, host: host), known.host == head else { return true }
            return known.relation == .remoteAhead || known.relation == .diverged
        }
        return .init(mayHaveNewCommits: mayHaveNewCommits, hasUncommittedChanges: hasChanges)
    }

    public var branchComparisonChanges: AnyPublisher<Void, Never> {
        $worktrees.combineLatest($standings, $listedHosts, $problems)
            .removeDuplicates { $0 == $1 }
            .map { _ in () }
            .eraseToAnyPublisher()
    }

    /// Uncommitted files on all hosts of the branch checked out here, as far as it's known.
    public func changeCount(for git: Published<GitWorkspace?>.Publisher) -> AnyPublisher<Int, Never> {
        git.combineLatest($worktrees, hosts.$list)
            .map { (git: GitWorkspace?, worktrees: [Key: [BranchWorktreeStatus]], list: ExecutionHostList) -> Int in
                guard let root = git?.root, let branch = git?.checkedOutBranch else { return 0 }
                return list.hosts.reduce(0) { total, host in
                    total + (worktrees[Key(root: root, host: host.id)]?.first { $0.branch == branch }?.changedFiles ?? 0)
                }
            }
            .removeDuplicates()
            .eraseToAnyPublisher()
    }

    /// Whether `path` here is the same file as in its branch's worktree on a host, so a link to that one can open this one.
    /// Certain only for what was last read there, so a file a running agent edited has to be ruled out before.
    public func isSameHere(_ path: String, in place: HostBranchPlace, _ context: HostBranchContext) async -> Bool {
        let root = context.root
        guard let status = status(of: place.branch, root: root, host: place.host), status.problem == nil, status.operation == nil, status.stagedOnly == 0,
              // With edits there, only a new list could tell which files they're in.
              status.changedFiles == 0,
              let standing = standing(of: place.branch, root: root, host: place.host), standing.relation == .equal, standing.host == status.head, !context.drafts().contains(path),
              FileManager.default.fileExists(atPath: root.appending(path: path).path),
              let here = try? await context.service.status(), here.branch == place.branch, here.oid == standing.local.value,
              !here.changes.contains(where: { $0.path == path || path.hasPrefix($0.path + "/") }),
              // No commit has an ignored file, so both could differ.
              let ignored = try? await git.ignored([path], root) else { return false }
        return ignored.isEmpty
    }

    /// Other branches with uncommitted edits on `host`.
    func otherEditedBranches(besides branch: String, root: URL, host: UUID) -> [BranchWorktreeStatus] {
        worktrees(root: root, host: host).filter { $0.branch != branch && $0.problem == nil && !$0.isClean }
    }

    /// The hosts this project's commits may go to.
    public func approvedHosts(root: URL) throws -> [ExecutionHostProfile] {
        let projects = try HostProjectIDs.load(from: projectsURL)
        return hosts.list.hosts.filter { projects.project(for: root, on: $0.id) != nil }
    }

    /// Its worktree was deleted.
    func forget(_ branch: String, _ root: URL, _ host: UUID) {
        if let workspaceID, let profile = hosts.list.hosts.first(where: { $0.id == host }),
           let binding = try? boundCheckout(workspaceID, root: root, host: profile), binding.branch == branch,
           let project = try? project(root, profile) {
            UserDefaults.standard.removeObject(forKey: bindingKey(workspaceID, host, project))
        }
        let key = Key(root: root, host: host)
        worktrees[key]?.removeAll { $0.branch == branch }
        standings[key]?[branch] = nil
    }

    // MARK: Asking and telling

    /// The person said no, or was already told why it stopped.
    public static func isDeclined(_ error: any Error) -> Bool { error is CancellationError }

    /// Runs `body` after everything before it.
    func inTurn<T: Sendable>(_ body: @escaping () async throws -> T) async throws -> T {
        let previous = last
        let work = Task { () async throws -> T in
            await previous?.value
            return try await body()
        }
        last = Task { _ = await work.result }
        return try await work.value
    }

    /// The sheet, alert or menu this came from may still be closing, and one shown then is lost.
    private func afterAnswer() async {
        let wait = .milliseconds(600) - (ContinuousClock.now - lastAnswer)
        if wait > .zero { try? await Task.sleep(for: wait) }
    }

    func refused(_ message: String) -> GitSnapshot.Failure { .refused(message) }

    func tell(_ title: String, _ message: String) async {
        await afterAnswer()
        notice = (title, message)
    }

    private func ask(_ kind: HostBranchReview.Kind, _ branch: String, _ host: ExecutionHostProfile, _ work: Work, wanted: () -> Bool,
                     prepare: (HostBranchReview) -> Void = { _ in }) async throws -> (HostBranchReview, HostBranchReview.Answer) {
        await afterAnswer()
        guard wanted() else { throw CancellationError() }
        activity[host.id] = nil
        var shown: HostBranchReview!
        let answer: HostBranchReview.Answer? = await withCheckedContinuation { continuation in
            shown = HostBranchReview(kind, branch: branch, host: host.name, work: work) { continuation.resume(returning: $0) }
            prepare(shown)
            review = shown
        }
        lastAnswer = .now
        review = nil
        guard let answer else { throw CancellationError() }
        return (shown, answer)
    }

    func ask(_ title: String, _ message: String, button: String, isDestructive: Bool = false, alternative: String? = nil,
             isAlternativeDestructive: Bool = false, cancel: String = "Cancel") async -> HostBranchQuestion.Answer {
        await afterAnswer()
        let answer = await withCheckedContinuation { continuation in
            question = HostBranchQuestion(title: title, message: message, button: button, isDestructive: isDestructive, alternative: alternative,
                                          isAlternativeDestructive: isAlternativeDestructive, cancel: cancel) { continuation.resume(returning: $0) }
        }
        lastAnswer = .now
        question = nil
        return answer
    }

    /// Runs what a button asked for, after everything before it, and says what went wrong. True when it was carried out.
    @discardableResult
    func act(_ failure: String, on host: ExecutionHostProfile, _ body: @escaping () async throws -> Void) async -> Bool {
        lastAnswer = .now
        do {
            try await inTurn {
                defer { self.activity[host.id] = nil }
                try await body()
            }
            return true
        } catch {
            if !Self.isDeclined(error) { await tell(failure, error.localizedDescription) }
            return false
        }
    }

    // MARK: The host

    /// The project `root` was approved for on `host`.
    func project(_ root: URL, _ host: ExecutionHostProfile) throws -> Identity<Workspace> {
        guard let project = try HostProjectIDs.load(from: projectsURL).project(for: root, on: host.id) else { throw refused("This project isn’t approved for \(host.name) yet. Run something there first.") }
        return project
    }

    func connected<T>(_ root: URL, _ host: ExecutionHostProfile, _ doing: String? = nil, _ body: (HostConnection) async throws -> T) async throws -> T {
        if let doing { activity[host.id] = doing }
        let connection = try await open(project(root, host), host)
        defer { connection.close() }
        do { return try await body(connection) } catch HostConnectionError.failure(.folderHeld) {
            throw refused("An agent is editing files there. Try again when it’s done.")
        }
    }

    private func open(_ project: Identity<Workspace>, _ host: ExecutionHostProfile) async throws -> HostConnection {
        try await hosts.backend.open(host, workspace: project) { [weak self] stage in
            guard let self, activity[host.id] != nil else { return }
            switch stage {
            case .connecting: break
            case .installing(let artifact): activity[host.id] = "Installing Pre Server for \(artifact.platform)…"
            case .starting: activity[host.id] = "Starting Pre Server…"
            }
        }
    }

    @discardableResult
    func list(_ root: URL, _ host: ExecutionHostProfile, over connection: HostConnection, measuringSize: Bool = false) async throws -> [BranchWorktreeStatus] {
        let list = try await connection.branchWorktrees(measuringSize: measuringSize), key = Key(root: root, host: host.id)
        if worktrees[key] != list { worktrees[key] = list }
        listedHosts.insert(key)
        if measuringSize { sizes[key] = list.reduce(0) { $0 + ($1.size ?? 0) } }
        problems[key] = nil
        return list
    }

    private func note(_ status: BranchWorktreeStatus, _ root: URL, _ host: UUID) {
        let key = Key(root: root, host: host)
        var list = (worktrees[key] ?? []).filter { $0.branch != status.branch }
        list.append(status)
        worktrees[key] = list.sorted { $0.branch < $1.branch }
    }

    func send(_ commit: CommitID, _ root: URL, over connection: HostConnection, wanted: () -> Bool = { true }) async throws {
        _ = try await connection.send(commit: commit, check: { if !wanted() { throw CancellationError() } }) { [git] haves in
            try await git.transfers.bundle(commit, haves, root)
        }
    }

    func tip(_ branch: String, _ root: URL) async throws -> CommitID {
        guard let tip = try await git.transfers.tip(branch, root) else { throw BranchTransferGit.missing(branch) }
        return tip
    }

    /// Get a commit of the host's branch into this repository. No branch or file here changes.
    func receive(_ commit: CommitID, of branch: String, _ root: URL, _ host: UUID, over connection: HostConnection) async throws {
        let known = try await git.transfers.known(commit, root)
        guard !known.isHere else { return try await git.transfers.receive(nil, commit, host, branch, root) }
        let bundle = FileManager.default.temporaryDirectory.appending(path: "pre-commits-" + UUID().uuidString, directoryHint: .notDirectory)
        defer { try? FileManager.default.removeItem(at: bundle) }
        try await connection.downloadCommits(ofBranch: branch, at: commit, excluding: known.tips, to: bundle)
        try await git.transfers.receive(bundle, commit, host, branch, root)
    }

    private final class Files: Sendable { let found = Mutex<[String]>([]) }

    /// Move the branch here forward to the host's `commit`, which is only ahead, or from `old` when that commit was amended there.
    /// Returns the files in the way, and then nothing changed.
    func bring(_ commit: CommitID, to branch: String, replacing old: CommitID? = nil, _ context: HostBranchContext, _ host: UUID, over connection: HostConnection) async throws -> [String] {
        try await receive(commit, of: branch, context.root, host, over: connection)
        return try await move(branch, to: commit, replacing: old, context)
    }

    /// The same for a commit that's here. The files move where the branch is checked out, which can be another workspace.
    func move(_ branch: String, to commit: CommitID, replacing old: CommitID? = nil, _ context: HostBranchContext) async throws -> [String] {
        let context = context.holder(branch) ?? context
        let root = context.root, local = try await tip(branch, root), drafts = context.drafts()
        // An editor's unsaved text would be about files that changed under it.
        if !drafts.isEmpty, try await context.branch() == branch {
            let changed = Set(try await git.transfers.changedFiles(local, commit, root))
            let blocking = drafts.intersection(changed).sorted()
            if !blocking.isEmpty { return blocking }
        }
        let blocking = Files(), transfers = git.transfers
        try await context.changeCheckout { _ in
            let files = if let old { try await transfers.replace(branch, old, commit, root) } else { try await transfers.fastForward(branch, commit, root) }
            blocking.found.withLock { $0 = files }
        }
        return blocking.found.withLock { $0 }
    }

    static func names(_ files: [String]) -> String {
        files.prefix(10).joined(separator: "\n") + (files.count > 10 ? "\n…and \(files.count - 10) more" : "")
    }

    static func inTheWay(_ files: [String], host: String) -> String {
        "These files on this device are in the way of new commits from \(host):\n\n\(names(files))\n\nMove them elsewhere or discard them, then try again. Nothing was changed."
    }

    /// Compare the branch with the host's worktree, whose commits come here for that. With `bringing`, move the branch here
    /// forward when the host is only ahead and no file here is in the way.
    @discardableResult
    func compare(_ branch: String, bringing: Bool = false, _ context: HostBranchContext, _ host: ExecutionHostProfile, over connection: HostConnection) async throws -> HostBranchStanding? {
        let root = context.root, key = Key(root: root, host: host.id)
        guard let status = status(of: branch, root: root, host: host.id), let head = status.head, let local = try await git.transfers.tip(branch, root),
              // Someone still has to choose whether that commit stays.
              status.hookAdditions == nil else {
            standings[key]?[branch] = nil
            return nil
        }
        try await receive(head, of: branch, root, host.id, over: connection)
        func compared(_ local: CommitID) async throws -> HostBranchStanding {
            HostBranchStanding(branch: branch, local: local, host: head, relation: try await git.transfers.relation(local, head, root),
                               localCommits: try await git.transfers.subjects(local, head, root), hostCommits: try await git.transfers.subjects(head, local, root))
        }
        var standing = try await compared(local)
        if bringing, standing.relation == .remoteAhead {
            let blocking = try await bring(head, to: branch, context, host.id, over: connection)
            if blocking.isEmpty { standing = try await compared(tip(branch, root)) } else { standing.blocking = blocking }
        }
        if standings[key]?[branch] != standing { standings[key, default: [:]][branch] = standing }
        return standing
    }

    /// The host's commit took the place of `old`, which is still the last one here. Follow it, unless files here are in the way.
    func followAmended(_ standing: HostBranchStanding?, from old: CommitID, _ context: HostBranchContext, _ host: ExecutionHostProfile, over connection: HostConnection) async throws {
        guard let standing, standing.relation == .diverged, standing.local == old else { return }
        let blocking = try await bring(standing.host, to: standing.branch, replacing: old, context, host.id, over: connection)
        guard blocking.isEmpty else { throw refused(Self.inTheWay(blocking, host: host.name)) }
        try await compare(standing.branch, context, host, over: connection)
    }

    /// Read what's on `host` again, and compare the current branch, its base and the `shown` branch. Never asks or moves anything.
    public func refresh(_ context: HostBranchContext, on host: ExecutionHostProfile) async {
        let key = Key(root: context.root, host: host.id)
        do {
            guard try approvedHosts(root: context.root).contains(where: { $0.id == host.id }) else {
                listedHosts.remove(key)
                (worktrees[key], standings[key], problems[key]) = (nil, nil, nil)
                return
            }
            try await connected(context.root, host) { connection in
                try await list(context.root, host, over: connection)
                let branches = [try await context.branch(), context.mergeBaseBranch,
                                shown?.host == host.id ? shown?.branch : nil].compactMap { $0 }
                for branch in Set(branches) {
                    // The files here that were in the way may still be.
                    let last = standings[key]?[branch]
                    guard let now = try await compare(branch, context, host, over: connection), let last, !last.blocking.isEmpty, last.host == now.host, last.local == now.local else { continue }
                    standings[key]?[branch]?.blocking = last.blocking
                }
            }
        } catch { if !Task.isCancelled { problems[key] = error.localizedDescription } }
    }

    /// The same for every host this project's commits may go to.
    public func refreshAll(_ context: HostBranchContext) async {
        let hosts = (try? approvedHosts(root: context.root)) ?? []
        await withTaskGroup(of: Void.self) { group in
            for host in hosts { group.addTask { await self.refresh(context, on: host) } }
        }
    }

    /// A task, terminal command or chat turn on `host` finished, so files and commits there may have changed.
    public func noteWorkEnded(_ context: HostBranchContext, on host: ExecutionHostProfile) async {
        await refresh(context, on: host)
        workEnded[host.id, default: 0] += 1
    }

    // MARK: Before a run

    /// The worktree of `branch`, or of the one checked out here, ready for `work`. Asks for whatever has to be decided first, and throws
    /// `CancellationError` when the person declined or was told why it can't go on. Whatever waited must not start then.
    /// Once `isWanted` is false nothing more is asked or sent.
    public func prepare(_ branch: String? = nil, on host: ExecutionHostProfile, for work: Work, _ context: HostBranchContext,
                        isWanted: @escaping () -> Bool = { true }) async throws -> Ready {
        lastAnswer = .now
        return try await inTurn { [self] in
            defer { activity[host.id] = nil }
            return try await prepareNow(branch, host, work, context, isWanted)
        }
    }

    /// Every answer is carried out and then everything is looked at again, so nothing is decided on what was true before a question.
    private func prepareNow(_ asked: String?, _ host: ExecutionHostProfile, _ work: Work, _ context: HostBranchContext, _ wanted: () -> Bool) async throws -> Ready {
        let root = context.root
        activity[host.id] = "Reading commits…"
        let branch: String
        if let asked { branch = asked } else { branch = try await git.transfers.checkout(root).branch }
        /// Both tips when the person chose to run without the local commits.
        var accepted: [CommitID?]?, runsCommitted = false
        var failure: (message: String, problem: String, output: String?, signsOff: Bool, skipsHooks: Bool)?
        while true {
            guard wanted() else { throw CancellationError() }
            guard let project = try HostProjectIDs.load(from: projectsURL).project(for: root, on: host.id) else {
                try await approve(branch, host, work, root, wanted)
                continue
            }
            let local = try await tip(branch, root)
            activity[host.id] = "Connecting to \(host.name)…"
            let connection = try await open(project, host)
            var keepsConnection = false
            defer { if !keepsConnection { connection.close() } }
            guard wanted() else { throw CancellationError() }
            activity[host.id] = "Sending commits…"
            try await send(local, root, over: connection, wanted: wanted)
            let ensured: EnsuredBranchWorktree
            do {
                ensured = try await ensureWorkspace(branch, at: local, root: root, host: host, over: connection)
            } catch HostConnectionError.failure(.folderUnavailable(let message)) {
                connection.close()
                // Its other worktrees may still work, so the approval stays when this is declined.
                try await approve(branch, host, work, root, instead: project, problem: message, wanted)
                continue
            }
            let status = ensured.status
            note(status, root, host.id)
            let isHere = try await context.branch() == branch
            let edits = isHere ? try await context.service.status().changes : []

            func ready(_ notice: String?) async throws -> Ready {
                guard wanted() else { throw CancellationError() }
                guard let id = status.worktree else { throw refused("Pre has no record of \(status.path) on \(host.name).") }
                let files = status.isClean ? [] : try await connection.changes(inBranch: branch).entries.map(\.path)
                guard wanted() else { throw CancellationError() }
                keepsConnection = true
                return Ready(connection: connection, worktree: Worktree(id: id, workspace: project, host: Identity(host.id)), path: status.path, branch: branch, root: root,
                             commit: status.head, hostFiles: files, notice: notice)
            }

            switch HostRunStep(ensured, hasLocalEdits: !edits.isEmpty && !runsCommitted) {
            case .refuse(let problem): throw refused(problem)

            case .run:
                if let operation = status.operation { return try await ready("A \(operation) is in progress in “\(branch)” on \(host.name).") }
                guard !edits.isEmpty || (isHere && !context.drafts().isEmpty) else { return try await ready(nil) }
                return try await ready("Uncommitted edits on this device aren’t included." + (status.isClean ? "" : " “\(branch)” on \(host.name) has uncommitted edits of its own."))

            case .settleHooks(let additions):
                let (_, answer) = try await ask(.hookAdditions(additions), branch, host, work, wanted: wanted)
                activity[host.id] = answer == .undoCommit ? "Undoing the commit…" : "Keeping the commit…"
                try await connected(root, host) {
                    try await $0.settleHookAdditions(inBranch: branch, commit: additions.commit, undoing: answer == .undoCommit)
                    guard answer == .keepCommit else { return }
                    try await list(root, host, over: $0)
                    noteCommitted(branch, root, host)
                    try await followAmended(compare(branch, context, host, over: $0), from: additions.parent, context, host, over: $0)
                }

            case .bringCommits:
                guard let head = status.head else { throw refused("“\(branch)” has no commits on \(host.name).") }
                activity[host.id] = "Bringing commits here…"
                let blocking = try await bring(head, to: branch, context, host.id, over: connection)
                guard blocking.isEmpty else {
                    try await compare(branch, context, host, over: connection)
                    standings[Key(root: root, host: host.id)]?[branch]?.blocking = blocking
                    throw refused(Self.inTheWay(blocking, host: host.name))
                }
                try await compare(branch, context, host, over: connection)

            case .resolveDivergence:
                guard let standing = try await compare(branch, context, host, over: connection) else { continue }
                guard standing.relation == .diverged else { continue }
                let (_, answer) = try await ask(.diverged(standing, isHostClean: status.isClean, canMergeHere: isHere, mergesHere: context.gitHost != host.id), branch, host, work, wanted: wanted)
                let resolution: Resolution = switch answer {
                case .mergeHostIntoLocal: .mergeHostIntoLocal
                case .mergeLocalIntoHost: .mergeLocalIntoHost
                default: .resetHost
                }
                try await resolveNow(resolution, branch, context, host)

            case .askAboutLocalCommits(let hold):
                let missing = status.head == nil ? [] : try await git.transfers.subjects(local, status.head!, root)
                let without = missing.count == 1 ? "Your latest commit isn’t included: \(missing[0])" : "Your latest \(missing.count) commits aren’t included."
                if accepted == [local, status.head] { return try await ready(without) }
                let changes = hold == .uncommittedEdits ? try await connection.changes(inBranch: branch) : nil
                let signsHere = await git.transfers.signs(root)
                let (review, answer) = try await ask(.localCommits(missing, hold: hold, changes: changes), branch, host, work, wanted: wanted) {
                    $0.signsHere = signsHere
                    guard let failure else { return }
                    ($0.message, $0.problem, $0.output, $0.signsOff, $0.skipsHooks) = failure
                }
                failure = nil
                guard answer == .commitOnHost, let changes else {
                    accepted = [local, status.head]
                    continue
                }
                activity[host.id] = "Committing on \(host.name)…"
                do {
                    let result = try await commitNow(branch, revision: changes.revision, message: review.message, signingOff: review.signsOff, skippingHooks: review.skipsHooks, root, host)
                    if result.commit == nil { failure = (review.message, Self.stopped(result, on: host.name), TerminalText.plain(result.output), review.signsOff, review.skipsHooks) }
                } catch { failure = (review.message, error.localizedDescription, nil, review.signsOff, review.skipsHooks) }

            case .askAboutLocalEdits:
                let operation = try await context.service.operation()
                let (review, answer) = try await ask(.localEdits(edits, problem: operation == nil ? nil : "Finish the merge, rebase or cherry-pick on this device first.", moves: context.gitHost == host.id), branch, host, work, wanted: wanted) {
                    guard let failure else { return }
                    ($0.message, $0.problem, $0.output, $0.signsOff, $0.skipsHooks) = failure
                }
                failure = nil
                if answer == .moveAndRun {
                    connection.close()
                    try await moveNow(edits, of: branch, context, host)
                    continue
                }
                guard answer == .commitAndRun else {
                    runsCommitted = true
                    continue
                }
                // Not onto a branch switched to meanwhile, nor files nobody saw.
                guard try await context.branch() == branch else { throw refused("Another branch was checked out here. Nothing was committed.") }
                guard try await context.service.status().changes == edits else {
                    failure = (review.message, "The files here changed. Check them, then commit again.", nil, review.signsOff, review.skipsHooks)
                    continue
                }
                let message = review.message, request = GitCommitRequest(scope: .all, signOff: review.signsOff, skipHooks: review.skipsHooks)
                activity[host.id] = "Committing…"
                do { try await context.changeCheckout { _ = try await $0.commit(message, request) } } catch {
                    guard !Self.isDeclined(error) else { throw error }
                    failure = (message, error.localizedDescription, nil, request.signOff, request.skipHooks)
                }
            }
        }
    }

    /// Ask to send this project's commits to `host`, and where its worktrees go. Only the choice of folder goes there before that. When
    /// another device already sent a project with the same first commit, sharing its worktrees is offered first. `current` is the project
    /// used so far, when its folder has a `problem`.
    func approve(_ branch: String, _ host: ExecutionHostProfile, _ work: Work, _ root: URL, instead current: Identity<Workspace>? = nil, problem: String? = nil, _ wanted: () -> Bool) async throws {
        let preview = try await git.transfers.checkout(root)
        var problem = problem, last: HostBranchReview?
        while true {
            activity[host.id] = "Connecting to \(host.name)…"
            let places = try await places(on: host)
            let options = HostProjectOptions(places, initialCommit: preview.initialCommit, name: projectName ?? root.lastPathComponent)
            let (review, _) = try await ask(.approve(preview), branch, host, work, wanted: wanted) {
                $0.options = options
                $0.projectName = self.projectName
                $0.project = (options.matches.first { $0.id == current } ?? options.matches.first)?.id
                $0.folder = options.folder(of: $0.project)
                // What was entered stays, unless another device sent the project meanwhile.
                if let last, last.options?.matches == options.matches { ($0.project, $0.folder) = (last.project, last.folder) }
                $0.problem = problem
            }
            last = review
            guard let folder = ExecutionHostList.folder(review.folder) else {
                problem = "Start with ~/ or /, such as ~/worktrees."
                continue
            }
            let project = review.project ?? Identity()
            if review.project == nil || folder != options.folder(of: project) {
                do {
                    let connection = try await open(project, host)
                    defer { connection.close() }
                    try await connection.setProjectFolder(folder, initialCommit: preview.initialCommit)
                } catch HostConnectionError.failure(.folderUnavailable(let message)) {
                    problem = message
                    continue
                }
            }
            return try HostProjectIDs.set(project, for: root, on: host.id, in: projectsURL)
        }
    }

    /// Asked as this device, not for a project.
    private func places(on host: ExecutionHostProfile) async throws -> HostWorktreePlaces {
        let connection = try await open(hosts.list.device, host)
        defer { connection.close() }
        return try await connection.worktreePlaces()
    }

    // MARK: Committing on the host

    static func stopped(_ result: HostCommitResult, on host: String) -> String {
        result.isCanceled ? "Commit canceled. Nothing was committed." : "A hook or Git on \(host) stopped the commit. Check the files, then commit again."
    }

    /// A commit that stays took everything that was uncommitted there.
    private func noteCommitted(_ branch: String, _ root: URL, _ host: ExecutionHostProfile) {
        if status(of: branch, root: root, host: host.id)?.isClean == true { onCommit?(HostBranchPlace(host: host.id, branch: branch)) }
    }

    private func commitNow(_ branch: String, revision: CommitID, leavingOut: Set<String> = [], amending: CommitID? = nil, message: String, signingOff: Bool, skippingHooks: Bool, _ root: URL, _ host: ExecutionHostProfile) async throws -> HostCommitResult {
        let place = HostBranchPlace(host: host.id, branch: branch)
        guard committing.insert(place).inserted else { throw refused("Another commit is being made there. Try again when it’s done.") }
        defer { committing.remove(place) }
        let author = try await git.identity(root)
        let result = try await connected(root, host) {
            try await $0.commit(branch: branch, revision: revision, leavingOut: leavingOut, amending: amending, message: message, author: author, signingOff: signingOff, skippingHooks: skippingHooks)
        }
        // With files a hook added, it can still be undone.
        if result.commit != nil, result.additions == nil, leavingOut.isEmpty { onCommit?(place) }
        return result
    }

    /// Commit what was shown at `revision`, except `leavingOut`, with the host's hooks, then see how both sides stand. The branch here
    /// moves forward only when the host is just ahead, or amended the last commit here, and no file here is in the way. Hooks can take
    /// minutes, so nothing waits for it. `files` are those committed.
    func commit(_ branch: String, revision: CommitID, files: Set<String> = [], leavingOut: Set<String> = [], amending: CommitID? = nil, message: String, signingOff: Bool, skippingHooks: Bool,
                _ context: HostBranchContext, on host: ExecutionHostProfile) async throws -> HostCommitResult {
        if let amending { try await checkAmending(amending, on: branch, with: files, context, host) }
        let result = try await commitNow(branch, revision: revision, leavingOut: leavingOut, amending: amending, message: message, signingOff: signingOff, skippingHooks: skippingHooks, context.root, host)
        guard result.commit != nil else { return result }
        await act("The Commit Is Only on \(host.name)", on: host) { [self] in
            try await connected(context.root, host, "Bringing the commit here…") {
                try await list(context.root, host, over: $0)
                let standing = try await compare(branch, bringing: true, context, host, over: $0)
                if let amending { try await followAmended(standing, from: amending, context, host, over: $0) }
            }
        }
        return result
    }

    /// The branch here has to follow once the commit is replaced, so nothing here may be in the way of that.
    private func checkAmending(_ commit: CommitID, on branch: String, with files: Set<String>, _ context: HostBranchContext, _ host: ExecutionHostProfile) async throws {
        let local = try await tip(branch, context.root)
        guard let standing = standing(of: branch, root: context.root, host: host.id), standing.host == commit, standing.local == local,
              standing.relation == .equal || standing.relation == .remoteAhead else {
            throw refused("“\(branch)” has commits here that \(host.name) doesn’t have, or changed since you looked. Refresh and combine both sides, then amend.")
        }
        guard standing.relation == .equal, try await context.branch() == branch else { return }
        let edited = Set(try await context.service.status().changes.flatMap { [$0.path, $0.original].compactMap { $0 } }).union(context.drafts())
        let blocking = edited.intersection(files).sorted()
        guard blocking.isEmpty else { throw refused(Self.inTheWay(blocking, host: host.name)) }
    }

    /// End a commit whose hooks take too long, whichever device started it.
    func cancelCommit(_ branch: String, root: URL, on host: ExecutionHostProfile) async {
        do { try await connected(root, host) { try await $0.cancelCommit(inBranch: branch) } } catch {
            await tell("Couldn’t Cancel the Commit", error.localizedDescription)
        }
    }

    /// Keep the last commit with the files hooks added, which then comes here, or undo it there and keep every edit.
    @discardableResult
    func settle(_ additions: HookAdditions, in branch: String, undoing: Bool, _ context: HostBranchContext, on host: ExecutionHostProfile) async -> Bool {
        await act(undoing ? "Couldn’t Undo the Commit" : "Couldn’t Keep the Commit", on: host) { [self] in
            try await connected(context.root, host, undoing ? "Undoing the commit…" : "Keeping the commit…") {
                try await $0.settleHookAdditions(inBranch: branch, commit: additions.commit, undoing: undoing)
                try await list(context.root, host, over: $0)
                if !undoing { noteCommitted(branch, context.root, host) }
                let standing = try await compare(branch, bringing: !undoing, context, host, over: $0)
                if !undoing { try await followAmended(standing, from: additions.parent, context, host, over: $0) }
            }
        }
    }
}
