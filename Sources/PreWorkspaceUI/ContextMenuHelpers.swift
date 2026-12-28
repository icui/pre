import EditorCore
import Foundation
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Shared context-menu titles and symbols so Mac and iPad stay in sync.
public enum ContextMenuLabels {
    /// Sidebar close/hide label matching the Mac's left-swipe equivalent.
    public static func sidebarCloseTitle(for entry: SmartEntry) -> String {
        if entry.kind == .referenceFolder { return "Remove Reference" }
        if entry.kind == .terminal { return "Close Terminal" }
        if entry.kind == .chat && entry.id != SmartEntry.chatLauncherID { return "Close Chat" }
        if entry.kind == .build && !SmartEntry.isConfiguredTaskID(entry.id) { return "Close Build" }
        return entry.isPersistent ? "Hide" : "Close"
    }

    /// Opens Settings › Sidebar at the pinned entries.
    public static let editPinnedEntries = "Edit Pinned Entries…"

    public static func sidebarPinTitle(isPersistent: Bool) -> String {
        isPersistent ? "Unpin from Sidebar" : "Pin in Sidebar"
    }

    public static func sidebarPinSymbol(isPersistent: Bool) -> String {
        isPersistent ? "pin.slash" : "pin"
    }

    public static func emptyPanePinTitle(isPinned: Bool) -> String {
        isPinned ? "Unpin from Empty Pane" : "Pin to Empty Pane"
    }

    public static func enclosingFolderDisplayName(for url: URL) -> String {
        let name = FileManager.default.displayName(atPath: url.path)
        return name.isEmpty ? url.lastPathComponent : name
    }

    public static func enclosingFolderSymbol(for url: URL) -> String {
        url.path == "/" ? "internaldrive" : "folder"
    }

    public static func gitCommandTitle(_ command: GitFileCommand) -> String {
        command == .discard ? "Discard Changes…" : command.title
    }

    public static func gitCommandSymbol(_ command: GitFileCommand) -> String {
        switch command {
        case .stage, .markResolved: "plus.circle"
        case .unstage: "minus.circle"
        case .discard: "arrow.uturn.backward.circle"
        }
    }
}

/// Shared Open-in-Split buttons (`Open to the Right`, `Left`, `Above`, `Below`) using
/// `EditorCommand` titles so both platforms stay identical.
public struct OpenInSplitMenuItems: View {
    public let edges: [MainAreaLayout.Edge]
    public let action: (MainAreaLayout.Edge) -> Void

    public init(edges: [MainAreaLayout.Edge] = [.right, .left, .top, .bottom],
                action: @escaping (MainAreaLayout.Edge) -> Void) {
        self.edges = edges
        self.action = action
    }

    public var body: some View {
        ForEach(edges, id: \.self) { edge in
            let descriptor = Self.command(for: edge).descriptor
            Button(descriptor.title, systemImage: Self.symbol(for: edge)) {
                action(edge)
            }
        }
    }

    private static func command(for edge: MainAreaLayout.Edge) -> EditorCommand {
        switch edge {
        case .right: .openRight
        case .left: .openLeft
        case .top: .openAbove
        case .bottom: .openBelow
        }
    }

    private static func symbol(for edge: MainAreaLayout.Edge) -> String {
        switch edge {
        case .right: "rectangle.righthalf.inset.filled"
        case .left: "rectangle.lefthalf.inset.filled"
        case .top: "rectangle.tophalf.inset.filled"
        case .bottom: "rectangle.bottomhalf.inset.filled"
        }
    }
}

/// Shared Git working-changes row commands (Stage / Mark Resolved, Unstage, Discard Changes…).
public struct GitFileCommandMenuItems: View {
    public let group: String
    public let canTrashUntracked: Bool
    public let onCommand: (GitFileCommand) -> Void

    public init(group: String, canTrashUntracked: Bool, onCommand: @escaping (GitFileCommand) -> Void) {
        self.group = group
        self.canTrashUntracked = canTrashUntracked
        self.onCommand = onCommand
    }

