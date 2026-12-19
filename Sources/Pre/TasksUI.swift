import AppKit
import EditorCore
import SwiftUI

extension FileBuffer {
    /// Non-empty selected text of any length (including multi-line), used for `${selection}` in tasks.
    var selectedText: String? {
        guard failure == nil, let textView else { return nil }
        let range = textView.selectedRange()
        guard range.length > 0, NSMaxRange(range) <= storage.length else { return nil }
        return storage.mutableString.substring(with: range)
    }
}

/// User-defined tasks, configured build entries, GUI tasks editor, clickable output locations,
/// and Problems (PLAN step 14).
extension WorkspaceWindowModel {
    var workspaceTasksURL: URL? {
        mainFolder.map { TasksFile.workspaceURL(mainFolder: $0) }
    }

    var hasWorkspaceTasks: Bool {
        !tasksCatalog.workspace.tasks.isEmpty
    }

    var problemCount: Int { problems.totalCount + configurationProblems.count }

    /// Configured workspace task for a `task:<label>` smart entry ID, if still defined in `.pre/tasks.json`.
    func configuredTask(for id: SmartEntry.ID) -> TaskDefinition? {
        guard let label = SmartEntry.configuredTaskLabel(from: id) else { return nil }
        return tasksCatalog.workspace.tasks.first { $0.label == label }
    }

    /// Persistent configured workspace build targets (or `Configure Build` when `.pre/tasks.json`
    /// is absent or has no tasks), any extra ad-hoc running/exited builds (global tasks or concurrent
    /// runs), and the dynamic Problems / Tasks Editor entries when open or populated.
    var buildSidebarEntries: [SmartEntry] {
        var result: [SmartEntry] = []
        var emittedIDs = Set<SmartEntry.ID>()

        if mainFolder != nil {
            let workspaceTasks = tasksCatalog.workspace.tasks
            if !workspaceTasks.isEmpty {
                for task in workspaceTasks {
                    let id = SmartEntry.configuredTaskID(label: task.label)
                    emittedIDs.insert(id)
                    if let run = taskRuns.run(id) {
                        result.append(run.entry)
                    } else {
                        result.append(.configuredTask(task, pinned: true))
                    }
                }
                if folders.isTasksEditorShown {
                    result.append(.configureBuild(pinned: false, hasError: tasksCatalog.workspace.isMalformed))
                }
            } else {
                result.append(.configureBuild(pinned: true, hasError: tasksCatalog.workspace.isMalformed))
            }
        } else if folders.isTasksEditorShown {
            result.append(.configureBuild(pinned: false, hasError: tasksCatalog.global.isMalformed))
        }

        for run in taskRuns.runs where !emittedIDs.contains(run.id) {
            result.append(run.entry)
        }

        if folders.isProblemsShown || problemCount > 0 {
            result.append(.problems(pinned: false, count: problemCount))
        }
        return result
    }

    var runningTaskRuns: [TaskRun] {
        taskRuns.running
    }

    /// Snapshot of current window Problems structured for coding agents (PLAN steps 17–20).
    var problemsSnapshot: ProblemsSnapshot {
        problems.snapshotForAgent()
    }

    /// Reloads `.pre/tasks.json` (main folder only; reference folders have no tasks), detects
    /// tasks from the main folder's build files, and merges them with global tasks so workspace
    /// definitions win, then global ones, on matching labels.
    func reloadTasks() {
        let workspaceLayer: TasksLayer
        if let url = workspaceTasksURL {
            workspaceLayer = TasksFile.load(url: url, source: .workspace)
        } else {
            workspaceLayer = .empty(source: .workspace)
        }
        let detected = mainFolder.map { TaskDetector.builtIn.detect(in: $0) } ?? []
        let catalog = TasksCatalog(workspace: workspaceLayer, global: TasksManager.shared.globalLayer, detected: detected)
        if catalog != tasksCatalog {
            tasksCatalog = catalog
        }
    }

