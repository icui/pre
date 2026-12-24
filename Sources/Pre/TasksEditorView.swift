import AppKit
import EditorCore
import SwiftUI

/// Editable row for one task argument in `TasksEditorView`.
struct EditableTaskArg: Identifiable, Equatable {
    let id: UUID
    var value: String

    init(id: UUID = UUID(), value: String = "") {
        self.id = id
        self.value = value
    }
}

/// Editable key/value row for one task environment variable in `TasksEditorView`.
struct EditableTaskEnvRow: Identifiable, Equatable {
    let id: UUID
    var key: String
    var value: String

    init(id: UUID = UUID(), key: String = "", value: String = "") {
        self.id = id
        self.key = key
        self.value = value
    }
}

/// Editable draft for one `TaskDefinition` in the GUI `tasks.json` editor.
struct EditableTaskDraft: Identifiable, Equatable {
    let id: UUID
    var label: String
    var command: String
    var args: [EditableTaskArg]
    var cwd: String
    var env: [EditableTaskEnvRow]
    var shell: Bool
    var runsInNewWorktree: Bool

    init(
        id: UUID = UUID(),
        label: String,
        command: String,
        args: [EditableTaskArg] = [],
        cwd: String = ".",
        env: [EditableTaskEnvRow] = [],
        shell: Bool = false,
        runsInNewWorktree: Bool = false
    ) {
        self.id = id
        self.label = label
        self.command = command
        self.args = args
        self.cwd = cwd
        self.env = env
        self.shell = shell
        self.runsInNewWorktree = runsInNewWorktree
    }

    init(from task: TaskDefinition) {
        self.id = UUID()
        self.label = task.label
        self.command = task.command
        self.args = task.args.map { EditableTaskArg(value: $0) }
        self.cwd = task.cwd ?? "."
        self.env = task.env.keys.sorted().map { EditableTaskEnvRow(key: $0, value: task.env[$0] ?? "") }
        self.shell = task.shell
        self.runsInNewWorktree = task.runsInNewWorktree
    }

    func toDefinition(source: TaskSource) -> TaskDefinition {
        let trimmedCwd = cwd.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedCwd: String? = (trimmedCwd.isEmpty || trimmedCwd == ".") ? nil : trimmedCwd
        var envDict: [String: String] = [:]
        for row in env {
            let k = row.key.trimmingCharacters(in: .whitespacesAndNewlines)
            if !k.isEmpty { envDict[k] = row.value }
        }
        return TaskDefinition(
            label: label.trimmingCharacters(in: .whitespacesAndNewlines),
            command: command.trimmingCharacters(in: .whitespacesAndNewlines),
            args: args.map(\.value),
            cwd: normalizedCwd,
            env: envDict,
            shell: shell,
            runsInNewWorktree: runsInNewWorktree,
            source: source
        )
    }
}

/// Per-window UI state for the GUI `tasks.json` editor (`SmartEntry.Kind.tasksEditor`).
/// Owned by `WorkspaceWindowModel` (no `@State` for CLT compatibility).
@MainActor
final class TasksEditorState: ObservableObject {
    @Published var scope: TaskSource = .workspace
    @Published var drafts: [EditableTaskDraft] = []
    /// Selecting a draft ends any detected-task selection.
    @Published var selectedID: UUID? {
        didSet { if selectedID != nil { selectedDetectedLabel = nil } }
    }
    /// Label of the detected task shown read-only in the inspector, when one is selected
    /// instead of a draft.
    @Published var selectedDetectedLabel: String?
    @Published var statusError: String?
    @Published var statusNotice: String?

    private var loadedSource: TaskSource?
    private var loadedTasks: [TaskDefinition] = []

    var hasUnsavedChanges: Bool {
        let current = drafts.map { $0.toDefinition(source: scope) }
        return current != loadedTasks
    }

    var selectedIndex: Int? {
        guard let selectedID else { return nil }
        return drafts.firstIndex { $0.id == selectedID }
    }

    var selectedDraft: EditableTaskDraft? {
        guard let selectedID else { return nil }
        return drafts.first { $0.id == selectedID }
    }

    /// Back to a fresh task editor (closing its pane): drafts dropped, workspace scope; the
    /// next appearance loads tasks from disk.
    func reset() {
        scope = .workspace
        drafts = []
        selectedID = nil
        selectedDetectedLabel = nil
        statusError = nil
        statusNotice = nil
        loadedSource = nil
        loadedTasks = []
    }

