#if os(iOS)
import EditorCore
import Foundation

/// `-PreiPadTaskSteps "run; approve; wait 1; stop; rerun; wait 2; link"` (simulator checks only,
/// see docs/TEMPORARY.md): drives the task controls through the same model calls as their
/// buttons, since the simulator has no UI automation, and writes the run state after each step
/// to `Library/Application Support/TaskProbe.json`. It clears saved task approvals first. Steps: `run` (the first workspace task),
/// `approve`, `cancel`, `stop`, `rerun`, `link` (open the current run's first problem),
/// `problems` (open Problems), `wait <seconds>`.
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
        case "link":
            if let current, let problem = model.problems.problems(for: current).first {
                model.openProblem(problem.fileURL, line: problem.line, column: problem.column, inPopup: false)
            }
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
        case .includeUntracked(let approval, let files)?: "include \(files.count) untracked for \(approval.task.label)"
        case .unconfirmedStop(let record)?: "unconfirmed stop for \(record.label)"
        case .needsHost(let label)?: "needs host for \(label)"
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
            trusted: trusted,
            variables: model.workspace.map { workspace in
                let v = model.taskVariables(root: workspace.root)
                return "\(v.file?.lastPathComponent ?? "-") \(v.line.map(String.init) ?? "-"):\(v.column.map(String.init) ?? "-") \(v.selection ?? "-")"
            } ?? "")
    }
}
#endif
