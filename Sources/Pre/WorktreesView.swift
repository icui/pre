import AppKit
import EditorCore
import SwiftUI

/// Per-window UI state for creating a Git worktree (owned by `WorkspaceWindowModel`; no `@State` for CLT builds).
@MainActor
final class WorktreeCreationState: ObservableObject {
    enum Mode: String, CaseIterable, Identifiable {
        case newBranch = "New Branch"
        case existingBranch = "Existing Branch"
        var id: String { rawValue }
    }

    @Published var isPresented = false
    @Published var mode: Mode = .newBranch
    @Published var newBranchName = ""
    @Published var startPoint = "" // empty = HEAD
    @Published var existingBranch = ""
    @Published var destinationPath = ""
    @Published var didEditDestination = false
    @Published var copySettings = true
    @Published var copyTasks = true
    @Published var openInNewWindow = true
    @Published var isCreating = false
    @Published var validationError: String?
    @Published var availableDotPre = GitWorktreeDotPreCopy.Available(hasSettings: false, hasTasks: false)
    @Published var removingPaths: Set<String> = []
    @Published var branchFocusRequest = 0
    @Published var pathFocusRequest = 0

    func prepare(for repo: GitWorkspace, sourceFolder: URL) {
        let checkedOut = GitWorktree.checkedOutBranches(in: repo.worktrees)
        let freeBranches = repo.branches.filter { !checkedOut.contains($0) }
        mode = .newBranch
        newBranchName = ""
        startPoint = ""
        existingBranch = freeBranches.first ?? ""
        didEditDestination = false
        destinationPath = ""
        availableDotPre = GitWorktreeDotPreCopy.available(in: sourceFolder)
        copySettings = availableDotPre.hasSettings
        copyTasks = availableDotPre.hasTasks
        openInNewWindow = true
        isCreating = false
        validationError = nil
        isPresented = true
        branchFocusRequest += 1
    }

    func updateDefaultDestination(mainCheckout: URL) {
        guard !didEditDestination else { return }
        let branch = mode == .newBranch
            ? newBranchName.trimmingCharacters(in: .whitespacesAndNewlines)
            : existingBranch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !branch.isEmpty else {
            destinationPath = ""
            return
        }
        destinationPath = GitWorktree.defaultPath(forBranch: branch, mainCheckout: mainCheckout).path
    }

    var dotPreCopyOptions: GitWorktreeDotPreCopy.Options {
        GitWorktreeDotPreCopy.Options(
            copySettings: availableDotPre.hasSettings && copySettings,
            copyTasks: availableDotPre.hasTasks && copyTasks
        )
    }
}

extension WorkspaceWindowModel {
    /// Opens the Worktrees entry and expands the inline New Worktree form.
    func beginNewWorktree() {
        guard let git, let mainFolder else { return }
        worktreeCreationState.prepare(for: git, sourceFolder: mainFolder)
        open(git.worktreesEntry)
    }

    /// Opens a worktree in its own Pre window (or brings its existing window to front).
    func openWorktree(_ worktree: GitWorktree, openWindow: OpenWindowAction? = nil) {
        guard !worktree.isBare, !worktree.isPrunable else { return }
        if let openWindow {
            WorkspaceRegistry.shared.open(worktree.url, from: self, openWindow: openWindow)
        } else if let openWindowHandler {
            openWindowHandler(worktree.url)
        }
    }

    /// When this window holds a linked worktree, focuses or opens the main checkout window.
    func openMainCheckout(openWindow: OpenWindowAction? = nil) {
        guard let main = git?.mainCheckout else { return }
        openWorktree(main, openWindow: openWindow)
    }

    /// Refreshes Git state in this window and any other open windows sharing the same repository.
    func refreshRelatedRepoWindows(mainWorktreePath: String?, immediate: Bool = false) {
        refreshGit(immediate: immediate)
        guard let target = mainWorktreePath else { return }
        let resolvedTarget = URL(filePath: target).resolvingSymlinksInPath().standardizedFileURL.path
        for other in WorkspaceRegistry.shared.windows where other !== self {
            guard let otherMain = other.git?.mainWorktree?.path else { continue }
            let resolvedOther = URL(filePath: otherMain).resolvingSymlinksInPath().standardizedFileURL.path
            if resolvedOther == resolvedTarget {
                other.refreshGit(immediate: immediate)
            }
        }
    }