    func sync(from layer: TasksLayer, selectingLabel: String? = nil, force: Bool = false) {
        let switchingScope = loadedSource != layer.source
        if !force && !switchingScope && hasUnsavedChanges {
            if let selectingLabel,
               let match = drafts.first(where: { $0.label == selectingLabel }) {
                selectedID = match.id
            }
            return
        }

        let previousLabel = selectedIndex.map { drafts[$0].label }
        loadedSource = layer.source
        loadedTasks = layer.tasks
        drafts = layer.tasks.map(EditableTaskDraft.init(from:))
        statusError = nil
        if switchingScope { statusNotice = nil }

        if selectingLabel == nil, selectedDetectedLabel != nil {
            selectedID = nil
            return
        }
        let desiredLabel = selectingLabel ?? previousLabel
        if let desiredLabel, let match = drafts.first(where: { $0.label == desiredLabel }) {
            selectedID = match.id
        } else {
            selectedID = drafts.first?.id
        }
    }

    func markSaved(_ saved: [TaskDefinition], source: TaskSource, notice: String? = "Saved tasks.json") {
        let previousLabel = selectedIndex.map { drafts[$0].label }
        loadedSource = source
        loadedTasks = saved
        drafts = saved.map(EditableTaskDraft.init(from:))
        if let previousLabel, let match = drafts.first(where: { $0.label == previousLabel }) {
            selectedID = match.id
        } else {
            selectedID = drafts.first?.id
        }
        statusError = nil
        statusNotice = notice
    }

    func addTask() {
        let existing = Set(drafts.map { $0.label.trimmingCharacters(in: .whitespacesAndNewlines) })
        var base = "Task"
        var n = 2
        while existing.contains(base) {
            base = "Task \(n)"
            n += 1
        }
        let draft = EditableTaskDraft(
            label: base,
            command: "",
            args: [],
            cwd: ".",
            env: [],
            shell: false
        )
        drafts.append(draft)
        selectedID = draft.id
        statusError = nil
        statusNotice = nil
    }

    /// Shows a detected task read-only in the inspector.
    func selectDetected(_ label: String) {
        selectedID = nil
        selectedDetectedLabel = label
    }

    /// Copies a detected task into the drafts so it can be edited and saved to `tasks.json`.
    func addDetected(_ task: TaskDefinition) {
        let draft = EditableTaskDraft(from: task)
        drafts.append(draft)
        selectedID = draft.id
        statusError = nil
        statusNotice = nil
    }

    func deleteSelectedTask() {
        guard let idx = selectedIndex else { return }
        drafts.remove(at: idx)
        if drafts.isEmpty {
            selectedID = nil
        } else {
            selectedID = drafts[min(idx, drafts.count - 1)].id
        }
        statusError = nil
        statusNotice = nil
    }

    func appendArgument(to draftID: UUID, value: String = "") {
        guard let index = drafts.firstIndex(where: { $0.id == draftID }) else { return }
        drafts[index].args.append(EditableTaskArg(value: value))
        statusNotice = nil
    }

    func removeArgument(at argID: UUID, from draftID: UUID) {
        guard let index = drafts.firstIndex(where: { $0.id == draftID }) else { return }
        drafts[index].args.removeAll { $0.id == argID }
        statusNotice = nil
    }

    func appendEnvRow(to draftID: UUID) {
        guard let index = drafts.firstIndex(where: { $0.id == draftID }) else { return }
        drafts[index].env.append(EditableTaskEnvRow())
        statusNotice = nil
    }

    func removeEnvRow(at rowID: UUID, from draftID: UUID) {
        guard let index = drafts.firstIndex(where: { $0.id == draftID }) else { return }
        drafts[index].env.removeAll { $0.id == rowID }
        statusNotice = nil
    }

    func insertVariable(_ token: String, into draftID: UUID) {
        guard let index = drafts.firstIndex(where: { $0.id == draftID }) else { return }
        if drafts[index].shell {
            let sep = drafts[index].command.isEmpty || drafts[index].command.hasSuffix(" ") ? "" : " "
            drafts[index].command += sep + token
        } else {
            drafts[index].args.append(EditableTaskArg(value: token))
        }
        statusNotice = nil
    }

