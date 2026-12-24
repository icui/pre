import EditorCore
import Foundation
import SwiftUI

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

    public static func sidebarPinTitle(isPersistent: Bool) -> String {
        isPersistent ? "Unpin from Sidebar" : "Pin in Sidebar"
    }

    public static func sidebarPinSymbol(isPersistent: Bool) -> String {
        isPersistent ? "pin.slash" : "pin"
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
                isPinnedToEmptyPane ? "Unpin from Empty Pane" : "Pin to Empty Pane",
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
