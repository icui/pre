import EditorCore
import SwiftUI

/// Settings › Sidebar › Pinned Entries controls the visibility and order of workspace tools.
public struct PinnedEntriesSection: View {
    /// Finds the section in the Settings filter.
    public static let keywords = ["pinned entries", "permanent entries", "sidebar", "hide", "show", "sort", "order", "restore default entries"]

    let entries: [SmartEntry]
    let changed: Set<SmartEntry.ID>
    let hidden: Set<SmartEntry.ID>
    let pins: SidebarPins
    let setVisible: (SmartEntry, Bool) -> Void
    /// Moves an entry before another one, or to the end.
    let move: (SmartEntry.ID, SmartEntry.ID?) -> Void
    let restore: (SmartEntry?) -> Void

    public init(defaults: [SmartEntry], pins: SidebarPins, hidden: Set<SmartEntry.ID>,
                setVisible: @escaping (SmartEntry, Bool) -> Void,
                move: @escaping (SmartEntry.ID, SmartEntry.ID?) -> Void, restore: @escaping (SmartEntry?) -> Void) {
        let entries = pins.settingsEntries(defaults)
        self.entries = entries
        self.changed = Set(zip(entries, defaults).compactMap { entry, original in
            let moved = !pins.order.isEmpty && entry.id != original.id
            let overridden = pins.pinned.contains(entry.id) || pins.unpinned.contains(entry.id)
            return moved || overridden || (entry.isPersistent && hidden.contains(entry.id)) ? entry.id : nil
        })
        self.hidden = hidden
        self.pins = pins
        self.setVisible = setVisible
        self.move = move
        self.restore = restore
    }

    public var body: some View {
        Section {
            let byID = Dictionary(entries.map { ($0.id, $0) }) { first, _ in first }
            SortableRows(ids: entries.map(\.id), title: { byID[$0]?.title ?? "" }, move: move) { id in
                if let entry = byID[id] {
                    SmartEntryIcon(entry: entry, isInPane: false, emphasized: false)
                    Text(entry.title)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            } trailing: { id in
                if let entry = byID[id] { controls(entry) }
            }
            Button("Restore Default Entries") { restore(nil) }
                .disabled(changed.isEmpty)
                .accessibilityIdentifier("PreRestoreDefaultEntries")
        } header: {
            Text("Pinned Entries")
        } footer: {
            Text("Drag to reorder. Turn off a default entry to hide it until you open it again. Turning off an optional entry unpins it.")
                .font(.caption)
                .foregroundStyle(.paneSecondary)
        }
    }

    @ViewBuilder private func controls(_ entry: SmartEntry) -> some View {
        if changed.contains(entry.id) {
            Button("Reset") { restore(entry) }
                .controlSize(.small)
                .rowButtonStyle()
                .accessibilityLabel("Reset \(entry.title)")
        }
        Toggle("Show \(entry.title) in Sidebar", isOn: Binding(
            get: { pins.isPersistent(entry, hasMainFolder: true) && !hidden.contains(entry.id) },
            set: { setVisible(entry, $0) }
        ))
        .labelsHidden()
        .toggleStyle(.switch)
        #if os(macOS)
        .controlSize(.mini)
        #endif
    }
}
