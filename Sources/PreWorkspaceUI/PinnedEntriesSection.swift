import EditorCore
import SwiftUI

/// Settings › Sidebar › Pinned Entries: every pinned entry of the open workspace, hidden or not,
/// with a switch to show it in the sidebar and its place in the order.
public struct PinnedEntriesSection: View {
    /// Finds the section in the Settings filter.
    public static let keywords = ["pinned entries", "permanent entries", "sidebar", "hide", "show", "sort", "order", "restore default entries"]

    let entries: [SmartEntry]
    let hidden: Set<SmartEntry.ID>
    let canRestore: Bool
    let setVisible: (SmartEntry, Bool) -> Void
    /// Moves an entry before another one, or to the end.
    let move: (SmartEntry.ID, SmartEntry.ID?) -> Void
    let restore: () -> Void

    public init(entries: [SmartEntry], hidden: Set<SmartEntry.ID>, canRestore: Bool,
                setVisible: @escaping (SmartEntry, Bool) -> Void,
                move: @escaping (SmartEntry.ID, SmartEntry.ID?) -> Void, restore: @escaping () -> Void) {
        self.entries = entries
        self.hidden = hidden
        self.canRestore = canRestore
        self.setVisible = setVisible
        self.move = move
        self.restore = restore
    }

    public var body: some View {
        Section {
            // One form row: a grouped form on the Mac doesn't reorder its own rows.
            VStack(spacing: 0) {
                ForEach(entries) { row($0) }
                    .reorderable()
            }
            .reorderContainer(for: SmartEntry.self) { difference in
                guard let id = difference.sources.first else { return }
                switch difference.destination.position {
                case .before(let target): move(id, target)
                case .end: move(id, nil)
                }
            }
            Button("Restore Default Entries", action: restore)
                .disabled(!canRestore)
                .accessibilityIdentifier("PreRestoreDefaultEntries")
        } header: {
            Text("Pinned Entries in This Workspace")
        } footer: {
            Text("Drag to change the order. Turning an entry off only hides its sidebar row; opening the entry shows it again. Restore Default Entries brings back built-in entries you hid or unpinned, in their original order.")
                .font(.caption)
                .foregroundStyle(.paneSecondary)
        }
    }

    private func row(_ entry: SmartEntry) -> some View {
        let index = entries.firstIndex { $0.id == entry.id } ?? 0
        return HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.paneTertiary)
                .accessibilityHidden(true)
            SmartEntryIcon(entry: entry, isInPane: false, emphasized: false)
                .accessibilityHidden(true)
            Text(entry.title)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            moveButton(entry, up: true, target: index > 0 ? entries[index - 1].id : nil)
                .disabled(index == 0)
            moveButton(entry, up: false, target: index + 2 < entries.count ? entries[index + 2].id : nil)
                .disabled(index == entries.count - 1)
            Toggle("Show \(entry.title) in Sidebar", isOn: Binding(
                get: { !hidden.contains(entry.id) },
                set: { setVisible(entry, $0) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            #if os(macOS)
            .controlSize(.mini)
            #endif
        }
        #if os(iOS)
        .frame(minHeight: 44)
        #else
        .frame(minHeight: 30)
        #endif
        .contentShape(Rectangle())
    }

    private func moveButton(_ entry: SmartEntry, up: Bool, target: SmartEntry.ID?) -> some View {
        Button { move(entry.id, target) } label: {
            Image(systemName: up ? "chevron.up" : "chevron.down")
        }
        .rowButtonStyle()
        .accessibilityLabel("Move \(entry.title) \(up ? "Up" : "Down")")
        .help(up ? "Move Up" : "Move Down")
    }
}