    public var body: some View {
        ForEach(GitFileCommand.available(in: group, canTrashUntracked: canTrashUntracked), id: \.self) { command in
            Button(
                ContextMenuLabels.gitCommandTitle(command),
                systemImage: ContextMenuLabels.gitCommandSymbol(command),
                role: command == .discard ? .destructive : nil
            ) {
                onCommand(command)
            }
        }
    }
}

/// Shared pane/popup header controls (Minimize/Expand, Pin/Unpin, Close Pane/Popup, Close Split).
public struct PaneControlMenuItems: View {
    public let isPopup: Bool
    public let keepPane: (() -> Void)?
    public let minimize: (() -> Void)?
    public let expand: (() -> Void)?
    public let isPinnedInSidebar: Bool?
    public let toggleSidebarPin: (() -> Void)?
    public let isPinnedToEmptyPane: Bool?
    public let toggleEmptyPanePin: (() -> Void)?
    public let close: () -> Void
    public let canCloseSplit: Bool
    public let closeSplit: (() -> Void)?

    public init(
        isPopup: Bool,
        keepPane: (() -> Void)? = nil,
        minimize: (() -> Void)? = nil,
        expand: (() -> Void)? = nil,
        isPinnedInSidebar: Bool? = nil,
        toggleSidebarPin: (() -> Void)? = nil,
        isPinnedToEmptyPane: Bool? = nil,
        toggleEmptyPanePin: (() -> Void)? = nil,
        close: @escaping () -> Void,
        canCloseSplit: Bool = false,
        closeSplit: (() -> Void)? = nil
    ) {
        self.isPopup = isPopup
        self.keepPane = keepPane
        self.minimize = minimize
        self.expand = expand
        self.isPinnedInSidebar = isPinnedInSidebar
        self.toggleSidebarPin = toggleSidebarPin
        self.isPinnedToEmptyPane = isPinnedToEmptyPane
        self.toggleEmptyPanePin = toggleEmptyPanePin
        self.close = close
        self.canCloseSplit = canCloseSplit
        self.closeSplit = closeSplit
    }

    public var body: some View {
        if let keepPane {
            Button("Keep Pane", systemImage: "pin.square", action: keepPane)
        }
        if let minimize {
            Button("Minimize to Sidebar", systemImage: "minus", action: minimize)
        }
        if let expand {
            Button("Expand to Pane", systemImage: "arrow.up.left.and.arrow.down.right", action: expand)
        }
        if let isPinnedInSidebar, let toggleSidebarPin {
            Button(
                ContextMenuLabels.sidebarPinTitle(isPersistent: isPinnedInSidebar),
                systemImage: ContextMenuLabels.sidebarPinSymbol(isPersistent: isPinnedInSidebar),
                action: toggleSidebarPin
            )
        }
        if let isPinnedToEmptyPane, let toggleEmptyPanePin {
            Button(
                ContextMenuLabels.emptyPanePinTitle(isPinned: isPinnedToEmptyPane),
                systemImage: isPinnedToEmptyPane ? "pin.slash" : "pin",
                action: toggleEmptyPanePin
            )
        }
        Button(isPopup ? "Close Popup" : "Close Pane", systemImage: "xmark", action: close)
        if !isPopup, let closeSplit {
            Button(EditorCommand.closeSplit.descriptor.title, systemImage: "xmark.rectangle", action: closeSplit)
                .disabled(!canCloseSplit)
        }
    }
}

/// Shared empty-pane (blank slot) context menu items.
public struct EmptyPaneContextMenuItems<Extra: View>: View {
    public let restoreTitle: String?
    public let onRestore: () -> Void
    public let onSplit: (MainAreaLayout.Edge) -> Void
    public let canResetSplits: Bool
    public let onResetSplits: () -> Void
    public let canRemove: Bool
    public let onRemove: () -> Void
    public let extra: Extra

