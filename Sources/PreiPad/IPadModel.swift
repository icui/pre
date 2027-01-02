#if os(iOS)
import Combine
import EditorCore
import PreCore
import PreHostClient
import PreHostUI
import PreWorkspaceUI
import Foundation
import QuickLook
import SwiftUI
import UIKit
#if canImport(PreGit)
import PreGit
#endif

/// A file's text as edited, and the disk version it was read from. Kept while the window is open,
/// so switching files never drops an unsaved edit.
struct Buffer {
    var text: String
    var saved: DiskText
    var canWrite: Bool
    var bookmark: Data?

    var isEdited: Bool { text != saved.text }
}

enum FileState {
    case loading
    case open
    /// Shown as a preview instead of text, such as an image; `modified` is the version on disk.
    case preview(modified: Date?)
    /// Not on this device or can't be read. Nothing is written while in this state.
    case unavailable(message: String, canDownload: Bool)
}

@MainActor
final class IPadModel: ObservableObject {
    let projects: IPadProjects
    var library: ProjectLibrary { projects.library }
    var openWindow: OpenWindowAction?
    var resetWindow: (() -> Void)?
    /// Only the window's main model observes disconnect and owns its discard decision.
    var discardOnDisconnect = false
    private var warnedMissingFolder = false
    @Published private(set) var selectedProject: Identity<Workspace>?
    @Published private(set) var folder: ProjectFolder?
    @Published private(set) var projectError: ProjectAccessError?
    @Published private(set) var fileStates: [URL: FileState] = [:]
    @Published private(set) var buffers: [URL: Buffer] = [:]
    @Published var message: String?
    /// The file whose save found newer contents on disk, waiting for Overwrite or Reload.
    @Published var conflict: URL?

    /// This device's main area for the open project: panes, splits, popups and focus. Shared
    /// placement rules (EditorCore) decide where entries open; the layout itself stays local.
    @Published var area = MainAreaState() {
        didSet {
            saveLayout()
            cards.commit(area, animated: !isRestoring)
            // Closed Settings and History open fresh next time, as on the Mac.
            if oldValue.shownEntries.contains(SmartEntry.settingsID), !area.shownEntries.contains(SmartEntry.settingsID) {
                settingsNavigation.reset()
            }
            if oldValue.shownEntries.contains(SmartEntry.historyID), !area.shownEntries.contains(SmartEntry.historyID) {
                historyViewState.reset()
            }
            if oldValue.shownEntries != area.shownEntries { noteChatActivity() }
            if let id = focusedTerminalID, terminals.session(id)?.starting == nil { lastTerminalID = id }
        }
    }
    weak var workspaces: ProjectWorkspaces<IPadModel>?
    /// Files, folders and utilities opened in this project, most recent first: the sidebar's
    /// dynamic entries.
    @Published var recent = RecentFiles() { didSet { saveLayout() } }
    @Published private(set) var settings: ResolvedSettings {
        didSet {
            commandRegistry = Self.commandRegistry(settings)
            for terminal in hostTerminals.values { terminal.view.optionAsMetaKey = settings.bool(for: .terminalOptionAsMeta) }
            noteChatActivity()
        }
    }
    /// Its own object, so opening it doesn't redraw the window while the dropdown animates.
    let commandPalette = CommandPaletteState()
    let settingsNavigation = AgentSettingsNavigation()
    @Published var isAddingHost = false
    /// Add Host was opened from the run location menu, so this project then runs on the new host.
    var isAddingRunHost = false
    @Published var isNamingNewProject = false
    @Published var newProjectName = ""
    @Published var isPickingFolder = false
    /// `-PreiPadClone YES` (simulator checks only, see docs/TEMPORARY.md) opens Clone Repository at launch.
    /// Automatic unless hidden, so the system still tucks the sidebar away in a narrow window.
    @Published var columnVisibility: NavigationSplitViewVisibility =
        SidebarVisibility.isHidden(project: nil) ? .detailOnly : .automatic
    @Published var isCloning = UserDefaults.standard.bool(forKey: "PreiPadClone")
    /// The project being pointed at a newly chosen folder, nil when adding a new one.
    var reconnectingProject: Identity<Workspace>?
    @Published var previews: Set<URL> = []
    /// What Find in Page searches in each shown pane and popup.
    @Published private(set) var findControllers: [SmartEntry.ID: any FindBarController] = [:]

    func registerFind(_ controller: any FindBarController, for id: SmartEntry.ID) { findControllers[id] = controller }

    /// The same entry's next view may have registered already.
    func unregisterFind(_ controller: any FindBarController, for id: SmartEntry.ID) {
        if findControllers[id] === controller { findControllers[id] = nil }
    }

    /// Entries that show a host's version of their file, and how.
    @Published var hostModes: [SmartEntry.ID: FileViewMode] = [:]

    struct DropTarget: Equatable {
        let pane: MainAreaLayout.PaneID?
        let zone: DropZone
    }
    @Published var dropTarget: DropTarget?
    @Published var draggingEntryID: SmartEntry.ID?
    @Published var isDraggingPopup = false

    struct BlankSlotRestoreTarget {
        let entry: SmartEntry
        let wasMinimized: Bool
    }
    private struct DismissedSlotEntry {
        let entryID: SmartEntry.ID
        let wasMinimized: Bool
    }
    @Published private var dismissedSlots: [MainAreaLayout.PaneID: DismissedSlotEntry] = [:]

    // MARK: Tasks (implemented in IPadTasks.swift)
    @Published var tasksCatalog = TasksCatalog(workspace: .empty(source: .workspace), global: .empty(source: .global), detected: [])
    @Published var selectedTaskLabel: String? { didSet { saveLayout() } }
    @Published var taskRuns = TaskRuns()
    @Published var problems = WindowProblems()
    @Published var taskPrompt: IPadTaskPrompt?
    /// An edited file being closed from the sidebar, while Pre asks whether to save it.
    @Published var closingUnsaved: SmartEntry?
    /// Bumped (at most ten times a second) when run output changes.
    @Published var taskOutputRevision = 0
    var taskOutputPending = false
    /// Each live run's bounded output and diagnostics, by run ID.
    var taskOutputs: [ProcessRunID: TaskRunOutput] = [:]
    var remoteTasks: [SmartEntry.ID: RemoteTask] = [:]
    /// Entries whose rerun is still being sent to its host, so a second tap can't start another build.
    @Published var startingRemoteReruns: Set<SmartEntry.ID> = []
    /// Listed remote builds that aren't running on their host yet.
    @Published var startingRemoteRuns: [SmartEntry.ID: UUID] = [:]
    @Published var remoteTaskStates: [SmartEntry.ID: RemoteTask.State] = [:]
    @Published var remoteTaskNotices: [SmartEntry.ID: String] = [:]
    @Published var staleDiagnosticPrompt: IPadStaleDiagnosticPrompt?
    var taskTrust: TaskTrustStore {
        get { projects.taskTrust }
        set { projects.taskTrust = newValue }
    }
    /// Each editor's last cursor or selection (UTF-16), for `${line}`, `${column}` and `${selection}`.
    var editorSelections: [URL: NSRange] = [:]
    /// Text selected in each task's output (IPadChatContext.swift).
    var outputSelections: [SmartEntry.ID: String] = [:]
    var lastChatSelection: ChatAttachment?
    var chatSelectionRefresh: Task<Void, Never>?
    weak var hosts: HostsModel? {
        didSet {
            #if canImport(PreGit)
            hostBranches = hosts.map { HostBranchSync(hosts: $0, git: .embedded(signature: Self.commitSignature)) }
            hostBranches?.openChat = { [weak self] place, prompt in
                guard let self, let host = hosts?.list.hosts.first(where: { $0.id == place.host }) else { return }
                newChat(in: ChatPlace(host: .remote(id: host.id, name: host.name), branch: place.branch, isFixed: true), prompt: prompt)
            }
            hostBranches?.onCommit = { [weak self] in
                self?.chats.markReviewed(committedIn: $0.branch, on: $0.host)
                self?.saveChats()
            }
            comparisonSubscription = hostBranches?.branchComparisonChanges.sink { [weak self] in self?.objectWillChange.send() }
            countSubscription = hostBranches?.changeCount(for: $git).sink { [weak self] in self?.remoteChangeCount = $0 }
            branchSubscription = $git.map { [$0?.root.path, $0?.checkedOutBranch, $0?.status.oid, $0?.baseRelation?.base] }
                .removeDuplicates()
                .debounce(for: .milliseconds(500), scheduler: DispatchQueue.main)
                .sink { [weak self] _ in self?.refreshRunHost() }
            #endif
        }
    }
    /// The branches of this project on hosts, and the one transfer going on.
    private(set) var hostBranches: HostBranchSync?
    @Published private(set) var remoteChangeCount = 0
    private var comparisonSubscription: AnyCancellable?
    private var countSubscription: AnyCancellable?
    private var branchSubscription: AnyCancellable?
    /// Nil until remote builds: runs end with an explanation (`PendingHostRunner`).
    var taskRunner: IPadTaskRunner? = FixtureTaskRunner.requested()

    // MARK: Host chats (IPadChats.swift)
    @Published var chats = ChatSessions() {
        didSet {
            noteChatActivity()
            let linked = PlanStepChat.linked(in: chats)
            if plan.stepChats != linked { plan.stepChats = linked }
        }
    }
    @Published var chatText: [String: String] = [:]
    /// Images pasted into each chat's message field, not sent yet.
    @Published var chatImages: [String: [ChatAttachment]] = [:]
    /// Pastes still being read and saved. The message waits for them.
    @Published var pastingImages: [String: Int] = [:]
    /// A chat with a running reply being closed or finished, while Pre asks whether to stop it.
    @Published var closingChat: ClosingChat?
    /// Panes whose running work the person is being asked about before they close.
    @Published var closingPanes: [ClosingPane] = []
    /// A file on a host that a reply linked, when this iPad has no copy or a different one.
    let chatArchive = ChatArchiveScheduler()
    /// Host profiles and which one each project uses, shared by every window.
    var hostProfiles: HostAgentProfileStore { projects.hostProfiles }
    @Published var loadingHostChanges: Set<String> = []
    var pendingChatSave: Task<Void, Never>?
    var savedChats: [String: ChatSession] = [:]
    var chatStarts: [String: Task<Void, Never>] = [:]
    var remoteChats: [String: RemoteChat] = [:]
    var chatControls: [String: ChatTurnControl] = [:]
    var chatPlanTokens: [String: UUID] = [:]
    // Inline reviews of a run's changes (HostRunReviews.swift), by `RunReview.id`.
    var reviewStarts: [UUID: Task<Void, Never>] = [:]
    var remoteReviews: [UUID: RemoteChat] = [:]
    var reviewControls: [UUID: ChatTurnControl] = [:]
    @Published var reviewApprovals: [UUID: AgentApprovalRequest] = [:]
    /// Instructions a chat can start with, such as `plan`: Pre's own and the project's.
    private(set) var skillCatalog = SkillCatalog.bundled

    /// The project's plan; its views are shared with the Mac (IPadPlan.swift).
    let plan = PlanModel()
    private var planSubscription: AnyCancellable?

    // MARK: History (implemented in IPadHistory.swift)
    let historyViewState = HistoryViewState()
    @Published var terminalHistory: [TerminalHistory] = []
    @Published var deletingHistoryEntry: SmartEntry?

    // MARK: Host terminals (implemented in IPadTerminals.swift)
    @Published var terminals = TerminalSessions()
    @Published var terminalOptions: TerminalOptionsModel?
    /// The open Customize sheet.
    @Published var headerCustomization: HeaderCustomization?
    @Published var terminalAlert: IPadTerminalAlert?
    /// Made when first shown.
    var hostTerminals: [SmartEntry.ID: IPadTerminal] = [:]
    var suspendedTerminals: [SmartEntry.ID] = []
    var lastTerminalID: SmartEntry.ID?
    /// Where Show Terminal was used from, to go back to when it's used again.
    var showTerminalReturn: (entry: SmartEntry.ID, responder: UIView?)?

    // MARK: Run location

