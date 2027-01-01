import Combine
import EditorCore
import PreHostUI
import PreWorkspaceUI
import SwiftUI

/// Per-window state. `@State` is a macro in the macOS 27 SDK and the Command Line Tools ship
/// no SwiftUI macro plugin, so window state lives in an `ObservableObject` held by `@StateObject`.
/// It is also the focused scene object that the File and Go menus act on.
@MainActor
final class WorkspaceWindowModel: ObservableObject {
    /// The main folder (the scene's value, restored with the window) and reference folders.
    @Published private(set) var folders = WindowFolders() { didSet { updateWatcher() } }
    /// Watches the main and reference folders, so explorers, entries and buffers follow disk.
    @Published var git: GitWorkspace? {
        didSet {
            reconcileMerge(previous: oldValue)
            workspaces?.gitChanged(in: self, from: oldValue)
            gitRevision += 1
            guard oldValue?.root != git?.root else {
                // Amend was meant for the commit that was HEAD.
                if commitOptions.amend, oldValue?.status.oid != git?.status.oid
                    || oldValue?.status.branch != git?.status.branch {
                    setAmend(false)
                }
                reconcileAutoCommitMessage()
                return
            }
            commitMessageTask?.cancel()
            commitMessageTask = nil
            isGeneratingCommitMessage = false
            clearAutoCommitMessage()
            fileModes.removeAll()
            repositoryWatcher?.stop()
            repositoryWatcher = nil
            if let root = git?.root, let mainFolder,
               root.resolvingSymlinksInPath().path != mainFolder.resolvingSymlinksInPath().path {
                repositoryWatcher = FolderWatcher(folders: [root]) { [weak self] _ in self?.refreshGit() }
            }
        }
    }
    private var repositoryWatcher: FolderWatcher?
    @Published var gitProblem = ""
    /// Git's message from the last user-requested Git command that failed.
    @Published var gitActionError: String?
    @Published var branchMerge: BranchMerge?
    /// The message typed in the Changes view, kept while the view comes and goes.
    @Published var commitMessage = ""
    @Published var isCommitting = false
    @Published var isGeneratingCommitMessage = false
    var commitMessageTask: Task<Void, Never>?
    @Published var suggestedCommitMessage: String?
    @Published var isAutoGeneratingCommitMessage = false
    var autoCommitMessageTask: Task<Void, Never>?
    var suggestedCommitMessageKey: CommitSuggestionContextKey?
    var autoCommitMessageInFlightKey: CommitSuggestionContextKey?
    var promoteAutoCommitMessage = false
    var pendingAutoCommitMessageAfterAgentEdit = false
    /// Scope, amend and the options menu. The scope is remembered across windows and
    /// launches; the rest is kept for the window's session.
    @Published var commitOptions = CommitOptions.remembered {
        didSet {
            commitOptions.remember()
            reconcileAutoCommitMessage()
        }
    }
    /// The commit Pre just made, while it can still be undone.
    @Published var lastCommit: MadeCommit?
    /// The message the Amend checkbox filled in, so unchecking can take it back out.
    var amendPrefill: String?
    /// The merge message filled in when a pull stopped on a conflict.
    var mergePrefill: String?
    /// "Fetching…", "Pulling…" or "Pushing…" while one runs; one remote command at a time.
    @Published var remoteAction: String?
    /// The branch being checked out, until `git` shows it.
    @Published var switchingBranch: String?
    var gitRevision = 0
    var gitRefresh: Task<Void, Never>?
    /// Something changed since the running refresh began reading.
    var gitRefreshPending = false
    /// GitHub state for the selected remote: gh access and the current branch's pull request.
    @Published var gitHub = GitHubState()
    var gitHubRefresh: Task<Void, Never>?
    /// Repository pull requests and issues for the GitHub pane, loaded on demand.
    @Published var gitHubLists = GitHubListsState()
    var gitHubListsRefresh: Task<Void, Never>?
    /// Create Pull Request fields per branch, kept until gh creates the pull request.
    @Published var pullRequestDrafts: [String: GitHubPullRequestDraft] = [:]
    @Published var isCreatingPullRequest = false
    @Published var isDraftingPullRequest = false
    @Published var pullRequestError: String?
    @Published var showsCreatePullRequest = false
    /// The pull request checks popover, and the check whose log it shows (nil: the list).
    @Published var showsPullRequestChecks = false
    @Published var shownCheckID: String?
    /// Failed-step logs of GitHub Actions jobs, by job ID, fetched when first shown.
    @Published var checkLogs: [String: CheckLogState] = [:]
    /// The review thread currently highlighted/expanded in a file editor, if any.
    @Published var focusedReviewThreadID: String?
    /// One-shot request (thread ID) for the file's header comments button to open its popover.
    @Published var reviewCommentsRequest: String?
    /// Whether resolved PR review threads are shown alongside unresolved ones.
    @Published var showResolvedReviewComments = false
    /// Inline New Worktree form state for the Worktrees view (PLAN step 15).
    let worktreeCreationState = WorktreeCreationState()
    /// Opens a folder in its own window (or focuses its existing window), injected from SwiftUI environment.
    var chooseMainFolder: (() -> Void)?
    var expandPresentedPopup: (() -> Void)?
    var openWindowHandler: ((URL) -> Void)?

    @Published var fileModes: [SmartEntry.ID: FileViewMode] = [:]
    /// Zoom of file previews in panes and popups (View › Zoom In / Zoom Out / Reset Zoom).
    let previewZooms = PreviewZoomStore()
    /// Running terminals, listed as persistent terminal-session entries (PLAN step 13).
    @Published var terminalHistory: [TerminalHistory] = []
    @Published var terminalHistoryError: String?
    @Published var terminals = TerminalSessions()
    /// Chats: active ones are persistent entries, finished ones past chats (PLAN step 17).
    @Published var chats = ChatSessions()
    /// The project plan, shown as the persistent Plan entry (PlanUI.swift).
    let plan = PlanModel()
    var chatTasks: [SmartEntry.ID: Task<Void, Never>] = [:]
    /// AFM chat titles waiting for the pointer and keyboard focus to leave the sidebar.
    var pendingTerminalTitles: [String: String] = [:]
    var pendingChatTitles: [SmartEntry.ID: String] = [:]
    /// Where a running chat turn takes approval answers.
    var chatControls: [SmartEntry.ID: ChatTurnControl] = [:]
    /// Chat turns running on hosts, by chat.
    var remoteChats: [SmartEntry.ID: RemoteChat] = [:]
    /// What each host chat's connection is doing, for its status line.
    @Published var remoteChatStates: [SmartEntry.ID: RemoteTask.State] = [:]
    /// The plan access each host chat was given, kept while Pre runs so its agent stays open between messages.
    var chatPlanTokens: [SmartEntry.ID: UUID] = [:]
    /// Chats whose last turn on a host is over while its changes are still being fetched.
    @Published var loadingHostChanges: Set<SmartEntry.ID> = []
    /// Running inline auto-reviews from `RunReviewCard` ("Review in…" auto mode), keyed by `RunReview.id`.
    var reviewTasks: [UUID: Task<Void, Never>] = [:]
    /// The same on hosts: those being started, and those running (HostRunReviews.swift).
    var reviewStarts: [UUID: Task<Void, Never>] = [:]
    var remoteReviews: [UUID: RemoteChat] = [:]
    /// Controls for running inline auto-reviews, keyed by `RunReview.id`.
    var reviewControls: [UUID: ChatTurnControl] = [:]
    /// Pending approval request from an inline auto-review, keyed by `RunReview.id`.
    @Published var reviewApprovals: [UUID: AgentApprovalRequest] = [:]
    /// Each running writable turn's pre-run snapshot and the paths its agent reported editing (step 20b).
    var runStarts: [SmartEntry.ID: RunStart] = [:]
    /// Where a provider holds an Allow for Session, so a later run may change files without asking.
    var sessionGrantScopes: Set<SessionGrantScope> = []
    /// Long-lived agent processes shared by this window's chats (PLAN step 19d), one per provider.
    var agentConnections: [AgentProvider: any AgentProcessConnection] = [:]
    /// Background commands and agents running in Claude's sessions, by session ID.
    @Published var claudeBackgroundTasks: [String: [String]] = [:]
    var lastChatSelection: ChatAttachment?
    var chatComposers: [SmartEntry.ID: ChatComposer] = [:]
    /// Hands-free voice loop controller scoped to one active chat pane per window.
    lazy var chatVoice = ChatVoiceController(window: self)
    /// The chat whose composer has keyboard focus, so pasting an image attaches it there.
    var imagePasteChat: SmartEntry.ID?
    /// What `.pre/chats/` holds, per chat, so only changed chats are rewritten.
    var savedChats: [SmartEntry.ID: ChatSession] = [:]
    /// Tracks idle minimized chats waiting for auto-archive, and the single timer for the next due chat.
    let chatArchive = ChatArchiveScheduler()
    /// Bundled, global, and workspace skills (PLAN step 19c), plus each CLI's own skills.
    @Published private(set) var skillCatalog = SkillCatalog.bundled
    /// Codex's own skills from `skills/list`, once fetched for `codexSkillsFolder`.
    var codexNativeSkills: [AgentSkill]?
    var codexSkillsFolder: URL?
    var codexSkillsTask: Task<Void, Never>?
    /// Chooses the bundled Help passage for chat questions about Pre.
    lazy var helpSelector = HelpContextSelector(
        folder: Bundle.main.resourceURL?.appendingPathComponent("Help") ?? URL(fileURLWithPath: "/nonexistent"))
    /// Each terminal's view and PTY, kept for the session's lifetime.
    var terminalControllers: [SmartEntry.ID: TerminalController] = [:]
    /// The terminal that last had keyboard focus, which Show Terminal (⌘J) brings back.
    var lastTerminalID: SmartEntry.ID?
    /// Where Show Terminal came from, so pressing it again in the terminal goes back there.
    var showTerminalReturn: (entry: SmartEntry.ID, responder: NSResponder?)?
    /// Environment additions a command terminal was started with, for Rerun.
    var commandAdditions: [SmartEntry.ID: [String: String]] = [:]
    /// User-defined tasks merged from `.pre/tasks.json` and global `tasks.json` (PLAN step 14).
    @Published var tasksCatalog = TasksCatalog()
    /// Running and exited tasks, listed as persistent running-build smart entries.
    @Published var taskRuns = TaskRuns()
    /// Selected workspace task label for the title bar Run Task button; nil falls back to the first task.
    @Published var selectedTitlebarTaskLabel: String? {
        didSet { if selectedTitlebarTaskLabel != oldValue { saveArea() } }
    }
    /// Detected `path:line[:column]` problems collected from task runs.
    @Published var problems = WindowProblems()
    /// Each task run's SwiftTerm view and PTY, kept while the build entry stays open.
    let execution = ExecutionService()
    static let localHost = Identity<ExecutionHost>()
    /// The main folder as a local workspace: browsing and its identity never go through `execution`.
    private(set) var localWorkspace: LocalWorkspace?
    /// Run with Options (step 37).
    @Published var runOptions: RunOptionsController?
    /// Add Host in the run location menu: the new host then runs this workspace's tasks, terminals and new chats.
    @Published var isAddingRunHost = false
    @Published private(set) var remoteChangeCount = 0
    /// The branches of this project on hosts, and the one transfer going on.
    let hostBranches = HostBranchSync(hosts: ExecutionHostsModel.shared, git: .system { await AppEnvironmentStore.shared.environment() })
    @Published var terminalOptions: TerminalOptionsModel?
    /// The open Customize sheet.
    @Published var headerCustomization: HeaderCustomization?
    var directWorktrees: [URL: Worktree] = [:]
    var taskControllers: [SmartEntry.ID: TerminalController] = [:]
    var paneFindControllers: [PaneFindRegistrationKey: any FindBarController] = [:]
    var diffOutlineControllers: [PaneFindRegistrationKey: DiffOutlineController] = [:]
    /// Last resolved launch for each task run, used as fallback on Rerun.
    var taskLaunches: [SmartEntry.ID: ResolvedTaskLaunch] = [:]
    /// Each live run's bounded output and diagnostics, by execution run ID (off `@Published` to
    /// avoid per-chunk view rebuilds).
    var taskOutputs: [ProcessRunID: TaskRunOutput] = [:]
    /// Active remote task sessions by smart entry ID.
    var remoteTasks: [SmartEntry.ID: RemoteTask] = [:]
    /// Entries whose remote rerun is being sent and hasn't started yet; another Rerun is refused.
    var startingRemoteReruns: Set<SmartEntry.ID> = []
    /// Listed remote builds that aren't running on their host yet.
    @Published var startingRemoteRuns: [SmartEntry.ID: UUID] = [:]
    @Published var remoteTaskStates: [SmartEntry.ID: RemoteTask.State] = [:]
    @Published var remoteTaskNotices: [SmartEntry.ID: String] = [:]

    func change(for entry: SmartEntry) -> GitChange? {
        guard fixture == nil, entry.kind == .file, let url = entry.url, let mainFolder,
              containingFolder(of: url) == mainFolder else { return nil }
        return git?.change(for: url)
    }

    /// The single predictable diff mode for jumping straight to a file's changes.
    func defaultChangesMode(for entry: SmartEntry) -> FileViewMode? {
        FileViewMode.defaultChanges(for: change(for: entry))
    }

    /// Clickable Git badge shortcut target for a sidebar file entry, or `nil` when the file
    /// has no Git changes or is already in a Git view (open or minimized).
    func gitBadgeShortcutMode(for entry: SmartEntry) -> FileViewMode? {
        FileViewMode.badgeShortcutTarget(
            for: change(for: entry),
            currentMode: fileModes[entry.id]
        )
    }

    var comparisonEntry: SmartEntry? {
        guard let id = area.activeEntry, let entry = entry(id: id),
              git?.status.oid != "(initial)", change(for: entry) != nil else { return nil }
        return entry
    }

    /// A changed file's entry, spelled under the main folder as the explorer spells it, or nil
    /// when the repository root is above the main folder and the file lies outside it.
    func changedFileEntry(_ change: GitChange) -> SmartEntry? {
        guard let git, let mainFolder else { return nil }
        let root = git.root.resolvingSymlinksInPath().path
        let main = mainFolder.resolvingSymlinksInPath().path
        let full = root + "/" + change.path
        guard full.hasPrefix(main + "/") else { return nil }
        let url = mainFolder.appending(path: String(full.dropFirst(main.count + 1)), directoryHint: .notDirectory)
        return SmartEntry.file(url, relativeTo: mainFolder)
    }

    /// Changes rows: opens the file with its changes showing, or `diff` when the file isn't in
    /// the main folder.
    func openChanges(_ diff: SmartEntry, of change: GitChange?, group: String, placement: LinkPlacement) {
        guard let change, let entry = changedFileEntry(change) else {
            openLink(diff, placement: placement)
            return
        }
        fileModes[entry.id] = group == "Staged" ? .staged : group == "Conflicts" ? .conflicts : .unstaged
        openLink(entry, placement: placement)
    }

    var gitFiles: [SmartEntry] {
        guard let git, let mainFolder else {
            let unread = Set(unreadEntries)
            return recentFiles.entries.map { entry in
                var file = entry
                file.isUnread = unread.contains(entry.id)
                return file
            }
        }
        let unread = Set(unreadEntries)
        return recentFiles.entries.map { entry in
            var file = entry
            file.isUnread = unread.contains(entry.id)
            if let url = file.url, containingFolder(of: url) == mainFolder, let badge = git.badge(for: url) {
                file.badge = .git(badge)
            }
            return file
        }
    }

    private var watcher: FolderWatcher?
    private(set) var registry = SyntaxRegistry.builtIn
    @Published private(set) var languageProblems: [String] = []
    @Published private(set) var workspaceSettingsLayer: SettingsLayer?
    @Published private(set) var settings: ResolvedSettings = SettingsManager.shared.resolved()
    @Published private(set) var settingsProblems: [String] = []
    /// Per-window UI state for the Settings smart entry (scope, category, search, AFM3 highlight).
    let guideLibrary = GuideLibrary()
    let settingsViewState = SettingsViewState()
    /// Per-window UI state for the Find in Files smart entry (`⇧⌘F`).
    let findViewState = WorkspaceFindState()
    let historyViewState = HistoryViewState()
    let gitHubViewState = GitHubPaneState()
    let commitHistoryState = CommitHistoryState()
    /// Branch Changes in the Changes pane: chosen bases and the branch's committed files.
    let branchChangesState = BranchChangesState()
    let hostChanges = HostBranchChanges()
    /// Per-window UI state for the GUI `tasks.json` editor (`Configure Build`).
    let tasksEditorState = TasksEditorState()
    /// Per-window sidebar ranking signals and reasons.
    let intelligence = WorkspaceIntelligenceState()
    private var subscriptions = Set<AnyCancellable>()
    private var workspaceLanguages: URL? { mainFolder?.appending(path: ".pre/languages") }
    var projectRoot: URL? { workspaces?.main.mainFolder ?? mainFolder }
    /// The same in each of its workspaces, whose own folders are named by ID.
    var projectName: String? { projectRoot?.lastPathComponent }
    private var workspaceSettingsURL: URL? { projectRoot.map { SettingsFile.workspaceURL(mainFolder: $0) } }

    var configurationProblems: [String] {
        languageProblems + settingsProblems + tasksCatalog.problemMessages + [terminalHistoryError].compactMap { $0 }
    }