    public init(
        restoreTitle: String?,
        onRestore: @escaping () -> Void,
        onSplit: @escaping (MainAreaLayout.Edge) -> Void,
        canResetSplits: Bool,
        onResetSplits: @escaping () -> Void,
        canRemove: Bool,
        onRemove: @escaping () -> Void,
        @ViewBuilder extra: () -> Extra
    ) {
        self.restoreTitle = restoreTitle
        self.onRestore = onRestore
        self.onSplit = onSplit
        self.canResetSplits = canResetSplits
        self.onResetSplits = onResetSplits
        self.canRemove = canRemove
        self.onRemove = onRemove
        self.extra = extra()
    }

    public var body: some View {
        if let restoreTitle {
            Button("Restore \(restoreTitle)", systemImage: "arrow.uturn.backward", action: onRestore)
            Divider()
        }
        Button("Split Left", systemImage: "rectangle.lefthalf.inset.filled") { onSplit(.left) }
        Button("Split Right", systemImage: "rectangle.righthalf.inset.filled") { onSplit(.right) }
        Button("Split Above", systemImage: "rectangle.tophalf.inset.filled") { onSplit(.top) }
        Button("Split Below", systemImage: "rectangle.bottomhalf.inset.filled") { onSplit(.bottom) }
        Divider()
        Button("Reset Split Sizes", systemImage: "equal.square", action: onResetSplits)
            .disabled(!canResetSplits)
        extra
        if canRemove {
            Divider()
            Button("Remove Empty Pane", systemImage: "xmark.rectangle", role: .destructive, action: onRemove)
        }
    }
}

// MARK: - Compact In-Place Context Menus (iPadOS)

/// Data-driven context menu items used on iPadOS so touch-and-hold and secondary-click
/// present the exact same compact floating `UIMenu` anchored at the press/click point,
/// without lifting or moving the underlying UI element.
public enum ContextMenuItem {
    public enum Role {
        case standard
        case destructive
    }

    case button(
        title: String,
        systemImage: String?,
        role: Role,
        disabled: Bool,
        action: @MainActor () -> Void
    )
    case submenu(
        title: String,
        systemImage: String?,
        items: [ContextMenuItem]
    )
    /// Shows a checkmark while `isOn`.
    case toggle(
        title: String,
        isOn: Bool,
        action: @MainActor () -> Void
    )
    case divider

    public static func button(
        _ title: String,
        systemImage: String? = nil,
        role: Role = .standard,
        disabled: Bool = false,
        action: @escaping @MainActor () -> Void
    ) -> ContextMenuItem {
        .button(title: title, systemImage: systemImage, role: role, disabled: disabled, action: action)
    }

    public static func submenu(
        _ title: String,
        systemImage: String? = nil,
        @ContextMenuItemsBuilder items: () -> [ContextMenuItem]
    ) -> ContextMenuItem {
        .submenu(title: title, systemImage: systemImage, items: items())
    }

    public static func openInSplit(
        edges: [MainAreaLayout.Edge] = [.right, .left, .top, .bottom],
        action: @escaping @MainActor (MainAreaLayout.Edge) -> Void
    ) -> [ContextMenuItem] {
        edges.map { edge in
            let command: EditorCommand
            let symbol: String
            switch edge {
            case .right:
                command = .openRight
                symbol = "rectangle.righthalf.inset.filled"
            case .left:
                command = .openLeft
                symbol = "rectangle.lefthalf.inset.filled"
            case .top:
                command = .openAbove
                symbol = "rectangle.tophalf.inset.filled"
            case .bottom:
                command = .openBelow
                symbol = "rectangle.bottomhalf.inset.filled"
            }
            return .button(command.descriptor.title, systemImage: symbol) { action(edge) }
        }
    }

    public static func gitFileCommands(
        group: String,
        canTrashUntracked: Bool,
        disabled: Bool = false,
        onCommand: @escaping @MainActor (GitFileCommand) -> Void
    ) -> [ContextMenuItem] {
        GitFileCommand.available(in: group, canTrashUntracked: canTrashUntracked).map { command in
            .button(
                ContextMenuLabels.gitCommandTitle(command),
                systemImage: ContextMenuLabels.gitCommandSymbol(command),
                role: command == .discard ? .destructive : .standard,
                disabled: disabled
            ) {
                onCommand(command)
            }
        }
    }

