import EditorCore
import SwiftUI

/// The sidebar holds exactly two kinds of element: smart entries, and the unified input box
/// pinned at the bottom. Entries scroll as one list underneath the box.
struct SmartEntrySidebar: View {
    let list: SidebarList
    @Binding var selection: SmartEntry.ID?
    @Binding var inputText: String
    @AppStorage(SidebarSeparator.defaultsKey) private var separatorName = SidebarSeparator.line.rawValue

    private var separator: SidebarSeparator { SidebarSeparator(rawValue: separatorName) ?? .line }


    var body: some View {
        List(selection: $selection) {
            switch separator {
            case .gap:
                // Two sections: the system's section spacing is the only separation.
                Section {
                    ForEach(list.visiblePersistent) { SmartEntryRow(entry: $0) }
                }
                if !list.recent.isEmpty {
                    Section {
                        ForEach(list.recent) { SmartEntryRow(entry: $0) }
                    }
                }
            case .line:
                ForEach(list.visiblePersistent) { entry in
                    let isLast = entry.id == list.visiblePersistent.last?.id && !list.recent.isEmpty
                    SmartEntryRow(entry: entry)
                        .padding(.vertical, isLast ? SidebarSeparator.padding : 0)
                        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                        .listRowSeparator(isLast ? .visible : .hidden, edges: .bottom)
                }
                ForEach(list.recent) { entry in
                    SmartEntryRow(entry: entry)
                        .padding(.vertical, entry.id == list.recent.first?.id ? SidebarSeparator.padding : 0)
                        .listRowSeparator(.hidden)
                }
            }
        }
        .listStyle(.sidebar)
        // Overflowing rows must not show through the input box: a hard edge gives the
        // bar an opaque backing with a divider, instead of the default soft fade.
        .scrollEdgeEffectStyle(.hard, for: .bottom)
        .safeAreaBar(edge: .bottom) {
            UnifiedInputBox(text: $inputText)
                .padding(.horizontal, 10)
                .padding(.bottom, 10)
                .padding(.top, 6)
        }
    }
}

struct SmartEntryRow: View {
    let entry: SmartEntry

    var body: some View {
        HStack(spacing: 6) {
            Label {
                HStack(spacing: 4) {
                    Text(entry.title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .layoutPriority(1)
                    if let inlineDetail {
                        Text(inlineDetail)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }
            } icon: {
                Image(systemName: entry.kind.symbolName)
            }
            Spacer(minLength: 4)
            if let badge = entry.badge {
                SmartEntryBadge(badge: badge)
            }
        }
        .help(entry.detail.map { "\(entry.title) — \($0)" } ?? entry.title)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel)
    }

    /// Only kinds whose title is ambiguous without it show detail inline; the rest show it on hover.
    private var inlineDetail: String? {
        switch entry.kind {
        case .terminal: entry.detail.map { "· \($0)" }
        case .commit: entry.detail
        default: nil
        }
    }

    private var accessibilityLabel: String {
        var parts = [entry.title]
        if let detail = entry.detail { parts.append(detail) }
        if let badge = entry.badge { parts.append(badge.accessibilityText) }
        return parts.joined(separator: ", ")
    }
}

struct SmartEntryBadge: View {
    let badge: SmartEntry.Badge

    var body: some View {
        switch badge {
        case .count(let count):
            Text(count, format: .number)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        case .modified:
            Text("M")
                .font(.caption.weight(.semibold).monospaced())
                .foregroundStyle(.orange)
        case .unsaved:
            Image(systemName: "circle.fill")
                .imageScale(.small)
                .font(.system(size: 7))
                .foregroundStyle(.secondary)
        case .running:
            ProgressView().controlSize(.mini)
        case .needsYou:
            Image(systemName: "exclamationmark.bubble.fill")
                .foregroundStyle(.tint)
        case .exited(let code):
            Image(systemName: code == 0 ? "checkmark.circle" : "xmark.octagon.fill")
                .foregroundStyle(code == 0 ? Color.secondary : Color.red)
        }
    }
}

extension SmartEntry.Badge {
    var accessibilityText: String {
        switch self {
        case .count(let count): "\(count) changes"
        case .modified: "modified"
        case .unsaved: "unsaved"
        case .running: "running"
        case .needsYou: "needs you"
        case .exited(let code): code == 0 ? "succeeded" : "failed with exit code \(code)"
        }
    }
}

extension SmartEntry.Kind {
    var symbolName: String {
        switch self {
        case .projects: "folder"
        case .changes: "plusminus"
        case .workspaces: "rectangle.split.2x1"
        case .chat: "bubble.left.and.bubble.right"
        case .terminal: "terminal"
        case .build: "hammer"
        case .file: "doc.text"
        case .folder: "folder"
        case .diff: "doc.text.magnifyingglass"
        case .commit: "smallcircle.filled.circle"
        case .recentlyClosed: "clock.arrow.circlepath"
        }
    }
}

/// How persistent entries are set apart from the non-persistent ones below them.
enum SidebarSeparator: String, CaseIterable {
    case gap, line
    static let defaultsKey = "PreSidebarSeparator"
    /// Extra space added above and below the content of the two rows next to the line, so
    /// the line gets more room while selected text stays centered in its taller highlight.
    static let padding: CGFloat = 3
}


