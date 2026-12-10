import AppKit
import EditorCore
import Foundation
import SwiftUI

/// Selects the active `InterfaceIntelligenceProvider` for a window based on Settings
/// (`intelligence.enabled`) and optional `-PreIntelligenceFixture` launch argument for UI tests.
enum AppIntelligence {
    static let fixtureDefaultsKey = "PreIntelligenceFixture"
    static let debugDefaultsKey = "PreIntelligenceDebug"

    static var isDebugLoggingEnabled: Bool {
        UserDefaults.standard.bool(forKey: debugDefaultsKey)
    }

    private static let sharedAFM3 = AFM3InterfaceIntelligence(
        registry: SettingsRegistry.builtIn,
        debugLog: { message in
            if UserDefaults.standard.bool(forKey: AppIntelligence.debugDefaultsKey) {
                NSLog("PreIntelligence: %@", message)
            }
        }
    )

    static func provider(for settings: ResolvedSettings) -> any InterfaceIntelligenceProvider {
        guard settings.bool(for: .intelligenceEnabled) else {
            return CuratedInterfaceIntelligence(availability: .disabledInSettings)
        }
        if let fixtureName = UserDefaults.standard.string(forKey: fixtureDefaultsKey), !fixtureName.isEmpty {
            return fixtureProvider(named: fixtureName)
        }
        return sharedAFM3
    }

    /// Re-checks live availability (never caches `.unavailable` for the session).
    static func availability(for settings: ResolvedSettings) -> InterfaceModelAvailability {
        provider(for: settings).availability()
    }

    private static func fixtureProvider(named name: String) -> FixtureInterfaceIntelligence {
        switch name.lowercased() {
        case "unavailable":
            return FixtureInterfaceIntelligence.unavailable(.appleIntelligenceNotEnabled)
        default:
            return FixtureInterfaceIntelligence(
                availability: .available(variant: "Fixture AFM3", contextSize: 8192),
                intentByQuery: [
                    "build the app": RawIntentProposal(
                        kind: .task,
                        targetID: "Build Pre",
                        reason: "Runs the workspace Build Pre task"
                    ),
                    "make font size 15": RawIntentProposal(
                        kind: .settingChange,
                        targetID: SettingKey.editorFontSize.rawValue,
                        payload: "15",
                        settingScope: "workspace",
                        reason: "Changes editor font size to 15 pt"
                    ),
                    "commit fix sidebar boost": RawIntentProposal(
                        kind: .commitMessage,
                        payload: "Fix sidebar boost",
                        reason: "Opens Changes with commit message prefilled"
                    ),
                    "where do we parse tasks.json": RawIntentProposal(
                        kind: .findInFiles,
                        payload: "tasks.json",
                        includeGlob: "*.swift",
                        reason: "Searches Swift files for tasks.json parsing"
                    ),
                    "list files in terminal": RawIntentProposal(
                        kind: .terminalCommand,
                        payload: "ls -la",
                        reason: "Lists workspace files in a new terminal"
                    )
                ],
                searchProposalByQuestion: [
                    "where do we parse tasks.json": SearchQueryProposal(
                        question: "where do we parse tasks.json",
                        proposedQuery: SearchQuery(
                            pattern: "tasks\\.json|TaskDefinition",
                            isRegex: true,
                            contentScope: .code,
                            includeGlobs: ["*.swift"]
                        ),
                        clauses: [
                            SearchPlanClause(tool: .text, query: "tasks.json"),
                            SearchPlanClause(tool: .symbol, query: "TaskDefinition"),
                            SearchPlanClause(tool: .path, query: "Tasks")
                        ],
                        explanation: "Combines tasks.json text, TaskDefinition symbols, and Tasks paths in code"
                    )
                ],
                defaultCommitMessage: "Update workspace changes",
                defaultPullRequestDraft: PullRequestDraftText(
                    title: "Add fixture pull request",
                    body: "Summarize the branch\nList its main changes"),
                helpAnswerByQuestion: [
                    "how do i use worktrees in pre?": "Open **Worktrees** and choose **New Worktree**, then pick a branch and a destination. Open the linked checkout in its own window to work there."
                ],
                defaultChatTitle: "Fixture chat title",
                sidebarExtraReason: "Fixture suggestion",
                registry: SettingsRegistry.builtIn
            )
        }
    }
}