    init() {
        plan.host = self
        plan.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }.store(in: &subscriptions)
        $chats.map(PlanStepChat.linked).removeDuplicates().sink { [plan] in plan.stepChats = $0 }.store(in: &subscriptions)
        connectHostBranches()
        hostBranches.branchComparisonChanges.sink { [weak self] in self?.objectWillChange.send() }.store(in: &subscriptions)
        hostBranches.changeCount(for: $git).assign(to: &$remoteChangeCount)
        $git.map { [$0?.root.path, $0?.checkedOutBranch, $0?.status.oid, $0?.baseRelation?.base] }
            .combineLatest(RunDestinations.shared.$store, ExecutionHostsModel.shared.$list)
            .removeDuplicates { $0 == $1 }
            .debounce(for: .milliseconds(500), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshChosenHost() }.store(in: &subscriptions)
        let preferences = SyntaxPreferences.shared
        preferences.languagesChanged.sink { [weak self] in self?.reloadLanguages() }.store(in: &subscriptions)
        preferences.themeChanged.sink { [weak self] in
            self?.applyThemeAndEditorSettingsToBuffers()
        }.store(in: &subscriptions)
        preferences.globalSkillsChanged.sink { [weak self] in
            self?.reloadSkills()
        }.store(in: &subscriptions)
        SettingsManager.shared.globalChanged.sink { [weak self] in
            self?.reloadSettings()
        }.store(in: &subscriptions)
        TasksManager.shared.globalChanged.sink { [weak self] in
            self?.reloadTasks()
        }.store(in: &subscriptions)
        // Streaming changes the transcript many times a second; write at most once a second.
        $chats.dropFirst().debounce(for: .seconds(1), scheduler: RunLoop.main).sink { [weak self] _ in
            self?.saveChats()
            self?.reconcileChatAutoArchive()
        }.store(in: &subscriptions)
        reloadLanguages()
        reloadSettings()
        reloadTasks()
    }

    private func reloadLanguages() {
        let directories = [SyntaxPreferences.languages, workspaceLanguages].compactMap { $0 }
        let result = SyntaxFiles<LanguageDefinition>(in: directories)
        registry = SyntaxRegistry(adding: result.files.map(\.value))
        languageProblems = result.problems + registry.problems.map(\.message)
        for buffer in openBuffers {
            buffer.syntaxRegistry = registry
            buffer.refreshLanguage()
            applySettings(to: buffer)
        }
    }

    func splitBlank(_ edge: MainAreaLayout.Edge, from pane: MainAreaLayout.PaneID? = nil) {
        let splitRoot = pane == nil && (!isPaneFocused || area.layout.focusedPane == nil)
        withAnimation(Motion.spring) {
            _ = area.splitBlank(from: pane, edge: edge, splitRoot: splitRoot)
        }
        activatePaneFocus(resignResponder: true)
        syncSelection()
    }

    func removeBlankSlot(_ pane: MainAreaLayout.PaneID) {
        guard area.layout.isBlank(pane), area.layout.slots.count > 1 else { return }
        dismissedSlots.removeValue(forKey: pane)
        withAnimation(Motion.spring) {
            area.close(pane, collapseSlot: true)
        }
        if area.layout.focusedPane == nil, isPaneFocused { isPaneFocused = false }
        syncSelection()
    }

    func resetSplitSizes() {
        guard !area.layout.splitFractions.isEmpty else { return }
        withAnimation(Motion.spring) {
            area.resetAllSplitFractions()
        }
        saveArea()
    }

    func reloadSettings() {
        let previousKeepOut = settings.bool(for: .workspaceKeepPreOutOfGit)
        let previousPlanFolder = settings.string(for: .planFolder)
        let workspaceLayer: SettingsLayer?
        if let url = workspaceSettingsURL {
            workspaceLayer = SettingsFile.load(url: url, kind: .workspace, registry: SettingsManager.shared.registry)
        } else {
            workspaceLayer = nil
        }
        let resolved = SettingsManager.shared.resolved(workspace: workspaceLayer)
        workspaceSettingsLayer = workspaceLayer
        if workspaceLayer?.isMalformed != true {
            settingsViewState.workspaceWriteError = nil
        }
        settings = resolved
        updateTerminalHistory()
        commandRegistry = CommandRegistry(overrides: resolved.resolve(key: "commands.keybindings")?.value)
        reloadSkills()
        for (provider, connection) in agentConnections {
            connection.updateIdleTimeout(agentIdleTimeout(for: provider))
        }
        reconcileChatAutoArchive()
        settingsProblems = resolved.problemMessages + commandRegistry.problems
        let optionAsMeta = resolved.bool(for: .terminalOptionAsMeta)
        for controller in terminalControllers.values { controller.view.optionAsMetaKey = optionAsMeta }
        for controller in taskControllers.values { controller.view.optionAsMetaKey = optionAsMeta }
        applyThemeAndEditorSettingsToBuffers()
        if resolved.bool(for: .intelligenceEnabled) {
            if !resolved.bool(for: .intelligenceAutoGenerateCommitMessage) {
                clearAutoCommitMessage()
            } else {
                scheduleAutoCommitMessageIfNeeded()
            }
        } else {
            findViewState.clearModelState()
            clearAutoCommitMessage()
        }

        let nextKeepOut = resolved.bool(for: .workspaceKeepPreOutOfGit)
        let nextPlanFolder = resolved.string(for: .planFolder)
        if let main = folders.main {
            try? PreFolder.applyGitSetting(main: main, keepOutOfGit: nextKeepOut)
            if nextKeepOut != previousKeepOut {
                refreshGit()
            }
            if nextPlanFolder != previousPlanFolder || plan.store == nil {
                plan.reload()
            }
        }
    }

    func reloadSkills() {
        var catalog = SkillCatalog.load(
            bundledFolder: SkillCatalog.bundledFolder(),
            globalFolder: SkillCatalog.defaultGlobalFolder(),
            workspaceFolder: mainFolder
        )
        // Claude's own skills come from the config folder of this window's profile.
        let claudeHome = agentProfile?.configFolder(for: .claude).map { URL(filePath: $0, directoryHint: .isDirectory) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude", isDirectory: true)
        catalog.setNativeSkills(ClaudeNativeSkills.scan(claudeHome: claudeHome, workspace: mainFolder), for: .claude)
        if let codexNativeSkills, codexSkillsFolder == mainFolder {
            catalog.setNativeSkills(codexNativeSkills, for: .codex)
        }
        skillCatalog = catalog
    }

    private func applyThemeAndEditorSettingsToBuffers() {
        for buffer in openBuffers {
            applySettings(to: buffer)
        }
    }

    private func applySettings(to buffer: FileBuffer) {
        let editor = settings.editorSettings(forLanguage: buffer.languageID)
        let palette = SyntaxPreferences.shared.palette(forThemeName: editor.theme)
        buffer.applySyntaxPalette(palette)
        buffer.applyEditorSettings(editor)
    }
    private var watchedFolders: [URL] = []
    @Published var selection: SmartEntry.ID?
    @Published var columnVisibility: NavigationSplitViewVisibility = SidebarVisibility.isHidden(project: nil) ? .detailOnly : .all {
        didSet {
            guard columnVisibility != oldValue else { return }
            hideProxyIconDuringSidebarAnimation()
            SidebarVisibility.save(columnVisibility, project: mainFolder?.path)
        }
    }
    private var sidebarAnimationGeneration = 0
    /// Keybindings from settings (PLAN step 13b). Published so menus pick up edits.
    @Published private(set) var commandRegistry = CommandRegistry()
    /// The registry resolving menu shortcuts where the keys are now.
    var commands: CommandRegistry { commandRegistry.with(context: keyContext) }
    /// The focused control's keybinding scope (editor, terminal, input box, sidebar), if any.
    @Published private(set) var keyFocusScope: KeyScope?
    /// Where keybindings resolve: the focused control, then the focused pane's kind, then global.
    var keyContext: KeyContext {
        let activeKind = area.activeEntry.flatMap(entry(id:))?.kind
        let focus = keyFocusScope ?? paneKeyFocusScope(for: activeKind)
        return KeyContext(focus: focus, pane: KeyContext.paneScope(for: activeKind))
    }

    /// When keyboard focus is inside a chat, file, or terminal pane or popup (not the sidebar, input box,
    /// or cleared via Escape), expose its focus scope so scoped shortcuts like ⌘N work anywhere
    /// inside that view.
    private func paneKeyFocusScope(for kind: SmartEntry.Kind?) -> KeyScope? {
        guard area.popup != nil || isPaneFocused, !isSidebarFocused, keyFocusScope != .inputBox else { return nil }
        switch kind {
        case .chat: return .chat
        case .file: return .editor
        case .terminal: return .terminal
        default: return nil
        }
    }
    @Published var inputText = ""
    /// Bumped by Go › Command Bar (⌘L); the input box takes focus when it changes.
    @Published var inputFocusRequest = 0
    /// For the Go menu, which lists them even when hidden from the sidebar.
    @Published var persistentEntries: [SmartEntry] = []
    var fixture: SidebarFixture?
    /// One explorer per folder, kept so expansion and selection survive switching entries.
    private var explorers: [URL: FileExplorerModel] = [:]
    /// What the main area shows, and the files opened in this window (listed in the sidebar).
    /// The split layout and where each entry was last shown, saved in `.pre/main-area.json`.
    @Published var area = MainAreaState() {
        didSet {
            guard area != oldValue else { return }
            let shown = area.shownEntries
            if chats.sessions.contains(where: { $0.isUnread && shown.contains($0.id) }) { chats.markRead(shown) }
            if unreadEntries.contains(where: shown.contains) { unreadEntries.removeAll(where: shown.contains) }
            if !isRestoringArea { reconcileChatAutoArchive() }
            saveArea()
        }
    }
    weak var workspaces: ProjectWorkspaces<WorkspaceWindowModel>?
    var layout: MainAreaLayout { area.layout }
    @Published var recentFiles = RecentFiles()
    /// File and folder entries added by Open All and not opened yet, in selection order. They show a
    /// dot, don't count toward the sidebar's row limits, and lose the dot once shown.
    @Published var unreadEntries: [SmartEntry.ID] = [] { didSet { if unreadEntries != oldValue { saveArea() } } }
    /// Entries closed or hidden from the sidebar, and the latest close for undo.
    @Published var sidebarClose = SidebarClose() { didSet { if sidebarClose.hidden != oldValue.hidden { saveArea() } } }
    /// Per-window undo/redo stack for workspace file operations (New, Rename, Duplicate, Move to Trash).
    @Published var fileOperationUndo = FileOperationUndoStack()
    private var undoSequenceCounter = 0
    private(set) var fileOperationUndoSequence = 0
    private(set) var sidebarCloseUndoSequence = 0
    private(set) var planUndoSequence = 0
    /// User pin/unpin overrides promoting dynamic entries to persistent or demoting persistent entries to dynamic.
    @Published var sidebarPins = SidebarPins() {
        didSet {
            guard sidebarPins != oldValue else { return }
            if !isRestoringArea { reconcileChatAutoArchive() }
            saveArea()
        }
    }
    /// A reference folder removed by a sidebar close, so undo can put it back in its place.
    var removedReference: (url: URL, index: Int, wasUnpinned: Bool, orderIndex: Int?)?
    /// Where a drag hovers: the pane and the zone of it that a drop would use.
    @Published var dropTarget: (pane: MainAreaLayout.PaneID?, zone: DropZone)?
    /// Off while the sidebar shows a prototype fixture, so fixtures never overwrite saved layouts.
    var persistsArea = true
    private var isRestoringArea = false
    private var deferAreaSave = false
    /// One buffer per open file, kept so edits survive switching entries.
    private var buffers: [URL: FileBuffer] = [:]
    /// Loaded Git diffs, one per diff view key, so every view of the same diff (a popup's Core
    /// Animation opener and the live card it hands over to) shows it without reloading.
    private var patchContents: [String: PatchContent] = [:]
    /// Blank unsaved file buffers created by New File (keyed by `SmartEntry.untitled` ID).
    private var untitledBuffers: [SmartEntry.ID: FileBuffer] = [:]
    /// Per-window Back/Forward cursor history across files (`⌃⌘←` / `⌃⌘→`).
    @Published private(set) var navigationHistory = NavigationHistory()
    var isNavigatingHistory = false
    /// File entries with unsaved edits: their sidebar rows show the unsaved badge.
    @Published private(set) var unsavedEntries: Set<SmartEntry.ID> = []
    /// The main area's frame in window coordinates, updated by `WorkspaceWindowView`.
    var mainAreaFrame: CGRect = .zero
    /// The window, for sheets, first-responder lookup and the close button's edited dot.
    weak var window: NSWindow? {
        didSet {
            window?.isDocumentEdited = !unsavedEntries.isEmpty
            window?.representedURL = mainFolder
            guard window !== oldValue else { return }
            responderObservation = window?.observe(\.firstResponder, options: [.initial, .new]) { [weak self] window, _ in
                MainActor.assumeIsolated { self?.keyResponderChanged(in: window, isRefresh: false) }
            }
            isFullScreen = window?.styleMask.contains(.fullScreen) == true
            restoreWorkspaceSize()
            fullScreenObservers = [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification].map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.isFullScreen = self?.window?.styleMask.contains(.fullScreen) == true
                    }
                }
            }
            if let explorerKeyMonitor {
                NSEvent.removeMonitor(explorerKeyMonitor)
                self.explorerKeyMonitor = nil
            }
            if window != nil {
                explorerKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                    let handled = MainActor.assumeIsolated { () -> Bool in
                        guard let self, let window = self.window, event.window === window,
                              window.attachedSheet == nil,
                              !(window.firstResponder is NSTextView),
                              let explorer = self.openExplorers.first(where: { $0.hasKeyFocus(in: self) }) else {
                            return false
                        }
                        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
                        return self.handleExplorerKey(keyCode: event.keyCode, flags: flags, in: explorer)
                    }
                    return handled ? nil : event
                }
            }
        }
    }
    private var sizeObservation: AnyCancellable?

    /// The folder and the AppKit window can arrive in either order. Let SwiftUI finish
    /// placing the window before applying the workspace size, keeping its top left.
    private func restoreWorkspaceSize() {
        sizeObservation = nil
        guard let window, let mainFolder else { return }
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.window === window else { return }
            let defaults = UserDefaults.standard
            let key = "workspaceWindowSize:" + mainFolder.path
            let lastKey = "lastWorkspaceWindowSize"
            if !window.styleMask.contains(.fullScreen), let screen = window.screen,
               let saved = defaults.string(forKey: key) ?? defaults.string(forKey: lastKey) {
                let size = NSSizeFromString(saved)
                let visible = screen.visibleFrame
                var frame = window.frame
                let top = frame.maxY
                frame.size.width = min(visible.width, max(window.minSize.width, size.width))
                frame.size.height = min(visible.height, max(window.minSize.height, size.height))
                frame.origin.x = max(visible.minX, min(frame.minX, visible.maxX - frame.width))
                frame.origin.y = max(visible.minY, min(top, visible.maxY) - frame.height)
                window.setFrame(frame, display: true)
            }

            let rememberSize = { [weak self, weak window] in
                guard let self, let window, !window.styleMask.contains(.fullScreen), !self.isFullScreen,
                      !window.inLiveResize else { return }
                let size = NSStringFromSize(window.frame.size)
                defaults.set(size, forKey: key)
                defaults.set(size, forKey: lastKey)
            }
            rememberSize()
            let center = NotificationCenter.default
            self.sizeObservation = center.publisher(for: NSWindow.didResizeNotification, object: window)
                .merge(with: center.publisher(for: NSWindow.didEndLiveResizeNotification, object: window))
                .sink { _ in rememberSize() }
        }
    }

    private var responderObservation: NSKeyValueObservation?
    /// For View › Enter / Exit Full Screen.
    @Published private(set) var isFullScreen = false
    /// Sidebar rows the last workspace switch changed: they fade in, and the rest stay as they were.
    private(set) var arrivingSidebarRows: Set<SmartEntry.ID> = []
    private var fullScreenObservers: [NSObjectProtocol] = [] {
        didSet { oldValue.forEach(NotificationCenter.default.removeObserver) }
    }
    nonisolated(unsafe) private var explorerKeyMonitor: Any?

    deinit {
        if let explorerKeyMonitor {
            NSEvent.removeMonitor(explorerKeyMonitor)
        }
    }
    private weak var lastFirstResponder: NSResponder?
    /// Cancels revealed Save / Discard swipe actions on a dirty sidebar row, if open.
    var dismissRevealedClose: () -> Bool = { false }
    /// Closes the popup if one is up (with its shrink animation); false when there is none.
    var dismissPopupForEscape: () -> Bool = { false }
    /// Opens an entry as the popup with its transform (the swipe controller's).
    var openSidebarCommand: (SmartEntry, MainAreaLayout.Edge?) -> Void = { _, _ in }
    var presentPopup: (SmartEntry) -> Void = { _ in }
    /// Opens a popup from a keyboard shortcut or menu command: centered in the upper third.
    var presentCommandPopup: (SmartEntry) -> Void = { _ in }
    /// Opens a popup from inside a pane (a Find result, a diff peek): beside the clicked item's
    /// pane, level with it, fading in place. The second value is the pane to fall back to when
    /// the keyboard opened it.
    var presentPanePopup: (SmartEntry, SmartEntry.ID?, _ unhide: Bool) -> Void = { _, _, _ in }
    /// Opens a popup next to the pointer (or the right-click that opened a context menu).
    var presentPointerPopup: (SmartEntry, FileViewMode?) -> Void = { _, _ in }
    /// The open popup's resting frame in window coordinates, if one is up.
    var popupFrame: () -> CGRect? = { nil }
    /// Checks whether a responder view belongs to this window's sidebar outline.
    var isSidebarResponder: (NSView) -> Bool = { _ in false }
    /// Resets any in-flight slide-out state on a row restored by ⌘Z undo.
    var clearClosingRow: (SmartEntry.ID) -> Void = { _ in }
    /// Updates an open popup card's entry metadata when its backing file is renamed.
    var renamePopupEntry: (SmartEntry.ID, SmartEntry) -> Void = { _, _ in }

    func recordFileOperation(_ record: FileOperationRecord) {
        undoSequenceCounter += 1
        fileOperationUndoSequence = undoSequenceCounter
        fileOperationUndo.record(record)
    }

    func noteFileOperationUndoSequence() {
        undoSequenceCounter += 1
        fileOperationUndoSequence = undoSequenceCounter
    }

    func noteSidebarCloseUndoSequence() {
        undoSequenceCounter += 1
        sidebarCloseUndoSequence = undoSequenceCounter
    }

    func planRecordedUndo() {
        undoSequenceCounter += 1
        planUndoSequence = undoSequenceCounter
    }

    func setSplitFraction(_ fraction: CGFloat, for divider: SplitGeometry.Divider.ID, persist: Bool) {
        deferAreaSave = !persist
        area.setSplitFraction(Double(fraction), for: divider)
        deferAreaSave = false
        if persist { saveArea() }
    }

    /// Escape anywhere in the sidebar or main area: revealed swipe-close actions cancel first,
    /// then an open popup closes; otherwise focus leaves the active pane and goes back to the window.
    func escape() {
        if dismissRevealedClose() { return }
        if dismissPopupForEscape() { return }
        if isPaneFocused { isPaneFocused = false }
        window?.makeFirstResponder(nil)
    }

    /// True while the main area's `layout.focusedPane` owns active focus and should display its
    /// focus border. Set explicitly on pane click/open/split and cleared by Escape or sidebar focus,
    /// so SwiftUI panes (Plan, Settings, Changes, Empty Pane) keep a consistent border even when
    /// internal clicks or view updates reset AppKit's `firstResponder`.
    @Published private(set) var isPaneFocused = false

    func activatePaneFocus(resignResponder: Bool = false) {
        guard area.layout.focusedPane != nil else {
            if isPaneFocused { isPaneFocused = false }
            return
        }
        if resignResponder {
            window?.makeFirstResponder(nil)
        }
        if !isPaneFocused { isPaneFocused = true }
    }

    /// Consistent focus-border predicate shared by occupied panes and empty pane slots.
    func hasFocusBorder(pane: MainAreaLayout.PaneID?, controller: SwipeController) -> Bool {
        guard let pane,
              layout.focusedPane == pane,
              isPaneFocused,
              !isSidebarFocused,
              keyFocusScope != .inputBox else { return false }
        if let popup = controller.popup, !popup.isDismissing { return false }
        return true
    }
    /// Where the keyboard focus is, in SwiftUI's global (top-left) coordinates: the visible
    /// part of the first responder, or nil when the window itself has it (after Escape). A
    /// pane shows its focus ring only while this lies inside it, so the ring means "keys go here".
    @Published private(set) var keyResponderFrame: CGRect?
    /// True while the sidebar's outline view holds keyboard focus (so a moving selection pill
    /// knows whether to draw emphasized accent blue or unemphasized gray).
    @Published private(set) var isSidebarFocused = false
    /// The terminal with keyboard focus, for Edit › Clear Screen and the ⌘K alias.
    @Published private(set) var focusedTerminalID: SmartEntry.ID?

    func refreshKeyResponder() {
        if let window { keyResponderChanged(in: window, isRefresh: true) }
    }

    private func keyResponderChanged(in window: NSWindow, isRefresh: Bool) {
        var responder = window.firstResponder
        // While a text field edits, the shared field editor is first responder; use the field.
        if let editor = responder as? NSTextView, editor.isFieldEditor, let field = editor.delegate as? NSView {
            responder = field
        }
        if !isRefresh, responder !== lastFirstResponder {
            _ = dismissRevealedClose()
        }
        lastFirstResponder = responder
        let terminalID = (responder as? PreTerminalView)?.sessionID
        if focusedTerminalID != terminalID { focusedTerminalID = terminalID }
        if let terminalID { lastTerminalID = terminalID }
        let scope = Self.keyFocusScope(of: responder) ?? ((responder as? NSView).map(isSidebarResponder) == true ? .sidebar : nil)
        if keyFocusScope != scope {
            keyFocusScope = scope
            updateSidebarHold()
        }
        guard let view = responder as? NSView, view !== window.contentView, let content = window.contentView else {
            if keyResponderFrame != nil { keyResponderFrame = nil }
            if isSidebarFocused { isSidebarFocused = false }
            return
        }
        var rect = content.convert(view.convert(view.visibleRect, to: nil), from: nil)
        if !content.isFlipped { rect.origin.y = content.bounds.height - rect.maxY }
        if keyResponderFrame != rect { keyResponderFrame = rect }
        let sidebarFocused = isSidebarResponder(view)
        if isSidebarFocused != sidebarFocused { isSidebarFocused = sidebarFocused }
        if sidebarFocused {
            if isPaneFocused { isPaneFocused = false }
        } else if scope != .inputBox, area.popup == nil, area.layout.focusedPane != nil {
            if !isPaneFocused { isPaneFocused = true }
        }
    }
    var closeGuard: WindowCloseGuard?
    /// Processes owned by this window; its main folder is their default working directory.
    let processes = WorkspaceProcessTracker()

    /// Starts an external command scoped to this window's main folder. Awaits the one-time
    /// login-shell environment capture before resolving the executable and spawning so early
    /// startup commands always see the same environment as Settings.
    @discardableResult
    func startProcess(
        _ executable: String,
        arguments: [String] = [],
        workingDirectory: URL? = nil,
        environmentAdditions: [String: String] = [:],
        stdin: Data? = nil,
        slot: String? = nil,
        cancelPreviousInSlot: Bool = false,
        onEvent: @escaping @MainActor @Sendable (ProcessEvent) -> Void
    ) -> ProcessRun {
        let request = ProcessRequest(
            executable: executable,
            arguments: arguments,
            workingDirectory: workingDirectory ?? mainFolder,
            environment: nil,
            environmentAdditions: environmentAdditions,
            stdin: stdin
        )
        let run = ProcessRunner.shared.start(
            request,
            environmentProvider: { await AppEnvironmentStore.shared.environment() }
        ) { [weak self] event in
            if case .finished(let outcome) = event.kind {
                self?.processes.finish(event.runID, outcome: outcome, slot: slot)
                self?.refreshGit()
            }
            onEvent(event)
        }
        processes.register(run, slot: slot, cancelPreviousInSlot: cancelPreviousInSlot)
        return run
    }

    /// Runs an external command to completion in this window's main folder after awaiting
    /// the captured login-shell environment, tracked in `processes` for its full lifetime
    /// so window close and app quit cancel it cleanly.
    func runProcess(
        _ executable: String,
        arguments: [String] = [],
        workingDirectory: URL? = nil,
        environmentAdditions: [String: String] = [:],
        stdin: Data? = nil,
        refreshStatus: Bool = true,
        timeout: TimeInterval? = nil
    ) async -> ProcessOutput {
        let request = ProcessRequest(
            executable: executable,
            arguments: arguments,
            workingDirectory: workingDirectory ?? mainFolder,
            environment: nil,
            environmentAdditions: environmentAdditions,
            stdin: stdin
        )
        let buffered = ProcessRunner.shared.startBuffered(
            request,
            environmentProvider: { await AppEnvironmentStore.shared.environment() }
        )
        processes.register(buffered.run)
        let output = await buffered.wait(timeout: timeout)
        processes.finish(buffered.run.id, outcome: output.outcome)
        if refreshStatus { refreshGit() }
        return output
    }

    var openBuffers: [FileBuffer] { Array(buffers.values) + Array(untitledBuffers.values) }

    func loadedBuffer(for url: URL) -> FileBuffer? {
        buffers[FileNode.canonical(url)]
    }

    func buffer(for entry: SmartEntry) -> FileBuffer? {
        guard entry.kind == .file else { return nil }
        if let url = entry.url { return buffer(for: url) }
        return untitledBuffers[entry.id]
    }

    private func configureBuffer(_ buffer: FileBuffer) {
        buffer.syntaxRegistry = registry
        applySettings(to: buffer)
        buffer.dirtyChanged = { [weak self] in self?.bufferDirtyChanged($0) }
        // A draft restored when the buffer was created makes it unsaved from the start.
        if buffer.isDirty { bufferDirtyChanged(buffer) }
        buffer.escape = { [weak self] in self?.escape() }
        buffer.chatSelectionChanged = { [weak self] in
            guard let self, !self.chatComposers.isEmpty else { return }
            self.objectWillChange.send()
        }
        buffer.selectionChanged = { [weak self] buf, line, column in
            if let view = buf.textView, view.window?.firstResponder === view, view.selectedRange().length > 0,
               let selection = self?.editorContext(buf, wholeFileWithoutSelection: false) {
                self?.lastChatSelection = selection
            }
            if !buf.isUntitled {
                self?.recordNavigation(url: buf.url, line: line, column: column)
            }
        }
    }

    /// The shared loaded diff for `key`. Diffs of entries no longer shown are dropped when a new
    /// one is made.
    func patchContent(for key: String, entryID: SmartEntry.ID) -> PatchContent {
        if let content = patchContents[key] { return content }
        let shown = area.shownEntries
        patchContents = patchContents.filter { shown.contains($0.value.entryID) }
        let content = PatchContent(entryID: entryID)
        patchContents[key] = content
        return content
    }

    func buffer(for url: URL) -> FileBuffer {
        let url = FileNode.canonical(url)
        if let buffer = buffers[url] { return buffer }
        let buffer = FileBuffer(url: url)
        configureBuffer(buffer)
        // Never cache a missing-file failure: an outgoing SwiftUI transition view for a
        // just-renamed file would otherwise plant a failed buffer at the old URL.
        if buffer.failure == nil || FileManager.default.fileExists(atPath: url.path) {
            buffers[url] = buffer
        }
        return buffer
    }

    /// File › New File (⌥⌘N, or ⌘N in a file pane): opens a blank unsaved file immediately
    /// without prompting for a name; saving asks where to put it.
    func newUntitledFile(asPopup: Bool? = nil) {
        // Windows without a folder share one draft namespace, so their untitled numbers differ.
        let taken = mainFolder != nil ? [self] : WorkspaceRegistry.shared.windows.filter { $0.mainFolder == nil } + [self]
        var number = 1
        while taken.contains(where: { $0.untitledBuffers[SmartEntry.untitled(number: number).id] != nil }) { number += 1 }
        let entry = SmartEntry.untitled(number: number)
        let buffer = FileBuffer(untitledID: entry.id, title: entry.title,
                                defaultSaveDirectory: newItemTargetFolder ?? mainFolder, workspace: mainFolder)
        configureBuffer(buffer)
        untitledBuffers[entry.id] = buffer
        if let asPopup {
            open(entry, asPopup: asPopup)
        } else {
            openFromView(entry, replacingSameKind: true)
        }
        DispatchQueue.main.async {
            buffer.goToLine(1, column: 1)
        }
    }

    /// Transitions an untitled buffer into a disk-backed file entry after `buffer.saveAs(to:)`.
    func promoteUntitledBuffer(_ oldID: SmartEntry.ID, buffer: FileBuffer, to destination: URL) {
        let canonical = FileNode.canonical(destination)
        untitledBuffers[oldID] = nil
        buffers[canonical] = buffer
        applySettings(to: buffer)
        let savedEntry = SmartEntry.file(canonical, relativeTo: containingFolder(of: canonical))
        if area.layout.pane(containing: savedEntry.id) != nil {
            if let oldPane = area.layout.pane(containing: oldID) { area.close(oldPane) }
            if area.popup?.entry == oldID { _ = dismissPopupForEscape() }
            recentFiles.remove(oldID)
            sidebarPins.remove(oldID)
            fileModes.removeValue(forKey: oldID)
            unsavedEntries.remove(oldID)
            open(savedEntry)
        } else {
            recentFiles.replace(oldID, with: savedEntry)
            area.rename(entry: oldID, to: savedEntry.id)
            sidebarPins.rename(entry: oldID, to: savedEntry.id)
            sidebarClose.rename(entry: oldID, to: savedEntry.id, renamedEntry: savedEntry)
            if let mode = fileModes.removeValue(forKey: oldID) { fileModes[savedEntry.id] = mode }
            if selection == oldID { selection = savedEntry.id }
            unsavedEntries.remove(oldID)
            renamePopupEntry(oldID, savedEntry)
        }
        window?.isDocumentEdited = !unsavedEntries.isEmpty
        let changes = FileOperations.folderRefresh(for: canonical, alsoTouch: canonical)
        syncExplorersAfterMutation(changes, expandingTo: canonical, selecting: canonical)
        refreshGit()
        saveArea()
    }

    /// Removes a closed untitled buffer and its sidebar/recent state.
    func discardUntitledFile(_ id: SmartEntry.ID) {
        untitledBuffers[id]?.discardDraft()
        untitledBuffers[id] = nil
        fileModes.removeValue(forKey: id)
        sidebarPins.remove(id)
        recentFiles.remove(id)
        unsavedEntries.remove(id)
        window?.isDocumentEdited = !unsavedEntries.isEmpty
        if selection == id { selection = area.focusedEntry }
    }

    /// Returns an already-open `FileBuffer` for `entry` without triggering a new disk read.
    func existingBuffer(for entry: SmartEntry) -> FileBuffer? {
        if let url = entry.url {
            return buffers[FileNode.canonical(url)]
        }
        return untitledBuffers[entry.id]
    }

    /// True when the active file pane supports toggling Preview or the active folder pane can toggle its explorer preview.
    var canTogglePreview: Bool {
        guard let entry = area.activeEntry.flatMap(entry(id:)) else { return false }
        if entry.kind.showsExplorer, entry.url != nil { return true }
        guard entry.kind == .file, let url = entry.url else { return false }
        if FilePreviewCatalog.builtIn.isBinaryPreviewFile(url) { return false }
        return FilePreviewCatalog.builtIn.canPreviewTextFile(url) || fileModes[entry.id] == .preview
    }

    /// The file and default zoom when the active pane or popup shows a preview that can zoom.
    var activePreviewZoomTarget: (url: URL, initial: PreviewZoom)? {
        guard let entry = area.activeEntry.flatMap(entry(id:)) else { return nil }
        if let shown = hostFile(shownBy: entry), shown.mode != .hostChanges,
           let copy = hostChanges.readCopy(of: shown.file) {
            return FilePreviewRegistry.shared.renderer(for: copy, presentation: .pane).defaultZoom.map { (copy, $0) }
        }
        guard entry.kind == .file, let url = entry.url else { return nil }
        let canonical = FileNode.canonical(url)
        let mode = fileModes[entry.id] ?? .file
        guard mode == .preview || mode == .hostPreview || (mode == .file && FilePreviewCatalog.builtIn.isBinaryPreviewFile(canonical)),
              let initial = FilePreviewRegistry.shared.renderer(for: canonical, presentation: .pane).defaultZoom
        else { return nil }
        return (canonical, initial)
    }

    /// Toggles Preview mode on the active previewable file pane or toggles the preview inspector in the active File Explorer.
    func togglePreview() {
        guard let entry = area.activeEntry.flatMap(entry(id:)) else { return }
        if entry.kind.showsExplorer, let url = entry.url {
            explorer(for: url).showsPreview.toggle()
            return
        }
        guard entry.kind == .file, let url = entry.url,
              !FilePreviewCatalog.builtIn.isBinaryPreviewFile(url) else { return }
        if fileModes[entry.id] == .preview {
            fileModes[entry.id] = nil
        } else if let mode = fileModes[entry.id], mode.isHostView {
            guard FilePreviewCatalog.builtIn.canPreviewTextFile(url) else { return }
            fileModes[entry.id] = mode == .hostPreview ? .hostFile : .hostPreview
        } else if FilePreviewCatalog.builtIn.canPreviewTextFile(url) {
            fileModes[entry.id] = .preview
        }
    }

    /// Stable SwiftUI identity for `MainArea` inside a pane or popup card. Open file editors
    /// key on their `FileBuffer` identity so renaming or saving an untitled file keeps the same
    /// `NSTextView` mounted without a cross-fade teardown or focus loss.
    func mainAreaContentID(for entry: SmartEntry?, fileModeOverride: FileViewMode? = nil) -> AnyHashable? {
        guard let entry else { return nil }
        if entry.kind == .file, (fileModeOverride ?? fileModes[entry.id] ?? .file) == .file {
            if let url = entry.url {
                let canonical = FileNode.canonical(url)
                if FilePreviewCatalog.builtIn.isBinaryPreviewFile(canonical) {
                    return AnyHashable("binary-preview:\(entry.id)")
                }
                if let existing = buffers[canonical] {
                    return existing.failure == nil ? AnyHashable(ObjectIdentifier(existing)) : AnyHashable(entry.id)
                }
                if FileManager.default.fileExists(atPath: canonical.path) {
                    let loaded = buffer(for: canonical)
                    if loaded.failure == nil {
                        return AnyHashable(ObjectIdentifier(loaded))
                    }
                }
            } else if let untitled = untitledBuffers[entry.id] {
                return AnyHashable(ObjectIdentifier(untitled))
            }
        }
        return AnyHashable(entry.id)
    }

    private func bufferDirtyChanged(_ buffer: FileBuffer) {
        let id = buffer.entryID
        if buffer.isDirty {
            unsavedEntries.insert(id)
            intelligence.recordFileEdited(id)
            if let pane = area.layout.pane(containing: id) {
                commitProvisionalPane(pane)
            }
        } else {
            unsavedEntries.remove(id)
        }
        window?.isDocumentEdited = !unsavedEntries.isEmpty
    }

    func openItem(_ selected: URL) {
        let url = FileNode.canonical(selected)
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            openFolder(url)
        } else {
            openFile(url, relativeTo: containingFolder(of: url))
        }
    }

    /// Opens several files or folders at once (Open All, a multi-selection, a Finder drop): the first
    /// opens in the focused pane and the rest are listed in the sidebar as unread, in selection order.
    func openAll(_ urls: [URL]) {
        guard let first = urls.first else { return }
        let firstID = entryForItem(first).id
        openInBackground(urls.dropFirst().filter { entryForItem($0).id != firstID })
        openItem(first)
    }

    /// Open in Background: lists files and folders in the sidebar as unread, in selection order,
    /// without changing what the main area shows. Items already open or pinned, and the main and
    /// reference folders, aren't marked.
    func openInBackground(_ urls: [URL]) {
        let protected = Set(orderedOpenSidebarEntryIDs).union(sidebarPins.pinned)
        var added: [SmartEntry] = []
        for url in urls {
            let entry = entryForItem(url)
            guard entry.kind == .file || entry.kind == .folder,
                  !protected.contains(entry.id), !added.contains(where: { $0.id == entry.id }) else { continue }
            added.append(entry)
        }
        guard !added.isEmpty else { return }
        unreadEntries.removeAll { id in added.contains { $0.id == id } }
        unreadEntries.append(contentsOf: added.map(\.id))
        // Oldest activity last, so the rows keep selection order.
        for entry in added.reversed() {
            ensureListedInSidebar(entry)
            sidebarActivity.record(entry.id)
        }
        saveArea()
    }

    private func entryForItem(_ selected: URL) -> SmartEntry {
        let url = FileNode.canonical(selected)
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { return folderEntry(url) }
        return SmartEntry.file(url, relativeTo: containingFolder(of: url))
    }

    /// The first unread file, folder or chat in sidebar order.
    var nextUnreadEntry: SmartEntry? {
        sidebarList(source: SidebarSource.workspace, limitVisibleRows: false)
            .visibleEntries.first { $0.isUnread }
    }

    /// Go › Next Unread: opens the next unread entry in the focused pane (or as a popup).
    func openNextUnread(asPopup: Bool? = nil) {
        guard let entry = nextUnreadEntry else { return NSSound.beep() }
        open(entry, asPopup: asPopup)
    }

    /// Opens an entry from a link or list row inside a view (a Find match, a changed file, a chat
    /// link). From a popup it stacks on the popup; from a pane it focuses an existing pane, fills
    /// another blank or provisional slot in a multi-pane layout, or opens as a popup otherwise.
    func openLink(_ entry: SmartEntry, placement: LinkPlacement = .automatic, from source: SmartEntry.ID? = nil) {
        switch placement {
        case .popup:
            if area.popup == nil, area.layout.pane(containing: entry.id) != nil {
                open(entry, asPopup: false)
            } else {
                presentPanePopup(entry, source, true)
                syncSelection()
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
                    ensureListedInSidebar(entry)
                    sidebarActivity.record(entry.id)
                    intelligence.recordEntryOpened(entry.id)
                    let previousPane = area.layout.focusedPane
                    let previousEntry = area.focusedEntry
                    area.open(entry, at: .replace(target), provisional: true)
                    let switchedTarget = area.layout.focusedPane != previousPane || area.focusedEntry != previousEntry
                    activatePaneFocus(resignResponder: isSidebarFocused || switchedTarget)
                    syncSelection()
                } else {
                    presentPanePopup(entry, source, true)
                    syncSelection()
                }
            } else {
                presentPanePopup(entry, source, true)
                syncSelection()
            }
        case .pane: open(entry, asPopup: false, provisional: false)
        case let .split(edge): open(entry, splitting: edge)
        }
    }

    /// New sessions replace a popup of the same kind. Links to other views stack so Escape
    /// returns to the source. Never duplicate an entry already in a pane or lower popup.
    func openFromView(_ destination: SmartEntry, inPane: Bool = false,
                      replacingSameKind: Bool = false, unhide: Bool = true) {
        if inPane {
            open(destination, asPopup: false, unhide: unhide, provisional: false)
            return
        }
        guard let current = area.popup?.entry else {
            open(destination, unhide: unhide)
            return
        }
        if area.isLaunchingPopup, let pane = area.layout.pane(containing: destination.id) {
            closeAllPopups()
            focusPane(pane)
            return
        }
        ensureListedInSidebar(destination, unhide: unhide)
        sidebarActivity.record(destination.id)
        intelligence.recordEntryOpened(destination.id)
        if current != destination.id {
            if area.canReplaceTopPopup(with: destination, replacingSameKind: replacingSameKind) {
                area.replaceTopPopup(destination)
                renamePopupEntry(current, destination)
                removeEmptyMinimizedChats([current])
            } else {
                presentPanePopup(destination, nil, unhide)
            }
        }
        syncSelection()
    }

    /// Launchers become their session in place, unless the user requested a split or popup.
    func showSession(_ session: SmartEntry, launcher: SmartEntry.ID, splitting edge: MainAreaLayout.Edge?,
                     asPopup: Bool? = nil) {
        if let asPopup, edge == nil {
            open(session, asPopup: asPopup)
        } else if let edge {
            open(session, splitting: edge)
        } else if area.popup == nil, area.layout.pane(containing: session.id) == nil,
                  let pane = area.layout.pane(containing: launcher) {
            ensureListedInSidebar(session)
            sidebarActivity.record(session.id)
            intelligence.recordEntryOpened(session.id)
            area.open(session, at: .replace(pane))
            syncSelection()
        } else {
            openFromView(session, replacingSameKind: true)
        }
    }

    /// Opens a file from an explorer or the unified input box: lists it in the sidebar and opens it
    /// according to the current pane layout (or pushes it onto the popup stack from inside a popup).
    func openFile(_ url: URL, relativeTo folder: URL?, inPane: Bool = false, asPopup: Bool? = nil) {
        let entry = SmartEntry.file(url, relativeTo: folder)
        if let asPopup {
            open(entry, asPopup: asPopup, provisional: asPopup)
        } else {
            openFromView(entry, inPane: inPane)
        }
        saveArea()
    }

    /// Opens a folder from an explorer or the unified input box as its own entry, showing its
    /// explorer. The main folder and reference folders open their own entries instead.
    func openFolder(_ url: URL, inPane: Bool = false, asPopup: Bool? = nil) {
        let entry = folderEntry(url)
        if let asPopup {
            open(entry, asPopup: asPopup, provisional: asPopup)
        } else {
            openFromView(entry, inPane: inPane)
        }
        saveArea()
    }

    /// The main or reference folder entry for `url`, else a dynamic folder entry.
    func folderEntry(_ url: URL) -> SmartEntry {
        let url = FileNode.canonical(url)
        if let existing = folders.entries.first(where: { $0.id == SmartEntry.folderID(url) }) { return existing }
        return SmartEntry.folder(url, relativeTo: containingFolder(of: url))
    }

    /// Entry IDs currently open in the main area or presented in the popup stack, in deterministic order.
    var orderedOpenSidebarEntryIDs: [SmartEntry.ID] {
        var ids = area.layout.leaves.map(\.entry)
        for popup in area.popups where !ids.contains(popup.entry) {
            ids.append(popup.entry)
        }
        return ids
    }

    /// Open and pinned IDs that `recentFiles` must never evict while trimming to its cap.
    var protectedRecentIDs: Set<SmartEntry.ID> {
        Set(orderedOpenSidebarEntryIDs).union(sidebarPins.pinned).union(unreadEntries)
    }

    /// Records a file or dynamic folder in `recentFiles` without evicting any open or pinned entry.
    func recordRecent(_ entry: SmartEntry) {
        var stored = entry
        stored.isPersistent = false
        stored.badge = nil
        recentFiles.record(stored, preserving: protectedRecentIDs)
    }

    /// Ensures `entry` is present in the sidebar's source list and unhidden before opening it.
    func ensureListedInSidebar(_ entry: SmartEntry, unhide: Bool = true) {
        if unhide { sidebarClose.unhide(entry.id) }
        guard fixture == nil else { return }
        switch entry.kind {
        case .file:
            recordRecent(entry)
        case .folder:
            if folders.folder(for: entry.id) == nil {
                recordRecent(entry)
            }
        case .home:
            if folders.main != nil, !folders.isHomeShown { folders.isHomeShown = true }
        case .help:
            if !folders.isGuideShown { folders.isGuideShown = true }
        case .settings:
            if !folders.isSettingsShown { folders.isSettingsShown = true }
        case .find:
            if !folders.isFindShown { folders.isFindShown = true }
        case .problems:
            markProblemsShown()
        case .history:
            markHistoryShown()
        case .tasksEditor:
            markTasksEditorShown()
        case .worktrees:
            if !folders.isWorktreesShown { folders.isWorktreesShown = true }
        case .github:
            if !folders.isGitHubShown { folders.isGitHubShown = true }
        default:
            break
        }
    }

    func rawEntry(id: SmartEntry.ID) -> SmartEntry? {
        if let found = fixture?.entries.first(where: { $0.id == id }) { return found }
        if let found = (folders.entries + recentFiles.entries).first(where: { $0.id == id }) { return found }
        if let entry = gitEntry(id) { return entry }
        if let file = SmartEntry.HostFile(id) { return file.entry }
        if let entry = runDiffEntry(id) { return entry }
        if let history = terminalHistory.first(where: { $0.id == id }) { return history.entry }
        if let session = terminals.session(id) { return session.entry }
        if let chat = chats.session(id) { return chat.entry }
        if let run = taskRuns.run(id) { return run.entry }
        if let task = configuredTask(for: id) { return .configuredTask(task, pinned: true) }
        if id == SmartEntry.configureBuildID {
            return .configureBuild(pinned: folders.main != nil && !hasWorkspaceTasks,
                                   hasError: folders.main != nil ? tasksCatalog.workspace.isMalformed : tasksCatalog.global.isMalformed)
        }
        if id == SmartEntry.terminalLauncherID, folders.main != nil { return .terminalLauncher }
        if id == SmartEntry.chatLauncherID, folders.main != nil { return .chatLauncher }
        if id == SmartEntry.planID, folders.main != nil { return .plan(for: plan.document) }
        if let entry = plan.stepEntry(id) { return entry }
        if id == SmartEntry.homeID { return .home(pinned: folders.main == nil) }
        if id == SmartEntry.userGuide.id { return .userGuide }
        if id == SmartEntry.settingsID { return .settings(pinned: false) }
        if id == SmartEntry.findID { return .find(pinned: false) }
        if id == SmartEntry.historyID, folders.main != nil { return .history(pinned: false) }
        if id == SmartEntry.githubID, git != nil { return gitHubEntry }
        if id == SmartEntry.problemsID { return .problems(pinned: false, count: problemCount) }
        if fixture == nil, protectedRecentIDs.contains(id) {
            if id.hasPrefix("file:") {
                let url = FileNode.canonical(URL(filePath: String(id.dropFirst(5))))
                return SmartEntry.file(url, relativeTo: containingFolder(of: url))
            }
            if id.hasPrefix("folder:") {
                return folderEntry(URL(filePath: String(id.dropFirst(7))))
            }
        }
        return nil
    }

    var hasMainFolderInSidebar: Bool {
        fixture?.entries.contains { $0.kind == .mainFolder } ?? (folders.main != nil)
    }

    func canTogglePin(_ entry: SmartEntry) -> Bool {
        SidebarPins.canToggle(entry, hasMainFolder: hasMainFolderInSidebar)
    }

    func togglePin(_ entry: SmartEntry) {
        guard canTogglePin(entry) else { return }
        let defaultPersistent = rawEntry(id: entry.id)?.isPersistent ?? false
        withAnimation(Motion.spring) {
            sidebarPins.toggle(entry.id, defaultPersistent: defaultPersistent)
            sidebarClose.unhide(entry.id)
        }
    }

    var pinnedEntryDefaults: [SmartEntry] {
        SidebarPins.settingsDefaults(
            folders: folders.entries.filter { $0.kind == .mainFolder || $0.kind == .referenceFolder },
            repository: git.map { [$0.changes, $0.worktreesEntry, gitHubEntry] } ?? [],
            tasks: tasksCatalog.workspace.tasks, extras: [.home(pinned: false), .history()])
    }

    func setPinnedEntry(_ entry: SmartEntry, visible: Bool) {
        withAnimation(Motion.spring) {
            if visible {
                sidebarPins.pin(entry.id, defaultPersistent: entry.isPersistent)
                ensureListedInSidebar(entry)
            } else if entry.isPersistent {
                sidebarClose.hide(entry.id)
            } else {
                sidebarPins.unpin(entry.id, defaultPersistent: false)
            }
        }
    }

    func restoreDefaultEntries(_ entry: SmartEntry?) {
        let defaults = pinnedEntryDefaults
        let restored = Set((entry.map { [$0] } ?? defaults).filter(\.isPersistent).map(\.id))
        withAnimation(Motion.spring) {
            sidebarClose.unhide { restored.contains($0) }
            sidebarPins.restoreSettings(defaults, entry: entry)
        }
    }

    func showPinnedEntrySettings() {
        settingsViewState.show(.sidebar)
        showSettings(scope: .workspace)
    }

    func movePinnedEntry(_ id: SmartEntry.ID, before target: SmartEntry.ID?) {
        withAnimation(Motion.spring) {
            _ = sidebarPins.reorderPersistent(id, before: target, in: sidebarPins.settingsEntries(pinnedEntryDefaults).map(\.id))
        }
    }

    /// Any entry the sidebar can show, for the views and drops that name one by ID.
    func entry(id: SmartEntry.ID) -> SmartEntry? {
        if id.hasPrefix("workspace/") { return workspaces?.sharedEntries(for: self).first { $0.id == id } }
        if id == SmartEntry.popupLauncher.id { return .popupLauncher }
        guard var resolved = rawEntry(id: id) else { return nil }
        resolved.isPersistent = sidebarPins.isPersistent(resolved, hasMainFolder: hasMainFolderInSidebar)
        return resolved
    }

    @Published var sidebarActivity = DynamicSidebarOrder()
    @Published var heldSidebarOrder: [String]?
    private var sidebarHovered = false

    func updateSidebarHold(hovered: Bool? = nil) {
        if let hovered { sidebarHovered = hovered }
        if sidebarHovered || keyFocusScope == .sidebar {
            if heldSidebarOrder == nil {
                heldSidebarOrder = sidebarList(source: SidebarSource.workspace).recent.map(\.id)
            }
        } else if heldSidebarOrder != nil {
            heldSidebarOrder = nil
            applyPendingChatTitles()
            applyPendingTerminalTitles()
        }
    }

    var selectedEntry: SmartEntry? { selection.flatMap(entry(id:)) }

    /// Selecting an entry in the sidebar: shows it where it was last shown (or its default).
    /// The selection already follows the focus, so a focus-driven change does nothing here.
    func selectionChanged(to entry: SmartEntry) {
        if entry.id == SmartEntry.terminalLauncherID { return newTerminal() }
        if entry.id == SmartEntry.chatLauncherID { return newChat() }
        guard entry.id != area.focusedEntry else { return }
        ensureListedInSidebar(entry)
        sidebarActivity.record(entry.id)
        intelligence.recordEntryOpened(entry.id)
        if let existing = area.layout.pane(containing: entry.id) {
            area.focus(existing)
        } else {
            area.open(entry, at: area.layout.focusedPane.map { .replace($0) }, provisional: true)
        }
        syncSelection()
    }

    /// Clicking in a pane focuses it; the sidebar selection follows. Focusing does not commit a
    /// provisional pane — editing, typing in a terminal/chat, or double-clicking its header does.
    func focusPane(_ pane: MainAreaLayout.PaneID) {
        let changed = area.layout.focusedPane != pane
        if changed {
            area.focus(pane)
            if let id = area.layout.entry(in: pane) {
                sidebarActivity.record(id)
                intelligence.recordEntryOpened(id)
            }
            syncSelection()
        }
        activatePaneFocus()
    }

    /// Promotes a provisional pane to kept when the user edits, types, or double-clicks its header.
    func commitProvisionalPane(_ pane: MainAreaLayout.PaneID) {
        guard area.layout.isProvisional(pane) else { return }
        area.commitProvisional(pane)
    }

    /// True when choosing `entry` by name opens it as a popup: it isn't already in a pane, and
    /// either it is a utility with Open Utilities as Popups on, or every slot in a multi-pane
    /// layout holds a permanent pane.
    func opensAsPopup(_ entry: SmartEntry) -> Bool {
        EntryPlacement.opensAsPopup(entry, in: area.layout, settings: settings)
    }

    /// Option-click on a sidebar row: opens pane-default entries as popups (floating from their row)
    /// and popup-default entries in a permanent pane.
    func openSidebarAlternate(_ entry: SmartEntry) {
        if [SmartEntry.terminalLauncherID, SmartEntry.chatLauncherID].contains(entry.id) {
            open(entry, asPopup: !opensAsPopup(entry), provisional: false)
            return
        }
        if opensAsPopup(entry) {
            open(entry, asPopup: false, provisional: false)
        } else {
            presentPopup(entry)
        }
    }

    func newPopup() {
        presentPanePopup(.popupLauncher, nil, false)
    }

    /// Open, Open to the Right/Left/Above/Below: splits the focused pane on that side (a
    /// drop on its edge, by menu), or only focuses an entry that is already in a pane there.
    /// With no explicit `asPopup` or `edge`, follows `EntryPlacement.opensAsPopup`: utilities open
    /// as popups when enabled, 1-pane layouts replace the pane, and multi-pane layouts fill an
    /// empty or provisional slot provisionally and overflow to popups once every pane is permanent.
    func open(_ entry: SmartEntry, splitting edge: MainAreaLayout.Edge? = nil,
              asPopup: Bool? = nil, unhide: Bool = true, provisional: Bool = true) {
        if workspaces?.route(entry.id) == true { return }
        // Go › Terminal restores a dismissed launcher so it can be used again.
        if unhide, sidebarClose.hidden.contains(entry.id) {
            sidebarClose.unhide(entry.id)
            if [SmartEntry.terminalLauncherID, SmartEntry.chatLauncherID].contains(entry.id) && edge == nil && asPopup != true { return }
        }
        if entry.id == SmartEntry.terminalLauncherID { return newTerminal(splitting: edge, asPopup: asPopup) }
        if entry.id == SmartEntry.chatLauncherID { return newChat(splitting: edge, asPopup: asPopup) }
        ensureListedInSidebar(entry, unhide: unhide)
        sidebarActivity.record(entry.id)
        intelligence.recordEntryOpened(entry.id)
        let shouldOpenAsPopup = asPopup ?? opensAsPopup(entry)
        if shouldOpenAsPopup, edge == nil {
            if area.popups.contains(where: { $0.entry == entry.id }) {
                presentPopup(entry)
            } else {
                closeAllPopups()
                presentCommandPopup(entry)
            }
            syncSelection()
            return
        }
        if !area.popups.isEmpty, area.popup?.entry != entry.id { closeAllPopups(keeping: entry.id) }
        let previousPane = area.layout.focusedPane
        let previousEntry = area.focusedEntry
        let shouldBeProvisional = (asPopup == false) ? false : provisional
        if let edge, let focused = area.layout.focusedPane {
            area.open(entry, at: .split(focused, edge))
        } else if area.popup?.entry == entry.id {
            area.expandPopup()
        } else {
            area.open(entry, provisional: shouldBeProvisional)
        }
        let switchedTarget = area.layout.focusedPane != previousPane || area.focusedEntry != previousEntry
        activatePaneFocus(resignResponder: isSidebarFocused || switchedTarget)
        syncSelection()
    }

    func drop(entryID: SmartEntry.ID, on pane: MainAreaLayout.PaneID?, zone: DropZone,
              committingMode: FileViewMode? = nil) {
        if workspaces?.route(entryID, perform: { owner, entry in
            owner.drop(entryID: entry.id, on: owner.area.layout.focusedPane, zone: zone, committingMode: committingMode)
        }) == true { return }
        guard let entry = entry(id: entryID) ?? droppedFileOrFolder(id: entryID) else { return }
        // The rest of a multi-item explorer drag joins the sidebar as unread.
        openInBackground(EntryDragPointer.PointerView.takeBackgroundURLs())
        ensureListedInSidebar(entry)
        sidebarActivity.record(entry.id)
        intelligence.recordEntryOpened(entry.id)
        if let mode = committingMode {
            fileModes[entryID] = mode == .file ? nil : mode
        }
        area.drop(entry, on: pane, zone: zone)
        activatePaneFocus(resignResponder: true)
        syncSelection()
    }

    /// A file or folder dragged from an explorer that the sidebar doesn't list yet: lists it, as opening
    /// it from the explorer would.
    private func droppedFileOrFolder(id: SmartEntry.ID) -> SmartEntry? {
        if id.hasPrefix("folder:") {
            let entry = folderEntry(URL(filePath: String(id.dropFirst(7))))
            sidebarClose.unhide(entry.id)
            intelligence.recordEntryOpened(entry.id)
            if entry.kind == .folder { recordRecent(entry) }
            return self.entry(id: entry.id)
        }
        guard id.hasPrefix("file:") else { return nil }
        let url = FileNode.canonical(URL(filePath: String(id.dropFirst(5))))
        let folder = ([folders.main].compactMap { $0 } + folders.references)
            .first { url.path.hasPrefix(FileNode.canonical($0).path + "/") }
        let entry = SmartEntry.file(url, relativeTo: folder)
        sidebarClose.unhide(entry.id)
        intelligence.recordEntryOpened(entry.id)
        recordRecent(entry)
        return self.entry(id: entry.id)
    }

    /// A file or folder dropped on the sidebar: pinned after the other pinned entries, or first below the divider.
    func dropFileOrFolderInSidebar(_ id: SmartEntry.ID, dynamic: Bool) {
        guard let entry = droppedFileOrFolder(id: id) else { return }
        openInBackground(EntryDragPointer.PointerView.takeBackgroundURLs())
        if dynamic == entry.isPersistent { togglePin(entry) }
        if dynamic {
            sidebarActivity.recordDrop(id)
            if let order = heldSidebarOrder { heldSidebarOrder = [id] + order.filter { $0 != id } }
        }
        saveArea()
    }

    /// A popup opened: the entry leaves its pane unless `keepsPane` is true (a read-only Git
    /// diff peek over an open file). The sidebar selection stays on it as the row becomes the popup.
    func popupOpened(_ entry: SmartEntry, keepsPane: Bool, unhide: Bool) {
        if workspaces?.route(entry.id) == true { return }
        if entry.kind == .popupLauncher {
            area.openPopup(entry)
            return
        }
        if !keepsPane, let pane = area.layout.pane(containing: entry.id) {
            dismissedSlots[pane] = DismissedSlotEntry(entryID: entry.id,
                                                      fileMode: fileModes[entry.id],
                                                      wasMinimized: true)
        }
        ensureListedInSidebar(entry, unhide: unhide)
        sidebarActivity.record(entry.id)
        intelligence.recordEntryOpened(entry.id)
        area.openPopup(entry, keepsPane: keepsPane)
    }

    /// Removes any chat in `ids` that is no longer shown and is empty enough to close on minimize.
    @discardableResult
    private func removeEmptyMinimizedChats(_ ids: [SmartEntry.ID]) -> Bool {
        let toRemove = ids.filter { !area.shownEntries.contains($0) && shouldCloseChatOnMinimize($0) }
        guard !toRemove.isEmpty else { return false }
        withAnimation(Motion.spring) {
            for id in toRemove { removeChat(id) }
        }
        return true
    }

    /// `kept` is about to open elsewhere, so it stays even if it is an empty chat.
    func closeAllPopups(keeping kept: SmartEntry.ID? = nil) {
        let dismissedIDs = area.popups.map(\.entry).filter { $0 != kept }
        area.closeAllPopups()
        removeEmptyMinimizedChats(dismissedIDs)
    }

    /// The top popup was dismissed: pop it, and sync selection to the next popup or focused pane.
    func popupDismissed() {
        let dismissedID = area.popup?.entry
        area.closePopup()
        // A stacked popup can return to its pane, where the launch should continue.
        if let dismissedID, !area.shownEntries.contains(dismissedID),
           let start = terminals.session(dismissedID)?.starting, start.failure == nil {
            return removeTerminalEntry(dismissedID)
        }
        if let dismissedID, removeEmptyMinimizedChats([dismissedID]) { return }
        syncSelection()
    }

    /// The user jumped back to an earlier popup in the stack.
    func popupPoppedTo(_ entryID: SmartEntry.ID) {
        let poppedIDs: [SmartEntry.ID]
        if let index = area.popups.lastIndex(where: { $0.entry == entryID }) {
            poppedIDs = area.popups[(index + 1)...].map(\.entry)
        } else {
            poppedIDs = []
        }
        area.popPopups(to: entryID)
        if removeEmptyMinimizedChats(poppedIDs) { return }
        syncSelection()
    }

    func expandPopup(committingMode: FileViewMode? = nil) {
        let entryID = area.popup?.entry
        let underlyingIDs = area.popups.dropLast().map(\.entry)
        guard area.expandPopup() != nil else { return }
        if let entryID {
            if let mode = committingMode {
                fileModes[entryID] = mode == .file ? nil : mode
            }
        }
        removeEmptyMinimizedChats(underlyingIDs)
        activatePaneFocus(resignResponder: true)
        syncSelection()
    }

    private struct ClosedPane {
        let entryID: SmartEntry.ID
        let location: MainAreaLayout.Location?
        let fileMode: FileViewMode?
    }

    private struct DismissedSlotEntry {
        let entryID: SmartEntry.ID
        let fileMode: FileViewMode?
        let wasMinimized: Bool
    }

    struct BlankSlotRestoreTarget {
        let entry: SmartEntry
        let wasMinimized: Bool
        let isLastClosedPane: Bool
    }

    @Published private var closedPanes: [ClosedPane] = []
    @Published private var dismissedSlots: [MainAreaLayout.PaneID: DismissedSlotEntry] = [:]

    private var lastReopenablePane: Int? {
        closedPanes.lastIndex { closed in
            !area.shownEntries.contains(closed.entryID) && entry(id: closed.entryID) != nil
        }
    }

    var canReopenClosedPane: Bool { lastReopenablePane != nil }

    func rememberClosedPane(_ pane: MainAreaLayout.PaneID, reopening entryID: SmartEntry.ID) {
        let mode = fileModes[entryID]
        closedPanes.removeAll { $0.entryID == entryID }
        closedPanes.append(ClosedPane(entryID: entryID, location: layout.reopeningLocation(for: pane),
                                      fileMode: mode))
        dismissedSlots[pane] = DismissedSlotEntry(entryID: entryID, fileMode: mode, wasMinimized: false)
    }

    func reopenClosedPane() {
        guard let index = lastReopenablePane, let entry = entry(id: closedPanes[index].entryID) else { return }
        let closed = closedPanes.remove(at: index)
        closedPanes.removeSubrange(index...)
        fileModes[entry.id] = closed.fileMode
        open(entry, asPopup: false, provisional: false)
    }

    func clearDismissedSlots(for entryID: SmartEntry.ID) {
        dismissedSlots = dismissedSlots.filter { $0.value.entryID != entryID }
    }

    /// The exact previous entry that left `pane` (closed or minimized), when it can still be restored here.
    func restorableEntry(for pane: MainAreaLayout.PaneID) -> BlankSlotRestoreTarget? {
        guard area.layout.isBlank(pane),
              let record = dismissedSlots[pane],
              !area.shownEntries.contains(record.entryID),
              let entry = entry(id: record.entryID) else { return nil }
        let isLastClosed = !record.wasMinimized
            && lastReopenablePane.map { closedPanes[$0].entryID == record.entryID } == true
        return BlankSlotRestoreTarget(entry: entry, wasMinimized: record.wasMinimized, isLastClosedPane: isLastClosed)
    }

    /// Restores the previous closed or minimized entry directly into `pane`.
    func restoreBlankSlot(_ pane: MainAreaLayout.PaneID) {
        guard area.layout.isBlank(pane),
              let record = dismissedSlots.removeValue(forKey: pane),
              !area.shownEntries.contains(record.entryID),
              let entry = entry(id: record.entryID) else { return }
        if !record.wasMinimized {
            closedPanes.removeAll { $0.entryID == record.entryID }
            if let mode = record.fileMode {
                fileModes[entry.id] = mode
            }
        }
        openInBlankSlot(entry, pane: pane)
    }

    /// Opens an entry directly into a specific blank slot.
    func openInBlankSlot(_ entry: SmartEntry, pane: MainAreaLayout.PaneID) {
        dismissedSlots.removeValue(forKey: pane)
        if area.layout.isBlank(pane) {
            area.focus(pane)
        }
        open(entry, asPopup: false, provisional: false)
    }

    /// The empty pane's shortcut tiles chosen in Customize Empty Pane, minus those this window can't run.
    var emptyPaneShortcuts: [EmptyPaneShortcut] {
        settings.emptyPaneShortcuts.filter(canRunEmptyPaneShortcut)
    }

    func canRunEmptyPaneShortcut(_ shortcut: EmptyPaneShortcut) -> Bool {
        if shortcut.needsFolder, folders.main == nil { return false }
        switch shortcut {
        case .changes: return entry(id: "persistent.changes") != nil
        case .worktrees: return entry(id: SmartEntry.worktreesID) != nil
        default: return true
        }
    }

    /// Maximum number of icon tile columns shown in an empty pane.
    var emptyPaneShortcutColumns: Int {
        EmptyPaneShortcut.clampedColumns(settings.int(for: .emptyPaneShortcutColumns))
    }

    /// Workspace folders pinned as shortcut tiles in an empty pane.
    var emptyPanePinnedFolders: [SmartEntry] {
        guard let mainFolder else { return [] }
        let urls = EmptyPanePinnedFolders.resolve(settings.stringArray(for: .emptyPanePinnedFolders), mainFolder: mainFolder)
        return urls.compactMap { url in
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
                  isDirectory.boolValue else { return nil }
            return folderEntry(url)
        }
    }

    func canPinFolderToEmptyPane(_ url: URL) -> Bool {
        mainFolder != nil
    }

    func isFolderPinnedToEmptyPane(_ url: URL) -> Bool {
        guard let mainFolder else { return false }
        return EmptyPanePinnedFolders.isPinned(
            url,
            in: settings.stringArray(for: .emptyPanePinnedFolders),
            mainFolder: mainFolder
        )
    }

    func toggleEmptyPanePinnedFolder(_ url: URL) {
        guard let mainFolder else { return }
        let updated = EmptyPanePinnedFolders.toggled(
            url,
            in: settings.stringArray(for: .emptyPanePinnedFolders),
            mainFolder: mainFolder
        )
        let value: SettingValue? = updated.isEmpty ? nil : .array(updated.map(SettingValue.string))
        SettingsManager.shared.setWorkspace(value, forKey: SettingKey.emptyPanePinnedFolders.rawValue, in: self)
    }

    func emptyPanePinnedFolderTooltip(_ entry: SmartEntry) -> String {
        guard let url = entry.url else { return entry.title }
        return relativePath(for: url) ?? url.path
    }

    func showsTitlebarItem(_ item: TitlebarItem) -> Bool { settings.shows(item) }

    func showsPaneHeaderItem(_ item: PaneHeaderItem) -> Bool { settings.shows(item) }

    /// Runs a shortcut in a blank slot or the floating launcher.
    func runBlankSlotAction(_ shortcut: EmptyPaneShortcut, pane: MainAreaLayout.PaneID?) {
        if let pane {
            dismissedSlots.removeValue(forKey: pane)
            if area.layout.isBlank(pane) { area.focus(pane) }
        }
        switch shortcut {
        case .newFile: newUntitledFile()
        case .newChat: newChat()
        case .newClaudeChat, .newCodexChat, .newAntigravityChat: newChat(provider: shortcut.chatProvider)
        case .newTerminal: newTerminal()
        case .changes, .worktrees:
            let id = shortcut == .changes ? "persistent.changes" : SmartEntry.worktreesID
            guard let entry = entry(id: id) else { return }
            sidebarClose.unhide(id)
            openFromView(entry)
        case .plan: showPlan()
        case .home: showHome()
        case .find: showFindInFiles()
        case .history: showHistory()
        }
    }

    /// Active sessions (chats, tasks, terminals) and unsaved files not currently shown.
    func blankSlotActiveEntries(limit: Int = 8) -> [SmartEntry] {
        let unsavedFiles: [SmartEntry] = unsavedBuffers.map { buffer in
            if let existing = entry(id: buffer.entryID) { return existing }
            if let untitledID = buffer.untitledID {
                return SmartEntry(id: untitledID, kind: .file, title: buffer.displayName, badge: .unsaved)
            }
            return SmartEntry.file(buffer.url, relativeTo: containingFolder(of: buffer.url))
        }
        return EmptyPaneActiveEntries.entries(
            chats: chats.active,
            terminals: terminals.sessions,
            taskRuns: taskRuns.runs,
            unsavedFiles: unsavedFiles,
            shownEntryIDs: area.shownEntries,
            backgroundTasks: { self.backgroundTasks($0).count },
            limit: limit
        )
    }

    func closePane(_ pane: MainAreaLayout.PaneID? = nil, collapseSlot: Bool = false) {
        guard let pane = pane ?? area.layout.focusedPane else { return }
        let closedID = area.layout.entry(in: pane)
        if let id = closedID {
            if !SmartEntry.isUntitledID(id) {
                rememberClosedPane(pane, reopening: id)
            }
            fileModes.removeValue(forKey: id)
            intelligence.recordPaneClosed(id)
        }
        area.close(pane, collapseSlot: collapseSlot)
        if collapseSlot {
            dismissedSlots.removeValue(forKey: pane)
        }
        if area.layout.focusedPane == nil, isPaneFocused { isPaneFocused = false }
        if let id = closedID, SmartEntry.isUntitledID(id) {
            discardUntitledFile(id)
        }
        syncSelection()
    }

    /// Whether the header shows Back and Forward: only once the pane has somewhere to go. They show
    /// as a pair, so neither moves under the pointer when the other runs out.
    func showsHistoryButtons(in pane: Int) -> Bool {
        showsPaneHeaderItem(.backForward) && [false, true].contains { forward in
            area.historySteps(in: pane, forward: forward, hidden: sidebarClose.hidden, ignoringPopups: true)
                .contains { entry(id: $0.id) != nil }
        }
    }

    func destinations(in pane: Int, forward: Bool) -> [(offset: Int, title: String)] {
        area.historySteps(in: pane, forward: forward, hidden: sidebarClose.hidden).compactMap { step in
            entry(id: step.id).map { (step.offset, $0.title) }
        }
    }

    func navigate(in pane: Int, offset: Int) {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            area.navigate(in: pane, offset: offset)
            if let id = area.layout.entry(in: pane) {
                if let entry = entry(id: id) { ensureListedInSidebar(entry) }
                sidebarActivity.record(id)
                intelligence.recordEntryOpened(id)
            }
            syncSelection()
        }
    }

    func syncSelection() {
        if selection != area.focusedEntry { selection = area.focusedEntry }
        recordActiveFileNavigation()
    }

    func registerPaneFindController(_ controller: any FindBarController, for key: PaneFindRegistrationKey) {
        paneFindControllers[key] = controller
        if area.activeEntry == key.entryID {
            DispatchQueue.main.async { [weak self] in self?.objectWillChange.send() }
        }
    }

    func unregisterPaneFindController(_ controller: any FindBarController, for key: PaneFindRegistrationKey) {
        if let existing = paneFindControllers[key], existing === controller {
            paneFindControllers.removeValue(forKey: key)
            if area.activeEntry == key.entryID {
                DispatchQueue.main.async { [weak self] in self?.objectWillChange.send() }
            }
        }
    }

    func registerDiffOutlineController(_ controller: DiffOutlineController, for key: PaneFindRegistrationKey) {
        diffOutlineControllers[key] = controller
        DispatchQueue.main.async { [weak self] in self?.objectWillChange.send() }
    }

    func unregisterDiffOutlineController(_ controller: DiffOutlineController, for key: PaneFindRegistrationKey) {
        if let existing = diffOutlineControllers[key], existing === controller {
            diffOutlineControllers.removeValue(forKey: key)
            DispatchQueue.main.async { [weak self] in self?.objectWillChange.send() }
        }
    }

    func diffOutlineController(for entryID: SmartEntry.ID, isPopup: Bool) -> DiffOutlineController? {
        diffOutlineControllers[PaneFindRegistrationKey(entryID: entryID, isPopup: isPopup)]
    }

    /// The active in-page Find controller for the focused control or active pane/popup.
    /// Powers `⌘F`, `⌘G`, `⇧⌘G`, `⌘E`, Escape, and unified input Find in Page.
    var activeFindController: (any FindBarController)? {
        if let responder = window?.firstResponder {
            if let buffer = openBuffers.first(where: { $0.failure == nil && $0.findState.ownsFirstResponder(responder) }) {
                return buffer
            }
            if let terminal = terminalControllers.values.first(where: { $0.findState.ownsFirstResponder(responder) })
                ?? taskControllers.values.first(where: { $0.findState.ownsFirstResponder(responder) }) {
                return terminal
            }
            if let chat = chatComposers.values.first(where: { $0.navigator.findState.ownsFirstResponder(responder) }) {
                return chat.navigator
            }
            if let pane = paneFindControllers.values.first(where: { $0.findState.ownsFirstResponder(responder) }) {
                return pane
            }
            if let textView = responder as? NSTextView,
               let buffer = openBuffers.first(where: { $0.textView === textView && $0.failure == nil }) {
                return buffer
            }
            if let termView = responder as? PreTerminalView, let id = termView.sessionID,
               let terminal = terminalControllers[id] ?? taskControllers[id] {
                return terminal
            }
        }

        guard let id = area.activeEntry else { return nil }
        let isPopup = area.popup != nil
        if let registered = paneFindControllers[PaneFindRegistrationKey(entryID: id, isPopup: isPopup)] {
            return registered
        }
        if let buffer = activeEditorBuffer { return buffer }
        if let chat = activeChatNavigator { return chat }
        if let terminal = terminalControllers[id] ?? taskControllers[id] { return terminal }
        if let entry = entry(id: id), entry.kind == .file, (fileModes[entry.id] ?? .file) == .conflicts,
           let buffer = existingBuffer(for: entry), buffer.failure == nil {
            return buffer
        }
        return nil
    }

    /// The editable file buffer for editor commands (Go to Line, Toggle Comment, Indent, Outdent,
    /// Toggle Word Wrap): focused text view first, else the active entry when showing a readable file.
    var activeEditorBuffer: FileBuffer? {
        if let responder = window?.firstResponder {
            if let textView = responder as? NSTextView,
               let buffer = openBuffers.first(where: { $0.textView === textView }),
               buffer.failure == nil {
                return buffer
            }
            if let buffer = openBuffers.first(where: { $0.findState.ownsFirstResponder(responder) }),
               buffer.failure == nil {
                return buffer
            }
        }
        guard let entry = area.activeEntry.flatMap(entry(id:)), entry.kind == .file,
              (fileModes[entry.id] ?? .file) == .file else { return nil }
        let buffer = entry.url.flatMap { buffers[FileNode.canonical($0)] } ?? untitledBuffers[entry.id]
        guard let buffer, buffer.failure == nil else { return nil }
        return buffer
    }

    /// Underlying focused layout pane's readable file buffer even while a popup (like Find) floats over it.
    var focusedLayoutEditorBuffer: FileBuffer? {
        guard let entry = area.layout.focusedEntry.flatMap(entry(id:)), entry.kind == .file,
              (fileModes[entry.id] ?? .file) == .file else { return nil }
        let buffer = entry.url.flatMap { buffers[FileNode.canonical($0)] } ?? untitledBuffers[entry.id]
        guard let buffer, buffer.failure == nil else { return nil }
        return buffer
    }

    /// Roots searched by Find in Files: main folder first, then reference folders.
    var searchRoots: [SearchRoot] {
        var roots: [SearchRoot] = []
        if let main = folders.main {
            roots.append(SearchRoot(url: main, isMainFolder: true))
        }
        for ref in folders.references {
            roots.append(SearchRoot(url: ref, isMainFolder: false))
        }
        return roots
    }

    /// Unsaved open buffer contents so Find in Files searches live edits before Save.
    var dirtyBufferTexts: [URL: String] {
        var map: [URL: String] = [:]
        for (url, buffer) in buffers where buffer.isDirty && buffer.failure == nil {
            map[url] = buffer.storage.string
        }
        return map
    }

    /// Go › Go to Line… (`⌘L`): opens the unified input box pre-filled with `:`.
    func beginGoToLine() {
        guard activeEditorBuffer != nil else { NSSound.beep(); return }
        inputText = ":"
        inputFocusRequest += 1
    }

    /// Jumps to a 1-based line (and optional column) in the target or active buffer, recording
    /// departure and arrival locations for Back/Forward navigation.
    func goToLine(_ target: GoToLineTarget, in buffer: FileBuffer? = nil) {
        guard let targetBuffer = buffer ?? activeEditorBuffer else { NSSound.beep(); return }
        let departure = targetBuffer.currentLineAndColumn
        recordNavigation(url: targetBuffer.url, line: departure.line, column: departure.column)
        isNavigatingHistory = true
        targetBuffer.goToLine(target.line, column: target.column)
        isNavigatingHistory = false
        let arrival = targetBuffer.currentLineAndColumn
        recordNavigation(url: targetBuffer.url, line: arrival.line, column: arrival.column, forceNew: true)
    }

    func recordNavigation(url: URL, line: Int, column: Int, forceNew: Bool = false) {
        guard !isNavigatingHistory, !isRestoringArea else { return }
        navigationHistory.record(NavigationLocation(url: FileNode.canonical(url), line: line, column: column),
                                 forceNew: forceNew)
    }

    private func recordActiveFileNavigation() {
        guard !isNavigatingHistory, !isRestoringArea,
              let entry = area.activeEntry.flatMap(entry(id:)), entry.kind == .file, let url = entry.url,
              (fileModes[entry.id] ?? .file) == .file else { return }
        let canonical = FileNode.canonical(url)
        let pos = buffers[canonical]?.currentLineAndColumn ?? (line: 1, column: 1)
        navigationHistory.record(NavigationLocation(url: canonical, line: pos.line, column: pos.column))
    }

    var canGoToPreviousCursorPosition: Bool {
        navigationHistory.canGoBack
    }

    var canGoToNextCursorPosition: Bool {
        navigationHistory.canGoForward
    }

    func goToPreviousCursorPosition() {
        if let target = navigationHistory.goBack(isValid: isNavigableLocation) {
            jump(to: target)
        }
    }

    func goToNextCursorPosition() {
        if let target = navigationHistory.goForward(isValid: isNavigableLocation) {
            jump(to: target)
        }
    }

    private func isNavigableLocation(_ location: NavigationLocation) -> Bool {
        buffers[location.url] != nil || FileManager.default.fileExists(atPath: location.url.path)
    }

    private func jump(to location: NavigationLocation) {
        let canonical = FileNode.canonical(location.url)
        let entry = SmartEntry.file(canonical, relativeTo: containingFolder(of: canonical))
        isNavigatingHistory = true
        fileModes[entry.id] = nil
        sidebarClose.unhide(entry.id)
        recordRecent(entry)
        open(entry)
        let targetBuffer = buffer(for: canonical)
        targetBuffer.goToLine(location.line, column: location.column)
        DispatchQueue.main.async { [weak self, weak targetBuffer] in
            guard let self, let targetBuffer else { return }
            targetBuffer.goToLine(location.line, column: location.column)
            self.isNavigatingHistory = false
        }
    }

    var mainFolder: URL? { folders.main }

    /// The title's proxy icon (from `representedURL`) appears while the pointer
    /// hovers the title. Collapsing the sidebar slides the title under the pointer resting on the
    /// toggle, so the folder icon flashed in and slid left with it. Hide it until the move ends.
    private func hideProxyIconDuringSidebarAnimation() {
        guard let button = window?.standardWindowButton(.documentIconButton) else { return }
        sidebarAnimationGeneration += 1
        let generation = sidebarAnimationGeneration
        button.isHidden = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self, weak button] in
            guard let self, generation == self.sidebarAnimationGeneration else { return }
            button?.isHidden = false
        }
    }

    /// Sets the main folder once, loads its references from `.pre/`, and shows its files.
    func open(main url: URL) {
        guard let workspace = try? LocalWorkspace(root: url),
              folders.setMain(workspace.root), let main = folders.main else { return }
        folders.mainName = projectName
        localWorkspace = workspace
        defer { if workspaces?.main === self { workspaces?.restore(key: main.path) } }
        columnVisibility = SidebarVisibility.isHidden(project: main.path) ? .detailOnly : .all
        reloadSettings()
        reloadTasks()
        plan.reload()
        restoreChats(main: main)
        folders.setReferences(ReferenceStore.load(main: projectRoot ?? main))
        // Follows the setting for an existing `.pre/`; a new one gets it when first written.
        try? PreFolder.applyGitSetting(main: main, keepOutOfGit: keepsDotPreOutOfGit)
        window?.representedURL = main
        restoreWorkspaceSize()
        refreshGit(immediate: true)
        restoreHostTerminals(main: main)
        restoreRemoteTasks(main: main)
        restoreArea(main: main)
        restoreDrafts(main: main)
        reconcileChatAutoArchive()
        let mainID = SmartEntry.folderID(main)
        let defaultSelection = sidebarClose.hidden.contains(mainID) ? nil : mainID
        selection = area.focusedEntry ?? defaultSelection
    }

    /// Unsaved edits a previous session left in drafts come back as unsaved files in the sidebar:
    /// files in this window's folders, and the main folder's untitled files.
    private func restoreDrafts(main: URL) {
        let folderURLs = [main] + folders.references
        for folder in folderURLs {
            for url in FileBuffer.draftFiles(in: folder) {
                let buffer = buffer(for: url)
                guard buffer.isDirty else { continue }
                let entry = SmartEntry.file(FileNode.canonical(url), relativeTo: folder)
                if recentFiles.index(of: entry.id) == nil { recentFiles.record(entry) }
            }
        }
        restoreUntitledDrafts(workspace: main)
    }

    /// Untitled files a previous session left in drafts. A window without a folder takes the
    /// folderless drafts when it is the only such window.
    func restoreUntitledDrafts(workspace main: URL?) {
        if main == nil, WorkspaceRegistry.shared.windows.contains(where: { $0 !== self && $0.mainFolder == nil }) { return }
        for draft in FileBuffer.untitledDrafts(workspace: main) {
            guard case let .untitled(_, id) = draft.owner, untitledBuffers[id] == nil,
                  let number = Int(id.dropFirst(SmartEntry.untitledPrefix.count)) else { continue }
            let entry = SmartEntry.untitled(number: number)
            let buffer = FileBuffer(untitledID: entry.id, title: draft.title ?? entry.title,
                                    defaultSaveDirectory: main, workspace: main, draft: draft)
            untitledBuffers[entry.id] = buffer
            configureBuffer(buffer)
            recentFiles.record(entry)
        }
    }

    private func restoreArea(main: URL) {
        isRestoringArea = true
        defer { isRestoringArea = false }
        fileModes.removeAll()
        closedPanes.removeAll()
        // Whatever showed before the folder (Home) gives way to its saved layout, or to nothing.
        guard let file = MainAreaStore.load(main: main) else {
            sidebarPins = SidebarPins()
            selectedTitlebarTaskLabel = nil
            area = MainAreaState()
            return
        }
        var state = file.state
        // A reference removed since the layout was saved, or an entry kind Pre no longer has
        // (the old Workspaces entry), leaves nothing to show. Keep Git entries while `refreshGit()`
        // finishes probing; non-repo folders prune them once `refreshGit()` resolves.
        state.prune { id in
            id.hasPrefix("file:") || Self.isGitEntryID(id) || entry(id: id) != nil
                || (id.hasPrefix("folder:") && file.recentFolders.contains(String(id.dropFirst(7))))
        }
        var recents = RecentFiles()
        let restoredPins = SidebarPins(pinned: file.pinned, unpinned: Set(file.unpinned), order: file.persistentOrder ?? [])
        let restoredUnread = file.unread ?? []
        let restoredProtected = Set(state.layout.leaves.map(\.entry)).union(restoredPins.pinned).union(restoredUnread)
        let folderURLs = [folders.main].compactMap { $0 } + folders.references
        func fileEntry(_ url: URL) -> SmartEntry {
            let folder = folderURLs.first { url.path.hasPrefix(FileNode.canonical($0).path + "/") }
            return SmartEntry.file(url, relativeTo: folder)
        }
        for path in file.recentFiles.reversed() { recents.record(fileEntry(URL(filePath: path)), preserving: restoredProtected) }
        for path in file.recentFolders.reversed() {
            let url = FileNode.canonical(URL(filePath: path))
            guard !folders.entries.contains(where: { $0.id == SmartEntry.folderID(url) }) else { continue }
            let folder = folderURLs.first { url.path.hasPrefix(FileNode.canonical($0).path + "/") }
            recents.record(.folder(url, relativeTo: folder), preserving: restoredProtected)
        }
        for leaf in state.layout.leaves where leaf.entry.hasPrefix("file:") {
            if !recents.entries.contains(where: { $0.id == leaf.entry }) {
                recents.record(fileEntry(URL(filePath: String(leaf.entry.dropFirst(5)))), preserving: restoredProtected)
            }
        }
        for id in restoredPins.pinned where id.hasPrefix("file:") && MainAreaStore.exists(id) {
            if !recents.entries.contains(where: { $0.id == id }) {
                recents.record(fileEntry(URL(filePath: String(id.dropFirst(5)))), preserving: restoredProtected)
            }
        }
        recentFiles = recents
        unreadEntries = restoredUnread.filter { recents.index(of: $0) != nil }
        syncShownToolFlags(for: state.layout, pinned: restoredPins.pinned)
        sidebarPins = restoredPins
        sidebarClose = SidebarClose(hidden: Set(file.hidden))
        selectedTitlebarTaskLabel = file.selectedTask
        area = state
    }

    private func syncShownToolFlags(for layout: MainAreaLayout, pinned: [String]) {
        let entries = Set(layout.leaves.map(\.entry)).union(pinned)
        if entries.contains(SmartEntry.homeID) { folders.isHomeShown = true }
        if entries.contains(SmartEntry.userGuide.id) { folders.isGuideShown = true }
        if entries.contains(SmartEntry.settingsID) { folders.isSettingsShown = true }
        if entries.contains(SmartEntry.findID) { folders.isFindShown = true }
        if entries.contains(SmartEntry.historyID) { folders.isHistoryShown = true }
        if entries.contains(SmartEntry.problemsID) { folders.isProblemsShown = true }
        if entries.contains(SmartEntry.configureBuildID) { folders.isTasksEditorShown = true }
        if entries.contains(SmartEntry.worktreesID) { folders.isWorktreesShown = true }
        if entries.contains(SmartEntry.githubID) { folders.isGitHubShown = true }
    }

    static func isGitEntryID(_ id: String) -> Bool {
        id == "persistent.changes" || id == SmartEntry.worktreesID || id == SmartEntry.githubID || id.hasPrefix("git-commit/") || id.hasPrefix("git-diff/")
            || id.hasPrefix(SmartEntry.branchDiffPrefix)
    }

    func pruneUnavailableGitEntries() {
        guard git == nil else { return }
        var updated = area
        updated.prune { !Self.isGitEntryID($0) }
        guard updated != area else { return }
        area = updated
        if area.focusedEntry == nil, let main = folders.main {
            let mainID = SmartEntry.folderID(main)
            selection = sidebarClose.hidden.contains(mainID) ? nil : mainID
        } else {
            syncSelection()
        }
    }

    func saveArea() {
        guard !isRestoringArea, !deferAreaSave, persistsArea, let main = folders.main,
              FileManager.default.fileExists(atPath: main.path) else { return }
        do {
            try MainAreaStore.save(.init(state: area, recentFiles: recentFiles.entries.filter { $0.kind == .file }.compactMap { $0.url?.path },
                                         recentFolders: recentFiles.entries.filter { $0.kind == .folder }.compactMap { $0.url?.path },
                                         hidden: Array(sidebarClose.hidden),
                                         pinned: sidebarPins.pinned,
                                         unpinned: Array(sidebarPins.unpinned),
                                         persistentOrder: sidebarPins.order,
                                         unread: unreadEntries.filter { id in recentFiles.index(of: id) != nil },
                                         selectedTask: selectedTitlebarTaskLabel),
                                   main: main, keepOutOfGit: keepsDotPreOutOfGit)
        } catch {
            NSLog("Pre: couldn't save the main area: \(error)")
        }
    }

    /// Adds a reference folder and shows it; an existing folder is just shown.
    @discardableResult
    func addReference(_ url: URL) -> WindowFolders.AddResult {
        let result = folders.addReference(url)
        if result != .noMainFolder { sidebarClose.unhide(SmartEntry.folderID(url)) }
        if result == .added { saveReferences() }
        if result != .noMainFolder { selection = SmartEntry.folderID(url) }
        return result
    }

    /// Takes a reference out of the window (a sidebar close) and returns where it was, so an
    /// undo can put it back. Its explorer is kept, for the same reason.
    func removeReference(_ url: URL) -> Int? {
        let url = FileNode.canonical(url)
        guard let index = folders.references.firstIndex(of: url) else { return nil }
        folders.removeReference(url)
        saveReferences()
        return index
    }

    func restoreReference(_ url: URL, at index: Int) {
        folders.insertReference(url, at: index)
        saveReferences()
    }

    func markHistoryShown() {
        if !folders.isHistoryShown { folders.isHistoryShown = true }
    }

    func markGitHubShown() {
        if !folders.isGitHubShown { folders.isGitHubShown = true }
    }

    func markProblemsShown() {
        if !folders.isProblemsShown { folders.isProblemsShown = true }
    }

    func markTasksEditorShown() {
        if !folders.isTasksEditorShown { folders.isTasksEditorShown = true }
    }

    /// Go › Home: pinned without a folder, otherwise shown as an ordinary entry.
    func showHome(asPopup: Bool? = nil) {
        if folders.main != nil { folders.isHomeShown = true }
        sidebarClose.unhide(SmartEntry.homeID)
        let home = entry(id: SmartEntry.homeID) ?? .home(pinned: folders.main == nil)
        if area.isLaunchingPopup, asPopup == nil { openFromView(home) }
        else { open(home, asPopup: asPopup) }
    }

    func showGuide(topic: GuideTopic? = nil, asPopup: Bool? = nil) {
        if let topic {
            guideLibrary.filter = ""
            guideLibrary.selection = topic.id
        }
        let guide = SmartEntry.userGuide
        folders.isGuideShown = true
        sidebarClose.unhide(guide.id)
        if let asPopup {
            open(guide, asPopup: asPopup)
        } else if let pane = area.layout.pane(containing: guide.id) {
            focusPane(pane)
        } else if area.popup?.entry != guide.id {
            open(guide)
        }
    }

    /// Opens Settings at Hosts.
    func showHostSettings() {
        settingsViewState.show(.hosts)
        showSettings(scope: .global)
    }

    /// Opens Settings at Agents › Profiles.
    func showProfileSettings() {
        settingsViewState.show(.profiles)
        showSettings(scope: .global)
    }

    /// Pre › Settings… (`⌘,`): opens Settings inside this window as a dynamic smart entry,
    /// opened where Utilities entries open (or focusing its existing docked pane if already open).
    /// Passing `focusKey` scrolls to and highlights that setting.
    func showSettings(focusKey: String? = nil, scope: SettingsLayerKind? = nil, asPopup: Bool? = nil) {
        if let scope {
            settingsViewState.scope = (scope == .workspace && mainFolder == nil) ? .global : scope
        } else if mainFolder == nil && settingsViewState.scope == .workspace {
            settingsViewState.scope = .global
        }
        if let focusKey {
            settingsViewState.focus(key: focusKey, in: SettingsManager.shared.registry)
        }
        folders.isSettingsShown = true
        sidebarClose.unhide(SmartEntry.settingsID)
        let settingsEntry = entry(id: SmartEntry.settingsID) ?? .settings()
        if let asPopup {
            open(settingsEntry, asPopup: asPopup)
        } else if let pane = area.layout.pane(containing: SmartEntry.settingsID) {
            focusPane(pane)
        } else if area.popup?.entry == SmartEntry.settingsID {
            // Already open as a popup; keep it presented with updated focus/scope.
        } else {
            open(settingsEntry)
        }
    }

    /// Edit › Find › Find in Files… (`⇧⌘F`): opens Find inside this window as a dynamic smart
    /// entry opened where Utilities entries open (popup by default), or focuses it if already docked.
    func showFindInFiles(query: String? = nil, asPopup: Bool? = nil) {
        guard mainFolder != nil else { NSSound.beep(); return }
        let alreadyFocusedFind = area.activeEntry == SmartEntry.findID
        if let query {
            findViewState.queryText = query
            findViewState.scheduleSearch(in: self, immediate: true)
        } else if !alreadyFocusedFind,
                  let selected = (activeEditorBuffer ?? focusedLayoutEditorBuffer)?.selectedSingleLineText,
                  selected != findViewState.queryText {
            findViewState.queryText = selected
            findViewState.scheduleSearch(in: self, immediate: true)
        }
        folders.isFindShown = true
        sidebarClose.unhide(SmartEntry.findID)
        let findEntry = entry(id: SmartEntry.findID) ?? .find()
        if let asPopup {
            open(findEntry, asPopup: asPopup)
        } else if area.isLaunchingPopup {
            openFromView(findEntry)
        } else if let pane = area.layout.pane(containing: SmartEntry.findID) {
            focusPane(pane)
        } else if area.popup?.entry == SmartEntry.findID {
            // Already open as a popup; keep presented and refocus query field.
        } else {
            open(findEntry)
        }
        findViewState.focusRequest += 1
        // Also nudge focus on next run loop in case the popup card mounts asynchronously.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            self?.findViewState.focusRequest += 1
        }
    }

    /// Opens a Find in Files match as a popup (or in a pane or split), jumps to the matched line/column, highlights the match,
    /// and records Back/Forward navigation.
    func openSearchMatch(_ result: SearchFileResult, match: SearchMatch, placement: LinkPlacement = .automatic) {
        if let departureBuffer = activeEditorBuffer ?? focusedLayoutEditorBuffer {
            let pos = departureBuffer.currentLineAndColumn
            recordNavigation(url: departureBuffer.url, line: pos.line, column: pos.column)
        }
        let canonical = FileNode.canonical(result.fileURL)
        let fileEntry = SmartEntry.file(canonical, relativeTo: result.rootURL)
        fileModes[fileEntry.id] = nil
        sidebarClose.unhide(fileEntry.id)
        recordRecent(fileEntry)
        saveArea()

        isNavigatingHistory = true
        openLink(fileEntry, placement: placement, from: SmartEntry.findID)

        let targetBuffer = buffer(for: canonical)
        // Continue the search in the file: its Find bar takes the same query and options, with
        // the clicked match selected and active (in a popup, level with the clicked result).
        let query = findViewState.currentQuery
        let lineFraction = area.popup?.entry == fileEntry.id ? popupLineFraction() : nil
        func reveal() {
            targetBuffer.revealSearchMatch(line: match.line, column: match.column, length: match.utf16Length,
                                           query: query, lineFraction: lineFraction)
        }
        reveal()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard let self else { return }
            reveal()
            self.isNavigatingHistory = false
            self.recordNavigation(url: canonical, line: match.line, column: match.column, forceNew: true)
        }
    }

    /// Where the pointer sits within the open popup's editor, as a fraction of its height below
    /// the header, so a Find match can scroll level with the result that was clicked.
    private func popupLineFraction() -> CGFloat? {
        guard let frame = popupFrame(), let window = NSApp.keyWindow, let content = window.contentView,
              let event = NSApp.currentEvent,
              [.leftMouseDown, .leftMouseUp, .otherMouseUp].contains(event.type) else { return nil }
        var point = content.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if !content.isFlipped { point.y = content.bounds.height - point.y }
        let body = frame.height - PopupMetrics.headerHeight
        guard body > 0 else { return nil }
        return min(max((point.y - frame.minY - PopupMetrics.headerHeight) / body, 0.1), 0.9)
    }

    /// Resolved `workspace.keepPreOutOfGit` setting for this window (global -> `.pre/settings.json`).
    var keepsDotPreOutOfGit: Bool {
        settings.bool(for: .workspaceKeepPreOutOfGit)
    }

    private func updateWatcher() {
        let wanted = ([folders.main].compactMap { $0 } + folders.references).map(FileNode.canonical)
        guard wanted != watchedFolders else { return }
        watchedFolders = wanted
        reloadLanguages()
        reloadSettings()
        reloadTasks()
        plan.reload()
        watcher?.stop()
        watcher = FolderWatcher(folders: wanted) { [weak self] events in self?.diskChanged(events) }
    }

    /// Stops FSEvents delivery immediately (non-blocking) so tearing down a window or removing
    /// its worktree never floods the main actor with disk-change events.
    func stopWatcher() {
        watcher?.stop()
        watcher = nil
        plan.stopWatching()
    }

    /// Files and folders changed on disk (by this app, an agent, Git, a task or Terminal).
    func diskChanged(_ events: [DiskEvent]) {
        if let mainFolder, events.contains(where: { DiskChanges.url($0.url, isAtOrUnder: mainFolder) }) { refreshGit() }
        if let workspaceLanguages, SyntaxPreferences.affects(workspaceLanguages, events) { reloadLanguages() }
        if let workspaceSettingsURL, SettingsManager.affects(workspaceSettingsURL, events) { reloadSettings() }
        if let workspaceTasksURL, SettingsManager.affects(workspaceTasksURL, events) {
            // The project's workspaces share the file, and only this folder's watcher sees it change.
            for model in workspaces?.all ?? [self] { model.reloadTasks() }
        } else if let mainFolder,
                  TaskDetector.builtIn.markerFiles.contains(where: { SettingsManager.affects(mainFolder.appending(path: $0), events) }) {
            reloadTasks()
        }
        if let mainFolder, PlanLocation.affectsDiscovery(workspace: mainFolder, events: events) { plan.reload() }
        if let mainFolder,
           events.contains(where: {
               DiskChanges.url($0.url, isAtOrUnder: mainFolder.appending(path: ".pre/skills"))
                   || DiskChanges.url($0.url, isAtOrUnder: mainFolder.appending(path: ".agents/skills"))
           }) {
            reloadSkills()
        }
        let fileManager = FileManager.default
        let changes = DiskChanges(events) { fileManager.fileExists(atPath: $0.path) }
        guard !changes.isEmpty else { return }
        for explorer in explorers.values {
            explorer.outline.refresh(changes)
            if !explorer.selection.isEmpty {
                explorer.selection = Set(explorer.selection.map { changes.destination(of: $0) ?? $0 })
            }
            if let primary = explorer.primarySelection, let moved = changes.destination(of: primary) {
                explorer.primarySelection = moved
            }
            if let moved = changes.destination(of: explorer.browsedFolder) {
                explorer.browsedFolder = moved
            }
        }
        if !changes.renames.isEmpty { followRenames(changes) }
        dropMissingFiles()
        for (url, buffer) in buffers
        where changes.changed.contains(url) || changes.rescans.contains(where: { DiskChanges.url(url, isAtOrUnder: $0) }) {
            buffer.diskChanged()
        }
        if !findViewState.queryText.isEmpty, events.contains(where: { event in
            event.mustRescan || searchRoots.contains { root in
                guard let path = FileNode.relativePath(of: event.url, from: root.url) else {
                    return event.url == root.url
                }
                return !WorkspaceSearchEngine.hasExcludedComponent(path)
            }
        }) {
            findViewState.filesChanged(in: self)
        }
    }

    /// Close on a deleted file's banner: the file and its entry go, with no prompt (the
    /// banner already said it is gone; Save would have recreated it).
    /// Don't Save: back to the file on disk, or, for a file deleted on disk, drop it, so Save
    /// All can't recreate it later.
    func discardEdits(_ buffer: FileBuffer) {
        if !buffer.isUntitled, buffer.diskState == .deleted { discardDeletedFile(buffer.url) } else { buffer.revert() }
    }

    func discardDeletedFile(_ url: URL) {
        let url = FileNode.canonical(url)
        let id = SmartEntry.file(url, relativeTo: nil).id
        area.remove(id)
        fileModes.removeValue(forKey: id)
        sidebarPins.remove(id)
        recentFiles.remove(id)
        buffers[url]?.discardDraft()
        buffers[url] = nil
        unsavedEntries.remove(id)
        window?.isDocumentEdited = !unsavedEntries.isEmpty
        syncSelection()
    }

    /// Applies a rename performed inside Pre immediately without waiting for FSEvents.
    func applyLocalRename(_ changes: DiskChanges, selecting target: URL?) {
        for explorer in explorers.values {
            explorer.outline.refresh(changes)
            var updated = false
            if !explorer.selection.isEmpty {
                let remapped = Set(explorer.selection.map { changes.destination(of: $0) ?? $0 })
                if remapped != explorer.selection {
                    explorer.selection = remapped
                    updated = true
                }
            }
            if let primary = explorer.primarySelection, let moved = changes.destination(of: primary) {
                explorer.primarySelection = moved
                updated = true
            }
            if let moved = changes.destination(of: explorer.browsedFolder) {
                explorer.browsedFolder = moved
            }
            if !updated, let target, DiskChanges.url(target, isAtOrUnder: explorer.root),
               explorer.outline.rows.contains(where: { $0.id == target }) {
                explorer.selectSingle(target)
            }
        }
        followRenames(changes)
    }

    /// Removes open panes, popups, buffers and sidebar entries at or under a trashed path.
    func removeItemsAtOrUnder(_ target: URL) {
        let target = FileNode.canonical(target)
        var candidateIDs = Set<SmartEntry.ID>()
        for entry in recentFiles.entries where entry.url.map({ DiskChanges.url($0, isAtOrUnder: target) }) == true {
            candidateIDs.insert(entry.id)
        }
        for leaf in area.layout.leaves where leaf.entry.hasPrefix("file:") {
            let url = FileNode.canonical(URL(filePath: String(leaf.entry.dropFirst(5))))
            if DiskChanges.url(url, isAtOrUnder: target) { candidateIDs.insert(leaf.entry) }
        }
        for popup in area.popups where popup.entry.hasPrefix("file:") {
            let url = FileNode.canonical(URL(filePath: String(popup.entry.dropFirst(5))))
            if DiskChanges.url(url, isAtOrUnder: target) { candidateIDs.insert(popup.entry) }
        }
        for url in buffers.keys where DiskChanges.url(url, isAtOrUnder: target) {
            candidateIDs.insert(SmartEntry.file(url, relativeTo: nil).id)
            buffers[url]?.discardDraft()
            buffers[url] = nil
        }
        for id in candidateIDs {
            area.remove(id)
            fileModes.removeValue(forKey: id)
            sidebarPins.remove(id)
            sidebarClose.remove(id)
            recentFiles.remove(id)
            unsavedEntries.remove(id)
        }
        window?.isDocumentEdited = !unsavedEntries.isEmpty
        syncSelection()
        saveArea()
    }

    /// Renamed (or moved) files keep their entry's place in the sidebar, their pane, and
    /// their buffer, with its unsaved edits and undo history.
    private func followRenames(_ changes: DiskChanges) {
        var knownFileIDs = Set<SmartEntry.ID>()
        for entry in recentFiles.entries where entry.kind == .file { knownFileIDs.insert(entry.id) }
        for url in buffers.keys { knownFileIDs.insert(SmartEntry.file(url, relativeTo: nil).id) }
        for leaf in area.layout.leaves where leaf.entry.hasPrefix("file:") { knownFileIDs.insert(leaf.entry) }
        for popup in area.popups where popup.entry.hasPrefix("file:") { knownFileIDs.insert(popup.entry) }
        for id in sidebarPins.pinned where id.hasPrefix("file:") { knownFileIDs.insert(id) }
        for id in sidebarPins.order where id.hasPrefix("file:") { knownFileIDs.insert(id) }
        for id in sidebarClose.hidden where id.hasPrefix("file:") { knownFileIDs.insert(id) }
        if let id = selection, id.hasPrefix("file:") { knownFileIDs.insert(id) }

        var changed = false
        // Re-key buffers first so any SwiftUI update triggered below immediately sees the moved buffer,
        // and never let a stale/failed entry overwrite an already-moved healthy buffer.
        for (url, buffer) in Array(buffers) {
            guard let moved = changes.destination(of: url), moved != url else { continue }
            buffers[url] = nil
            if let existing = buffers[moved], existing.failure == nil || buffer.failure != nil {
                continue
            }
            buffers[moved] = buffer
            buffer.moved(to: moved)
            applySettings(to: buffer)
            navigationHistory.rename(from: url, to: moved)
            changed = true
        }
        for oldID in knownFileIDs {
            let oldURL = FileNode.canonical(URL(filePath: String(oldID.dropFirst(5))))
            guard let moved = changes.destination(of: oldURL), moved != oldURL else { continue }
            let renamed = SmartEntry.file(moved, relativeTo: containingFolder(of: moved))
            recentFiles.replace(oldID, with: renamed)
            area.rename(entry: oldID, to: renamed.id)
            sidebarPins.rename(entry: oldID, to: renamed.id)
            sidebarClose.rename(entry: oldID, to: renamed.id, renamedEntry: renamed)
            if let mode = fileModes.removeValue(forKey: oldID) { fileModes[renamed.id] = mode }
            if selection == oldID { selection = renamed.id }
            if unsavedEntries.remove(oldID) != nil { unsavedEntries.insert(renamed.id) }
            renamePopupEntry(oldID, renamed)
            changed = true
        }
        for entry in recentFiles.entries where entry.kind == .folder {
            guard let url = entry.url, let moved = changes.destination(of: url), moved != url else { continue }
            let renamed = SmartEntry.folder(moved, relativeTo: containingFolder(of: moved))
            recentFiles.replace(entry.id, with: renamed)
            area.rename(entry: entry.id, to: renamed.id)
            sidebarPins.rename(entry: entry.id, to: renamed.id)
            sidebarClose.rename(entry: entry.id, to: renamed.id, renamedEntry: renamed)
            if selection == entry.id { selection = renamed.id }
            renamePopupEntry(entry.id, renamed)
            changed = true
        }
        if changed { saveArea() }
    }

    /// A file deleted on disk leaves the sidebar unless it is showing or has unsaved edits;
    /// those stay, so the work in them isn't lost.
    private func dropMissingFiles() {
        var changed = false
        for entry in recentFiles.entries {
            guard let url = entry.url, !FileManager.default.fileExists(atPath: url.path) else { continue }
            let shown = area.layout.pane(containing: entry.id) != nil || area.popup?.entry == entry.id
            if shown || buffers[url]?.isDirty == true { continue }
            fileModes.removeValue(forKey: entry.id)
            sidebarPins.remove(entry.id)
            recentFiles.remove(entry.id)
            buffers[url] = nil
            if selection == entry.id { selection = area.focusedEntry }
            changed = true
        }
        if changed { saveArea() }
    }

    func containingFolder(of url: URL) -> URL? {
        ([folders.main].compactMap { $0 } + folders.references).first {
            DiskChanges.url(url, isAtOrUnder: FileNode.canonical($0)) && url != FileNode.canonical($0)
        }
    }

    var openExplorers: [FileExplorerModel] { Array(explorers.values) }

    func explorer(for folder: URL) -> FileExplorerModel {
        let folder = FileNode.canonical(folder)
        if let explorer = explorers[folder] { return explorer }
        // Each reference folder is its own local root; only the main folder's identity runs tasks.
        let workspace = localWorkspace.flatMap { $0.root == folder ? $0 : nil } ?? LocalWorkspace(path: folder.path)
        let explorer = FileExplorerModel(workspace: workspace)
        explorers[folder] = explorer
        return explorer
    }

    /// A fresh explorer for `folder` next time it shows: collapsed, default layout, nothing selected.
    func resetExplorer(for folder: URL) {
        explorers.removeValue(forKey: FileNode.canonical(folder))
    }

    private func saveReferences() {
        guard let main = projectRoot else { return }
        do {
            try ReferenceStore.save(folders.references, main: main, keepOutOfGit: keepsDotPreOutOfGit)
            for sibling in workspaces?.all ?? [] where sibling !== self {
                sibling.folders.setReferences(folders.references)
            }
        } catch {
            NSLog("Pre: couldn't save reference folders: \(error)")
        }
    }
}

