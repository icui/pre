import EditorCore
import SwiftUI

// The title bar controls both apps show. The Mac draws them flat in its own title bar; the iPad puts
// them in the navigation bar, which supplies the glass, size and spacing.

public extension Font {
    /// Title bar text: `macSize` points on the Mac, the navigation bar's text size on iPad.
    static func titlebarText(_ macSize: CGFloat = 12) -> Font {
        #if os(macOS)
        .system(size: macSize, weight: .medium)
        #else
        .subheadline.weight(.medium)
        #endif
    }

    /// A title bar symbol: `macSize` points on the Mac, the navigation bar's own size on iPad.
    static func titlebarSymbol(_ macSize: CGFloat, weight: Font.Weight = .regular) -> Font {
        #if os(macOS)
        .system(size: macSize, weight: weight)
        #else
        .body
        #endif
    }
}

public extension View {
    /// The Mac's flat title bar button. The iPad keeps the navigation bar's own button.
    @ViewBuilder func titlebarButton(isSelected: Bool = false, hasText: Bool = false, elevates: Bool = false) -> some View {
        #if os(macOS)
        let styled = buttonStyle(FlatToolbarButtonStyle(isSelected: isSelected, flexibleWidth: hasText, elevatesWhenPressed: elevates))
        if hasText { styled.fixedSize() } else { styled }
        #else
        self
        #endif
    }

    /// `titlebarButton` for a `Menu`.
    @ViewBuilder func titlebarMenu(hasText: Bool = false) -> some View {
        #if os(macOS)
        menuStyle(.button)
            .menuIndicator(.hidden)
            .titlebarButton(hasText: hasText, elevates: true)
            .fixedSize()
        #else
        self
        #endif
    }
}

/// `@State` is unavailable with the Command Line Tools (see the native-editor skill).
public final class TitlebarPopoverState: ObservableObject {
    @Published public var isOpen = false

    public init() {}
}

// MARK: - Branch & Worktree

/// The checkmark shown for a moment after a merge finishes.
@MainActor private final class MergeCheckmark: ObservableObject {
    @Published private(set) var isShown = false
    private var hiding: Task<Void, Never>?

    func phaseChanged(from old: BranchMerge.Phase?, to new: BranchMerge.Phase?) {
        hiding?.cancel()
        guard old == .running, case .finished = new else { return isShown = false }
        isShown = true
        hiding = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { self?.isShown = false }
        }
    }
}

public struct TitlebarBaseUpdateControl<Model: GitChangesModel>: View {
    @ObservedObject var model: Model
    let showsTitle: Bool

    public init(model: Model, showsTitle: Bool = true) {
        self.model = model
        self.showsTitle = showsTitle
    }

    public var body: some View {
        if let base = model.pendingBaseUpdate, let title = model.pendingBaseUpdateTitle {
            Button { model.mergeBranch(base) } label: {
                HStack(spacing: 4) {
                    Image(systemName: TitlebarItem.updateFromBase.symbolName)
                        .font(.titlebarSymbol(14))
                    if showsTitle {
                        Text(title)
                            .font(.titlebarText())
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: 180, alignment: .leading)
                    }
                }
            }
            .titlebarButton(hasText: showsTitle)
            .disabled(!model.canMergeCurrentBranch)
            .accessibilityLabel(title)
            .help(title)
        }
    }
}

public struct TitlebarBranchControl: View {
    /// Opening and managing worktrees, on the Mac only.
    public struct Worktrees {
        let open: (GitWorktree) -> Void
        let manage: () -> Void

        public init(open: @escaping (GitWorktree) -> Void, manage: @escaping () -> Void) {
            self.open = open
            self.manage = manage
        }
    }

    let repo: GitWorkspace
    /// The branch being checked out, shown with a spinner until the window has read it.
    let switchingTo: String?
    /// The window's merge, shown with a spinner while it runs and a checkmark when it finishes.
    let merge: BranchMerge?
    let showsName: Bool
    let worktrees: Worktrees?
    let switchBranch: (String) -> Void
    let newBranch: () -> Void
    let newWorkspace: () -> Void
    let canMerge: Bool
    let configuredDefaultBranch: String?
    let mergeHostStatus: GitMergeHostStatus?
    let updateFrom: (_ base: String) -> Void
    let syncAndMerge: (_ base: String) -> Void
    let mergeInto: (_ target: String) -> Void
    let openChanges: () -> Void
    @StateObject private var checkmark = MergeCheckmark()

