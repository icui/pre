#if os(iOS)
import EditorCore
import Foundation
import PreCore
import PreHostClient
import PreHostUI
import PreWorkspaceUI
import SwiftUI
#if canImport(PreGit)
import PreGit
#endif

/// Starts the iPad's task runs. Each event names the run ID it was started with; the model
/// drops events for runs that are no longer an entry's current run.
@MainActor
protocol IPadTaskRunner: AnyObject {
    func start(_ request: IPadTaskRequest, emit: @escaping @MainActor (ProcessRunID, ExecutionEvent) -> Void)
    func stop(_ id: ProcessRunID)
}

struct IPadTaskRequest {
    let runID: ProcessRunID
    let task: TaskDefinition
    let host: TaskHost
    let resolved: ResolvedTaskLaunch
}

/// A decision or notice about starting or closing a task.
enum IPadTaskPrompt: Identifiable {
    case approve(IPadTaskApproval)
    case includeDrafts(IPadTaskApproval, count: Int)
    case needsHost(TaskDefinition)
    case unconfirmedStop(HostTaskRecord)
    /// Closing the entry of a running task.
    case closeRunning(SmartEntry.ID, label: String)

    var id: String {
        switch self {
        case .approve(let approval): "approve:" + approval.task.label
        case .includeDrafts(let approval, _): "drafts:" + approval.task.label
        case .needsHost(let task): "host:" + task.label
        case .unconfirmedStop(let record): "stop:" + record.id.description
        case .closeRunning(let id, _): "close:" + id
        }
    }
}

struct IPadStaleDiagnosticPrompt: Identifiable {
    let id = UUID()
    let fileURL: URL
    let displayPath: String
    let line: Int
    let column: Int?
    let taskLabel: String
    let placement: LinkPlacement
}

struct IPadTaskApproval {
    let task: TaskDefinition
    let place: RunDestinationPreference
    var host: TaskHost { place.host }
    let resolved: ResolvedTaskLaunch
    let workspaceRoot: URL
    /// The entry a Rerun reuses.
    let entryID: SmartEntry.ID?
    /// Whether unsaved edits are sent (nil = ask if there are any).
    var includeDrafts: Bool?
}

/// `-PreiPadTaskFixture <path>` (simulator checks only, see docs/TEMPORARY.md): replays a
/// `TaskRunFixture` as the runs this iPad starts. Run binds the fixture's first `starts` name,
/// Rerun the next. Replay waits at a step whose run hasn't been started yet; steps of runs the
/// fixture doesn't list as started go out under IDs this iPad never started.
@MainActor
final class FixtureTaskRunner: IPadTaskRunner {
    static let hostID = UUID(uuidString: "00000000-0000-0000-0000-00000000F1C5")!

    static func requested() -> FixtureTaskRunner? {
        guard let path = UserDefaults.standard.string(forKey: "PreiPadTaskFixture"), !path.isEmpty else { return nil }
        do {
            return FixtureTaskRunner(try TaskRunFixture.load(URL(fileURLWithPath: path)))
        } catch {
            NSLog("[TaskFixture] can't read %@: %@", path, String(describing: error))
            return nil
        }
    }

    private let fixture: TaskRunFixture
    private var bound: [String: ProcessRunID] = [:]
    private var used = 0
    private var next = 0
    private var playing = false
    private var emit: (@MainActor (ProcessRunID, ExecutionEvent) -> Void)?

    init(_ fixture: TaskRunFixture) { self.fixture = fixture }

    func start(_ request: IPadTaskRequest, emit: @escaping @MainActor (ProcessRunID, ExecutionEvent) -> Void) {
        self.emit = emit
        guard used < fixture.starts.count else {
            emit(request.runID, .output(.stderr, Data("The task fixture has no more runs.\n".utf8)))
            emit(request.runID, .finished(.exited(1)))
            return
        }
        bound[fixture.starts[used]] = request.runID
        used += 1
        play()
    }