/// What the sidebar shows: the window's own entries, or a prototype fixture.
enum SidebarSource {
    static let defaultsKey = SidebarFixture.defaultsKey
    /// Stored value for the real entries; any other value names a `SidebarFixture`.
    static let workspace = "workspace"

    static func entries(for name: String, folders: WindowFolders, recentFiles: [SmartEntry] = [],
                        unsaved: Set<SmartEntry.ID> = [], git: GitWorkspace? = nil,
                        remoteChangeCount: Int, gitHub: GitHubState? = nil,
                        terminals: [SmartEntry] = [], builds: [SmartEntry] = [],
                        chats: [SmartEntry] = []) -> [SmartEntry] {
        if let fixture = SidebarFixture(rawValue: name) { return fixture.entries }
        let gitEntries: [SmartEntry] = git.map { repo in
            var result = [repo.changes(remoteCount: remoteChangeCount)]
            if repo.worktrees.count > 1 || folders.isWorktreesShown {
                result.append(repo.worktreesEntry)
            }
            if folders.isGitHubShown {
                result.append(.github(pinned: false,
                                      detail: gitHub?.repository.map { "\($0.owner)/\($0.name)" },
                                      unresolvedCount: gitHub?.unresolvedReviewCount ?? 0))
            }
            return result
        } ?? []
        return folders.entries + gitEntries + chats + terminals + builds + recentFiles.filter { recent in
            // A folder that became the main folder or a reference shows only that entry.
            recent.kind != .folder || !folders.entries.contains { $0.id == recent.id }
        }.map { entry in
            var entry = entry
            if unsaved.contains(entry.id) { entry.badge = .unsaved }
            return entry
        } + (git?.commits ?? [])
    }
}

