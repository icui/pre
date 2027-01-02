import EditorCore
import SwiftUI

public extension View {
    /// Icon-only flat buttons at the size every pane header uses. Leave it off inside a `Menu`,
    /// where the same controls show their titles.
    func paneHeaderButtons() -> some View {
        labelStyle(.iconOnly)
            .buttonStyle(FlatToolbarButtonStyle())
            .font(PopupMetrics.headerControlFont)
    }
}

/// A pane header action. `paneHeaderButtons()` gives it its look.
public struct PaneHeaderButton: View {
    let title: String
    let systemImage: String
    let help: String
    let action: () -> Void

    public init(_ title: String, systemImage: String, help: String? = nil, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.help = help ?? title
        self.action = action
    }

    public var body: some View {
        Button(title, systemImage: systemImage, action: action)
            .help(help)
            .accessibilityLabel(title)
    }
}

/// Minimize or expand, then Close, at the trailing end of a pane or popup header.
public struct PaneHeaderCardControls: View {
    let isPopup: Bool
    let closesOnEscape: Bool
    let shows: (PaneHeaderItem) -> Bool
    let minimize: (() -> Void)?
    let expand: (() -> Void)?
    let close: () -> Void

    /// `closesOnEscape` is false while something in the popup, such as a terminal, takes Esc itself.
    public init(isPopup: Bool, closesOnEscape: Bool = true, shows: @escaping (PaneHeaderItem) -> Bool, minimize: (() -> Void)?,
                expand: (() -> Void)?, close: @escaping () -> Void) {
        self.isPopup = isPopup
        self.closesOnEscape = closesOnEscape
        self.shows = shows
        self.minimize = minimize
        self.expand = expand
        self.close = close
    }

    public var body: some View {
        if let minimize, shows(.minimize) {
            PaneHeaderButton(PaneHeaderItem.minimize.title, systemImage: "minus", action: minimize)
        }
        if let expand, shows(.expand) {
            PaneHeaderButton(PaneHeaderItem.expand.title, systemImage: "arrow.up.left.and.arrow.down.right", action: expand)
        }
        PaneHeaderButton(isPopup ? "Close Popup" : "Close Pane", systemImage: "xmark", action: close)
            .keyboardShortcut(isPopup && closesOnEscape ? .cancelAction : nil)
    }
}

/// New File and New Folder in an explorer's header.
public struct ExplorerHeaderControls: View {
    let items: [PaneHeaderItem]
    let explorer: FileExplorerModel?
    let newFile: () -> Void
    let newFolder: () -> Void

    /// `items` are the shown header controls in order; others are ignored.
    public init(items: [PaneHeaderItem], explorer: FileExplorerModel?, newFile: @escaping () -> Void, newFolder: @escaping () -> Void) {
        self.items = items
        self.explorer = explorer
        self.newFile = newFile
        self.newFolder = newFolder
    }

    public var body: some View {
        ForEach(items, id: \.self) { item in
            switch item {
            case .explorerView: if let explorer { ExplorerModePicker(explorer: explorer) }
            case .newFile: PaneHeaderButton("New File", systemImage: "doc.badge.plus", help: "New File…", action: newFile)
            case .newFolder: PaneHeaderButton("New Folder", systemImage: "folder.badge.plus", help: "New Folder…", action: newFolder)
            default: EmptyView()
            }
        }
    }
}

/// Run, Stop or Rerun, Problems and Edit in a task's header.
public struct TaskHeaderControls: View {
    let run: TaskRun?
    let runTitle: String
    let editTitle: String
    let canRerun: Bool
    let items: [PaneHeaderItem]
    let start: (() -> Void)?
    let stop: () -> Void
    let rerun: () -> Void
    let showProblems: () -> Void
    let edit: (() -> Void)?

    /// `items` are the shown header controls in order; others are ignored.
    /// `start` is nil when there is nothing to run, and `edit` when the task can't be edited.
    public init(run: TaskRun?, runTitle: String, editTitle: String, canRerun: Bool = true,
                items: [PaneHeaderItem], start: (() -> Void)?, stop: @escaping () -> Void,
                rerun: @escaping () -> Void, showProblems: @escaping () -> Void, edit: (() -> Void)?) {
        self.run = run
        self.runTitle = runTitle
        self.editTitle = editTitle
        self.canRerun = canRerun
        self.items = items
        self.start = start
        self.stop = stop
        self.rerun = rerun
        self.showProblems = showProblems
        self.edit = edit
    }

