#if os(iOS)
import EditorCore
import Foundation
import PreCore
import PreHostClient
import PreHostUI
import PreWorkspaceUI
import UIKit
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
                model.openProblem(problem.fileURL, line: problem.line, column: problem.column, showsProblems: true, placement: .pane)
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
/// `scripts/verify-ipad-build.sh` and `scripts/verify-ipad-worktrees.sh`: runs commands written to
/// `Library/Application Support/HostProbe/build-command.txt` through the same model calls as the
/// buttons and writes state to `build.json`. Commands: `setup <host> <user> <port>`, `run <label>`, `approve`, `open_problem`,
/// `confirm_stale`, `rerun <label>`, `stop <label>`; for a sheet, `accept` (the first host folder is ~/pre-ipad-probe),
/// `choose <answer> [message]` and `decline`; for a question, `answer yes|other|no`; `switch|new_branch|delete_branch|merge_branch <branch>`;
/// on a host, `commit <branch> <message>`, `pull|clean|delete|cancel_merge <branch>`, `open|diff <branch> <path>`, `manage`, `terminal`,
/// `close_terminals`, `refresh`, `new_chat`, `start_chat <text>`; and `changes_pane [branch of a chat]`, `dismiss`, `refresh_files`, `remove_hosts`.
@MainActor
enum RemoteBuildProbe {
    struct Status: Encodable {
        struct Run: Encodable {
            var entry: String
            var runID: String
            var host: String
            var branch: String?
            var state: String
            var remoteState: String?
            var folder: String?
            var notice: String?
            var output: String
            var problems: [Problem]
        }
        struct Problem: Encodable {
            var path: String
            var line: Int
            var isStale: Bool
            var message: String
        }
        struct Worktree: Encodable {
            var branch: String
            var path: String
            var changed: Int?
            var head: String?
            /// How its branch stands to the one here.
            var relation: String?
            var operation: String?
            var conflicts: [String]?
            var inUse: Bool
            var problem: String?
            /// The files its section in Changes lists, and why its last commit failed.
            var files: [String]?
            var failure: String?
        }
        struct Chat: Encodable {
            var title: String
            var place: String?
            var draft: String?
            var suggested: [String]
            var pinned: [ChatAttachment]
            var sent: [String]
        }
        struct Managed: Encodable {
            var branch: String
            var state: String
            var isUnused: Bool
            var size: Int64?
        }
        var runs: [Run]
        var prompt: String?
        var stalePrompt: String?
        var place: String?
        var branch: String?
        var branches: [String]
        var worktrees: [Worktree]
        var chats: [Chat]
        /// The sheet on screen, the question, and the notice.
        var review: String?
        var reviewProblem: String?
        var question: String?
        var notice: String?
        /// Manage Host Worktrees, while it's open.
        var managed: [Managed]?
        var terminals: [String]
        var activeEntry: String?
        var gitHead: String?
        var gitModified: [String]
        var gitOperation: String?
        var gitError: String?
        var hostProjectID: String?
        var changeCount: Int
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
                try? FileManager.default.createDirectory(at: HostProbe.folder, withIntermediateDirectories: true)
                try? JSONEncoder().encode(status(model, problem)).write(to: HostProbe.folder.appending(path: "build.json"), options: .atomic)
                try? await Task.sleep(for: .milliseconds(400))
            }
        }
    }

    private static func status(_ model: IPadModel, _ problem: String?) -> Status {
        let runs = model.taskRuns.runs.map { run in
            Status.Run(entry: run.id, runID: run.runID.description, host: run.host.displayName, branch: run.branch, state: "\(run.state)",
                       remoteState: model.remoteTaskStates[run.id].map { "\($0)" }, folder: model.remoteTasks[run.id]?.record.worktreePath,
                       notice: model.remoteTasks[run.id]?.notice, output: model.taskOutputs[run.runID]?.text ?? "",
                       problems: model.problems.problems(for: run.id).map {
                           .init(path: $0.displayPath, line: $0.line, isStale: $0.isStale, message: $0.message)
                       })
        }
        let prompt: String? = switch model.taskPrompt {
        case .approve(let a)?: "approve:\(a.task.label)"
        case .needsHost(let t)?: "needsHost:\(t.label)"
        case .unconfirmedStop(let r)?: "unconfirmedStop:\(r.label)"
        case .closeRunning(_, let l)?: "closeRunning:\(l)"
        case nil: nil
        }
        let sync = model.hostBranches, root = model.git?.root, host = model.runHost
        var worktrees: [Status.Worktree] = []
        if let sync, let root, let host {
            worktrees = sync.worktrees(root: root, host: host.id).map { status in
                let place = HostBranchPlace(host: host.id, branch: status.branch)
                return .init(branch: status.branch, path: status.path, changed: status.changedFiles, head: status.head?.value,
                             relation: sync.standing(of: status.branch, root: root, host: host.id).map { "\($0.relation)" },
                             operation: status.operation, conflicts: status.conflicts, inUse: status.inUse, problem: status.problem,
                             files: model.hostChanges.lists[place]?.entries.map(\.path), failure: model.hostChanges.failures[place])
            }
        }
        return Status(
            runs: runs, prompt: prompt, stalePrompt: model.staleDiagnosticPrompt.map { "\($0.displayPath):\($0.line)" },
            place: model.runPlace?.title, branch: model.git?.checkedOutBranch, branches: model.git?.branches ?? [], worktrees: worktrees,
            chats: model.chats.sessions.map { .init(title: $0.title, place: model.chatPlaceTitle($0), draft: model.chatText[$0.id],
                                                       suggested: model.chatSuggestions(for: $0.id, unsent: [], pinned: $0.pinnedContext).map(\.label.title),
                                                       pinned: $0.pinnedContext.map(\.attachment), sent: $0.messages.flatMap(\.attachments).map(\.title)) },
            review: sync?.review.map(describe), reviewProblem: sync?.review?.problem,
            question: sync?.question.map { "\($0.title) \($0.message)" }, notice: sync?.notice.map { "\($0.title): \($0.message)" },
            managed: sync?.management.map(managed),
            terminals: model.terminals.sessions.map { "\($0.entry.title)|\($0.entry.detail ?? "")|\($0.host?.path ?? "")|\($0.starting?.failure ?? "")" },
            activeEntry: model.area.activeEntry, gitHead: model.git.flatMap { $0.status.oid.isEmpty ? nil : $0.status.oid },
            gitModified: model.git?.status.changes.map(\.path).sorted() ?? [], gitOperation: model.git?.operation.map { "\($0)" }, gitError: model.gitActionError,
            hostProjectID: model.hasGitDirectory ? model.workspace.flatMap { workspace in host.flatMap { HostProjectIDs.known(for: workspace.root, on: $0.id)?.value.uuidString } } : nil,
            changeCount: model.remoteChangeCount, message: model.message, problem: problem
        )
    }

    private static func managed(_ management: HostWorktreeManagement) -> [Status.Managed] {
        let entries: [HostWorktreeEntry] = management.sections.flatMap { $0.entries ?? [] }
        return entries.map { entry in
            Status.Managed(branch: entry.status.branch, state: entry.states.map(\.rawValue).joined(separator: ", "), isUnused: entry.isUnused, size: entry.status.size)
        }
    }

    private static func describe(_ review: HostBranchReview) -> String {
        switch review.kind {
        case .approve(let preview): "approve:" + preview.branch
        case .hookAdditions(let additions): "hookAdditions:" + additions.files.joined(separator: ",")
        case .localCommits(let subjects, _, let changes): "localCommits:" + subjects.joined(separator: ",") + (changes.map { " changes=" + $0.entries.map(\.path).joined(separator: ",") } ?? "")
        case .diverged(let standing, let isHostClean, let canMergeHere, _): "diverged:\(standing.localCommits.count),\(standing.hostCommits.count) clean=\(isHostClean) here=\(canMergeHere)"
        case .localEdits(let changes, let problem, _): "localEdits:" + changes.map(\.path).sorted().joined(separator: ",") + (problem.map { " " + $0 } ?? "")
        }
    }

    private static func perform(_ command: String, _ model: IPadModel, _ hosts: HostsModel) async throws {
        let words = command.split(separator: " ", maxSplits: 3).map(String.init)
        guard let verb = words.first else { return }
        let sync = model.hostBranches, host = model.runHost, context = model.git.flatMap { model.hostBranchContext($0.root) }
        switch verb {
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
                  "label": "Fail",
                  "command": "echo \\"$PWD/Sources/App.swift:1:1: error: broken on purpose\\"; exit 3",
                  "shell": true
                },
                {
                  "label": "Long",
                  "command": ": \(String(repeating: "x", count: 13_000)); echo 'after a long command'",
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
            try createRepository(root)
            model.reloadTasks()
            model.refreshGit()
            #endif
        case "run": if let task = model.tasksCatalog.task(labeled: words.count > 1 ? words[1] : "Check") { model.runTask(task) }
        case "approve":
            if case .approve(let approval)? = model.taskPrompt {
                model.taskPrompt = nil
                model.approve(approval)
            }
        case "open_problem": if let problem = model.problems.all.first { model.openTaskProblem(problem, placement: .pane) }
        case "confirm_stale":
            if let p = model.staleDiagnosticPrompt {
                model.staleDiagnosticPrompt = nil
                model.openProblem(p.fileURL, line: p.line, column: p.column, showsProblems: true, placement: p.placement)
            }
        case "rerun": model.rerunTask(SmartEntry.configuredTaskID(label: words.count > 1 ? words[1] : "Check"))
        case "stop": model.stopTask(SmartEntry.configuredTaskID(label: words.count > 1 ? words[1] : "Slow"))
        case "accept": acceptFolder(model)
        case "choose":
            let answers: [String: HostBranchReview.Answer] = [
                "undoCommit": .undoCommit, "keepCommit": .keepCommit, "commitOnHost": .commitOnHost, "runAsItIs": .runAsItIs, "commitAndRun": .commitAndRun, "moveAndRun": .moveAndRun,
                "runCommitted": .runCommitted, "mergeHostIntoLocal": .mergeHostIntoLocal, "mergeLocalIntoHost": .mergeLocalIntoHost, "resetHost": .resetHost
            ]
            guard let review = sync?.review, let answer = answers[words[1]] else { return }
            if words.count > 2 { review.message = words.dropFirst(2).joined(separator: " ") }
            guard review.offers.contains(answer), review.canChoose(answer) else { throw GitServiceError.failed("\(words[1]) can’t be chosen.") }
            review.finish(answer)
        case "decline": sync?.review?.finish(nil)
        case "answer": sync?.question?.finish(words[1] == "yes" ? .accepted : words[1] == "other" ? .alternative : .declined)
        case "switch": model.switchBranch(words[1])
        case "new_branch":
            model.newBranch()
            model.newBranchName = words[1]
            model.confirmCreateBranch()
        case "delete_branch": model.deleteBranch(words[1])
        case "merge_branch": model.mergeBranch(words[1])
        // The questions these ask are answered by the next command.
        case "pull", "clean", "delete", "cancel_merge", "commit":
            guard let sync, let host, let context else { return }
            let branch = words[1], message = words.dropFirst(2).joined(separator: " ")
            Task {
                switch verb {
                case "pull": await sync.pull(branch, context, on: host)
                case "clean": await sync.clean(branch, context, on: host)
                case "delete": await sync.delete(branch, context, on: host)
                case "cancel_merge": await sync.cancelMerge(branch, context, on: host)
                default:
                    await model.hostChanges.refresh(branch, sync: sync, root: context.root, host: host)
                    await model.hostChanges.commit(branch, message: message, sync: sync, context: context, host: host)
                }
            }
        case "manage": if let sync, let context { Task { await sync.manage(context) } }
        case "open": model.openHostFile(words[2], line: 1, in: ChatPlace(host: .remote(id: host?.id ?? UUID(), name: "probe"), branch: words[1]))
        case "diff": if let host { model.openLink(SmartEntry.HostFile(host: host.id, branch: words[1], path: words[2]).entry) }
        case "terminal": if let host { model.newHostTerminal(on: host) }
        case "close_terminals": for session in model.terminals.sessions { model.closeEntry(session.id, confirmed: true) }
        case "refresh": if let host, let context { await sync?.refresh(context, on: host) }
        case "refresh_files": model.refreshContents()
        case "new_chat": model.newChat(provider: .claude)
        case "context_show", "context_edit", "context_save", "context_attach", "context_remove", "context_reuse", "context_add":
            await chatContext(verb, words, model, host)
        case "start_chat":
            // Fixtures only: with `PreAgentFixturesOnly` no real CLI can start.
            guard UserDefaults.standard.bool(forKey: "PreAgentFixturesOnly"), let chat = model.chats.sessions.last else { return }
            model.chatText[chat.id] = words.dropFirst().joined(separator: " ")
            model.sendChat(chat.id)
        case "changes_pane": model.showWorkingChanges(of: model.chats.sessions.first { $0.place != nil && $0.place?.branch == words.dropFirst().first }?.place)
        case "dismiss":
            sync?.notice = nil
            sync?.management = nil
            model.message = nil
        case "remove_hosts":
            for old in hosts.list.hosts { hosts.remove(old.id) }
            model.refreshGit()
        default: break
        }
    }

    /// Chat context steps, through the same calls as the pills, the sidebar menu and the picker.
    private static func chatContext(_ verb: String, _ words: [String], _ model: IPadModel, _ host: ExecutionHostProfile?) async {
        guard let chat = model.chats.sessions.last, let root = model.workspace?.root else { return }
        func entry() -> SmartEntry? {
            switch words[1] {
            case "file": model.entry(for: root.appending(path: words[2]), isDirectory: false)
            case "diff", "hosttext": host.map { SmartEntry.HostFile(host: $0.id, branch: words[2], path: words[3]).entry }
            case "task": model.taskEntry(id: SmartEntry.configuredTaskID(label: words[2]))
            case "changes": .changes(count: 0)
            case "folder": model.mainEntry
            case "commit": model.git?.commits.first
            default: nil
            }
        }
        switch verb {
        case "context_show":
            for slot in model.area.layout.slots where slot.entry != chat.id { model.close(slot.pane, collapseSlot: true) }
            // In a pane: opening something beside a popup would dismiss it, and an empty chat with it.
            if model.area.layout.pane(containing: chat.id) == nil { model.open(chat.entry, asPopup: false) }
            if let entry = entry() {
                if words[1] == "hosttext" { model.hostModes[entry.id] = .hostFile }
                model.open(entry, splitting: .right)
            }
        case "context_edit":
            // Types a line at the top of an open file and selects it, without saving.
            let url = root.appending(path: words[1]), line = words.dropFirst(2).joined(separator: " ")
            let binding = model.binding(for: url)
            binding.wrappedValue = line + "\n" + binding.wrappedValue
            try? await Task.sleep(for: .milliseconds(600))
            func views(_ view: UIView) -> [UITextView] { ((view as? UITextView).map { [$0] } ?? []) + view.subviews.flatMap(views) }
            let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
            window.map(views)?.first { $0.text.hasPrefix(line) }?.selectedRange = NSRange(location: 0, length: (line as NSString).length)
        case "context_save": _ = await model.saveAsync(root.appending(path: words[1]))
        case "context_attach":
            guard let suggestion = model.chatSuggestions(for: chat.id, unsent: [], pinned: chat.pinnedContext).first else { return }
            model.pin(await suggestion.capture(), to: chat.id, source: suggestion.id)
        case "context_add": if let entry = entry() { model.addToContext(entry, of: chat.id) }
        case "context_remove":
            if let pin = chat.pinnedContext.first(where: { $0.attachment.title.contains(words[1]) }) { model.removeAttachment(pin.attachment, from: chat.id) }
        case "context_reuse":
            if let sent = chat.messages.flatMap(\.attachments).first(where: { $0.title.contains(words[1]) }) { model.pin(sent, to: chat.id) }
        default: break
        }
    }

    /// Approves the first use of a host, with a folder the script can remove.
    static func acceptFolder(_ model: IPadModel) {
        guard let review = model.hostBranches?.review, case .approve = review.kind else { return }
        review.project = nil
        review.folder = "~/pre-ipad-probe/Sample"
        review.finish(.approve)
    }

    #if canImport(PreGit)
    /// Commits the sample's files, unless it is a repository with commits already.
    static func createRepository(_ root: URL) throws {
        let isThere = FileManager.default.fileExists(atPath: root.appending(path: ".git").path)
        let repo = isThere ? try GitRepository.open(at: root) : try GitRepository.create(at: root, initialBranch: "main")
        try? PreFolder.applyGitSetting(main: root, keepOutOfGit: true)
        guard try repo.headCommit() == nil else { return }
        try repo.stage(["README.md", "Sources/App.swift", "Notes/todo.txt", "Changes.patch"])
        _ = try repo.commit(message: "initial", author: GitSignature(name: "Probe", email: "probe@pre.local"))
    }
    #endif
}
#endif