    /// Validates and creates the worktree configured in `worktreeCreationState`.
    func createWorktree(openWindow: OpenWindowAction? = nil) {
        guard let git, let mainFolder, !worktreeCreationState.isCreating else { return }
        let state = worktreeCreationState
        state.validationError = nil

        let mode: GitWorktree.CreateMode
        switch state.mode {
        case .newBranch:
            let branch = state.newBranchName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !branch.isEmpty else {
                state.validationError = "Enter a branch name."
                return
            }
            guard !branch.hasPrefix("-") else {
                state.validationError = "Branch names can’t start with “-”."
                return
            }
            mode = .newBranch(name: branch, startPoint: state.startPoint.isEmpty ? nil : state.startPoint)
        case .existingBranch:
            let branch = state.existingBranch.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !branch.isEmpty else {
                state.validationError = "Choose an existing branch."
                return
            }
            mode = .existingBranch(name: branch)
        }

        let mainBase = git.mainWorktree?.url ?? git.root
        let rawDest = state.destinationPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let destPath: String
        if rawDest.isEmpty {
            let branchForPath = state.mode == .newBranch ? state.newBranchName : state.existingBranch
            destPath = GitWorktree.defaultPath(forBranch: branchForPath, mainCheckout: mainBase).path
        } else {
            destPath = (rawDest as NSString).expandingTildeInPath
        }

        guard let args = GitWorktree.addArguments(destination: destPath, mode: mode) else {
            state.validationError = "Enter a valid branch name and folder path."
            return
        }

        let destinationURL = FileNode.canonical(URL(filePath: destPath, directoryHint: .notDirectory))
        let copyOptions = state.dotPreCopyOptions
        let shouldOpen = state.openInNewWindow
        let keepOutOfGit = keepsDotPreOutOfGit
        let mainPath = git.mainWorktree?.path

        state.isCreating = true
        Task {
            defer { state.isCreating = false }
            let ok = await runGitAction(args, refreshStatus: false)
            guard ok else {
                state.validationError = gitActionError
                return
            }
            do {
                _ = try GitWorktreeDotPreCopy.copyPersonalFiles(
                    from: mainFolder,
                    to: destinationURL,
                    options: copyOptions,
                    keepOutOfGit: keepOutOfGit
                )
            } catch {
                gitActionError = "Worktree created, but couldn’t copy .pre/ files: \(error.localizedDescription)"
            }
            state.isPresented = false
            refreshRelatedRepoWindows(mainWorktreePath: mainPath, immediate: true)
            if shouldOpen {
                if let openWindow {
                    WorkspaceRegistry.shared.open(destinationURL, from: self, openWindow: openWindow)
                } else if let openWindowHandler {
                    openWindowHandler(destinationURL)
                }
            }
        }
    }

    /// Removes a linked worktree. Clean and idle worktrees remove directly; dirty worktrees
    /// (uncommitted files) or ones open with unsaved/running work ask first with Cancel as default.
    func removeWorktree(_ worktree: GitWorktree) {
        guard let git, !worktree.isMain, !worktree.matches(folder: git.root),
              !worktreeCreationState.removingPaths.contains(worktree.path) else { return }
        if worktree.isPrunable {
            pruneWorktrees()
            return
        }
        let mainPath = git.mainWorktree?.path
        let cachedUncommitted = git.worktreeChangeCounts[worktree.path] ?? 0
        let openWin = WorkspaceRegistry.shared.window(for: worktree.url)
        let unsavedCount = openWin?.unsavedBuffers.count ?? 0
        let busyCount = (openWin?.busyTerminals.count ?? 0) + (openWin?.runningTaskRuns.count ?? 0)

        if cachedUncommitted > 0 || unsavedCount > 0 || busyCount > 0 {
            var reasons: [String] = []
            if cachedUncommitted > 0 {
                reasons.append(cachedUncommitted == 1 ? "1 uncommitted change" : "\(cachedUncommitted) uncommitted changes")
            }
            if unsavedCount > 0 {
                reasons.append(unsavedCount == 1 ? "1 unsaved file" : "\(unsavedCount) unsaved files")
            }
            if busyCount > 0 {
                reasons.append(busyCount == 1 ? "1 running command" : "\(busyCount) running commands")
            }
            let detail = reasons.joined(separator: ", ")
            confirmDestructive(
                message: "Remove worktree “\(worktree.name)”?",
                information: "This worktree has \(detail). Removing it permanently deletes modified and untracked files in \(worktree.path). Commits on its branch remain in the repository.",
                confirmTitle: "Remove Anyway"
            ) { [weak self] in
                self?.performWorktreeRemoval(worktree, force: true, mainPath: mainPath)
            }
        } else {
            // `git worktree remove` without `--force` refuses dirty worktrees without touching disk,
            // so we avoid an extra upfront `git status -uall` scan on the click path.
            performWorktreeRemoval(worktree, force: false, mainPath: mainPath)
        }
    }