/// Visual confirmation payload shown inside the Settings popup before applying a model-proposed edit.
struct ProposedSettingChange: Equatable {
    let key: String
    let title: String
    let currentDisplayValue: String
    let proposedValue: SettingValue
    let proposedDisplayValue: String
    let scope: SettingsLayerKind
    let reason: String
}

/// Per-window interface-intelligence state: deterministic curated reasons, optional AFM3 extra
/// sidebar entries (deferred while pointer or focus is in the sidebar), and file edit/close signals.
@MainActor
final class WorkspaceIntelligenceState: ObservableObject {
    @Published private(set) var rankingRevision: Int = 0

    private(set) var curatedReasons: [SmartEntry.ID: String] = [:]
    /// Hidden entries the model suggests showing beyond their group's row limit, with reasons.
    private(set) var suggestedExtras: [SmartEntry.ID: String] = [:]
    var suggestedExtraIDs: Set<SmartEntry.ID> { Set(suggestedExtras.keys) }
    /// Entries with build errors or unreviewed agent changes; they fill limited rows first.
    private(set) var limitPriorityIDs: Set<SmartEntry.ID> = []

    /// Extra-entry suggestions waiting to apply once the pointer and keyboard focus leave the sidebar.
    private var pendingExtras: [SmartEntry.ID: String]?

    private var editClock: Int = 0
    private var editRanks: [SmartEntry.ID: Int] = [:]
    private var closedPaneDates: [SmartEntry.ID: Date] = [:]
    private var extrasTask: Task<Void, Never>?
    private var lastExtrasContextKey: String?

    func recordFileEdited(_ id: SmartEntry.ID) {
        editClock += 1
        editRanks[id] = editClock
    }

    func recordPaneClosed(_ id: SmartEntry.ID) {
        closedPaneDates[id] = Date()
    }

    func recordEntryOpened(_ id: SmartEntry.ID) {
        closedPaneDates.removeValue(forKey: id)
    }

    func resetForWorkspaceChange() {
        extrasTask?.cancel()
        extrasTask = nil
        curatedReasons = [:]
        suggestedExtras = [:]
        pendingExtras = nil
        editClock = 0
        editRanks = [:]
        closedPaneDates = [:]
        lastExtrasContextKey = nil
        rankingRevision += 1
    }

    func clearSidebarExtras() {
        extrasTask?.cancel()
        extrasTask = nil
        pendingExtras = nil
        lastExtrasContextKey = nil
        if !suggestedExtras.isEmpty {
            suggestedExtras = [:]
            rankingRevision += 1
        }
    }

    func reason(for id: SmartEntry.ID) -> String? {
        if let extra = suggestedExtras[id] {
            return "Suggested · " + extra
        }
        return curatedReasons[id]
    }

    /// Computes synchronous deterministic curated ranking for non-persistent entries and refreshes
    /// `curatedReasons` without triggering SwiftUI publish loops during view reads.
    func curatedRanking(
        for recentEntries: [SmartEntry],
        in window: WorkspaceWindowModel,
        mode: DynamicSidebarMode
    ) -> SidebarRankingResult {
        let request = makeSidebarRankingRequest(for: recentEntries, in: window, mode: mode)
        let result = CuratedSidebarRanker.rank(request)
        curatedReasons = result.reasons
        limitPriorityIDs = Set(request.candidates.filter { $0.buildErrorCount > 0 || $0.agentChangeChat != nil }.map(\.id))
        return result
    }

