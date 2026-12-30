import EditorCore
import SwiftUI
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// One smart entry's row: icon, title, unread dot, view-mode symbol, inline detail and trailing
/// state. The Mac sidebar, popup labels and the iPad sidebar all draw entries with it; each
/// platform supplies its own leading and trailing views where it needs native hit testing.
public struct SmartEntryLabel<Leading: View, Trailing: View>: View {
    let entry: SmartEntry
    let selected: Bool
    let emphasized: Bool
    /// SF Symbol for a file shown in a view other than File (Preview, Changes).
    let modeSymbol: String?
    /// Where an entry outside the main folder lives (`~/Downloads`).
    let outsideLocation: String?
    let leading: Leading
    let trailing: Trailing

    public init(entry: SmartEntry, selected: Bool, emphasized: Bool, modeSymbol: String? = nil,
                outsideLocation: String? = nil,
                @ViewBuilder leading: () -> Leading, @ViewBuilder trailing: () -> Trailing) {
        self.entry = entry
        self.selected = selected
        self.emphasized = emphasized
        self.modeSymbol = modeSymbol
        self.outsideLocation = outsideLocation
        self.leading = leading()
        self.trailing = trailing()
    }

    public var body: some View {
        HStack(spacing: 5) {
            leading
            HStack(spacing: 5) {
                Text(entry.title)
                    .font(.body.weight(selected ? .bold : .regular))
                    .foregroundStyle(emphasized ? Color.white : Color.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(modeSymbol == nil ? 1 : 0)
                if entry.isUnread {
                    Circle()
                        .fill(emphasized ? AnyShapeStyle(Color.white) : AnyShapeStyle(Color.accentColor))
                        .frame(width: 7, height: 7)
                        .fixedSize()
                }
                if let modeSymbol {
                    Image(systemName: modeSymbol)
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(emphasized ? AnyShapeStyle(Color.white.opacity(0.75)) : AnyShapeStyle(.secondary))
                        .fixedSize()
                }
                if let inlineDetail = entry.inlineDetail(outsideLocation: outsideLocation) {
                    Text(inlineDetail)
                        .font(.body)
                        .foregroundStyle(emphasized ? AnyShapeStyle(Color.white.opacity(0.75)) : AnyShapeStyle(.secondary))
                        .lineLimit(1)
                        .truncationMode(.head)
                        // Keep the nearest folder of an outside entry visible beside a long name.
                        .frame(minWidth: outsideLocation != nil ? 64 : nil, alignment: .leading)
                }
            }
            Spacer(minLength: 4)
            trailing
        }
    }
}

public extension SmartEntryLabel where Leading == SmartEntryIcon, Trailing == SmartEntryBadgeSlot {
    /// The plain row: the entry's icon and its badge.
    init(entry: SmartEntry, selected: Bool, emphasized: Bool, isInPane: Bool = false, modeSymbol: String? = nil,
         outsideLocation: String? = nil) {
        self.init(entry: entry, selected: selected, emphasized: emphasized, modeSymbol: modeSymbol,
                  outsideLocation: outsideLocation) {
            SmartEntryIcon(entry: entry, isInPane: isInPane, emphasized: emphasized)
        } trailing: {
            SmartEntryBadgeSlot(badge: entry.badge, emphasized: emphasized)
        }
    }
}

/// The entry's 17 pt kind icon in its 24 pt column, filled while the entry is in a pane.
public struct SmartEntryIcon: View {
    let entry: SmartEntry
    let isInPane: Bool
    let emphasized: Bool

    public init(entry: SmartEntry, isInPane: Bool, emphasized: Bool) {
        self.entry = entry
        self.isInPane = isInPane
        self.emphasized = emphasized
    }

    public var body: some View {
        EntryIconView(entry: entry, isInPane: isInPane, size: 17)
            .frame(width: 24)
            .foregroundStyle(emphasized ? AnyShapeStyle(Color.white) : AnyShapeStyle(.secondary))
    }
}

public struct SmartEntryBadgeSlot: View {
    let badge: SmartEntry.Badge?
    let emphasized: Bool

