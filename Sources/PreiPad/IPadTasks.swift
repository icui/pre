#if os(iOS)
import EditorCore
import Foundation
import PreHostClient
import SwiftUI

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

/// A run the person still has to approve (or can't start because no host is chosen).
enum IPadTaskPrompt: Identifiable {
    case approve(IPadTaskApproval)
    case needsHost(label: String)

    var id: String {
        switch self {
        case .approve(let approval): "approve:" + approval.task.label
        case .needsHost(let label): "host:" + label
        }
    }
}

struct IPadTaskApproval {
    let task: TaskDefinition
    let host: TaskHost
    let resolved: ResolvedTaskLaunch
    let workspaceRoot: URL
    /// The entry a Rerun reuses.
    let entryID: SmartEntry.ID?
}

/// Until remote builds arrive (plan step 32) the iPad can't send the project to a host, so a run
/// ends at once with an explanation.
@MainActor
final class PendingHostRunner: IPadTaskRunner {
    func start(_ request: IPadTaskRequest, emit: @escaping @MainActor (ProcessRunID, ExecutionEvent) -> Void) {
        let text = "Running tasks on \(request.host.displayName) from iPad arrives with remote builds. Run it from Pre on a Mac for now.\n"
        emit(request.runID, .output(.stderr, Data(text.utf8)))
        emit(request.runID, .finished(.failedToLaunch(text)))
    }

    func stop(_ id: ProcessRunID) {}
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
    /// project, host and task haven't been approved yet.
    func runTask(_ task: TaskDefinition, reusing entryID: SmartEntry.ID? = nil) {
        guard let root = workspace?.root else { return }
        guard let host = taskHost else {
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
        let approval = IPadTaskApproval(task: task, host: host, resolved: resolved, workspaceRoot: root, entryID: entryID)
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

    private func launch(_ approval: IPadTaskApproval) {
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
        let runner = taskRunner ?? PendingHostRunner()
        runner.start(IPadTaskRequest(runID: runID, task: task, host: approval.host, resolved: resolved)) { [weak self] id, event in
            self?.receiveTaskEvent(event, runID: id)
        }
    }

    /// One event from a run. Ignored unless `runID` is still its entry's current run.
    func receiveTaskEvent(_ event: ExecutionEvent, runID: ProcessRunID) {
        guard let run = taskRuns.entry(for: runID), var output = taskOutputs[runID] else { return }
        let found = output.receive(event)
        taskOutputs[runID] = output
        if !found.isEmpty {
            problems.append(found, for: run.id, taskLabel: run.title)
            taskRuns.setProblemCount(problems.problems(for: run.id).count, for: runID)
        }
        if case .finished(let outcome) = event { taskRuns.finish(runID, outcome: outcome) }
        noteTaskOutput()
    }

    func stopTask(_ id: SmartEntry.ID) {
        guard let run = taskRuns.run(id), run.isRunning else { return }
        taskRuns.markStopped(run.runID)
        (taskRunner ?? PendingHostRunner()).stop(run.runID)
    }

    /// Runs a finished entry again with the task's current definition, in the same entry.
    func rerunTask(_ id: SmartEntry.ID) {
        guard let run = taskRuns.run(id), !run.isRunning else { return }
        let latest = tasksCatalog.task(labeled: run.task.label).flatMap { $0.source == run.task.source ? $0 : nil }
        runTask(latest ?? run.task, reusing: id)
    }

    /// A task entry leaving the sidebar: stops its run and drops its output and Problems.
    func forgetTaskRun(_ id: SmartEntry.ID) {
        guard let run = taskRuns.run(id) else { return }
        if run.isRunning { stopTask(id) }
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