    func makeSidebarRankingRequest(
        for recentEntries: [SmartEntry],
        in window: WorkspaceWindowModel,
        mode: DynamicSidebarMode
    ) -> SidebarRankingRequest {
        let snapshot = window.problemsSnapshot
        var errorSignalsByPath: [String: BuildErrorSignal] = [:]
        for signal in snapshot.buildErrorSignals {
            errorSignalsByPath[FileNode.canonical(signal.fileURL).path] = signal
        }

        let focusedID = window.area.activeEntry
        let focusedTitle = focusedID.flatMap { window.entry(id: $0)?.title }
        var commitIndex = 0
        var historyIndex = 0
        // Files an agent run changed that nobody has reviewed or reverted yet, by canonical path.
        var agentChanges: [String: String] = [:]
        if let mainFolder = window.mainFolder {
            for session in window.chats.sessions {
                for review in session.reviews where !review.isReviewed {
                    for change in review.changes where change.isReported && !review.revertedPaths.contains(change.path) {
                        let url = mainFolder.appending(path: change.path, directoryHint: .notDirectory)
                        agentChanges[FileNode.canonical(url).path] = session.title
                    }
                }
            }
        }

        let candidates: [SidebarRankingCandidate] = recentEntries.map { entry in
            let isOpen = window.area.layout.pane(containing: entry.id) != nil
                || window.area.popups.contains { $0.entry == entry.id }
            let isFocused = focusedID == entry.id
            let isUnsaved = window.unsavedEntries.contains(entry.id)
            let gitStatus: String? = {
                if case .git(let code) = entry.badge { return code }
                return nil
            }()
            let errorSignal: BuildErrorSignal? = entry.url.flatMap { errorSignalsByPath[FileNode.canonical($0).path] }
            let seq: Int? = {
                if entry.kind == .commit {
                    defer { commitIndex += 1 }
                    return commitIndex
                }
                if entry.kind == .terminal && entry.id.hasPrefix("terminal-history:") {
                    defer { historyIndex += 1 }
                    return historyIndex
                }
                return nil
            }()

            return SidebarRankingCandidate(
                id: entry.id,
                kind: entry.kind,
                title: entry.title,
                detail: entry.detail,
                isOpenInMainArea: isOpen,
                isFocusedInMainArea: isFocused,
                isUnsaved: isUnsaved,
                gitStatus: gitStatus,
                activityRank: window.sidebarActivity.rank(for: entry.id),
                editRecencyRank: editRanks[entry.id] ?? 0,
                closedAt: closedPaneDates[entry.id],
                buildErrorCount: errorSignal?.errorCount ?? 0,
                buildWarningCount: errorSignal?.warningCount ?? 0,
                buildTaskLabel: errorSignal?.taskLabel,
                sequenceIndex: seq,
                agentChangeChat: entry.url.flatMap { agentChanges[FileNode.canonical($0).path] }
            )
        }

        return SidebarRankingRequest(
            workspaceName: window.mainFolder?.lastPathComponent ?? "Workspace",
            focusedEntryID: focusedID,
            focusedEntryTitle: focusedTitle,
            activeBuildErrorCount: snapshot.errorCount,
            mode: mode,
            candidates: candidates
        )
    }

    /// Runs optional AFM3 extra-entry suggestions in the background. Never blocks clicks/typing and
    /// defers applying while the pointer or keyboard focus is in the sidebar (`heldSidebarOrder != nil`).
    func scheduleSidebarExtrasIfNeeded(in window: WorkspaceWindowModel) {
        let provider = window.intelligenceProvider
        let mode = DynamicSidebarMode(rawValue: window.settings.string(for: .sidebarOrder)) ?? .groups
        guard window.settings.bool(for: .intelligenceEnabled),
              window.settings.bool(for: .sidebarSuggestExtras),
              provider.availability().isAvailable,
              window.fixture == nil else {
            clearSidebarExtras()
            return
        }

        let recentEntries = window.sidebarList(source: SidebarSource.workspace, limitVisibleRows: false).recent
        let request = makeSidebarRankingRequest(for: recentEntries, in: window, mode: mode)
        guard let extrasRequest = makeSidebarExtrasRequest(from: request, recent: recentEntries, in: window) else {
            clearSidebarExtras()
            return
        }
        let contextKey = extrasRequest.cacheKey
        if contextKey == lastExtrasContextKey {
            return
        }

        let gitRoot = window.git?.root
        let activeFileNames: Set<String> = Set(request.candidates.compactMap { c in
            guard c.kind == .file,
                  c.isFocusedInMainArea || c.buildErrorCount > 0 || c.isUnsaved || c.editRecencyRank > 0 || c.agentChangeChat != nil
            else { return nil }
            return c.title
        })

        extrasTask?.cancel()
        extrasTask = Task { @MainActor [weak self, weak window] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled, let self, let window else { return }
            guard window.settings.bool(for: .intelligenceEnabled),
                  window.settings.bool(for: .sidebarSuggestExtras) else {
                self.clearSidebarExtras()
                return
            }

            let extras = await Task.detached(priority: .utility) {
                let enriched = await Self.enrichHiddenCommits(in: extrasRequest, gitRoot: gitRoot, activeFileNames: activeFileNames)
                return await provider.suggestSidebarExtras(enriched)
            }.value

            guard !Task.isCancelled else { return }
            guard window.settings.bool(for: .intelligenceEnabled),
                  window.settings.bool(for: .sidebarSuggestExtras) else { return }

            self.lastExtrasContextKey = contextKey
            if window.heldSidebarOrder != nil {
                // Defer extra rows while pointer or keyboard focus is in the sidebar.
                self.pendingExtras = extras
            } else {
                self.apply(extras: extras)
            }
        }
    }

