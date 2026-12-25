import AppKit
import EditorCore
import PreHostUI
import PreWorkspaceUI
import QuartzCore
import SwiftUI

extension FileViewMode {
    var symbol: String {
        switch self {
        case .file: "doc.text"
        case .preview: "eye"
        case .conflicts: "arrow.triangle.merge"
        case .unstaged: "square.dashed"
        case .staged: "checkmark.square"
        case .comparison: "rectangle.split.2x1"
        }
    }
}

private enum CardHeaderCapsuleStyle {
    /// Recessed segmented-control track so the elevated selected thumb stands out in both modes.
    static let fill = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 0, alpha: 0.22) : NSColor(white: 0, alpha: 0.06)
    }

    static let border = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.08) : NSColor(white: 0, alpha: 0.08)
    }
}

/// Shared segmented-control capsule: a recessed track holding `ToolbarTextSegment` or
/// `FileModeSegment` items whose active segment renders as an elevated thumb.
struct CardHeaderCapsule<Content: View>: View {
    let accessibilityLabel: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 2) {
            content()
        }
        .padding(2)
        .background {
            Capsule()
                .fill(Color(nsColor: CardHeaderCapsuleStyle.fill))
        }
        .overlay { Capsule().strokeBorder(Color(nsColor: CardHeaderCapsuleStyle.border), lineWidth: 0.5) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
    }
}

private struct CardHeaderCapsuleDivider: View {
    var body: some View {
        Rectangle().fill(Color(nsColor: .separatorColor)).frame(width: 1, height: 16).padding(.horizontal, 2)
    }
}

/// An Xcode-style mode chooser: a light capsule with a hairline edge and a faint shadow,
/// holding plain symbols, with the selected one sitting on a flat gray capsule. Comparison is
/// set apart by a thin separator, like Xcode's trailing editor-option button.
private struct FileModePicker: View {
    let modes: [FileViewMode]
    @Binding var selection: FileViewMode

    var body: some View {
        CardHeaderCapsule(accessibilityLabel: "File view") {
            ForEach(modes, id: \.self) { mode in
                if mode == .comparison {
                    CardHeaderCapsuleDivider()
                }
                FileModeSegment(mode: mode, isSelected: mode == selection) { selection = mode }
            }
        }
    }
}

/// Controls for the Settings card header: standalone Open JSON and Reveal in Finder buttons,
/// followed by a `FileModePicker`-style capsule for the Global / Workspace scope toggle.
private struct SettingsHeaderControls: View {
    @ObservedObject var window: WorkspaceWindowModel
    @ObservedObject var state: SettingsViewState
    private let settings = SettingsManager.shared

    private var activeScope: SettingsLayerKind {
        window.mainFolder == nil ? .global : state.scope
    }

