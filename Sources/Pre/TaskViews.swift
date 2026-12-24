import AppKit
import EditorCore
import PreWorkspaceUI
import SwiftUI

/// Main-area view for an idle configured workspace build entry (`task:<label>`) before it has been
/// run in this session: shows the command, working directory, execution mode, and quick actions to
/// run or edit the task.
struct ConfiguredTaskReadyView: View {
    let task: TaskDefinition
    @ObservedObject var window: WorkspaceWindowModel

    private var sortedEnv: [(key: String, value: String)] {
        task.env.sorted { $0.key < $1.key }.map { (key: $0.key, value: $0.value) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: "hammer")
                        .font(.title2)
                        .foregroundStyle(.paneSecondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(task.label)
                            .font(.title2.weight(.semibold))
                        Text(task.source == .workspace ? "Workspace task · .pre/tasks.json" : "Global task")
                            .font(.callout)
                            .foregroundStyle(.paneSecondary)
                    }
                    Spacer(minLength: 8)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Command")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.paneSecondary)
                        .textCase(.uppercase)
                    Text(verbatim: task.commandPreview)
                        .font(.system(.body, design: .monospaced))
                        .popupSafeTextSelection()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .paneCardSurface(cornerRadius: 8)
                }

                VStack(alignment: .leading, spacing: 8) {
                    detailRow("Working Directory", value: task.cwd?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? task.cwd! : "${workspaceRoot}")
                    detailRow("Execution", value: task.shell == true ? "Runs in a shell" : "Runs directly (no shell)")
                    if !sortedEnv.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Environment")
                                .font(.callout)
                                .foregroundStyle(.paneSecondary)
                            VStack(alignment: .leading, spacing: 3) {
                                ForEach(sortedEnv, id: \.key) { row in
                                    Text(verbatim: "\(row.key)=\(row.value)")
                                        .font(.system(.caption, design: .monospaced))
                                        .foregroundStyle(.paneSecondary)
                                        .popupSafeTextSelection()
                                }
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .paneCardSurface(cornerRadius: 6)
                        }
                    }
                }

                HStack(spacing: 10) {
                    Button {
                        window.runTask(task)
                    } label: {
                        Label("Run", systemImage: "play.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .accessibilityIdentifier("PreConfiguredTaskRunButton")

                    if window.git != nil, !task.runsInNewWorktree {
                        Button("Run in New Worktree") { window.runInNewWorktree(task) }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("PreConfiguredTaskWorktreeButton")
                    }

                    Button {
                        window.showTasksEditor(scope: task.source, selectingLabel: task.label)
                    } label: {
                        Label("Edit Task…", systemImage: "slider.horizontal.3")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("PreConfiguredTaskEditButton")

                    Button {
                        if task.source == .workspace {
                            window.editWorkspaceTasks()
                        } else {
                            window.editGlobalTasks()
                        }
                    } label: {
                        Label("Open tasks.json", systemImage: "curlybraces")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("PreConfiguredTaskOpenJSONButton")
                }
            }
            .padding(24)
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onExitCommand { window.escape() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("PreConfiguredTaskReadyView")
    }

    private func detailRow(_ title: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .font(.callout)
                .foregroundStyle(.paneSecondary)
                .frame(width: 130, alignment: .leading)
            Text(verbatim: value)
                .font(.system(.callout, design: .monospaced))
                .popupSafeTextSelection()
        }
    }
}

/// Main-area view for a running-build smart entry (`SmartEntry.Kind.build`):
/// shows the resolved command strip, the live SwiftTerm terminal with single-click
/// `path:line[:column]` links, and a compact clickable locations bar when problems are detected.
struct TaskRunView: View {
    let run: TaskRun
    let controller: TerminalController
    @ObservedObject var window: WorkspaceWindowModel

    private var runProblems: [TaskProblem] {
        window.problems.problems(for: run.id)
    }

    private func worktreeHelp(_ worktree: RunWorktree, edits: [String]) -> String {
        let head = worktree.baseline.head.map { "HEAD \($0.value.prefix(9))" } ?? "no commits yet"
        var text = "\(TerminalSession.abbreviate(worktree.folder))\nBaseline: \(head) with \(worktree.inputs.summary.lowercased())"
        if !edits.isEmpty { text += "\nEdited: " + edits.prefix(8).joined(separator: ", ") }
        return text
    }

    /// Where an isolated run works and what it changed there, with ways to look at it.
    @ViewBuilder private func worktreeControls(_ worktree: RunWorktree) -> some View {
        let edits = window.taskWorktreeEdits[run.id]
        let editText = edits.map { $0.isEmpty ? "no edits" : $0.count == 1 ? "1 edited file" : "\($0.count) edited files" }
        Menu {
            Button("Reveal in Finder") { window.revealRunWorktree(worktree) }
            Button("Open in New Window") { window.openRunWorktree(worktree) }
            Divider()
            Button("Discard Worktree…") { window.discardRunWorktree(worktree) }
                .disabled(run.isRunning)
        } label: {
            Label("Worktree \(worktree.id)" + (editText.map { " · \($0)" } ?? ""), systemImage: "arrow.triangle.branch")
                .font(.caption)
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .fixedSize()
        .help(worktreeHelp(worktree, edits: edits ?? []))
        .accessibilityIdentifier("PreTaskRunWorktree")
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                statusLabel
                Text(run.resolvedCommand)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.paneSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help("\(run.resolvedCommand)\n\(run.workingDirectory.path)")
                Spacer(minLength: 8)
                if let worktree = run.worktree {
                    worktreeControls(worktree)
                } else if run.host != .thisMac {
                    HStack(spacing: 6) {
                        Label(run.host.displayName, systemImage: "server.rack")
                            .font(.caption)
                            .foregroundStyle(.paneSecondary)
                        if let place = run.placeLabel {
                            Text(place)
                                .font(.caption)
                                .foregroundStyle(run.place?.isLive == true ? .orange : .paneTertiary)
                                .help(run.place == .hostFolder ? (run.remoteWorktreePath ?? "The host’s own folder")
                                      : run.place == .joinedWorktree
                                      ? "Ran in this worktree as it was (starting revision \(run.startSnapshot?.value.prefix(9) ?? "captured"))"
                                      : "A separate copy of the files as they were")
                        }
                    }
                } else {
                    Text(TerminalSession.abbreviate(run.workingDirectory))
                        .font(.caption)
                        .foregroundStyle(.paneTertiary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.bar)

            if let banner = remoteBanner {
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
                        Button("Retry") { window.retryRemoteTask(run.id) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(.bar)
            }

            Divider()

            SearchableTerminalView(controller: controller, title: "Find in Task Output")
                .id(ObjectIdentifier(controller))
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            if !runProblems.isEmpty {
                Divider()
                HStack(spacing: 8) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(runProblems.prefix(20)) { problem in
                                Button {
                                    window.openTaskProblem(problem, showsProblems: true, placement: .forClick)
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: problem.severity.symbolName)
                                            .foregroundStyle(problem.severity.color)
                                            .font(.caption2)
                                        Text("\(problem.fileURL.lastPathComponent):\(problem.locationLabel)")
                                            .font(.system(.caption, design: .monospaced))
                                        if problem.isStale {
                                            Text("Changed")
                                                .font(.caption2.weight(.medium))
                                                .foregroundStyle(.orange)
                                        }
                                    }
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
                                }
                                .buttonStyle(.plain)
                                .help("\(problem.displayPath):\(problem.locationLabel)\(problem.isStale ? " (file changed since build)" : "")\n\(problem.message)")
                                .accessibilityLabel("Open \(problem.displayPath) line \(problem.line)")
                            }
                        }
                    }

                    Button {
                        window.showProblems()
                    } label: {
                        Text(runProblems.count == 1 ? "1 Problem" : "\(runProblems.count) Problems")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityIdentifier("PreTaskRunProblemsButton")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.bar)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("PreTaskRunView")
    }

    private var remoteBanner: (symbol: String, color: Color, text: String, canRetry: Bool)? {
        if let state = window.remoteTaskStates[run.id] {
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
        if let notice = window.remoteTaskNotices[run.id], !notice.isEmpty {
            return ("info.circle", .secondary, notice, false)
        }
        return nil
    }

    @ViewBuilder
    private var statusLabel: some View {
        switch run.state {
        case .running:
            HStack(spacing: 4) {
                ProgressView().controlSize(.mini)
                Text("Running").font(.caption.weight(.medium)).foregroundStyle(.paneSecondary)
            }
        case .exited(0):
            Label("Succeeded", systemImage: "checkmark.circle.fill")
                .font(.caption.weight(.medium))
                .foregroundStyle(.green)
        case .exited(let code):
            Label("Exited (\(code))", systemImage: "xmark.octagon.fill")
                .font(.caption.weight(.medium))
                .foregroundStyle(.red)
        case .stopped:
            Label("Stopped", systemImage: "stop.circle.fill")
                .font(.caption.weight(.medium))
                .foregroundStyle(.paneSecondary)
        }
    }
}

/// Filter state for `ProblemsView` (uses `ObservableObject` rather than `@State` for CLT builds).
@MainActor
final class ProblemsFilterState: ObservableObject {
    enum SeverityFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case errors = "Errors"
        case warnings = "Warnings"

        var id: String { rawValue }
    }

    @Published var severity: SeverityFilter = .all
    @Published var query: String = ""

    func matches(_ problem: TaskProblem) -> Bool {
        switch severity {
        case .all: break
        case .errors: guard problem.severity == .error else { return false }
        case .warnings: guard problem.severity == .warning else { return false }
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        return problem.displayPath.localizedCaseInsensitiveContains(trimmed)
            || problem.message.localizedCaseInsensitiveContains(trimmed)
            || problem.taskLabel.localizedCaseInsensitiveContains(trimmed)
            || problem.locationLabel.localizedCaseInsensitiveContains(trimmed)
    }
}

/// Window Problems list (`SmartEntry.Kind.problems`, `⇧⌘M`): displays all detected `path:line[:column]`
/// locations grouped by file and opens the clicked location in the editor.
struct ProblemsView: View {
    private struct FilteredGroup: Identifiable {
        let fileURL: URL
        let displayPath: String
        let problems: [TaskProblem]
        var id: URL { fileURL }
    }

    @ObservedObject var window: WorkspaceWindowModel
    @StateObject private var filter = ProblemsFilterState()

    private var filteredGroups: [FilteredGroup] {
        window.problems.byFile.compactMap { group in
            let matching = group.problems.filter { filter.matches($0) }
            guard !matching.isEmpty else { return nil }
            return FilteredGroup(
                fileURL: group.fileURL,
                displayPath: group.displayPath,
                problems: matching
            )
        }
    }

    private var filteredConfigurationErrors: [String] {
        guard filter.severity != .warnings else { return [] }
        let query = filter.query.trimmingCharacters(in: .whitespacesAndNewlines)
        return window.configurationProblems.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }
    }

    private var filteredCount: Int {
        filteredGroups.reduce(filteredConfigurationErrors.count) { $0 + $1.problems.count }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                PaneSearchField(placeholder: "Filter problems…", text: $filter.query)

                CardHeaderCapsule(accessibilityLabel: "Severity") {
                    ForEach(ProblemsFilterState.SeverityFilter.allCases) { option in
                        ToolbarTextSegment(title: option.rawValue, isSelected: filter.severity == option,
                                           helpText: option == .all ? "Show all problems" : "Show " + option.rawValue.lowercased()) {
                            filter.severity = option
                        }
                    }
                }

                Text(summaryText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.paneSecondary)

                Button {
                    window.newChat(attachments: window.problemsChatContext().map { [$0] } ?? [])
                } label: {
                    Label("Ask in Chat", systemImage: "bubble.left.and.bubble.right")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(FlatToolbarButtonStyle())
                .help("Ask in Chat: start a chat with these problems attached")
                .disabled(window.problemCount == 0)

                Button {
                    window.clearProblems()
                } label: {
                    Label("Clear Task Problems", systemImage: "trash")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(FlatToolbarButtonStyle())
                .help("Clear task problems")
                .disabled(window.problems.isEmpty)
                .accessibilityIdentifier("PreProblemsClearButton")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            if filteredCount == 0 {
                ContentUnavailableView {
                    Label(window.problemCount == 0 ? "No Problems" : "No Matching Problems",
                          systemImage: window.problemCount == 0 ? "checkmark.circle" : "line.3.horizontal.decrease.circle")
                } description: {
                    Text(window.problemCount == 0
                         ? "Detected file locations from task output appear here."
                         : "Try clearing the severity or text filter.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { window.escape() }
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(filteredConfigurationErrors.enumerated()), id: \.offset) { _, message in
                            Label(message, systemImage: "exclamationmark.triangle")
                                .font(.callout)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                                .contextMenu { AddToChatAction(window: window) { .problems([], configurationErrors: [message]) } }
                        }
                        ForEach(filteredGroups) { group in
                            Section {
                                ForEach(group.problems) { problem in
                                    ProblemRow(problem: problem) {
                                        window.openTaskProblem(problem, showsProblems: true, placement: .forClick)
                                    }
                                    .contextMenu {
                                        Button("Open") {
                                            window.openTaskProblem(problem, showsProblems: true, placement: .popup)
                                        }
                                        Button("Open in Pane") {
                                            window.openTaskProblem(problem, showsProblems: true, placement: .pane)
                                        }
                                        Divider()
                                        AddToChatAction(window: window) { .problems([problem]) }
                                        Divider()
                                        Button(EditorCommand.openContainingFolder.descriptor.title) {
                                            window.openContainingFolder(problem.fileURL)
                                        }
                                        .disabled(!window.canOpenContainingFolder(problem.fileURL))
                                    }
                                }
                            } header: {
                                HStack(spacing: 6) {
                                    Image(systemName: "doc.text")
                                        .foregroundStyle(.paneSecondary)
                                    Text(group.displayPath)
                                        .font(.callout.weight(.medium))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer()
                                    Text("\(group.problems.count)")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.paneSecondary)
                                }
                                .contextMenu {
                                    Button(EditorCommand.openContainingFolder.descriptor.title) {
                                        window.openContainingFolder(group.fileURL)
                                    }
                                    .disabled(!window.canOpenContainingFolder(group.fileURL))
                                }
                            }
                        }
                    }
                    .padding(8)
                }
                .forwardReadOnlyTyping()
                .onExitCommand { window.escape() }
            }
        }
        .onExitCommand { window.escape() }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("PreProblemsView")
    }

    private var summaryText: String {
        let errors = window.problems.errorCount + window.configurationProblems.count
        let warnings = window.problems.warningCount
        if window.problemCount == 0 { return "0 problems" }
        if filteredCount != window.problemCount {
            return "\(filteredCount) of \(window.problemCount)"
        }
        if errors > 0 && warnings > 0 {
            return "\(errors)E · \(warnings)W"
        }
        if errors > 0 {
            return errors == 1 ? "1 error" : "\(errors) errors"
        }
        if warnings > 0 {
            return warnings == 1 ? "1 warning" : "\(warnings) warnings"
        }
        let total = window.problems.totalCount
        return total == 1 ? "1 problem" : "\(total) problems"
    }
}