    public init(badge: SmartEntry.Badge?, emphasized: Bool) {
        self.badge = badge
        self.emphasized = emphasized
    }

    public var body: some View {
        if let badge { SmartEntryBadge(badge: badge, emphasized: emphasized) }
    }
}

/// The state at a row's trailing edge.
public struct SmartEntryBadge: View {
    let badge: SmartEntry.Badge
    var emphasized = false

    public init(badge: SmartEntry.Badge, emphasized: Bool = false) {
        self.badge = badge
        self.emphasized = emphasized
    }

    public var body: some View {
        switch badge {
        case .count(let count):
            Text(count, format: .number)
                .font(.caption.monospacedDigit())
                .foregroundStyle(emphasized ? AnyShapeStyle(Color.white.opacity(0.8)) : AnyShapeStyle(.secondary))
        case .git(let status):
            GitStatusLabel(code: status, emphasized: emphasized)
        case .modified:
            Text("M")
                .font(.caption.weight(.semibold).monospaced())
                .foregroundStyle(.orange)
        case .unsaved:
            Image(systemName: "circle.fill")
                .imageScale(.small)
                .font(.system(size: 7))
                .foregroundStyle(emphasized ? AnyShapeStyle(Color.white.opacity(0.85)) : AnyShapeStyle(.secondary))
        case .running:
            ProgressView().controlSize(.mini)
        case .backgroundWork:
            Image(systemName: "clock")
                .foregroundStyle(emphasized ? AnyShapeStyle(Color.white.opacity(0.8)) : AnyShapeStyle(.secondary))
        case .needsYou:
            Image(systemName: "exclamationmark.bubble.fill")
                .foregroundStyle(emphasized ? AnyShapeStyle(Color.white) : AnyShapeStyle(.tint))
        case .exited(let code):
            Image(systemName: code == 0 ? "checkmark.circle" : "xmark.octagon.fill")
                .foregroundStyle(code == 0 ? (emphasized ? Color.white.opacity(0.8) : Color.secondary) : Color.red)
        case .stopped:
            Image(systemName: "stop.circle")
                .foregroundStyle(emphasized ? AnyShapeStyle(Color.white.opacity(0.8)) : AnyShapeStyle(.secondary))
        case .review:
            Image(systemName: "plusminus.circle.fill")
                .foregroundStyle(emphasized ? AnyShapeStyle(Color.white) : AnyShapeStyle(.tint))
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(emphasized ? Color.white : Color.red)
        }
    }
}

/// A single right-aligned status letter with a leading staging annotation (`✓` when staged,
/// half-filled circle when partially staged), colored by letter.
public struct GitStatusLabel: View {
    let code: String
    var emphasized = false
    /// Drops staging annotations, for rows in Changes that already group by side.
    var compact = false

    public init(code: String, emphasized: Bool = false, compact: Bool = false) {
        self.code = code
        self.emphasized = emphasized
        self.compact = compact
    }

    public var body: some View {
        let badge = GitStatusColors.badge(for: code)
        let color = emphasized ? Color.white : (GitToneColors.color(badge.tone) ?? .secondary)
        HStack(spacing: 2) {
            if !compact {
                switch badge.staging {
                case .staged:
                    Image(systemName: "checkmark")
                        .font(.system(size: 8.5, weight: .bold))
                case .partial:
                    Image(systemName: "circle.lefthalf.filled")
                        .font(.system(size: 8.5, weight: .semibold))
                case .unstaged:
                    EmptyView()
                }
            }
            Text(verbatim: String(badge.letter))
                .font(.caption.weight(.semibold).monospaced())
                .frame(minWidth: 11, alignment: .center)
        }
        .foregroundStyle(color)
    }
}

/// Colors for Git tones, adapting to light and dark appearance on both platforms.
public enum GitToneColors {
    public static let added = adaptive(light: .systemGreen, dark: .systemGreen)
    public static let removed = adaptive(light: .systemRed, dark: .systemRed)
    public static let fragment = adaptive(light: PlatformColor(red: 0, green: 0.52, blue: 0.62, alpha: 1), dark: .systemCyan)
    public static let commit = adaptive(light: PlatformColor(red: 0.62, green: 0.48, blue: 0, alpha: 1), dark: .systemYellow)
    public static let renamed = adaptive(light: .systemBlue, dark: .systemBlue)