    var body: some View {
        HStack(spacing: 8) {
            Button {
                if activeScope == .workspace {
                    settings.openWorkspaceSettings(in: window)
                } else {
                    settings.openGlobalSettings(in: window)
                }
            } label: {
                Image(systemName: "curlybraces")
            }
            .buttonStyle(FlatToolbarButtonStyle())
            .help(activeScope == .workspace
                  ? "Open .pre/settings.json in the editor"
                  : "Open global settings.json in the editor")
            .accessibilityLabel("Open JSON")
            .accessibilityIdentifier("PreOpenSettingsJSONButton")

            Button {
                if activeScope == .workspace {
                    settings.revealWorkspaceSettingsInFinder(in: window)
                } else {
                    settings.revealGlobalSettingsInFinder()
                }
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(FlatToolbarButtonStyle())
            .help(activeScope == .workspace
                  ? "Reveal .pre/settings.json in Finder"
                  : "Reveal global settings.json in Finder")
            .accessibilityLabel("Reveal in Finder")

            if let mainFolder = window.mainFolder {
                CardHeaderCapsule(accessibilityLabel: "Settings scope") {
                    ToolbarTextSegment(
                        title: "Global",
                        isSelected: activeScope == .global,
                        helpText: "Edit global \(settings.globalURL.path)"
                    ) {
                        state.scope = .global
                    }
                    ToolbarTextSegment(
                        title: "Workspace",
                        isSelected: activeScope == .workspace,
                        helpText: "Edit \(mainFolder.lastPathComponent)/.pre/settings.json"
                    ) {
                        state.scope = .workspace
                    }
                }
                .accessibilityIdentifier("PreSettingsScopePicker")
            }
        }
    }
}

struct ToolbarTextSegment: View {
    let title: String
    let isSelected: Bool
    let helpText: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            // Size to the medium-weight title so selection doesn't change the segment width.
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .hidden()
                .overlay {
                    Text(title)
                        .font(.system(size: 12, weight: isSelected ? .medium : .regular))
                }
                .padding(.horizontal, 10)
                .frame(height: 24)
        }
        .buttonStyle(FlatToolbarButtonStyle(isSelected: isSelected, isSegment: true))
        .help(helpText)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct FileModeSegment: View {
    let mode: FileViewMode
    let isSelected: Bool
    let choose: () -> Void

    private var title: String { mode == .comparison ? "Compare with Last Commit" : mode.rawValue }

    var body: some View {
        Button(action: choose) {
            Image(systemName: mode.symbol)
                .font(.system(size: 14, weight: .regular))
                .frame(width: 34, height: 24)
        }
        .buttonStyle(FlatToolbarButtonStyle(isSelected: isSelected, isSegment: true))
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct ExplorerModePicker: View {
    @ObservedObject var explorer: FileExplorerModel

    private func symbol(for mode: FileExplorerModel.Mode) -> String {
        switch mode {
        case .columns: "rectangle.split.3x1"
        case .icons: "square.grid.2x2"
        case .list: "list.bullet"
        case .outline: "list.bullet.indent"
        }
    }

    var body: some View {
        Menu {
            Picker("Explorer view", selection: $explorer.mode) {
                ForEach(FileExplorerModel.Mode.allCases, id: \.self) { mode in
                    Label(mode.rawValue, systemImage: symbol(for: mode)).tag(mode)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 2) {
                Image(systemName: symbol(for: explorer.mode))
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(FlatToolbarButtonStyle(elevatesWhenPressed: true))
        .fixedSize()
        .accessibilityLabel("Explorer view")
        .accessibilityValue(explorer.mode.rawValue)
        .help("Change explorer view (\(explorer.mode.rawValue))")
    }
}

/// Shared header, toolbar buttons, divider and `MainArea` used by both `EntryCard` and
/// `CoreAnimationCardOpener` so every entry kind renders identically during open and at rest.
struct EntryCardContent: View {
    let entry: SmartEntry?
    let isPopup: Bool
    @ObservedObject var window: WorkspaceWindowModel
    var openWindowAction: OpenWindowAction? = nil
    var deferNativeEditor: Bool = false
    /// Non-nil when peeking a file's Git diff in a popup (omits the mode picker and leaves `fileModes` unchanged).
    var peekMode: FileViewMode? = nil
    let close: () -> Void
    var closeSplit: (() -> Void)? = nil
    var minimize: (() -> Void)?
    var expand: (() -> Void)?
    var beginDrag: () -> Void = {}
    var endDrag: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if !isPopup, window.showsPaneHeaderItem(.backForward),
                   let entry, let pane = window.layout.pane(containing: entry.id) {
                    HistoryButtons(window: window, pane: pane).fixedSize()
                }
                title.overlay {
                    if let entry {
                        EntryDragPointer(entry: entry, beginDrag: beginDrag, endDrag: endDrag)
                        if let url = entry.url, entry.kind == .file || entry.kind.showsExplorer {
                            PaneTitlePathPopup(entry: entry, url: { url }, window: window)
                        } else if entry.kind == .terminal,
                                  window.terminalDirectory(for: entry.id) != nil {
                            PaneTitlePathPopup(
                                entry: entry,
                                url: { [weak window] in window?.terminalDirectory(for: entry.id, refresh: true) },
                                window: window
                            )
                        }
                    }
                }
                if let entry, entry.kind == .file, peekMode == nil {
                    let isBinary = entry.url.map {
                        FilePreviewCatalog.builtIn.isBinaryPreviewFile($0)
                            || window.existingBuffer(for: entry)?.isUnsupportedTextEncoding == true
                    } ?? false
                    let canPreview = !isBinary && (entry.url.map { FilePreviewCatalog.builtIn.canPreviewTextFile($0) } ?? false)
                    let mode = window.fileModes[entry.id] ?? .file
                    let modes: [FileViewMode] = if isBinary {
                        mode.available(for: window.change(for: entry), canPreview: false)
                    } else {
                        mode.available(for: window.change(for: entry), canPreview: canPreview)
                    }
                    if let url = entry.url, window.showsPaneHeaderItem(.reviewComments) {
                        FileReviewCommentsButton(entry: entry, url: url, model: window)
                    }
                    if let outline = window.diffOutlineController(for: entry.id, isPopup: isPopup),
                       window.showsPaneHeaderItem(.diffOutline) {
                        DiffOutlineButton(controller: outline)
                    }
                    if modes.count > 1, window.showsPaneHeaderItem(.fileModes) {
                        FileModePicker(modes: modes, selection: Binding(
                            get: { mode },
                            set: { window.fileModes[entry.id] = $0 }
                        )).fixedSize()
                    }
                } else if let entry, entry.kind == .file, peekMode != nil {
                    if let outline = window.diffOutlineController(for: entry.id, isPopup: isPopup),
                       window.showsPaneHeaderItem(.diffOutline) {
                        DiffOutlineButton(controller: outline)
                    }
                } else if let entry, entry.kind == .commit || entry.kind == .diff {
                    if window.showsPaneHeaderItem(.diffOutline) {
                        DiffOutlineButton(controller: window.diffOutlineController(for: entry.id, isPopup: isPopup))
                    }
                } else if let entry, entry.kind == .settings, window.showsPaneHeaderItem(.settingsControls) {
                    SettingsHeaderControls(window: window, state: window.settingsViewState)
                        .fixedSize()
                } else if let entry, entry.kind == .tasksEditor, window.showsPaneHeaderItem(.tasksEditorControls) {
                    TasksEditorHeaderControls(window: window, state: window.tasksEditorState)
                        .fixedSize()
                } else if let entry, entry.kind == .find, window.showsPaneHeaderItem(.findControls) {
                    FindHeaderControls(window: window, state: window.findViewState)
                        .fixedSize()
                } else if let entry, entry.kind == .chat, let session = window.chats.session(entry.id) {
                    HStack(spacing: 4) {
                        if window.showsPaneHeaderItem(.chatBackgroundTasks) {
                            ChatBackgroundTasksButton(tasks: window.backgroundTasks(session))
                        }
                        if window.showsPaneHeaderItem(.chatUsage) {
                            ChatUsageBadge(window: window, session: session)
                        }
                        if window.showsPaneHeaderItem(.chatOutline) {
                            ChatOutlineButton(window: window, session: session)
                        }
                    }
                    .fixedSize()
                } else if let entry, entry.kind == .terminal, let session = window.terminals.session(entry.id) {
                    if let remote = window.terminalControllers[entry.id]?.remote {
                        HostTerminalStatus(remote)
                    }
                    HStack(spacing: 4) {
                        if let controller = window.terminalControllers[entry.id],
                           window.showsPaneHeaderItem(.changedFiles) {
                            DirectReviewHeaderButton(model: controller.direct)
                        }
                        if session.command != nil, window.showsPaneHeaderItem(.terminalRerun) {
                            Button {
                                window.rerunTerminal(entry.id)
                            } label: {
                                Image(systemName: "arrow.clockwise")
                            }
                            .buttonStyle(FlatToolbarButtonStyle())
                            .disabled(session.isRunning)
                            .help("Rerun")
                            .accessibilityLabel("Rerun")
                        }
                    }
                    .fixedSize()
                } else if let entry, entry.kind == .build,
                          (window.taskRuns.run(entry.id) != nil || window.configuredTask(for: entry.id) != nil) {
                    let run = window.taskRuns.run(entry.id)
                    let configuredTask = window.configuredTask(for: entry.id)
                    HStack(spacing: 4) {
                        if let controller = window.taskControllers[entry.id],
                           window.showsPaneHeaderItem(.changedFiles) {
                            DirectReviewHeaderButton(model: controller.direct)
                        }
                        if let run {
                            if !window.showsPaneHeaderItem(.taskRun) {
                                EmptyView()
                            } else if run.isRunning {
                                Button {
                                    window.stopTaskRun(entry.id)
                                } label: {
                                    Image(systemName: "stop.fill")
                                }
                                .buttonStyle(FlatToolbarButtonStyle())
                                .help("Stop Task")
                                .accessibilityLabel("Stop Task")
                                .accessibilityIdentifier("PreTaskStopButton")
                            } else {
                                Button {
                                    window.rerunTaskRun(entry.id)
                                } label: {
                                    Image(systemName: "arrow.clockwise")
                                }
                                .buttonStyle(FlatToolbarButtonStyle())
                                .help(run.host.title("Rerun Task"))
                                .accessibilityLabel(run.host.title("Rerun Task"))
                                .accessibilityIdentifier("PreTaskRerunButton")
                            }
                            if run.problemCount > 0, window.showsPaneHeaderItem(.taskProblems) {
                                Button {
                                    window.showProblems()
                                } label: {
                                    Image(systemName: "exclamationmark.triangle")
                                }
                                .buttonStyle(FlatToolbarButtonStyle())
                                .help("Show Problems (\(run.problemCount))")
                                .accessibilityLabel("Show Problems")
                            }
                        } else if let task = configuredTask, window.showsPaneHeaderItem(.taskRun) {
                            Button {
                                window.runTask(task)
                            } label: {
                                Image(systemName: "play.fill")
                            }
                            .buttonStyle(FlatToolbarButtonStyle())
                            .help(window.runDestinationPreference.host.title("Run \(task.label)"))
                            .accessibilityLabel(window.runDestinationPreference.host.title("Run Task"))
                            .accessibilityIdentifier("PreTaskRunButton")
                        }
                        if let task = configuredTask, window.showsPaneHeaderItem(.taskEdit) {
                            Button {
                                window.showTasksEditor(scope: task.source, selectingLabel: task.label)
                            } label: {
                                Image(systemName: "slider.horizontal.3")
                            }
                            .buttonStyle(FlatToolbarButtonStyle())
                            .help("Edit Task…")
                            .accessibilityLabel("Edit Task")
                            .accessibilityIdentifier("PreTaskEditButton")
                        }
                    }
                    .fixedSize()
                } else if let entry, entry.kind.showsExplorer, let url = entry.url {
                    let explorer = window.explorer(for: url)
                    HStack(spacing: 4) {
                        if window.showsPaneHeaderItem(.explorerView) {
                            ExplorerModePicker(explorer: explorer)
                        }
                        if window.showsPaneHeaderItem(.newFile) {
                            Button {
                                let folder = window.targetFolder(in: explorer, selection: explorer.primarySelection ?? explorer.selection.first)
                                window.promptNewFile(in: folder)
                            } label: {
                                Image(systemName: "doc.badge.plus")
                            }
                            .buttonStyle(FlatToolbarButtonStyle())
                            .help("New File…")
                            .accessibilityLabel("New File")
                        }

                        if window.showsPaneHeaderItem(.newFolder) {
                            Button {
                                let folder = window.targetFolder(in: explorer, selection: explorer.primarySelection ?? explorer.selection.first)
                                window.promptNewFolder(in: folder)
                            } label: {
                                Image(systemName: "folder.badge.plus")
                            }
                            .buttonStyle(FlatToolbarButtonStyle())
                            .help("New Folder…")
                            .accessibilityLabel("New Folder")
                        }
                    }
                    .fixedSize()
                }
                if let minimize, window.showsPaneHeaderItem(.minimize) {
                    Button(action: minimize) {
                        Image(systemName: "minus")
                    }
                    .buttonStyle(FlatToolbarButtonStyle())
                    .help("Minimize to Sidebar")
                    .accessibilityLabel("Minimize to Sidebar")
                }
                if let expand, window.showsPaneHeaderItem(.expand) {
                    Button(action: expand) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                    }
                    .buttonStyle(FlatToolbarButtonStyle())
                    .help("Expand to Pane")
                    .accessibilityLabel("Expand to Pane")
                }
                Button(action: close) {
                    Image(systemName: "xmark")
                }
                .buttonStyle(FlatToolbarButtonStyle())
                .keyboardShortcut(isPopup ? .cancelAction : nil)
                .help(isPopup ? "Close Popup" : "Close Pane")
                .accessibilityLabel(isPopup ? "Close Popup" : "Close Pane")
            }
            .padding(.horizontal, PopupMetrics.titleInset)
            .frame(height: PopupMetrics.headerHeight)
            .contentShape(Rectangle())
            .contextMenu {
                PaneHeaderContextMenu(
                    entry: entry,
                    isPopup: isPopup,
                    window: window,
                    close: close,
                    closeSplit: closeSplit,
                    minimize: minimize,
                    expand: expand
                )
            }
            Divider()
            MainArea(entry: entry, model: window, openWindowAction: openWindowAction,
                     deferNativeEditor: deferNativeEditor, fileModeOverride: peekMode)
                .id(window.mainAreaContentID(for: entry, fileModeOverride: peekMode))
                .environment(\.isInsidePopup, isPopup)
                .environment(\.popupContentDrag, isPopup ? PopupContentDrag(begin: beginDrag, end: endDrag) : nil)
                .transition(.opacity)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var isProvisionalPane: Bool {
        guard !isPopup, let entry,
              let pane = window.layout.pane(containing: entry.id) else { return false }
        return window.layout.isProvisional(pane)
    }

    @ViewBuilder private var title: some View {
        if let entry, entry.kind == .terminal, let remote = window.terminalControllers[entry.id]?.remote {
            HostTerminalPaneTitle(
                entry: entry,
                remote: remote,
                provisional: isProvisionalPane,
                iconColor: Color(nsColor: .paneSecondaryLabel)
            )
        } else if let entry, entry.kind == .terminal,
                  let controller = window.terminalControllers[entry.id],
                  let fallback = window.terminals.session(entry.id)?.workingDirectory {
            LocalTerminalPaneTitle(
                entry: entry,
                controller: controller,
                fallbackDirectory: fallback,
                workspaceRoot: window.mainFolder,
                provisional: isProvisionalPane,
                iconColor: Color(nsColor: .paneSecondaryLabel)
            )
        } else if let entry, entry.kind == .terminal,
                  let directory = window.terminalDirectory(for: entry.id) {
            let canonical = FileNode.canonical(directory)
            PaneTitle(
                entry: entry,
                provisional: isProvisionalPane,
                iconColor: Color(nsColor: .paneSecondaryLabel),
                postfix: TerminalSession.headerPostfix(directory: canonical, relativeTo: window.mainFolder)
            )
            .help(canonical.path)
        } else {
            PaneTitle(entry: entry, provisional: isProvisionalPane, iconColor: Color(nsColor: .paneSecondaryLabel))
        }
    }
}

/// Pane header title for a local terminal: observes the controller's live working directory,
/// shows a muted path postfix once the shell leaves the workspace root, and shows the full path on hover.
private struct LocalTerminalPaneTitle: View {
    let entry: SmartEntry
    @ObservedObject var controller: TerminalController
    let fallbackDirectory: URL
    let workspaceRoot: URL?
    let provisional: Bool
    let iconColor: Color

    var body: some View {
        let mapped = TerminalSession.mappedDirectory(controller.directory ?? fallbackDirectory, workspaceRoot: workspaceRoot)
        PaneTitle(
            entry: entry,
            provisional: provisional,
            iconColor: iconColor,
            postfix: TerminalSession.headerPostfix(directory: mapped, relativeTo: workspaceRoot)
        )
        .help(mapped.path)
    }
}

struct EntryCard: View {
    let entry: SmartEntry?
    let isPopup: Bool
    @EnvironmentObject private var window: WorkspaceWindowModel
    /// 0 looks like the sidebar row, 1 is the open popup.
    let fraction: Double
    /// 0 when floating as a popup, 1 when docked as a pane.
    var paneFraction: Double = 1
    /// The card's current size.
    let size: CGSize
    /// The popup content is laid out once at its final size and scaled with the card, so it
    /// reads as one object growing rather than a window being uncovered, and nothing reflows.
    let fullSize: CGSize
    /// True while `CoreAnimationCardOpener` owns the live `FileEditor` scroll view during open.
    var deferNativeEditor: Bool = false
    var peekMode: FileViewMode? = nil
    let close: () -> Void
    /// Panes only: closes the pane and removes its split slot when other splits remain.
    var closeSplit: (() -> Void)? = nil
    /// Panes only: minimizes the pane directly into the sidebar without closing its buffer.
    var minimize: (() -> Void)?
    /// Popups only: turns the popup into a pane.
    var expand: (() -> Void)?
    var beginDrag: () -> Void = {}
    var endDrag: () -> Void = {}

    var body: some View {
        let radius = 6 + (PopupMetrics.cornerRadius - 6) * fraction
        let rawScale = fullSize.width > 0 ? size.width / fullSize.width : 1
        let scale = min(rawScale, 1)
        let surface = PopupHandoff.ramp(fraction, 0, 0.25)
        let contentOpacity = PopupHandoff.ramp(fraction, 0.1, 0.45)
        let floatWeight = isPopup ? (1 - min(max(paneFraction, 0), 1)) : 0
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: radius)
                .fill(Color(nsColor: .entryCardBackground).opacity(surface))
                .shadow(color: .black.opacity((0.10 + 0.12 * floatWeight) * fraction),
                        radius: (3 + 13 * floatWeight) * fraction, y: (1 + 5 * floatWeight) * fraction)
            EntryCardContent(
                entry: entry,
                isPopup: isPopup,
                window: window,
                deferNativeEditor: deferNativeEditor,
                peekMode: peekMode,
                close: close,
                closeSplit: closeSplit,
                minimize: minimize,
                expand: expand,
                beginDrag: beginDrag,
                endDrag: endDrag
            )
            .frame(width: fullSize.width, height: fullSize.height)
            .scaleEffect(scale, anchor: .topLeading)
            .frame(width: size.width, height: size.height, alignment: rawScale > 1 ? .center : .topLeading)
            .opacity(contentOpacity)
            .clipShape(.rect(cornerRadius: radius))
            RoundedRectangle(cornerRadius: radius)
                .strokeBorder(.separator, lineWidth: 0.5)
                .opacity(surface)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(isPopup ? "Popup" : "Pane"): \(entry?.title ?? "Pane")")
    }
}

/// The final-size host is shared by interactive popup openings and one-shot pane openings.
struct PopupOpenPresentation: Equatable {
    var isPane = false
    var popupID: UUID
    /// Starting frame in window coordinates: the sidebar row for popups, an inset frame for panes.
    var sourceFrame: CGRect
    /// Resting target frame in window coordinates (top-left origin).
    var restingFrame: CGRect
    /// Current visual frame in window coordinates (top-left origin).
    var visualFrame: CGRect
    /// 0 at the sidebar row, 1 fully open.
    var fraction: Double
    /// True if the opening popup is dismissed mid-flight.
    var isDismissing: Bool
    /// Monotonic Core Animation command emitted by `SwipeController`.
    var motion: SwipeController.Popup.MotionSpec
    /// True for popups that open where they rest (keyboard commands, Find results): the card
    /// and its content fade over most of the zoom instead of appearing early on the way out
    /// of a sidebar row.
    var fadesInPlace = false
}

/// Drives opening a card from a sidebar row purely in Core Animation (`CALayer` +
/// `CASpringAnimation`) so AppKit-backed views (`FileExplorer` `List`, `FileEditor` `NSTextView`,
/// `GitContent` `List`) lay out once at `target.size` and scale on the GPU with zero row
/// re-tiling or spring-tail oscillation. Hands off cleanly to `EntryCard` upon settling.
struct CoreAnimationCardOpener: View {
    let entry: SmartEntry
    let presentation: PopupOpenPresentation
    var peekMode: FileViewMode? = nil
    @ObservedObject var model: WorkspaceWindowModel
    let controller: SwipeController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        CoreAnimationPopupOpenerHost(
            entryID: entry.id,
            presentation: presentation,
            rootView: EntryCardContent(
                entry: entry,
                isPopup: !presentation.isPane,
                window: model,
                openWindowAction: openWindow,
                peekMode: peekMode,
                close: {
                    if presentation.isPane, let pane = model.layout.pane(containing: entry.id) {
                        model.requestClosePane(pane)
                    } else { controller.dismissPopup() }
                },
                minimize: presentation.isPane ? { controller.minimizePane(entry) } : nil,
                expand: presentation.isPane ? nil : { controller.expandPopup() }
            )
            .environmentObject(model)
            .environment(\.isOccludedByPopup, true)
            .environment(\.isCardOpenerClone, true),
            onOpenFinished: { id in
                if presentation.isPane { controller.finishPaneOpening(id: id) }
                else { controller.finishOpeningAnimation(id: id) }
            }
        )
    }
}

private struct CoreAnimationPopupOpenerHost<Content: View>: NSViewRepresentable {
    let entryID: SmartEntry.ID
    let presentation: PopupOpenPresentation
    let rootView: Content
    let onOpenFinished: (UUID) -> Void

    func makeNSView(context: Context) -> ContainerView {
        let view = ContainerView(rootView: AnyView(rootView))
        view.onOpenFinished = onOpenFinished
        view.update(entryID: entryID, rootView: AnyView(rootView), presentation: presentation)
        return view
    }

    func updateNSView(_ view: ContainerView, context: Context) {
        view.onOpenFinished = onOpenFinished
        view.update(entryID: entryID, rootView: AnyView(rootView), presentation: presentation)
    }

    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }

    private struct LayerState {
        var localFrame: CGRect
        var scale: CGFloat
        var cornerRadius: CGFloat
        var surface: CGFloat
        var contentOpacity: CGFloat
        var shadowOpacity: Float
        var shadowRadius: CGFloat
        var shadowOffsetY: CGFloat

        static func make(for p: PopupOpenPresentation) -> LayerState {
            var state = make(visualFrame: p.visualFrame, restingFrame: p.restingFrame, fraction: p.fraction,
                             fadesInPlace: p.fadesInPlace)
            if p.isPane {
                state.shadowRadius = 3
                state.shadowOffsetY = 1
                state.shadowOpacity = 0.10
            }
            return state
        }

        /// Background and content opacity at `fraction`.
        static func fades(_ f: Double, inPlace: Bool) -> (surface: Double, content: Double) {
            inPlace ? (PopupHandoff.ramp(f, 0, 0.6), PopupHandoff.ramp(f, 0, 0.7))
                    : (PopupHandoff.ramp(f, 0, 0.25), PopupHandoff.ramp(f, 0.1, 0.45))
        }

        static func make(visualFrame: CGRect, restingFrame: CGRect, fraction: Double,
                         fadesInPlace: Bool = false) -> LayerState {
            let f = min(max(fraction, 0), 1)
            let local = CGRect(
                x: visualFrame.minX - restingFrame.minX,
                y: visualFrame.minY - restingFrame.minY,
                width: max(visualFrame.width, 0),
                height: max(visualFrame.height, 0)
            )
            let rawScale = restingFrame.width > 0 ? local.width / restingFrame.width : 1
            let fade = fades(f, inPlace: fadesInPlace)
            return LayerState(
                localFrame: local,
                scale: min(max(rawScale, 0.001), 1),
                cornerRadius: 6 + (PopupMetrics.cornerRadius - 6) * f,
                surface: fade.surface,
                contentOpacity: fade.content,
                shadowOpacity: Float(0.22 * f),
                shadowRadius: 16 * f,
                shadowOffsetY: 6 * f
            )
        }
    }

    final class ContainerView: NSView {
        override var isFlipped: Bool { true }
        var onOpenFinished: ((UUID) -> Void)?

        private let shadowLayer = CALayer()
        private let clipView = FlippedView()
        private let contentScaleView = FlippedView()
        private let hostingView: NSHostingView<AnyView>
        private let borderLayer = CALayer()
        /// Rounded clip for the card. A layer mask rather than a shrinking `clipView` frame, so
        /// AppKit keeps the full-size content's visible rect intact and the text view draws
        /// every line instead of only the part that fits the scaled-down frame in unscaled points.
        private let maskLayer = CALayer()

        private struct PendingAnimation {
            let start: LayerState
            let end: LayerState
            let startFraction: Double
            let endFraction: Double
            let spring: Motion.SpringParameters
            let presentation: PopupOpenPresentation
        }

        private var hasAppliedInitialState = false
        private var lastEntryID: SmartEntry.ID?
        private var lastPresentation: PopupOpenPresentation?
        private var lastMotionID = 0
        private var lastFullSize: CGSize = .zero
        private var isAnimating = false
        private var animationGeneration = 0
        private var pendingAnimation: PendingAnimation?
        private var lastAppliedState: LayerState?

        init(rootView: AnyView) {
            hostingView = NSHostingView(rootView: rootView)
            super.init(frame: .zero)
            wantsLayer = true
            clipsToBounds = false
            layer?.masksToBounds = false

            shadowLayer.isGeometryFlipped = true
            shadowLayer.anchorPoint = .zero
            shadowLayer.cornerCurve = .continuous
            shadowLayer.masksToBounds = false
            shadowLayer.shadowColor = NSColor.black.cgColor
            layer?.addSublayer(shadowLayer)

            clipView.wantsLayer = true
            clipView.clipsToBounds = false
            clipView.autoresizingMask = []
            addSubview(clipView)

            maskLayer.anchorPoint = .zero
            maskLayer.cornerCurve = .continuous
            maskLayer.backgroundColor = NSColor.black.cgColor
            clipView.layer?.mask = maskLayer

            contentScaleView.wantsLayer = true
            contentScaleView.clipsToBounds = false
            contentScaleView.autoresizingMask = []
            contentScaleView.layer?.anchorPoint = .zero
            contentScaleView.layer?.position = .zero
            clipView.addSubview(contentScaleView)

            hostingView.autoresizingMask = [.width, .height]
            contentScaleView.addSubview(hostingView)

            borderLayer.isGeometryFlipped = true
            borderLayer.anchorPoint = .zero
            borderLayer.position = .zero
            borderLayer.cornerCurve = .continuous
            borderLayer.borderWidth = 0.5
            borderLayer.backgroundColor = nil
            borderLayer.zPosition = 1000
            clipView.layer?.addSublayer(borderLayer)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            refreshAppearanceColors()
            if window != nil, let pending = pendingAnimation {
                pendingAnimation = nil
                animate(from: pending.start, to: pending.end,
                        startFraction: pending.startFraction, endFraction: pending.endFraction,
                        spring: pending.spring, presentation: pending.presentation)
            }
        }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            refreshAppearanceColors()
        }

        func update(entryID: SmartEntry.ID, rootView: AnyView, presentation: PopupOpenPresentation) {
            if lastEntryID != nil && (lastEntryID != entryID || lastPresentation?.popupID != presentation.popupID) {
                hostingView.rootView = rootView
            }
            lastEntryID = entryID

            let targetState = LayerState.make(for: presentation)
            let previousFraction = lastPresentation?.fraction ?? presentation.fraction

            let fullSize = presentation.restingFrame.size
            if fullSize != lastFullSize, fullSize.width > 0, fullSize.height > 0 {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                let contentRect = CGRect(origin: .zero, size: fullSize)
                clipView.frame = contentRect
                clipView.layer?.mask = maskLayer
                contentScaleView.frame = contentRect
                hostingView.frame = contentRect
                CATransaction.commit()
                lastFullSize = fullSize
            }

            // Reset if SwiftUI ever reuses this host for a different popup instance.
            if let lastID = lastPresentation?.popupID, lastID != presentation.popupID {
                cancelAnimations()
                pendingAnimation = nil
                hasAppliedInitialState = false
                lastMotionID = 0
            }

            if !hasAppliedInitialState {
                hasAppliedInitialState = true
                // A coalesced `presentPopup` can set `fraction = 1` before SwiftUI mounts this
                // view. Because nothing has been shown on screen yet, start the zoom cleanly from
                // `sourceFrame` (`fraction = 0`) instead of popping in at full size.
                if presentation.motion.kind != .none,
                   let spring = Motion.springParameters(for: presentation.motion.kind) {
                    let startState = LayerState.make(
                        visualFrame: presentation.sourceFrame,
                        restingFrame: presentation.restingFrame,
                        fraction: 0,
                        fadesInPlace: presentation.fadesInPlace
                    )
                    applyImmediate(startState)
                    let endFraction = min(max(presentation.fraction, 0), 1)
                    if window != nil {
                        animate(from: startState, to: targetState,
                                startFraction: 0, endFraction: endFraction,
                                spring: spring, presentation: presentation)
                    } else {
                        pendingAnimation = PendingAnimation(
                            start: startState, end: targetState,
                            startFraction: 0, endFraction: endFraction,
                            spring: spring, presentation: presentation
                        )
                    }
                    lastPresentation = presentation
                    lastMotionID = presentation.motion.id
                    return
                }
                applyImmediate(targetState)
                if !presentation.isDismissing, presentation.fraction >= 1 {
                    let popupID = presentation.popupID
                    DispatchQueue.main.async { [weak self] in
                        self?.onOpenFinished?(popupID)
                    }
                }
                lastPresentation = presentation
                lastMotionID = presentation.motion.id
                return
            }

            // Explicit animated transition (Open as Popup, mid-open Esc/dismiss).
            if presentation.motion.id != lastMotionID,
               let spring = Motion.springParameters(for: presentation.motion.kind) {
                let startState: LayerState
                let startFraction: Double
                if window == nil {
                    startState = LayerState.make(
                        visualFrame: presentation.sourceFrame,
                        restingFrame: presentation.restingFrame,
                        fraction: 0,
                        fadesInPlace: presentation.fadesInPlace
                    )
                    startFraction = 0
                    applyImmediate(startState)
                } else {
                    startState = liveState(fallback: lastAppliedState ?? lastPresentation.map(LayerState.make(for:)) ?? targetState)
                    startFraction = inferredFraction(from: startState, fallback: previousFraction)
                }
                let endFraction = min(max(presentation.fraction, 0), 1)
                if window != nil {
                    pendingAnimation = nil
                    animate(from: startState, to: targetState,
                            startFraction: startFraction, endFraction: endFraction,
                            spring: spring, presentation: presentation)
                } else {
                    pendingAnimation = PendingAnimation(
                        start: startState, end: targetState,
                        startFraction: startFraction, endFraction: endFraction,
                        spring: spring, presentation: presentation
                    )
                }
                lastPresentation = presentation
                lastMotionID = presentation.motion.id
                return
            }

            if !isAnimating {
                applyImmediate(targetState)
            }
            lastPresentation = presentation
            lastMotionID = presentation.motion.id
        }

        private func resolvedColors(surface: CGFloat) -> (background: CGColor, border: CGColor) {
            var bg = NSColor.controlBackgroundColor.withAlphaComponent(surface).cgColor
            var border = NSColor.separatorColor.cgColor
            effectiveAppearance.performAsCurrentDrawingAppearance {
                bg = NSColor.entryCardBackground.withAlphaComponent(surface).cgColor
                border = NSColor.separatorColor.cgColor
            }
            return (bg, border)
        }

        private func refreshAppearanceColors() {
            guard let presentation = lastPresentation else { return }
            let state = LayerState.make(for: presentation)
            let colors = resolvedColors(surface: state.surface)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            shadowLayer.backgroundColor = colors.background
            borderLayer.borderColor = colors.border
            CATransaction.commit()
        }

        /// Places the full-size content at the card's origin, scaled about its top-left corner.
        private static func contentTransform(_ state: LayerState) -> CATransform3D {
            var t = CATransform3DMakeTranslation(state.localFrame.minX, state.localFrame.minY, 0)
            if state.scale != 1 { t = CATransform3DScale(t, state.scale, state.scale, 1) }
            return t
        }

        private func cancelAnimations() {
            animationGeneration += 1
            isAnimating = false
            pendingAnimation = nil
            shadowLayer.removeAllAnimations()
            maskLayer.removeAllAnimations()
            borderLayer.removeAllAnimations()
            contentScaleView.layer?.removeAllAnimations()
        }

        private func liveState(fallback: LayerState) -> LayerState {
            guard isAnimating else { return fallback }
            let shadowPres = shadowLayer.presentation() ?? shadowLayer
            let contentPres = contentScaleView.layer?.presentation() ?? contentScaleView.layer

            let pos = shadowPres.position
            let size = shadowPres.bounds.size
            let scaleX = (contentPres?.value(forKeyPath: "transform.scale.x") as? CGFloat) ?? fallback.scale
            let bgAlpha = shadowPres.backgroundColor?.alpha ?? fallback.surface

            return LayerState(
                localFrame: CGRect(origin: pos, size: size),
                scale: min(max(scaleX, 0.001), 1),
                cornerRadius: shadowPres.cornerRadius,
                surface: bgAlpha,
                contentOpacity: CGFloat(contentPres?.opacity ?? Float(fallback.contentOpacity)),
                shadowOpacity: shadowPres.shadowOpacity,
                shadowRadius: shadowPres.shadowRadius,
                shadowOffsetY: -shadowPres.shadowOffset.height
            )
        }

        private func inferredFraction(from state: LayerState, fallback: Double) -> Double {
            let span = PopupMetrics.cornerRadius - 6
            guard span > 0, isAnimating else { return min(max(fallback, 0), 1) }
            return min(max(Double((state.cornerRadius - 6) / span), 0), 1)
        }

        private func applyImmediate(_ state: LayerState) {
            let colors = resolvedColors(surface: state.surface)
            let sizeRect = CGRect(origin: .zero, size: state.localFrame.size)

            CATransaction.begin()
            CATransaction.setDisableActions(true)

            shadowLayer.position = state.localFrame.origin
            shadowLayer.bounds = sizeRect
            shadowLayer.cornerRadius = state.cornerRadius
            shadowLayer.backgroundColor = colors.background
            shadowLayer.shadowOpacity = state.shadowOpacity
            shadowLayer.shadowRadius = state.shadowRadius
            shadowLayer.shadowOffset = CGSize(width: 0, height: -state.shadowOffsetY)

            maskLayer.position = state.localFrame.origin
            maskLayer.bounds = sizeRect
            maskLayer.cornerRadius = state.cornerRadius

            borderLayer.position = state.localFrame.origin
            borderLayer.bounds = sizeRect
            borderLayer.cornerRadius = state.cornerRadius
            borderLayer.borderColor = colors.border
            borderLayer.opacity = Float(state.surface)

            contentScaleView.layer?.transform = Self.contentTransform(state)
            contentScaleView.layer?.opacity = Float(state.contentOpacity)

            CATransaction.commit()
            lastAppliedState = state
        }

        private func animate(
            from start: LayerState,
            to end: LayerState,
            startFraction: Double,
            endFraction: Double,
            spring: Motion.SpringParameters,
            presentation: PopupOpenPresentation
        ) {
            cancelAnimations()
            animationGeneration += 1
            let generation = animationGeneration
            isAnimating = true

            if presentation.isPane && SwipeDebug.enabled {
                SwipeDebug.log("CA pane open: \(presentation.sourceFrame) → \(presentation.restingFrame)")
            }
            let endColors = resolvedColors(surface: end.surface)
            let sampleAnim = spring.makeAnimation(keyPath: "position")
            let totalDuration = sampleAnim.duration

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            CATransaction.setCompletionBlock { [weak self] in
                guard let self, self.animationGeneration == generation else { return }
                self.isAnimating = false
                if endFraction >= 1, !presentation.isDismissing {
                    self.onOpenFinished?(presentation.popupID)
                }
            }

            let endRect = CGRect(origin: .zero, size: end.localFrame.size)
            shadowLayer.position = end.localFrame.origin
            shadowLayer.bounds = endRect
            shadowLayer.cornerRadius = end.cornerRadius
            shadowLayer.backgroundColor = endColors.background
            shadowLayer.shadowOpacity = end.shadowOpacity
            shadowLayer.shadowRadius = end.shadowRadius
            shadowLayer.shadowOffset = CGSize(width: 0, height: -end.shadowOffsetY)

            maskLayer.position = end.localFrame.origin
            maskLayer.bounds = endRect
            maskLayer.cornerRadius = end.cornerRadius

            borderLayer.position = end.localFrame.origin
            borderLayer.bounds = endRect
            borderLayer.cornerRadius = end.cornerRadius
            borderLayer.borderColor = endColors.border
            borderLayer.opacity = Float(end.surface)

            contentScaleView.layer?.transform = Self.contentTransform(end)
            contentScaleView.layer?.opacity = Float(end.contentOpacity)

            var addedAnimation = false
            func addSpring(_ layer: CALayer?, keyPath: String, from: Any, to: Any) {
                guard let layer else { return }
                let anim = spring.makeAnimation(keyPath: keyPath)
                anim.fromValue = from
                anim.toValue = to
                layer.add(anim, forKey: keyPath)
                addedAnimation = true
            }

            if start.localFrame.origin != end.localFrame.origin {
                let fromPos = NSValue(point: start.localFrame.origin)
                let toPos = NSValue(point: end.localFrame.origin)
                addSpring(shadowLayer, keyPath: "position", from: fromPos, to: toPos)
                addSpring(maskLayer, keyPath: "position", from: fromPos, to: toPos)
                addSpring(borderLayer, keyPath: "position", from: fromPos, to: toPos)
                addSpring(contentScaleView.layer, keyPath: "transform.translation.x",
                          from: start.localFrame.minX, to: end.localFrame.minX)
                addSpring(contentScaleView.layer, keyPath: "transform.translation.y",
                          from: start.localFrame.minY, to: end.localFrame.minY)
            }
            if start.localFrame.size != end.localFrame.size {
                let fromSize = NSValue(size: start.localFrame.size)
                let toSize = NSValue(size: end.localFrame.size)
                addSpring(shadowLayer, keyPath: "bounds.size", from: fromSize, to: toSize)
                addSpring(maskLayer, keyPath: "bounds.size", from: fromSize, to: toSize)
                addSpring(borderLayer, keyPath: "bounds.size", from: fromSize, to: toSize)
            }
            if abs(start.cornerRadius - end.cornerRadius) > 0.001 {
                addSpring(shadowLayer, keyPath: "cornerRadius", from: start.cornerRadius, to: end.cornerRadius)
                addSpring(maskLayer, keyPath: "cornerRadius", from: start.cornerRadius, to: end.cornerRadius)
                addSpring(borderLayer, keyPath: "cornerRadius", from: start.cornerRadius, to: end.cornerRadius)
            }
            if abs(start.scale - end.scale) > 0.0001 {
                addSpring(contentScaleView.layer, keyPath: "transform.scale.x", from: start.scale, to: end.scale)
                addSpring(contentScaleView.layer, keyPath: "transform.scale.y", from: start.scale, to: end.scale)
            }
            if abs(start.shadowOpacity - end.shadowOpacity) > 0.0001 {
                addSpring(shadowLayer, keyPath: "shadowOpacity", from: start.shadowOpacity, to: end.shadowOpacity)
            }
            if abs(start.shadowRadius - end.shadowRadius) > 0.001 {
                addSpring(shadowLayer, keyPath: "shadowRadius", from: start.shadowRadius, to: end.shadowRadius)
            }
            if abs(start.shadowOffsetY - end.shadowOffsetY) > 0.001 {
                addSpring(shadowLayer, keyPath: "shadowOffset",
                          from: NSValue(size: CGSize(width: 0, height: -start.shadowOffsetY)),
                          to: NSValue(size: CGSize(width: 0, height: -end.shadowOffsetY)))
            }

            if abs(startFraction - endFraction) > 0.0001 {
                let steps = 32
                var keyTimes: [NSNumber] = []
                var bgValues: [CGColor] = []
                var borderOpacities: [Float] = []
                var contentOpacities: [Float] = []
                keyTimes.reserveCapacity(steps + 1)
                bgValues.reserveCapacity(steps + 1)
                borderOpacities.reserveCapacity(steps + 1)
                contentOpacities.reserveCapacity(steps + 1)

                effectiveAppearance.performAsCurrentDrawingAppearance {
                    let baseBg = NSColor.entryCardBackground
                    for i in 0...steps {
                        let u = Double(i) / Double(steps)
                        let p = i == steps ? 1.0 : spring.progress(at: u * totalDuration)
                        let f = startFraction + (endFraction - startFraction) * p
                        let (surf, cont) = LayerState.fades(f, inPlace: presentation.fadesInPlace)
                        keyTimes.append(NSNumber(value: u))
                        bgValues.append(baseBg.withAlphaComponent(surf).cgColor)
                        borderOpacities.append(Float(surf))
                        contentOpacities.append(Float(cont))
                    }
                }

                if abs(start.surface - end.surface) > 0.001 || startFraction < 0.25 || endFraction < 0.25 {
                    let bgAnim = CAKeyframeAnimation(keyPath: "backgroundColor")
                    bgAnim.values = bgValues
                    bgAnim.keyTimes = keyTimes
                    bgAnim.duration = totalDuration
                    shadowLayer.add(bgAnim, forKey: "backgroundColor")
                    addedAnimation = true

                    let borderAnim = CAKeyframeAnimation(keyPath: "opacity")
                    borderAnim.values = borderOpacities
                    borderAnim.keyTimes = keyTimes
                    borderAnim.duration = totalDuration
                    borderLayer.add(borderAnim, forKey: "opacity")
                }

                if abs(start.contentOpacity - end.contentOpacity) > 0.001 || startFraction < 0.45 || endFraction < 0.45 {
                    let contentAnim = CAKeyframeAnimation(keyPath: "opacity")
                    contentAnim.values = contentOpacities
                    contentAnim.keyTimes = keyTimes
                    contentAnim.duration = totalDuration
                    contentScaleView.layer?.add(contentAnim, forKey: "opacity")
                    addedAnimation = true
                }
            }

            CATransaction.commit()
            lastAppliedState = end
            if !addedAnimation {
                isAnimating = false
                if endFraction >= 1, !presentation.isDismissing {
                    let popupID = presentation.popupID
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.animationGeneration == generation else { return }
                        self.onOpenFinished?(popupID)
                    }
                }
            }
        }
    }
}