    func stop(_ id: ProcessRunID) {
        emit?(id, .finished(.cancelled))
    }

    private func play() {
        guard !playing else { return }
        playing = true
        Task { @MainActor in
            defer { playing = false }
            while next < fixture.steps.count {
                let step = fixture.steps[next]
                if fixture.starts.contains(step.run), bound[step.run] == nil { return }
                if let pause = step.pause { try? await Task.sleep(for: .seconds(pause)) }
                let id = bound[step.run] ?? fixture.runIDs[step.run]!
                if let event = TaskRunFixture.event(for: step) { emit?(id, event) }
                next += 1
                await Task.yield()
            }
        }
    }
}

/// Tasks on the iPad: the project's `.pre/tasks.json` and detected build-file tasks, approval per
/// project, host and task, runs on the selected host and their output and Problems. Uses the
/// same EditorCore model as the Mac.
extension IPadModel {
    /// Where runs go: this project's, or the fixture's stand-in.
    var taskPlace: RunDestinationPreference? {
        if let runPlace { return runPlace }
        if taskRunner is FixtureTaskRunner { return .init(host: .remote(id: FixtureTaskRunner.hostID, name: "Fixture Host")) }
        return nil
    }

    func reloadTasks() {
        guard let root = workspace?.root else {
            tasksCatalog = TasksCatalog(workspace: .empty(source: .workspace), global: .empty(source: .global), detected: [])
            return
        }
        let catalog = TasksCatalog(workspace: TasksFile.load(url: TasksFile.workspaceURL(mainFolder: root), source: .workspace),
                                   global: .empty(source: .global),
                                   detected: TaskDetector.builtIn.detect(in: root))
        if catalog != tasksCatalog { tasksCatalog = catalog }
    }

    /// Configured tasks (idle or with their run), other runs, and Problems once it has any.
    var taskSidebarEntries: [SmartEntry] {
        var result: [SmartEntry] = []
        var emitted = Set<SmartEntry.ID>()
        if workspace != nil, tasksCatalog.workspace.tasks.isEmpty {
            result.append(.configureBuild(hasError: tasksCatalog.workspace.isMalformed))
        }
        for task in tasksCatalog.workspace.tasks {
            let id = SmartEntry.configuredTaskID(label: task.label)
            emitted.insert(id)
            result.append(taskRuns.run(id)?.entry ?? .configuredTask(task))
        }
        for run in taskRuns.runs where !emitted.contains(run.id) { result.append(run.entry) }
        if !problems.isEmpty || area.shownEntries.contains(SmartEntry.problemsID) {
            result.append(.problems(count: problems.totalCount))
        }
        return result
    }

    func taskEntry(id: SmartEntry.ID) -> SmartEntry? {
        if let run = taskRuns.run(id) { return run.entry }
        if let label = SmartEntry.configuredTaskLabel(from: id),
           let task = tasksCatalog.workspace.tasks.first(where: { $0.label == label }) {
            return .configuredTask(task)
        }
        if id == SmartEntry.problemsID { return .problems(count: problems.totalCount) }
        return nil
    }

    func configuredTask(for id: SmartEntry.ID) -> TaskDefinition? {
        SmartEntry.configuredTaskLabel(from: id).flatMap { label in tasksCatalog.workspace.tasks.first { $0.label == label } }
    }

    /// The Run or Stop button on a workspace task's sidebar row. A finished task reruns on the host it ran on.
    func stopOrRunConfiguredTask(_ id: SmartEntry.ID) {
        if let run = taskRuns.run(id) {
            if run.isRunning { stopTask(id) } else { rerunTask(id) }
        } else if let task = configuredTask(for: id) {
            runTask(task)
        }
    }

    var toolbarTask: TaskDefinition? {
        let tasks = tasksCatalog.workspaceAndDetected
        return tasks.first { $0.label == selectedTaskLabel } ?? tasks.first
    }

    func editWorkspaceTasks() {
        if let entry = workspaceTasksEntry() { openFromView(entry) }
    }