    public static func paneControls(
        isPopup: Bool,
        keepPane: (@MainActor () -> Void)? = nil,
        minimize: (@MainActor () -> Void)? = nil,
        expand: (@MainActor () -> Void)? = nil,
        isPinnedInSidebar: Bool? = nil,
        toggleSidebarPin: (@MainActor () -> Void)? = nil,
        isPinnedToEmptyPane: Bool? = nil,
        toggleEmptyPanePin: (@MainActor () -> Void)? = nil,
        close: @escaping @MainActor () -> Void,
        canCloseSplit: Bool = false,
        closeSplit: (@MainActor () -> Void)? = nil
    ) -> [ContextMenuItem] {
        var items: [ContextMenuItem] = []
        if let keepPane {
            items.append(.button("Keep Pane", systemImage: "pin.square", action: keepPane))
        }
        if let minimize {
            items.append(.button("Minimize to Sidebar", systemImage: "minus", action: minimize))
        }
        if let expand {
            items.append(.button("Expand to Pane", systemImage: "arrow.up.left.and.arrow.down.right", action: expand))
        }
        if let isPinnedInSidebar, let toggleSidebarPin {
            items.append(.button(
                ContextMenuLabels.sidebarPinTitle(isPersistent: isPinnedInSidebar),
                systemImage: ContextMenuLabels.sidebarPinSymbol(isPersistent: isPinnedInSidebar),
                action: toggleSidebarPin
            ))
        }
        if let isPinnedToEmptyPane, let toggleEmptyPanePin {
            items.append(.emptyPanePin(isPinned: isPinnedToEmptyPane, toggle: toggleEmptyPanePin))
        }
        items.append(.button(isPopup ? "Close Popup" : "Close Pane", systemImage: "xmark", action: close))
        if !isPopup, let closeSplit {
            items.append(.button(
                EditorCommand.closeSplit.descriptor.title,
                systemImage: "xmark.rectangle",
                disabled: !canCloseSplit,
                action: closeSplit
            ))
        }
        return items
    }

    public static func emptyPane(
        restoreTitle: String?,
        onRestore: @escaping @MainActor () -> Void,
        onSplit: @escaping @MainActor (MainAreaLayout.Edge) -> Void,
        canResetSplits: Bool,
        onResetSplits: @escaping @MainActor () -> Void,
        canRemove: Bool,
        onRemove: @escaping @MainActor () -> Void,
        shortcuts: ContextMenuItem
    ) -> [ContextMenuItem] {
        var items: [ContextMenuItem] = []
        if let restoreTitle {
            items.append(.button("Restore \(restoreTitle)", systemImage: "arrow.uturn.backward", action: onRestore))
            items.append(.divider)
        }
        items.append(.button("Split Left", systemImage: "rectangle.lefthalf.inset.filled") { onSplit(.left) })
        items.append(.button("Split Right", systemImage: "rectangle.righthalf.inset.filled") { onSplit(.right) })
        items.append(.button("Split Above", systemImage: "rectangle.tophalf.inset.filled") { onSplit(.top) })
        items.append(.button("Split Below", systemImage: "rectangle.bottomhalf.inset.filled") { onSplit(.bottom) })
        items.append(.divider)
        items.append(.button("Reset Split Sizes", systemImage: "equal.square", disabled: !canResetSplits, action: onResetSplits))
        items.append(.divider)
        items.append(shortcuts)
        if canRemove {
            items.append(.divider)
            items.append(.button("Remove Empty Pane", systemImage: "xmark.rectangle", role: .destructive, action: onRemove))
        }
        return items
    }
}

@resultBuilder
public enum ContextMenuItemsBuilder {
    public static func buildExpression(_ item: ContextMenuItem) -> [ContextMenuItem] { [item] }
    public static func buildExpression(_ items: [ContextMenuItem]) -> [ContextMenuItem] { items }
    public static func buildBlock(_ components: [ContextMenuItem]...) -> [ContextMenuItem] { components.flatMap { $0 } }
    public static func buildOptional(_ component: [ContextMenuItem]?) -> [ContextMenuItem] { component ?? [] }
    public static func buildEither(first component: [ContextMenuItem]) -> [ContextMenuItem] { component }
    public static func buildEither(second component: [ContextMenuItem]) -> [ContextMenuItem] { component }
    public static func buildArray(_ components: [[ContextMenuItem]]) -> [ContextMenuItem] { components.flatMap { $0 } }
}

