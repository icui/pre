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

struct TaskMenuItems: View {
    @EnvironmentObject private var model: IPadModel
    let selectOnly: Bool

    var body: some View {
        let tasks = model.tasksCatalog.workspaceAndDetected
        let detected = tasks.filter { $0.source == .detected }
        if tasks.isEmpty { Text("No Tasks Defined") }
        items(tasks.filter { $0.source != .detected })
        if !detected.isEmpty {
            Section("Detected") { items(detected) }
        }
        Divider()
        Button("Edit Workspace Tasks…", systemImage: "pencil") { model.editWorkspaceTasks() }
    }

    private func items(_ tasks: [TaskDefinition]) -> some View {
        ForEach(tasks, id: \.label) { task in
            if selectOnly {
                Toggle(task.label, isOn: Binding(
                    get: { model.toolbarTask?.label == task.label },
                    set: { _ in model.selectedTaskLabel = task.label }
                ))
            } else {
                Button(task.label) { model.runTask(task) }
            }
        }
    }
}

struct TaskToolbarControl: View {
    @EnvironmentObject private var model: IPadModel

    var body: some View {
        if let task = model.toolbarTask {
            let running = model.taskRuns.runs.filter(\.isRunning)
            let active = running.first { $0.task.label == task.label } ?? running.first
            HStack(spacing: 0) {
                Button {
                    if let active { model.stopTask(active.id) }
                    else { model.runTask(task) }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: active == nil ? "play.fill" : "stop.fill")
                        Text(active?.task.label ?? task.label).lineLimit(1).frame(maxWidth: 110)
                    }
                }
                .accessibilityLabel(active.map { "Stop " + $0.task.label } ?? (model.taskHost?.title("Run \(task.label)") ?? "Run \(task.label)"))
                Menu {
                    TaskMenuItems(selectOnly: true)
                } label: {
                    Image(systemName: "chevron.down").frame(minWidth: 32)
                }
                .accessibilityLabel("Select Task")
            }
        } else {
            Button("Configure Task", systemImage: "hammer") { model.editWorkspaceTasks() }
        }
    }
}

/// A task entry: ready to run, or a run's status, command, Stop/Rerun, output and problems.
struct IPadTaskView: View {
    @EnvironmentObject private var model: IPadModel
    /// Observed for the names of its hosts.
    @EnvironmentObject private var hosts: HostsModel
    let entryID: SmartEntry.ID
    let inPopup: Bool