    /// `.pre/tasks.json`, created from an example when there is none.
    func workspaceTasksEntry() -> SmartEntry? {
        guard let root = workspace?.root else { return nil }
        let url = TasksFile.workspaceURL(mainFolder: root)
        do {
            try TasksFile.ensureExists(at: url, createPreFolder: root)
            reloadTasks()
            return entry(for: url, isDirectory: false)
        } catch {
            message = "Couldn’t open workspace tasks: \(error.localizedDescription)"
            return nil
        }
    }

    /// Resolves the task here (the host finds the program), then asks for approval when this
    /// project, host and task haven't been approved yet. Runs on this project's host unless `place` is given.
    func runTask(_ task: TaskDefinition, on place: RunDestinationPreference? = nil, reusing entryID: SmartEntry.ID? = nil) {
        guard let root = workspace?.root else { return }
        if tasksCatalog.workspaceAndDetected.contains(where: { $0.label == task.label }) {
            selectedTaskLabel = task.label
        }
        guard let place = place ?? taskPlace else {
            taskPrompt = .needsHost(task)
            return
        }
        if let problem = runProblem(place) {
            message = "Couldn’t run “\(task.label)”: \(problem)"
            return
        }
        let resolved: ResolvedTaskLaunch
        do {
            resolved = try TaskResolver.resolve(task, variables: taskVariables(root: root),
                                                environment: [:], resolvesExecutable: false)
        } catch {
            message = "Couldn’t run “\(task.label)”: \(error.localizedDescription)"
            return
        }
        let approval = IPadTaskApproval(task: task, place: place, resolved: resolved, workspaceRoot: root,
                                        entryID: entryID)
        if taskTrust.isTrusted(task, executable: nil, host: place.host, workspaceRoot: root) {
            launch(approval)
        } else {
            taskPrompt = .approve(approval)
        }
    }

    /// Choose Host in the prompt for a task run with none: this project uses it from now on.
    func runTask(_ task: TaskDefinition, choosing host: ExecutionHostProfile) {
        chooseRunHost(host.id)
        Task {
            // The prompt this came from is still closing, and would take the next one with it.
            try? await Task.sleep(for: .milliseconds(600))
            if isConnected { runTask(task) }
        }
    }

    /// The workspace root and the active file with its cursor line, column and selected text.
    func taskVariables(root: URL) -> TaskVariables {
        guard let url = activeURL, let text = buffers[url]?.text else { return TaskVariables(workspaceRoot: root, file: activeURL) }
        let string = text as NSString
        guard let range = editorSelections[url], NSMaxRange(range) <= string.length else {
            return TaskVariables(workspaceRoot: root, file: url)
        }
        let position = LineIndex(string).lineAndColumn(at: range.location)
        return TaskVariables(workspaceRoot: root, file: url, line: position.line, column: position.column,
                             selection: range.length > 0 ? string.substring(with: range) : nil)
    }

    func noteSelection(_ selection: TextSelection?, in url: URL) {
        guard let text = buffers[url]?.text else { return }
        if case .selection(let range)? = selection?.indices {
            editorSelections[url] = NSRange(range, in: text)
        } else {
            editorSelections[url] = nil
        }
    }

    func approve(_ approval: IPadTaskApproval) {
        taskTrust.trust(approval.task, executable: nil, host: approval.host, workspaceRoot: approval.workspaceRoot)
        do { try taskTrust.save(to: TaskTrustStore.defaultURL()) } catch {
            message = "Couldn’t save the task approval: \(error.localizedDescription)"
        }
        launch(approval)
    }

    func confirmDrafts(_ approval: IPadTaskApproval, include: Bool) {
        var updated = approval
        updated.includeDrafts = include
        launch(updated)
    }

    private func launch(_ approval: IPadTaskApproval) {
        if let runner = taskRunner {
            launchWithFixtureRunner(approval, runner: runner)
            return
        }
        launchRemotely(approval)
    }