/// Isolates `displayedSelection` observation of `SwipeController.SelectionState` to the sidebar
/// column so toggling `leftSwipingID` never rebuilds `WorkspaceWindow`, `MainAreaTree`, or `TitlebarContent`.
private struct SidebarColumn: View {
    let list: SidebarList
    @ObservedObject var model: WorkspaceWindowModel
    let swipe: SwipeController
    @ObservedObject var swipeSelection: SwipeController.SelectionState

    // Keep the native selection only when the popup came from the already-selected row
    // (so accent blue crossfades smoothly into gray). An unselected row stays unselected in
    // the List so it never flashes accent blue while the gray highlight fades in. While the
    // selected row is left-swiped (or showing Save / Discard actions), hide the stationary native
    // pill so the row's own highlight pill moves with it. Ignore sidebar arrow-key changes while
    // a popup is open.
    private var displayedSelection: Binding<SmartEntry.ID?> {
        Binding {
            if let popup = model.area.popup {
                return model.selection == popup.entry ? popup.entry : nil
            }
            if let swiping = swipeSelection.leftSwipingID, model.selection == swiping {
                return nil
            }
            return model.selection
        } set: { value in
            if let value, model.workspaces?.route(value) == true { return }
            guard model.area.popup == nil else { return }
            // Ignore the List echoing nil back while a left swipe temporarily hides the native pill
            // or during a structural row update while a pane is focused in the main area.
            if value == nil, model.area.focusedEntry != nil { return }
            if value == nil, let swiping = swipeSelection.leftSwipingID, model.selection == swiping { return }
            if swipe.revealedCloseID != nil { swipe.cancelRevealedClose() }
            if value != model.selection, let value, let entry = list.entry(id: value) {
                swipe.preparePaneOpening(entry, in: model)
            }
            model.selection = value
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let group = model.workspaces, group.showsPicker(for: model) {
                WorkspacePicker(group).padding(.horizontal, 12).padding(.vertical, 6)
            }
            SmartEntrySidebar(list: list, selection: displayedSelection, swipe: swipe)
        }
    }
}