#if os(iOS)
/// Visual press-and-hold feedback shown before a compact context menu opens.
public enum CompactMenuHighlight {
    case none
    case rounded
    case fill
}

@MainActor
public enum CompactMenuPresenter {
    private struct Entry {
        weak var view: UIView?
        weak var row: UICollectionViewCell?
        let highlight: CompactMenuHighlight
        var menuBuilder: @MainActor () -> UIMenu?
    }

    private static var entries: [ObjectIdentifier: Entry] = [:]
    private static var windowDelegates: [ObjectIdentifier: WindowMenuDelegate] = [:]

    public static func makeUIMenu(from items: [ContextMenuItem]) -> UIMenu {
        var sections: [[UIMenuElement]] = [[]]
        for item in items {
            switch item {
            case .divider:
                if !sections[sections.count - 1].isEmpty {
                    sections.append([])
                }
            case .button(let title, let symbol, let role, let disabled, let action):
                var attributes: UIMenuElement.Attributes = []
                if role == .destructive { attributes.insert(.destructive) }
                if disabled { attributes.insert(.disabled) }
                let image = symbol.flatMap { UIImage(systemName: $0) }
                let uiAction = UIAction(title: title, image: image, attributes: attributes) { _ in
                    MainActor.assumeIsolated { action() }
                }
                sections[sections.count - 1].append(uiAction)
            case .toggle(let title, let isOn, let action):
                sections[sections.count - 1].append(UIAction(title: title, state: isOn ? .on : .off) { _ in
                    MainActor.assumeIsolated { action() }
                })
            case .submenu(let title, let symbol, let subitems):
                let sub = makeUIMenu(from: subitems)
                guard !sub.children.isEmpty else { continue }
                let image = symbol.flatMap { UIImage(systemName: $0) }
                let menu = UIMenu(title: title, image: image, children: sub.children)
                sections[sections.count - 1].append(menu)
            }
        }
        let nonEmpty = sections.filter { !$0.isEmpty }
        if nonEmpty.count <= 1 {
            return UIMenu(children: nonEmpty.first ?? [])
        }
        return UIMenu(children: nonEmpty.map { UIMenu(options: .displayInline, children: $0) })
    }