    private func launchWithFixtureRunner(_ approval: IPadTaskApproval, runner: IPadTaskRunner) {
        let task = approval.task, resolved = approval.resolved
        let runID = ProcessRunID()
        var run: TaskRun?
        let configuredID = SmartEntry.configuredTaskID(label: task.label)
        let reuse = approval.entryID ?? (task.source == .workspace && configuredTask(for: configuredID) != nil ? configuredID : nil)
        if let reuse, let existing = taskRuns.run(reuse), !existing.isRunning {
            taskOutputs[existing.runID] = nil
            problems.resetRun(reuse)
            run = taskRuns.prepareRerun(reuse, runID: runID, host: approval.host, task: task,
                                        resolvedCommand: resolved.displayCommand, workingDirectory: resolved.workingDirectory)
        } else if let reuse, taskRuns.run(reuse) == nil, SmartEntry.isConfiguredTaskID(reuse) {
            run = taskRuns.add(id: reuse, runID: runID, host: approval.host, task: task,
                               resolvedCommand: resolved.displayCommand, workingDirectory: resolved.workingDirectory)
        }
        let started = run ?? taskRuns.add(runID: runID, host: approval.host, task: task,
                                          resolvedCommand: resolved.displayCommand, workingDirectory: resolved.workingDirectory)
        problems.resetRun(started.id)
        taskOutputs[runID] = TaskRunOutput(runID: runID, entryID: started.id, taskLabel: started.title,
                                           workingDirectory: resolved.workingDirectory, workspaceRoot: approval.workspaceRoot)
        if area.popup?.entry != started.id, area.layout.pane(containing: started.id) == nil { openFromView(started.entry, replacingSameKind: true, unhide: false) }
        runner.start(IPadTaskRequest(runID: runID, task: task, host: approval.host, resolved: resolved)) { [weak self] id, event in
            self?.receiveTaskEvent(event, runID: id)
        }
    }