    public init(repo: GitWorkspace, switchingTo: String? = nil, merge: BranchMerge?, showsName: Bool = true, worktrees: Worktrees? = nil,
                switchBranch: @escaping (String) -> Void, newBranch: @escaping () -> Void, newWorkspace: @escaping () -> Void, canMerge: Bool, configuredDefaultBranch: String?, mergeHostStatus: GitMergeHostStatus?,
                updateFrom: @escaping (_ base: String) -> Void, syncAndMerge: @escaping (_ base: String) -> Void,
                mergeInto: @escaping (_ target: String) -> Void, openChanges: @escaping () -> Void) {
        self.repo = repo
        self.switchingTo = switchingTo
        self.merge = merge
        self.showsName = showsName
        self.worktrees = worktrees
        self.switchBranch = switchBranch
        self.newBranch = newBranch
        self.newWorkspace = newWorkspace
        self.canMerge = canMerge
        self.configuredDefaultBranch = configuredDefaultBranch
        self.mergeHostStatus = mergeHostStatus
        self.updateFrom = updateFrom
        self.syncAndMerge = syncAndMerge
        self.mergeInto = mergeInto
        self.openChanges = openChanges
    }

    private var name: String { switchingTo ?? Self.name(repo) }

    /// The branch, or the short hash of a detached HEAD.
    public static func name(_ repo: GitWorkspace) -> String {
        guard repo.status.branch == "(detached)" else { return repo.status.branch }
        let short = String(repo.status.oid.prefix(7))
        return short.isEmpty ? "detached" : "detached · \(short)"
    }

    /// What the button is busy with, if anything.
    private var progress: String? {
        if let merge, merge.phase == .running {
            if merge.staysOnSource { return "Syncing “\(merge.target)” and merging…" }
            if switchingTo == nil, merge.source == repo.baseBranch(configuredDefault: configuredDefaultBranch) {
                return "Updating from “\(merge.source)”…"
            }
            return "Merging “\(merge.source)” into “\(merge.target)”…"
        }
        return switchingTo.map { "Switching to \($0)…" }
    }

    public var body: some View {
        let isLinkedWorktree = repo.mainCheckout != nil
        let progress = progress
        Menu {
            if let worktrees, let mainCheckout = repo.mainCheckout {
                let name = mainCheckout.branch ?? URL(fileURLWithPath: mainCheckout.path).lastPathComponent
                Button("Open Main Checkout (\(name))") { worktrees.open(mainCheckout) }
                Divider()
            }
            if !repo.branches.isEmpty {
                Section("Branches") {
                    ForEach(repo.branches, id: \.self) { name in
                        Toggle(name, isOn: Binding(get: { name == switchingTo ?? repo.status.branch }, set: { _ in switchBranch(name) }))
                    }
                }
                .disabled(progress != nil)
            }
            Button("New Branch…", action: newBranch)
                .disabled(progress != nil)
            Button("New Workspace…", action: newWorkspace)
                .disabled(progress != nil)
            BranchMergeItems(repo: repo, configuredDefaultBranch: configuredDefaultBranch, mergeHostStatus: mergeHostStatus,
                             update: updateFrom, sync: syncAndMerge, merge: mergeInto)
                .disabled(!canMerge)
            Divider()
            Button("Open Changes", action: openChanges)
            if let worktrees {
                if repo.worktrees.count > 1 {
                    Menu("Worktrees") {
                        ForEach(repo.worktrees) { worktree in
                            let folder = URL(fileURLWithPath: worktree.path).lastPathComponent
                            Toggle(worktree.branch.map { "\($0) · \(folder)" } ?? folder, isOn: Binding(
                                get: { worktree.id == repo.currentWorktree?.id },
                                set: { _ in worktrees.open(worktree) }
                            ))
                        }
                        Divider()
                        Button("Manage Worktrees…", action: worktrees.manage)
                    }
                } else {
                    Button("Worktrees…", action: worktrees.manage)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: isLinkedWorktree ? "square.stack.3d.up" : "arrow.triangle.branch")
                    .font(.titlebarSymbol(11, weight: .medium))
                    .opacity(progress == nil && !checkmark.isShown ? 1 : 0)
                    .overlay {
                        if progress != nil {
                            ProgressView().controlSize(.mini).allowsHitTesting(false)
                        } else if checkmark.isShown {
                            Image(systemName: "checkmark").font(.titlebarSymbol(11, weight: .medium))
                        }
                    }
                if showsName {
                    Text(name)
                        .font(.titlebarText())
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 140, alignment: .leading)
                }
            }
        }
        .titlebarMenu(hasText: true)
        .help(progress ?? (isLinkedWorktree ? "Worktree branch: \(name). Click to switch branch or worktree."
              : worktrees != nil ? "Current branch: \(name). Click to switch branch or worktree." : "Current branch: \(name)"))
        .accessibilityLabel(progress.map { "Branch \(name), \($0)" } ?? "Branch \(name)")
        .accessibilityIdentifier("PreTitlebarBranchButton")
        .onChange(of: merge?.phase) { old, new in checkmark.phaseChanged(from: old, to: new) }
    }
}