    /// The host this project's tasks, terminals and new chats run on, if one is chosen and still in Hosts.
    var runHost: ExecutionHostProfile? {
        guard let id = selectedProject.flatMap({ library.project($0)?.runHost }) else { return nil }
        return hosts?.list.hosts.first { $0.id == id }
    }

    /// The host where this project's branches are merged and deleted, or nil without one. One that was removed is never replaced by this iPad.
    func gitHost() throws -> ExecutionHostProfile? {
        guard selectedProject.flatMap({ library.project($0)?.runHost }) != nil else { return nil }
        guard let runHost else { throw GitServiceError.refused("This project’s host is no longer in Settings › Hosts. Choose another in the location button’s menu.") }
        return runHost
    }

    /// Runs `body` with this project's host, if its branch changes there. False when it changes here, also to finish a merge, rebase or
    /// cherry-pick stopped here.
    func onGitHost(_ body: @escaping @MainActor (HostBranchSync, ExecutionHostProfile, HostBranchContext) async -> Void) -> Bool {
        guard let git, git.operation == nil else { return false }
        do {
            guard let host = try gitHost() else { return false }
            guard let hostBranches, let context = hostBranchContext(git.root) else { throw GitServiceError.refused("Embedded Git isn’t available in this build.") }
            gitActionError = nil
            Task { await body(hostBranches, host, context) }
        } catch { gitActionError = error.localizedDescription }
        return true
    }

    /// Whether commits are made on this project's host now, and then says so. A merge, rebase or cherry-pick stopped here is finished here.
    func commitsOnHost() -> Bool {
        guard git?.operation == nil, selectedProject.flatMap({ library.project($0)?.runHost }) != nil else { return false }
        gitActionError = GitCommitHost.explanation(runHost?.name ?? "a host")
        return true
    }

    /// For the Changes list, while a host is chosen.
    func commitHost(_ repo: GitWorkspace) -> GitCommitHost? {
        guard let hostBranches, let id = selectedProject.flatMap({ library.project($0)?.runHost }) else { return nil }
        return GitCommitHost(name: runHost?.name ?? "Host", isBusy: hostBranches.activity[id] != nil) { [weak self] changes in
            guard let self else { return }
            do {
                guard let host = try gitHost(), let context = hostBranchContext(repo.root) else { return }
                Task { await hostBranches.moveEdits(changes, to: host, context) }
            } catch { gitActionError = error.localizedDescription }
        }
    }

    /// Where they run.
    var runPlace: RunDestinationPreference? {
        runHost.map { RunDestinationPreference(host: .remote(id: $0.id, name: $0.name)) }
    }

    /// Run this project's tasks, terminals and new chats on `id` from now on. Work already running, other
    /// projects and the connection to the host before stay as they are.
    func chooseRunHost(_ id: UUID) {
        guard let project = selectedProject, workspace != nil else { return }
        if library.project(project)?.runHost != id {
            projects.library.setRunHost(id, for: project)
            persist()
        }
        connectRunHost()
        refreshRunHost()
    }

    /// Connects this project's host unless it is already.
    func connectRunHost() {
        guard workspace != nil, let runHost, let session = hosts?.session(runHost), !session.isActive else { return }
        session.connect()
    }

    // MARK: Branches on hosts

    /// What work on a host needs to know about the repository here. Throws outside a Git repository.
    func hostBranchContext() async throws -> HostBranchContext {
        if let git, let context = hostBranchContext(git.root) { return context }
        guard let root = workspace?.root else { throw CancellationError() }
        #if canImport(PreGit)
        let found = try await Task.detached { try EmbeddedGitTransfer.repositoryRoot(root) }.value
        if let context = hostBranchContext(found) { return context }
        #endif
        throw GitSnapshot.Failure.refused("Embedded Git isn’t available in this build.")
    }

    /// Nil in a build without embedded Git.
    func hostBranchContext(_ root: URL) -> HostBranchContext? {
        #if canImport(PreGit)
        let service = EmbeddedGitService(root: root, signature: Self.commitSignature, credentials: gitCredentials, ssh: Self.gitSSH)
        return HostBranchContext(root: root, service: service, defaultBranch: settings.configuredDefaultBranch,
                                 mergeBaseBranch: git?.baseRelation?.base, gitHost: selectedProject.flatMap { library.project($0)?.runHost },
                                 drafting: HostCommitDrafting(provider: intelligenceProvider, isAutomatic: autoGenerateCommitMessageEnabled, sessions: chats.sessions),
                                 drafts: { [weak self] in Set((self?.unsavedDrafts(in: root) ?? [:]).keys) },
                                 // Nothing runs on an iPad itself, so its checkouts are never busy.
                                 holder: { [weak self] branch in
            guard let self, let model = workspaces?.all.first(where: { $0 !== self && $0.git?.checkedOutBranch == branch }), let root = model.git?.root else { return nil }
            return model.hostBranchContext(root)
        },
                                 changeCheckout: { [weak self] write in
            guard let self, git?.root == root else { throw CancellationError() }
            defer { refreshContents() }
            try await write(service)
            await markCommittedChatReviews(in: root, service: service, amendedFrom: nil)
        })
        #else
        return nil
        #endif
    }

    /// Checks the chosen host's worktrees again.
    func refreshRunHost() {
        guard let git, let runHost, let hostBranches, let context = hostBranchContext(git.root) else { return }
        Task { await hostBranches.refresh(context, on: runHost) }
    }

    /// A task, terminal command or chat reply finished there, so files and commits may have changed.
    func noteHostWorkEnded(on hostID: UUID) {
        guard let git, let hostBranches, let host = hosts?.list.hosts.first(where: { $0.id == hostID }), let context = hostBranchContext(git.root) else { return }
        Task { await hostBranches.noteWorkEnded(context, on: host) }
    }

    func showsToolbarItem(_ item: TitlebarItem) -> Bool { settings.shows(item) }

    func unsavedDrafts(in root: URL) -> [String: Data] {
        let prefix = FileNode.canonical(root).path + "/"
        var result: [String: Data] = [:]
        for (url, buffer) in buffers where buffer.isEdited {
            let path = FileNode.canonical(url).path
            let relative = String(path.dropFirst(prefix.count))
            // `.pre/` never goes to a host.
            guard path.hasPrefix(prefix), !GitSnapshot.isPrivate(relative) else { continue }
            result[relative] = Data(buffer.text.utf8)
        }
        return result
    }

    // MARK: Git state (implemented in IPadGit.swift)
    @Published var git: GitWorkspace? {
        didSet {
            reconcileMerge(previous: oldValue)
            workspaces?.gitChanged(in: self, from: oldValue)
        }
    }
    var changedFileCount: Int {
        guard let git else { return 0 }
        return git.status.changes.count + remoteChangeCount
    }
    @Published var gitRepositoryError: String?
    @Published var gitLimitations: [String] = []
    @Published var gitStaleLocks: [String] = []
    @Published var gitRevision = 0
    @Published var commitMessage = ""
    /// The Include scope is remembered across projects and launches; the rest lasts for the project.
    @Published var commitOptions = CommitOptions.remembered { didSet { commitOptions.remember() } }
    /// The message Amend filled in, and the one Git prepared for a merge, to take back out if unedited.
    var amendPrefill: String?
    var mergePrefill: String?
    @Published var gitActionError: String?
    @Published var branchMerge: BranchMerge?
    @Published var isCommitting = false
    @Published var isGeneratingCommitMessage = false
    @Published var isAutoGeneratingCommitMessage = false
    @Published var suggestedCommitMessage: String?
    var suggestedCommitMessageKey: CommitSuggestionContextKey?
    var autoCommitMessageInFlightKey: CommitSuggestionContextKey?
    var autoCommitMessageTask: Task<Void, Never>?
    var commitMessageTask: Task<Void, Never>?
    var promoteAutoCommitMessage = false
    @Published var lastCommit: MadeCommit?
    @Published var gitConfirmation: IPadGitConfirmation?
    @Published var isCreatingBranch = false
    @Published var newBranchName = ""
    /// The commit the new branch starts at; nil for the current one.
    @Published var newBranchStart: String?
    @Published var isChoosingCherryPick = false
    @Published var cherryPickRevision = ""
    /// The remote command running (“Pushing…”); one at a time.
    @Published var remoteAction: String?
    /// The branch being checked out, until `git` shows it.
    @Published var switchingBranch: String?
    /// A server that refused or asked for credentials, waiting for the user to enter them.
    @Published var gitCredentialRequest: GitCredentialRequest?
    /// An SSH server whose key, or this iPad's, needs the person's attention.
    @Published var gitServerRequest: GitServerRequest?
    /// The branch whose push the remote rejected because it has commits this one lacks.
    @Published var pushRejectedBranch: String?
    /// Credentials typed for a server, offered on the next attempt and saved in the Keychain
    /// once an operation using them succeeds. Keyed by `GitRemoteURL.credentialKey`.
    var pendingGitCredentials: [String: GitCredentialRequest.Entered] = [:]
    let requestedGitCredentialKeys = GitCredentialKeys()
    let commitHistory = CommitHistoryState()
    let branchChanges = BranchChangesState()
    let hostChanges = HostBranchChanges()
    var gitRefreshToken: UUID?
    var gitRefresh: Task<Void, Never>?

    func canPreview(_ url: URL) -> Bool {
        buffers[url] != nil && canPreviewText(url)
    }

    /// `.diff` and `.patch` files preview as a diff.
    func isPatch(_ url: URL) -> Bool {
        ["diff", "patch"].contains(url.pathExtension.lowercased())
    }

    var activeURL: URL? {
        area.activeEntry.flatMap { entry(id: $0)?.url }
    }


    /// Writes a global setting; nil resets it.
    func set(_ key: String, to value: SettingValue?) {
        let url = SettingsFile.globalURL()
        do {
            try SettingsFile.update(key: key, value: value, in: url)
            let updated = ResolvedSettings(global: SettingsFile.load(url: url, kind: .global))
            for window in projects.windows.allObjects {
                window.settings = updated
                if !updated.bool(for: .intelligenceEnabled) || !updated.bool(for: .intelligenceAutoGenerateCommitMessage) {
                    window.clearAutoCommitMessage()
                } else {
                    window.scheduleAutoCommitMessageIfNeeded()
                }
                if key == SettingKey<Int>.terminalHistoryLimit.rawValue {
                    window.updateTerminalHistory()
                }
            }
        } catch {
            message = error.localizedDescription
        }
    }

    // MARK: Empty pane shortcuts

    /// The project's pinned folders from its `.pre/settings.json`, shared with the Mac.
    @Published private var emptyPanePins: [String] = []

    /// The chosen shortcuts, minus those this project can't run.
    var emptyPaneShortcuts: [EmptyPaneShortcut] {
        settings.emptyPaneShortcuts.filter { shortcut in
            switch shortcut {
            case .changes: workspace != nil && (git != nil || gitRepositoryError != nil)
            case .history: workspace != nil
            case .home, .worktrees: false
            default: workspace != nil
            }
        }
    }

    func showsPaneHeaderItem(_ item: PaneHeaderItem) -> Bool { settings.shows(item) }

    var emptyPaneShortcutColumns: Int {
        EmptyPaneShortcut.clampedColumns(settings.int(for: .emptyPaneShortcutColumns))
    }

    func runEmptyPaneShortcut(_ shortcut: EmptyPaneShortcut, pane: MainAreaLayout.PaneID?) {
        if let pane { focus(pane) }
        switch shortcut {
        case .newFile: if let root = workspace?.root { begin(.file, at: root) }
        case .newChat: newChat()
        case .newClaudeChat, .newCodexChat, .newAntigravityChat:
            if let provider = shortcut.chatProvider { newChat(provider: provider) }
        case .newTerminal:
            if area.isLaunchingPopup { newTerminal() } else { open(.terminalLauncher) }
        case .changes: openFromView(git?.changes ?? .changes(count: 0))
        case .plan: openFromView(.plan(for: plan.document))
        case .home: perform(.home)
        case .find: openFromView(.find())
        case .history: showHistory()
        case .worktrees: break
        }
    }