    private func launchRemotely(_ approval: IPadTaskApproval) {
        #if canImport(PreGit)
        guard case .remote(let hostID, _) = approval.host,
              let hostsModel = hosts, let hostSync,
              let profile = hostsModel.list.hosts.first(where: { $0.id == hostID }) else {
            message = "\(approval.host.displayName) is no longer in Settings › Hosts. To run “\(approval.task.label)” on another host, choose the host with the location button, then the task in ⋯ › Tasks."
            return
        }
        let workspaceRoot = approval.workspaceRoot
        let variables = taskVariables(root: workspaceRoot)
        guard let project = workspace?.id else { return }
        let rerunID = approval.entryID
        if let rerunID {
            guard startingRemoteReruns.insert(rerunID).inserted else { return }
        }
        Task { [weak self] in
            guard let self else { return }
            defer { if let rerunID { self.startingRemoteReruns.remove(rerunID) } }
            var connection: HostConnection?
            var pending: TaskRun?
            do {
                let repoRoot = try? await Task.detached { try EmbeddedGitTransfer.repositoryRoot(workspaceRoot) }.value
                guard self.isConnected else { return }
                let unsaved = approval.includeDrafts == false || approval.place.worktree != nil ? [:] : self.unsavedDrafts(in: repoRoot ?? workspaceRoot)
                if approval.includeDrafts == nil, !unsaved.isEmpty {
                    self.taskPrompt = .includeDrafts(approval, count: unsaved.count)
                    return
                }
                let run = self.showStartingRemoteRun(approval, on: profile)
                pending = run
                // From here the entry itself says it's running.
                if let rerunID { self.startingRemoteReruns.remove(rerunID) }
                let ready = try await hostSync.ready(for: workspaceRoot, on: profile, worktree: approval.place.worktree,
                                                     purpose: .task(approval.task.label), drafts: unsaved,
                                                     isWanted: { [weak self] in self?.taskRuns.entry(for: run.runID)?.isRunning == true })
                let open = ready.connection
                connection = open
                if self.git == nil { self.refreshGit() }
                // Stopped or closed meanwhile.
                guard self.isConnected, self.taskRuns.entry(for: run.runID)?.isRunning == true else { return open.close() }

                let spec = try TaskResolver.remoteSpec(approval.task, variables: variables,
                                                       repositoryRoot: ready.root, remoteWorktreePath: ready.path)
                let record = try await RemoteTask.start(
                    in: ready.worktree, chosen: approval.place.worktree, path: ready.path, spec: spec, command: approval.resolved.displayCommand,
                    host: profile, baselineSnapshot: ready.baseline?.snapshot, hostFiles: ready.hostFiles, over: open
                )
                if self.isConnected, self.taskRuns.entry(for: run.runID)?.isRunning != true {
                    return await open.abandon(record.run.id)
                }
                self.saveRemoteTaskRecord(record, for: project)
                // It keeps running on the host and reattaches when its project opens again.
                guard self.isConnected else { open.close(); return }
                self.attachRemoteTask(record, task: approval.task, resolved: approval.resolved,
                                      repoRoot: ready.root, workspaceRoot: workspaceRoot,
                                      reusingEntryID: run.id, initial: open, opensPane: false)
                // It runs in the folder as it was.
                if ready.baseline == nil, let entry = self.taskRuns.entry(for: record.run.id) { self.remoteTasks[entry.id]?.notice = ready.notice }
            } catch {
                connection?.close()
                let message = "Couldn’t run “\(approval.task.label)”: \(error.localizedDescription)"
                guard let pending else { self.message = message; return }
                // Closed, or stopped and run again.
                guard self.taskRuns.entry(for: pending.runID) != nil else { return }
                self.startingRemoteRuns[pending.id] = nil
                if HostSync.isDeclined(error) {
                    // They were just told what's in the way.
                    self.taskRuns.markStopped(pending.runID)
                } else if self.taskRuns.entry(for: pending.runID)?.isRunning == true {
                    self.receiveTaskEvent(.output(.stderr, Data(message.utf8)), runID: pending.runID)
                    self.receiveTaskEvent(.finished(.failedToLaunch(message)), runID: pending.runID)
                }
            }
        }
        #else
        message = "Embedded Git isn’t available in this build."
        #endif
    }

    /// Shows a remote build's pane or popup right away; `attachRemoteTask` takes it over once the
    /// host has started the task.
    private func showStartingRemoteRun(_ approval: IPadTaskApproval, on host: ExecutionHostProfile) -> TaskRun {
        let task = approval.task, resolved = approval.resolved
        let runID = ProcessRunID()
        let taskHost = TaskHost.remote(id: host.id, name: host.name)
        let configuredID = SmartEntry.configuredTaskID(label: task.label)
        var target = approval.entryID ?? (task.source == .workspace && configuredTask(for: configuredID) != nil ? configuredID : nil)
        if let id = target {
            if let existing = taskRuns.run(id) {
                if existing.isRunning { target = nil } else {
                    removeRemoteTaskRecord(existing.runID)
                    remoteTasks.removeValue(forKey: id)?.detach()
                    remoteTaskStates[id] = nil
                    remoteTaskNotices[id] = nil
                    taskOutputs[existing.runID] = nil
                }
            } else if !SmartEntry.isConfiguredTaskID(id) { target = nil }
        }
        let run = target.flatMap {
            taskRuns.prepareRerun($0, runID: runID, host: taskHost, worktree: approval.place.worktree, task: task,
                                  resolvedCommand: resolved.displayCommand, workingDirectory: resolved.workingDirectory)
        } ?? taskRuns.add(id: target, runID: runID, host: taskHost, worktree: approval.place.worktree, task: task,
                          resolvedCommand: resolved.displayCommand, workingDirectory: resolved.workingDirectory)
        problems.resetRun(run.id)
        taskOutputs[runID] = TaskRunOutput(runID: runID, entryID: run.id, taskLabel: run.title,
                                           workingDirectory: resolved.workingDirectory, workspaceRoot: approval.workspaceRoot)
        startingRemoteRuns[run.id] = host.id
        if area.popup?.entry != run.id, area.layout.pane(containing: run.id) == nil { openFromView(run.entry, replacingSameKind: true, unhide: false) }
        return run
    }