    private func performWorktreeRemoval(_ worktree: GitWorktree, force: Bool, mainPath: String?) {
        guard !worktreeCreationState.removingPaths.contains(worktree.path) else { return }
        worktreeCreationState.removingPaths.insert(worktree.path)
        Task { [weak self] in
            guard let self else { return }
            if let openWin = WorkspaceRegistry.shared.window(for: worktree.url), openWin !== self {
                // Stop FSEvents immediately so deleting the worktree doesn't flood MainActor.
                openWin.stopWatcher()
                openWin.gitRefresh?.cancel()
                openWin.findViewState.cancelSearch()
                openWin.window?.close()
            }
            let ok = await runGitAction(GitWorktree.removeArguments(path: worktree.path, force: force), refreshStatus: false)
            worktreeCreationState.removingPaths.remove(worktree.path)
            if ok {
                if let current = self.git {
                    let remaining = current.worktrees.filter { $0.path != worktree.path }
                    var counts = current.worktreeChangeCounts
                    counts.removeValue(forKey: worktree.path)
                    self.git = GitWorkspace(
                        root: current.root,
                        status: current.status,
                        commits: current.commits,
                        branches: current.branches,
                        remotes: current.remotes,
                        operation: current.operation,
                        worktrees: remaining,
                        worktreeChangeCounts: counts
                    )
                }
                refreshRelatedRepoWindows(mainWorktreePath: mainPath, immediate: true)
                return
            }
            if !force, GitWorktree.failedAsDirty(gitActionError ?? "") {
                gitActionError = nil
                confirmDestructive(
                    message: "Worktree “\(worktree.name)” has uncommitted changes.",
                    information: "Removing it anyway permanently deletes modified and untracked files in \(worktree.path). Commits on its branch remain in the repository.",
                    confirmTitle: "Remove Anyway"
                ) { [weak self] in
                    self?.performWorktreeRemoval(worktree, force: true, mainPath: mainPath)
                }
            }
        }
    }

    func lockWorktree(_ worktree: GitWorktree, reason: String? = nil) {
        guard let git, !worktree.isMain, !worktree.isLocked else { return }
        let mainPath = git.mainWorktree?.path
        Task {
            if await runGitAction(GitWorktree.lockArguments(path: worktree.path, reason: reason)) {
                refreshRelatedRepoWindows(mainWorktreePath: mainPath)
            }
        }
    }

    func unlockWorktree(_ worktree: GitWorktree) {
        guard let git, worktree.isLocked else { return }
        let mainPath = git.mainWorktree?.path
        Task {
            if await runGitAction(GitWorktree.unlockArguments(path: worktree.path)) {
                refreshRelatedRepoWindows(mainWorktreePath: mainPath)
            }
        }
    }

    func pruneWorktrees() {
        guard let git else { return }
        let mainPath = git.mainWorktree?.path
        Task {
            if await runGitAction(GitWorktree.pruneArguments) {
                refreshRelatedRepoWindows(mainWorktreePath: mainPath)
            }
        }
    }

    // MARK: - Step 20 hook: isolated agent run worktree provisioning

    enum IsolatedWorktreeError: LocalizedError {
        case invalidRequest
        case gitFailed(String)

        var errorDescription: String? {
            switch self {
            case .invalidRequest: "Invalid isolated worktree request."
            case .gitFailed(let message): message
            }
        }
    }