// MARK: - Changes

/// Opens the workspace's Changes entry. Shows the count when there are uncommitted changes.
public struct TitlebarChangesControl: View {
    let count: Int
    let open: () -> Void

    public init(count: Int, open: @escaping () -> Void) {
        self.count = count
        self.open = open
    }

    public var body: some View {
        Button(action: open) {
            HStack(spacing: 4) {
                Image(systemName: SmartEntry.Kind.changes.symbolName)
                    .font(.titlebarSymbol(13))
                if count > 0 {
                    Text("\(count)")
                        .font(.titlebarText(11.5))
                        .monospacedDigit()
                }
            }
        }
        .titlebarButton(hasText: count > 0)
        .help(count > 0 ? "Open Changes (\(count) \(count == 1 ? "change" : "changes"))" : "Open Changes")
        .accessibilityLabel(count > 0 ? "Changes: \(count)" : "Changes")
        .accessibilityIdentifier("PreTitlebarChangesButton")
    }
}

// MARK: - Live Activity

/// Chats and tasks that run or need the person. Hidden when there are none; opens the only one,
/// or lists them when there are several or the only one is already in front.
public struct TitlebarActivityControl: View {
    let items: [WindowActivityItem]
    let activeEntry: SmartEntry.ID?
    let showsTitle: Bool
    let open: (WindowActivityItem) -> Void
    @StateObject private var popover = TitlebarPopoverState()

    public init(items: [WindowActivityItem], activeEntry: SmartEntry.ID?, showsTitle: Bool = true,
                open: @escaping (WindowActivityItem) -> Void) {
        self.items = items
        self.activeEntry = activeEntry
        self.showsTitle = showsTitle
        self.open = open
    }

