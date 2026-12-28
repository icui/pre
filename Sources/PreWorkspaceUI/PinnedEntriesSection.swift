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
            VStack(spacing: 0) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    sortableRow(entry, at: index)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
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

    #if os(macOS)
    private let rowHeight: CGFloat = 32
    #else
    private let rowHeight: CGFloat = 48
    #endif

    private struct Drag {
        let id: SmartEntry.ID
        let translation: CGFloat
    }

    @GestureState private var drag: Drag?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func position(from index: Int, translation: CGFloat) -> CGFloat {
        min(max(CGFloat(index) + translation / rowHeight, 0), CGFloat(entries.count - 1))
    }

    private func reorder(_ entry: SmartEntry) -> some Gesture {
        // A local gesture never starts a system drag session or exports a window.
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .updating($drag) { value, state, _ in
                state = Drag(id: entry.id, translation: value.translation.height)
            }
            .onEnded { value in
                guard let source = entries.firstIndex(where: { $0.id == entry.id }) else { return }
                let destination = Int(position(from: source, translation: value.translation.height).rounded())
                place(entry, from: source, at: destination)
            }
    }

    private func place(_ entry: SmartEntry, from source: Int, at destination: Int) {
        guard destination != source, entries.indices.contains(destination) else { return }
        let before = destination > source ? destination + 1 : destination
        move(entry.id, before < entries.count ? entries[before].id : nil)
    }

    private func offset(at index: Int) -> CGFloat {
        guard let drag, let source = entries.firstIndex(where: { $0.id == drag.id }) else { return 0 }
        let slot = position(from: source, translation: drag.translation)
        if index == source { return (slot - CGFloat(source)) * rowHeight }
        let destination = Int(slot.rounded())
        if index > source && index <= destination { return -rowHeight }
        if index < source && index >= destination { return rowHeight }
        return 0
    }

    private func sortableRow(_ entry: SmartEntry, at index: Int) -> some View {
        let lifted = drag?.id == entry.id
        let shift = offset(at: index)
        return HStack(spacing: 8) {
            HStack(spacing: 8) {
                #if os(macOS)
                Image(systemName: "line.3.horizontal")
                    .foregroundStyle(.paneTertiary)
                #endif
                SmartEntryIcon(entry: entry, isInPane: false, emphasized: false)
                Text(entry.title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .frame(height: rowHeight)
            .contentShape(Rectangle())
            #if os(macOS)
            .gesture(reorder(entry))
            #endif
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(entry.title)
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: place(entry, from: index, at: index + 1)
                case .decrement: place(entry, from: index, at: index - 1)
                @unknown default: break
                }
            }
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
            #if os(iOS)
            Image(systemName: "line.3.horizontal")
                .foregroundStyle(.paneSecondary)
                .frame(width: 44, height: rowHeight)
                .contentShape(Rectangle())
                .highPriorityGesture(reorder(entry))
                .accessibilityHidden(true)
            #endif
        }
        .padding(.horizontal, 6)
        .background(lifted ? PaneColors.cardBackground : .clear, in: RoundedRectangle(cornerRadius: 7))
        .overlay {
            if lifted { RoundedRectangle(cornerRadius: 7).strokeBorder(Color.accentColor.opacity(0.5)) }
        }
        .zIndex(lifted ? 1 : 0)
        .offset(y: shift)
        .animation(lifted || reduceMotion ? nil : Motion.spring, value: shift)
    }
}