/// One window: the smart-entry sidebar and the main area. Each window owns its own state
/// and at most one folder, which the scene restores with the window.
struct WorkspaceWindow: View {
    static let sceneID = "workspace"

    @Binding var folder: URL?
    @StateObject private var group = ProjectWorkspaces(WorkspaceWindowModel())

    var body: some View {
        CheckoutWindow(folder: $folder, model: group.active)
            .id(ObjectIdentifier(group.active))
            .onDisappear { group.all.forEach { $0.closeCheckout() } }
    }
}

private struct CheckoutWindow: View {
    @Binding var folder: URL?
    @AppStorage(SidebarSource.defaultsKey) private var sourceName = SidebarSource.workspace
    @ObservedObject var model: WorkspaceWindowModel
    @StateObject private var swipe = SwipeController()
    @Environment(\.openWindow) private var openWindow

    private var list: SidebarList { model.sidebarList(source: sourceName) }

    // Reserve the control row inside each column so their backgrounds and divider
    // continue through the header, just as they do under the windowed title bar.
    private var fullScreenHeaderInset: CGFloat {
        model.isFullScreen ? TitlebarContent.fullScreenHeight : 0
    }

    private var workspaceSplit: some View {
        NavigationSplitView(columnVisibility: $model.columnVisibility) {
            SidebarColumn(list: list, model: model, swipe: swipe, swipeSelection: swipe.selectionState)
                .onChange(of: list.recent.map(\.id)) { _, ids in
                    if model.heldSidebarOrder != nil && model.heldSidebarOrder != ids {
                        model.heldSidebarOrder = ids
                    }
                }
                .onHover { model.updateSidebarHold(hovered: $0) }
                .onDisappear { model.updateSidebarHold(hovered: false) }
                .safeAreaPadding(.top, fullScreenHeaderInset)
                .scrollContentBackground(model.isFullScreen ? .hidden : .automatic)
                .background {
                    if model.isFullScreen { PaneColors.sidebarBackground.ignoresSafeArea() }
                }
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 360)
                // Without this, every window after the first opened with a 144 pt sidebar:
                // the column width alone wasn't applied to new windows.
                .frame(minWidth: 200, idealWidth: 240)
                .toolbar(removing: .sidebarToggle)
                // The sidebar's toolbar item stays beside the traffic lights when the sidebar
                // collapses, so one button serves both states. While the sidebar is shown, a
                // flexible spacer pushes it to the sidebar's trailing edge.
                .toolbar {
                    ToolbarSpacer(.flexible, placement: .primaryAction)
                    ToolbarItem(placement: .primaryAction) {
                        if model.showsTitlebarItem(.sidebarToggle) {
                            SidebarToggleButton(columnVisibility: $model.columnVisibility)
                                .contextMenu { TitlebarItemsMenu(window: model) }
                        }
                    }
                    .sharedBackgroundVisibility(.hidden)
                }
        } detail: {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    swipe.mainAreaFrame = frame
                    model.mainAreaFrame = frame
                }
                .padding(.top, fullScreenHeaderInset)
                .background(Color(nsColor: .underPageBackgroundColor).ignoresSafeArea(edges: .top))
                // Opening a popup's entry in a pane (a menu, a drop) ends the popup stack.
                .onChange(of: model.area.popups.map(\.entry)) { popupEntryChanged() }
                .onChange(of: model.area.layout.root) { swipe.endPopupIfShownInLayout(model.area.layout) }
                // Saving or reverting a file elsewhere (e.g. ⌘S) cancels its revealed Save / Discard actions.
                .onChange(of: model.unsavedEntries) {
                    if let id = swipe.revealedCloseID, model.swipeActions(id) != swipe.revealedActions {
                        swipe.cancelRevealedClose()
                    }
                }
        }
    }

    private var configuredSplit: some View {
        workspaceSplit
        .safeAreaInset(edge: .bottom) {
            if !model.gitProblem.isEmpty { Text(model.gitProblem) }
        }
        .navigationTitle(model.windowDisplayTitle)
        // The input box shows the title while idle; the window keeps it for the Window menu.
        .toolbar(removing: .title)
        // Full-screen AppKit chrome covers controls drawn underneath the toolbar.
        .toolbarVisibility(model.isFullScreen ? .hidden : .automatic, for: .windowToolbar)
        .windowToolbarFullScreenVisibility(.onHover)
        .ignoresSafeArea(edges: model.isFullScreen ? .top : [])
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .focusedSceneObject(model)
        .focusedSceneObject(swipe.commandState)
        .sheet(item: $model.runOptions) { RunOptionsSheet(options: $0) }
        .sheet(isPresented: $model.isAddingRunHost) {
            AddHostSheet(aliases: ExecutionHostsModel.shared.availableAliases()) {
                ExecutionHostsModel.shared.add($0)
                model.chooseRunHost($0)
            }
        }
        .hostBranchSync(model.hostBranches)
        .background { PlanDialogs(plan: model.plan) }
        .sheet(item: $model.terminalOptions) { TerminalOptionsSheet(options: $0) }
        .sheet(item: $model.headerCustomization) {
            HeaderCustomizationSheet($0, settings: model.settings) { SettingsManager.shared.setGlobal($1, forKey: $0) }
        }
        // Selecting an entry opens it at its kind's default location.
        .onChange(of: model.selection) {
            if let id = model.selection, let entry = model.entry(id: id) {
                model.selectionChanged(to: entry)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            if let window = note.object as? NSWindow, window === model.window {
                WorkspaceRegistry.shared.noteActive(model)
                model.refreshGit()
                model.refreshChosenHost()
            }
        }
        .onChange(of: model.git?.changes(remoteCount: model.remoteChangeCount)) { refreshEntries() }
        .onChange(of: model.sidebarPins) { refreshEntries() }
        .onChange(of: model.recentFiles) { refreshEntries() }
        .onChange(of: sourceName) {
            model.persistsArea = sourceName == SidebarSource.workspace
            model.resetSidebarCloseForSourceChange()
            model.area = MainAreaState()
            model.fileModes.removeAll()
            model.selection = nil
            refreshEntries()
        }
        .onChange(of: folder) { if let folder { model.open(main: folder) } }
        .onChange(of: model.folders) {
            if model.workspaces?.main === model, folder != model.mainFolder { folder = model.mainFolder }
            WorkspaceRegistry.shared.window(model, holds: model.mainFolder)
            refreshEntries()
        }
        .onChange(of: model.terminalHistory) { refreshEntries() }
        .onChange(of: model.terminals) { refreshEntries() }
    }

    private var observedSplit: some View {
        configuredSplit
            .onChange(of: model.git?.worktreesEntry) { refreshEntries() }
            .onChange(of: model.tasksCatalog) { refreshEntries() }
            .onChange(of: model.taskRuns) {
                refreshEntries()
                if let id = swipe.revealedCloseID, model.swipeActions(id) != swipe.revealedActions {
                    swipe.cancelRevealedClose()
                }
            }
            .onChange(of: model.configurationProblems) { old, new in
                if new.contains(where: { !old.contains($0) }) {
                    model.sidebarActivity.record(SmartEntry.problemsID)
                    model.sidebarClose.unhide(SmartEntry.problemsID)
                }
                refreshEntries()
            }
            .onChange(of: model.problems) { refreshEntries() }
            .onChange(of: model.chats.sidebarEntries) { refreshEntries() }
            .onChange(of: model.claudeBackgroundTasks) { refreshEntries() }
    }

    var body: some View {
        observedSplit
        // Popups float over the whole window so the transform can start at a sidebar row.
        // The title bar band (drag strip and unified input box) goes above the content and
        // popups and below the toolbar's own items.
        .overlay {
            ZStack {
                MainAreaTree(model: model, controller: swipe,
                             popupState: swipe.popupState, layoutState: swipe.layoutState)
                    .workspaceFade(model.workspaces)
                    .ignoresSafeArea()
                TitlebarContent(model: model, layoutState: swipe.layoutState)
            }
        }
        .overlay { ExternalFileDropTarget(model: model).ignoresSafeArea() }
        // After the overlay, so the popup's content sees them too.
        .environmentObject(model)
        .background {
            WindowReader { window in
                window.titlebarSeparatorStyle = .none
                swipe.window = window
                model.window = window
                if window.isKeyWindow { WorkspaceRegistry.shared.noteActive(model) }
                WindowCloseGuard.install(on: window, model: model)
            }
        }
        .onAppear {
            model.persistsArea = sourceName == SidebarSource.workspace
            if let folder {
                if model.mainFolder == nil { model.open(main: folder) }
            } else {
                model.selection = SmartEntry.homeID
                model.restoreUntitledDrafts(workspace: nil)
            }
            WorkspaceRegistry.shared.window(model, holds: model.mainFolder)
            refreshEntries()
            model.refreshKeyResponder()
            let pendingFiles = WorkspaceRegistry.shared.takePendingFiles(for: model)
            if !pendingFiles.isEmpty {
                model.workspaces?.show(model)
                model.openAll(pendingFiles)
            }
            if let command = WorkspaceRegistry.shared.pendingUtility {
                WorkspaceRegistry.shared.pendingUtility = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    _ = model.perform(command)
                }
            }
        }
        .onDisappear { model.window = nil }
    }

    private func popupEntryChanged() {
        let modelIDs = Set(model.area.popups.map(\.entry))
        if modelIDs.isEmpty {
            guard !swipe.popups.isEmpty else { return }
            let anyInPane = swipe.popups.contains { !$0.keepsPane && model.area.layout.pane(containing: $0.entry.id) != nil }
            if anyInPane || swipe.popups.count > 1 {
                swipe.clearPopup()
            } else if let top = swipe.popup, !top.isDismissing {
                swipe.dismissPopup()
            }
            return
        }
        let stale = swipe.popups.contains { !$0.isDismissing && !modelIDs.contains($0.entry.id) }
        if stale {
            swipe.popups.removeAll { !$0.isDismissing && !modelIDs.contains($0.entry.id) }
        }
    }

    private func refreshEntries() {
        model.fixture = SidebarFixture(rawValue: sourceName)
        // Keep persistent entries (including user-pinned and hidden ones) and unpinned
        // built-in persistent entries reachable from the Go menu.
        let raw = SidebarSource.entries(for: sourceName, folders: model.folders,
                                        recentFiles: model.recentFiles.entries,
                                        unsaved: model.unsavedEntries, git: model.git,
                                        remoteChangeCount: model.remoteChangeCount, gitHub: model.gitHub,
                                        terminals: model.terminalSidebarEntries,
                                        builds: model.buildSidebarEntries,
                                        chats: model.chatSidebarEntries)
        let applied = model.sidebarPins.apply(to: raw)
        let currentlyPersistent = applied.filter(\.isPersistent)
        let currentlyPersistentIDs = Set(currentlyPersistent.map(\.id))
        let unpinnedBuiltIns = raw.filter { $0.isPersistent && !currentlyPersistentIDs.contains($0.id) }
            .compactMap { model.entry(id: $0.id) }
        model.persistentEntries = currentlyPersistent + unpinnedBuiltIns
        swipe.historyAction = { [weak model] id, forward in
            guard let model, model.area.popup == nil,
                  let pane = model.layout.pane(containing: id),
                  let destination = model.destinations(in: pane, forward: forward).first else { return nil }
            return { model.navigate(in: pane, offset: destination.offset) }
        }
        swipe.entryLookup = { [weak model] in model?.entry(id: $0) }
        swipe.popupOpened = { [weak model] entry, keepsPane, unhide in
            model?.popupOpened(entry, keepsPane: keepsPane, unhide: unhide)
        }
        swipe.popupDismissed = { [weak model] in model?.popupDismissed() }
        swipe.closesOnMinimize = { [weak model] id in model?.shouldCloseChatOnMinimize(id) ?? false }
        swipe.paneClosedOnMinimize = { [weak model] id in
            withAnimation(Motion.spring) { model?.removeChat(id) }
        }
        swipe.popupPoppedTo = { [weak model] id in model?.popupPoppedTo(id) }
        swipe.popupExpanded = { [weak model] mode in model?.expandPopup(committingMode: mode) }
        model.openSidebarCommand = { [weak model, weak swipe] entry, edge in
            if model?.workspaces?.route(entry.id) == true { return }
            guard let model else { return }
            if entry.kind == .file {
                let mode = FileViewMode.modeAfterRowClick(current: model.fileModes[entry.id],
                    isFocusedPane: model.area.focusedEntry == entry.id, isSplitting: edge != nil)
                model.fileModes[entry.id] = mode == .file ? nil : mode
            }
            // The launchers start a session, which `open` places.
            let isLauncher = [SmartEntry.terminalLauncherID, SmartEntry.chatLauncherID].contains(entry.id)
            if edge == nil, !isLauncher, model.opensAsPopup(entry) {
                if !model.area.popups.contains(where: { $0.entry == entry.id }) {
                    model.closeAllPopups()
                    swipe?.clearPopup()
                }
                swipe?.presentPopup(entry)
                return
            }
            swipe?.preparePaneOpening(entry, in: model)
            model.open(entry, splitting: edge)
        }
        model.presentPopup = { [weak swipe] in swipe?.presentPopup($0) }
        model.presentCommandPopup = { [weak swipe] entry in
            swipe?.clearPopup()
            swipe?.presentPopup(entry, origin: .command)
        }
        model.presentPanePopup = { [weak swipe] entry, fallback, unhide in
            guard let swipe else { return }
            swipe.presentPopup(entry, origin: swipe.viewOrigin(fallbackEntry: fallback), unhide: unhide)
        }
        model.presentPointerPopup = { [weak swipe] entry, peekMode in
            guard let swipe else { return }
            swipe.presentPopup(entry, peekMode: peekMode, origin: swipe.viewOrigin(besidePointer: true))
        }
        model.popupFrame = { [weak swipe] in
            guard let swipe, let popup = swipe.popup, !popup.isDismissing else { return nil }
            return swipe.targetFrame(for: popup)
        }
        model.isSidebarResponder = { [weak swipe] in swipe?.isSidebarResponder($0) ?? false }
        swipe.refreshSidebarFocus = { [weak model] in model?.refreshKeyResponder() }
        swipe.swipeActions = { [weak model] in model?.swipeActions($0) }
        swipe.closeEntry = { [weak model] in model?.closeFromSidebar($0, bySwipe: true) ?? false }
        swipe.saveAndCloseEntry = { [weak model] in model?.saveAndCloseFromSidebar($0) ?? false }
        swipe.discardAndCloseEntry = { [weak model] in model?.discardAndCloseFromSidebar($0) ?? false }
        model.clearClosingRow = { [weak swipe] in swipe?.clearClosingRow($0) }
        model.renamePopupEntry = { [weak swipe] oldID, renamed in swipe?.renamePopupEntry(from: oldID, to: renamed) }
        model.expandPresentedPopup = { [weak swipe] in swipe?.expandPopup() }
        model.chooseMainFolder = { [weak model, openWindow] in
            WorkspaceRegistry.shared.chooseFolder(from: model, openWindow: openWindow)
        }
        model.openWindowHandler = { [weak model, openWindow] url in
            WorkspaceRegistry.shared.open(url, from: model, openWindow: openWindow)
        }
        model.dismissRevealedClose = { [weak swipe] in swipe?.cancelRevealedClose() ?? false }
        model.dismissPopupForEscape = { [weak swipe] in
            guard let swipe, let popup = swipe.popup, !popup.isDismissing else { return false }
            swipe.dismissPopup()
            return true
        }
    }
}