    private static let hostTasksURL = HostTaskStore.url(in: .applicationSupportDirectory)

    private func saveRemoteTaskRecord(_ record: HostTaskRecord, for project: Identity<Workspace>) {
        var store = HostTaskStore.load(from: Self.hostTasksURL)
        store.add(record, for: project.value.uuidString)
        try? store.save(to: Self.hostTasksURL)
    }

    func removeRemoteTaskRecord(_ runID: ProcessRunID) {
        guard let project = workspace?.id else { return }
        var store = HostTaskStore.load(from: Self.hostTasksURL)
        store.remove(runID, for: project.value.uuidString)
        try? store.save(to: Self.hostTasksURL)
    }

    /// Reattaches persisted remote task runs for `project` after relaunch so in-flight or recently
    /// finished host builds recover their output and diagnostics.
    func restoreRemoteTasks(_ project: Identity<Workspace>) {
        guard let root = workspace?.root else { return }
        let records = HostTaskStore.load(from: Self.hostTasksURL).records(for: project.value.uuidString)
        for record in records where taskRuns.entry(for: record.run.id) == nil {
            let task = tasksCatalog.task(labeled: record.label)
                ?? TaskDefinition(label: record.label, command: record.command, cwd: record.relativeCWD, source: .workspace)
            let cwdURL = record.relativeCWD.map { root.appending(path: $0, directoryHint: .isDirectory) } ?? root
            let launch = TerminalLaunch.command(record.command, environment: [:], workingDirectory: cwdURL)
            let resolved = ResolvedTaskLaunch(launch: launch, displayCommand: record.command,
                                              workingDirectory: cwdURL, environmentAdditions: [:],
                                              usesShell: task.shell, executable: nil)
            attachRemoteTask(record, task: task, resolved: resolved, repoRoot: root,
                             workspaceRoot: root, reusingEntryID: nil, initial: nil, opensPane: false)
        }
    }