private struct ProblemRow: View {
    @StateObject private var hover = ResultRowHoverState()
    let problem: TaskProblem
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: problem.severity.symbolName)
                    .foregroundStyle(problem.severity.color)
                    .frame(width: 14)

                VStack(alignment: .leading, spacing: 2) {
                    Text(problem.message)
                        .font(.callout)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 6) {
                        Text("\(problem.displayPath):\(problem.locationLabel)")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.paneSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text("·")
                            .font(.caption)
                            .foregroundStyle(.paneTertiary)
                        Text(problem.taskLabel)
                            .font(.caption)
                            .foregroundStyle(.paneSecondary)
                        if problem.isStale {
                            Text("·")
                                .font(.caption)
                                .foregroundStyle(.paneTertiary)
                            Text("Changed since run")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.orange)
                        }
                    }
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(hover.isHovering ? Color.secondary.opacity(0.1) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover.isHovering = $0 }
        .accessibilityLabel("\(problem.severity.rawValue), \(problem.displayPath) line \(problem.line), \(problem.message)")
    }
}

extension TaskProblem.Severity {
    var symbolName: String {
        switch self {
        case .error: "xmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .info: "info.circle"
        }
    }

    var color: Color {
        switch self {
        case .error: .red
        case .warning: .orange
        case .info: .secondary
        }
    }
}