    /// Captures current workspace and active-editor variables for task substitution.
    func currentTaskVariables() -> TaskVariables? {
        guard let mainFolder else { return nil }
        let buffer = activeEditorBuffer ?? focusedLayoutEditorBuffer
        let pos = buffer?.currentLineAndColumn
        return TaskVariables(
            workspaceRoot: mainFolder,
            file: buffer?.url,
            line: pos?.line,
            column: pos?.column,
            selection: buffer?.selectedText
        )
    }

    /// Runs a user-defined task. Workspace tasks reuse their persistent `task:<label>` entry in
    /// place (unless already running, in which case an extra concurrent `build:N` run is added).
    /// Global tasks run in ad-hoc `build:N` entries.
    func runTask(_ task: TaskDefinition, preserveHidden: Bool = false) {
        if tasksCatalog.workspaceAndDetected.contains(where: { $0.label == task.label }) {
            selectedTitlebarTaskLabel = task.label
        }
        guard let mainFolder, let variables = currentTaskVariables() else {
            NSSound.beep()
            return
        }
        let resolved: ResolvedTaskLaunch
        do {
            resolved = try TaskResolver.resolve(
                task,
                variables: variables,
                environment: AppEnvironmentStore.shared.effectiveEnvironment,
                fallbackShell: ShellEnvironment.defaultUserShell()
            )
        } catch {
            presentTaskError(title: "Couldn’t Run “\(task.label)”", message: error.localizedDescription)
            return
        }

        if task.source.requiresTrust, !TasksManager.shared.isTrusted(task, workspaceRoot: mainFolder) {
            confirmWorkspaceTask(task, resolved: resolved, workspaceRoot: mainFolder) { [weak self] in
                TasksManager.shared.trust(task, workspaceRoot: mainFolder)
                self?.launchTask(task, resolved: resolved, preserveHidden: preserveHidden)
            }
            return
        }

        launchTask(task, resolved: resolved, preserveHidden: preserveHidden)
    }

    /// Runs or reruns a configured workspace build entry (`task:<label>`) from the sidebar or ready view.
    func runConfiguredTask(id: SmartEntry.ID) {
        if let run = taskRuns.run(id) {
            if !run.isRunning { rerunTaskRun(id) }
            return
        }
        if let task = configuredTask(for: id) {
            runTask(task)
        }
    }

    /// Quick-action toggle for the sidebar row's trailing button: stops a running build, or runs an idle/finished one.
    func stopOrRunConfiguredTask(id: SmartEntry.ID) {
        if taskRuns.run(id)?.isRunning == true {
            stopTaskRun(id)
        } else {
            runConfiguredTask(id: id)
        }
    }

    private func launchTask(_ task: TaskDefinition, resolved: ResolvedTaskLaunch, preserveHidden: Bool = false) {
        if task.source == .workspace,
           tasksCatalog.workspace.tasks.contains(where: { $0.label == task.label }) {
            let configuredID = SmartEntry.configuredTaskID(label: task.label)
            if !preserveHidden { sidebarClose.unhide(configuredID) }
            if let existing = taskRuns.run(configuredID) {
                if !existing.isRunning {
                    closeTaskController(configuredID)
                    taskScanners.removeValue(forKey: configuredID)
                    taskOutputLogs[configuredID] = ""
                    problems.resetRun(configuredID)
                    if let updated = taskRuns.prepareRerun(
                        configuredID,
                        task: task,
                        resolvedCommand: resolved.displayCommand,
                        workingDirectory: resolved.workingDirectory
                    ) {
                        taskLaunches[configuredID] = resolved
                        startTaskController(for: updated, resolved: resolved)
                        showTaskRun(configuredID, unhide: !preserveHidden)
                        return
                    }
                }
                // Already running: spawn an additional concurrent `build:N` run.
            } else {
                let run = taskRuns.add(
                    id: configuredID,
                    task: task,
                    resolvedCommand: resolved.displayCommand,
                    workingDirectory: resolved.workingDirectory
                )
                taskLaunches[run.id] = resolved
                taskOutputLogs[run.id] = ""
                problems.resetRun(run.id)
                startTaskController(for: run, resolved: resolved)
                showTaskRun(run.id, unhide: !preserveHidden)
                return
            }
        }

        let run = taskRuns.add(
            task: task,
            resolvedCommand: resolved.displayCommand,
            workingDirectory: resolved.workingDirectory
        )
        taskLaunches[run.id] = resolved
        taskOutputLogs[run.id] = ""
        problems.resetRun(run.id)
        startTaskController(for: run, resolved: resolved)
        showTaskRun(run.id, unhide: !preserveHidden)
    }