    func attachRemoteTask(_ record: HostTaskRecord, task: TaskDefinition, resolved: ResolvedTaskLaunch,
                          repoRoot: URL, workspaceRoot: URL, reusingEntryID: SmartEntry.ID?,
                          initial: HostConnection? = nil, opensPane: Bool = true) {
        guard let hostsModel = hosts else { return }
        let host = TaskHost.remote(id: record.hostID, name: record.hostName)
        let runID = record.run.id
        let configuredID = SmartEntry.configuredTaskID(label: task.label)
        let reuse = reusingEntryID ?? (task.source == .workspace && configuredTask(for: configuredID) != nil ? configuredID : nil)

        var run: TaskRun?
        if let reuse, let existing = taskRuns.run(reuse), !existing.isRunning || startingRemoteRuns[reuse] != nil {
            startingRemoteRuns[reuse] = nil
            if existing.runID != runID { removeRemoteTaskRecord(existing.runID) }
            remoteTasks.removeValue(forKey: reuse)?.detach()
            taskOutputs[existing.runID] = nil
            problems.resetRun(reuse)
            run = taskRuns.prepareRerun(
                reuse, runID: runID, host: host, worktree: record.worktree, task: task,
                resolvedCommand: record.command, workingDirectory: resolved.workingDirectory,
                baselineSnapshot: record.baselineSnapshot, hostFiles: record.hostFiles
            )
        } else if let reuse, taskRuns.run(reuse) == nil, SmartEntry.isConfiguredTaskID(reuse) {
            run = taskRuns.add(
                id: reuse, runID: runID, host: host, worktree: record.worktree, task: task,
                resolvedCommand: record.command, workingDirectory: resolved.workingDirectory,
                baselineSnapshot: record.baselineSnapshot, hostFiles: record.hostFiles
            )
        }
        let started = run ?? taskRuns.add(
            runID: runID, host: host, worktree: record.worktree, task: task,
            resolvedCommand: record.command, workingDirectory: resolved.workingDirectory,
            baselineSnapshot: record.baselineSnapshot, hostFiles: record.hostFiles
        )
        problems.resetRun(started.id)
        let mapping = OutputPathMapping(remoteRoot: record.worktreePath, localRoot: repoRoot)
        taskOutputs[runID] = TaskRunOutput(runID: runID, entryID: started.id, taskLabel: started.title,
                                           workingDirectory: resolved.workingDirectory, workspaceRoot: workspaceRoot,
                                           pathMapping: mapping)
        if opensPane, area.popup?.entry != started.id, area.layout.pane(containing: started.id) == nil { openFromView(started.entry, replacingSameKind: true, unhide: false) }

        let remote = hostsModel.remoteTask(record, initial: initial)
        remoteTasks[started.id] = remote
        remoteTaskStates[started.id] = remote.state
        remote.onStateChange = { [weak self, weak remote] in
            guard let self, let remote else { return }
            self.remoteTaskStates[started.id] = remote.state
            self.remoteTaskNotices[started.id] = remote.notice
            if case .lost(let reason) = remote.state {
                self.receiveTaskEvent(.output(.stderr, Data("\n\(reason)\n".utf8)), runID: runID)
                self.receiveTaskEvent(.finished(.failedToLaunch(reason)), runID: runID)
            }
        }
        remote.onEvent = { [weak self] event in
            self?.receiveTaskEvent(event, runID: runID)
            if case .finished = event { self?.noteHostWorkEnded(on: record.hostID, in: record.worktree) }
        }
        remote.attach()
    }

    func retryRemoteTask(_ id: SmartEntry.ID) {
        remoteTasks[id]?.retry()
    }

    /// One event from a run. Ignored unless `runID` is still its entry's current run.
    func receiveTaskEvent(_ event: ExecutionEvent, runID: ProcessRunID) {
        guard let run = taskRuns.entry(for: runID), var output = taskOutputs[runID] else { return }
        let found = output.receive(event)
        taskOutputs[runID] = output
        if !found.isEmpty {
            problems.append(found, for: run.id, taskLabel: run.title)
            taskRuns.setProblemCount(problems.problems(for: run.id).count, for: runID)
            refreshStaleProblems(for: run.id)
        }
        if case .finished(let outcome) = event {
            taskRuns.finish(runID, outcome: outcome)
            removeRemoteTaskRecord(runID)
            refreshStaleProblems(for: run.id)
        }
        noteTaskOutput()
    }