    /// Creates a locked worktree for an isolated agent run (PLAN step 20 hook), copying selected
    /// personal `.pre/` files and returning the newly created `GitWorktree`.
    func provisionIsolatedWorktree(_ request: IsolatedWorktreeRequest) async throws -> GitWorktree {
        guard let git, let mainFolder, let args = request.addArguments else {
            throw IsolatedWorktreeError.invalidRequest
        }
        let parent = request.destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        guard await runGitAction(args) else {
            throw IsolatedWorktreeError.gitFailed(gitActionError ?? "Failed to create isolated worktree.")
        }
        _ = try GitWorktreeDotPreCopy.copyPersonalFiles(
            from: mainFolder,
            to: request.destination,
            options: request.copyDotPre,
            keepOutOfGit: keepsDotPreOutOfGit
        )
        let listOut = await gitCommand(GitWorktree.listArguments, at: git.root)
        let parsed = GitWorktree.parse(porcelainZ: listOut.stdout)
        refreshRelatedRepoWindows(mainWorktreePath: git.mainWorktree?.path)
        return parsed.first { $0.matches(folder: request.destination) }
            ?? GitWorktree(path: request.destination.path, branch: request.branchName, lockedReason: request.lockReason)
    }

    /// Unlocks (if needed) and removes an isolated agent worktree (PLAN step 20 hook).
    func removeIsolatedWorktree(at destination: URL, force: Bool = false) async throws {
        guard let git else { throw IsolatedWorktreeError.invalidRequest }
        let mainPath = git.mainWorktree?.path
        _ = await runGitAction(GitWorktree.unlockArguments(path: destination.path))
        guard await runGitAction(GitWorktree.removeArguments(path: destination.path, force: force)) else {
            throw IsolatedWorktreeError.gitFailed(gitActionError ?? "Failed to remove isolated worktree.")
        }
        refreshRelatedRepoWindows(mainWorktreePath: mainPath)
    }
}

/// Main-area / popup view for the persistent `Worktrees` smart entry (PLAN step 15).
struct WorktreesView: View {
    @ObservedObject var model: WorkspaceWindowModel
    @ObservedObject private var creation: WorktreeCreationState
    @ObservedObject private var registry = WorkspaceRegistry.shared
    var openWindowAction: OpenWindowAction? = nil
    @Environment(\.openWindow) private var envOpenWindow

    private var openWindow: OpenWindowAction { openWindowAction ?? envOpenWindow }

    init(model: WorkspaceWindowModel, openWindowAction: OpenWindowAction? = nil) {
        self.model = model
        self._creation = ObservedObject(wrappedValue: model.worktreeCreationState)
        self.openWindowAction = openWindowAction
    }