extension WorkspaceWindowModel: CheckoutModel {
    var checkoutRoot: URL? { mainFolder }
    var checkoutProblem: String? { gitProblem.isEmpty ? nil : gitProblem }
    var checkoutHasEdits: Bool { !unsavedBuffers.isEmpty }
    var checkoutBusy: Bool {
        chats.sessions.contains { $0.isRunning || !backgroundTasks($0).isEmpty } ||
        !taskRuns.running.isEmpty || terminals.sessions.contains { $0.state == .busy } ||
        switchingBranch != nil || isCommitting
    }
    var checkoutEntries: [SmartEntry] {
        (gitFiles + chatSidebarEntries + terminalSidebarEntries + taskRuns.runs.map(\.entry))
            .filter { !sidebarClose.hidden.contains($0.id) }
    }
    func bindWorkspace(_ id: UUID) {
        hostBranches.workspaceID = id
        hostBranches.projectName = projectName
    }
    func openCheckoutEntry(_ entry: SmartEntry) { open(entry, asPopup: false) }
    func adoptWindow(from previous: WorkspaceWindowModel) {
        columnVisibility = previous.columnVisibility
        isFullScreen = previous.isFullScreen
        let source = UserDefaults.standard.string(forKey: SidebarSource.defaultsKey) ?? SidebarSource.workspace
        // nil stands for the gap between the two sections.
        func rows(_ model: WorkspaceWindowModel) -> [SmartEntry?] {
            let list = model.sidebarList(source: source)
            return list.visiblePersistent + [nil] + list.recent
        }
        // By what they show: the project's folder is a different one in each checkout, but looks the same.
        let old = rows(previous)
        arrivingSidebarRows = Set(rows(self).enumerated().compactMap { index, entry in
            guard let entry else { return nil }
            if old.indices.contains(index), let before = old[index], before.kind == entry.kind, before.title == entry.title { return nil }
            return entry.id
        })
    }
    func windowSettled() {}
    func loadCheckout(_ url: URL, id: UUID) throws -> WorkspaceWindowModel {
        let model = WorkspaceWindowModel()
        model.workspaces = workspaces
        model.open(main: url)
        WorkspaceRegistry.shared.window(model, holds: model.mainFolder)
        return model
    }
    func addCheckout(_ url: URL, branch: String, start: String?) async throws {
        guard let root = mainFolder else { throw GitServiceError.refused("Open a project first.") }
        let mode = start.map { GitWorktree.CreateMode.newBranch(name: branch, startPoint: $0) } ?? .existingBranch(name: branch)
        try await hostGit(at: root).addWorktree(destination: url.path, mode: mode, lockReason: nil)
        RunDestinations.shared.startWorktree(at: url, from: root)
    }
    func removeCheckout(_ url: URL) async throws {
        guard let root = mainFolder else { throw GitServiceError.refused("Open a project first.") }
        let child = workspaces?.all.first { $0.mainFolder?.path == url.path }
        child?.persistsArea = false
        do {
            try await hostGit(at: root).removeWorktree(path: url.path, force: false)
            GitWorktree.removeEmptyWorktreesDirectoryIfNeeded(forRemovedWorktree: url, mainCheckout: root)
        } catch {
            child?.persistsArea = true
            throw error
        }
    }
    func discardCheckout(_ url: URL) async throws {
        guard let root = mainFolder else { throw GitServiceError.refused("Open a project first.") }
        let child = workspaces?.all.first { $0.mainFolder?.path == url.path }
        child?.persistsArea = false
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            }
            // With the folder gone, Git drops its record without reading the checkout.
            do { try await hostGit(at: root).removeWorktree(path: url.path, force: true) } catch
                GitServiceError.failed(let message) where message.contains("is not a working tree") {}
            GitWorktree.removeEmptyWorktreesDirectoryIfNeeded(forRemovedWorktree: url, mainCheckout: root)
        } catch {
            child?.persistsArea = true
            throw error
        }
    }
    func offerHostRemoval(_ id: UUID, name: String, removed: URL) async {
        guard let root = checkoutRoot else { return }
        await hostBranches.offerWorkspaceDeletion(id, name: name, removed: removed, repository: root)
    }
    func refreshCheckout() { refreshGit(immediate: true) }
    func closeCheckout() {
        stopWatcher()
        gitRefresh?.cancel()
        findViewState.cancelSearch()
        intelligence.resetForWorkspaceChange()
        closeAllTerminals()
        if let mainFolder, FileManager.default.fileExists(atPath: mainFolder.path) { saveChats() }
        closeAllChats()
        closeAllTaskRuns()
        WorkspaceRegistry.shared.windowClosed(self)
    }
}