    /// Stops a running task and its entire process group while keeping its output view open.
    func stopTaskRun(_ id: SmartEntry.ID) {
        guard let run = taskRuns.run(id), run.isRunning else { return }
        taskRuns.markStopped(id, generation: run.generation)
        if let executionID = executionIDs[id] { try? execution.stop(executionID) }
    }

    /// Reruns an exited or stopped task in the same build entry with fresh output and problems.
    func rerunTaskRun(_ id: SmartEntry.ID) {
        guard let mainFolder, let run = taskRuns.run(id), !run.isRunning else { return }
        // Pick up edits made to tasks.json for this task label if still defined with the same source.
        let latest = tasksCatalog.task(labeled: run.task.label)
        let taskToRun: TaskDefinition
        if let latest, latest.source == run.task.source {
            taskToRun = latest
        } else {
            taskToRun = run.task
        }
        if tasksCatalog.workspaceAndDetected.contains(where: { $0.label == taskToRun.label }) {
            selectedTitlebarTaskLabel = taskToRun.label
        }

        let resolved: ResolvedTaskLaunch
        do {
            guard let variables = currentTaskVariables() else {
                NSSound.beep()
                return
            }
            resolved = try TaskResolver.resolve(
                taskToRun,
                variables: variables,
                environment: AppEnvironmentStore.shared.effectiveEnvironment,
                fallbackShell: ShellEnvironment.defaultUserShell()
            )
        } catch let error as TaskResolutionError {
            // If the build pane itself is focused and the task used ${file}/${selection}, fall back
            // to the previous resolved launch as long as the task definition didn't change.
            if case .unsetVariables = error,
               taskToRun.trustFingerprint == run.task.trustFingerprint,
               let previous = taskLaunches[id] {
                resolved = previous
            } else {
                presentTaskError(title: "Couldn’t Rerun “\(taskToRun.label)”", message: error.localizedDescription)
                return
            }
        } catch {
            presentTaskError(title: "Couldn’t Rerun “\(taskToRun.label)”", message: error.localizedDescription)
            return
        }

        let performRerun = { [weak self] in
            guard let self else { return }
            self.closeTaskController(id)
            self.taskScanners.removeValue(forKey: id)
            self.taskOutputLogs[id] = ""
            self.problems.resetRun(id)
            guard let updated = self.taskRuns.prepareRerun(
                id,
                task: taskToRun,
                resolvedCommand: resolved.displayCommand,
                workingDirectory: resolved.workingDirectory
            ) else { return }
            self.taskLaunches[id] = resolved
            self.startTaskController(for: updated, resolved: resolved)
            if self.area.layout.pane(containing: id) != nil || self.area.popup?.entry == id {
                self.focusTaskTerminal(id)
            } else {
                self.showTaskRun(id)
            }
        }

        if taskToRun.source.requiresTrust, !TasksManager.shared.isTrusted(taskToRun, workspaceRoot: mainFolder) {
            confirmWorkspaceTask(taskToRun, resolved: resolved, workspaceRoot: mainFolder) {
                TasksManager.shared.trust(taskToRun, workspaceRoot: mainFolder)
                performRerun()
            }
            return
        }

        performRerun()
    }