    var body: some View {
        if let repo = model.git {
            VStack(spacing: 0) {
                header(repo: repo)
                Divider()
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if let mainCheckout = repo.mainCheckout {
                            linkedWorktreeBanner(mainCheckout: mainCheckout)
                        }
                        if let error = model.gitActionError {
                            errorBanner(error)
                        }
                        if creation.isPresented {
                            CreateWorktreeForm(
                                model: model,
                                state: creation,
                                repo: repo,
                                openWindow: openWindow
                            )
                        }
                        if repo.worktrees.isEmpty {
                            Text("No worktrees reported by Git.")
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 12)
                        } else {
                            VStack(spacing: 4) {
                                ForEach(repo.worktrees) { worktree in
                                    WorktreeRow(
                                        worktree: worktree,
                                        repo: repo,
                                        model: model,
                                        isCurrent: worktree.matches(folder: repo.root),
                                        isOpenWindow: registry.isOpenResolvedPath(worktree.path),
                                        isRemoving: creation.removingPaths.contains(worktree.path),
                                        changeCount: repo.worktreeChangeCounts[worktree.path] ?? 0,
                                        openWindow: openWindow
                                    )
                                }
                            }
                        }
                    }
                    .padding(12)
                }
            }
            .accessibilityIdentifier("PreWorktreesView")
        } else {
            ContentUnavailableView(
                "No Git Repository",
                systemImage: SmartEntry.Kind.worktrees.symbolName,
                description: Text("Worktrees are available for folders inside a Git repository.")
            )
        }
    }

    private func header(repo: GitWorkspace) -> some View {
        HStack(spacing: 8) {
            let count = repo.worktrees.count
            Text(count == 1 ? "1 worktree" : "\(count) worktrees")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)

            if !repo.status.branch.isEmpty {
                Label(repo.status.branch, systemImage: "arrow.triangle.branch")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if repo.worktrees.contains(where: \.isPrunable) {
                Button("Prune") { model.pruneWorktrees() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Remove stale records for deleted worktrees")
                    .accessibilityIdentifier("PreWorktreesPruneButton")
            }

            Button {
                model.refreshGit()
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(FlatToolbarButtonStyle())
            .help("Refresh worktrees")
            .accessibilityIdentifier("PreWorktreesRefreshButton")

            Button {
                if creation.isPresented {
                    creation.isPresented = false
                } else if let mainFolder = model.mainFolder {
                    creation.prepare(for: repo, sourceFolder: mainFolder)
                }
            } label: {
                Label("New Worktree", systemImage: "plus")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Create a new Git worktree")
            .accessibilityIdentifier("PreWorktreesNewButton")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func linkedWorktreeBanner(mainCheckout: GitWorktree) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.turn.up.left")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text("Linked worktree of \(mainCheckout.name)")
                    .font(.callout.weight(.medium))
                Text(abbreviateHome(mainCheckout.path))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Button("Open Main Checkout") {
                model.openMainCheckout(openWindow: openWindow)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .accessibilityIdentifier("PreWorktreesOpenMainButton")
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func errorBanner(_ error: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Label(error, systemImage: "exclamationmark.triangle")
                .foregroundStyle(.red)
                .font(.callout)
                .popupSafeTextSelection()
            Spacer()
            Button("Dismiss") { model.gitActionError = nil }
                .buttonStyle(.borderless)
                .font(.caption)
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.red.opacity(0.08))
        )
    }
}

private struct CreateWorktreeForm: View {
    @ObservedObject var model: WorkspaceWindowModel
    @ObservedObject var state: WorktreeCreationState
    let repo: GitWorkspace
    let openWindow: OpenWindowAction

    private var mainBase: URL { repo.mainWorktree?.url ?? repo.root }

    private var freeExistingBranches: [String] {
        let checkedOut = GitWorktree.checkedOutBranches(in: repo.worktrees)
        return repo.branches.filter { !checkedOut.contains($0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("New Worktree")
                    .font(.callout.weight(.semibold))
                Spacer()
                CardHeaderCapsule(accessibilityLabel: "Branch mode") {
                    ForEach(WorktreeCreationState.Mode.allCases) { option in
                        ToolbarTextSegment(
                            title: option.rawValue,
                            isSelected: state.mode == option,
                            helpText: option == .newBranch
                                ? "Create a new branch for this worktree"
                                : "Check out an existing local branch"
                        ) {
                            state.mode = option
                            if option == .existingBranch, state.existingBranch.isEmpty {
                                state.existingBranch = freeExistingBranches.first ?? ""
                            }
                            state.updateDefaultDestination(mainCheckout: mainBase)
                        }
                    }
                }
            }

            if state.mode == .newBranch {
                VStack(alignment: .leading, spacing: 6) {
                    WorktreeInputField(
                        text: $state.newBranchName,
                        placeholder: "New branch name (e.g. feature/my-change)",
                        focusRequest: state.branchFocusRequest,
                        accessibilityID: "PreWorktreeBranchField",
                        onTextChanged: {
                            state.validationError = nil
                            state.updateDefaultDestination(mainCheckout: mainBase)
                        },
                        onSubmit: {
                            if canSubmit && !state.isCreating {
                                model.createWorktree(openWindow: openWindow)
                            }
                        },
                        onEscape: {
                            if !state.isCreating { state.isPresented = false }
                        },
                        onTab: {
                            state.pathFocusRequest += 1
                        }
                    )
                    if !repo.branches.isEmpty {
                        HStack(spacing: 8) {
                            Text("Based on")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Picker("Based on", selection: $state.startPoint) {
                                Text("HEAD (\(repo.status.branch))").tag("")
                                ForEach(repo.branches, id: \.self) { branch in
                                    Text(branch).tag(branch)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .fixedSize()
                        }
                    }
                }
            } else {
                if freeExistingBranches.isEmpty {
                    Text("Every local branch is already checked out in a worktree. Switch to New Branch to create another.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 8) {
                        Text("Branch")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Picker("Branch", selection: $state.existingBranch) {
                            ForEach(freeExistingBranches, id: \.self) { branch in
                                Text(branch).tag(branch)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .fixedSize()
                        .onChange(of: state.existingBranch) {
                            state.validationError = nil
                            state.updateDefaultDestination(mainCheckout: mainBase)
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Location")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    WorktreeInputField(
                        text: Binding(
                            get: { state.destinationPath },
                            set: { value in
                                state.destinationPath = value
                                state.didEditDestination = !value.isEmpty
                                state.validationError = nil
                            }
                        ),
                        placeholder: "Folder path for the new worktree",
                        focusRequest: state.pathFocusRequest,
                        accessibilityID: "PreWorktreePathField",
                        onSubmit: {
                            if canSubmit && !state.isCreating {
                                model.createWorktree(openWindow: openWindow)
                            }
                        },
                        onEscape: {
                            if !state.isCreating { state.isPresented = false }
                        }
                    )

                    Button("Choose…") { chooseDestination() }
                        .controlSize(.small)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                if state.availableDotPre.isEmpty {
                    Text("No personal .pre/settings.json or .pre/tasks.json in this checkout to copy.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Copy personal .pre/ files")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 14) {
                        if state.availableDotPre.hasSettings {
                            Toggle("settings.json", isOn: $state.copySettings)
                                .toggleStyle(.checkbox)
                                .font(.callout)
                        }
                        if state.availableDotPre.hasTasks {
                            Toggle("tasks.json", isOn: $state.copyTasks)
                                .toggleStyle(.checkbox)
                                .font(.callout)
                        }
                    }
                }
            }

            if let error = state.validationError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Toggle("Open in new window", isOn: $state.openInNewWindow)
                    .toggleStyle(.checkbox)
                    .font(.callout)
                Spacer()
                Button("Cancel") {
                    state.isPresented = false
                }
                .keyboardShortcut(.escape, modifiers: [])
                .disabled(state.isCreating)

                Button(state.isCreating ? "Creating…" : "Create Worktree") {
                    model.createWorktree(openWindow: openWindow)
                }
                .buttonStyle(.borderedProminent)
                .disabled(state.isCreating || !canSubmit)
                .accessibilityIdentifier("PreWorktreesCreateSubmitButton")
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(.fill.quaternary.opacity(0.5))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(.separator.opacity(0.7), lineWidth: 0.5)
        )
    }

    private var canSubmit: Bool {
        switch state.mode {
        case .newBranch:
            let branch = state.newBranchName.trimmingCharacters(in: .whitespacesAndNewlines)
            return !branch.isEmpty && !branch.hasPrefix("-")
        case .existingBranch:
            return !state.existingBranch.isEmpty && freeExistingBranches.contains(state.existingBranch)
        }
    }

    private func chooseDestination() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose Parent Folder"
        panel.message = "Choose a parent folder for the new worktree."
        panel.directoryURL = mainBase.deletingLastPathComponent()
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let branch = state.mode == .newBranch ? state.newBranchName : state.existingBranch
        let name = branch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "\(mainBase.lastPathComponent)-worktree"
            : "\(mainBase.lastPathComponent)-\(GitWorktree.sanitizeFolderComponent(branch))"
        state.destinationPath = folder.appending(path: name, directoryHint: .notDirectory).path
        state.didEditDestination = true
    }
}

@MainActor
private final class WorktreeRowHoverState: ObservableObject {
    @Published var isHovered = false
}

private struct WorktreeRow: View {
    let worktree: GitWorktree
    let repo: GitWorkspace
    @ObservedObject var model: WorkspaceWindowModel
    let isCurrent: Bool
    let isOpenWindow: Bool
    let isRemoving: Bool
    let changeCount: Int
    let openWindow: OpenWindowAction
    @StateObject private var hover = WorktreeRowHoverState()

    private var canOpen: Bool { !isCurrent && !worktree.isBare && !worktree.isPrunable }
    private var canRemove: Bool { !worktree.isMain && !isCurrent }
    private var canMergeIntoCurrent: Bool {
        guard let branch = worktree.branch,
              !branch.isEmpty,
              branch != repo.status.branch,
              repo.operation == nil else { return false }
        return true
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: worktree.isMain ? "folder" : SmartEntry.Kind.worktrees.symbolName)
                .font(.system(size: 14))
                .foregroundStyle(.secondary)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(worktree.name)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)

                    Label(worktree.displayRef, systemImage: "arrow.triangle.branch")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    if worktree.isMain {
                        pill("Main")
                    }
                    if isCurrent {
                        pill("Current")
                    } else if isOpenWindow {
                        pill("Open")
                    }
                    if worktree.isLocked {
                        pill("Locked")
                            .help(worktree.lockedReason?.isEmpty == false ? "Locked: \(worktree.lockedReason!)" : "Locked")
                    }
                    if worktree.isPrunable {
                        pill("Missing")
                    }
                    if changeCount > 0 {
                        Text(changeCount == 1 ? "1 change" : "\(changeCount) changes")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.orange)
                    }
                }

                Text(abbreviateHome(worktree.path))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            HStack(spacing: 4) {
                if isRemoving {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 32, height: 28)
                        .help("Removing worktree…")
                } else {
                    if canOpen {
                        Button {
                            model.openWorktree(worktree, openWindow: openWindow)
                        } label: {
                            Label(isOpenWindow ? "Focus Window" : "Open Window", systemImage: "arrow.up.forward.square")
                                .labelStyle(.iconOnly)
                        }
                        .buttonStyle(FlatToolbarButtonStyle())
                        .help(isOpenWindow ? "Bring this worktree’s window to the front" : "Open this worktree in a new window")
                        .accessibilityLabel("\(isOpenWindow ? "Focus" : "Open") \(worktree.name)")
                        .accessibilityIdentifier("PreWorktreeOpenButton:\(worktree.name)")
                    }

                    if canRemove {
                        if worktree.isLocked {
                            Button {
                                model.unlockWorktree(worktree)
                            } label: {
                                Label("Unlock", systemImage: "lock.open")
                                    .labelStyle(.iconOnly)
                            }
                            .buttonStyle(FlatToolbarButtonStyle())
                            .help("Unlock worktree")
                            .accessibilityLabel("Unlock \(worktree.name)")
                        } else {
                            Button {
                                model.removeWorktree(worktree)
                            } label: {
                                Label(worktree.isPrunable ? "Prune" : "Remove", systemImage: "trash")
                                    .labelStyle(.iconOnly)
                            }
                            .buttonStyle(FlatToolbarButtonStyle())
                            .help(worktree.isPrunable ? "Prune missing worktree" : "Remove worktree")
                            .accessibilityLabel("Remove \(worktree.name)")
                            .accessibilityIdentifier("PreWorktreeRemoveButton:\(worktree.name)")
                        }
                    }
                }
            }
        }
        .opacity(isRemoving ? 0.6 : 1)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(hover.isHovered && !isRemoving ? Color.primary.opacity(0.05) : Color.clear)
        )
        .contentShape(Rectangle())
        .onHover { hover.isHovered = $0 }
        .onTapGesture(count: 2) {
            if canOpen && !isRemoving { model.openWorktree(worktree, openWindow: openWindow) }
        }
        .contextMenu {
            if canOpen && !isRemoving {
                Button(isOpenWindow ? "Focus Window" : "Open in New Window") {
                    model.openWorktree(worktree, openWindow: openWindow)
                }
            }
            if canMergeIntoCurrent && !isRemoving, let branch = worktree.branch {
                Button("Merge “\(branch)” into “\(repo.status.branch)”") {
                    model.mergeBranch(branch)
                }
            }
            if !worktree.isPrunable && !isRemoving {
                Button("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([worktree.url])
                }
            }
            Button("Copy Path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(worktree.path, forType: .string)
            }
            if !worktree.isMain && !worktree.isPrunable {
                Divider()
                if worktree.isLocked {
                    Button("Unlock Worktree") { model.unlockWorktree(worktree) }
                } else {
                    Button("Lock Worktree") { model.lockWorktree(worktree) }
                }
            }
            if canRemove {
                Divider()
                if worktree.isPrunable {
                    Button("Prune Missing Worktrees") { model.pruneWorktrees() }
                } else {
                    Button("Remove Worktree…") { model.removeWorktree(worktree) }
                        .disabled(worktree.isLocked)
                }
            }
        }
    }

    private func pill(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(
                Capsule(style: .continuous)
                    .fill(Color.primary.opacity(0.08))
            )
    }
}