    public var body: some View {
        if let primary = items.first {
            let title = Self.title(items)
            Button {
                if items.count == 1, primary.id != activeEntry { open(primary) } else { popover.isOpen.toggle() }
            } label: {
                HStack(spacing: 5) {
                    statusGlyph(for: primary.kind)
                    if showsTitle {
                        Text(title)
                            .font(.titlebarText(11.5))
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                }
            }
            .titlebarButton(hasText: true, elevates: true)
            .help(items.count == 1 ? "\(primary.title) — \(primary.subtitle)" : "\(items.count) active items")
            .accessibilityLabel("Live Activity: \(title)")
            .accessibilityIdentifier("PreTitlebarActivityButton")
            .popover(isPresented: $popover.isOpen, arrowEdge: Self.popoverEdge) {
                list.presentationCompactAdaptation(.popover)
            }
        }
    }

    /// Opens below the bar; the two systems name opposite edges.
    #if os(macOS)
    private static let popoverEdge = Edge.bottom
    #else
    private static let popoverEdge = Edge.top
    #endif

    private var list: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(items) { item in
                Button {
                    popover.isOpen = false
                    open(item)
                } label: {
                    HStack(spacing: 8) {
                        statusGlyph(for: item.kind)
                            .frame(width: 14)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.title)
                                .font(.callout.weight(.medium))
                                .lineLimit(1)
                            Text(item.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
        .frame(minWidth: 220, maxWidth: 300)
    }

    @ViewBuilder
    private func statusGlyph(for kind: WindowActivityItem.Kind) -> some View {
        switch kind {
        case .needsYou:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.titlebarText(11.5))
                .foregroundStyle(.orange)
        case .runningChat, .runningTask:
            ProgressView()
                .controlSize(.mini)
                // On iPad it is a UIKit view that would take the button's taps.
                .allowsHitTesting(false)
        case .background:
            Image(systemName: "clock")
                .font(.titlebarText(11.5))
                .foregroundStyle(.secondary)
        case .review:
            Image(systemName: "checkmark.circle.fill")
                .font(.titlebarText(11.5))
                .foregroundStyle(Color.accentColor)
        }
    }

    /// Such as "Needs You" or "3 Running", for the most urgent kind.
    public static func title(_ items: [WindowActivityItem]) -> String {
        let total = items.count
        return switch items.first?.kind {
        case .needsYou: total > 1 ? "Needs You · \(total)" : "Needs You"
        case .runningChat, .runningTask: total > 1 ? "\(total) Running" : "Running"
        case .background: total > 1 ? "Background · \(total)" : "Background"
        case .review: total > 1 ? "\(total) to Review" : "Review"
        case nil: ""
        }
    }
}

// MARK: - Problems

/// Error and warning counts. Hidden when there are no problems.
public struct TitlebarProblemsControl: View {
    let errors: Int
    let warnings: Int
    let total: Int
    let show: () -> Void

    public init(errors: Int, warnings: Int, total: Int, show: @escaping () -> Void) {
        self.errors = errors
        self.warnings = warnings
        self.total = total
        self.show = show
    }

    public var body: some View {
        if total > 0 {
            Button(action: show) {
                HStack(spacing: 5) {
                    if errors > 0 { count(errors, "xmark.circle.fill", .red) }
                    if warnings > 0 { count(warnings, "exclamationmark.triangle.fill", .orange) }
                    if errors == 0 && warnings == 0 { count(total, "exclamationmark.circle", nil) }
                }
            }
            .titlebarButton(hasText: true)
            .help("Show Problems (\(total))")
            .accessibilityLabel("Problems: \(total)")
            .accessibilityIdentifier("PreTitlebarProblemsButton")
        }
    }

    private func count(_ number: Int, _ symbol: String, _ color: Color?) -> some View {
        HStack(spacing: 2) {
            if let color {
                Image(systemName: symbol).font(.titlebarText(11)).foregroundStyle(color)
            } else {
                Image(systemName: symbol).font(.titlebarText(11))
            }
            Text("\(number)")
                .font(.titlebarText(11.5).monospacedDigit())
        }
    }
}

// MARK: - Run Task

/// Runs or stops the selected task, with a menu to select another; offers to configure one when there are none.
public struct TitlebarRunTaskControl: View {
    let tasks: [TaskDefinition]
    let selected: TaskDefinition?
    let running: [TaskRun]
    let runTitle: (TaskDefinition) -> String
    let run: (TaskDefinition) -> Void
    let stop: (TaskRun) -> Void
    let select: (TaskDefinition) -> Void
    let configure: () -> Void
    @StateObject private var hover = TitlebarSplitButtonState()

    public init(tasks: [TaskDefinition], selected: TaskDefinition?, running: [TaskRun],
                runTitle: @escaping (TaskDefinition) -> String, run: @escaping (TaskDefinition) -> Void,
                stop: @escaping (TaskRun) -> Void, select: @escaping (TaskDefinition) -> Void, configure: @escaping () -> Void) {
        self.tasks = tasks
        self.selected = selected
        self.running = running
        self.runTitle = runTitle
        self.run = run
        self.stop = stop
        self.select = select
        self.configure = configure
    }

    public var body: some View {
        if let task = selected {
            let active = running.first { $0.task.label == task.label } ?? running.first
            let title = active.map { "Stop \($0.task.label)" } ?? runTitle(task)
            HStack(spacing: 0) {
                Button {
                    if let active { stop(active) } else { run(task) }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: active != nil ? "stop.fill" : "play.fill")
                            .font(.titlebarSymbol(10.5))
                        Text(active?.task.label ?? task.label)
                            .font(.titlebarText())
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: 110, alignment: .leading)
                    }
                }
                .titlebarSegment(leading: 8, trailing: 7, hovered: $hover.isPrimaryHovered, pressed: $hover.isPrimaryPressed)
                #if os(macOS)
                .overlay(alignment: .trailing) {
                    Rectangle()
                        .fill(PaneColors.separator.opacity(hover.isActive ? 0.85 : 0.55))
                        .frame(width: 1, height: 14)
                        .allowsHitTesting(false)
                }
                #endif
                .help(title)
                .accessibilityLabel(title)
                .accessibilityIdentifier("PreTitlebarRunTaskButton")

                Menu {
                    choices(tasks.filter { $0.source != .detected }, current: task)
                    let detected = tasks.filter { $0.source == .detected }
                    if !detected.isEmpty {
                        Section("Detected") { choices(detected, current: task) }
                    }
                    Divider()
                    Button("Configure Tasks…", action: configure)
                } label: {
                    Image(systemName: "chevron.down")
                        #if os(macOS)
                        .font(.system(size: 8.5, weight: .semibold))
                        #else
                        .font(.caption.weight(.semibold))
                        .frame(minWidth: 32, minHeight: 32)
                        .contentShape(.rect)
                        #endif
                }
                #if os(macOS)
                .menuStyle(.button)
                .menuIndicator(.hidden)
                #endif
                .titlebarSegment(width: 20, hovered: $hover.isMenuHovered, pressed: $hover.isMenuPressed)
                .help("Select Task")
                .accessibilityLabel("Select Task")
                .accessibilityIdentifier("PreTitlebarSelectTaskButton")
            }
            #if os(macOS)
            .background { if hover.isActive { Rectangle().fill(.fill.quaternary) } }
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            #endif
        } else {
            Button(action: configure) {
                HStack(spacing: 4) {
                    Image(systemName: "play.fill")
                        .font(.titlebarSymbol(10.5))
                    Text("Configure Task")
                        .font(.titlebarText())
                        .lineLimit(1)
                }
            }
            .titlebarButton(hasText: true)
            .help("Configure Tasks…")
            .accessibilityLabel("Configure Tasks")
            .accessibilityIdentifier("PreTitlebarRunTaskButton")
        }
    }

    private func choices(_ tasks: [TaskDefinition], current: TaskDefinition) -> some View {
        ForEach(tasks, id: \.label) { item in
            Toggle(item.label, isOn: Binding(get: { item.label == current.label }, set: { _ in select(item) }))
        }
    }
}