    /// Registers a UIKit view with the window's in-place context menu interaction so both
    /// touch-and-hold and secondary-click open the same compact menu without lifting the view.
    public static func install(on view: UIView, menuBuilder: @escaping @MainActor () -> UIMenu?) {
        register(view: view, menuBuilder: menuBuilder)
        if let window = view.window {
            ensureWindowInteraction(on: window)
        }
        let watcher = WindowAttachWatcher(target: view) { [weak view] window in
            guard let view else { return }
            ensureWindowInteraction(on: window)
            _ = view
        }
        objc_setAssociatedObject(view, &WindowAttachWatcher.associationKey, watcher, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    }

    fileprivate static func register(view: UIView, wholeRow: Bool = false, row: UICollectionViewCell? = nil, highlight: CompactMenuHighlight = .none, menuBuilder: @escaping @MainActor () -> UIMenu?) {
        entries[ObjectIdentifier(view)] = Entry(view: view, row: wholeRow ? row : nil, highlight: highlight, menuBuilder: menuBuilder)
        if let window = view.window {
            ensureWindowInteraction(on: window)
        }
    }

    fileprivate static func unregister(view: UIView) {
        entries.removeValue(forKey: ObjectIdentifier(view))
    }

    fileprivate static func ensureWindowInteraction(on window: UIWindow) {
        guard let rootView = window.rootViewController?.view else { return }
        if windowDelegates[ObjectIdentifier(rootView)]?.hostView !== rootView {
            let feedback = PressFeedback(target: nil, action: nil)
            feedback.delaysTouchesEnded = false
            feedback.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
            rootView.addGestureRecognizer(feedback)
        }
        attachCoordinatedInteraction(to: rootView)
    }

    /// Attaches our in-place `UIContextMenuInteraction` to a specific view (such as a cell or
    /// pane header that also hosts a `UIDragInteraction`) so UIKit coordinates the menu and drag
    /// on the same view instead of letting `UIDragInteraction` hijack touch-and-hold.
    public static func attachCoordinatedInteraction(to hostView: UIView) {
        let key = ObjectIdentifier(hostView)
        if windowDelegates[key]?.hostView === hostView { return }
        windowDelegates = windowDelegates.filter { $0.value.hostView != nil }
        entries = entries.filter { $0.value.view != nil }

        let delegate = WindowMenuDelegate(hostView: hostView)
        windowDelegates[key] = delegate
        hostView.addInteraction(UIContextMenuInteraction(delegate: delegate))
    }

    private static func candidates(at location: CGPoint, in window: UIWindow) -> [(view: UIView, path: [Int], entry: Entry)] {
        let topRoot: UIView? = {
            guard let hit = window.hitTest(location, with: nil) else { return nil }
            var current: UIView? = hit
            while let view = current, view.superview !== window {
                current = view.superview
            }
            return current
        }()

        var candidates: [(view: UIView, path: [Int], entry: Entry)] = []
        for (key, entry) in entries {
            guard let view = entry.view else {
                entries.removeValue(forKey: key)
                continue
            }
            let target = entry.row ?? view
            guard view.window === window, isVisibleAndContains(location, in: target, window: window) else { continue }
            if let topRoot, !view.isDescendant(of: topRoot) { continue }
            guard let path = subviewPath(of: view, in: window) else { continue }
            candidates.append((target, path, entry))
        }

        // Frontmost in painter's order (lexicographically greatest subview path), with deeper
        // child views winning over their ancestors.
        candidates.sort { a, b in
            let common = min(a.path.count, b.path.count)
            for i in 0..<common {
                if a.path[i] != b.path[i] {
                    return a.path[i] > b.path[i]
                }
            }
            return a.path.count > b.path.count
        }

        return candidates
    }

    // Observe the hold without ever recognizing a gesture or delaying taps, scrolling or dragging.
    private final class PressFeedback: UIGestureRecognizer {
        private var start = CGPoint.zero
        private var tint: UIView?

        // UIKit begins recognizing before the menu is visible. Keep observing until display.
        override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            guard numberOfTouches == 1, let touch = touches.first else { state = .failed; return }
            start = touch.location(in: nil)
            perform(#selector(showTint), with: nil, afterDelay: 0.1, inModes: [.common])
        }

        @objc private func showTint() {
            guard let window = view?.window else { return }
            let winning = CompactMenuPresenter.candidates(at: start, in: window).first { candidate in
                guard let menu = candidate.entry.menuBuilder() else { return false }
                return !menu.children.isEmpty
            }
            guard let candidate = winning, candidate.entry.highlight != .none else { return }
            let target = candidate.view
            let overlay = UIView(frame: target.bounds)
            overlay.isUserInteractionEnabled = false
            overlay.backgroundColor = .tertiarySystemFill
            if candidate.entry.highlight == .rounded {
                overlay.layer.cornerRadius = 8
                overlay.layer.cornerCurve = .continuous
            }
            overlay.alpha = 0
            target.addSubview(overlay)
            tint = overlay
            UIView.animate(withDuration: 0.32, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) {
                overlay.alpha = 1
            }
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
            guard let point = touches.first?.location(in: nil) else { return }
            if hypot(point.x - start.x, point.y - start.y) > 10 { state = .failed }
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }

        override func reset() {
            super.reset()
            hideTint()
        }

        func hideTint() {
            NSObject.cancelPreviousPerformRequests(withTarget: self)
            guard let overlay = tint else { return }
            tint = nil
            UIView.animate(withDuration: 0.12, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                overlay.alpha = 0
            } completion: { _ in overlay.removeFromSuperview() }
        }
    }

    fileprivate static func bestMenu(at location: CGPoint, in window: UIWindow) -> UIMenu? {
        for candidate in candidates(at: location, in: window) {
            if let menu = candidate.entry.menuBuilder(), !menu.children.isEmpty {
                return menu
            }
        }
        return nil
    }

    private static func isVisibleAndContains(_ windowPoint: CGPoint, in view: UIView, window: UIWindow) -> Bool {
        var current: UIView? = view
        while let v = current {
            if v.isHidden || v.alpha < 0.01 { return false }
            if v === view || v.clipsToBounds {
                let local = v.convert(windowPoint, from: window)
                if !v.bounds.contains(local) { return false }
            }
            if v === window { break }
            current = v.superview
        }
        return true
    }

    private static func subviewPath(of view: UIView, in root: UIView) -> [Int]? {
        var reversed: [Int] = []
        var current: UIView = view
        while current !== root {
            guard let parent = current.superview,
                  let index = parent.subviews.firstIndex(where: { $0 === current }) else {
                return nil
            }
            reversed.append(index)
            current = parent
        }
        return reversed.reversed()
    }

    fileprivate static func invisiblePreview(at location: CGPoint, in host: UIView) -> UITargetedPreview {
        let dot = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        dot.backgroundColor = .clear
        dot.isOpaque = false
        let params = UIPreviewParameters()
        params.backgroundColor = .clear
        params.shadowPath = UIBezierPath()
        let target = UIPreviewTarget(container: host, center: location)
        return UITargetedPreview(view: dot, parameters: params, target: target)
    }

    @MainActor
    private final class WindowMenuDelegate: NSObject, UIContextMenuInteractionDelegate {
        weak var hostView: UIView?
        private var lastLocation: CGPoint = .zero

        init(hostView: UIView) {
            self.hostView = hostView
        }

        func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            willDisplayMenuFor configuration: UIContextMenuConfiguration,
            animator: UIContextMenuInteractionAnimating?
        ) {
            let root = hostView?.window?.rootViewController?.view
            for case let feedback as PressFeedback in root?.gestureRecognizers ?? [] {
                feedback.hideTint()
            }
        }

        func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            configurationForMenuAtLocation location: CGPoint
        ) -> UIContextMenuConfiguration? {
            guard let hostView, let window = hostView.window else { return nil }
            let windowPoint = hostView.convert(location, to: window)
            guard let menu = CompactMenuPresenter.bestMenu(at: windowPoint, in: window) else { return nil }
            lastLocation = location
            return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
        }