    private func closeTaskController(_ id: SmartEntry.ID) {
        if let executionID = executionIDs.removeValue(forKey: id) { execution.close(executionID) }
        taskControllers.removeValue(forKey: id)?.close()
    }

    private func startTaskController(for run: TaskRun, resolved: ResolvedTaskLaunch) {
        let id = run.id
        let generation = run.generation
        let taskLabel = run.title
        let workingDirectory = resolved.workingDirectory

        let controller = TerminalController(id: id, title: run.title)
        observeChatSelection(controller)
        let scanner = IncrementalOutputScanner()
        taskScanners[id] = scanner

        controller.configureLinks(workingDirectory: workingDirectory, singleClick: true)
        controller.onOpenLink = { [weak self] link in
            self?.openProblemLocation(link.fileURL, line: link.line, column: link.column, showsProblems: true)
        }
        let receive: @MainActor @Sendable (ArraySlice<UInt8>) -> Void = { [weak self, weak controller] slice in
            guard let self, let controller,
                  self.taskControllers[id] === controller,
                  self.taskRuns.run(id)?.generation == generation else { return }
            guard !slice.isEmpty else { return }
            let chunk = String(decoding: slice, as: UTF8.self)
            self.appendTaskOutputLog(chunk, for: id)
            if var activeScanner = self.taskScanners[id] {
                let lines = activeScanner.append(slice)
                self.taskScanners[id] = activeScanner
                if !lines.isEmpty {
                    self.ingestTaskOutputLines(lines, runID: id, generation: generation,
                                               taskLabel: taskLabel, workingDirectory: workingDirectory)
                }
            }
        }
        let finish: @MainActor @Sendable (Int32) -> Void = { [weak self, weak controller] code in
            guard let self, let controller,
                  self.taskControllers[id] === controller,
                  self.taskRuns.run(id)?.generation == generation else { return }
            if var activeScanner = self.taskScanners[id] {
                let tail = activeScanner.finish()
                self.taskScanners[id] = activeScanner
                if !tail.isEmpty {
                    self.ingestTaskOutputLines(tail, runID: id, generation: generation,
                                               taskLabel: taskLabel, workingDirectory: workingDirectory)
                }
            }
            self.taskRuns.finish(id, generation: generation, exitCode: code)
        }

        taskControllers[id] = controller
        controller.view.optionAsMetaKey = settings.bool(for: .terminalOptionAsMeta)
        let folder = run.workingDirectory
        do {
            guard let workspace = localWorkspace else { throw LocalWorkspaceError.wrongWorkspace }
            let tree = directWorktrees[folder] ?? Worktree(workspace: workspace.id, host: Self.localHost)
            directWorktrees[folder] = tree
            let executionRun = try execution.start(in: tree, kind: .task) { event in
                switch event {
                case .pty(let bytes): receive(Array(bytes)[...])
                case .finished(let outcome): finish(outcome.exitCode ?? 1)
                case .output: break
                }
            } launch: { _, emit in
                controller.onDataReceived = { emit(.pty(Data($0))) }
                controller.exited = { emit(.finished(.exited($0))) }
                controller.start(resolved.launch, pollsForeground: false)
                return { [weak controller] in controller?.stop() }
            }
            executionIDs[id] = executionRun.id
        } catch {
            appendTaskOutputLog(String(describing: error), for: id)
            finish(1)
        }
    }

    private func appendTaskOutputLog(_ chunk: String, for id: SmartEntry.ID) {
        var existing = taskOutputLogs[id] ?? ""
        existing += chunk
        if existing.utf8.count > TaskRun.maxRawOutputBytes {
            let overflow = existing.utf8.count - TaskRun.maxRawOutputBytes
            let dropIdx = existing.utf8.index(existing.startIndex, offsetBy: overflow)
            let safeIdx = dropIdx.samePosition(in: existing) ?? existing.index(after: dropIdx)
            existing.removeSubrange(existing.startIndex..<safeIdx)
        }
        taskOutputLogs[id] = existing
    }