    var body: some View {
        Group {
            if let run = model.taskRuns.run(entryID) {
                VStack(spacing: 0) {
                    header(run)
                    if let hostID = model.startingRemoteRuns[run.id], let sync = model.hostSync {
                        Divider()
                        HostStartingStatus(sync: sync, hostID: hostID, hostName: run.host.displayName)
                            .font(.caption)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                    } else if let banner = remoteBanner(for: run) {
                        Divider()
                        HStack(spacing: 8) {
                            Image(systemName: banner.symbol)
                                .foregroundStyle(banner.color)
                                .font(.caption)
                            Text(banner.text)
                                .font(.caption)
                                .foregroundStyle(.paneSecondary)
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
            if model.startingRemoteRuns[run.id] != nil {
                Label("Starting", systemImage: "circle.dotted").foregroundStyle(.paneSecondary)
            } else {
                status(run.state).fixedSize()
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(run.resolvedCommand)
                    .font(.system(.callout, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                HStack(spacing: 6) {
                    Text("\(run.host.displayName) · \(WindowProblems.displayPath(for: run.workingDirectory, workspaceRoot: model.workspace?.root))")
                }
                .font(.caption)
                .foregroundStyle(.paneSecondary)
                .lineLimit(1)
            }
            Spacer(minLength: 8)
            if run.isRunning {
                Button("Stop", systemImage: "stop.fill") { model.stopTask(run.id) }
                    .accessibilityIdentifier("PreTaskStop")
            } else {
                // A narrow pane has room only for the verb; the host is named beside it.
                ViewThatFits(in: .horizontal) {
                    ForEach([run.host.title("Rerun"), "Rerun"], id: \.self) { title in
                        Button(title, systemImage: "arrow.clockwise") { model.rerunTask(run.id) }.fixedSize()
                    }
                }
                .disabled(model.startingRemoteReruns.contains(run.id))
                .accessibilityLabel(run.host.title("Rerun"))
                .accessibilityIdentifier("PreTaskRerun")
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
            Label("Running", systemImage: "circle.dotted").foregroundStyle(.paneSecondary)
        case .exited(0):
            Label("Succeeded", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .exited(let code):
            Label("Exited (\(code))", systemImage: "xmark.circle.fill").foregroundStyle(.red)
        case .stopped:
            Label("Stopped", systemImage: "stop.circle").foregroundStyle(.paneSecondary)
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
                    .foregroundStyle(.paneSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(PaneColors.inputBackground)
            }
            let tasksFileURL: URL? = {
                guard let task = model.configuredTask(for: run.id),
                      task.source == .workspace,
                      let root = model.workspace?.root else { return nil }
                let url = TasksFile.workspaceURL(mainFolder: root)
                return FileManager.default.fileExists(atPath: url.path) ? url : nil
            }()
            TaskOutputText(
                text: OutputLinkDetector.stripANSI(output?.text ?? ""),
                detectLink: { line in
                    OutputLinkDetector.detect(in: line, workingDirectory: run.workingDirectory,
                                              pathMapping: output?.pathMapping).first
                },
                onOpenLink: { link, line in
                    let pseudo = TaskProblem(id: "", taskRunID: run.id, taskLabel: run.title, fileURL: link.fileURL,
                                             displayPath: WindowProblems.displayPath(for: link.fileURL, workspaceRoot: model.workspace?.root),
                                             line: link.line, column: link.column, severity: link.severity,
                                             message: link.message, rawLine: line)
                    model.openTaskProblem(pseudo, inPopup: inPopup)
                },
                isRunning: run.isRunning,
                canRerun: !model.startingRemoteReruns.contains(run.id),
                hasProblems: run.problemCount > 0,
                onStop: { model.stopTask(run.id) },
                onRerun: { model.rerunTask(run.id) },
                onShowProblems: { model.showProblems() },
                onEditTasks: tasksFileURL.map { url in { model.open(model.entry(for: url, isDirectory: false)) } }
            )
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
                    .compactContextMenu {
                        ContextMenuItem.button("Open", systemImage: "arrow.up.forward.square") {
                            model.openTaskProblem(problem, inPopup: inPopup)
                        }
                        ContextMenuItem.button("Open in Pane", systemImage: "rectangle.inset.filled") {
                            model.openTaskProblem(problem, inPopup: false)
                        }
                        ContextMenuItem.divider
                        ContextMenuItem.button(
                            EditorCommand.openContainingFolder.descriptor.title,
                            systemImage: "folder",
                            disabled: !model.canOpenContainingFolder(problem.fileURL)
                        ) {
                            model.openContainingFolder(problem.fileURL)
                        }
                    }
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
                .foregroundStyle(.paneSecondary)
            Text(task.label).font(.title2.weight(.semibold))
            Text(task.commandPreview)
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(.paneSecondary)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
            if let host {
                Button { model.runTask(task) } label: { Label(host.title("Run"), systemImage: "play.fill") }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("PreTaskRun")
            } else {
                Menu { IPadRunLocationMenu() } label: { Label("Choose Host", systemImage: "server.rack") }
                    // It opens upward here, which would reverse it.
                    .menuOrder(.fixed)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("PreTaskChooseHost")
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .id(model.runHost?.id)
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
                                        .foregroundStyle(.paneSecondary)
                                }
                            }
                            .compactContextMenu(wholeRow: true) {
                                ContextMenuItem.button("Open", systemImage: "arrow.up.forward.square") {
                                    model.openTaskProblem(problem, inPopup: inPopup)
                                }
                                ContextMenuItem.button("Open in Pane", systemImage: "rectangle.inset.filled") {
                                    model.openTaskProblem(problem, inPopup: false)
                                }
                                ContextMenuItem.divider
                                ContextMenuItem.button(
                                    EditorCommand.openContainingFolder.descriptor.title,
                                    systemImage: "folder",
                                    disabled: !model.canOpenContainingFolder(problem.fileURL)
                                ) {
                                    model.openContainingFolder(problem.fileURL)
                                }
                            }
                            .listRowBackground(PaneColors.inputBackground)
                        }
                    } header: {
                        Text(group.displayPath)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                            .compactContextMenu(highlight: .rounded) {
                                ContextMenuItem.button(
                                    EditorCommand.openContainingFolder.descriptor.title,
                                    systemImage: "folder",
                                    disabled: !model.canOpenContainingFolder(group.fileURL)
                                ) {
                                    model.openContainingFolder(group.fileURL)
                                }
                            }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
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
/// Tapping a line opens any `path:line` location in it, and the native edit menu adds task
/// actions (Open location, Stop/Rerun Task, Show Problems) alongside Copy and Select All.
private struct TaskOutputText: UIViewRepresentable {
    let text: String
    let detectLink: (String) -> DetectedOutputLink?
    let onOpenLink: (DetectedOutputLink, String) -> Void
    let isRunning: Bool
    let canRerun: Bool
    let hasProblems: Bool
    let onStop: () -> Void
    let onRerun: () -> Void
    let onShowProblems: () -> Void
    let onEditTasks: (() -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.delegate = context.coordinator
        view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        view.textContainerInset = UIEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        view.backgroundColor = .clear
        view.textColor = .paneLabel
        view.alwaysBounceVertical = true
        view.accessibilityIdentifier = "PreTaskOutput"
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        tap.delegate = context.coordinator
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.detectLink = detectLink
        context.coordinator.onOpenLink = onOpenLink
        context.coordinator.isRunning = isRunning
        context.coordinator.canRerun = canRerun
        context.coordinator.hasProblems = hasProblems
        context.coordinator.onStop = onStop
        context.coordinator.onRerun = onRerun
        context.coordinator.onShowProblems = onShowProblems
        context.coordinator.onEditTasks = onEditTasks
        guard view.text != text else { return }
        let atEnd = view.contentOffset.y + view.bounds.height >= view.contentSize.height - 24
        view.text = text
        if atEnd, !text.isEmpty {
            view.layoutIfNeeded()
            view.scrollRangeToVisible(NSRange(location: (text as NSString).length - 1, length: 1))
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate, UITextViewDelegate {
        var detectLink: (String) -> DetectedOutputLink? = { _ in nil }
        var onOpenLink: (DetectedOutputLink, String) -> Void = { _, _ in }
        var isRunning = false
        var canRerun = true
        var hasProblems = false
        var onStop: () -> Void = {}
        var onRerun: () -> Void = {}
        var onShowProblems: () -> Void = {}
        var onEditTasks: (() -> Void)?

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view as? UITextView,
                  let position = view.closestPosition(to: gesture.location(in: view)),
                  let range = view.tokenizer.rangeEnclosingPosition(position, with: .paragraph, inDirection: .storage(.backward))
                    ?? view.tokenizer.rangeEnclosingPosition(position, with: .paragraph, inDirection: .storage(.forward)),
                  let raw = view.text(in: range) else { return }
            let line = raw.trimmingCharacters(in: .newlines)
            if let link = detectLink(line) {
                onOpenLink(link, line)
            }
        }

        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange,
                      suggestedActions: [UIMenuElement]) -> UIMenu? {
            var children: [UIMenuElement] = []
            let nsText = (textView.text ?? "") as NSString
            if range.location <= nsText.length {
                let lineRange = nsText.lineRange(for: NSRange(location: range.location, length: 0))
                let line = nsText.substring(with: lineRange).trimmingCharacters(in: .newlines)
                if let link = detectLink(line) {
                    let column = link.column.map { ":\($0)" } ?? ""
                    let title = "Open \(link.fileURL.lastPathComponent):\(link.line)\(column)"
                    children.append(UIMenu(options: .displayInline, children: [
                        UIAction(title: title, image: UIImage(systemName: "arrow.up.forward.square")) { [weak self] _ in
                            self?.onOpenLink(link, line)
                        }
                    ]))
                }
            }
            children.append(contentsOf: suggestedActions)
            var taskActions: [UIMenuElement] = []
            if isRunning {
                taskActions.append(UIAction(title: "Stop Task", image: UIImage(systemName: "stop.fill")) { [weak self] _ in
                    self?.onStop()
                })
            } else {
                taskActions.append(UIAction(title: "Rerun Task", image: UIImage(systemName: "arrow.clockwise"),
                                            attributes: canRerun ? [] : .disabled) { [weak self] _ in
                    self?.onRerun()
                })
            }
            if hasProblems {
                taskActions.append(UIAction(title: "Show Problems", image: UIImage(systemName: "exclamationmark.triangle")) { [weak self] _ in
                    self?.onShowProblems()
                })
            }
            if let onEditTasks {
                taskActions.append(UIAction(title: "Edit tasks.json", image: UIImage(systemName: "doc.text")) { _ in
                    onEditTasks()
                })
            }
            children.append(UIMenu(options: .displayInline, children: taskActions))
            return UIMenu(children: children)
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
                Button(approval.host.title("Run")) { model.approve(approval) }
                Button("Cancel", role: .cancel) {}
            case .includeDrafts(let approval, _):
                Button("Include Unsaved Changes") { model.confirmDrafts(approval, include: true) }
                Button("Use Saved Files") { model.confirmDrafts(approval, include: false) }
                Button("Cancel", role: .cancel) {}
            case .needsHost(let task):
                ForEach(model.hosts?.list.hosts ?? []) { host in
                    Button("Run on \(host.name)") { model.runTask(task, choosing: host) }
                }
                Button("Add Host…") { model.addRunHost() }
                Button("Cancel", role: .cancel) {}
            case .unconfirmedStop(let record):
                Button("Keep", role: .cancel) {}
                Button("Remove from Pre", role: .destructive) {
                    guard let run = model.taskRuns.entry(for: record.id) else { return }
                    model.forgetTaskRun(run.id)
                    model.removeFromLayout(run.id)
                }
            case .closeRunning(let id, _):
                Button("Terminate", role: .destructive) { model.closeEntry(id, confirmed: true) }
                Button("Cancel", role: .cancel) {}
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
                     + " unsaved changes. It can use them or the saved files. Your editors stay unsaved either way.")
            case .unconfirmedStop(let record):
                Text("The build may still be running on \(record.hostName). Keep it to try again later, or remove it from this iPad and lose the ability to reconnect.")
            case .closeRunning:
                Text("Closing it ends the running command.")
            case .needsHost(let task):
                Text("“\(task.label)” needs a host. Your files stay on this iPad. This project’s tasks, terminals and new chats run on the host you choose from now on.")
            }
        }
        .alert("File Changed Since Build Ran",
               isPresented: Binding(get: { model.staleDiagnosticPrompt != nil }, set: { if !$0 { model.staleDiagnosticPrompt = nil } }),
               presenting: model.staleDiagnosticPrompt) { prompt in
            Button("Open at Line \(prompt.line)") {
                model.openProblem(prompt.fileURL, line: prompt.line, column: prompt.column, inPopup: prompt.inPopup)
            }
            Button("Cancel", role: .cancel) {}
        } message: { prompt in
            Text("\(prompt.displayPath) has changed since “\(prompt.taskLabel)” started, or was different on the host. Line \(prompt.line) may have shifted.")
        }
    }

    private var title: String {
        switch model.taskPrompt {
        case .approve(let approval)?:
            approval.task.source == .detected ? "Run detected task “\(approval.task.label)”?" : "Run workspace task “\(approval.task.label)”?"
        case .includeDrafts(let approval, _)?:
            "Include unsaved changes for “\(approval.task.label)”?"
        case .needsHost?: "Choose Host"
        case .unconfirmedStop(let record)?: "Couldn’t confirm that “\(record.label)” stopped."
        case .closeRunning(_, let label)?: "Terminate the running process in “\(label)”?"
        case nil: ""
        }
    }
}
#endif