        func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            configuration: UIContextMenuConfiguration,
            highlightPreviewForItemWithIdentifier identifier: any NSCopying
        ) -> UITargetedPreview? {
            guard let hostView else { return nil }
            return CompactMenuPresenter.invisiblePreview(at: lastLocation, in: hostView)
        }

        func contextMenuInteraction(
            _ interaction: UIContextMenuInteraction,
            configuration: UIContextMenuConfiguration,
            dismissalPreviewForItemWithIdentifier identifier: any NSCopying
        ) -> UITargetedPreview? {
            guard let hostView else { return nil }
            return CompactMenuPresenter.invisiblePreview(at: lastLocation, in: hostView)
        }
    }
}

@MainActor
private final class WindowAttachWatcher {
    nonisolated(unsafe) static var associationKey: UInt8 = 0
    private var observation: NSKeyValueObservation?

    init(target: UIView, onWindow: @escaping @MainActor (UIWindow) -> Void) {
        observation = target.observe(\.window, options: [.new]) { view, _ in
            MainActor.assumeIsolated {
                if let window = view.window {
                    onWindow(window)
                }
            }
        }
    }
}

private struct CompactContextMenuAnchor: UIViewRepresentable {
    let isEnabled: Bool
    let wholeRow: Bool
    let highlight: CompactMenuHighlight
    let build: @MainActor () -> [ContextMenuItem]

    func makeUIView(context: Context) -> AnchorView {
        let view = AnchorView()
        view.wholeRow = wholeRow
        view.highlight = highlight
        view.isEnabled = isEnabled
        view.menuBuilder = { CompactMenuPresenter.makeUIMenu(from: build()) }
        return view
    }

