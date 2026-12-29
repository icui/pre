#if os(iOS)
import EditorCore
import Foundation
import PreCore
import PreHostClient
import PreHostUI
import PreWorkspaceUI
#if canImport(PreGit)
import PreGit
#endif

/// `-PreiPadTaskSteps "run; approve; wait 1; stop; rerun; wait 2; link"` (simulator checks only,
/// see docs/TEMPORARY.md): drives the task controls through the same model calls as their
/// buttons, since the simulator has no UI automation, and writes the run state after each step
/// to `Library/Application Support/TaskProbe.json`. It clears saved task approvals first. Steps: `run` (the first workspace task),
/// `approve`, `cancel`, `stop`, `rerun`, `link` (open the current run's first problem),
/// `problems` (open Problems), `closePane`, `endPanes` (confirm), `closeSplit`, `wait <seconds>`.
@MainActor
enum TaskProbe {
    struct Snapshot: Encodable {
        struct Run: Encodable {
            var entry: String
            var runID: String
            var host: String
            var state: String
            var problems: [String]
            var outputBytes: Int
            var droppedBytes: Int
            var droppedProblems: Int
            var outputTail: String
        }
        var step: String
        var prompt: String?
        var runs: [Run]
        var windowProblems: Int
        var activeEntry: String?
        var closing: [String]
        var chats: [String]
        var restores: String?
        var slots: Int
        var trusted: Bool
        /// `${file}`, `${line}`, `${column}` and `${selection}` as a task run now would see them.
        var variables: String
    }

    static var url: URL { .applicationSupportDirectory.appending(path: "TaskProbe.json") }

    static func runIfRequested(_ model: IPadModel) {
        guard let script = UserDefaults.standard.string(forKey: "PreiPadTaskSteps") else { return }
        let steps = script.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        try? FileManager.default.removeItem(at: url)
        // Start unapproved, so the first run has to ask.
        try? FileManager.default.removeItem(at: TaskTrustStore.defaultURL())
        model.taskTrust = TaskTrustStore()
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            var log: [Snapshot] = [snapshot("start", model)]
            for step in steps {
                await perform(step, model)
                log.append(snapshot(step, model))
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                try? encoder.encode(log).write(to: url)
            }
        }
    }

    private static func perform(_ step: String, _ model: IPadModel) async {
        let words = step.split(separator: " ")
        let current = model.taskRuns.runs.last?.id
        switch words.first {
        case "run":
            if let task = model.tasksCatalog.workspace.tasks.first { model.runTask(task) }
        case "approve":
            if case .approve(let approval)? = model.taskPrompt { model.taskPrompt = nil; model.approve(approval) }
        case "cancel":
            model.taskPrompt = nil
        case "stop":
            if let current { model.stopTask(current) }
        case "rerun":
            if let current { model.rerunTask(current) }
        case "close":
            if let current { model.closeEntry(current) }
        case "confirm":
            if case .closeRunning(let id, _)? = model.taskPrompt { model.taskPrompt = nil; model.closeEntry(id, confirmed: true) }
        case "link":
            if let current, let problem = model.problems.problems(for: current).first {
                model.openProblem(problem.fileURL, line: problem.line, column: problem.column, placement: .pane)
            }
        case "closePane": model.perform(.close)
        case "closeSplit": model.perform(.closeSplit)
        case "endPanes": TerminalProbe.endPanes(model)
        case "problems":
            model.open(.problems(count: model.problems.totalCount))
        case "wait":
            try? await Task.sleep(for: .seconds(Double(words.dropFirst().first ?? "1") ?? 1))
        default:
            break
        }
        try? await Task.sleep(for: .milliseconds(300))
    }

    private static func snapshot(_ step: String, _ model: IPadModel) -> Snapshot {
        let prompt: String? = switch model.taskPrompt {
        case .approve(let approval)?: "approve \(approval.task.label) on \(approval.host.displayName): \(approval.resolved.displayCommand)"
        case .includeDrafts(let approval, let count)?: "include \(count) drafts for \(approval.task.label)"
        case .unconfirmedStop(let record)?: "unconfirmed stop for \(record.label)"
        case .closeRunning(_, let label)?: "close running \(label)"
        case .needsHost(let task)?: "needs host for \(task.label)"
        case nil: nil
        }
        let trusted = model.workspace.flatMap { workspace in
            model.tasksCatalog.workspace.tasks.first.flatMap { task in
                model.taskHost.map { model.taskTrust.isTrusted(task, executable: nil, host: $0, workspaceRoot: workspace.root) }
            }
        } ?? false
        return Snapshot(
            step: step,
            prompt: prompt,
            runs: model.taskRuns.runs.map { run in
                let output = model.taskOutputs[run.runID]
                return Snapshot.Run(
                    entry: run.id, runID: run.runID.description, host: run.host.displayName, state: "\(run.state)",
                    problems: model.problems.problems(for: run.id).map { "\($0.displayPath):\($0.locationLabel) \($0.message)" },
                    outputBytes: output?.text.utf8.count ?? 0, droppedBytes: output?.droppedBytes ?? 0,
                    droppedProblems: output?.droppedProblems ?? 0, outputTail: String(output?.text.suffix(60) ?? ""))
            },
            windowProblems: model.problems.totalCount,
            activeEntry: model.area.activeEntry,
            closing: model.closingPanes.map(\.entry.id),
            chats: model.chats.sessions.map { "\($0.id) \($0.isFinished ? "past" : "active")" },
            restores: model.area.layout.focusedPane.flatMap { model.restorableEntry(for: $0)?.entry.id },
            slots: model.area.layout.slots.count,
            trusted: trusted,
            variables: model.workspace.map { workspace in
                let v = model.taskVariables(root: workspace.root)
                return "\(v.file?.lastPathComponent ?? "-") \(v.line.map(String.init) ?? "-"):\(v.column.map(String.init) ?? "-") \(v.selection ?? "-")"
            } ?? "")
    }
}