    /// Annotates hidden commits that touched one of the active work files (`touches: Foo.swift`),
    /// giving AFM3 concrete evidence rather than commit-subject guesswork.
    private nonisolated static func enrichHiddenCommits(
        in request: SidebarExtrasRequest,
        gitRoot: URL?,
        activeFileNames: Set<String>
    ) async -> SidebarExtrasRequest {
        guard let gitRoot, !activeFileNames.isEmpty else { return request }
        let shas = request.hidden.compactMap { hidden -> String? in
            guard hidden.candidate.id.hasPrefix("git-commit/") else { return nil }
            return String(hidden.candidate.id.dropFirst("git-commit/".count))
        }
        guard !shas.isEmpty else { return request }

        let env = await AppEnvironmentStore.shared.environment()
        let gitPath = ShellEnvironment.resolveExecutable(named: "git", in: env)?.path ?? "/usr/bin/git"
        let spec = ProcessRequest(
            executable: gitPath,
            arguments: ["show", "--pretty=format:COMMIT:%H", "--name-only"] + shas,
            workingDirectory: gitRoot,
            environment: env
        )
        let result = await ProcessRunner.shared.run(spec, timeout: 3)
        guard result.outcome.isSuccess else { return request }

        var filesBySHA: [String: [String]] = [:]
        var currentSHA: String?
        for rawLine in result.stdoutText.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.hasPrefix("COMMIT:") {
                currentSHA = String(line.dropFirst("COMMIT:".count))
            } else if let sha = currentSHA, !line.isEmpty {
                let fileName = (line as NSString).lastPathComponent
                if activeFileNames.contains(fileName), !(filesBySHA[sha]?.contains(fileName) ?? false) {
                    filesBySHA[sha, default: []].append(fileName)
                }
            }
        }
        guard !filesBySHA.isEmpty else { return request }

        let updatedHidden = request.hidden.map { hidden -> SidebarExtrasRequest.Hidden in
            guard hidden.candidate.id.hasPrefix("git-commit/") else { return hidden }
            let sha = String(hidden.candidate.id.dropFirst("git-commit/".count))
            guard let matches = filesBySHA[sha], !matches.isEmpty else { return hidden }
            return SidebarExtrasRequest.Hidden(
                group: hidden.group,
                candidate: hidden.candidate,
                relatedNote: "touches: " + matches.prefix(3).joined(separator: ", ")
            )
        }
        return SidebarExtrasRequest(
            workspaceName: request.workspaceName,
            focusedEntryTitle: request.focusedEntryTitle,
            activeBuildErrorCount: request.activeBuildErrorCount,
            currentWork: request.currentWork,
            hidden: updatedHidden
        )
    }

    /// The most recent entries each row limit hides (up to `SidebarExtrasRequest.perGroup` per
    /// group), or nil when no limited group hides anything.
    private func makeSidebarExtrasRequest(from request: SidebarRankingRequest, recent: [SmartEntry],
                                          in window: WorkspaceWindowModel) -> SidebarExtrasRequest? {
        let limited = Set(window.sidebarRowLimits.filter { $0.value >= 0 }.keys)
        guard !limited.isEmpty else { return nil }
        let visible = Set(window.sidebarList(source: SidebarSource.workspace, includeSuggestions: false).recent.map(\.id))
        let candidateByID = Dictionary(request.candidates.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var perGroup: [DynamicSidebarGroup: Int] = [:]
        var hidden: [SidebarExtrasRequest.Hidden] = []
        for entry in recent where !visible.contains(entry.id) {
            let group = DynamicSidebarGroup(entry)
            guard limited.contains(group), perGroup[group, default: 0] < SidebarExtrasRequest.perGroup,
                  let candidate = candidateByID[entry.id] else { continue }
            perGroup[group, default: 0] += 1
            hidden.append(.init(group: group, candidate: candidate))
        }
        guard !hidden.isEmpty else { return nil }
        var work: [String] = []
        for c in request.candidates {
            var notes: [String] = []
            if c.isFocusedInMainArea { notes.append("focused") }
            if c.buildErrorCount > 0 { notes.append("\(c.buildErrorCount) build errors") }
            if c.isUnsaved { notes.append("unsaved") } else if c.editRecencyRank > 0 { notes.append("edited") }
            if let chat = c.agentChangeChat { notes.append("changed by agent in “\(chat)”") }
            guard !notes.isEmpty else { continue }
            work.append("\(c.title) (\(notes.joined(separator: ", ")))")
            if work.count == 6 { break }
        }
        return SidebarExtrasRequest(workspaceName: request.workspaceName, focusedEntryTitle: request.focusedEntryTitle,
                                    activeBuildErrorCount: request.activeBuildErrorCount,
                                    currentWork: work, hidden: hidden)
    }

    /// Applies any deferred extra-entry suggestions once pointer and keyboard focus have left the sidebar.
    func flushPendingExtrasIfReady(held: Bool) {
        guard !held, let extras = pendingExtras else { return }
        pendingExtras = nil
        apply(extras: extras)
    }

    /// Replaces the suggested extra entries.
    private func apply(extras: [SmartEntry.ID: String]) {
        guard suggestedExtras != extras else { return }
        suggestedExtras = extras
        rankingRevision += 1
    }
}