@MainActor
private final class TitlebarSplitButtonState: ObservableObject {
    @Published var isPrimaryHovered = false
    @Published var isMenuHovered = false
    @Published var isPrimaryPressed = false
    @Published var isMenuPressed = false

    var isActive: Bool { isPrimaryHovered || isMenuHovered || isPrimaryPressed || isMenuPressed }
}

private extension View {
    @ViewBuilder func titlebarSegment(leading: CGFloat = 0, trailing: CGFloat = 0, width: CGFloat? = nil,
                                      hovered: Binding<Bool>, pressed: Binding<Bool>) -> some View {
        #if os(macOS)
        buttonStyle(SplitToolbarSegmentButtonStyle(leadingPadding: leading, trailingPadding: trailing, fixedWidth: width,
                                                   isGroupHovered: hovered, isGroupPressed: pressed))
            .fixedSize()
        #else
        self
        #endif
    }
}

#if os(macOS)
/// Segment button style for a unified split control in the title bar: fills its half cleanly
/// inside the parent's clipped rounded rectangle while reporting hover/press to the group.
private struct SplitToolbarSegmentButtonStyle: ButtonStyle {
    let leadingPadding: CGFloat
    let trailingPadding: CGFloat
    let fixedWidth: CGFloat?
    @Binding var isGroupHovered: Bool
    @Binding var isGroupPressed: Bool

    func makeBody(configuration: Configuration) -> some View {
        Segment(style: self, configuration: configuration)
    }

    private struct Segment: View {
        let style: SplitToolbarSegmentButtonStyle
        let configuration: ButtonStyleConfiguration
        @Environment(\.isEnabled) private var isEnabled
        @StateObject private var hover = HoverState()

