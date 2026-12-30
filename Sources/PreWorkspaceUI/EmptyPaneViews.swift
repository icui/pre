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

/// The **Active** list shown beneath shortcut tiles in an empty pane when live sessions or
/// unsaved files exist outside the currently visible panes.
public struct EmptyPaneActiveSection: View {
    let entries: [SmartEntry]
    let onSelect: (SmartEntry) -> Void

    public init(entries: [SmartEntry], onSelect: @escaping (SmartEntry) -> Void) {
        self.entries = entries
        self.onSelect = onSelect
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Active")
                .font(.caption.weight(.medium))
                .foregroundStyle(.paneTertiary)
                .padding(.horizontal, 6)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(entries) { entry in
                    EmptyPaneActiveRow(entry: entry) { onSelect(entry) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct EmptyPaneActiveRow: View {
    let entry: SmartEntry
    let action: () -> Void
    @StateObject private var hover = HoverState()

    #if canImport(AppKit)
    private static let iconSize: CGFloat = 13
    private static let iconWidth: CGFloat = 18
    private static let titleSize: CGFloat = 12.5
    private static let detailSize: CGFloat = 11.5
    private static let height: CGFloat = 26
    private static let horizontalPadding: CGFloat = 7
    private static let cornerRadius: CGFloat = 6
    #else
    private static let iconSize: CGFloat = 14
    private static let iconWidth: CGFloat = 20
    private static let titleSize: CGFloat = 13
    private static let detailSize: CGFloat = 12
    private static let height: CGFloat = 30
    private static let horizontalPadding: CGFloat = 8
    private static let cornerRadius: CGFloat = 7
    #endif

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                EntryIconView(entry: entry, isInPane: false, size: Self.iconSize)
                    .foregroundStyle(.paneSecondary)
                    .frame(width: Self.iconWidth, alignment: .center)
                Text(entry.title)
                    .font(.system(size: Self.titleSize))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)
                if entry.isUnread {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 6, height: 6)
                        .fixedSize()
                }
                if let detail = entry.detail, !detail.isEmpty {
                    Text(detail)
                        .font(.system(size: Self.detailSize))
                        .foregroundStyle(.paneTertiary)
                        .lineLimit(1)
                        .truncationMode(entry.kind == .file ? .head : .tail)
                }
                Spacer(minLength: 4)
                SmartEntryBadgeSlot(badge: entry.badge, emphasized: false)
            }
            .padding(.horizontal, Self.horizontalPadding)
            .frame(height: Self.height)
            .background {
                RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                    .fill(hover.isHovering ? AnyShapeStyle(.fill.tertiary) : AnyShapeStyle(.clear))
            }
            .contentShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hover.isHovering = $0 }
        .help(entry.helpText(modeLabel: nil, outsideLocation: nil, rankingReason: nil))
        .accessibilityLabel(entry.accessibilityLabel(modeLabel: nil, outsideLocation: nil, rankingReason: nil))
    }
}

/// A floating empty pane has no split or restoration controls. The chosen entry takes its place.
public struct PopupLauncher<MenuContent: View>: View {
    @Environment(\.iconPack) private var iconPack
    private let shortcuts: [EmptyPaneShortcut]
    private let folders: [SmartEntry]
    private let active: [SmartEntry]
    private let columns: Int
    private let run: (EmptyPaneShortcut) -> Void
    private let open: (SmartEntry) -> Void
    private let unpin: (URL) -> Void
    private let close: () -> Void
    private let menu: MenuContent

    public init(shortcuts: [EmptyPaneShortcut], folders: [SmartEntry], active: [SmartEntry], columns: Int,
                run: @escaping (EmptyPaneShortcut) -> Void, open: @escaping (SmartEntry) -> Void,
                unpin: @escaping (URL) -> Void, close: @escaping () -> Void, @ViewBuilder menu: () -> MenuContent) {
        self.shortcuts = shortcuts
        self.folders = folders
        self.active = active
        self.columns = columns
        self.run = run
        self.open = open
        self.unpin = unpin
        self.close = close
        self.menu = menu()
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(TitlebarItem.newPopup.title, systemImage: SmartEntry.Kind.popupLauncher.symbolName)
                    .labelStyle(.titleAndIcon)
                    .font(.headline)
                Spacer()
                Menu("Customize", systemImage: "ellipsis") { menu }
                    .menuStyle(.button)
                PaneHeaderButton("Close", systemImage: "xmark", action: close)
            }
            .paneHeaderButtons()
            .padding(.horizontal, PopupMetrics.titleInset)
            .frame(height: PopupMetrics.headerHeight)
            Divider()
            GeometryReader { proxy in
                let count = min(columns, max(1, shortcuts.count + folders.count), max(1, Int((proxy.size.width - 32) / 82)))
                ScrollView {
                    VStack(spacing: 16) {
                        if !shortcuts.isEmpty || !folders.isEmpty {
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: count), spacing: 8) {
                                ForEach(shortcuts, id: \.self) { shortcut in
                                    EmptyPaneTile(title: shortcut.buttonTitle, tooltip: shortcut.title,
                                                  glyph: shortcut.glyph(in: iconPack), compact: false) { run(shortcut) }
                                }
                                ForEach(folders) { folder in
                                    EmptyPaneTile(title: folder.title, tooltip: folder.url?.path ?? folder.title,
                                                  glyph: .sfSymbol(folder.kind.symbolName), compact: false) { open(folder) }
                                        .contextMenu {
                                            Button("Open") { open(folder) }
                                            if let url = folder.url {
                                                Button("Unpin from Empty Pane") { unpin(url) }
                                            }
                                        }
                                }
                            }
                        } else if active.isEmpty {
                            Menu("Choose Shortcuts") { menu }
                        }
                        if !active.isEmpty {
                            EmptyPaneActiveSection(entries: active, onSelect: open)
                        }
                    }
                    .frame(maxWidth: max(340, CGFloat(count) * 90))
                    .padding(16)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
    }
}