// MARK: - WorkspaceWindowModel Intelligence Helpers

extension WorkspaceWindowModel {
    var intelligenceProvider: any InterfaceIntelligenceProvider {
        AppIntelligence.provider(for: settings)
    }

    var intelligenceAvailability: InterfaceModelAvailability {
        AppIntelligence.availability(for: settings)
    }

    func sidebarRankingReason(for id: SmartEntry.ID) -> String? {
        intelligence.reason(for: id)
    }

    func makeIntentPreviewRequest(query: String, menus: [UnifiedMatch]) -> IntentPreviewRequest {
        var commands = menus.compactMap { item -> IntentCandidateCommand? in
            guard EditorCommand(rawValue: item.id.commandID) != nil else { return nil }
            return IntentCandidateCommand(id: item.id.commandID, title: item.title, category: item.category)
        }

        let tasks = tasksCatalog.tasks.map { task in
            IntentCandidateTask(
                label: task.label,
                source: task.source.displayName,
                commandPreview: task.commandPreview
            )
        }

        commands += guideLibrary.topics.map { topic in
            IntentCandidateCommand(id: topic.commandID, title: "Read help: " + topic.title,
                                   category: "Help")
        }

        let candidateSettings = IntentCandidateSetting.from(
            registry: SettingsManager.shared.registry,
            resolved: settings
        )

        return IntentPreviewRequest(
            query: query,
            workspaceName: mainFolder?.lastPathComponent,
            activeFileName: activeEditorBuffer?.url.lastPathComponent,
            isGitRepo: git != nil,
            hasGitChanges: (git?.status.changes.isEmpty == false),
            gitBranch: git?.status.branch,
            availableCommands: commands,
            availableTasks: tasks,
            availableSettings: candidateSettings,
            availableChats: chats.active.map { IntentCandidateChat(id: $0.id, title: $0.title) }
        )
    }

    /// The row under an "Ask about Pre" answer: open the Guide topic it came from. (The box's
    /// deterministic "Ask in New Chat" row already covers taking the question further.)
    func helpAnswerActions(for answer: HelpAnswer) -> [IntentPreview] {
        var actions: [IntentPreview] = []
        if let topic = guideLibrary.topics.first(where: { $0.commandID == "help." + answer.passage.topicID }) {
            actions.append(IntentPreview(
                action: .command(commandID: topic.commandID, title: topic.title),
                title: "Open “\(topic.title)”",
                subtitle: answer.passage.heading == topic.title ? "Pre User Guide" : "Pre User Guide · \(answer.passage.heading)",
                reason: "", confirmLabel: "Open"))
        }
        return actions
    }