    func updateUIView(_ uiView: AnchorView, context: Context) {
        uiView.wholeRow = wholeRow
        uiView.highlight = highlight
        uiView.isEnabled = isEnabled
        uiView.menuBuilder = { CompactMenuPresenter.makeUIMenu(from: build()) }
        uiView.syncRegistration()
    }

    static func dismantleUIView(_ uiView: AnchorView, coordinator: ()) {
        CompactMenuPresenter.unregister(view: uiView)
    }

    final class AnchorView: UIView {
        var wholeRow = false
        var highlight: CompactMenuHighlight = .none
        var isEnabled: Bool = true
        var menuBuilder: @MainActor () -> UIMenu? = { nil }

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            syncRegistration()
        }

        func syncRegistration() {
            if window != nil && isEnabled {
                let cell = enclosingCollectionViewCell
                CompactMenuPresenter.register(view: self, wholeRow: wholeRow, row: cell, highlight: highlight, menuBuilder: menuBuilder)
                if let cell {
                    CompactMenuPresenter.attachCoordinatedInteraction(to: cell)
                }
            } else {
                CompactMenuPresenter.unregister(view: self)
            }
        }

        private var enclosingCollectionViewCell: UICollectionViewCell? {
            var current = superview
            while let view = current {
                if let cell = view as? UICollectionViewCell { return cell }
                current = view.superview
            }
            return nil
        }
    }
}

private struct CompactContextMenuModifier: ViewModifier {
    let wholeRow: Bool
    let highlight: CompactMenuHighlight
    @Environment(\.isOccludedByPopup) private var isOccluded
    let items: @MainActor () -> [ContextMenuItem]

    func body(content: Content) -> some View {
        content
            .background {
                CompactContextMenuAnchor(isEnabled: !isOccluded, wholeRow: wholeRow, highlight: highlight, build: items)
            }
            .accessibilityActions {
                if !isOccluded {
                    CompactContextMenuAccessibilityActions(items: items())
                }
            }
    }
}

public extension View {
    /// Attaches an in-place compact context menu triggered natively by touch-and-hold
    /// and secondary-click, anchored at the press/click location without lifting or moving the view.
    /// Also exposes enabled actions as VoiceOver accessibility actions.
    func compactContextMenu(
        wholeRow: Bool = false,
        highlight: CompactMenuHighlight? = nil,
        @ContextMenuItemsBuilder items: @escaping @MainActor () -> [ContextMenuItem]
    ) -> some View {
        modifier(CompactContextMenuModifier(wholeRow: wholeRow, highlight: highlight ?? (wholeRow ? .rounded : .none), items: items))
    }
}

private struct CompactContextMenuAccessibilityActions: View {
    private struct Action: Identifiable {
        let id: Int
        let title: String
        let perform: @MainActor () -> Void
    }

    private let actions: [Action]

    init(items: [ContextMenuItem]) {
        var flattened: [Action] = []
        func collect(_ list: [ContextMenuItem]) {
            for item in list {
                switch item {
                // Checkable options stay in the pane's own menu, so they don't crowd the actions.
                case .divider, .toggle:
                    break
                case .button(let title, _, _, let disabled, let action):
                    if !disabled {
                        flattened.append(Action(id: flattened.count, title: title, perform: action))
                    }
                case .submenu(_, _, let children):
                    collect(children)
                }
            }
        }
        collect(items)
        self.actions = flattened
    }

    var body: some View {
        ForEach(actions) { action in
            Button(action.title) { action.perform() }
        }
    }
}

#endif

struct PlatformRowMenu<SwiftUIMenu: View>: ViewModifier {
    let swiftUIMenu: () -> SwiftUIMenu
    let compactMenu: (@MainActor () -> [ContextMenuItem])?

    func body(content: Content) -> some View {
        #if os(iOS)
        if let compactMenu {
            content.compactContextMenu(wholeRow: true, items: compactMenu)
        } else {
            content.contextMenu { swiftUIMenu() }
        }
        #else
        content.contextMenu { swiftUIMenu() }
        #endif
    }
}
