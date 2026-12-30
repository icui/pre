import SwiftUI

/// Rows that drag into order, each with its own trailing controls. Shared by Settings › Sidebar ›
/// Pinned Entries and the Customize sheets.
struct SortableRows<ID: Hashable, Label: View, Trailing: View>: View {
    let ids: [ID]
    let title: (ID) -> String
    /// Whether a row can be dragged. Non-movable rows stay put unless another row drags past them.
    var isMovable: (ID) -> Bool = { _ in true }
    /// Moves a row before another one, or to the end.
    let move: (ID, ID?) -> Void
    @ViewBuilder let label: (ID) -> Label
    @ViewBuilder let trailing: (ID) -> Trailing

    private struct Drag {
        let id: ID
        let translation: CGFloat
    }

    @GestureState private var drag: Drag?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var rowHeight: CGFloat { SortableRowMetrics.height }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(ids.enumerated()), id: \.element) { index, id in
                row(id, at: index)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func position(from index: Int, translation: CGFloat) -> CGFloat {
        min(max(CGFloat(index) + translation / rowHeight, 0), CGFloat(ids.count - 1))
    }

    private func reorder(_ id: ID) -> some Gesture {
        // A local gesture never starts a system drag session or exports a window.
        DragGesture(minimumDistance: 3, coordinateSpace: .global)
            .updating($drag) { value, state, _ in
                state = Drag(id: id, translation: value.translation.height)
            }
            .onEnded { value in
                guard let source = ids.firstIndex(of: id) else { return }
                place(id, from: source, at: Int(position(from: source, translation: value.translation.height).rounded()))
            }
    }

    private func place(_ id: ID, from source: Int, at destination: Int) {
        guard destination != source, ids.indices.contains(destination) else { return }
        let before = destination > source ? destination + 1 : destination
        move(id, before < ids.count ? ids[before] : nil)
    }

    private func offset(at index: Int) -> CGFloat {
        guard let drag, let source = ids.firstIndex(of: drag.id) else { return 0 }
        let slot = position(from: source, translation: drag.translation)
        if index == source { return (slot - CGFloat(source)) * rowHeight }
        let destination = Int(slot.rounded())
        if index > source && index <= destination { return -rowHeight }
        if index < source && index >= destination { return rowHeight }
        return 0
    }

    private func row(_ id: ID, at index: Int) -> some View {
        let movable = isMovable(id)
        let lifted = drag?.id == id
        let shift = offset(at: index)
        return Group {
            if movable {
                HStack(spacing: 8) {
                    HStack(spacing: 8) {
                        #if os(macOS)
                        SortableRowHandle()
                        #endif
                        label(id)
                        Spacer(minLength: 0)
                    }
                    .frame(height: rowHeight)
                    .contentShape(Rectangle())
                    #if os(macOS)
                    .gesture(reorder(id))
                    #endif
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(title(id))
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: place(id, from: index, at: index + 1)
                        case .decrement: place(id, from: index, at: index - 1)
                        @unknown default: break
                        }
                    }
                    trailing(id)
                    #if os(iOS)
                    SortableRowHandle()
                        .contentShape(Rectangle())
                        .highPriorityGesture(reorder(id))
                        .accessibilityHidden(true)
                    #endif
                }
            } else {
                label(id)
                    .frame(maxWidth: .infinity)
                    .frame(height: rowHeight)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(title(id))
            }
        }
        .padding(.horizontal, SortableRowMetrics.inset)
        .background(lifted ? PaneColors.cardBackground : .clear, in: RoundedRectangle(cornerRadius: 7))
        .overlay {
            if lifted { RoundedRectangle(cornerRadius: 7).strokeBorder(Color.accentColor.opacity(0.5)) }
        }
        .zIndex(lifted ? 1 : 0)
        .offset(y: shift)
        .animation(lifted || reduceMotion ? nil : Motion.spring, value: shift)
    }
}

enum SortableRowMetrics {
    #if os(macOS)
    static let height: CGFloat = 32
    #else
    static let height: CGFloat = 48
    #endif
    static let inset: CGFloat = 6
}

/// The grip that marks a row as movable.
struct SortableRowHandle: View {
    var body: some View {
        Image(systemName: "line.3.horizontal")
            #if os(macOS)
            .foregroundStyle(.paneTertiary)
            #else
            .foregroundStyle(.paneSecondary)
            .frame(width: 44, height: SortableRowMetrics.height)
            #endif
    }
}
