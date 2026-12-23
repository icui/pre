#if os(iOS)
import EditorCore
import PreCore
import PreHostClient
import PreHostUI
import PreWorkspaceUI
import SwiftUI
import UIKit
#if canImport(PreGit)
import PreGit
#endif

/// A task entry: ready to run, or a run's status, command, Stop/Rerun, output and problems.
struct IPadTaskView: View {
    private struct OptionsTarget: Identifiable {
        let id = UUID()
        let task: TaskDefinition
    }
    @EnvironmentObject private var model: IPadModel
    @EnvironmentObject private var hosts: HostsModel
    @State private var optionsTarget: OptionsTarget?
    let entryID: SmartEntry.ID
    let inPopup: Bool

    var body: some View {
        Group {
            if let run = model.taskRuns.run(entryID) {
                VStack(spacing: 0) {
                    header(run)
                    if let banner = remoteBanner(for: run) {
                        Divider()
                        HStack(spacing: 8) {
                            Image(systemName: banner.symbol)
                                .foregroundStyle(banner.color)
                                .font(.caption)
                            Text(banner.text)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                            Spacer(minLength: 8)
                            if banner.canRetry {
                                Button("Retry") { model.retryRemoteTask(run.id) }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                    }
                    Divider()
                    output(run)
                    let found = model.problems.problems(for: run.id)
                    if !found.isEmpty {
                        Divider()
                        problemStrip(found)
                    }
                }
            } else if let task = model.configuredTask(for: entryID) {
                ready(task)
            } else {
                ContentUnavailableView("This Task Is No Longer Available", systemImage: "hammer")
            }
        }
        .sheet(item: $optionsTarget) { target in
            IPadRunOptionsSheet(task: target.task, model: model, hosts: hosts)
        }
    }

    private func remoteBanner(for run: TaskRun) -> (symbol: String, color: Color, text: String, canRetry: Bool)? {
        if let state = model.remoteTaskStates[run.id] {
            switch state {
            case .connecting:
                return ("network", .secondary, "Connecting to \(run.host.displayName)…", false)
            case .waiting(let reason):
                return ("exclamationmark.triangle", .orange, "Reconnecting to \(run.host.displayName): \(reason)", true)
            case .stopped(let reason):
                return ("wifi.slash", .red, "Disconnected from \(run.host.displayName): \(reason)", true)
            case .attached, .detached, .ended, .lost:
                break
            }
        }
        if let notice = model.remoteTaskNotices[run.id], !notice.isEmpty {
            return ("info.circle", .secondary, notice, false)
        }
        return nil
    }

    private func header(_ run: TaskRun) -> some View {
        HStack(spacing: 10) {
            status(run.state)
            VStack(alignment: .leading, spacing: 2) {
                Text(run.resolvedCommand)
                    .font(.system(.callout, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                HStack(spacing: 6) {
                    Text("\(run.host.displayName) · \(WindowProblems.displayPath(for: run.workingDirectory, workspaceRoot: model.workspace?.root))")
                    if let remoteID = run.remoteWorktreeID {
                        Text(run.isLiveWorktree ? "· Live \(remoteID.prefix(8))" : (run.reusedWorktree ? "· Cached \(remoteID.prefix(8))" : "· Snapshot \(remoteID.prefix(8))"))
                            .foregroundStyle(run.isLiveWorktree ? .orange : .secondary)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer(minLength: 8)
            if run.isRunning {
                Button("Stop", systemImage: "stop.fill") { model.stopTask(run.id) }
                    .accessibilityIdentifier("PreTaskStop")
            } else {
                Button("Rerun", systemImage: "arrow.clockwise") { model.rerunTask(run.id) }
                    .disabled(model.startingRemoteReruns.contains(run.id))
                    .accessibilityIdentifier("PreTaskRerun")
                Button("Options", systemImage: "slider.horizontal.3") { optionsTarget = OptionsTarget(task: run.task) }
                    .labelStyle(.iconOnly)
                    .accessibilityLabel("Run with Options")
            }
        }
        .buttonStyle(.bordered)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private func status(_ state: TaskRun.State) -> some View {
        switch state {
        case .running:
            Label("Running", systemImage: "circle.dotted").foregroundStyle(.secondary)
        case .exited(0):
            Label("Succeeded", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .exited(let code):
            Label("Exited (\(code))", systemImage: "xmark.circle.fill").foregroundStyle(.red)
        case .stopped:
            Label("Stopped", systemImage: "stop.circle").foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func output(_ run: TaskRun) -> some View {
        let output = model.taskOutput(for: run.id)
        let _ = model.taskOutputRevision
        VStack(spacing: 0) {
            if let output, output.droppedBytes > 0 || output.droppedProblems > 0 {
                Text(limitNote(output))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(.quaternary.opacity(0.5))
            }
            TaskOutputText(text: OutputLinkDetector.stripANSI(output?.text ?? "")) { line in
                let mapping = output?.pathMapping
                guard let link = OutputLinkDetector.detect(in: line, workingDirectory: run.workingDirectory,
                                                           pathMapping: mapping).first else { return }
                let pseudo = TaskProblem(id: "", taskRunID: run.id, taskLabel: run.title, fileURL: link.fileURL,
                                         displayPath: WindowProblems.displayPath(for: link.fileURL, workspaceRoot: model.workspace?.root),
                                         line: link.line, column: link.column, severity: link.severity,
                                         message: link.message, rawLine: line)
                model.openTaskProblem(pseudo, inPopup: inPopup)
            }
        }
    }

    private func limitNote(_ output: TaskRunOutput) -> String {
        var parts: [String] = []
        if output.droppedBytes > 0 {
            parts.append("Showing the newest \(TaskRunOutput.maxBytes.formatted(.byteCount(style: .file))) of output")
        }
        if output.droppedProblems > 0 {
            parts.append("\(output.droppedProblems.formatted()) more problems not listed")
        }
        return parts.joined(separator: " · ")
    }

    private func problemStrip(_ found: [TaskProblem]) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(found.prefix(50)) { problem in
                    Button {
                        model.openTaskProblem(problem, inPopup: inPopup)
                    } label: {
                        HStack(spacing: 4) {
                            Label(problem.fileURL.lastPathComponent + ":" + problem.locationLabel, systemImage: problem.severity.symbol)
                                .font(.system(.caption, design: .monospaced))
                                .labelStyle(SeverityLabelStyle(severity: problem.severity))
                            if problem.isStale {
                                Text("Changed")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.orange)
                            }
                        }
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .scrollIndicators(.hidden)
    }

    private func ready(_ task: TaskDefinition) -> some View {
        let host = model.taskHost
        return VStack(spacing: 14) {
            Image(systemName: "hammer")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text(task.label).font(.title2.weight(.semibold))
            Text(task.commandPreview)
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
            HStack(spacing: 10) {
                Button {
                    model.runTask(task)
                } label: {
                    Label(host.map { "Run on \($0.displayName)" } ?? "Run", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("PreTaskRun")

                if host != nil {
                    Button {
                        optionsTarget = OptionsTarget(task: task)
                    } label: {
                        Label("Run with Options…", systemImage: "slider.horizontal.3")
                    }
                    .buttonStyle(.bordered)
                }
            }
            if host == nil {
                Text("Choose an execution host in Hosts to run tasks from this iPad.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .id(hosts.selected?.id)
    }
}

/// Problems from every run in this project, grouped by file. Tapping one opens it at its line.
struct IPadProblemsView: View {
    @EnvironmentObject private var model: IPadModel
    let inPopup: Bool

    var body: some View {
        if model.problems.isEmpty {
            ContentUnavailableView("No Problems", systemImage: "checkmark.circle",
                                   description: Text("Errors and warnings from task output appear here."))
        } else {
            List {
                ForEach(model.problems.byFile) { group in
                    Section {
                        ForEach(group.problems) { problem in
                            Button {
                                model.openTaskProblem(problem, inPopup: inPopup)
                            } label: {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Image(systemName: problem.severity.symbol)
                                        .foregroundStyle(problem.severity.color)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(problem.message.isEmpty ? problem.rawLine : problem.message)
                                            .foregroundStyle(.primary)
                                            .lineLimit(3)
                                        if problem.isStale {
                                            Text("Changed since run")
                                                .font(.caption2.weight(.medium))
                                                .foregroundStyle(.orange)
                                        }
                                    }
                                    Spacer(minLength: 8)
                                    Text(problem.locationLabel)
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    } header: {
                        Text(group.displayPath)
                    }
                }
            }
            .listStyle(.insetGrouped)
        }
    }
}

private struct SeverityLabelStyle: LabelStyle {
    let severity: TaskProblem.Severity

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.foregroundStyle(severity.color)
            configuration.title.foregroundStyle(.primary)
        }
    }
}

extension TaskProblem.Severity {
    var symbol: String {
        switch self {
        case .error: "xmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        default: "info.circle"
        }
    }

    var color: Color {
        switch self {
        case .error: .red
        case .warning: .orange
        default: .secondary
        }
    }
}

/// Read-only, selectable monospaced output that follows new text while scrolled to the end.
/// Tapping a line hands it to `onTapLine`, which opens a `path:line` location in it.
private struct TaskOutputText: UIViewRepresentable {
    let text: String
    let onTapLine: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        view.textContainerInset = UIEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        view.backgroundColor = .clear
        view.alwaysBounceVertical = true
        view.accessibilityIdentifier = "PreTaskOutput"
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        tap.delegate = context.coordinator
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.onTapLine = onTapLine
        guard view.text != text else { return }
        let atEnd = view.contentOffset.y + view.bounds.height >= view.contentSize.height - 24
        view.text = text
        if atEnd, !text.isEmpty {
            view.layoutIfNeeded()
            view.scrollRangeToVisible(NSRange(location: (text as NSString).length - 1, length: 1))
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var onTapLine: (String) -> Void = { _ in }

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view as? UITextView,
                  let position = view.closestPosition(to: gesture.location(in: view)),
                  let range = view.tokenizer.rangeEnclosingPosition(position, with: .paragraph, inDirection: .storage(.backward))
                    ?? view.tokenizer.rangeEnclosingPosition(position, with: .paragraph, inDirection: .storage(.forward)),
                  let line = view.text(in: range) else { return }
            onTapLine(line.trimmingCharacters(in: .newlines))
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}

/// Approve a task's first run on a host, or explain that a host is needed.
struct IPadTaskPromptModifier: ViewModifier {
    @EnvironmentObject private var model: IPadModel

    func body(content: Content) -> some View {
        content.alert(title, isPresented: Binding(get: { model.taskPrompt != nil }, set: { if !$0 { model.taskPrompt = nil } }),
                      presenting: model.taskPrompt) { prompt in
            switch prompt {
            case .approve(let approval):
                Button("Run Task") { model.approve(approval) }
                Button("Cancel", role: .cancel) {}
            case .includeDrafts(let approval, _):
                Button("Include Unsaved Changes") { model.confirmDrafts(approval, include: true) }
                Button("Use Saved Files") { model.confirmDrafts(approval, include: false) }
                Button("Cancel", role: .cancel) {}
            case .includeUntracked(let approval, let files):
                Button("Tracked Files Only") { model.confirmUntracked(approval, files: []) }
                Button("Include Untracked Files") { model.confirmUntracked(approval, files: files) }
                Button("Cancel", role: .cancel) {}
            case .needsHost:
                Button("OK", role: .cancel) {}
            case .unconfirmedStop(let record):
                Button("Keep", role: .cancel) {}
                Button("Remove from Pre", role: .destructive) {
                    guard let run = model.taskRuns.entry(for: record.id) else { return }
                    model.forgetTaskRun(run.id)
                    model.removeFromLayout(run.id)
                }
            }
        } message: { prompt in
            switch prompt {
            case .approve(let approval):
                let origin = approval.task.source == .detected
                    ? "Detected from \(approval.workspaceRoot.lastPathComponent)’s build files."
                    : "From \(approval.workspaceRoot.lastPathComponent)/.pre/tasks.json."
                Text("""
                \(approval.resolved.displayCommand)

                Host: \(approval.host.displayName)
                Folder: \(WindowProblems.displayPath(for: approval.resolved.workingDirectory, workspaceRoot: approval.workspaceRoot))
                \(origin)

                Pre remembers your approval for this task in this project on this host until the task changes.
                """)
            case .includeDrafts(_, let count):
                Text((count == 1 ? "1 open file has" : "\(count) open files have")
                     + " unsaved changes. The snapshot can start from them or from the saved files. Your editors stay unsaved either way.")
            case .includeUntracked(_, let files):
                let listed = files.prefix(6).map { path in
                    GitTransfer.looksSecret(path) ? "• \(path) (may hold a secret)" : "• \(path)"
                }.joined(separator: "\n")
                let more = files.count > 6 ? "\n…and \(files.count - 6) more" : ""
                Text("\(files.count == 1 ? "1 file isn’t" : "\(files.count) files aren’t") tracked by Git yet:\n\(listed)\(more)")
            case .unconfirmedStop(let record):
                Text("The build may still be running on \(record.hostName). Keep it to try again later, or remove it from this iPad and lose the ability to reconnect.")
            case .needsHost(let label):
                Text("“\(label)” runs on an execution host. Add or choose one in Hosts, then run it again.")
            }
        }
        .alert(model.staleDiagnosticPrompt?.isLiveWorktree == true ? "Diagnostic From Live Host Worktree" : "File Changed Since Build Ran",
               isPresented: Binding(get: { model.staleDiagnosticPrompt != nil }, set: { if !$0 { model.staleDiagnosticPrompt = nil } }),
               presenting: model.staleDiagnosticPrompt) { prompt in
            Button(prompt.isLiveWorktree ? "Open Local Copy at Line \(prompt.line)" : "Open at Line \(prompt.line)") {
                model.openProblem(prompt.fileURL, line: prompt.line, column: prompt.column, inPopup: prompt.inPopup)
            }
            Button("Cancel", role: .cancel) {}
        } message: { prompt in
            if prompt.isLiveWorktree {
                let wt = prompt.worktreeID.map { "worktree \($0.prefix(8))" } ?? "a live worktree"
                let host = prompt.hostName ?? "the host"
                Text("\(prompt.displayPath) was built in \(wt) on \(host). Your local copy may differ and line \(prompt.line) may not match.")
            } else {
                Text("\(prompt.displayPath) changed locally since “\(prompt.taskLabel)” started. Line \(prompt.line) may have shifted.")
            }
        }
    }

    private var title: String {
        switch model.taskPrompt {
        case .approve(let approval)?:
            approval.task.source == .detected ? "Run detected task “\(approval.task.label)”?" : "Run workspace task “\(approval.task.label)”?"
        case .includeDrafts(let approval, _)?:
            "Include unsaved changes for “\(approval.task.label)”?"
        case .includeUntracked(let approval, _)?:
            "Include untracked files for “\(approval.task.label)”?"
        case .needsHost?: "Choose an Execution Host"
        case .unconfirmedStop(let record)?: "Couldn’t confirm that “\(record.label)” stopped."
        case nil: ""
        }
    }
}

/// Execution picker for iPad tasks: Clean Snapshot (with opt-in untracked files) or an explicit
/// live worktree on the selected host (never cleaned or reset).
private struct IPadRunOptionsSheet: View {
    enum Target: Hashable {
        case cleanSnapshot
        case live(id: String, path: String, label: String)
    }

    let task: TaskDefinition
    @ObservedObject var model: IPadModel
    @ObservedObject var hosts: HostsModel
    @Environment(\.dismiss) private var dismiss

    @State private var target: Target = .cleanSnapshot
    @State private var remoteWorktrees: [ManagedWorktreeStatus] = []
    @State private var loadingWorktrees = false
    @State private var untrackedPaths: [String] = []
    @State private var selectedUntracked: Set<String> = []
    @State private var includeDrafts = true
    @State private var draftCount = 0

    var body: some View {
        NavigationStack {
            Form {
                Section("Destination") {
                    Picker("Isolation", selection: $target) {
                        Text("Clean Snapshot (reuses idle build cache)").tag(Target.cleanSnapshot)
                        ForEach(remoteWorktrees) { status in
                            Text("Build in \(status.id.prefix(8)) · \(status.label) (\(status.summary))")
                                .tag(Target.live(id: status.id, path: status.path, label: status.label))
                        }
                    }
                    if loadingWorktrees {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("Loading host worktrees…").foregroundStyle(.secondary)
                        }
                    }
                    if case .live(let id, _, _) = target {
                        Text("Inputs are live in worktree \(id.prefix(8)). Pre captures its starting revision and never cleans or resets its files.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Sends a verified clean snapshot to \(hosts.selected?.name ?? "the host"). Reuses an idle clean build worktree and its caches when safe.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                if case .cleanSnapshot = target {
                    if draftCount > 0 {
                        Section("Unsaved Changes") {
                            Toggle("Include unsaved changes in \(draftCount == 1 ? "1 file" : "\(draftCount) files")",
                                   isOn: $includeDrafts)
                        }
                    }
                    if !untrackedPaths.isEmpty {
                        Section("Untracked Files (opt-in)") {
                            ForEach(untrackedPaths, id: \.self) { path in
                                Toggle(isOn: Binding(
                                    get: { selectedUntracked.contains(path) },
                                    set: { on in
                                        if on { selectedUntracked.insert(path) }
                                        else { selectedUntracked.remove(path) }
                                    }
                                )) {
                                    HStack {
                                        Text(path)
                                        if GitTransfer.looksSecret(path) {
                                            Label("may hold a secret", systemImage: "key")
                                                .font(.caption)
                                                .foregroundStyle(.orange)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Run “\(task.label)”")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Run") {
                        let chosenTarget = target
                        let chosenDrafts = includeDrafts
                        let chosenUntracked = untrackedPaths.filter(selectedUntracked.contains)
                        dismiss()
                        // Defer one tick so any trust/drafts alert presents after the sheet dismisses.
                        DispatchQueue.main.async {
                            switch chosenTarget {
                            case .cleanSnapshot:
                                model.runTask(task, liveWorktree: nil, includeDrafts: chosenDrafts,
                                              includeUntracked: chosenUntracked)
                            case .live(let id, let path, _):
                                model.runTask(task, liveWorktree: (id, path))
                            }
                        }
                    }
                }
            }
            .task { await loadOptions() }
        }
    }

    private func loadOptions() async {
        #if canImport(PreGit)
        guard let root = model.workspace?.root else { return }
        if let repoRoot = try? await Task.detached(operation: { try EmbeddedGitTransfer.repositoryRoot(root) }).value {
            let drafts = model.unsavedDrafts(in: repoRoot)
            draftCount = drafts.count
            if let preview = try? await Task.detached(operation: {
                try EmbeddedGitTransfer.preview(workspace: root, drafts: drafts.keys.sorted())
            }).value {
                untrackedPaths = preview.untracked
            }
            if let profile = hosts.selected, let project = try? HostProjectIDs.identity(for: repoRoot) {
                loadingWorktrees = true
                defer { loadingWorktrees = false }
                if let connection = try? await hosts.backend.open(profile, workspace: project, progress: { _ in }) {
                    defer { connection.close() }
                    if let list = try? await connection.worktrees() {
                        remoteWorktrees = list.filter { $0.problem == nil }
                    }
                }
            }
        }
        #endif
    }
}
#endif
