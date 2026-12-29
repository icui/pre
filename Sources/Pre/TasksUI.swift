import AppKit
import EditorCore
import PreHostUI
import PreWorkspaceUI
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
    /// `place` overrides the workspace's choice for this run only; `includeDrafts` answers in
    /// advance whether a host gets unsaved edits.
    func runTask(_ task: TaskDefinition, preserveHidden: Bool = false, on place: RunDestinationPreference? = nil, includeDrafts: Bool? = nil) {
        if tasksCatalog.workspaceAndDetected.contains(where: { $0.label == task.label }) {
            selectedTitlebarTaskLabel = task.label
        }
        guard let mainFolder, let variables = currentTaskVariables() else {
            NSSound.beep()
            return
        }
        let place = place ?? runDestinationPreference, host = place.host
        if let problem = runProblem(place) {
            presentTaskError(title: "Couldn’t Run “\(task.label)”", message: problem + " Nothing was started. " + Self.chooseRunHostHint)
            return
        }
        let resolved: ResolvedTaskLaunch
        do {
            resolved = try TaskResolver.resolve(
                task,
                variables: variables,
                environment: AppEnvironmentStore.shared.effectiveEnvironment,
                fallbackShell: ShellEnvironment.defaultUserShell(),
                resolvesExecutable: host == .thisMac
            )
        } catch {
            presentTaskError(title: "Couldn’t Run “\(task.label)”", message: error.localizedDescription)
            return
        }

        let start = { [weak self] in
            self?.startRun(task, variables: variables, resolved: resolved, place: place,
                           includeDrafts: includeDrafts, preserveHidden: preserveHidden)
        }
        if task.source.requiresTrust, !TasksManager.shared.isTrusted(task, resolved: resolved, host: host, workspaceRoot: mainFolder) {
            confirmWorkspaceTask(task, resolved: resolved, place: place, workspaceRoot: mainFolder) {
                TasksManager.shared.trust(task, resolved: resolved, host: host, workspaceRoot: mainFolder)
                start()
            }
            return
        }
        start()
    }

    /// Starts an approved task in `place`. An unavailable one stops here with
    /// an error: the run never moves somewhere else.
    private func startRun(_ task: TaskDefinition, variables: TaskVariables, resolved: ResolvedTaskLaunch,
                          place: RunDestinationPreference, includeDrafts: Bool?, preserveHidden: Bool) {
        if let problem = runProblem(place) {
            presentTaskError(title: "Couldn’t Run “\(task.label)”", message: problem + " Nothing was started.")
            return
        }
        guard case .remote(let hostID, _) = place.host else {
            return launchTask(task, resolved: resolved, preserveHidden: preserveHidden)
        }
        startRemoteRun(task, variables: variables, resolved: resolved, hostID: hostID, worktree: place.worktree, includeDrafts: includeDrafts,
                       reusingEntryID: nil, preserveHidden: preserveHidden)
    }

    func askToIncludeDrafts(_ count: Int, for user: String, answer: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = "Include unsaved changes for \(user)?"
        alert.informativeText = (count == 1 ? "1 open file has" : "\(count) open files have")
            + " unsaved changes. It can use them or the saved files. Your editors stay unsaved either way."
        alert.addButton(withTitle: "Include Unsaved Changes")
        alert.addButton(withTitle: "Use Saved Files")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        let handle = { (response: NSApplication.ModalResponse) in
            switch response {
            case .alertFirstButtonReturn: answer(true)
            case .alertSecondButtonReturn: answer(false)
            default: break
            }
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: handle) } else { handle(alert.runModal()) }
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
        let runID = ProcessRunID()
        let isConfigured = task.source == .workspace && tasksCatalog.workspace.tasks.contains { $0.label == task.label }
        if isConfigured {
            let entryID = SmartEntry.configuredTaskID(label: task.label)
            if !preserveHidden { sidebarClose.unhide(entryID) }
            if let existing = taskRuns.run(entryID) {
                if !existing.isRunning {
                    closeTaskController(entryID)
                    problems.resetRun(entryID)
                    if let updated = taskRuns.prepareRerun(
                        entryID,
                        runID: runID,
                        host: .thisMac,
                        task: task,
                        resolvedCommand: resolved.displayCommand,
                        workingDirectory: resolved.workingDirectory
                    ) {
                        taskLaunches[entryID] = resolved
                        startTaskController(for: updated, resolved: resolved)
                        showTaskRun(entryID, unhide: !preserveHidden)
                        return
                    }
                }
                // Already running: spawn an additional concurrent `build:N` run.
            } else {
                let run = taskRuns.add(
                    id: entryID,
                    runID: runID,
                    host: .thisMac,
                    task: task,
                    resolvedCommand: resolved.displayCommand,
                    workingDirectory: resolved.workingDirectory
                )
                taskLaunches[run.id] = resolved
                problems.resetRun(run.id)
                startTaskController(for: run, resolved: resolved)
                showTaskRun(run.id, unhide: !preserveHidden)
                return
            }
        }

        let run = taskRuns.add(
            runID: runID,
            host: .thisMac,
            task: task,
            resolvedCommand: resolved.displayCommand,
            workingDirectory: resolved.workingDirectory
        )
        taskLaunches[run.id] = resolved
        problems.resetRun(run.id)
        startTaskController(for: run, resolved: resolved)
        showTaskRun(run.id, unhide: !preserveHidden)
    }

    /// Stops a running task and its entire process group while keeping its output view open.
    func stopTaskRun(_ id: SmartEntry.ID) {
        guard let run = taskRuns.run(id), run.isRunning else { return }
        if let remote = remoteTasks[id] {
            // Do not mark stopped until the host confirms cancellation; surface errors if unreachable.
            Task { [weak self] in
                if let error = await remote.stop() {
                    self?.remoteTaskNotices[id] = error
                }
            }
        } else {
            startingRemoteRuns[id] = nil
            taskRuns.markStopped(run.runID)
            try? execution.stop(run.runID)
        }
    }

    /// Retries a disconnected remote task connection.
    func retryRemoteTask(_ id: SmartEntry.ID) {
        remoteTasks[id]?.retry()
    }

    /// Reruns an exited or stopped task in the same build entry with fresh output and problems.
    func rerunTaskRun(_ id: SmartEntry.ID) {
        guard let mainFolder, let run = taskRuns.run(id), !run.isRunning else { return }
        guard !startingRemoteReruns.contains(id) else { NSSound.beep(); return }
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

        // Remote rerun: in its worktree, or the synced folder, brought up to date.
        if case .remote(let hostID, _) = run.host {
            guard let variables = currentTaskVariables() else { NSSound.beep(); return }
            let resolved: ResolvedTaskLaunch
            do {
                resolved = try TaskResolver.resolve(taskToRun, variables: variables,
                                                    environment: AppEnvironmentStore.shared.effectiveEnvironment,
                                                    fallbackShell: ShellEnvironment.defaultUserShell(),
                                                    resolvesExecutable: false)
            } catch let error as TaskResolutionError {
                if case .unsetVariables = error, taskToRun.trustFingerprint == run.task.trustFingerprint,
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
            let proceed = { [weak self] in
                self?.startRemoteRun(taskToRun, variables: variables, resolved: resolved, hostID: hostID, worktree: run.worktree, includeDrafts: nil,
                                     reusingEntryID: id, preserveHidden: false)
            }
            if taskToRun.source.requiresTrust,
               !TasksManager.shared.isTrusted(taskToRun, resolved: resolved, host: run.host, workspaceRoot: mainFolder) {
                confirmWorkspaceTask(taskToRun, resolved: resolved, place: run.place, workspaceRoot: mainFolder) {
                    TasksManager.shared.trust(taskToRun, resolved: resolved, host: run.host, workspaceRoot: mainFolder)
                    proceed()
                }
                return
            }
            proceed()
            return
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
            self.problems.resetRun(id)
            guard let updated = self.taskRuns.prepareRerun(
                id,
                runID: ProcessRunID(),
                host: .thisMac,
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

        if taskToRun.source.requiresTrust,
           !TasksManager.shared.isTrusted(taskToRun, resolved: resolved, workspaceRoot: mainFolder) {
            confirmWorkspaceTask(taskToRun, resolved: resolved, workspaceRoot: mainFolder) {
                TasksManager.shared.trust(taskToRun, resolved: resolved, workspaceRoot: mainFolder)
                performRerun()
            }
            return
        }

        performRerun()
    }

    /// Keep recovery available unless the host accepts the stop or the person explicitly removes the run.
    func afterTaskStopForClose(_ id: SmartEntry.ID, close: @escaping (WorkspaceWindowModel) -> Void) {
        guard let remote = remoteTasks[id], taskRuns.run(id)?.isRunning == true else {
            close(self)
            return
        }
        Task { [weak self] in
            let error = await remote.stop(discardResult: true)
            guard let self, self.remoteTasks[id] === remote else { return }
            if let error, !remote.isOver {
                self.remoteTaskNotices[id] = error
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = "Couldn’t confirm that “\(remote.record.label)” stopped."
                alert.informativeText = "The build may still be running on \(remote.record.hostName). "
                    + "Keep it to try again later, or remove it from this Mac and lose the ability to reconnect."
                alert.addButton(withTitle: "Keep")
                alert.addButton(withTitle: "Remove from Pre").hasDestructiveAction = true
                let handle = { [weak self] (response: NSApplication.ModalResponse) in
                    guard response == .alertSecondButtonReturn, let self, self.remoteTasks[id] === remote else { return }
                    withAnimation(Motion.spring) { close(self) }
                }
                if let window = self.window { alert.beginSheetModal(for: window, completionHandler: handle) }
                else { handle(alert.runModal()) }
                return
            }
            withAnimation(Motion.spring) { close(self) }
        }
    }

    private func closeTaskController(_ id: SmartEntry.ID) {
        remoteTasks.removeValue(forKey: id)?.detach()
        startingRemoteRuns[id] = nil
        remoteTaskStates[id] = nil
        remoteTaskNotices[id] = nil
        let controller = taskControllers.removeValue(forKey: id)
        let runID = taskRuns.run(id)?.runID
        if let runID { execution.close(runID) }
        controller?.close()
        if let runID {
            taskOutputs[runID] = nil
        }
    }

    /// Starts a remote build on `hostID`: in `worktree` as it is, or in the synced folder once it's up to date.
    private func startRemoteRun(_ task: TaskDefinition, variables: TaskVariables, resolved: ResolvedTaskLaunch,
                                hostID: UUID, worktree: ChosenWorktree?, includeDrafts: Bool?,
                                reusingEntryID: SmartEntry.ID?, preserveHidden: Bool) {
        let fail = { [weak self] (message: String) in
            self?.presentTaskError(title: "Couldn’t Run “\(task.label)”", message: message + " Nothing was started.")
        }
        guard let mainFolder else { fail("No workspace is open."); return }
        guard let host = ExecutionHostsModel.shared.list.hosts.first(where: { $0.id == hostID }) else {
            let name = reusingEntryID.flatMap { taskRuns.run($0)?.host.displayName } ?? "The chosen host"
            presentTaskError(title: "Couldn’t Run “\(task.label)”", message: "\(name) is no longer in Settings › Hosts. Nothing was started. "
                             + "To run it somewhere else, choose Workspace › Tasks › Run Task with Options….")
            return
        }
        if let reusingEntryID { startingRemoteReruns.insert(reusingEntryID) }
        Task { [weak self] in
            guard let self else { return }
            defer { if let reusingEntryID { self.startingRemoteReruns.remove(reusingEntryID) } }
            var connection: HostConnection?
            var pending: TaskRun?
            do {
                var drafts: [String: Data] = [:]
                if includeDrafts != false, worktree == nil, let gitRoot = self.git?.root {
                    drafts = await self.sendableDrafts(in: gitRoot)
                    if includeDrafts == nil, !drafts.isEmpty {
                        self.askToIncludeDrafts(drafts.count, for: "“\(task.label)” on \(host.name)") { [weak self] include in
                            self?.startRemoteRun(task, variables: variables, resolved: resolved, hostID: hostID, worktree: nil, includeDrafts: include,
                                                 reusingEntryID: reusingEntryID, preserveHidden: preserveHidden)
                        }
                        return
                    }
                }
                let run = self.showStartingRemoteRun(task, resolved: resolved, host: host, worktree: worktree,
                                                     reusingEntryID: reusingEntryID, preserveHidden: preserveHidden)
                pending = run
                // From here the entry itself says it's running.
                if let reusingEntryID { self.startingRemoteReruns.remove(reusingEntryID) }
                let ready = try await self.hostSync.ready(for: mainFolder, on: host, worktree: worktree, purpose: .task(task.label), drafts: drafts,
                                                          isWanted: { [weak self] in self?.taskRuns.entry(for: run.runID)?.isRunning == true })
                connection = ready.connection
                if self.git == nil { self.refreshGit(immediate: true) }
                // Stopped or closed meanwhile.
                guard self.taskRuns.entry(for: run.runID)?.isRunning == true else { return ready.connection.close() }
                let spec = try TaskResolver.remoteSpec(task, variables: variables, repositoryRoot: ready.root, remoteWorktreePath: ready.path)
                let record = try await RemoteTask.start(
                    in: ready.worktree, chosen: worktree, path: ready.path, spec: spec, command: resolved.displayCommand,
                    host: host, baselineSnapshot: ready.baseline?.snapshot, hostFiles: ready.hostFiles, over: ready.connection
                )
                guard self.taskRuns.entry(for: run.runID)?.isRunning == true else {
                    return await ready.connection.abandon(record.run.id)
                }
                self.saveRemoteTaskRecord(record)
                self.attachRemoteTask(record, task: task, resolved: resolved, repoRoot: ready.root, initial: ready.connection,
                                      reusingEntryID: run.id, preserveHidden: preserveHidden, revealsPane: false)
                // It runs in the folder as it was.
                if ready.baseline == nil, let entry = self.taskRuns.entry(for: record.run.id) {
                    self.remoteTasks[entry.id]?.notice = ready.notice
                    self.remoteTaskNotices[entry.id] = ready.notice
                }
            } catch {
                connection?.close()
                guard let pending else { fail(error.localizedDescription); return }
                // Closed, or stopped and run again.
                guard self.taskRuns.entry(for: pending.runID) != nil else { return }
                self.startingRemoteRuns[pending.id] = nil
                if HostSync.isDeclined(error) {
                    // They were just told what's in the way.
                    self.taskRuns.markStopped(pending.runID)
                } else if self.taskRuns.entry(for: pending.runID)?.isRunning == true {
                    let message = "Couldn’t run “\(task.label)”: \(error.localizedDescription) Nothing was started."
                    self.taskControllers[pending.id]?.feedPipeOutput(Data(message.utf8))
                    self.receiveTaskEvent(.output(.stderr, Data(message.utf8)), runID: pending.runID)
                    self.receiveTaskEvent(.finished(.failedToLaunch(message)), runID: pending.runID)
                }
            }
        }
    }

    /// The entry a remote run of `task` goes to: `reusing` or the task's own while it isn't
    /// running (or only starting), nil for a new one.
    private func remoteRunEntry(for task: TaskDefinition, reusing id: SmartEntry.ID?) -> SmartEntry.ID? {
        let isFree = { [self] (id: SmartEntry.ID) in taskRuns.run(id)?.isRunning != true || startingRemoteRuns[id] != nil }
        if let id, isFree(id) { return id }
        let configuredID = SmartEntry.configuredTaskID(label: task.label)
        guard task.source == .workspace, tasksCatalog.workspace.tasks.contains(where: { $0.label == task.label }),
              taskRuns.run(configuredID)?.isRunning != true else { return nil }
        return configuredID
    }

    /// Shows a remote build's pane or popup right away; `attachRemoteTask` takes it over once the
    /// host has started the task.
    private func showStartingRemoteRun(_ task: TaskDefinition, resolved: ResolvedTaskLaunch, host: ExecutionHostProfile, worktree: ChosenWorktree?,
                                       reusingEntryID: SmartEntry.ID?, preserveHidden: Bool) -> TaskRun {
        let runID = ProcessRunID()
        let taskHost = TaskHost.remote(id: host.id, name: host.name)
        let targetID = remoteRunEntry(for: task, reusing: reusingEntryID)
        if let targetID {
            if !preserveHidden { sidebarClose.unhide(targetID) }
            if let previous = taskRuns.run(targetID)?.runID { removeRemoteTaskRecord(previous) }
            closeTaskController(targetID)
        }
        let run = targetID.flatMap {
            taskRuns.prepareRerun($0, runID: runID, host: taskHost, worktree: worktree, task: task,
                                  resolvedCommand: resolved.displayCommand, workingDirectory: resolved.workingDirectory)
        } ?? taskRuns.add(id: targetID, runID: runID, host: taskHost, worktree: worktree, task: task,
                          resolvedCommand: resolved.displayCommand, workingDirectory: resolved.workingDirectory)
        problems.resetRun(run.id)
        taskLaunches[run.id] = resolved
        taskOutputs[runID] = TaskRunOutput(runID: runID, entryID: run.id, taskLabel: run.title,
                                           workingDirectory: resolved.workingDirectory, workspaceRoot: mainFolder)
        let controller = TerminalController(id: run.id, title: run.title)
        observeChatSelection(controller)
        taskControllers[run.id] = controller
        startingRemoteRuns[run.id] = host.id
        showTaskRun(run.id, unhide: !preserveHidden)
        return run
    }

    private func saveRemoteTaskRecord(_ record: HostTaskRecord) {
        guard let mainFolder else { return }
        let url = HostTaskStore.url(in: AppSupport.folder())
        var store = HostTaskStore.load(from: url)
        store.add(record, for: FileNode.canonical(mainFolder).path)
        try? store.save(to: url)
    }

    private func removeRemoteTaskRecord(_ runID: ProcessRunID) {
        guard let mainFolder else { return }
        let url = HostTaskStore.url(in: AppSupport.folder())
        var store = HostTaskStore.load(from: url)
        store.remove(runID, for: FileNode.canonical(mainFolder).path)
        try? store.save(to: url)
    }

    /// Reattaches persisted remote task runs for this workspace after relaunch so in-flight or
    /// recently finished host builds recover their output and diagnostics.
    func restoreRemoteTasks(main: URL) {
        let key = FileNode.canonical(main).path
        let records = HostTaskStore.load(from: HostTaskStore.url(in: AppSupport.folder())).records(for: key)
        guard !records.isEmpty else { return }
        // `git` loads later, and the saved layout needs these entries now. Paths are relative to the repository.
        var repoRoot = FileNode.canonical(main)
        while repoRoot.path != "/", !FileManager.default.fileExists(atPath: repoRoot.path + "/.git") {
            repoRoot.deleteLastPathComponent()
        }
        if repoRoot.path == "/" { repoRoot = main }
        for record in records where taskRuns.entry(for: record.run.id) == nil {
            let task = tasksCatalog.task(labeled: record.label)
                ?? TaskDefinition(label: record.label, command: record.command, cwd: record.relativeCWD, source: .workspace)
            let cwdURL = record.relativeCWD.map { repoRoot.appending(path: $0, directoryHint: .isDirectory) } ?? repoRoot
            let launch = TerminalLaunch.command(record.command, environment: [:], workingDirectory: cwdURL)
            let resolved = ResolvedTaskLaunch(launch: launch, displayCommand: record.command,
                                              workingDirectory: cwdURL, environmentAdditions: [:],
                                              usesShell: task.shell, executable: nil)
            attachRemoteTask(record, task: task, resolved: resolved, repoRoot: repoRoot, initial: nil,
                             reusingEntryID: nil, preserveHidden: true, revealsPane: false)
        }
    }

    /// Attaches a `RemoteTask` to a build smart entry in this window, mapping remote paths back to
    /// the local workspace and checking diagnostics against the baseline revision.
    func attachRemoteTask(_ record: HostTaskRecord, task: TaskDefinition, resolved: ResolvedTaskLaunch, repoRoot: URL,
                          initial: HostConnection? = nil, reusingEntryID: SmartEntry.ID? = nil,
                          preserveHidden: Bool = false, revealsPane: Bool = true) {
        let host = TaskHost.remote(id: record.hostID, name: record.hostName)
        let runID = record.run.id
        let targetID = remoteRunEntry(for: task, reusing: reusingEntryID)
        // Keep the keyboard where it is when the new output view replaces the starting one.
        let hadFocus = targetID.flatMap { taskControllers[$0]?.view }.map { window?.firstResponder === $0 } ?? false

        let run: TaskRun
        if let targetID {
            if !preserveHidden { sidebarClose.unhide(targetID) }
            if let previousRunID = taskRuns.run(targetID)?.runID, previousRunID != runID {
                removeRemoteTaskRecord(previousRunID)
            }
            closeTaskController(targetID)
            problems.resetRun(targetID)
            if let updated = taskRuns.prepareRerun(
                targetID, runID: runID, host: host, worktree: record.worktree, task: task,
                resolvedCommand: record.command, workingDirectory: resolved.workingDirectory,
                baselineSnapshot: record.baselineSnapshot, hostFiles: record.hostFiles
            ) {
                run = updated
            } else {
                run = taskRuns.add(
                    id: targetID, runID: runID, host: host, worktree: record.worktree, task: task,
                    resolvedCommand: record.command, workingDirectory: resolved.workingDirectory,
                    baselineSnapshot: record.baselineSnapshot, hostFiles: record.hostFiles
                )
            }
        } else {
            run = taskRuns.add(
                runID: runID, host: host, worktree: record.worktree, task: task,
                resolvedCommand: record.command, workingDirectory: resolved.workingDirectory,
                baselineSnapshot: record.baselineSnapshot, hostFiles: record.hostFiles
            )
            problems.resetRun(run.id)
        }

        taskLaunches[run.id] = resolved
        let mapping = OutputPathMapping(remoteRoot: record.worktreePath, localRoot: repoRoot)
        let controller = TerminalController(id: run.id, title: run.title)
        observeChatSelection(controller)
        taskOutputs[runID] = TaskRunOutput(runID: runID, entryID: run.id, taskLabel: run.title,
                                           workingDirectory: resolved.workingDirectory, workspaceRoot: mainFolder,
                                           pathMapping: mapping)
        controller.configureLinks(workingDirectory: resolved.workingDirectory, pathMapping: mapping, singleClick: true)
        controller.onOpenLink = { [weak self] link in
            self?.openOutputLink(link, fromRunID: run.id)
        }
        controller.view.optionAsMetaKey = settings.bool(for: .terminalOptionAsMeta)
        taskControllers[run.id] = controller

        let remote = ExecutionHostsModel.shared.remoteTask(record, initial: initial)
        remoteTasks[run.id] = remote
        remoteTaskStates[run.id] = remote.state
        remote.onStateChange = { [weak self, weak remote] in
            guard let self, let remote else { return }
            self.remoteTaskStates[run.id] = remote.state
            self.remoteTaskNotices[run.id] = remote.notice
            if case .lost(let reason) = remote.state {
                self.receiveTaskEvent(.output(.stderr, Data("\n\(reason)\n".utf8)), runID: runID)
                self.receiveTaskEvent(.finished(.failedToLaunch(reason)), runID: runID)
            }
        }
        remote.onEvent = { [weak self] event in
            guard let self else { return }
            switch event {
            case .output(_, let data), .pty(let data):
                self.taskControllers[run.id]?.feedPipeOutput(data)
            case .agent, .finished: break
            }
            self.receiveTaskEvent(event, runID: runID)
            if case .finished = event { self.noteHostWorkEnded(on: record.hostID, in: record.worktree) }
        }
        remote.attach()
        if revealsPane { showTaskRun(run.id, unhide: !preserveHidden) } else if hadFocus { focusTaskTerminal(run.id) }
    }

    /// Checks whether a local file has changed since `run.baselineSnapshot` (checking open unsaved
    /// buffers first, then disk) so diagnostics against changed revisions are flagged.
    /// Files the host had its own version of count too.
    func isFileStale(_ fileURL: URL, against snapshot: CommitID, hostFiles: Set<String>) async -> Bool {
        let root: URL
        if let gitRoot = git?.root {
            root = gitRoot
        } else if let mainFolder {
            var candidate = FileNode.canonical(mainFolder)
            while candidate.path != "/", !FileManager.default.fileExists(atPath: candidate.path + "/.git") {
                candidate.deleteLastPathComponent()
            }
            guard candidate.path != "/" else { return false }
            root = candidate
        } else {
            return false
        }
        let rootPath = FileNode.canonical(root).path + "/"
        let canonical = FileNode.canonical(fileURL)
        guard canonical.path.hasPrefix(rootPath) else { return false }
        let relative = String(canonical.path.dropFirst(rootPath.count))
        if hostFiles.contains(relative) { return true }
        let currentData: Data?
        if let buffer = unsavedBuffers.first(where: { FileNode.canonical($0.url) == canonical }),
           let encoded = try? TextFile.encode(buffer.storage.string, format: buffer.format) {
            currentData = encoded
        } else {
            currentData = try? Data(contentsOf: canonical)
        }
        guard let currentData else { return true }
        let baselineData = try? await GitSnapshot.runner.data(["cat-file", "blob", "\(snapshot.value):\(relative)"], in: root.path)
        guard let baselineData else { return true }
        return currentData != baselineData
    }

    func refreshStaleProblems(for entryID: SmartEntry.ID) {
        guard let run = taskRuns.run(entryID) else { return }
        let files = Set(problems.problems(for: entryID).map(\.fileURL))
        guard !files.isEmpty else { return }
        guard let snapshot = run.baselineSnapshot else { return }
        Task { [weak self] in
            guard let self else { return }
            var stale: Set<URL> = []
            for file in files {
                if await self.isFileStale(file, against: snapshot, hostFiles: run.hostFiles) { stale.insert(file) }
            }
            self.problems.updateStaleFiles(stale, for: entryID)
        }
    }

    /// Opens a diagnostic from Problems or the task bar, warning first when the local file has
    /// changed since the build's baseline so a stale line is
    /// never applied silently.
    func openTaskProblem(_ problem: TaskProblem, showsProblems: Bool = true, placement: LinkPlacement = .forClick) {
        if openWorktreeProblem(problem.fileURL, line: problem.line, in: problem.taskRunID) { return }
        guard let run = taskRuns.run(problem.taskRunID) else {
            openProblemLocation(problem.fileURL, line: problem.line, column: problem.column,
                                showsProblems: showsProblems, placement: placement)
            return
        }
        guard let snapshot = run.baselineSnapshot else {
            openProblemLocation(problem.fileURL, line: problem.line, column: problem.column,
                                showsProblems: showsProblems, placement: placement)
            return
        }
        Task { [weak self] in
            guard let self else { return }
            let stale = await self.isFileStale(problem.fileURL, against: snapshot, hostFiles: run.hostFiles)
            self.problems.setStale(stale, forFile: problem.fileURL, in: problem.taskRunID)
            if stale {
                self.confirmOpenStaleDiagnostic(fileURL: problem.fileURL, displayPath: problem.displayPath,
                                                line: problem.line, column: problem.column, taskLabel: problem.taskLabel,
                                                showsProblems: showsProblems, placement: placement)
            } else {
                self.openProblemLocation(problem.fileURL, line: problem.line, column: problem.column,
                                         showsProblems: showsProblems, placement: placement)
            }
        }
    }

    /// A run in a worktree names files there, which aren't the ones here.
    private func openWorktreeProblem(_ url: URL, line: Int, in entryID: SmartEntry.ID) -> Bool {
        guard let run = taskRuns.run(entryID), let worktree = run.worktree, let root = git?.root,
              let path = FileNode.relativePath(of: FileNode.canonical(url), from: FileNode.canonical(root)) else { return false }
        openWorktreeFile(path, line: line, in: worktree, on: run.host.hostID)
        return true
    }

    private func openOutputLink(_ link: DetectedOutputLink, fromRunID entryID: SmartEntry.ID) {
        if openWorktreeProblem(link.fileURL, line: link.line, in: entryID) { return }
        guard let run = taskRuns.run(entryID) else {
            openProblemLocation(link.fileURL, line: link.line, column: link.column, showsProblems: true)
            return
        }
        guard let snapshot = run.baselineSnapshot else {
            openProblemLocation(link.fileURL, line: link.line, column: link.column, showsProblems: true)
            return
        }
        Task { [weak self] in
            guard let self else { return }
            let stale = await self.isFileStale(link.fileURL, against: snapshot, hostFiles: run.hostFiles)
            self.problems.setStale(stale, forFile: link.fileURL, in: entryID)
            if stale {
                let display = WindowProblems.displayPath(for: link.fileURL, workspaceRoot: self.mainFolder)
                self.confirmOpenStaleDiagnostic(fileURL: link.fileURL, displayPath: display,
                                                line: link.line, column: link.column, taskLabel: run.title,
                                                showsProblems: true, placement: .automatic)
            } else {
                self.openProblemLocation(link.fileURL, line: link.line, column: link.column, showsProblems: true)
            }
        }
    }

    private func confirmOpenStaleDiagnostic(fileURL: URL, displayPath: String, line: Int, column: Int?,
                                            taskLabel: String, showsProblems: Bool, placement: LinkPlacement) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "File Changed Since Build Ran"
        alert.informativeText = "\(displayPath) has changed since “\(taskLabel)” started, or was different on the host. Line \(line) may have shifted."
        alert.addButton(withTitle: "Open at Line \(line)")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        let openIt = { [weak self] in
            self?.openProblemLocation(fileURL, line: line, column: column, showsProblems: showsProblems, placement: placement)
        }
        if let window {
            alert.beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { openIt() } }
        } else if alert.runModal() == .alertFirstButtonReturn {
            openIt()
        }
    }

    private func startTaskController(for run: TaskRun, resolved: ResolvedTaskLaunch) {
        let id = run.id
        let runID = run.runID
        let controller = TerminalController(id: id, title: run.title)
        observeChatSelection(controller)
        taskOutputs[runID] = TaskRunOutput(runID: runID, entryID: id, taskLabel: run.title,
                                           workingDirectory: resolved.workingDirectory, workspaceRoot: mainFolder)

        controller.configureLinks(workingDirectory: resolved.workingDirectory, singleClick: true)
        controller.onOpenLink = { [weak self] link in
            self?.openProblemLocation(link.fileURL, line: link.line, column: link.column, showsProblems: true)
        }
        taskControllers[id] = controller
        controller.view.optionAsMetaKey = settings.bool(for: .terminalOptionAsMeta)
        let folder = run.workingDirectory
        do {
            guard let workspace = localWorkspace else { throw LocalWorkspaceError.wrongWorkspace }
            // Runs in one folder share a worktree; output and diagnostics stay bound to each run's ID.
            let tree = directWorktrees[folder] ?? Worktree(workspace: workspace.id, host: Self.localHost)
            directWorktrees[folder] = tree
            controller.direct.window = self
            try execution.start(id: runID, in: tree, kind: .task) { [weak self] event in
                self?.receiveTaskEvent(event, runID: runID)
            } launch: { _, emit in
                controller.onDataReceived = { emit(.pty(Data($0))) }
                controller.exited = { emit(.finished(.exited($0))) }
                controller.start(resolved.launch, pollsForeground: false)
                return { [weak controller] in controller?.stop() }
            }
        } catch {
            let message = String(describing: error)
            receiveTaskEvent(.output(.stderr, Data(message.utf8)), runID: runID)
            receiveTaskEvent(.finished(.failedToLaunch(message)), runID: runID)
        }
    }

    /// One event from a task run. Ignored unless `runID` is still its entry's current run.
    private func receiveTaskEvent(_ event: ExecutionEvent, runID: ProcessRunID) {
        guard let run = taskRuns.entry(for: runID), var output = taskOutputs[runID] else { return }
        let found = output.receive(event)
        taskOutputs[runID] = output
        if !found.isEmpty {
            sidebarActivity.record(run.id)
            sidebarActivity.record(SmartEntry.problemsID)
            if sidebarClose.hidden.contains(SmartEntry.problemsID) { sidebarClose.unhide(SmartEntry.problemsID) }
            problems.append(found, for: run.id, taskLabel: run.title)
            taskRuns.setProblemCount(problems.problems(for: run.id).count, for: runID)
            refreshStaleProblems(for: run.id)
        }
        if case .finished(let outcome) = event {
            taskRuns.finish(runID, outcome: outcome)
            refreshStaleProblems(for: run.id)
        }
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
        afterTaskStopForClose(entry.id) { window in
            if SmartEntry.isConfiguredTaskID(entry.id) {
                window.resetConfiguredTask(entry.id)
                window.close(entry)
            } else {
                window.closeTaskRun(entry.id)
            }
        }
    }

    /// Stops a configured task and clears its output and problems; its entry stays, ready to run.
    func resetConfiguredTask(_ id: SmartEntry.ID) {
        if let runID = taskRuns.run(id)?.runID { removeRemoteTaskRecord(runID) }
        closeTaskController(id)
        taskLaunches.removeValue(forKey: id)
        problems.removeRun(id)
        taskRuns.remove(id)
    }

    /// Closes an ad-hoc build smart entry, terminating its process group if still running and removing its problems.
    func closeTaskRun(_ id: SmartEntry.ID) {
        if let runID = taskRuns.run(id)?.runID { removeRemoteTaskRecord(runID) }
        closeTaskController(id)
        taskLaunches.removeValue(forKey: id)
        problems.removeRun(id)
        guard taskRuns.run(id) != nil else { return }
        clearClosingRow(id)
        var area = self.area
        area.remove(id)
        taskRuns.remove(id)
        self.area = area
        syncSelection()
    }

    /// Window close / app quit: stop local tasks and remove their entries, while detaching running
    /// remote builds without deleting their `HostTaskStore` records so they survive and reattach on
    /// relaunch. Already-finished remote builds have their records cleared so a later server restart
    /// doesn't resurface them as failed.
    func closeAllTaskRuns() {
        for run in taskRuns.runs {
            if run.host != .thisMac {
                if !run.isRunning { removeRemoteTaskRecord(run.runID) }
                closeTaskController(run.id)
                taskLaunches.removeValue(forKey: run.id)
                problems.removeRun(run.id)
                taskRuns.remove(run.id)
            } else {
                closeTaskRun(run.id)
            }
        }
    }

    /// Opens a file location from task output or the Problems list as a smart entry at its
    /// remembered location, jumping to `line` (and optional `column`) and recording Back/Forward history.
    /// Opens a file link from a chat reply in Pre, at its line when it has one. Returns false
    /// for web links, which open in the default browser.
    func openChatLink(_ url: URL, in chatID: SmartEntry.ID) -> Bool {
        let session = chats.session(chatID)
        if let session, case .remote(_, let host) = session.place?.host { return openHostChatLink(url, in: session, host: host) }
        guard let link = ChatFileLink(url, root: session.flatMap(chatFolder) ?? mainFolder) else { return false }
        openFileLink(link)
        return true
    }

    func openFileLink(_ link: ChatFileLink) {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: link.fileURL.path, isDirectory: &isFolder) else {
            NSSound.beep()
            return
        }
        if isFolder.boolValue {
            openLink(folderEntry(link.fileURL))
        } else if let line = link.line {
            openProblemLocation(link.fileURL, line: line, column: link.column)
        } else {
            let url = FileNode.canonical(link.fileURL)
            let entry = SmartEntry.file(url, relativeTo: containingFolder(of: url))
            if fileModes[entry.id]?.isHostView == true { fileModes[entry.id] = nil }
            openLink(entry)
        }
    }

    /// `showsProblems` shows the task problems on that line in a popover after the jump.
    func openProblemLocation(_ url: URL, line: Int, column: Int? = nil, showsProblems: Bool = false,
                             placement: LinkPlacement = .automatic) {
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
            let gutter = targetBuffer.editorView.gutter
            gutter.problems = self.problems.all.filter { $0.fileURL == canonical }
            gutter.showProblemsWhenSettled(atLine: line)
        }
    }

    /// Clears all collected problems in this window and resets problem counts on open task runs.
    func clearProblems() {
        problems.clear()
        for run in taskRuns.runs where run.problemCount > 0 {
            taskRuns.setProblemCount(0, for: run.runID)
        }
    }

    /// Tasks › Show Problems (`⇧⌘M`, `⌥⇧⌘M` for popup): opens the Problems smart entry where
    /// Terminal entries open, or focuses it if already docked in the main area.
    func showProblems(asPopup: Bool? = nil) {
        markProblemsShown()
        sidebarClose.unhide(SmartEntry.problemsID)
        let problemsEntry = entry(id: SmartEntry.problemsID) ?? .problems(count: problemCount)
        if let asPopup {
            open(problemsEntry, asPopup: asPopup)
        } else if area.popup != nil {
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
        selectingLabel: String? = nil,
        asPopup: Bool? = nil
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

        if let asPopup {
            open(editorEntry, asPopup: asPopup)
        } else if area.popup != nil {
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
        place: RunDestinationPreference = .init(),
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

        Host: \(place.host.displayName)\(place.worktree.map { "\nBranch: \($0.branch) (worktree on \(place.host.displayName))" } ?? "")
        Directory: \(cwdDisplay)
        \(modeNote) · \(origin)

        Pre remembers your approval for this task in this project on this host until its definition or the program it runs changes.
        """
        alert.addButton(withTitle: place.title("Run"))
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
