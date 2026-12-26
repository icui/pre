import EditorCore
import SwiftUI

extension EmptyPaneShortcut {
    /// The icon on the shortcut's tile.
    public func glyph(in iconPack: any IconPack) -> IconGlyph {
        if let chatProvider { return iconPack.chatProviderIcon(for: chatProvider) }
        let symbol: String = switch self {
        case .newFile: "doc.badge.plus"
        case .newChat, .newClaudeChat, .newCodexChat, .newAntigravityChat: SmartEntry.Kind.chat.symbolName
        case .newTerminal: SmartEntry.Kind.terminal.symbolName
        case .changes: SmartEntry.Kind.changes.symbolName
        case .worktrees: SmartEntry.Kind.worktrees.symbolName
        case .plan: SmartEntry.Kind.plan.symbolName
        case .home: SmartEntry.Kind.home.symbolName
        case .find: SmartEntry.Kind.find.symbolName
        case .history: SmartEntry.Kind.history.symbolName
        }
        return .sfSymbol(symbol)
    }
}

/// The Shortcuts submenu of an empty pane: which tiles it shows, and in how many columns.
public struct EmptyPaneShortcutsMenu: View {
    let available: [EmptyPaneShortcut]
    let chosen: [EmptyPaneShortcut]
    let columns: Int
    let onToggle: (EmptyPaneShortcut) -> Void
    let onSetColumns: (Int) -> Void

    public init(
        available: [EmptyPaneShortcut] = EmptyPaneShortcut.allCases,
        chosen: [EmptyPaneShortcut],
        columns: Int,
        onToggle: @escaping (EmptyPaneShortcut) -> Void,
        onSetColumns: @escaping (Int) -> Void
    ) {
        self.available = available
        self.chosen = chosen
        self.columns = columns
        self.onToggle = onToggle
        self.onSetColumns = onSetColumns
    }

    public var body: some View {
        Menu("Shortcuts") {
            ForEach(available, id: \.self) { shortcut in
                Toggle(shortcut.title, isOn: Binding(
                    get: { chosen.contains(shortcut) },
                    set: { _ in onToggle(shortcut) }
                ))
            }
            Divider()
            Menu("Columns") {
                ForEach(Array(EmptyPaneShortcut.columnRange), id: \.self) { count in
                    Toggle("\(count) Columns", isOn: Binding(
                        get: { columns == count },
                        set: { isOn in if isOn { onSetColumns(count) } }
                    ))
                }
            }
        }
    }
}

extension ContextMenuItem {
    /// `EmptyPaneShortcutsMenu` for the iPad's in-place context menu.
    public static func emptyPaneShortcuts(
        available: [EmptyPaneShortcut],
        chosen: [EmptyPaneShortcut],
        columns: Int,
        onToggle: @escaping @MainActor (EmptyPaneShortcut) -> Void,
        onSetColumns: @escaping @MainActor (Int) -> Void
    ) -> ContextMenuItem {
        .submenu("Shortcuts") {
            available.map { shortcut in
                .toggle(title: shortcut.title, isOn: chosen.contains(shortcut)) { onToggle(shortcut) }
            }
            ContextMenuItem.divider
            ContextMenuItem.submenu("Columns") {
                EmptyPaneShortcut.columnRange.map { count in
                    .toggle(title: "\(count) Columns", isOn: columns == count) { onSetColumns(count) }
                }
            }
        }
    }

    public static func emptyPanePin(isPinned: Bool, toggle: @escaping @MainActor () -> Void) -> ContextMenuItem {
        .button(ContextMenuLabels.emptyPanePinTitle(isPinned: isPinned),
                systemImage: ContextMenuLabels.sidebarPinSymbol(isPersistent: isPinned), action: toggle)
    }
}

/// A launcher tile in an empty pane: a shortcut or a pinned folder.
public struct EmptyPaneTile: View {
    let title: String
    let tooltip: String
    let glyph: IconGlyph
    let compact: Bool
    let action: () -> Void
    @StateObject private var hover = HoverState()

    public init(title: String, tooltip: String, glyph: IconGlyph, compact: Bool, action: @escaping () -> Void) {
        self.title = title
        self.tooltip = tooltip
        self.glyph = glyph
        self.compact = compact
        self.action = action
    }

    #if canImport(AppKit)
    private static let glyphSize: (compact: CGFloat, regular: CGFloat) = (15, 17)
    private static let height: (compact: CGFloat, regular: CGFloat) = (42, 58)
    private static let fontSize: CGFloat = 11
    #else
    private static let glyphSize: (compact: CGFloat, regular: CGFloat) = (16, 18)
    private static let height: (compact: CGFloat, regular: CGFloat) = (44, 60)
    private static let fontSize: CGFloat = 12
    #endif

    public var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                IconGlyphView(glyph: glyph, size: compact ? Self.glyphSize.compact : Self.glyphSize.regular)
                    .foregroundStyle(hover.isHovering ? .primary : .secondary)
                if !compact {
                    Text(title)
                        .font(.system(size: Self.fontSize, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity)
            .frame(height: compact ? Self.height.compact : Self.height.regular)
            .background {
                RoundedRectangle(cornerRadius: 9)
                    .fill(hover.isHovering ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.fill.quaternary))
            }
            .overlay {
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(PaneColors.separator.opacity(hover.isHovering ? 0.55 : 0.3), lineWidth: 0.5)
            }
            .contentShape(RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .onHover { hover.isHovering = $0 }
        .help(tooltip)
        .accessibilityLabel(tooltip)
    }
}