    private func ingestTaskOutputLines(
        _ lines: [String],
        runID: SmartEntry.ID,
        generation: UInt64,
        taskLabel: String,
        workingDirectory: URL
    ) {
        var detected: [TaskProblem] = []
        var nextIndex = problems.problems(for: runID).count
        for line in lines {
            let links = OutputLinkDetector.detect(in: line, workingDirectory: workingDirectory)
            for link in links {
                nextIndex += 1
                detected.append(TaskProblem(
                    id: "\(runID):\(generation):\(nextIndex)",
                    taskRunID: runID,
                    taskLabel: taskLabel,
                    fileURL: link.fileURL,
                    displayPath: WindowProblems.displayPath(for: link.fileURL, workspaceRoot: mainFolder),
                    line: link.line,
                    column: link.column,
                    severity: link.severity,
                    message: link.message,
                    rawLine: line
                ))
            }
        }
        guard !detected.isEmpty else { return }
        sidebarActivity.record(runID)
        sidebarActivity.record(SmartEntry.problemsID)
        if sidebarClose.hidden.contains(SmartEntry.problemsID) { sidebarClose.unhide(SmartEntry.problemsID) }
        problems.append(detected, for: runID, taskLabel: taskLabel)
        let count = problems.problems(for: runID).count
        taskRuns.setProblemCount(count, for: runID, generation: generation)
    }

    private func showTaskRun(_ id: SmartEntry.ID, unhide: Bool = true) {
        guard let run = taskRuns.run(id) else { return }
        openFromView(run.entry, replacingSameKind: true, unhide: unhide)
        focusTaskTerminal(id)
    }