        var body: some View {
            let isPressed = isEnabled && configuration.isPressed
            let isHovered = isEnabled && hover.isHovering
            configuration.label
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(!isEnabled ? ToolbarColors.disabled
                                 : (isPressed || isHovered) ? ToolbarColors.label : ToolbarColors.secondary)
                .padding(.leading, style.leadingPadding)
                .padding(.trailing, style.trailingPadding)
                .frame(width: style.fixedWidth, height: 28)
                .background {
                    if isPressed {
                        Rectangle().fill(.fill)
                    } else if isHovered {
                        Rectangle().fill(.fill.tertiary)
                    }
                }
                .contentShape(.rect)
                .onHover { hovering in
                    hover.isHovering = hovering
                    style.isGroupHovered = hovering
                }
                .onChange(of: configuration.isPressed) { _, pressed in
                    style.isGroupPressed = pressed
                }
        }
    }
}
#endif

// MARK: - Actions and layout

/// New Chat, New Terminal, Split Right, Split Below or New Popup.
public struct TitlebarActionButton: View {
    let item: TitlebarItem
    let action: () -> Void

    public init(_ item: TitlebarItem, action: @escaping () -> Void) {
        self.item = item
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: symbol.name)
                .font(.titlebarSymbol(symbol.macSize))
        }
        .titlebarButton()
        .help(help)
        .accessibilityLabel(item.title)
        .accessibilityIdentifier("PreTitlebar-\(item.rawValue)")
    }

    private var symbol: (name: String, macSize: CGFloat) {
        switch item {
        case .newChat: ("bubble.left.and.text.bubble.right", 13.5)
        case .newTerminal: ("terminal", 13.5)
        case .splitRight: ("rectangle.split.2x1", 15)
        case .splitBelow: ("rectangle.split.1x2", 15)
        case .newPopup: (SmartEntry.Kind.popupLauncher.symbolName, 15)
        default: ("questionmark", 13.5)
        }
    }

    private var help: String {
        switch item {
        case .splitRight: "Split Right (⌘D)"
        case .splitBelow: "Split Below (⇧⌘D)"
        default: item.title
        }
    }
}

/// The Layout menu's choices.
public struct TitlebarLayoutMenuItems: View {
    public struct Actions {
        let splitRight: () -> Void
        let splitBelow: () -> Void
        let resetSizes: () -> Void
        let closeSplit: () -> Void
        let closeOthers: () -> Void

        public init(splitRight: @escaping () -> Void, splitBelow: @escaping () -> Void, resetSizes: @escaping () -> Void,
                    closeSplit: @escaping () -> Void, closeOthers: @escaping () -> Void) {
            self.splitRight = splitRight
            self.splitBelow = splitBelow
            self.resetSizes = resetSizes
            self.closeSplit = closeSplit
            self.closeOthers = closeOthers
        }
    }

    let layout: MainAreaLayout
    let actions: Actions

    public init(layout: MainAreaLayout, actions: Actions) {
        self.layout = layout
        self.actions = actions
    }

    public var body: some View {
        let canClose = layout.focusedPane != nil && layout.slots.count > 1
        Button("Split Right", action: actions.splitRight)
        Button("Split Below", action: actions.splitBelow)
        Divider()
        Button("Reset Split Sizes", action: actions.resetSizes)
        Button("Close Split", action: actions.closeSplit)
            .disabled(!canClose)
        Button("Close Other Panes", action: actions.closeOthers)
            .disabled(!canClose)
    }
}

public struct TitlebarLayoutMenuControl: View {
    let layout: MainAreaLayout
    let actions: TitlebarLayoutMenuItems.Actions

    public init(layout: MainAreaLayout, actions: TitlebarLayoutMenuItems.Actions) {
        self.layout = layout
        self.actions = actions
    }

    public var body: some View {
        Menu {
            TitlebarLayoutMenuItems(layout: layout, actions: actions)
        } label: {
            Image(systemName: "rectangle.split.2x2")
                .font(.titlebarSymbol(14))
        }
        .titlebarMenu()
        .help("Layout Options")
        .accessibilityLabel("Layout Options")
        .accessibilityIdentifier("PreTitlebarLayoutMenuButton")
    }
}
