import EditorCore
import PreHostUI
import PreWorkspaceUI
import SwiftUI

/// One entry's content inside a pane or popup card: Home, a folder's file explorer, a file's
/// editor, Settings, or a placeholder for kinds not built yet. With no entry, the empty main area.
struct MainArea: View {
    let entry: SmartEntry?
    @ObservedObject var model: WorkspaceWindowModel
    var openWindowAction: OpenWindowAction? = nil
    /// Defers mounting `FileEditor`'s shared `NSScrollView` host while the Core Animation opener
    /// owns that scroll view, so it hands straight over on completion without contention.
    var deferNativeEditor: Bool = false
    /// Popup-scoped view mode when peeking a file's Git diff without altering `model.fileModes`.
    var fileModeOverride: FileViewMode? = nil

    var body: some View {
        if deferNativeEditor {
            // While `CoreAnimationCardOpener` owns the visible card during a sidebar-row or
            // direct pane open, skip building a duplicate SwiftUI/AppKit tree in the hidden card.
            Color.clear
        } else if entry?.kind == .home || (entry == nil && model.mainFolder == nil) {
            HomeView(model: model, openWindowAction: openWindowAction)
        } else if let entry, entry.kind.showsExplorer, let url = entry.url {
            let explorer = model.explorer(for: url)
            FileExplorer(model: explorer, window: model)
                .id(explorer.root)
        } else if fileModeOverride == nil, let entry, let repo = model.git, let shown = model.hostFile(shownBy: entry) {
            HostFileView(entry: entry, ref: shown.ref, mode: shown.mode, repo: repo, window: model)
                .id("host:\(entry.id)")
        } else if let entry, entry.kind == .file, let mode = fileModeOverride ?? model.fileModes[entry.id], mode != .file {
            if mode == .preview, let url = entry.url {
                FilePreviewHostView(
                    url: url,
                    buffer: model.existingBuffer(for: entry),
                    presentation: .pane,
                    window: model,
                    deferNativeView: deferNativeEditor,
                    entryID: entry.id
                )
                .id("preview:\(entry.id)")
            } else if mode == .conflicts {
                if let change = model.change(for: entry), change.conflicted, let buffer = model.buffer(for: entry) {
                    GitConflictView(model: model, change: change, buffer: buffer, deferNativeEditor: deferNativeEditor).id(entry.id)
                } else {
                    Text(mode.emptyMessage).foregroundStyle(.paneSecondary)
                }
            } else if let change = model.change(for: entry), let url = entry.url {
                if mode == .comparison {
                    FileChangesView(url: url, entryID: entry.id, model: model).id(entry.id)
                } else {
                    let group = mode == .staged ? "Staged" :
                        (change.conflicted ? "Conflicts" : change.worktree == "?" ? "Untracked" : "Unstaged")
                    let diff = SmartEntry.gitDiff(group: group, path: change.path)
                    GitContent(entry: diff, model: model, openWindowAction: openWindowAction,
                               showsConflictResolver: false, findEntryID: entry.id).id(diff.id)
                }
            } else {
                Text(mode.emptyMessage).foregroundStyle(.paneSecondary)
            }
        } else if let entry, entry.kind == .file, let url = entry.url,
                  FilePreviewCatalog.builtIn.isBinaryPreviewFile(url) {
            FilePreviewHostView(
                url: url,
                buffer: nil,
                presentation: .pane,
                window: model,
                deferNativeView: deferNativeEditor,
                entryID: entry.id
            )
            .id("binary-preview:\(entry.id)")
        } else if let entry, entry.kind == .file, let buffer = model.buffer(for: entry) {
            if let failure = buffer.failure, let url = entry.url {
                if buffer.isUnsupportedTextEncoding, FileManager.default.fileExists(atPath: url.path) {
                    FilePreviewHostView(
                        url: url,
                        buffer: nil,
                        presentation: .pane,
                        window: model,
                        deferNativeView: deferNativeEditor,
                        entryID: entry.id
                    )
                    .id("fallback-preview:\(entry.id)")
                } else {
                    FileErrorView(url: url, message: failure)
                }
            } else if deferNativeEditor {
                Color.clear
            } else {
                FileEditor(buffer: buffer, model: model)
                    .id(ObjectIdentifier(buffer))
            }
        } else if let entry, let ref = SmartEntry.parseRunDiff(entry.id) {
            RunChangeDiffView(chatID: ref.chatID, reviewID: ref.reviewID, path: ref.path, entryID: entry.id, window: model)
                .id(entry.id)
        } else if let entry, model.fixture == nil, [.changes, .diff, .commit].contains(entry.kind) {
            GitContent(entry: entry, model: model, openWindowAction: openWindowAction,
                       deferNativeEditor: deferNativeEditor).id(entry.id)
        } else if let entry, model.fixture == nil, entry.kind == .worktrees {
            WorktreesView(model: model, openWindowAction: openWindowAction)
        } else if let entry, model.fixture == nil, entry.kind == .github {
            GitHubPaneView(model: model, state: model.gitHubViewState)
        } else if entry?.kind == .help {
            UserGuide(library: model.guideLibrary, window: model)
        } else if let entry, entry.kind == .settings {
            SettingsView(window: model, store: .shared)
        } else if let entry, let history = model.terminalHistory.first(where: { $0.id == entry.id }) {
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text([history.hostName, history.directory.path].compactMap { $0 }.joined(separator: " · "))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if let hostID = history.hostID {
                        let hostName = history.hostName ?? "Host"
                        let title = history.hostPlace == .hostFolder ? "New Terminal Here" : "New Terminal on \(RunDestinationPreference(host: .remote(id: hostID, name: hostName), worktree: history.hostWorktree).title)"
                        Button(title) {
                            if history.hostPlace == .hostFolder {
                                model.openHostDirectoryTerminal(hostID: hostID, directory: history.directory.path)
                            } else {
                                model.newRemoteTerminal(on: hostID, hostName: hostName, worktree: history.hostWorktree)
                            }
                        }
                    } else {
                        Button("New Terminal Here") { model.newTerminal(in: history.directory) }
                            .disabled(!FileManager.default.fileExists(atPath: history.directory.path))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                Divider()
                SearchablePatchView(
                    text: AttributedString(history.output),
                    entryID: entry.id,
                    title: "Find in Terminal History",
                    window: model
                )
            }
            .id(entry.id)
        } else if let entry, entry.id == SmartEntry.terminalLauncherID {
            ContentUnavailableView {
                Label("Terminal", systemImage: entry.kind.symbolName)
            } description: {
                Text("Start a shell in \(model.mainFolder?.lastPathComponent ?? "the main folder").")
            } actions: {
                Button(EditorCommand.newTerminal.descriptor.title) { model.newTerminal() }
                    .buttonStyle(.borderedProminent)
            }
        } else if let entry, entry.kind == .terminal, let controller = model.terminalControllers[entry.id] {
            SearchableTerminalView(controller: controller)
                .id(ObjectIdentifier(controller))
        } else if let entry, entry.kind == .terminal, let start = model.terminals.session(entry.id)?.starting {
            HostTerminalStartingView(start, sync: model.hostSync) {
                Button("Retry") { model.retryStartingTerminal(entry.id) }
                    .buttonStyle(.borderedProminent)
                Button("Open on This Mac") { model.openLocalTerminal(insteadOf: entry.id) }
                Button("Options…") { model.showTerminalOptions() }
            }
        } else if let entry, entry.id == SmartEntry.chatLauncherID {
            ContentUnavailableView {
                Label("Chat", systemImage: entry.kind.symbolName)
            } description: {
                Text("Ask about your code or about Pre.")
            } actions: {
                Button(EditorCommand.newChat.descriptor.title) { model.newChat() }
                    .buttonStyle(.borderedProminent)
            }
        } else if let entry, entry.kind == .chat, model.chats.session(entry.id) != nil {
            let composer = model.chatComposer(for: entry.id)
            ChatView(chatID: entry.id, window: model, composer: composer, navigator: composer.navigator)
                .id(entry.id)
        } else if let entry, entry.kind == .tasksEditor {
            TasksEditorView(window: model, state: model.tasksEditorState)
        } else if let entry, entry.kind == .build, let run = model.taskRuns.run(entry.id),
                  let controller = model.taskControllers[entry.id] {
            TaskRunView(run: run, controller: controller, window: model)
        } else if let entry, entry.kind == .build, let task = model.configuredTask(for: entry.id) {
            ConfiguredTaskReadyView(task: task, window: model)
        } else if let entry, let stepID = SmartEntry.parsePlanStepID(entry.id) {
            PlanStepEntryView(plan: model.plan, stepID: stepID)
                .id(entry.id)
        } else if let entry, entry.kind == .plan {
            PlanView(plan: model.plan)
        } else if let entry, entry.kind == .problems {
            ProblemsView(window: model)
        } else if let entry, entry.kind == .history {
            HistoryView(window: model, state: model.historyViewState)
        } else if let entry, entry.kind == .find {
            FindInFilesView(window: model, state: model.findViewState, deferAutoFocus: deferNativeEditor)
        } else if let entry {
            ContentUnavailableView {
                Label(entry.title, systemImage: entry.kind.symbolName)
            } description: {
                Text(entry.detail ?? "This view isn't built yet.")
            }
        } else {
            ContentUnavailableView("Nothing Open", systemImage: "sidebar.left",
                                   description: Text("Choose an entry in the sidebar."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { model.escape() }
        }
    }
}

/// Home: open a folder or pick a recent one. Pinned while the window has no folder; with one,
/// Go › Home brings it back.
struct HomeView: View {
    @ObservedObject var model: WorkspaceWindowModel
    var openWindowAction: OpenWindowAction? = nil
    @ObservedObject private var registry = WorkspaceRegistry.shared
    @Environment(\.openWindow) private var envOpenWindow

    private var openWindow: OpenWindowAction { openWindowAction ?? envOpenWindow }

    var body: some View {
        ContentUnavailableView {
            Label(model.mainFolder == nil ? "No Folder Open" : "Home", systemImage: "house")
        } description: {
            Text(model.mainFolder == nil
                 ? "Open a main folder for this window. Add reference folders beside it later."
                 : "Open another folder in a new window, or add one to this window as a reference.")
        } actions: {
            VStack(spacing: 8) {
                HStack {
                    Button(EditorCommand.openFolder.descriptor.title) {
                        registry.chooseFolder(from: model, openWindow: openWindow)
                    }
                    .buttonStyle(.borderedProminent)
                    if model.mainFolder != nil {
                        Button("Add Reference Folder…") { registry.chooseReferences(for: model) }
                    }
                }
                .padding(.bottom, 4)
                ForEach(registry.recents.urls, id: \.self) { url in
                    Button(url.lastPathComponent) {
                        registry.open(url, from: model, openWindow: openWindow)
                    }
                    .buttonStyle(.link)
                    .help(url.path)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A file's text with optional disk-sync banner and in-page Find & Replace bar above the editor
/// (spanning full card width, including over the line-number gutter).
struct FileEditor: View {
    @ObservedObject var buffer: FileBuffer
    @ObservedObject var findState: EditorFindState
    @ObservedObject var model: WorkspaceWindowModel

    init(buffer: FileBuffer, model: WorkspaceWindowModel) {
        self.buffer = buffer
        self.findState = buffer.findState
        self.model = model
    }

    var body: some View {
        let fileThreads = model.reviewThreads(for: buffer.url)
        let gutterThreads = fileThreads.filter {
            $0.isAnchoredToCurrentFile
                && (model.showResolvedReviewComments || !$0.isResolved || $0.id == model.focusedReviewThreadID)
        }
        VStack(spacing: 0) {
            if buffer.diskState != .inSync {
                DiskBanner(buffer: buffer, model: model)
                Divider()
            }
            if findState.isPresented {
                EditorFindBar(buffer: buffer, state: findState)
                Divider()
            }
            TextEditorView(buffer: buffer, reviewThreads: gutterThreads,
                           problems: model.problems.all.filter { $0.fileURL == FileNode.canonical(buffer.url) }) { thread in
                model.focusedReviewThreadID = thread.id
                model.reviewCommentsRequest = thread.id
                if let line = thread.targetLine {
                    buffer.goToLine(line, column: 1, showFindIndicator: true)
                }
            }
        }
    }
}

struct DiskBanner: View {
    @ObservedObject var buffer: FileBuffer
    @ObservedObject var model: WorkspaceWindowModel

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(.paneSecondary)
            Text(message)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            actions
        }
        .controlSize(.small)
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.bar)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("File status")
    }

    private var name: String { buffer.displayName }

    private var symbol: String {
        switch buffer.diskState {
        case .recovered: "clock.arrow.circlepath"
        case .restoredDraft: "arrow.uturn.backward.circle"
        case .deleted: "trash"
        default: "exclamationmark.triangle"
        }
    }

    private var message: String {
        switch buffer.diskState {
        case .inSync: ""
        case .conflict: "\(name) changed on disk while you had unsaved edits."
        case .deleted: "\(name) was deleted on disk. Save to recreate it."
        case .unreadable: "\(name) changed on disk and is no longer readable text. Saving replaces it."
        case let .recovered(copy): "The other version on disk was kept as “\(copy.lastPathComponent)”."
        case let .restoredDraft(date):
            "Restored unsaved changes from \(date.formatted(.relative(presentation: .named)))."
        }
    }

    @ViewBuilder private var actions: some View {
        switch buffer.diskState {
        case .inSync, .unreadable:
            EmptyView()
        case .conflict:
            Button("Use Disk Version") { buffer.useDiskVersion() }
                .help("Replace your edits with the disk version. Undo brings your edits back.")
            Button("Keep Mine") { buffer.keepMine() }
                .help("Keep your edits. The disk version is copied to the Recovered folder.")
        case .deleted:
            Button("Save") { _ = model.save([buffer]) }
            Button("Close") { model.discardDeletedFile(buffer.url) }
                .help("Close the file without saving it.")
        case .restoredDraft:
            Button("Discard Changes") { buffer.discardRestoredDraft() }
                .help(buffer.isUntitled ? "Clear the restored text." : "Go back to the file on disk.")
            Button {
                buffer.dismissRecovered()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Dismiss")
        case let .recovered(copy):
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([copy]) }
            Button {
                buffer.dismissRecovered()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Dismiss")
        }
    }
}