    func definitions(for source: TaskSource) -> [TaskDefinition] {
        drafts.map { $0.toDefinition(source: source) }
    }
}

/// Controls for the Configure Task / Tasks Editor card header, matching `SettingsHeaderControls`:
/// standalone Open JSON and Reveal in Finder buttons, plus a Workspace | Global scope capsule.
struct TasksEditorHeaderControls: View {
    @ObservedObject var window: WorkspaceWindowModel
    @ObservedObject var state: TasksEditorState

    private var activeScope: TaskSource {
        window.mainFolder == nil ? .global : state.scope
    }

    private var activeURL: URL? {
        activeScope == .workspace ? window.workspaceTasksURL : TasksManager.shared.globalURL
    }

    private var fileExists: Bool {
        guard let url = activeURL else { return false }
        return FileManager.default.fileExists(atPath: url.path)
    }

    var body: some View {
        HStack(spacing: 8) {
            Button {
                if activeScope == .workspace {
                    window.editWorkspaceTasks()
                } else {
                    window.editGlobalTasks()
                }
            } label: {
                Image(systemName: "curlybraces")
            }
            .buttonStyle(FlatToolbarButtonStyle())
            .help(activeScope == .workspace
                  ? "Edit .pre/tasks.json directly in the editor"
                  : "Edit global tasks.json directly in the editor")
            .accessibilityLabel("Edit tasks.json Directly")
            .accessibilityIdentifier("PreOpenTasksJSONButton")

            Button {
                window.revealTasksFileInFinder(scope: activeScope)
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(FlatToolbarButtonStyle())
            .disabled(!fileExists)
            .help(activeScope == .workspace
                  ? "Reveal .pre/tasks.json in Finder"
                  : "Reveal global tasks.json in Finder")
            .accessibilityLabel("Reveal in Finder")

            if let mainFolder = window.mainFolder {
                CardHeaderCapsule(accessibilityLabel: "Tasks scope") {
                    ToolbarTextSegment(
                        title: "Workspace",
                        isSelected: activeScope == .workspace,
                        helpText: "Edit \(mainFolder.lastPathComponent)/.pre/tasks.json"
                    ) {
                        state.scope = .workspace
                        state.sync(from: window.tasksCatalog.workspace, force: true)
                    }
                    ToolbarTextSegment(
                        title: "Global",
                        isSelected: activeScope == .global,
                        helpText: "Edit global \(TasksManager.shared.globalURL.path)"
                    ) {
                        state.scope = .global
                        state.sync(from: window.tasksCatalog.global, force: true)
                    }
                }
                .accessibilityIdentifier("PreTasksScopePicker")
            }
        }
    }
}

/// GUI `tasks.json` editor (`SmartEntry.Kind.tasksEditor`): lets users create, edit, delete, save,
/// and run tasks in `.pre/tasks.json` or global `tasks.json`, with direct raw-JSON editing
/// always one click away.
struct TasksEditorView: View {
    @ObservedObject var window: WorkspaceWindowModel
    @ObservedObject var state: TasksEditorState

    private var activeScope: TaskSource {
        window.mainFolder == nil ? .global : state.scope
    }

    private var activeLayer: TasksLayer {
        activeScope == .workspace ? window.tasksCatalog.workspace : window.tasksCatalog.global
    }

    private var activeURL: URL? {
        activeScope == .workspace ? window.workspaceTasksURL : TasksManager.shared.globalURL
    }

    /// Detected tasks not yet among the workspace drafts, offered for adding to `.pre/tasks.json`.
    private var addableDetected: [TaskDefinition] {
        guard activeScope == .workspace, !activeLayer.isMalformed else { return [] }
        let labels = Set(state.drafts.map { $0.label.trimmingCharacters(in: .whitespacesAndNewlines) })
        return window.tasksCatalog.detected.filter { !labels.contains($0.label) }
    }

    /// The detected task selected for read-only viewing, while it is still offered.
    private var selectedDetected: TaskDefinition? {
        guard let label = state.selectedDetectedLabel else { return nil }
        return addableDetected.first { $0.label == label }
    }

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                if activeLayer.isMalformed {
                    malformedBanner
                    Divider()
                }