private func abbreviateHome(_ path: String) -> String {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    if path == home { return "~" }
    if path.hasPrefix(home + "/") {
        return "~" + String(path.dropFirst(home.count))
    }
    return path
}


@MainActor
private final class WorktreeInputFocusState: ObservableObject {
    @Published var isFocused = false
    weak var field: OccludableTextField?

    func focus() {
        guard let field, let window = field.window else { return }
        if window.firstResponder !== field.currentEditor() {
            window.makeFirstResponder(field)
        }
    }
}

/// Text input styled consistently with `UnifiedInputBox` and `FindInFilesView` filter fields
/// (`.fill.quaternary` fill with `.separator` / `.tint` border), backed by `OccludableTextField`
/// so focus, IME, PopupCursorShield, Return/Esc, and Just-Type exclusion work reliably.
private struct WorktreeInputField: View {
    @Binding var text: String
    let placeholder: String
    let focusRequest: Int
    let accessibilityID: String
    var onTextChanged: () -> Void = {}
    var onSubmit: () -> Void = {}
    var onEscape: () -> Void = {}
    var onTab: (() -> Void)? = nil
    @StateObject private var focus = WorktreeInputFocusState()

    var body: some View {
        WorktreeAppKitTextField(
            text: $text,
            placeholder: placeholder,
            focusRequest: focusRequest,
            accessibilityID: accessibilityID,
            onRegisterField: { focus.field = $0 },
            onFocusChange: { focused in
                if focus.isFocused != focused { focus.isFocused = focused }
            },
            onTextChanged: onTextChanged,
            onSubmit: onSubmit,
            onEscape: onEscape,
            onTab: onTab
        )
        .frame(maxWidth: .infinity, minHeight: 20, maxHeight: 20)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(.fill.quaternary)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(
                    focus.isFocused ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator),
                    lineWidth: focus.isFocused ? 2 : 0.5
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .onTapGesture { focus.focus() }
    }
}