    /// Executes a user-confirmed `IntentPreview` from the unified input box.
    func confirmIntentPreview(_ preview: IntentPreview, menus: [UnifiedMatch]) {
        switch preview.action {
        case let .command(commandID, _):
            if let topic = guideLibrary.topics.first(where: { $0.commandID == commandID }) {
                showGuide(topic: topic)
            } else if let menuMatch = menus.first(where: { $0.id.commandID == commandID }) {
                menuMatch.run()
            } else if let editorCommand = EditorCommand(rawValue: commandID) {
                perform(editorCommand)
            } else {
                NSSound.beep()
            }

        case let .terminalCommand(command):
            runInTerminal(command)

        case let .task(label):
            if let task = tasksCatalog.tasks.first(where: { $0.label == label }) {
                runTask(task)
            } else {
                NSSound.beep()
            }

        case let .commitMessage(message):
            guard let changesEntry = git?.changes else { NSSound.beep(); return }
            commitMessage = message
            open(changesEntry)

        case let .findInFiles(query):
            guard mainFolder != nil else { NSSound.beep(); return }
            findViewState.queryText = query.pattern
            findViewState.isRegex = query.isRegex
            findViewState.isCaseSensitive = query.isCaseSensitive
            findViewState.isWholeWord = query.isWholeWord
            findViewState.includeGlobsText = query.includeGlobs.joined(separator: ", ")
            findViewState.excludeGlobsText = query.excludeGlobs.joined(separator: ", ")
            if !query.includeGlobs.isEmpty || !query.excludeGlobs.isEmpty {
                findViewState.showFilters = true
            }
            showFindInFiles()
            findViewState.scheduleSearch(in: self, immediate: true)

        case let .chatMessage(message, chatID):
            guard let chatID, let session = chats.session(chatID), !session.isFinished else {
                newChat(prompt: message, send: true)
                return
            }
            open(session.entry)
            // Send just the message, then put back anything already typed in that chat.
            let composer = chatComposer(for: chatID)
            let draft = (composer.text, composer.attachments)
            composer.text = message
            composer.attachments = []
            sendChat(chatID)
            (composer.text, composer.attachments) = draft

        case let .settingChange(key, value, scope):
            let registry = SettingsManager.shared.registry
            guard let descriptor = registry.descriptor(forKey: key),
                  descriptor.agentPolicy == .proposeChange else {
                NSSound.beep()
                return
            }
            let effectiveScope: SettingsLayerKind = (scope == .workspace && mainFolder != nil && descriptor.scope.allowsWorkspace)
                ? .workspace
                : .global
            let currentResolved = effectiveScope == .global
                ? SettingsManager.shared.globalResolved().resolve(descriptor: descriptor).value
                : settings.resolve(descriptor: descriptor).value
            let proposal = ProposedSettingChange(
                key: descriptor.key,
                title: descriptor.title,
                currentDisplayValue: descriptor.format(currentResolved),
                proposedValue: value,
                proposedDisplayValue: descriptor.format(value),
                scope: effectiveScope,
                reason: preview.reason
            )
            settingsViewState.presentProposal(proposal, in: registry)
            showSettings(focusKey: descriptor.key, scope: effectiveScope)
        }
    }

    /// Collects a compact workspace shape (top-level names and common file extensions) for
    /// Find in Files natural-language search proposals (bounded context, never file contents).
    func makeSearchProposalRequest(question: String, respectGitignore: Bool) -> SearchProposalRequest {
        let workspaceName = mainFolder?.lastPathComponent ?? "Workspace"
        var topLevel: [String] = []
        var extCounts: [String: Int] = [:]

        if let root = mainFolder,
           let items = try? FileManager.default.contentsOfDirectory(
               at: root,
               includingPropertiesForKeys: [.isDirectoryKey],
               options: [.skipsHiddenFiles]
           ) {
            for item in items.prefix(24) {
                let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
                topLevel.append(isDir ? item.lastPathComponent + "/" : item.lastPathComponent)
                let ext = item.pathExtension.lowercased()
                if !ext.isEmpty { extCounts[ext, default: 0] += 1 }
            }
        }
        for entry in recentFiles.entries.prefix(24) {
            if let ext = entry.url?.pathExtension.lowercased(), !ext.isEmpty {
                extCounts[ext, default: 0] += 2
            }
        }
        let commonExts = extCounts
            .sorted { $0.value > $1.value }
            .prefix(8)
            .map { "." + $0.key }

        return SearchProposalRequest(
            question: question,
            workspaceName: workspaceName,
            topLevelEntries: topLevel.sorted(),
            commonExtensions: commonExts,
            respectGitignore: respectGitignore
        )
    }
}