    /// Pinned folders that exist on this iPad.
    var emptyPanePinnedFolders: [SmartEntry] {
        guard let root = workspace?.root else { return [] }
        return EmptyPanePinnedFolders.resolve(emptyPanePins, mainFolder: root).compactMap { url in
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
            return entry(for: url, isDirectory: true)
        }
    }

    func isFolderPinnedToEmptyPane(_ url: URL) -> Bool {
        guard let root = workspace?.root else { return false }
        return EmptyPanePinnedFolders.isPinned(url, in: emptyPanePins, mainFolder: root)
    }

    func toggleEmptyPanePinnedFolder(_ url: URL) {
        guard let root = workspace?.root else { return }
        // The Mac may have changed the file since this project opened.
        reloadEmptyPanePins()
        let pins = EmptyPanePinnedFolders.toggled(url, in: emptyPanePins, mainFolder: root)
        do {
            try SettingsFile.update(key: SettingKey<[String]>.emptyPanePinnedFolders.rawValue,
                                    value: pins.isEmpty ? nil : .array(pins.map(SettingValue.string)),
                                    in: SettingsFile.workspaceURL(mainFolder: root), kind: .workspace, createPreFolder: root)
            emptyPanePins = pins
        } catch {
            message = error.localizedDescription
        }
    }

    private func reloadEmptyPanePins() {
        guard let root = workspace?.root else { return emptyPanePins = [] }
        let layer = SettingsFile.load(url: SettingsFile.workspaceURL(mainFolder: root), kind: .workspace)
        emptyPanePins = ResolvedSettings(workspace: layer).stringArray(for: .emptyPanePinnedFolders)
    }

    private var commandRegistry: CommandRegistry
    /// Settings is recording a shortcut, so no command takes the keys.
    @Published var isRecordingShortcut = false

    private static func commandRegistry(_ settings: ResolvedSettings) -> CommandRegistry {
        CommandRegistry(overrides: settings.global.values[KeyboardShortcutsSections.settingKey], commands: shortcutCommands)
    }

    /// The shortcuts in effect for the focused pane or popup.
    var commands: CommandRegistry {
        if isRecordingShortcut { return CommandRegistry(commands: []) }
        let kind = area.activeEntry.flatMap(entry(id:))?.kind
        // A closed terminal's transcript, or one that couldn't be opened, has no screen to clear, so its keys stay global.
        let focus = kind == .terminal && focusedTerminalID == nil ? nil : KeyContext.focusScope(for: kind)
        return commandRegistry.with(context: KeyContext(focus: focus, pane: KeyContext.paneScope(for: kind)))
    }

    /// What the menu bar shows now, to notice when it changes.
    var menuShortcuts: [String?] {
        let commands = commands
        return [commands.binding(forKey: "cmd+n", in: commands.context)?.command.rawValue, isRecordingShortcut ? "recording" : nil]
            + Self.shortcutCommands.map { commands.menuBinding($0)?.key }
    }

    let guide = GuideLibrary()
    let cards = CardPresenter()
    @Published var canvasFrame = CGRect.zero { didSet { cards.canvasChanged(to: canvasFrame) } }

    /// Resolve at gesture time so scrolling and recent-entry reordering need no per-frame updates.
    private func sidebarFrame(_ id: SmartEntry.ID) -> CGRect? {
        guard !reduceMotion, !canvasFrame.isEmpty,
              let row = cards.window.sidebarRows.object(forKey: id as NSString), let window = row.window else { return nil }
        let frame = row.convert(row.bounds, to: window)
        guard !frame.isEmpty, window.bounds.contains(frame), !frame.intersects(canvasFrame) else { return nil }
        var ancestor: UIView? = row
        while let view = ancestor {
            if view.isHidden || view.alpha == 0 { return nil }
            if let scroll = view as? UIScrollView,
               !scroll.bounds.inset(by: scroll.adjustedContentInset).contains(window.convert(frame, to: scroll)) {
                return nil
            }
            ancestor = view.superview
        }
        return frame.offsetBy(dx: -canvasFrame.minX, dy: -canvasFrame.minY)
    }

    var reduceMotion = false { didSet { cards.reduceMotion = reduceMotion } }
    private let layoutsFolder: URL
    private var isRestoring = false

    init(projects: IPadProjects, layoutsFolder: URL = .applicationSupportDirectory.appending(path: "Layouts")) {
        self.projects = projects
        self.layoutsFolder = layoutsFolder
        let settings = ResolvedSettings(global: SettingsFile.load(url: SettingsFile.globalURL(), kind: .global))
        self.settings = settings
        commandRegistry = Self.commandRegistry(settings)
        cards.entry = { [weak self] in self?.entry(id: $0) }
        cards.row = { [weak self] in self?.sidebarFrame($0) }
        plan.host = self
        // The sidebar and command menus show the plan's goal and steps.
        planSubscription = plan.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
        area.open(.home(pinned: true), provisional: false)
    }

    func beginNewProject() {
        newProjectName = ""
        isNamingNewProject = true
    }

    func beginChoosingFolder(reconnecting project: Identity<Workspace>? = nil) {
        reconnectingProject = project
        isPickingFolder = true
    }

    func beginCloneRepository() {
        isCloning = true
    }

    /// Settings › Hosts, where a new host's key is trusted and this iPad's key copied.
    func showHosts() {
        showSettings(.hosts)
    }

    func showSettings(_ category: SettingsCategoryID) {
        settingsNavigation.show(category)
        if area.popup != nil {
            openFromView(.settings())
        } else if let pane = area.layout.pane(containing: SmartEntry.settingsID) {
            focus(pane)
        } else {
            perform(.settings)
        }
    }

    /// Opens Settings › Agents at a setting's row.
    func showAgentSetting(_ key: String) {
        showSettings(.agents)
        settingsNavigation.revealAgentSetting(key)
        settingsNavigation.highlight(key, in: .agents)
    }

    /// Asks for a host for this project to run on. Settings › Hosts opens once it's added,
    /// for trusting its key.
    func addRunHost() {
        isAddingRunHost = true
        isAddingHost = true
    }

    private var linkedCheckout: LocalWorkspace?
    var workspace: LocalWorkspace? { linkedCheckout ?? folder?.workspace }

    var projectTitle: String {
        selectedProject.flatMap { library.project($0)?.name } ?? workspace?.root.lastPathComponent ?? "Pre"
    }

    // MARK: Projects

    @Published private(set) var revision = 0 { didSet { findInFiles.filesChanged(in: self) } }
    @Published var searchTarget: (url: URL, match: SearchMatch, showsProblems: Bool)?
    let findInFiles = FindInFilesState()
    private var reads: [URL: UUID] = [:]

    func refreshContents() {
        revision += 1
        for explorer in explorers.values { explorer.refreshAll() }
        for url in fileStates.keys { load(url, force: true) }
        refreshGit()
        reloadTasks()
        reloadEmptyPanePins()
        reloadSkills()
        updateTerminalHistory()
        plan.reloadAll()
    }

    private func reloadSkills() {
        skillCatalog = SkillCatalog.load(bundledFolder: SkillCatalog.bundledFolder(), workspaceFolder: workspace?.root)
    }

    func refreshProjects() {
        projects.library.reconcile()
        persist()
        for window in projects.windows.allObjects {
            if let id = window.selectedProject, library.project(id) == nil {
                window.handleMissingProject()
            }
        }
        if isConnected, selectedProject.map({ library.project($0) != nil }) ?? true {
            refreshContents()
        }
    }

    private func handleMissingProject() {
        if buffers.values.contains(where: \.isEdited) {
            guard !warnedMissingFolder else { return }
            warnedMissingFolder = true
            message = "The folder “\(projectTitle)” was moved or deleted in Files. Your unsaved edits are still open in this window."
            return
        }
        let reset = resetWindow
        disconnect(stashEditsFor: nil)
        reset?()
    }

    var isConnected: Bool { projects.windows.contains(self) }

    func scenePhaseChanged(_ phase: ScenePhase) {
        for model in workspaces?.all ?? [self] {
            if phase == .active {
                model.refreshRunHost()
                model.resumeHostTerminals()
                model.noteChatActivity()
            } else {
                // Another window can take focus without sending this one to the background.
                model.saveChats(includeDrafts: true)
                if phase == .background { model.suspendHostTerminals() }
            }
        }
        if phase != .active { cards.settle() }
    }

    @objc func handleSceneDisconnect(_ notification: Notification) {
        let scene = notification.object as? UIWindowScene
        let session = scene?.session
        let keepEdits = !discardOnDisconnect && session.map { UIApplication.shared.openSessions.contains($0) } == true
        for model in workspaces?.all ?? [self] { model.disconnect(stashEditsFor: keepEdits ? session?.persistentIdentifier : nil) }
    }

    func disconnect(stashEditsFor sessionID: String? = nil) {
        guard isConnected else { return }
        NotificationCenter.default.removeObserver(self)
        if let id = workspace?.id {
            if let sessionID {
                projects.stashEdits(buffers, for: id, sessionID: sessionID)
            } else {
                projects.stashedEdits[id] = nil
            }
        }
        openWindow = nil
        resetWindow = nil
        projects.windows.remove(self)
        detachChats()
        for remote in remoteTasks.values { remote.detach() }
        leaveHostTerminals()
        folder = nil
        plan.stop()
    }

    func openNewWindow() {
        openWindow?(id: ProjectWindow.sceneID)
    }

    /// Only an empty window takes a project. A failed open can retry in its own window.
    func openProject(_ id: Identity<Workspace>) {
        if selectedProject == id {
            guard folder == nil else { return }
        } else if selectedProject != nil || projects.window(for: id) != nil {
            openWindow?(id: ProjectWindow.sceneID, value: id)
            return
        }
        selectedProject = id
        columnVisibility = SidebarVisibility.isHidden(project: id.value.uuidString) ? .detailOnly : .automatic
        projectError = nil
        do {
            folder = try projects.library.open(id)
        } catch let error as ProjectAccessError {
            projectError = error
        } catch {
            message = error.localizedDescription
        }
        persist()
        guard folder != nil else {
            area.open(.home(pinned: true), provisional: false)
            return
        }
        loadWorkspace(id)
        workspaces?.restore(key: id.value.uuidString)
    }

    private func loadWorkspace(_ id: Identity<Workspace>) {
        let restoredEdits = projects.takeStashedEdits(for: id)
        if !restoredEdits.isEmpty {
            buffers = restoredEdits
            for url in restoredEdits.keys { fileStates[url] = .open }
        }
        restoreChats()
        restoreHostTerminals(id)
        updateTerminalHistory()
        reloadSkills()
        // Before the layout, which keeps only the steps the plan has.
        plan.reloadAll()
        restoreLayout(id)
        for url in restoredEdits.keys {
            if !recent.entries.contains(where: { $0.url == url }) {
                record(entry(for: url, isDirectory: false))
            }
            load(url, force: true)
        }
        refreshGit()
        reloadTasks()
        reloadEmptyPanePins()
        restoreRemoteTasks(id)
        connectRunHost()
    }

    func createProject(named name: String) {
        do {
            let project = try projects.library.createProject(named: name)
            persist()
            openProject(project.id)
        } catch {
            message = error.localizedDescription
        }
    }

    /// A folder chosen in Files: added as a new project, or the one whose access was lost.
    func addFolder(_ url: URL, reconnecting id: Identity<Workspace>?) {
        do {
            if let id {
                let owner = projects.window(for: id)
                guard owner?.workspace == nil else {
                    message = "Close the project window before choosing a different folder."
                    return
                }
                try projects.library.reconnect(id, to: url)
                persist()
                (owner ?? self).openProject(id)
                if let owner, owner !== self { openWindow?(id: ProjectWindow.sceneID, value: id) }
            } else {
                let project = try projects.library.addFolder(url)
                persist()
                openProject(project.id)
            }
        } catch {
            message = error.localizedDescription
        }
    }

