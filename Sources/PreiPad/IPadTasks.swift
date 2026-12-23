#if os(iOS)
import EditorCore
import Foundation
import PreCore
import PreHostClient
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
    case includeUntracked(IPadTaskApproval, files: [String])
    case needsHost(label: String)
    case unconfirmedStop(HostTaskRecord)

    var id: String {
        switch self {
        case .approve(let approval): "approve:" + approval.task.label
        case .includeDrafts(let approval, _): "drafts:" + approval.task.label
        case .includeUntracked(let approval, _): "untracked:" + approval.task.label
        case .needsHost(let label): "host:" + label
        case .unconfirmedStop(let record): "stop:" + record.id.description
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
    let inPopup: Bool
    let isLiveWorktree: Bool
    let hostName: String?
    let worktreeID: String?
}

struct IPadTaskApproval {
    let task: TaskDefinition
    let host: TaskHost
    let resolved: ResolvedTaskLaunch
    let workspaceRoot: URL
    /// The entry a Rerun reuses.
    let entryID: SmartEntry.ID?
    /// Explicit live remote worktree to build in place without cleaning or resetting (nil for clean snapshot).
    let liveWorktree: (id: String, path: String)?
    /// Whether unsaved editor drafts are included in a clean snapshot (nil = ask if any exist).
    let includeDrafts: Bool?
    /// Untracked files opted in for a clean snapshot (nil = ask if any exist).
    let includeUntracked: [String]?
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
    /// The host runs go to: the one selected in Hosts, or the fixture's stand-in.
    var taskHost: TaskHost? {
        if let profile = hosts?.selected { return .remote(id: profile.id, name: profile.name) }
        if taskRunner is FixtureTaskRunner { return .remote(id: FixtureTaskRunner.hostID, name: "Fixture Host") }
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

    /// Resolves the task here (the host finds the program), then asks for approval when this
    /// project, host and task haven't been approved yet. Runs on the selected host unless `host` is given.
    func runTask(_ task: TaskDefinition, on host: TaskHost? = nil, reusing entryID: SmartEntry.ID? = nil,
                 liveWorktree: (id: String, path: String)? = nil,
                 includeDrafts: Bool? = nil, includeUntracked: [String]? = nil) {
        guard let root = workspace?.root else { return }
        guard let host = host ?? taskHost else {
            taskPrompt = .needsHost(label: task.label)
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
        let approval = IPadTaskApproval(task: task, host: host, resolved: resolved, workspaceRoot: root,
                                        entryID: entryID, liveWorktree: liveWorktree,
                                        includeDrafts: includeDrafts, includeUntracked: includeUntracked)
        if taskTrust.isTrusted(task, executable: nil, host: host, workspaceRoot: root) {
            launch(approval)
        } else {
            taskPrompt = .approve(approval)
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
        let updated = IPadTaskApproval(
            task: approval.task, host: approval.host, resolved: approval.resolved,
            workspaceRoot: approval.workspaceRoot, entryID: approval.entryID,
            liveWorktree: approval.liveWorktree, includeDrafts: include,
            includeUntracked: approval.includeUntracked
        )
        launch(updated)
    }

    func confirmUntracked(_ approval: IPadTaskApproval, files: [String]) {
        let updated = IPadTaskApproval(
            task: approval.task, host: approval.host, resolved: approval.resolved,
            workspaceRoot: approval.workspaceRoot, entryID: approval.entryID,
            liveWorktree: approval.liveWorktree, includeDrafts: approval.includeDrafts,
            includeUntracked: files
        )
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
        if area.popup?.entry != started.id, area.layout.pane(containing: started.id) == nil { open(started.entry) }
        runner.start(IPadTaskRequest(runID: runID, task: task, host: approval.host, resolved: resolved)) { [weak self] id, event in
            self?.receiveTaskEvent(event, runID: id)
        }
    }

    private func launchRemotely(_ approval: IPadTaskApproval) {
        #if canImport(PreGit)
        guard case .remote(let hostID, _) = approval.host,
              let hostsModel = hosts,
              let profile = hostsModel.list.hosts.first(where: { $0.id == hostID }) else {
            message = "Choose an execution host in Hosts to run “\(approval.task.label)”."
            return
        }
        let workspaceRoot = approval.workspaceRoot
        let variables = taskVariables(root: workspaceRoot)
        guard let project = workspace?.id else { return }
        // Another project can open while this one is being sent.
        let switchedAway = { [weak self] in self?.workspace?.id != project }
        let notStarted = "“\(approval.task.label)” wasn’t started because another project was opened."
        let rerunID = approval.entryID
        if let rerunID {
            guard startingRemoteReruns.insert(rerunID).inserted else { return }
        }
        Task { [weak self] in
            guard let self else { return }
            defer { if let rerunID { self.startingRemoteReruns.remove(rerunID) } }
            var connection: HostConnection?
            do {
                let repoRoot = try await Task.detached { try EmbeddedGitTransfer.repositoryRoot(workspaceRoot) }.value
                guard !switchedAway() else { self.message = notStarted; return }
                var chosenDrafts: [String: Data] = [:]
                var previewForSnapshot: GitTransfer.Preview?
                var chosenUntracked: [String] = []
                if approval.liveWorktree == nil {
                    let unsaved = self.unsavedDrafts(in: repoRoot)
                    if approval.includeDrafts == nil, !unsaved.isEmpty {
                        self.taskPrompt = .includeDrafts(approval, count: unsaved.count)
                        return
                    }
                    if approval.includeDrafts == true { chosenDrafts = unsaved }
                    let draftPaths = chosenDrafts.keys.sorted()
                    let preview = try await Task.detached {
                        try EmbeddedGitTransfer.preview(workspace: workspaceRoot, drafts: draftPaths)
                    }.value
                    guard !switchedAway() else { self.message = notStarted; return }
                    if let firstProblem = preview.problems.first { throw GitSnapshot.Failure.refused(firstProblem) }
                    if let explicit = approval.includeUntracked {
                        chosenUntracked = preview.untracked.filter(Set(explicit).contains)
                    } else if !preview.untracked.isEmpty {
                        self.taskPrompt = .includeUntracked(approval, files: preview.untracked)
                        return
                    }
                    // Keep only drafts allowed by the preview (drops ignored files), and never send
                    // drafts of untracked files the person didn't opt into.
                    let allowedDrafts = Set(preview.drafts)
                    let unchosenUntracked = Set(preview.untracked).subtracting(chosenUntracked)
                    chosenDrafts = chosenDrafts.filter { allowedDrafts.contains($0.key) && !unchosenUntracked.contains($0.key) }
                    previewForSnapshot = preview
                }
                let hostProject = try HostProjectIDs.identity(for: repoRoot)
                let open = try await hostsModel.backend.open(profile, workspace: hostProject) { _ in }
                connection = open

                let targetWorktree: Worktree
                let remotePath: String
                let baselineSnapshot: CommitID?
                let isLive: Bool
                let reusedWorktree: Bool

                if let live = approval.liveWorktree {
                    guard let uuid = UUID(uuidString: live.id) else {
                        throw GitSnapshot.Failure.refused("Invalid remote worktree ID: \(live.id)")
                    }
                    targetWorktree = Worktree(id: Identity(uuid), workspace: hostProject, host: Identity(profile.id))
                    remotePath = live.path
                    baselineSnapshot = nil
                    isLive = true
                    reusedWorktree = false
                } else {
                    guard let preview = previewForSnapshot else {
                        throw GitSnapshot.Failure.refused("Snapshot preview unavailable.")
                    }
                    let draftsSnapshot = chosenDrafts
                    let untrackedSnapshot = chosenUntracked
                    let baseline = try await Task.detached {
                        try EmbeddedGitTransfer.capture(preview, untracked: untrackedSnapshot, drafts: draftsSnapshot)
                    }.value
                    _ = try await open.send(baseline, project: repoRoot.lastPathComponent) { haves in
                        try await Task.detached { try EmbeddedGitTransfer.bundle(baseline, excluding: haves, root: repoRoot) }.value
                    }
                    let requested = Worktree(workspace: hostProject, host: Identity(profile.id))
                    let prepared = try await open.prepare(requested, baseline: baseline, reusable: true)
                    targetWorktree = prepared.worktree
                    remotePath = prepared.path
                    baselineSnapshot = baseline.snapshot
                    isLive = false
                    reusedWorktree = prepared.reused
                }

                let spec = try TaskResolver.remoteSpec(approval.task, variables: variables,
                                                       repositoryRoot: repoRoot, remoteWorktreePath: remotePath)
                let record = try await RemoteTask.start(
                    in: targetWorktree, path: remotePath, spec: spec, command: approval.resolved.displayCommand,
                    host: profile, baselineSnapshot: baselineSnapshot, isLiveWorktree: isLive,
                    reusedWorktree: reusedWorktree, over: open
                )
                self.saveRemoteTaskRecord(record, for: project)
                // It keeps running on the host and reattaches when its project opens again.
                guard !switchedAway() else { open.close(); return }
                self.attachRemoteTask(record, task: approval.task, resolved: approval.resolved,
                                      repoRoot: repoRoot, workspaceRoot: workspaceRoot,
                                      reusingEntryID: approval.entryID, initial: open)
            } catch {
                connection?.close()
                self.message = "Couldn’t run “\(approval.task.label)”: \(error.localizedDescription)"
            }
        }
        #else
        message = "Embedded Git isn’t available in this build."
        #endif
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
        if let reuse, let existing = taskRuns.run(reuse), !existing.isRunning {
            if existing.runID != runID { removeRemoteTaskRecord(existing.runID) }
            remoteTasks.removeValue(forKey: reuse)?.detach()
            taskOutputs[existing.runID] = nil
            problems.resetRun(reuse)
            run = taskRuns.prepareRerun(
                reuse, runID: runID, host: host, task: task,
                resolvedCommand: record.command, workingDirectory: resolved.workingDirectory,
                remoteWorktreeID: record.worktreeID, remoteWorktreePath: record.worktreePath,
                baselineSnapshot: record.baselineSnapshot, startSnapshot: record.startSnapshot,
                isLiveWorktree: record.isLiveWorktree, reusedWorktree: record.reusedWorktree
            )
        } else if let reuse, taskRuns.run(reuse) == nil, SmartEntry.isConfiguredTaskID(reuse) {
            run = taskRuns.add(
                id: reuse, runID: runID, host: host, task: task,
                resolvedCommand: record.command, workingDirectory: resolved.workingDirectory,
                remoteWorktreeID: record.worktreeID, remoteWorktreePath: record.worktreePath,
                baselineSnapshot: record.baselineSnapshot, startSnapshot: record.startSnapshot,
                isLiveWorktree: record.isLiveWorktree, reusedWorktree: record.reusedWorktree
            )
        }
        let started = run ?? taskRuns.add(
            runID: runID, host: host, task: task,
            resolvedCommand: record.command, workingDirectory: resolved.workingDirectory,
            remoteWorktreeID: record.worktreeID, remoteWorktreePath: record.worktreePath,
            baselineSnapshot: record.baselineSnapshot, startSnapshot: record.startSnapshot,
            isLiveWorktree: record.isLiveWorktree, reusedWorktree: record.reusedWorktree
        )
        problems.resetRun(started.id)
        let mapping = OutputPathMapping(remoteRoot: record.worktreePath, localRoot: repoRoot)
        taskOutputs[runID] = TaskRunOutput(runID: runID, entryID: started.id, taskLabel: started.title,
                                           workingDirectory: resolved.workingDirectory, workspaceRoot: workspaceRoot,
                                           pathMapping: mapping)
        if opensPane, area.popup?.entry != started.id, area.layout.pane(containing: started.id) == nil { open(started.entry) }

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

    func isFileStale(_ fileURL: URL, against snapshot: CommitID) async -> Bool {
        #if canImport(PreGit)
        guard let root = workspace?.root,
              let repoRoot = try? await Task.detached(operation: { try EmbeddedGitTransfer.repositoryRoot(root) }).value else {
            return false
        }
        let prefix = FileNode.canonical(repoRoot).path + "/"
        let canonical = FileNode.canonical(fileURL)
        guard canonical.path.hasPrefix(prefix) else { return false }
        let relative = String(canonical.path.dropFirst(prefix.count))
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
        if run.isLiveWorktree {
            problems.updateStaleFiles(files, for: entryID)
            return
        }
        guard let snapshot = run.baselineSnapshot else { return }
        Task { [weak self] in
            guard let self else { return }
            var stale: Set<URL> = []
            for file in files {
                if await self.isFileStale(file, against: snapshot) { stale.insert(file) }
            }
            self.problems.updateStaleFiles(stale, for: entryID)
        }
    }

    func openTaskProblem(_ problem: TaskProblem, inPopup: Bool) {
        guard let run = taskRuns.run(problem.taskRunID) else {
            openProblem(problem.fileURL, line: problem.line, column: problem.column, inPopup: inPopup)
            return
        }
        if run.isLiveWorktree {
            staleDiagnosticPrompt = IPadStaleDiagnosticPrompt(
                fileURL: problem.fileURL, displayPath: problem.displayPath,
                line: problem.line, column: problem.column, taskLabel: problem.taskLabel,
                inPopup: inPopup, isLiveWorktree: true,
                hostName: run.host.displayName, worktreeID: run.remoteWorktreeID
            )
            return
        }
        guard let snapshot = run.baselineSnapshot else {
            openProblem(problem.fileURL, line: problem.line, column: problem.column, inPopup: inPopup)
            return
        }
        Task { [weak self] in
            guard let self else { return }
            let stale = await self.isFileStale(problem.fileURL, against: snapshot)
            self.problems.setStale(stale, forFile: problem.fileURL, in: problem.taskRunID)
            if stale {
                self.staleDiagnosticPrompt = IPadStaleDiagnosticPrompt(
                    fileURL: problem.fileURL, displayPath: problem.displayPath,
                    line: problem.line, column: problem.column, taskLabel: problem.taskLabel,
                    inPopup: inPopup, isLiveWorktree: false, hostName: nil, worktreeID: nil
                )
            } else {
                self.openProblem(problem.fileURL, line: problem.line, column: problem.column, inPopup: inPopup)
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
            taskRuns.markStopped(run.runID)
            taskRunner?.stop(run.runID)
        }
    }

    /// Runs a finished entry again with the task's current definition, in the same entry and on the same host.
    func rerunTask(_ id: SmartEntry.ID) {
        guard let run = taskRuns.run(id), !run.isRunning, !startingRemoteReruns.contains(id) else { return }
        let latest = tasksCatalog.task(labeled: run.task.label).flatMap { $0.source == run.task.source ? $0 : nil }
        let live: (id: String, path: String)? = run.isLiveWorktree
            ? run.remoteWorktreeID.flatMap { wtID in run.remoteWorktreePath.map { (wtID, $0) } }
            : nil
        runTask(latest ?? run.task, on: run.host, reusing: id, liveWorktree: live)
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
        remoteTaskStates[id] = nil
        remoteTaskNotices[id] = nil
        taskOutputs[run.runID] = nil
        problems.removeRun(id)
        taskRuns.remove(id)
    }

    func taskOutput(for id: SmartEntry.ID) -> TaskRunOutput? {
        taskRuns.run(id).flatMap { taskOutputs[$0.runID] }
    }

    /// Opens a reported location at its line, from task output or Problems.
    func openProblem(_ url: URL, line: Int, column: Int?, inPopup: Bool) {
        previews.remove(url)
        searchTarget = (url, SearchMatch(line: line, column: column ?? 1, utf16Length: 0,
                                         previewText: "", previewMatchStart: 0, previewMatchLength: 0))
        openFromView(entry(for: url, isDirectory: false), inPopup: inPopup)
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