    func isFileStale(_ fileURL: URL, against snapshot: CommitID, hostFiles: Set<String>) async -> Bool {
        #if canImport(PreGit)
        guard let root = workspace?.root,
              let repoRoot = try? await Task.detached(operation: { try EmbeddedGitTransfer.repositoryRoot(root) }).value else {
            return false
        }
        let prefix = FileNode.canonical(repoRoot).path + "/"
        let canonical = FileNode.canonical(fileURL)
        guard canonical.path.hasPrefix(prefix) else { return false }
        let relative = String(canonical.path.dropFirst(prefix.count))
        if hostFiles.contains(relative) { return true }
        let currentData: Data?
        if let buffer = buffers[canonical] {
            currentData = Data(buffer.text.utf8)
        } else {
            currentData = try? Data(contentsOf: canonical)
        }
        guard let currentData else { return true }
        let baselineData = await Task.detached { EmbeddedGitTransfer.blob(at: relative, in: snapshot, root: repoRoot) }.value
        guard let baselineData else { return true }
        return currentData != baselineData
        #else
        return false
        #endif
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

    func openTaskProblem(_ problem: TaskProblem, placement: LinkPlacement = .automatic) {
        // A run in a worktree names files there, which aren't the ones here.
        if let run = taskRuns.run(problem.taskRunID), let worktree = run.worktree, let root = git?.root,
           let path = FileNode.relativePath(of: FileNode.canonical(problem.fileURL), from: FileNode.canonical(root)) {
            return openWorktreeFile(path, line: problem.line, in: worktree, on: run.host.hostID)
        }
        guard let run = taskRuns.run(problem.taskRunID) else {
            openProblem(problem.fileURL, line: problem.line, column: problem.column, placement: placement)
            return
        }
        guard let snapshot = run.baselineSnapshot else {
            openProblem(problem.fileURL, line: problem.line, column: problem.column, placement: placement)
            return
        }
        Task { [weak self] in
            guard let self else { return }
            let stale = await self.isFileStale(problem.fileURL, against: snapshot, hostFiles: run.hostFiles)
            self.problems.setStale(stale, forFile: problem.fileURL, in: problem.taskRunID)
            if stale {
                self.staleDiagnosticPrompt = IPadStaleDiagnosticPrompt(
                    fileURL: problem.fileURL, displayPath: problem.displayPath,
                    line: problem.line, column: problem.column, taskLabel: problem.taskLabel,
                    placement: placement
                )
            } else {
                self.openProblem(problem.fileURL, line: problem.line, column: problem.column, placement: placement)
            }
        }
    }

    func stopTask(_ id: SmartEntry.ID) {
        guard let run = taskRuns.run(id), run.isRunning else { return }
        if let remote = remoteTasks[id] {
            Task { [weak self] in
                if let error = await remote.stop() {
                    self?.remoteTaskNotices[id] = error
                    self?.message = error
                }
            }
        } else {
            startingRemoteRuns[id] = nil
            taskRuns.markStopped(run.runID)
            taskRunner?.stop(run.runID)
        }
    }

    /// Runs a finished entry again with the task's current definition, in the same entry and the same place.
    func rerunTask(_ id: SmartEntry.ID) {
        guard let run = taskRuns.run(id), !run.isRunning, !startingRemoteReruns.contains(id) else { return }
        let latest = tasksCatalog.task(labeled: run.task.label).flatMap { $0.source == run.task.source ? $0 : nil }
        runTask(latest ?? run.task, on: run.place, reusing: id)
    }

    /// A task entry leaving the sidebar: stops its run and drops its output and Problems.
    func forgetTaskRun(_ id: SmartEntry.ID) {
        guard let run = taskRuns.run(id) else { return }
        removeRemoteTaskRecord(run.runID)
        if let remote = remoteTasks.removeValue(forKey: id) {
            remote.detach()
        } else if run.isRunning {
            taskRunner?.stop(run.runID)
        }
        startingRemoteRuns[id] = nil
        remoteTaskStates[id] = nil
        remoteTaskNotices[id] = nil
        taskOutputs[run.runID] = nil
        problems.removeRun(id)
        taskRuns.remove(id)
    }

    func taskOutput(for id: SmartEntry.ID) -> TaskRunOutput? {
        taskRuns.run(id).flatMap { taskOutputs[$0.runID] }
    }

    /// Opens a reported location at its line, from task output, Problems or chat links.
    func openProblem(_ url: URL, line: Int, column: Int?, placement: LinkPlacement = .automatic) {
        previews.remove(url)
        hostModes[entry(for: url, isDirectory: false).id] = nil
        searchTarget = (url, SearchMatch(line: line, column: column ?? 1, utf16Length: 0,
                                         previewText: "", previewMatchStart: 0, previewMatchLength: 0))
        openLink(entry(for: url, isDirectory: false), placement: placement)
    }

    /// Output streams off published state; views refresh at most ten times a second.
    private func noteTaskOutput() {
        guard !taskOutputPending else { return }
        taskOutputPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self else { return }
            self.taskOutputPending = false
            self.taskOutputRevision += 1
        }
    }
}
#endif