    func remove(_ id: Identity<Workspace>) {
        if let owner = projects.window(for: id) {
            guard owner.workspace == nil else {
                message = "Close the project window before removing it from the list."
                return
            }
            owner.selectedProject = nil
            owner.projectError = nil
        }
        projects.stashedEdits[id] = nil
        try? FileManager.default.removeItem(at: chatDraftsURL(id))
        projects.library.remove(id)
        try? FileManager.default.removeItem(at: layoutURL(id))
        persist()
    }

    func persist() {
        projects.notifyWindows()
        do { try library.save() } catch { message = "Couldn’t save the project list: \(error.localizedDescription)" }
    }

    // MARK: Entries

    /// The project's own folder, pinned at the top of the sidebar.
    var mainEntry: SmartEntry? { workspace.map { .mainFolder($0.root, name: projectName) } }
    /// The same in each of its workspaces, whose own folders are named by ID.
    var projectName: String? { projectRoot?.lastPathComponent }

    @Published var pins = SidebarPins() { didSet { if pins != oldValue { saveLayout(); noteChatActivity() } } }

    // MARK: Sidebar state (rules in IPadSidebar.swift)

    /// Entries closed or hidden from the sidebar, and the latest close for undo.
    @Published var sidebarClose = SidebarClose() {
        didSet {
            if sidebarClose.last == nil, oldValue.last != nil { undoManager?.removeAllActions(withTarget: self) }
            if sidebarClose.hidden != oldValue.hidden { saveLayout() }
        }
    }
    /// Files and folders added by Open in Background and not opened yet. They show a dot.
    @Published var unreadEntries: [SmartEntry.ID] = [] { didSet { if unreadEntries != oldValue { saveLayout() } } }
    @Published var sidebarActivity = DynamicSidebarOrder()
    /// The order of the entries below the divider, kept while the pointer is over the sidebar.
    @Published var heldSidebarOrder: [String]?
    /// Why each entry ranks where it does, for VoiceOver.
    var rankingReasons: [SmartEntry.ID: String] = [:]
    var closedPaneDates: [SmartEntry.ID: Date] = [:]
    /// Files saved here, by a counter that grows with each save.
    var editRanks: [SmartEntry.ID: Int] = [:]
    /// The window's, so ⌘Z brings back an entry closed from the sidebar in turn with text edits.
    weak var undoManager: UndoManager?

    func canTogglePin(_ entry: SmartEntry) -> Bool {
        SidebarPins.canToggle(entry, hasMainFolder: workspace != nil)
    }

    func togglePin(_ entry: SmartEntry) {
        guard canTogglePin(entry) else { return }
        pins.toggle(entry.id, defaultPersistent: self.entry(id: entry.id)?.isPersistent ?? false)
        sidebarClose.unhide(entry.id)
    }

    func copyToPasteboard(_ text: String) {
        UIPasteboard.general.string = text
    }

    func relativePath(for url: URL) -> String? {
        guard let root = workspace?.root else { return nil }
        return FileNode.relativePath(of: url, from: root)
    }

    /// Enclosing folders inside the open project (never leaking container paths above the project root).
    func enclosingFolders(for url: URL) -> [FileOperations.EnclosingFolder] {
        guard let root = workspace?.root else { return [] }
        let canonicalRoot = FileNode.canonical(root)
        return FileOperations.enclosingFolders(for: url).filter {
            DiskChanges.url($0.folder, isAtOrUnder: canonicalRoot)
        }
    }

    func canOpenContainingFolder(_ url: URL) -> Bool {
        guard let root = workspace?.root else { return false }
        let canonicalRoot = FileNode.canonical(root)
        let parent = FileNode.canonical(FileNode.canonical(url).deletingLastPathComponent())
        var isDir: ObjCBool = false
        return DiskChanges.url(parent, isAtOrUnder: canonicalRoot)
            && FileManager.default.fileExists(atPath: parent.path, isDirectory: &isDir)
            && isDir.boolValue
    }

    func openContainingFolder(_ url: URL) {
        guard canOpenContainingFolder(url) else { return }
        let parent = FileNode.canonical(FileNode.canonical(url).deletingLastPathComponent())
        openFolder(parent)
    }

    func canOpenEnclosingFolder(_ url: URL) -> Bool {
        guard let root = workspace?.root else { return false }
        let canonicalRoot = FileNode.canonical(root)
        let canonical = FileNode.canonical(url)
        guard canonical != canonicalRoot else { return false }
        return canOpenContainingFolder(canonical)
    }

    func openEnclosingFolder(_ url: URL) {
        guard canOpenEnclosingFolder(url) else { return }
        openContainingFolder(url)
    }

    func canMutateFileItem(_ url: URL) -> Bool {
        guard let root = workspace?.root else { return false }
        let canonicalRoot = FileNode.canonical(root)
        let canonical = FileNode.canonical(url)
        return canonical != canonicalRoot
            && DiskChanges.url(canonical, isAtOrUnder: canonicalRoot)
            && FileManager.default.fileExists(atPath: canonical.path)
    }

    func openFolder(_ url: URL) {
        openFromView(entry(for: url, isDirectory: true))
    }

    func openInBackground(_ entries: [SmartEntry]) {
        let shown = area.shownEntries.union(pins.pinned)
        let added = entries.filter { ($0.kind == .file || $0.kind == .folder) && !shown.contains($0.id) }
        // Oldest activity last, so the rows keep selection order.
        for entry in added.reversed() { record(entry) }
        unreadEntries += added.map(\.id)
    }

