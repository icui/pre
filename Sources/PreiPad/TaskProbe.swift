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
                model.taskPlace.map { model.taskTrust.isTrusted(task, executable: nil, host: $0.host, workspaceRoot: workspace.root) }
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
/// `remove_hosts`), and writes state to `build.json`. `scripts/verify-ipad-worktrees.sh` also uses
/// `new_worktree`, `choose [branch]`, `delete <branch>`, `clean <branch>`, `remove_idle`, `answer yes|no`,
/// `commit <branch> <message>`, `merge|merge_delete|update|cancel_merge <branch>`, `terminal`, `close_terminals`, `refresh`, `changes_pane`, `open|diff <branch> <path>`, `refresh_section <branch>`, `dismiss`.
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
        struct Worktree: Encodable {
            var branch: String
            var path: String
            var changed: Int?
            var newCommits: Int
            var isElsewhere: Bool
            /// nil without a merge in progress.
            var conflicts: [String]?
            var isCommitting: Bool
            var added: [String]?
            var staging: [String]?
            var output: String?
            var message: String?
        }
        /// Where runs go, as the toolbar names it.
        var place: String?
        var worktrees: [Worktree]
        /// A message written in a chat but not sent, and the chat's worktree.
        var chatDraft: String?
        var chatPlace: String?
        var hasIdle: Bool
        /// The question, notice or problem about a worktree, and why the last commit wasn't made.
        var question: String?
        var notice: String?
        var worktreeProblem: String?
        var terminals: [String]
        /// What a sync is asking, and the files it names.
        var review: String?
        var syncState: String?
        var activeEntry: String?
        var gitHead: String?
        var gitModified: [String]
        var hostProjectID: String?
        var message: String?
        /// Files changed in the synced copy, a commit there that isn't here yet, and what went wrong.
        var remote: [String]
        var hostCommit: String?
        var hostCommitProblem: String?
        var hostCommitAdded: [String]?
        /// Commits made there without Pre that can come here, and why they didn't.
        var hostOwnCommits: Int?
        var bringProblem: String?
        var remoteFailure: String?
        var isCommitting: Bool
        var commitMessage: String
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
                let repo = model.git?.root, chosenHost = model.runHost
                let listed = repo.flatMap { root in chosenHost.map { model.hostSync?.worktrees(root: root, host: $0.id) ?? [] } } ?? []
                let waiting = repo.flatMap { root in chosenHost.flatMap { model.hostSync?.hostCommit(root: root, host: $0.id) } }
                let draft = model.chats.sessions.first { model.chatText[$0.id]?.isEmpty == false }
                let status = Status(
                    runs: runs,
                    prompt: prompt,
                    stalePrompt: stalePrompt,
                    place: model.runPlace?.title,
                    worktrees: listed.map {
                        .init(branch: $0.branch?.name ?? $0.label, path: $0.path, changed: $0.changedFiles, newCommits: $0.newCommits, isElsewhere: $0.isOnOtherBranch, conflicts: $0.conflicts,
                              isCommitting: $0.isCommitting, added: $0.branch?.hookAdditions?.files,
                              staging: model.remoteChanges.worktrees.lists[$0.id]?.entries.map { "\($0.statusCode) \($0.path)" },
                              output: model.remoteChanges.worktrees.outputs[$0.id], message: model.remoteChanges.worktrees.messages[$0.id])
                    },
                    chatDraft: draft.flatMap { model.chatText[$0.id] },
                    chatPlace: draft?.place?.worktree?.branch,
                    hasIdle: repo.flatMap { root in chosenHost.map { model.hostSync?.hasIdleFolders(root: root, host: $0.id) ?? false } } ?? false,
                    question: model.hostSync?.worktreeQuestion.map { "\($0.title) \($0.message)" },
                    notice: model.hostSync?.worktreeNotice.map { "\($0.title): \($0.message)" },
                    worktreeProblem: model.hostSync?.worktreeProblem ?? model.remoteChanges.worktrees.failures.values.first,
                    terminals: model.terminals.sessions.map { "\($0.entry.title)|\($0.entry.detail ?? "")|\($0.host?.path ?? "")" },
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
                    remote: (model.remoteChanges.entries.map(\.path) + model.remoteChanges.omitted.map(\.path)).sorted(),
                    hostCommit: waiting?.made?.commit.value,
                    hostCommitProblem: waiting?.problem,
                    hostCommitAdded: waiting?.made?.additions?.files,
                    hostOwnCommits: repo.flatMap { root in chosenHost.flatMap { model.hostSync?.record(root: root, host: $0.id).changes?.commits?.count } },
                    bringProblem: model.hostSync?.bringProblem,
                    remoteFailure: model.remoteChanges.failure,
                    isCommitting: model.isCommittingRemoteChanges,
                    commitMessage: chosenHost.flatMap { model.remoteChanges.messages[$0.id] } ?? model.commitMessage,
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
        case .approveCommits(let preview): "approveCommits:" + preview.branch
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
            let asksForFolder = switch model.hostSync?.review?.kind { case .approve, .approveCommits: true; default: false }
            if asksForFolder, let review = model.hostSync?.review {
                review.folder = review.asksForLocation ? "~" : "~/pre-ipad-probe"
                review.folderName = "pre-ipad-probe"
            }
            model.hostSync?.review?.finish(true)
        case "decline": model.hostSync?.review?.finish(false)
        case "new_worktree": if let host = model.runHost { model.newHostWorktree(on: host, asksForName: false) }
        case "choose":
            guard let host = model.runHost, let root = model.git?.root else { return }
            let worktree = words.count > 1 ? model.hostSync?.worktrees(root: root, host: host.id).first { $0.branch?.name == words[1] } : nil
            model.chooseRunHost(host.id, worktree: worktree.map { ChosenWorktree(id: $0.id, branch: words[1]) })
        case "delete", "clean", "commit", "open", "diff", "refresh_section", "merge", "merge_delete", "update", "cancel_merge", "commit_skipping", "cancel_commit", "undo_commit", "keep_commit":
            guard let host = model.runHost, let root = model.git?.root, let sync = model.hostSync,
                  let status = sync.worktrees(root: root, host: host.id).first(where: { $0.branch?.name == words[1] }) else { return }
            switch words[0] {
            // The question is answered by the next command.
            case "delete": Task { _ = await sync.deleteWorktree(status, root: root, on: host) }
            case "clean": Task { await sync.cleanWorktree(status, root: root, on: host) }
            case "merge", "merge_delete":
                guard let repo = model.git else { return }
                Task { await sync.mergeWorktree(status.id, deleting: words[0] == "merge_delete", on: host, context: model.remoteChangesContext(repo)) }
            case "update": Task { await sync.updateWorktree(status.id, root: root, on: host) }
            case "cancel_merge": Task { await sync.cancelMerge(status, root: root, on: host) }
            case "refresh_section": await model.remoteChanges.worktrees.refresh(status.id, sync: sync, root: root, host: host)
            case "diff": model.openLink(SmartEntry.RemoteDiff(host: host.id, path: words[2], worktree: status.id).entry)
            case "cancel_commit": Task { await sync.cancelCommit(status.id, root: root, on: host) }
            case "undo_commit", "keep_commit":
                guard let additions = status.branch?.hookAdditions else { return }
                await model.remoteChanges.worktrees.settle(additions, in: status.id, undoing: words[0] == "undo_commit", sync: sync, root: root, host: host)
            case "commit", "commit_skipping":
                let changes = model.remoteChanges.worktrees
                await changes.refresh(status.id, sync: sync, root: root, host: host)
                changes.messages[status.id] = words[2]
                changes.skipsHooks = words[0] == "commit" ? [] : [status.id]
                // Canceled by a later command.
                Task { await changes.commit(status.id, sync: sync, root: root, host: host) }
            default: model.openWorktreeFile(words[2], line: 1, in: ChosenWorktree(id: status.id, branch: words[1]), on: host.id)
            }
        case "commit_on_host", "bring_host_commit", "bring_commits", "undo_host_commit":
            guard let repo = model.git, let host = model.runHost, let sync = model.hostSync else { return }
            let context = model.remoteChangesContext(repo), changes = model.remoteChanges
            // The question is answered by the next command.
            Task {
                switch words[0] {
                case "commit_on_host": await changes.commitOnHost(context, message: words[1])
                case "bring_commits":
                    await changes.bringCommits(context, sync: sync, host: host)
                case "bring_host_commit": await changes.bringHostCommit(context, sync: sync, host: host)
                default: await changes.undoHostCommit(context, sync: sync, host: host)
                }
            }
        case "remove_idle":
            if let host = model.runHost, let root = model.git?.root, let sync = model.hostSync { Task { await sync.removeIdleFolders(root: root, on: host) } }
        case "answer": model.hostSync?.worktreeQuestion?.finish(words[1] == "yes")
        case "dismiss":
            model.hostSync?.worktreeNotice = nil
            model.hostSync?.worktreeProblem = nil
            model.hostSync?.bringProblem = nil
        case "terminal": if let host = model.runHost { model.newHostTerminal(on: host, worktree: model.runWorktree) }
        case "close_terminals": for session in model.terminals.sessions { model.closeEntry(session.id, confirmed: true) }
        case "refresh": if let host = model.runHost, let root = model.git?.root { await model.hostSync?.refreshWorktrees(root: root, on: host) }
        case "refresh_git": model.refreshGit()
        case "changes_pane": if let repo = model.git { model.openLink(repo.changes(remoteCount: model.remoteChangeCount)) }
        case "remove_hosts":
            for old in hosts.list.hosts { hosts.remove(old.id) }
            model.refreshGit()
        default:
            break
        }
    }
}
#endif
