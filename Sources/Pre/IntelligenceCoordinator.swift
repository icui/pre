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
                        kind: .openSetting,
                        targetID: SettingKey.editorFontSize.rawValue,
                        reason: "Shows the editor font size"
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
                registry: SettingsRegistry.builtIn
            )
        }
    }
}

@MainActor
final class WorkspaceIntelligenceState {
    private(set) var curatedReasons: [SmartEntry.ID: String] = [:]
    /// Entries with build errors or unreviewed agent changes; they fill limited rows first.
    private(set) var limitPriorityIDs: Set<SmartEntry.ID> = []

    private var editClock: Int = 0
    private var editRanks: [SmartEntry.ID: Int] = [:]
    private var closedPaneDates: [SmartEntry.ID: Date] = [:]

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
        curatedReasons = [:]
        editClock = 0
        editRanks = [:]
        closedPaneDates = [:]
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
            // A chat on a host edited its synced copy, not these files.
            for session in window.chats.sessions where session.place?.host.hostID == nil {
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
        intelligence.curatedReasons[id]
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

        return IntentPreviewRequest(
            query: query,
            workspaceName: mainFolder?.lastPathComponent,
            activeFileName: activeEditorBuffer?.url.lastPathComponent,
            isGitRepo: git != nil,
            hasGitChanges: (git?.status.changes.isEmpty == false),
            gitBranch: git?.status.branch,
            availableCommands: commands,
            availableTasks: tasks,
            availableSettings: IntentCandidateSetting.from(registry: SettingsManager.shared.registry),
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
                subtitle: answer.passage.heading == topic.title ? "Pre Help" : "Pre Help · \(answer.passage.heading)",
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
            guard let git else { NSSound.beep(); return }
            let changesEntry = git.changes
            // The box ⌘Return uses: the synced copy's when there's nothing to commit here.
            if git.offersCommit(commitOptions)
                || !remoteChangesState.prepareMessage(message, sync: hostSync, root: git.root, chosenHost: runDestinationPreference.host.hostID) {
                commitMessage = message
            }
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

        case let .openSetting(key):
            showSettings(focusKey: key)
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