    func canOpenPreFolder(main root: URL) -> Bool {
        let pre = PreFolder.url(main: root)
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: pre.path, isDirectory: &isDir) && isDir.boolValue
    }

    func openPreFolder(main root: URL) {
        let pre = PreFolder.url(main: root)
        guard canOpenPreFolder(main: root) else { return }
        openFolder(pre)
    }

    func showProblems(asPopup: Bool? = nil) {
        let entry = SmartEntry.problems(count: problems.totalCount)
        if let asPopup { open(entry, asPopup: asPopup) } else { openFromView(entry) }
    }

    func showCommitHistory(filePath: String? = nil) {
        commitHistory.filePath = filePath
        UserDefaults.standard.set(true, forKey: ChangesLayoutKeys.showsHistory)
        openFromView(git?.changes ?? .changes(count: 0))
    }

    func gitDiffEntry(for fileURL: URL) -> SmartEntry? {
        guard let repo = git, let relative = FileNode.relativePath(of: fileURL, from: repo.root),
              let change = repo.status.changes.first(where: { $0.path == relative }) else { return nil }
        let group: String
        if change.conflicted {
            group = "Conflicts"
        } else if change.worktree == "?" {
            group = "Untracked"
        } else if change.worktree != "." {
            group = "Unstaged"
        } else {
            group = "Staged"
        }
        return .gitDiff(group: group, path: change.path)
    }

    func previewAsPopup(_ url: URL) {
        previews.insert(url)
        showPopup(entry(for: url, isDirectory: false))
    }

    var terminalSidebarEntries: [SmartEntry] {
        guard workspace != nil else { return [] }
        let entries = terminals.sidebarEntries.map { entry in
            guard entry.id == SmartEntry.terminalLauncherID, let place = runPlace else { return entry }
            var copy = entry
            copy.detail = place.title
            return copy
        }
        return entries + terminalHistory.map(\.entry)
    }

    func entry(id: SmartEntry.ID) -> SmartEntry? {
        if id.hasPrefix("workspace/") { return workspaces?.sharedEntries(for: self).first { $0.id == id } }
        if id == SmartEntry.popupLauncher.id { return .popupLauncher }
        if id == SmartEntry.homeID { return workspace == nil ? .home(pinned: true) : nil }
        if id == mainEntry?.id { return mainEntry }
        if let chat = chats.session(id) { return chat.entry }
        if id == SmartEntry.chatLauncherID, workspace != nil { return .chatLauncher }
        if id == SmartEntry.planID, workspace != nil { return .plan(for: plan.document) }
        if SmartEntry.parsePlanStepID(id) != nil { return plan.stepEntry(id) }
        if id == SmartEntry.configureBuildID, workspace != nil {
            return .configureBuild(pinned: tasksCatalog.workspace.tasks.isEmpty, hasError: tasksCatalog.workspace.isMalformed)
        }
        if id == SmartEntry.terminalLauncherID, workspace != nil {
            var entry = SmartEntry.terminalLauncher
            entry.detail = runPlace?.title
            return entry
        }
        if let history = terminalHistory.first(where: { $0.id == id }) { return history.entry }
        if let session = terminals.session(id) { return session.entry }
        if let task = taskEntry(id: id) { return task }
        if id == "persistent.changes" { return .changes(count: changedFileCount) }
        if id == SmartEntry.problemsID { return .problems(count: problems.totalCount) }
        if id == SmartEntry.historyID, workspace != nil { return .history() }
        if id == SmartEntry.findID { return .find() }
        if id == SmartEntry.historyID { return .history() }
        if id == SmartEntry.settingsID { return .settings() }
        if id == SmartEntry.userGuide.id { return .userGuide }
        if let commit = commitHistory.commitEntry(id) { return commit }
        if let commit = git?.commits.first(where: { $0.id == id }) { return commit }
        if let ref = SmartEntry.HostFile(id) { return ref.entry }
        if let ref = SmartEntry.parseRunDiff(id) {
            return .runDiff(chatID: ref.chatID, reviewID: ref.reviewID, path: ref.path)
        }
        if id.hasPrefix("git-diff/") {
            let rest = id.dropFirst("git-diff/".count)
            if let slash = rest.firstIndex(of: "/") {
                let group = String(rest[..<slash])
                let path = String(rest[rest.index(after: slash)...])
                return .gitDiff(group: group, path: path)
            }
        }
        if id.hasPrefix("git-commit/") {
            let hash = String(id.dropFirst("git-commit/".count))
            return SmartEntry(id: id, kind: .commit, title: String(hash.prefix(7)), detail: hash)
        }
        if let entry = SmartEntry.branchDiff(id: id) { return entry }
        if let entry = recent.entries.first(where: { $0.id == id }) { return entry }
        // Closed from the sidebar but still in a pane's history.
        return workspace.flatMap { Self.entry(fromStoredID: id, root: $0.root) }
    }

    /// The entry for a file or folder in the project, by URL.
    func entry(for url: URL, isDirectory: Bool) -> SmartEntry {
        let root = workspace?.root
        if isDirectory {
            if let mainEntry, SmartEntry.folderID(url) == mainEntry.id { return mainEntry }
            return .folder(url, relativeTo: root)
        }
        return .file(url, relativeTo: root)
    }

    /// The sidebar badge: unsaved edits take precedence, otherwise the Git status badge.
    func decorated(_ entry: SmartEntry) -> SmartEntry {
        var entry = entry
        if entry.kind == .changes {
            let count = changedFileCount
            entry.badge = count > 0 ? .count(count) : nil
        } else if entry.kind == .file, let url = entry.url {
            if buffers[url]?.isEdited == true {
                entry.badge = .unsaved
            } else if let code = git?.badge(for: url) {
                entry.badge = .git(code)
            } else {
                entry.badge = nil
            }
        }
        return entry
    }

    // MARK: Placement

    func opensAsPopup(_ entry: SmartEntry) -> Bool {
        EntryPlacement.opensAsPopup(entry, in: area.layout, settings: settings)
    }

    /// Whether `perform` opens a popup by default, or nil for a command without a choice of placement.
    func opensAsPopup(_ command: EditorCommand) -> Bool? {
        let entry: SmartEntry
        switch command {
        case .home: entry = .home(pinned: true)
        case .settings: entry = .settings()
        case .findInFiles: entry = .find()
        case .userGuide: entry = .userGuide
        case .nextUnread:
            guard let nextUnreadEntry else { return nil }
            entry = nextUnreadEntry
        case .showHistory:
            if area.isLaunchingPopup { return true }
            entry = .history()
        // These stack on an open popup.
        case .newChat, .newFile, .showProblems, .showPlan, .newTerminal, .showTerminal:
            // From a terminal, Show Terminal goes back to where it was shown from.
            if command == .showTerminal, focusedTerminalID != nil { return nil }
            if area.popup != nil { return true }
            switch command {
            case .showProblems: entry = .problems()
            case .showPlan: entry = .plan(for: plan.document)
            case .showTerminal:
                let active = terminals.active, usable = active.filter { $0.starting?.failure == nil }
                entry = (usable.first { $0.id == lastTerminalID } ?? usable.last ?? active.last)?.entry ?? .terminalLauncher
            case .newTerminal: entry = .terminalLauncher
            // Something new is in no pane yet, so only the layout decides.
            default: return area.layout.slots.count > 1 && area.layout.availableSlot() == nil
            }
        default: return nil
        }
        return opensAsPopup(entry)
    }

    func newPopup() {
        area.openPopup(.popupLauncher)
    }

    /// A sidebar row, command bar item, explorer row, or menu command: utilities open as popups
    /// when Settings say so, 1-pane layouts replace the pane, and multi-pane layouts fill a blank
    /// or provisional slot and overflow to popups once every pane is permanent.
    func open(_ entry: SmartEntry, splitting edge: MainAreaLayout.Edge? = nil, fromSidebar: Bool = false,
              asPopup: Bool? = nil, unhide: Bool = true, provisional: Bool = true) {
        if workspaces?.route(entry.id) == true { return }
        if entry.id == SmartEntry.terminalLauncherID {
            let openAsPopup = edge == nil && (asPopup ?? opensAsPopup(entry))
            guard let host = runHost else { showTerminalOptions(asPopup: openAsPopup); return }
            newHostTerminal(on: host, splitting: edge, asPopup: openAsPopup, fromSidebar: fromSidebar,
                            sourceEntryID: SmartEntry.terminalLauncherID)
            return
        }
        guard let entry = launched(entry) else { return }
        if edge == nil, (asPopup ?? opensAsPopup(entry)) {
            showPopup(entry, fromSidebar: fromSidebar)
            return
        }
        record(entry, unhide: unhide)
        if !area.popups.isEmpty, area.popup?.entry != entry.id {
            let dismissed = area.popups.map(\.entry).filter { $0 != entry.id }
            area.closeAllPopups()
            removeEmptyChats(dismissed)
        }
        let shouldBeProvisional = (asPopup == false) ? false : provisional
        if let edge, let focused = area.layout.focusedPane {
            area.open(entry, at: .split(focused, edge))
        } else if area.popup?.entry == entry.id {
            expandPopup()
        } else {
            area.open(entry, provisional: shouldBeProvisional)
        }
    }

    func showInPlace(_ next: SmartEntry, replacing current: SmartEntry.ID) {
        if area.popup?.entry == current {
            if area.layout.pane(containing: next.id) != nil || area.popups.contains(where: { $0.entry == next.id }) {
                openLink(next)
            } else {
                record(next)
                cards.rename(current, to: next.id)
                area.replaceTopPopup(next)
            }
        } else if let pane = area.layout.pane(containing: current) {
            if let existing = area.layout.pane(containing: next.id) {
                focus(existing)
            } else {
                record(next)
                area.open(next, at: .replace(pane))
            }
        } else {
            openLink(next)
        }
    }

    /// Opens an entry from a link or list row inside a view (a Find match, a changed file, a
    /// problem, a chat link, a plan item). From a popup it stacks on the popup; from a pane it
    /// focuses an existing pane, fills another blank or provisional slot in a multi-pane layout,
    /// or opens as a popup otherwise.
    func openLink(_ entry: SmartEntry, placement: LinkPlacement = .automatic, from source: SmartEntry.ID? = nil) {
        switch placement {
        case .popup:
            if area.popup == nil, area.layout.pane(containing: entry.id) != nil {
                open(entry, asPopup: false)
            } else {
                showPopup(entry)
            }
        case .automatic:
            if area.popup == nil {
                if area.layout.pane(containing: entry.id) != nil {
                    open(entry, asPopup: false)
                } else if let target = EntryPlacement.linkPaneTarget(
                    entry,
                    in: area.layout,
                    sourcePane: source.flatMap(area.layout.pane(containing:)) ?? area.layout.focusedPane,
                    settings: settings
                ) {
                    guard let entry = launched(entry) else { return }
                    record(entry)
                    area.open(entry, at: .replace(target), provisional: true)
                } else {
                    showPopup(entry)
                }
            } else {
                showPopup(entry)
            }
        case .pane: open(entry, asPopup: false, provisional: false)
        case .split(let edge): open(entry, splitting: edge)
        }
    }

    /// A row or command inside a view (an explorer, header menu, task or chat): while a popup is
    /// open it stacks another popup (or replaces one of the same kind when `replacingSameKind` is
    /// true), so dismissing returns to the source; from a pane it opens in the layout.
    func openFromView(_ entry: SmartEntry, inPopup: Bool? = nil, replacingSameKind: Bool = false, unhide: Bool = true) {
        let stack = inPopup ?? (area.popup != nil)
        guard stack, let current = area.popup?.entry else {
            open(entry, unhide: unhide)
            return
        }
        guard let entry = launched(entry) else { return }
        if area.isLaunchingPopup, let pane = area.layout.pane(containing: entry.id) {
            let dismissed = area.popups.map(\.entry)
            area.closeAllPopups()
            removeEmptyChats(dismissed)
            focus(pane)
            return
        }
        record(entry, unhide: unhide)
        guard current != entry.id else { return }
        if area.canReplaceTopPopup(with: entry, replacingSameKind: replacingSameKind) {
            cards.rename(current, to: entry.id)
            area.replaceTopPopup(entry)
            removeEmptyChats([current])
        } else {
            area.openPopup(entry)
        }
    }

    func showPopup(_ entry: SmartEntry, fromSidebar: Bool = false, sourceEntryID: SmartEntry.ID? = nil) {
        if workspaces?.route(entry.id, perform: { owner, item in owner.showPopup(item) }) == true { return }
        if entry.id == SmartEntry.terminalLauncherID {
            guard let host = runHost else { showTerminalOptions(asPopup: true); return }
            newHostTerminal(on: host, asPopup: true, fromSidebar: fromSidebar,
                            sourceEntryID: SmartEntry.terminalLauncherID)
            return
        }
        let row = fromSidebar ? sidebarFrame(sourceEntryID ?? entry.id) : nil
        guard let entry = launched(entry) else { return }
        record(entry)
        cards.cue = .init(row: row)
        area.openPopup(entry)
        cards.cue = .init()
    }

    func beginDrag(_ entryID: SmartEntry.ID, isPopup: Bool) {
        cards.cancelTracking()
        draggingEntryID = entryID
        isDraggingPopup = isPopup
    }

    func endDrag() {
        dropTarget = nil
        draggingEntryID = nil
        isDraggingPopup = false
    }

    @discardableResult
    func drop(_ id: String, on pane: MainAreaLayout.PaneID?, zone: DropZone) -> Bool {
        defer { endDrag() }
        if workspaces?.route(id, perform: { owner, entry in
            _ = owner.drop(entry.id, on: owner.area.layout.focusedPane, zone: zone)
        }) == true { return true }
        if id == SmartEntry.terminalLauncherID {
            guard let host = runHost else { showTerminalOptions(); return false }
            guard let root = workspace?.root else { return false }
            let before = area
            let session = terminals.add(startingOn: host.id, hostName: host.name, directory: nil, branch: git?.checkedOutBranch, workingDirectory: root)
            if case .replace = zone, let pane { dismissedSlots.removeValue(forKey: pane) }
            area.drop(session.entry, on: pane, zone: zone)
            connectStartingTerminal(session.id, undo: (before, area))
            return true
        }
        guard let entry = entry(id: id).flatMap(launched) else { return false }
        if case .replace = zone, let pane { dismissedSlots.removeValue(forKey: pane) }
        record(entry)
        area.drop(entry, on: pane, zone: zone)
        return true
    }

    func closePopup() {
        let dismissedID = area.popup?.entry
        minimizing(dismissedID) { area.closePopup() }
        // A stacked popup can return to its pane, where the launch should continue.
        if let dismissedID, !area.shownEntries.contains(dismissedID),
           let start = terminals.session(dismissedID)?.starting, start.failure == nil {
            terminals.remove(dismissedID)
        }
        if let dismissedID { removeEmptyChats([dismissedID]) }
    }

    func popToPopup(id: CardPresentation.ID) {
        guard let target = cards.state.card(id), target.isPopup else { return }
        let shown = area.popups.map(\.entry)
        area.popPopups(to: target.entry)
        removeEmptyChats(shown)
    }

    func expandPopup() {
        guard !area.isLaunchingPopup else { return }
        let shown = area.popups.map(\.entry)
        area.expandPopup()
        removeEmptyChats(shown)
    }

    /// Closes a card into its sidebar row, giving up its keyboard focus first.
    private func minimizing(_ id: SmartEntry.ID?, _ change: () -> Void) {
        let focused = id.flatMap { cards.releaseFocus(of: $0) }
        // An empty chat has no row to shrink into.
        cards.cue = .init(toSidebar: id.map { !isEmptyChat($0) } ?? false)
        change()
        cards.cue = .init()
        if let id { cards.keepFocus(focused, for: id) }
    }

    /// The end of a pinch. The card it began on may have closed or been replaced since.
    func minimizeCard(_ id: CardPresentation.ID) {
        guard !isDraggingPopup, let card = cards.state.uncovered.first(where: { $0.id == id }) else { return cards.cancelTracking() }
        switch card.role {
        case .popup: closePopup()
        case .pane(let pane): minimizePane(pane)
        }
    }

    func minimizePane(_ pane: MainAreaLayout.PaneID) {
        guard let entryID = area.layout.entry(in: pane) else { return }
        dismissedSlots[pane] = DismissedSlotEntry(entryID: entryID, wasMinimized: true)
        minimizing(entryID) { area.close(pane) }
        removeEmptyChats([entryID])
    }

    func focus(_ pane: MainAreaLayout.PaneID) {
        guard area.layout.focusedPane != pane else { return }
        area.focus(pane)
        if let id = area.layout.entry(in: pane) { sidebarActivity.record(id) }
    }

    func commitProvisional(_ pane: MainAreaLayout.PaneID) {
        guard area.layout.isProvisional(pane) else { return }
        area.commitProvisional(pane)
    }

    struct ClosingPane {
        let pane: MainAreaLayout.PaneID
        let entry: SmartEntry
        let action: PaneCloseAction
        let collapseSlot: Bool
    }

    /// Closes a pane (×, ⌘W, Close Split) and ends the terminal, chat or task it shows, as on the
    /// Mac (`PaneCloseAction`). − (Minimize to Sidebar) is the way to keep it running. Edited files
    /// keep their drafts in the sidebar, so they don't ask.
    func requestClose(_ pane: MainAreaLayout.PaneID, collapseSlot: Bool = false) {
        requestClose([pane], collapseSlot: collapseSlot)
    }

    private func requestClose(_ panes: [MainAreaLayout.PaneID], collapseSlot: Bool) {
        var asking: [ClosingPane] = []
        for pane in panes {
            guard let id = area.layout.entry(in: pane), let entry = entry(id: id) else {
                close(pane, collapseSlot: collapseSlot)
                continue
            }
            let context = paneCloseContext(id)
            let closing = ClosingPane(pane: pane, entry: entry, action: .for(entry, context), collapseSlot: collapseSlot)
            if context.isLive, context.isBusy { asking.append(closing) } else { finishClosing(closing) }
        }
        if !asking.isEmpty { closingPanes = asking }
    }

    private func paneCloseContext(_ id: SmartEntry.ID) -> PaneCloseAction.Context {
        if let session = terminals.session(id) {
            // Closing a terminal that is still launching cancels the launch (`close`).
            if let start = session.starting, start.failure == nil { return .init() }
            return .init(isBusy: session.state == .busy, isLive: true)
        }
        if let chat = chats.session(id) {
            // One with nothing in it just goes away (`close`).
            return .init(isBusy: chat.isRunning, isLive: !chat.isFinished && !isEmptyChat(id))
        }
        if let run = taskRuns.run(id) { return .init(isBusy: run.isRunning, isLive: true) }
        return .init()
    }

    /// Ends what the pane shows, then closes it. Work the person was asked about is confirmed.
    func finishClosing(_ closing: ClosingPane, confirmed: Bool = false) {
        let id = closing.entry.id
        switch closing.action {
        case .endTerminal:
            closeHostTerminal(id, confirmed: confirmed, closing: closing)
        case .finishChat:
            // Its reply may have ended, or the chat been finished, while the alert was up.
            guard chats.session(id)?.isFinished == false else { return closePane(of: closing) }
            finishChat(id) { [weak self] in self?.closePane(of: closing) }
        case .resetTask, .endTaskRun:
            afterTaskStop(id) { [weak self] in
                self?.closePane(of: closing)
                self?.forgetTaskRun(id)
            }
        case .closePane, .saveOrDiscard, .reset:
            closePane(of: closing)
        }
    }

    /// Closes the pane unless it has come to show something else. `reopening` is what its restore
    /// button brings back when the entry itself is gone (a terminal's transcript).
    func closePane(of closing: ClosingPane, reopening: SmartEntry.ID? = nil) {
        let shown = area.layout.entry(in: closing.pane)
        if shown == closing.entry.id || (shown == nil && closing.collapseSlot && area.layout.isBlank(closing.pane)) {
            close(closing.pane, collapseSlot: closing.collapseSlot)
        }
        if let reopening, area.layout.isBlank(closing.pane) {
            dismissedSlots[closing.pane] = DismissedSlotEntry(entryID: reopening, wasMinimized: false)
        }
    }

    /// Runs `close` once a task on a host has stopped, or right away if it isn't running there.
    private func afterTaskStop(_ id: SmartEntry.ID, then close: @escaping () -> Void) {
        guard let remote = remoteTasks[id], taskRuns.run(id)?.isRunning == true else { return close() }
        Task { [weak self] in
            let error = await remote.stop(discardResult: true)
            guard let self, self.remoteTasks[id] === remote else { return }
            if let error, !remote.isOver {
                self.remoteTaskNotices[id] = error
                self.taskPrompt = .unconfirmedStop(remote.record)
                return
            }
            close()
        }
    }

    /// Takes a pane's entry out of the layout without ending it.
    func close(_ pane: MainAreaLayout.PaneID, collapseSlot: Bool = false) {
        let closedID = area.layout.entry(in: pane)
        area.close(pane, collapseSlot: collapseSlot)
        // A closed Find opens fresh next time, as on the Mac. Minimizing it keeps the search.
        if closedID == SmartEntry.findID { findInFiles.reset() }
        if let closedID { closedPaneDates[closedID] = Date() }
        if let closedID, !area.shownEntries.contains(closedID),
           let start = terminals.session(closedID)?.starting, start.failure == nil {
            dismissedSlots.removeValue(forKey: pane)
            terminals.remove(closedID)
            return
        }
        if let closedID, !area.shownEntries.contains(closedID), isEmptyChat(closedID) {
            dismissedSlots.removeValue(forKey: pane)
            closedPaneDates[closedID] = nil
            removeEmptyChats([closedID])
            return
        }
        if collapseSlot {
            dismissedSlots.removeValue(forKey: pane)
        } else if let closedID {
            dismissedSlots[pane] = DismissedSlotEntry(entryID: closedID, wasMinimized: false)
        }
    }

    /// The exact previous entry that left `pane` (closed or minimized), when it can still be restored here.
    func restorableEntry(for pane: MainAreaLayout.PaneID) -> BlankSlotRestoreTarget? {
        guard area.layout.isBlank(pane),
              let record = dismissedSlots[pane],
              !area.shownEntries.contains(record.entryID),
              let entry = entry(id: record.entryID) else { return nil }
        return BlankSlotRestoreTarget(entry: entry, wasMinimized: record.wasMinimized)
    }

    /// Restores the previous closed or minimized entry directly into `pane`.
    func restoreBlankSlot(_ pane: MainAreaLayout.PaneID) {
        guard area.layout.isBlank(pane),
              let record = dismissedSlots.removeValue(forKey: pane),
              !area.shownEntries.contains(record.entryID),
              let entry = entry(id: record.entryID) else { return }
        openInBlankSlot(entry, pane: pane)
    }

    /// Opens an entry directly into a specific blank slot.
    func openInBlankSlot(_ entry: SmartEntry, pane: MainAreaLayout.PaneID?) {
        if let pane {
            dismissedSlots.removeValue(forKey: pane)
            if area.layout.isBlank(pane) { area.focus(pane) }
        }
        record(entry)
        if !area.popups.isEmpty {
            let dismissed = area.popups.map(\.entry).filter { $0 != entry.id }
            area.closeAllPopups()
            removeEmptyChats(dismissed)
        }
        area.open(entry, provisional: false)
    }

    /// Active sessions (chats, tasks, terminals) and unsaved files not currently shown.
    func blankSlotActiveEntries(limit: Int = 8) -> [SmartEntry] {
        let unsavedFiles: [SmartEntry] = buffers
            .filter { $0.value.isEdited }
            .map { decorated(entry(for: $0.key, isDirectory: false)) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        return EmptyPaneActiveEntries.entries(
            chats: chats.active,
            terminals: terminals.sessions,
            taskRuns: taskRuns.runs,
            unsavedFiles: unsavedFiles,
            shownEntryIDs: area.shownEntries,
            limit: limit
        )
    }

    func split(_ edge: MainAreaLayout.Edge) {
        area.splitBlank(edge: edge)
    }

    func setSplitFraction(_ fraction: Double, for divider: SplitGeometry.Divider.ID) {
        area.setSplitFraction(fraction, for: divider)
    }

    /// Like closing each with its ×; one alert covers all that are running something.
    func closeOtherPanes() {
        guard let kept = area.layout.focusedPane else { return }
        requestClose(area.layout.slots.map(\.pane).filter { $0 != kept }, collapseSlot: true)
    }

    func resetSplitFraction(for divider: SplitGeometry.Divider.ID) {
        withAnimation(reduceMotion ? nil : Motion.spring) {
            area.resetSplitFraction(for: divider)
        }
    }

    /// Whether the header shows Back and Forward: only once the pane has somewhere to go. They show
    /// as a pair, so neither moves under the pointer when the other runs out.
    func showsHistoryButtons(in pane: MainAreaLayout.PaneID) -> Bool {
        showsPaneHeaderItem(.backForward) && [false, true].contains { forward in
            area.historySteps(in: pane, forward: forward, hidden: sidebarClose.hidden, ignoringPopups: true)
                .contains { entry(id: $0.id) != nil }
        }
    }

    func destinations(in pane: MainAreaLayout.PaneID, forward: Bool) -> [(offset: Int, title: String)] {
        area.historySteps(in: pane, forward: forward, hidden: sidebarClose.hidden).compactMap { step in
            entry(id: step.id).map { (step.offset, $0.title) }
        }
    }

    func navigate(in pane: MainAreaLayout.PaneID, offset: Int) {
        area.navigate(in: pane, offset: offset)
        if let id = area.layout.entry(in: pane), let entry = entry(id: id) { record(entry) }
    }

    /// Takes an entry out of the sidebar and the main area (a row's Close).
    /// A running task or chat, busy terminal or file with unsaved edits asks first.
    func closeEntry(_ id: SmartEntry.ID, confirmed: Bool = false) {
        // A past chat is only hidden, below; its transcript stays.
        if let chat = chats.session(id), !chat.isFinished {
            guard confirmed || !chat.isRunning else {
                closingChat = ClosingChat(id: id, title: chat.title, keepsPane: false)
                return
            }
            finishChat(id) { [weak self] in self?.removeFromLayout(id) }
            return
        }
        if terminals.session(id) != nil { return closeHostTerminal(id) }
        if !confirmed, let run = taskRuns.run(id), run.isRunning {
            taskPrompt = .closeRunning(id, label: run.title)
            return
        }
        if let file = entry(id: id), file.kind == .file, let url = file.url, buffers[url]?.isEdited == true {
            closingUnsaved = file
            return
        }
        if let url = entry(id: id)?.url { previews.remove(url) }
        hostModes[id] = nil
        afterTaskStop(id) { [weak self] in self?.closeInSidebar(id) }
    }

    /// `entry` takes over the pane, popup and pin of `id`.
    func renameInLayout(_ id: SmartEntry.ID, to entry: SmartEntry) {
        pins.rename(entry: id, to: entry.id)
        sidebarClose.rename(entry: id, to: entry.id, renamedEntry: entry)
        sidebarActivity.transfer(from: id, to: entry.id)
        if let index = unreadEntries.firstIndex(of: id) { unreadEntries[index] = entry.id }
        cards.rename(id, to: entry.id)
        area.rename(entry: id, to: entry.id)
    }

    func returnToLayout(_ previous: MainAreaState) {
        area = previous
    }

    func removeFromLayout(_ id: SmartEntry.ID) {
        area.remove(id)
        recent.remove(id)
    }

    /// A diff is titled like its file, so listing it would look like a file nobody opened. Changes and chats list diffs.
    private static func isListedWhenOpened(_ entry: SmartEntry) -> Bool { entry.kind != .diff }

    func record(_ entry: SmartEntry, unhide: Bool = true) {
        if unhide { sidebarClose.unhide(entry.id) }
        sidebarActivity.record(entry.id)
        closedPaneDates[entry.id] = nil
        unreadEntries.removeAll { $0 == entry.id }
        guard entry.id != mainEntry?.id, entry.id != "persistent.changes", entry.kind != .plan,
              entry.id != SmartEntry.homeID,
              entry.kind != .build, entry.kind != .problems, entry.kind != .chat, entry.kind != .terminal,
              Self.isListedWhenOpened(entry) else { return }
        // Store the raw entry. Only the sidebar applies pin overrides and live badges.
        var raw = entry
        raw.isPersistent = false
        raw.badge = nil
        recent.record(raw, preserving: area.shownEntries.union(pins.pinned).union(unreadEntries))
        if entry.kind == .file, let url = entry.url { load(url) }
    }

    // MARK: Commands

    /// Window commands the iPad offers, with the Mac's titles and shortcuts.
    static let menuCommands: [EditorCommand] = [
        .home, .save, .togglePreview, .close, .closeSplit, .expandPopup, .splitRight, .splitLeft, .splitAbove, .splitBelow,
        .resetSplitSizes, .newChat, .newTerminal, .newTerminalWithOptions, .showTerminal, .clearTerminal, .clearTerminalScrollback,
        .newFile, .newFolder, .openFolder, .newWorkspace, .closeOtherPanes, .showProblems,
        .find, .findAndReplace, .findInFiles, .findNext, .findPrevious, .findSelection, .showHistory, .nextUnread, .settings, .userGuide
    ] + PlanModel.menuGroups.flatMap(\.self)

    /// The commands that can have a shortcut here, and where one can apply.
    static let shortcutCommands = menuCommands + [.unifiedInput]
    static let shortcutScopes = KeyScope.allCases.filter { $0 != .inputBox && $0 != .sidebar }

    func available(_ command: EditorCommand) -> Bool {
        let layout = area.layout
        switch command {
        case .home: return workspace == nil
        case .newWorkspace: return workspaces?.canCreate == true
        case .settings, .unifiedInput, .userGuide, .openFolder: return true
        case .togglePreview:
            if let file = area.activeEntry.flatMap({ SmartEntry.HostFile($0) }) { return canPreviewText(URL(filePath: file.path)) }
            return activeURL.map { canPreview($0) } ?? false
        case .save:
            guard let id = area.activeEntry, let url = entry(id: id)?.url else { return false }
            return buffers[url]?.isEdited == true && buffers[url]?.canWrite == true
        case .close: return area.popup != nil || layout.focusedPane.map { !layout.isBlank($0) || layout.slots.count > 1 } == true
        case .closeSplit, .closeOtherPanes: return layout.focusedPane != nil && layout.slots.count > 1
        case .expandPopup: return area.popup != nil && !area.isLaunchingPopup
        case .splitRight, .splitLeft, .splitAbove, .splitBelow: return workspace != nil
        case .resetSplitSizes: return !layout.splitFractions.isEmpty
        case .newChat, .newTerminal, .newTerminalWithOptions, .showTerminal, .findInFiles, .showHistory,
             .newFile, .newFolder, .showProblems: return workspace != nil
        case .clearTerminal, .clearTerminalScrollback: return focusedTerminalID != nil
        case .find, .findNext, .findPrevious: return activeFind != nil
        case .findAndReplace: return activeFind?.supportsReplace == true
        case .findSelection: return activeFind?.supportsUseSelectionForFind == true
        case .nextUnread: return nextUnreadEntry != nil
        default: return plan.commandContext.allows(command)
        }
    }

    /// `asPopup` is the placement a shortcut asks for; nil uses the default.
    func perform(_ command: EditorCommand, asPopup: Bool? = nil) {
        guard available(command) else { return }
        switch command {
        case .home: open(.home(pinned: true), asPopup: asPopup)
        case .togglePreview:
            if let id = area.activeEntry, let file = SmartEntry.HostFile(id) {
                hostModes[id] = (hostModes[id] ?? file.defaultMode) == .hostPreview ? .hostFile : .hostPreview
            } else if let activeURL {
                previews.formSymmetricDifference([activeURL])
            }
        case .save:
            if let id = area.activeEntry, let url = entry(id: id)?.url { save(url) }
        case .close:
            if area.popup != nil { closePopup() } else if let pane = area.layout.focusedPane { requestClose(pane) }
        case .closeSplit:
            if let pane = area.layout.focusedPane { requestClose(pane, collapseSlot: true) }
        case .closeOtherPanes: closeOtherPanes()
        case .expandPopup: expandPopup()
        case .splitRight: split(.right)
        case .splitLeft: split(.left)
        case .splitAbove: split(.top)
        case .splitBelow: split(.bottom)
        case .resetSplitSizes:
            withAnimation(reduceMotion ? nil : Motion.spring) { area.resetAllSplitFractions() }
        case .unifiedInput: commandPalette.open()
        case .newChat:
            if let asPopup { open(addChat().entry, asPopup: asPopup) } else { newChat() }
        case .newTerminal: newTerminal(asPopup: asPopup)
        case .newTerminalWithOptions: showTerminalOptions()
        case .newWorkspace: workspaces?.newWorkspace()
        case .showTerminal: showTerminal(asPopup: asPopup)
        case .clearTerminal: if let id = focusedTerminalID { clearTerminalScreen(id) }
        case .clearTerminalScrollback: if let id = focusedTerminalID { clearTerminalScrollback(id) }
        case .newFile: if let folder = newItemFolder { begin(.file, at: folder, asPopup: asPopup) }
        case .newFolder: if let folder = newItemFolder { begin(.folder, at: folder) }
        case .openFolder: beginChoosingFolder()
        case .showProblems: showProblems(asPopup: asPopup)
        case .find: activeFind?.presentFind(query: nil)
        case .findAndReplace: (activeFind as? TextFindController)?.presentReplace()
        case .findNext: activeFind?.findNext()
        case .findPrevious: activeFind?.findPrevious()
        case .findSelection: activeFind?.useSelectionForFind()
        case .findInFiles:
            if let selected = selectionForFindInFiles, selected != findInFiles.queryText {
                findInFiles.queryText = selected
                findInFiles.scheduleSearch(in: self, immediate: true)
            }
            open(.find(), asPopup: asPopup)
            findInFiles.focusRequest += 1
        case .showHistory: showHistory(asPopup: asPopup)
        case .settings: open(.settings(), asPopup: asPopup)
        case .nextUnread: if let nextUnreadEntry { open(nextUnreadEntry, asPopup: asPopup) }
        case .userGuide:
            guide.filter = ""
            open(.userGuide, asPopup: asPopup)
        case .showPlan where asPopup != nil: open(.plan(for: plan.document), asPopup: asPopup)
        default: plan.perform(command)
        }
    }

    // MARK: Layout (per device)

    func chatDraftsURL(_ id: Identity<Workspace>) -> URL {
        layoutsFolder.appending(path: "\(id.value.uuidString).drafts.json")
    }

    func layoutURL(_ id: Identity<Workspace>) -> URL {
        layoutsFolder.appending(path: "\(id.value.uuidString).json")
    }

    private struct StoredLayout: Codable {
        /// The project folder's path when saved. iPadOS can move the app's container (a
        /// reinstall), so entries saved under another root are moved under the current one.
        var root: String
        var area: MainAreaState
        /// Recent entry IDs, most recent first.
        var recent: [String]
        var pinned: [String]
        var unpinned: [String]
        /// Nil until the person moves a pinned entry.
        var persistentOrder: [String]?
        var hidden: [String]
        var unread: [String]
        var selectedTask: String?
    }

    /// Reads this device's layout for the project, keeping only entries that still exist.
    private func restoreLayout(_ id: Identity<Workspace>) {
        isRestoring = true
        defer { isRestoring = false }
        commandPalette.isOpen = false
        guard let workspace,
              let stored = Self.readLayout(layoutURL(id), root: FileNode.canonical(workspace.root).path) else {
            area = MainAreaState()
            recent = RecentFiles()
            return
        }
        selectedTaskLabel = stored.selectedTask
        var restored = RecentFiles()
        for id in stored.recent.reversed() {
            if let entry = Self.entry(fromStoredID: id, root: workspace.root), Self.isListedWhenOpened(entry) {
                restored.record(entry, preserving: stored.area.shownEntries.union(stored.pinned).union(stored.unread))
                sidebarActivity.record(entry.id)
            }
        }
        func keepPin(_ id: String) -> Bool {
            MainAreaStore.exists(id)
        }
        pins = SidebarPins(pinned: stored.pinned.filter(keepPin), unpinned: Set(stored.unpinned),
                           order: (stored.persistentOrder ?? []).filter(keepPin))
        sidebarClose = SidebarClose(hidden: Set(stored.hidden.filter { MainAreaStore.exists($0) }))
        unreadEntries = stored.unread.filter { restored.index(of: $0) != nil }
        recent = restored
        var area = stored.area
        area.prune { id in
            id == mainEntry?.id || chats.session(id) != nil || terminals.session(id) != nil
                || terminalHistory.contains { $0.id == id } || id == SmartEntry.historyID
                || id == "persistent.changes" || id == SmartEntry.planID
                || plan.stepEntry(id) != nil || restored.entries.contains { $0.id == id }
                || Self.entry(fromStoredID: id, root: workspace.root)?.kind == .diff
        }
        self.area = area
        for entry in recent.entries where area.shownEntries.contains(entry.id) {
            if entry.kind == .file, let url = entry.url { load(url) }
        }
    }

    private static func readLayout(_ url: URL, root: String) -> StoredLayout? {
        guard let data = try? Data(contentsOf: url),
              var stored = try? JSONDecoder().decode(StoredLayout.self, from: data) else { return nil }
        if stored.root != root, var text = String(data: data, encoding: .utf8) {
            for kind in ["file:", "folder:"] {
                text = text.replacingOccurrences(of: "\"\(kind)\(stored.root)", with: "\"\(kind)\(root)")
            }
            guard let moved = try? JSONDecoder().decode(StoredLayout.self, from: Data(text.utf8)) else { return nil }
            stored = moved
        }
        return stored
    }

    private static func entry(fromStoredID id: String, root: URL) -> SmartEntry? {
        if id == "persistent.changes" { return .changes(count: 0) }
        if id == SmartEntry.findID { return .find() }
        if id == SmartEntry.historyID { return .history() }
        if id == SmartEntry.settingsID { return .settings() }
        if id == SmartEntry.userGuide.id { return .userGuide }
        if let ref = SmartEntry.HostFile(id) { return ref.entry }
        if let ref = SmartEntry.parseRunDiff(id) {
            return .runDiff(chatID: ref.chatID, reviewID: ref.reviewID, path: ref.path)
        }
        if id.hasPrefix("git-diff/") {
            let rest = id.dropFirst("git-diff/".count)
            if let slash = rest.firstIndex(of: "/") {
                return .gitDiff(group: String(rest[..<slash]), path: String(rest[rest.index(after: slash)...]))
            }
        }
        if id.hasPrefix("git-commit/") {
            let hash = String(id.dropFirst("git-commit/".count))
            return SmartEntry(id: id, kind: .commit, title: String(hash.prefix(7)), detail: hash)
        }
        if let entry = SmartEntry.branchDiff(id: id) { return entry }
        let isFolder = id.hasPrefix("folder:")
        guard isFolder || id.hasPrefix("file:") else { return nil }
        let url = URL(filePath: String(id.drop { $0 != ":" }.dropFirst()))
        guard url.path.hasPrefix(FileNode.canonical(root).path + "/"),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return isFolder ? .folder(url, relativeTo: root) : .file(url, relativeTo: root)
    }

    private func saveLayout() {
        guard !isRestoring, let id = workspace?.id, folder != nil else { return }
        guard let root = workspace.map({ FileNode.canonical($0.root).path }) else { return }
        let stored = StoredLayout(root: root, area: area, recent: recent.entries.map(\.id), pinned: pins.pinned,
                                  unpinned: pins.unpinned.sorted(), persistentOrder: pins.order.isEmpty ? nil : pins.order,
                                  hidden: sidebarClose.hidden.sorted(), unread: unreadEntries, selectedTask: selectedTaskLabel)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        do {
            try FileManager.default.createDirectory(at: layoutsFolder, withIntermediateDirectories: true)
            try encoder.encode(stored).write(to: layoutURL(id), options: .atomic)
        } catch {
            message = "Couldn’t save the layout: \(error.localizedDescription)"
        }
    }

    @Published var fileAction: ProjectFileAction?
    var actionURL: URL?
    /// The placement a New File shortcut asks for; nil uses the default.
    private var actionAsPopup: Bool?
    @Published var actionName = ""

    /// Where New File and New Folder create: the focused folder, beside the focused file, or in the project's folder.
    private var newItemFolder: URL? {
        guard let root = workspace?.root else { return nil }
        guard let entry = area.activeEntry.flatMap(entry(id:)), let url = entry.url else { return root }
        // The project's own folder can't be changed, but its explorer may show a subfolder.
        if entry.kind.showsExplorer, let folder = explorer(for: url)?.activeFolder,
           folder == FileNode.canonical(root) || canMutateFileItem(folder) { return folder }
        return entry.kind == .file && canMutateFileItem(url) ? url.deletingLastPathComponent() : root
    }

    func begin(_ action: ProjectFileAction, at url: URL, asPopup: Bool? = nil) {
        actionURL = url
        actionAsPopup = asPopup
        actionName = action == .rename ? url.lastPathComponent : ""
        if action == .duplicate { apply(action) }
        else { fileAction = action }
    }

    func apply(_ action: ProjectFileAction) {
        guard let url = actionURL, let workspace else { return }
        let name = actionName, asPopup = actionAsPopup
        if action == .trash, buffers.contains(where: { DiskChanges.url($0.key, isAtOrUnder: url) && $0.value.isEdited }) {
            message = "Save your edits before moving this item to the Trash."
            return
        }
        Task {
            let result = await Task.detached {
                Result { try action.perform(at: url, name: name, in: workspace) }
            }.value
            guard self.workspace?.id == workspace.id else { return }
            do {
                let destination = try result.get()
                if action == .rename {
                    followRename(from: url, to: destination)
                } else if action == .trash {
                    for entry in recent.entries {
                        guard let path = entry.url, DiskChanges.url(path, isAtOrUnder: url),
                              buffers[path]?.isEdited != true else { continue }
                        previews.remove(path)
                        removeFromLayout(entry.id)
                        pins.remove(entry.id)
                        sidebarClose.remove(entry.id)
                        unreadEntries.removeAll { $0 == entry.id }
                        buffers[path] = nil
                        fileStates[path] = nil
                        reads[path] = nil
                    }
                }
                refreshContents()
                if action == .file {
                    let entry = entry(for: destination, isDirectory: false)
                    if let asPopup { open(entry, asPopup: asPopup) } else { openFromView(entry) }
                }
            } catch { message = error.localizedDescription }
        }
    }

    private func followRename(from url: URL, to destination: URL) {
        let changes = FileOperations.renameChanges(from: url, to: destination)
        for old in recent.entries {
            guard let path = old.url, let moved = changes.destination(of: path), moved != path else { continue }
            let new = entry(for: moved, isDirectory: old.kind == .folder)
            recent.replace(old.id, with: new)
            renameInLayout(old.id, to: new)
        }
        for path in Set(fileStates.keys).union(buffers.keys) {
            guard let moved = changes.destination(of: path), moved != path else { continue }
            reads[path] = nil
            if buffers[moved]?.isEdited != true { buffers[moved] = buffers.removeValue(forKey: path) }
            fileStates[moved] = fileStates.removeValue(forKey: path)
        }
        // An explorer of a renamed folder is made anew under its new name.
        explorers = explorers.filter { changes.destination(of: $0.key) == nil }
        for explorer in explorers.values { explorer.apply(changes) }
    }

    // MARK: Folders

    /// One explorer per folder, kept so its expanded folders and view survive switching entries.
    private(set) var explorers: [URL: FileExplorerModel] = [:]

    func explorer(for folder: URL) -> FileExplorerModel? {
        let folder = FileNode.canonical(folder)
        if let explorer = explorers[folder] { return explorer }
        guard let workspace else { return nil }
        let explorer = FileExplorerModel(root: folder, mode: .tree) { try CoordinatedFiles.children(of: $0, in: workspace) }
        explorers[folder] = explorer
        return explorer
    }

    // MARK: Files

    func retry(_ url: URL) { load(url, force: true) }

    /// A file pane appearing (a restored layout, Back or Forward): reads the file unless it is
    /// already read or loading.
    func ensureLoaded(_ url: URL) {
        if fileStates[url] == nil { load(url) }
    }

    func download(_ url: URL) {
        do { try CoordinatedFiles.startDownloading(url) } catch { message = error.localizedDescription }
    }

    private func load(_ url: URL, force: Bool = false) {
        guard let workspace else { return }
        if buffers[url] != nil, !force, fileStates[url] != nil {
            fileStates[url] = .open
            return
        }
        if case .loading? = fileStates[url], !force { return }
        reads[url] = nil
        if CoordinatedFiles.availability(of: url) == .notDownloaded {
            if buffers[url]?.isEdited == true {
                fileStates[url] = .open
                message = "“\(url.lastPathComponent)” isn’t downloaded. Your draft is still open."
                return
            }
            buffers[url] = nil
            // Reading would wait for a download that can't happen offline.
            fileStates[url] = .unavailable(message: "“\(url.lastPathComponent)” isn’t downloaded to this iPad.", canDownload: true)
            return
        }
        let request = UUID()
        reads[url] = request
        if buffers[url] == nil, FilePreviewCatalog.builtIn.isBinaryPreviewFile(url) {
            // A refresh keeps the preview on screen, and reloads it only if the file changed.
            if fileStates[url] == nil { fileStates[url] = .loading }
            Task {
                let result = await Task.detached {
                    Result {
                        guard try workspace.access(to: url, in: workspace.id).contains(.read) else { throw CocoaError(.fileReadNoSuchFile) }
                        return Self.modificationDate(of: url)
                    }
                }.value
                guard reads[url] == request else { return }
                reads[url] = nil
                switch result {
                case .success(let modified): fileStates[url] = .preview(modified: modified)
                case .failure(let error): fileStates[url] = .unavailable(message: error.localizedDescription, canDownload: false)
                }
            }
            return
        }
        if buffers[url] == nil { fileStates[url] = .loading }
        let bookmark = buffers[url]?.bookmark
        Task {
            let result = await Task.detached { () -> Result<(URL, Buffer), Error> in
                Result {
                    var target = url
                    var stale = false
                    if let bookmark, !FileManager.default.fileExists(atPath: url.path),
                       let resolved = try? URL(resolvingBookmarkData: bookmark, options: .withoutUI,
                                               relativeTo: nil, bookmarkDataIsStale: &stale),
                       (try? workspace.relativePath(of: resolved)) != nil {
                        target = FileNode.canonical(resolved)
                    }
                    let access = try workspace.access(to: target, in: workspace.id)
                    let disk = try CoordinatedFiles.read(target)
                    return (target, Buffer(text: disk.text, saved: disk, canWrite: access.contains(.write),
                                           bookmark: try? target.bookmarkData()))
                }
            }.value
            guard reads[url] == request else { return }
            reads[url] = nil
            if case .failure = result, buffers[url]?.isEdited == true {
                fileStates[url] = .open
                message = "“\(url.lastPathComponent)” is unavailable. Your draft is still open. Copy it or save to restore the file."
                return
            }
            switch result {
            case .success(let (target, fresh)):
                if target != url {
                    guard buffers[target]?.isEdited != true else {
                        message = "The new location also has unsaved edits. Both drafts were kept."
                        return
                    }
                    followRename(from: url, to: target)
                }
                fileStates[target] = .open
                if let draft = buffers[target],
                   case .conflict = DiskSync.reconcile(known: draft.saved.digest, text: draft.text,
                                                       hasUnsavedEdits: draft.isEdited, disk: .text(fresh.saved)) {
                    conflict = target
                } else if buffers[target]?.isEdited != true || buffers[target]?.text == fresh.text {
                    buffers[target] = fresh
                }
            case .failure(TextFile.ReadError.unsupportedEncoding):
                buffers[url] = nil
                // An installed app may preview its own format.
                if QLPreviewController.canPreview(url as NSURL) {
                    fileStates[url] = .preview(modified: Self.modificationDate(of: url))
                    return
                }
                fileStates[url] = .unavailable(message: "“\(url.lastPathComponent)” isn’t a text file Pre can open.", canDownload: false)
            case .failure(let error):
                buffers[url] = nil
                fileStates[url] = .unavailable(message: error.localizedDescription, canDownload: false)
            }
        }
    }

    nonisolated private static func modificationDate(of url: URL) -> Date? {
        // A new URL, since one that was read before can return its cached date.
        (try? URL(filePath: url.path).resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    func binding(for url: URL) -> Binding<String> {
        Binding(get: { self.buffers[url]?.text ?? "" },
                set: { self.buffers[url]?.text = $0 })
    }

    /// Saves a file. `force` replaces whatever is on disk (after a conflict).
    func save(_ url: URL, force: Bool = false) {
        Task { _ = await saveAsync(url, force: force) }
    }

    /// Saves a file and returns true once the write succeeds (or nothing needed saving).
    @discardableResult
    func saveAsync(_ url: URL, force: Bool = false) async -> Bool {
        guard let buffer = buffers[url], buffer.isEdited || force else { return true }
        let text = buffer.text
        let format = buffer.saved.format
        let expected = force ? nil : buffer.saved.digest
        let result = await Task.detached {
            Result { try CoordinatedFiles.write(text, format: format, to: url, replacing: expected) }
        }.value
        switch result {
        case .success(let digest):
            reads[url] = nil
            revision += 1
            editRanks[entry(for: url, isDirectory: false).id] = revision
            buffers[url]?.saved = DiskText(text: text, format: format, digest: digest)
            refreshGit()
            // tasks.json, which its workspaces share, or a build file may have changed the project's tasks.
            for model in workspaces?.all ?? [self] { model.reloadTasks() }
            reloadPlanAfterSave(url)
            return true
        case .failure(CoordinatedFileError.changedOnDisk):
            conflict = url
            return false
        case .failure(let error):
            message = "Couldn’t save “\(url.lastPathComponent)”. Your changes are still here. \(error.localizedDescription)"
            return false
        }
    }

    /// Drops the draft and reads the file again.
    func reload(_ url: URL) {
        buffers[url] = nil
        load(url, force: true)
    }

    func dropFileState(at url: URL) {
        buffers[url] = nil
        fileStates[url] = nil
        reads[url] = nil
    }
}
#endif

#if os(iOS)
extension IPadModel: CheckoutModel {
    var checkoutRoot: URL? { workspace?.root }
    var checkoutProblem: String? { gitRepositoryError }
    var checkoutHasEdits: Bool { buffers.values.contains(where: \.isEdited) }
    var checkoutBusy: Bool {
        chats.sessions.contains { $0.isRunning } || !taskRuns.running.isEmpty ||
        terminals.sessions.contains { $0.state == .busy } || switchingBranch != nil
    }
    var checkoutEntries: [SmartEntry] {
        let unread = Set(unreadEntries)
        let files = recent.entries.map { entry in
            var file = entry
            file.isUnread = unread.contains(entry.id)
            return file
        }
        return (files + chats.sidebarEntries + terminalSidebarEntries + taskRuns.runs.map(\.entry))
            .filter { !sidebarClose.hidden.contains($0.id) }
    }
    func bindWorkspace(_ id: UUID) {
        hostBranches?.workspaceID = id
        hostBranches?.projectName = projectName
    }
    func openCheckoutEntry(_ entry: SmartEntry) { open(entry, asPopup: false) }
    func loadCheckout(_ url: URL, id: UUID) throws -> IPadModel {
        #if canImport(PreGit)
        if let root = checkoutRoot { try GitRepository.reconnectWorkspace(at: url, project: root) }
        #endif
        let child = IPadModel(projects: projects)
        child.linkedCheckout = try LocalWorkspace(root: url, id: Identity(id))
        child.folder = folder
        child.selectedProject = selectedProject
        child.settings = settings
        child.hosts = hosts
        child.workspaces = workspaces
        projects.windows.add(child)
        child.loadWorkspace(Identity(id))
        child.cards.window.isHidden = true
        return child
    }
    func addCheckout(_ url: URL, branch: String, start: String?) async throws {
        #if canImport(PreGit)
        guard let root = checkoutRoot else { throw GitServiceError.refused("Open a project first.") }
        try await Task.detached {
            try GitRepository.open(at: root).addWorkspace(at: url, branch: branch, start: start)
        }.value
        #else
        throw GitServiceError.refused("Embedded Git is unavailable.")
        #endif
    }
    func removeCheckout(_ url: URL) async throws {
        #if canImport(PreGit)
        guard let root = checkoutRoot else { throw GitServiceError.refused("Open a project first.") }
        try await Task.detached { try GitRepository.open(at: root).removeWorkspace(at: url) }.value
        #else
        throw GitServiceError.refused("Embedded Git is unavailable.")
        #endif
    }
    func discardCheckout(_ url: URL) async throws {
        #if canImport(PreGit)
        guard let root = checkoutRoot else { throw GitServiceError.refused("Open a project first.") }
        try await Task.detached { try GitRepository.discardWorkspace(at: url, project: root) }.value
        #else
        throw GitServiceError.refused("Embedded Git is unavailable.")
        #endif
    }
    func offerHostRemoval(_ id: UUID, name: String, removed: URL) async {
        guard let root = checkoutRoot else { return }
        await hostBranches?.offerWorkspaceDeletion(id, name: name, removed: removed, repository: root)
    }
    func refreshCheckout() { refreshGit() }
    func closeCheckout() { disconnect() }
    func windowSettled() { cards.window.navigationBar?.isUserInteractionEnabled = true }
    func adoptWindow(from previous: IPadModel) {
        // Its panes stay in the window, so they'd keep the keyboard too.
        previous.cards.window.canvas?.window?.endEditing(true)
        // Until the toolbar follows, its buttons would act on the previous workspace.
        previous.cards.window.navigationBar?.isUserInteractionEnabled = false
        previous.cards.window.isHidden = true
        cards.window.isHidden = false
        if columnVisibility != previous.columnVisibility { columnVisibility = previous.columnVisibility }
        // The toolbar picks what fits by this, before the first layout here reports it.
        if canvasFrame.isEmpty { canvasFrame = previous.canvasFrame }
        if cards.window.isFullScreen != previous.cards.window.isFullScreen {
            cards.window.isFullScreen = previous.cards.window.isFullScreen
        }
        // The sidebar's list outlives the switch, so it doesn't release this itself.
        previous.holdSidebarOrder(false)
    }
}
#endif