private struct WorktreeAppKitTextField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let focusRequest: Int
    let accessibilityID: String
    let onRegisterField: (OccludableTextField) -> Void
    let onFocusChange: (Bool) -> Void
    let onTextChanged: () -> Void
    let onSubmit: () -> Void
    let onEscape: () -> Void
    var onTab: (() -> Void)? = nil
    @Environment(\.isOccludedByPopup) private var isOccluded

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> OccludableTextField {
        let field = OccludableTextField()
        field.isOccludedByPopup = isOccluded
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.placeholderString = placeholder
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = context.coordinator
        field.onFocusChange = onFocusChange
        field.setAccessibilityIdentifier(accessibilityID)
        field.stringValue = text
        onRegisterField(field)
        return field
    }

    func updateNSView(_ field: OccludableTextField, context: Context) {
        field.isOccludedByPopup = isOccluded
        field.onFocusChange = onFocusChange
        onRegisterField(field)
        context.coordinator.parent = self
        if field.placeholderString != placeholder {
            field.placeholderString = placeholder
        }
        if field.stringValue != text {
            field.stringValue = text
        }
        if focusRequest > 0 && context.coordinator.lastFocusRequest != focusRequest {
            context.coordinator.lastFocusRequest = focusRequest
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak field] in
                guard let field, let window = field.window else { return }
                window.makeFirstResponder(field)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: WorktreeAppKitTextField
        var lastFocusRequest: Int = 0

        init(parent: WorktreeAppKitTextField) {
            self.parent = parent
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            parent.onFocusChange(true)
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            parent.onFocusChange(false)
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            let next = field.stringValue
            if parent.text != next {
                parent.text = next
                parent.onTextChanged()
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch commandSelector {
            case #selector(NSResponder.cancelOperation(_:)):
                parent.onEscape()
                return true
            case #selector(NSResponder.insertNewline(_:)),
                 #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                parent.onSubmit()
                return true
            case #selector(NSResponder.insertTab(_:)):
                if let onTab = parent.onTab {
                    onTab()
                    return true
                }
                return false
            default:
                return false
            }
        }
    }
}