    public var body: some View {
        ForEach(items, id: \.self) { item in
            switch item {
            case .taskRun: runButton
            case .taskProblems:
                if let run, run.problemCount > 0 {
                    PaneHeaderButton("Show Problems", systemImage: "exclamationmark.triangle",
                                     help: "Show Problems (\(run.problemCount))", action: showProblems)
                }
            case .taskEdit:
                if let edit {
                    PaneHeaderButton(editTitle, systemImage: "slider.horizontal.3", action: edit)
                        .accessibilityIdentifier("PreTaskEditButton")
                }
            default: EmptyView()
            }
        }
    }

    @ViewBuilder private var runButton: some View {
        if let run {
            if run.isRunning {
                PaneHeaderButton("Stop Task", systemImage: "stop.fill", action: stop)
                    .accessibilityIdentifier("PreTaskStopButton")
            } else {
                PaneHeaderButton(run.place.title("Rerun Task"), systemImage: "arrow.clockwise", action: rerun)
                    .disabled(!canRerun)
                    .accessibilityIdentifier("PreTaskRerunButton")
            }
        } else if let start {
            PaneHeaderButton(runTitle, systemImage: "play.fill", action: start)
                .accessibilityIdentifier("PreTaskRunButton")
        }
    }
}

public extension FileViewMode {
    var symbol: String {
        switch self {
        case .file, .hostFile: "doc.text"
        case .preview, .hostPreview: "eye"
        case .hostChanges: "plusminus"
        case .conflicts: "arrow.triangle.merge"
        case .unstaged: "square.dashed"
        case .staged: "checkmark.square"
        case .comparison: "rectangle.split.2x1"
        }
    }
}

/// An Xcode-style mode chooser: a light capsule with a hairline edge and a faint shadow,
/// holding plain symbols, with the selected one sitting on a flat gray capsule. Comparison is
/// set apart by a thin separator, like Xcode's trailing editor-option button.
public struct FileModePicker: View {
    let modes: [FileViewMode]
    @Binding var selection: FileViewMode
    let hostName: String?
    let showsHost: Binding<Bool>?

    /// With `showsHost`, the capsule ends in Local and Remote, set apart by a separator.
    public init(modes: [FileViewMode], selection: Binding<FileViewMode>, hostName: String? = nil, showsHost: Binding<Bool>? = nil) {
        self.modes = modes
        _selection = selection
        self.hostName = hostName
        self.showsHost = showsHost
    }

    public var body: some View {
        CardHeaderCapsule(accessibilityLabel: "File view") {
            ForEach(modes, id: \.self) { mode in
                if mode == .comparison { separator }
                segment(title: mode == .comparison ? "Compare with Last Commit" : mode.rawValue, symbol: mode.symbol,
                        isSelected: mode == selection) { selection = mode }
            }
            if let showsHost {
                separator
                segment(title: "Local", symbol: "laptopcomputer", isSelected: !showsHost.wrappedValue) { showsHost.wrappedValue = false }
                segment(title: hostName.map { "Remote (\($0))" } ?? "Remote", symbol: "server.rack",
                        isSelected: showsHost.wrappedValue) { showsHost.wrappedValue = true }
            }
        }
    }

    private var separator: some View {
        Rectangle().fill(PaneColors.separator).frame(width: 1, height: 16).padding(.horizontal, 2)
    }

    private func segment(title: String, symbol: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .regular))
                .frame(width: 34, height: 24)
        }
        .buttonStyle(FlatToolbarButtonStyle(isSelected: isSelected, isSegment: true))
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The arrow at a pane's edge during a two-finger Back or Forward swipe. `travel` is positive for Back.
public struct PaneHistoryArrow: View {
    let travel: Double

    public init(travel: Double) { self.travel = travel }

    public var body: some View {
        let back = travel > 0
        Image(systemName: back ? "arrow.left" : "arrow.right")
            .font(.system(size: 15, weight: .bold))
            .padding(11)
            .background(.regularMaterial, in: Circle())
            .padding(.horizontal, 10)
            .opacity(min(1, abs(travel) / 64))
            .frame(maxWidth: .infinity, alignment: back ? .leading : .trailing)
            .accessibilityHidden(true)
    }
}