/// `-PreiPadBuildProbe YES` (simulator checks only, see docs/TEMPORARY.md), driven by
/// `scripts/verify-ipad-build.sh`: runs commands written to
/// `Library/Application Support/HostProbe/build-command.txt` through the same model calls as the
/// task controls (`setup <host> <user> <port>`, `run <label>`, `approve`, `open_problem`,
/// `confirm_stale`, `rerun <label>`, `stop <label>`, `sync`, `accept [path]`, `decline`,
/// `remove_hosts`), and writes state to `build.json`.
@MainActor
enum RemoteBuildProbe {
    struct Status: Encodable {
        struct Run: Encodable {
            var entry: String
            var runID: String
            var host: String
            var state: String
            var remoteState: String?
            var folder: String?
            var output: String
            var problems: [Problem]
        }
        struct Problem: Encodable {
            var path: String
            var line: Int
            var isStale: Bool
            var message: String
        }
        var runs: [Run]
        var prompt: String?
        var stalePrompt: String?
        /// What a sync is asking, and the files it names.
        var review: String?
        var syncState: String?
        var activeEntry: String?
        var gitHead: String?
        var gitModified: [String]
        var hostProjectID: String?
        var message: String?
        var problem: String?
    }

    static func runIfRequested(_ model: IPadModel, _ hosts: HostsModel) {
        guard UserDefaults.standard.bool(forKey: "PreiPadBuildProbe") else { return }
        let command = HostProbe.folder.appending(path: "build-command.txt")
        Task { @MainActor in
            var problem: String?
            while true {
                if let text = try? String(contentsOf: command, encoding: .utf8) {
                    try? FileManager.default.removeItem(at: command)
                    do { try await perform(text.trimmingCharacters(in: .newlines), model, hosts) } catch { problem = "\(error)" }
                }
                let runs = model.taskRuns.runs.map { run in
                    let output = model.taskOutputs[run.runID]?.text ?? ""
                    let probs = model.problems.problems(for: run.id).map {
                        Status.Problem(path: $0.displayPath, line: $0.line, isStale: $0.isStale, message: $0.message)
                    }
                    return Status.Run(
                        entry: run.id,
                        runID: run.runID.description,
                        host: run.host.displayName,
                        state: "\(run.state)",
                        remoteState: model.remoteTaskStates[run.id].map { "\($0)" },
                        folder: model.remoteTasks[run.id]?.record.worktreePath,
                        output: output,
                        problems: probs
                    )
                }
                let prompt: String? = switch model.taskPrompt {
                case .approve(let a)?: "approve:\(a.task.label)"
                case .includeDrafts(let a, let c)?: "drafts:\(a.task.label):\(c)"
                case .needsHost(let t)?: "needsHost:\(t.label)"
                case .unconfirmedStop(let r)?: "unconfirmedStop:\(r.label)"
                case .closeRunning(_, let l)?: "closeRunning:\(l)"
                case nil: nil
                }
                let stalePrompt = model.staleDiagnosticPrompt.map { "\($0.displayPath):\($0.line)" }
                let gitHead = model.git?.status.oid.isEmpty == false ? model.git?.status.oid : nil
                let gitModified = model.git?.status.changes.map(\.path).sorted() ?? []
                let hostProjectID: String?
                if let root = model.workspace?.root, model.hasGitDirectory {
                    hostProjectID = try? HostProjectIDs.identity(for: root).value.uuidString
                } else {
                    hostProjectID = nil
                }
                let status = Status(
                    runs: runs,
                    prompt: prompt,
                    stalePrompt: stalePrompt,
                    review: model.hostSync?.review.map(describe),
                    syncState: model.hostSync.flatMap { sync in
                        guard let root = model.workspace?.root, let host = model.runHost else { return nil }
                        let record = sync.record(root: root, host: host.id)
                        return (sync.activity[host.id] ?? HostSyncMenu.state(record)) + " changed=\(record.changes?.count ?? 0) held=" + record.held.joined(separator: ",")
                    },
                    activeEntry: model.area.activeEntry,
                    gitHead: gitHead,
                    gitModified: gitModified,
                    hostProjectID: hostProjectID,
                    message: model.message,
                    problem: problem
                )
                try? FileManager.default.createDirectory(at: HostProbe.folder, withIntermediateDirectories: true)
                try? JSONEncoder().encode(status).write(to: HostProbe.folder.appending(path: "build.json"), options: .atomic)
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    private static func describe(_ review: HostSyncReview) -> String {
        switch review.kind {
        case .initialize: "initialize"
        case .approve(let preview, _): "approve:" + preview.untracked.joined(separator: ",")
        case .files(let files): "files:" + files.joined(separator: ",")
        case .move(let path, _): "move:" + path
        case .hostChanges(let changes, _, let isPaused):
            "hostChanges:" + changes.files.map { $0.path + ($0.isConflict ? "!" : "") }.joined(separator: ",") + (isPaused ? " paused" : "")
        }
    }

    private static func perform(_ command: String, _ model: IPadModel, _ hosts: HostsModel) async throws {
        let words = command.split(separator: " ", maxSplits: 3).map(String.init)
        switch words.first {
        case "setup":
            #if canImport(PreGit)
            let host = ExecutionHostProfile(name: "probe", address: .device(user: words[2], host: words[1], port: Int(words[3]) ?? 22))
            for old in hosts.list.hosts { hosts.remove(old.id) }
            hosts.add(host)
            model.chooseRunHost(host.id)
            try hosts.backend.trust(await hosts.backend.fetchHostKey(host))
            guard let root = model.workspace?.root else { return }
            // Reset trust so first run asks for approval.
            try? FileManager.default.removeItem(at: TaskTrustStore.defaultURL())
            model.taskTrust = TaskTrustStore()
            let tasksJSON = """
            {
              "version": 1,
              "tasks": [
                {
                  "label": "Check",
                  "command": "echo 'BUILD_START'; sleep 4; echo \\"$PWD/Sources/App.swift:2:1: error: sample diagnostic\\"; grep -n 'struct App' Sources/App.swift",
                  "shell": true
                },
                {
                  "label": "Slow",
                  "command": "echo 'SLOW_START'; sleep 30",
                  "shell": true
                }
              ]
            }
            """
            let tasksURL = root.appending(path: ".pre/tasks.json")
            try FileManager.default.createDirectory(at: tasksURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(tasksJSON.utf8).write(to: tasksURL)
            if !model.hasGitDirectory { try EmbeddedGitTransfer.initialize(root) }
            try? PreFolder.applyGitSetting(main: root, keepOutOfGit: true)
            let repo = try GitRepository.open(at: root)
            try repo.stage(["README.md", "Sources/App.swift", "Notes/todo.txt", "Changes.patch"])
            if try repo.headCommit() == nil {
                _ = try repo.commit(message: "initial", author: GitSignature(name: "Probe", email: "probe@pre.local"))
            }
            model.reloadTasks()
            model.refreshGit()
            #endif
        case "run":
            let label = words.count > 1 ? words[1] : "Check"
            if let task = model.tasksCatalog.task(labeled: label) { model.runTask(task) }
        case "changes": if let host = model.runHost { model.syncNow(on: host, showingChanges: true) }
        case "retrieve":
            // Applies one file as the sheet would.
            #if canImport(PreGit)
            guard let host = model.runHost, let root = model.workspace?.root, let sync = model.hostSync else { return }
            await sync.retrieve(root, from: host)
            guard let retrieval = sync.retrieval else { return }
            sync.retrieval = nil
            let latest = try await retrieval.source.changes(retrieval.folder.id, run: nil)
            let review = try ChangeRetrieval(result: latest, root: root, drafts: [:], key: "probe", position: 0, offersTheirs: true)
            var applied: [String: String] = [:]
            try review.apply([words[1]], latest: latest, drafts: [:]) { applied[$0] = $1 }
            model.refreshContents()
            await sync.noteRetrieved(applied, for: root, from: host)
            #endif
        case "approve":
            if case .approve(let approval)? = model.taskPrompt {
                model.taskPrompt = nil
                model.approve(approval)
            }
        case "open_problem":
            if let prob = model.problems.all.first {
                model.openTaskProblem(prob, placement: .pane)
            }
        case "confirm_stale":
            if let p = model.staleDiagnosticPrompt {
                model.staleDiagnosticPrompt = nil
                model.openProblem(p.fileURL, line: p.line, column: p.column, placement: p.placement)
            }
        case "rerun":
            let label = words.count > 1 ? words[1] : "Check"
            let id = SmartEntry.configuredTaskID(label: label)
            model.rerunTask(id)
        case "stop":
            let label = words.count > 1 ? words[1] : "Slow"
            let id = SmartEntry.configuredTaskID(label: label)
            model.stopTask(id)
        case "sync": if let host = model.runHost { model.syncNow(on: host) }
        case "accept":
            // `accept` alone agrees, choosing no files; `accept <path>` also chooses that one.
            model.hostSync?.review?.selected = Set(words.dropFirst())
            if let review = model.hostSync?.review, case .approve = review.kind {
                review.folder = review.asksForLocation ? "~" : "~/pre-ipad-probe"
                review.folderName = "pre-ipad-probe"
            }
            model.hostSync?.review?.finish(true)
        case "decline": model.hostSync?.review?.finish(false)
        case "remove_hosts":
            for old in hosts.list.hosts { hosts.remove(old.id) }
            model.refreshGit()
        default:
            break
        }
    }
}
#endif