                if state.drafts.isEmpty {
                    emptyStateView
                } else if proxy.size.width >= 520 {
                    HStack(spacing: 0) {
                        taskListColumn
                            .frame(width: 210)
                        Divider()
                        taskDetailColumn
                    }
                } else {
                    VStack(spacing: 0) {
                        compactTaskPickerBar
                        Divider()
                        taskDetailColumn
                    }
                }
            }
        }
        .onAppear {
            if window.mainFolder == nil && state.scope == .workspace {
                state.scope = .global
            }
            state.sync(from: activeLayer)
        }
        .onChange(of: window.tasksCatalog) {
            state.sync(from: activeLayer)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("PreTasksEditorView")
    }

    // MARK: - Malformed Banner

    private var malformedBanner: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text("Couldn’t parse \(activeScope == .workspace ? ".pre/tasks.json" : "global tasks.json")")
                    .font(.callout.weight(.semibold))
                ForEach(activeLayer.diagnostics) { diag in
                    Text(diag.message)
                        .font(.caption)
                        .foregroundStyle(.paneSecondary)
                }
            }
            Spacer(minLength: 8)
            Button("Edit tasks.json Directly") {
                openDirectJSON()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.orange.opacity(0.08))
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        ContentUnavailableView {
            Label(activeScope == .workspace ? "Configure Tasks" : "No Global Tasks",
                  systemImage: "wrench.and.screwdriver")
        } description: {
            Text(activeScope == .workspace
                 ? "Add tasks for \(window.mainFolder?.lastPathComponent ?? "this workspace"). Configured workspace tasks appear in the sidebar and save to .pre/tasks.json."
                 : "Global tasks are available from the Tasks menu and unified input box in every workspace.")
        } actions: {
            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Button {
                        state.addTask()
                    } label: {
                        Label("Add Task", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(activeLayer.isMalformed)
                    .accessibilityIdentifier("PreTasksEditorAddButton")

                    if activeScope == .workspace {
                        Button("Create Example tasks.json") {
                            window.createExampleTasksInEditor()
                        }
                        .buttonStyle(.bordered)
                        .disabled(activeLayer.isMalformed)
                    }
                }

                if !addableDetected.isEmpty {
                    Menu("Add Detected Task") {
                        ForEach(addableDetected, id: \.label) { task in
                            Button(task.label) { state.addDetected(task) }
                        }
                    }
                    .fixedSize()
                    .accessibilityIdentifier("PreTasksEditorAddDetectedMenu")
                }

                Button("Edit tasks.json Directly") {
                    openDirectJSON()
                }
                .buttonStyle(.link)
                .accessibilityIdentifier("PreTasksEditorOpenJSONLink")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Left Task List Column (Wide)

    private var taskListColumn: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(state.drafts) { draft in
                        taskRow(draft)
                    }
                    if !addableDetected.isEmpty {
                        detectedSection
                    }
                }
                .padding(8)
            }

            Divider()

            HStack(spacing: 6) {
                Button {
                    state.addTask()
                } label: {
                    Image(systemName: "plus")
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(FlatToolbarButtonStyle())
                .disabled(activeLayer.isMalformed)
                .help("Add Task")
                .accessibilityLabel("Add Task")
                .accessibilityIdentifier("PreTasksEditorAddButton")

                Button {
                    state.deleteSelectedTask()
                } label: {
                    Image(systemName: "minus")
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(FlatToolbarButtonStyle())
                .disabled(state.selectedIndex == nil || activeLayer.isMalformed)
                .help("Remove Selected Task")
                .accessibilityLabel("Remove Selected Task")
                .accessibilityIdentifier("PreTasksEditorRemoveButton")

                Spacer(minLength: 4)

                Button("Edit JSON") {
                    openDirectJSON()
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundStyle(.paneSecondary)
                .help("Open tasks.json directly in the editor")
                .accessibilityIdentifier("PreTasksEditorOpenJSONLink")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
    }

    /// Detected tasks below the configured ones; clicking one shows it read-only.
    private var detectedSection: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Detected")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.paneSecondary)
                .padding(.horizontal, 8)
                .padding(.top, 10)
                .padding(.bottom, 2)
            ForEach(addableDetected, id: \.label) { task in
                listRow(
                    title: task.label,
                    command: task.commandPreview == task.label ? "" : task.commandPreview,
                    systemImage: "hammer",
                    isSelected: state.selectedDetectedLabel == task.label
                ) {
                    state.selectDetected(task.label)
                }
                .accessibilityIdentifier("PreTasksEditorDetected-\(task.label)")
            }
        }
    }

    private func taskRow(_ draft: EditableTaskDraft) -> some View {
        let title = draft.label.trimmingCharacters(in: .whitespacesAndNewlines)
        return listRow(
            title: title.isEmpty ? "Untitled Task" : title,
            command: draft.command.trimmingCharacters(in: .whitespacesAndNewlines),
            systemImage: "hammer",
            isSelected: state.selectedID == draft.id
        ) {
            state.selectedID = draft.id
        }
    }

    private func listRow(
        title: String,
        command cmd: String,
        systemImage: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.system(size: 13))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if !cmd.isEmpty {
                        Text(cmd)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundStyle(.paneSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Compact Task Picker (Narrow)

    private var compactTaskPickerBar: some View {
        HStack(spacing: 8) {
            Picker("Task", selection: Binding(
                get: { state.selectedID ?? state.drafts.first?.id ?? UUID() },
                set: { state.selectedID = $0 }
            )) {
                ForEach(state.drafts) { draft in
                    let title = draft.label.trimmingCharacters(in: .whitespacesAndNewlines)
                    Text(title.isEmpty ? "Untitled Task" : title).tag(draft.id)
                }
            }
            .labelsHidden()
            .frame(maxWidth: .infinity)

            Button {
                state.addTask()
            } label: {
                Image(systemName: "plus")
            }
            .buttonStyle(FlatToolbarButtonStyle())
            .disabled(activeLayer.isMalformed)
            .help("Add Task")

            Button {
                state.deleteSelectedTask()
            } label: {
                Image(systemName: "minus")
            }
            .buttonStyle(FlatToolbarButtonStyle())
            .disabled(state.selectedIndex == nil || activeLayer.isMalformed)
            .help("Remove Selected Task")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    // MARK: - Right Inspector Column

    @ViewBuilder
    private var taskDetailColumn: some View {
        VStack(spacing: 0) {
            if let task = selectedDetected {
                detectedDetail(task)
            } else if let draft = state.selectedDraft {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        fieldSection("Label", caption: "Shown in the sidebar, Tasks menu, and unified input box.") {
                            PaneInputField(
                                text: binding(for: draft.id, \.label, default: ""),
                                placeholder: "e.g. Build Pre",
                                accessibilityID: "PreTaskLabelField"
                            )
                        }

                        fieldSection("Command", caption: draft.shell
                                     ? "Shell command line run with your login shell (-c)."
                                     : "Executable name on PATH or path relative to working directory.") {
                            PaneInputField(
                                text: binding(for: draft.id, \.command, default: ""),
                                placeholder: "e.g. scripts/build-app.sh",
                                font: .monospacedSystemFont(ofSize: 13, weight: .regular),
                                accessibilityID: "PreTaskCommandField"
                            )
                        }

                        argumentsSection(for: draft)

                        fieldSection("Working Directory", caption: "Relative to workspace root, absolute path, or ~.") {
                            PaneInputField(
                                text: binding(for: draft.id, \.cwd, default: "."),
                                placeholder: ".",
                                font: .monospacedSystemFont(ofSize: 13, weight: .regular),
                                accessibilityID: "PreTaskCwdField"
                            )
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Toggle("Run through shell (shell: true)", isOn: binding(for: draft.id, \.shell, default: false))
                                .toggleStyle(.checkbox)
                            Text("Off by default: runs the executable directly with its arguments. Enable only when you need shell pipes, redirects, or globs.")
                                .font(.caption)
                                .foregroundStyle(.paneSecondary)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Toggle("Always run in a new worktree (worktree: true)", isOn: binding(for: draft.id, \.runsInNewWorktree, default: false))
                                .toggleStyle(.checkbox)
                            Text("Each run gets a separate copy of the files as they are then, without build caches.")
                                .font(.caption)
                                .foregroundStyle(.paneSecondary)
                        }

                        environmentSection(for: draft)

                        variablesSection(draftID: draft.id)
                    }
                    .padding(16)
                }
                .id(draft.id)
            } else {
                ContentUnavailableView("Select a Task", systemImage: "hammer",
                                       description: Text("Choose a task on the left or click + to add one."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Divider()

            footerActionBar
        }
    }

    /// Read-only inspector for a detected task, with Customize to copy it into the drafts.
    private func detectedDetail(_ task: TaskDefinition) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 10) {
                    Text("Detected from the workspace’s build files. Customize to copy it into .pre/tasks.json and edit it there.")
                        .font(.callout)
                        .foregroundStyle(.paneSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button("Customize") {
                        state.addDetected(task)
                    }
                    .buttonStyle(.bordered)
                    .help("Copy “\(task.label)” to workspace tasks to edit it")
                    .accessibilityIdentifier("PreTasksEditorCustomizeButton")
                }
                readOnlyField("Label", task.label)
                readOnlyField("Command", task.commandPreview, monospaced: true)
                readOnlyField("Working Directory", task.cwd ?? ".", monospaced: true)
            }
            .padding(16)
        }
        .id(task.label)
    }

    private func readOnlyField(_ title: String, _ value: String, monospaced: Bool = false) -> some View {
        fieldSection(title) {
            Text(value)
                .font(monospaced ? .system(.body, design: .monospaced) : .body)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .paneCardSurface(cornerRadius: 6)
        }
    }

    private func fieldSection<Content: View>(
        _ title: String,
        caption: String? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.callout.weight(.medium))
            content()
            if let caption {
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
            }
        }
    }

    private func argumentsSection(for draft: EditableTaskDraft) -> some View {
        let draftID = draft.id
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Arguments")
                    .font(.callout.weight(.medium))
                Spacer()
                Button {
                    state.appendArgument(to: draftID)
                } label: {
                    Label("Add Argument", systemImage: "plus")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
            }

            if draft.args.isEmpty {
                Text("No arguments")
                    .font(.caption)
                    .foregroundStyle(.paneTertiary)
            } else {
                VStack(spacing: 6) {
                    ForEach(Array(draft.args.enumerated()), id: \.element.id) { argIdx, arg in
                        let argID = arg.id
                        HStack(spacing: 6) {
                            PaneInputField(
                                text: Binding(
                                    get: {
                                        state.drafts.first(where: { $0.id == draftID })?
                                            .args.first(where: { $0.id == argID })?.value ?? ""
                                    },
                                    set: { newValue in
                                        guard let dIdx = state.drafts.firstIndex(where: { $0.id == draftID }),
                                              let aIdx = state.drafts[dIdx].args.firstIndex(where: { $0.id == argID }) else { return }
                                        state.drafts[dIdx].args[aIdx].value = newValue
                                        state.statusNotice = nil
                                    }
                                ),
                                placeholder: "Argument \(argIdx + 1)",
                                font: .monospacedSystemFont(ofSize: 13, weight: .regular)
                            )

                            Button {
                                state.removeArgument(at: argID, from: draftID)
                            } label: {
                                Image(systemName: "minus.circle")
                                    .foregroundStyle(.paneSecondary)
                            }
                            .buttonStyle(.plain)
                            .help("Remove Argument")
                        }
                    }
                }
            }
        }
    }

    private func environmentSection(for draft: EditableTaskDraft) -> some View {
        let draftID = draft.id
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Environment Variables")
                    .font(.callout.weight(.medium))
                Spacer()
                Button {
                    state.appendEnvRow(to: draftID)
                } label: {
                    Label("Add Variable", systemImage: "plus")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
            }

            if draft.env.isEmpty {
                Text("Inherits login-shell environment")
                    .font(.caption)
                    .foregroundStyle(.paneTertiary)
            } else {
                VStack(spacing: 6) {
                    ForEach(draft.env) { row in
                        let rowID = row.id
                        HStack(spacing: 6) {
                            PaneInputField(
                                text: Binding(
                                    get: {
                                        state.drafts.first(where: { $0.id == draftID })?
                                            .env.first(where: { $0.id == rowID })?.key ?? ""
                                    },
                                    set: { newValue in
                                        guard let dIdx = state.drafts.firstIndex(where: { $0.id == draftID }),
                                              let rIdx = state.drafts[dIdx].env.firstIndex(where: { $0.id == rowID }) else { return }
                                        state.drafts[dIdx].env[rIdx].key = newValue
                                        state.statusNotice = nil
                                    }
                                ),
                                placeholder: "NAME",
                                font: .monospacedSystemFont(ofSize: 13, weight: .regular)
                            )
                            .frame(maxWidth: 160)

                            Text("=")
                                .foregroundStyle(.paneSecondary)
                                .font(.system(.body, design: .monospaced))

                            PaneInputField(
                                text: Binding(
                                    get: {
                                        state.drafts.first(where: { $0.id == draftID })?
                                            .env.first(where: { $0.id == rowID })?.value ?? ""
                                    },
                                    set: { newValue in
                                        guard let dIdx = state.drafts.firstIndex(where: { $0.id == draftID }),
                                              let rIdx = state.drafts[dIdx].env.firstIndex(where: { $0.id == rowID }) else { return }
                                        state.drafts[dIdx].env[rIdx].value = newValue
                                        state.statusNotice = nil
                                    }
                                ),
                                placeholder: "value",
                                font: .monospacedSystemFont(ofSize: 13, weight: .regular)
                            )

                            Button {
                                state.removeEnvRow(at: rowID, from: draftID)
                            } label: {
                                Image(systemName: "minus.circle")
                                    .foregroundStyle(.paneSecondary)
                            }
                            .buttonStyle(.plain)
                            .help("Remove Variable")
                        }
                    }
                }
            }
        }
    }

    private func variablesSection(draftID: UUID) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Insert Variable")
                .font(.caption.weight(.medium))
                .foregroundStyle(.paneSecondary)
            HStack(spacing: 6) {
                ForEach(TaskVariables.orderedNames, id: \.self) { name in
                    let token = "${\(name)}"
                    Button {
                        state.insertVariable(token, into: draftID)
                    } label: {
                        Text(token)
                            .font(.system(.caption2, design: .monospaced))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .paneCardSurface(cornerRadius: 5)
                    }
                    .buttonStyle(.plain)
                    .help(variableDescription(name))
                }
            }
        }
    }

    private var footerActionBar: some View {
        HStack(spacing: 8) {
            if let error = state.statusError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            } else if let notice = state.statusNotice {
                Label(notice, systemImage: "checkmark.circle")
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
                    .lineLimit(1)
            } else if let url = activeURL {
                Text(TerminalSession.abbreviate(url))
                    .font(.caption)
                    .foregroundStyle(.paneTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            if state.hasUnsavedChanges {
                Button("Revert") {
                    state.sync(from: activeLayer, force: true)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if let task = selectedDetected {
                Button {
                    window.runTask(task)
                } label: {
                    Label("Run", systemImage: "play.fill")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(window.mainFolder == nil)
                .accessibilityIdentifier("PreTasksEditorRunButton")
            } else if let draft = state.selectedDraft {
                let targetLabel = draft.label.trimmingCharacters(in: .whitespacesAndNewlines)
                Button {
                    if state.hasUnsavedChanges {
                        guard window.saveTasksEditor(scope: activeScope) else { return }
                    }
                    if let resolved = state.drafts.first(where: {
                        $0.label.trimmingCharacters(in: .whitespacesAndNewlines) == targetLabel
                    }) ?? state.selectedDraft {
                        let def = resolved.toDefinition(source: activeScope)
                        window.runTask(def)
                    }
                } label: {
                    Label("Run", systemImage: "play.fill")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(window.mainFolder == nil || activeLayer.isMalformed)
                .accessibilityIdentifier("PreTasksEditorRunButton")
            }

            Button("Save") {
                _ = window.saveTasksEditor(scope: activeScope)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(!state.hasUnsavedChanges || activeLayer.isMalformed)
            .accessibilityIdentifier("PreTasksEditorSaveButton")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - Helpers

    private func binding<T>(
        for draftID: UUID,
        _ keyPath: WritableKeyPath<EditableTaskDraft, T>,
        default defaultValue: T
    ) -> Binding<T> {
        Binding(
            get: { state.drafts.first(where: { $0.id == draftID })?[keyPath: keyPath] ?? defaultValue },
            set: { newValue in
                guard let index = state.drafts.firstIndex(where: { $0.id == draftID }) else { return }
                state.drafts[index][keyPath: keyPath] = newValue
                state.statusError = nil
                state.statusNotice = nil
            }
        )
    }

    private func openDirectJSON() {
        if activeScope == .workspace {
            window.editWorkspaceTasks()
        } else {
            window.editGlobalTasks()
        }
    }

    private func variableDescription(_ name: String) -> String {
        switch name {
        case "workspaceRoot": "Absolute path to the window’s main folder"
        case "file": "Absolute path to the active editor file"
        case "line": "1-based cursor line in the active file"
        case "column": "1-based cursor column in the active file"
        case "selection": "Selected text in the active file"
        default: name
        }
    }
}