    public static func color(_ tone: GitTone) -> Color? {
        switch tone {
        case .added: added
        case .removed: removed
        case .fragment: fragment
        case .commit, .modified: commit
        case .renamed: renamed
        case .plain, .meta: nil
        }
    }

    #if canImport(AppKit)
    public typealias PlatformColor = NSColor

    private static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }
    #else
    public typealias PlatformColor = UIColor

    private static func adaptive(light: UIColor, dark: UIColor) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }
    #endif
}

public extension SmartEntry.Badge {
    var accessibilityText: String { accessibilityText(for: .changes) }

    func accessibilityText(for kind: SmartEntry.Kind) -> String {
        switch self {
        case .count(let count):
            switch kind {
            case .worktrees: count == 1 ? "1 worktree" : "\(count) worktrees"
            case .github: count == 1 ? "1 unresolved comment" : "\(count) unresolved comments"
            case .problems: count == 1 ? "1 problem" : "\(count) problems"
            default: "\(count) changes"
            }
        case .git(let status): GitStatusColors.badge(for: status).accessibilityDescription
        case .modified: "modified"
        case .unsaved: "unsaved"
        case .running: "running"
        case .needsYou: "needs you"
        case .backgroundWork: "background work running"
        case .exited(let code): code == 0 ? "succeeded" : "failed with exit code \(code)"
        case .stopped: "stopped"
        case .review: "ready for review"
        case .failed: "failed"
        }
    }
}

public extension SmartEntry.Kind {
    /// Every symbol that can show in a pane needs a `.fill` variant: the sidebar fills the
    /// icon of an entry that is open in a pane.
    var symbolName: String {
        switch self {
        case .home: "house"
        case .mainFolder: "square.grid.2x2"
        case .referenceFolder: "folder.badge.gearshape"
        case .changes: "plusminus.circle"
        case .worktrees: "square.stack.3d.up"
        case .github: "cloud"
        case .chat: "bubble.left.and.bubble.right"
        case .plan: "list.bullet.clipboard"
        case .terminal: "terminal"
        case .build: "hammer"
        case .tasksEditor: "wrench.and.screwdriver"
        case .problems: "exclamationmark.triangle"
        case .help: "book"
        case .settings: "gearshape"
        case .find: "magnifyingglass.circle"
        case .history: "clock"
        case .file: "doc.text"
        case .folder: "folder"
        case .diff: "rectangle.split.2x1"
        case .commit: "smallcircle.filled.circle"
        case .popupLauncher: "plus.rectangle.on.rectangle"
        case .recentlyClosed: "clock.arrow.circlepath"
        }
    }
}

public extension SmartEntry {
    /// The row's hover text and accessibility label share these parts.
    func helpText(modeLabel: String?, outsideLocation: String?, rankingReason: String?) -> String {
        var base = (detail ?? outsideLocation).map { "\(title) — \($0)" } ?? title
        if let modeLabel { base += " (\(modeLabel))" }
        if isUnread { base += kind == .chat ? " · Unread reply" : " · Not opened yet" }
        if let rankingReason { base += " · \(rankingReason)" }
        return base
    }

    func accessibilityLabel(modeLabel: String?, outsideLocation: String?, rankingReason: String?) -> String {
        var parts = [title]
        if let modeLabel { parts.append(modeLabel) }
        if let detail { parts.append(detail) }
        if let outsideLocation { parts.append(outsideLocation) }
        if isUnread { parts.append("Unread") }
        if let badge { parts.append(badge.accessibilityText(for: kind)) }
        if let rankingReason { parts.append(rankingReason) }
        return parts.joined(separator: ", ")
    }
}