    func focusTaskTerminal(_ id: SmartEntry.ID, attempt: Int = 0) {
        guard let view = taskControllers[id]?.view else { return }
        if let window = view.window, window == self.window {
            window.makeFirstResponder(view)
        } else if attempt < 10 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.focusTaskTerminal(id, attempt: attempt + 1)
            }
        }
    }

    /// Closes a build entry from the sidebar: ad-hoc `build:N` entries terminate and leave the list,
    /// while configured workspace build entries (`task:<label>`) terminate any active process and
    /// hide as persistent entries (undoable with ⌘Z and restorable from the unified input box).
    func closeBuildEntryFromSidebar(_ entry: SmartEntry) {
        if SmartEntry.isConfiguredTaskID(entry.id) {
            closeTaskController(entry.id)
            taskLaunches.removeValue(forKey: entry.id)
            taskScanners.removeValue(forKey: entry.id)
            taskOutputLogs.removeValue(forKey: entry.id)
            problems.removeRun(entry.id)
            taskRuns.remove(entry.id)
            close(entry)
        } else {
            closeTaskRun(entry.id)
        }
    }

    /// Stops a configured task and clears its output and problems; its entry stays, ready to run.
    func resetConfiguredTask(_ id: SmartEntry.ID) {
        closeTaskController(id)
        taskLaunches.removeValue(forKey: id)
        taskScanners.removeValue(forKey: id)
        taskOutputLogs.removeValue(forKey: id)
        problems.removeRun(id)
        taskRuns.remove(id)
    }

    /// Closes an ad-hoc build smart entry, terminating its process group if still running and removing its problems.
    func closeTaskRun(_ id: SmartEntry.ID) {
        closeTaskController(id)
        taskLaunches.removeValue(forKey: id)
        taskScanners.removeValue(forKey: id)
        taskOutputLogs.removeValue(forKey: id)
        problems.removeRun(id)
        guard taskRuns.run(id) != nil else { return }
        clearClosingRow(id)
        var area = self.area
        area.remove(id)
        taskRuns.remove(id)
        self.area = area
        syncSelection()
    }

    func closeAllTaskRuns() {
        for id in taskRuns.runs.map(\.id) {
            closeTaskRun(id)
        }
    }

    /// Opens a file location from task output or the Problems list as a smart entry at its
    /// remembered location, jumping to `line` (and optional `column`) and recording Back/Forward history.
    /// Opens a file link from a chat reply in Pre, at its line when it has one. Returns false
    /// for web links, which open in the default browser.
    func openChatLink(_ url: URL) -> Bool {
        guard let link = ChatFileLink(url, root: mainFolder) else { return false }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: link.fileURL.path, isDirectory: &isFolder) else {
            NSSound.beep()
            return true
        }
        if isFolder.boolValue {
            openLink(folderEntry(link.fileURL))
        } else if let line = link.line {
            openProblemLocation(link.fileURL, line: line, column: link.column)
        } else {
            let url = FileNode.canonical(link.fileURL)
            openLink(.file(url, relativeTo: containingFolder(of: url)))
        }
        return true
    }

    /// `showsProblems` shows the task problems on that line in a popover after the jump.
    func openProblemLocation(_ url: URL, line: Int, column: Int? = nil, showsProblems: Bool = false,
                             placement: LinkPlacement = .popup) {
        let canonical = FileNode.canonical(url)
        guard FileManager.default.fileExists(atPath: canonical.path) else {
            NSSound.beep()
            return
        }
        if let departureBuffer = activeEditorBuffer ?? focusedLayoutEditorBuffer {
            let pos = departureBuffer.currentLineAndColumn
            recordNavigation(url: departureBuffer.url, line: pos.line, column: pos.column)
        }
        let fileEntry = SmartEntry.file(canonical, relativeTo: containingFolder(of: canonical))
        fileModes[fileEntry.id] = nil
        sidebarClose.unhide(fileEntry.id)
        recordRecent(fileEntry)
        saveArea()

        isNavigatingHistory = true
        openLink(fileEntry, placement: placement)
        let targetBuffer = buffer(for: canonical)
        targetBuffer.goToLine(line, column: column)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self, weak targetBuffer] in
            guard let self, let targetBuffer else { return }
            targetBuffer.goToLine(line, column: column)
            self.isNavigatingHistory = false
            self.recordNavigation(url: canonical, line: line, column: column ?? 1, forceNew: true)
            guard showsProblems else { return }
            // An opening popup shows its editor once the animation ends.
            let delay = self.area.popup == nil ? 0 : Motion.duration + 0.1
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self else { return }
                let gutter = targetBuffer.editorView.gutter
                gutter.problems = self.problems.all.filter { $0.fileURL == canonical }
                gutter.showProblems(atLine: line)
            }
        }
    }

    /// Clears all collected problems in this window and resets problem counts on open task runs.
    func clearProblems() {
        problems.clear()
        for run in taskRuns.runs where run.problemCount > 0 {
            taskRuns.setProblemCount(0, for: run.id, generation: run.generation)
        }
    }

    /// Tasks › Show Problems (`⇧⌘M`): opens the Problems smart entry where Terminal entries open,
    /// or focuses it if already docked in the main area.
    func showProblems() {
        markProblemsShown()
        sidebarClose.unhide(SmartEntry.problemsID)
        let problemsEntry = entry(id: SmartEntry.problemsID) ?? .problems(count: problemCount)
        if area.popup != nil {
            openFromView(problemsEntry)
        } else if let pane = area.layout.pane(containing: SmartEntry.problemsID) {
            focusPane(pane)
        } else {
            open(problemsEntry)
        }
    }

    /// Opens the GUI `tasks.json` editor (`Configure Build`), optionally targeting a scope and task label.
    func showTasksEditor(
        scope: TaskSource? = nil,
        selectingLabel: String? = nil
    ) {
        let resolvedScope: TaskSource = if let scope, scope != .detected {
            (scope == .workspace && mainFolder == nil) ? .global : scope
        } else if scope == .detected {
            mainFolder != nil ? .workspace : .global
        } else {
            mainFolder != nil ? .workspace : .global
        }
        tasksEditorState.scope = resolvedScope
        let layer = resolvedScope == .workspace ? tasksCatalog.workspace : tasksCatalog.global
        if scope == .detected, let selectingLabel {
            tasksEditorState.selectDetected(selectingLabel)
            tasksEditorState.sync(from: layer, force: false)
        } else {
            tasksEditorState.selectedDetectedLabel = nil
            tasksEditorState.sync(from: layer, selectingLabel: selectingLabel, force: false)
        }

        markTasksEditorShown()
        sidebarClose.unhide(SmartEntry.configureBuildID)
        let editorEntry = entry(id: SmartEntry.configureBuildID)
            ?? .configureBuild(pinned: !hasWorkspaceTasks, hasError: tasksCatalog.workspace.isMalformed)

        if area.popup != nil {
            openFromView(editorEntry)
        } else if let pane = area.layout.pane(containing: SmartEntry.configureBuildID) {
            focusPane(pane)
        } else {
            open(editorEntry)
        }
    }

    /// Saves the GUI `tasks.json` editor's drafts for `scope` to disk and reloads the catalog immediately.
    @discardableResult
    func saveTasksEditor(scope: TaskSource) -> Bool {
        let definitions = tasksEditorState.definitions(for: scope)
        let targetURL: URL
        let createPreFolder: URL?
        if scope == .workspace {
            guard let mainFolder, let url = workspaceTasksURL else {
                tasksEditorState.statusError = "Open a folder to save workspace tasks."
                return false
            }
            targetURL = url
            createPreFolder = mainFolder
        } else {
            targetURL = TasksManager.shared.globalURL
            createPreFolder = nil
        }

        do {
            try TasksFile.save(
                definitions,
                to: targetURL,
                source: scope,
                createPreFolder: createPreFolder,
                keepOutOfGit: keepsDotPreOutOfGit
            )
            if scope == .global {
                TasksManager.shared.reloadGlobal()
            }
            reloadTasks()
            let updatedLayer = scope == .workspace ? tasksCatalog.workspace : tasksCatalog.global
            tasksEditorState.markSaved(updatedLayer.tasks, source: scope)
            return true
        } catch {
            tasksEditorState.statusError = error.localizedDescription
            return false
        }
    }

    /// Creates the commented example `.pre/tasks.json` and loads it into the GUI Tasks Editor.
    func createExampleTasksInEditor() {
        guard let mainFolder, let url = workspaceTasksURL else {
            NSSound.beep()
            return
        }
        do {
            try TasksFile.ensureExists(
                at: url,
                createPreFolder: mainFolder,
                keepOutOfGit: keepsDotPreOutOfGit,
                overwrite: false
            )
            reloadTasks()
            tasksEditorState.scope = .workspace
            tasksEditorState.sync(from: tasksCatalog.workspace, force: true)
            tasksEditorState.statusNotice = "Created .pre/tasks.json"
        } catch {
            tasksEditorState.statusError = error.localizedDescription
        }
    }

    func revealTasksFileInFinder(scope: TaskSource) {
        let url = scope == .workspace ? workspaceTasksURL : TasksManager.shared.globalURL
        guard let url, FileManager.default.fileExists(atPath: url.path) else {
            NSSound.beep()
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    /// Tasks › Edit Workspace Tasks…: creates `.pre/tasks.json` from the example template if needed
    /// and opens it directly in this window's code editor.
    func editWorkspaceTasks() {
        guard let mainFolder, let url = workspaceTasksURL else {
            NSSound.beep()
            return
        }
        do {
            try TasksFile.ensureExists(
                at: url,
                createPreFolder: mainFolder,
                keepOutOfGit: keepsDotPreOutOfGit
            )
            reloadTasks()
            openFile(url, relativeTo: mainFolder)
            window?.makeKeyAndOrderFront(nil)
        } catch {
            presentTaskError(title: "Couldn’t Open Workspace Tasks", message: error.localizedDescription)
        }
    }

    /// Tasks › Edit Global Tasks…: creates `~/Library/Application Support/Pre/tasks.json` if needed
    /// and opens it directly in this window's code editor.
    func editGlobalTasks() {
        let url = TasksManager.shared.globalURL
        do {
            try TasksFile.ensureExists(at: url)
            TasksManager.shared.reloadGlobal()
            reloadTasks()
            openFile(url, relativeTo: nil)
            window?.makeKeyAndOrderFront(nil)
        } catch {
            presentTaskError(title: "Couldn’t Open Global Tasks", message: error.localizedDescription)
        }
    }

    /// Tasks › Create Example Tasks File…: writes the commented example `.pre/tasks.json` (asking
    /// before overwriting an existing file) and opens it in this window.
    func createExampleTasks() {
        guard let mainFolder, let url = workspaceTasksURL else {
            NSSound.beep()
            return
        }
        let writeAndOpen: (Bool) -> Void = { [weak self] overwrite in
            guard let self else { return }
            do {
                try TasksFile.ensureExists(
                    at: url,
                    createPreFolder: mainFolder,
                    keepOutOfGit: self.keepsDotPreOutOfGit,
                    overwrite: overwrite
                )
                self.reloadTasks()
                self.openFile(url, relativeTo: mainFolder)
                self.window?.makeKeyAndOrderFront(nil)
            } catch {
                self.presentTaskError(title: "Couldn’t Create Example Tasks File", message: error.localizedDescription)
            }
        }

        if FileManager.default.fileExists(atPath: url.path) {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Replace existing tasks.json?"
            alert.informativeText = "\(mainFolder.lastPathComponent)/.pre/tasks.json already exists. Replacing it writes Pre’s example template over the current file."
            let replace = alert.addButton(withTitle: "Replace")
            replace.hasDestructiveAction = true
            alert.addButton(withTitle: "Open Existing")
            alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
            let handle: (NSApplication.ModalResponse) -> Void = { response in
                switch response {
                case .alertFirstButtonReturn: writeAndOpen(true)
                case .alertSecondButtonReturn: writeAndOpen(false)
                default: break
                }
            }
            if let window {
                alert.beginSheetModal(for: window, completionHandler: handle)
            } else {
                handle(alert.runModal())
            }
            return
        }

        writeAndOpen(true)
    }

    private func confirmWorkspaceTask(
        _ task: TaskDefinition,
        resolved: ResolvedTaskLaunch,
        workspaceRoot: URL,
        onConfirm: @escaping () -> Void
    ) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = task.source == .detected
            ? "Run detected task “\(task.label)”?"
            : "Run workspace task “\(task.label)”?"
        let origin = task.source == .detected
            ? "detected from \(workspaceRoot.lastPathComponent)’s build files"
            : "from \(workspaceRoot.lastPathComponent)/.pre/tasks.json"
        let cwdDisplay = TerminalSession.abbreviate(resolved.workingDirectory)
        let modeNote = resolved.usesShell ? "Runs in a shell" : "Runs directly (no shell)"
        alert.informativeText = """
        Command:
        \(resolved.displayCommand)

        Directory: \(cwdDisplay)
        \(modeNote) · \(origin)

        Pre remembers your approval for this task until its definition changes.
        """
        alert.addButton(withTitle: "Run Task")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        if let window {
            alert.beginSheetModal(for: window) { response in
                if response == .alertFirstButtonReturn { onConfirm() }
            }
        } else if alert.runModal() == .alertFirstButtonReturn {
            onConfirm()
        }
    }

    private func presentTaskError(title: String, message: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }
}
