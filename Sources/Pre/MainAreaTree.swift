import AppKit
import EditorCore
import SwiftUI
import UniformTypeIdentifiers

/// Smart entries dragged from the sidebar to a view carry their ID under this type, which is
/// private to Pre: `NSTextView` accepts plain-text drops itself and would insert the ID.
extension UTType {
    static let preSmartEntry = UTType(exportedAs: "com.pre.smart-entry", conformingTo: .data)
}

/// Lay out stable sibling cards from the saved split tree. Splitting beside an editor
/// changes its rectangle without recreating its AppKit host.
struct MainAreaTree: View {
    @ObservedObject var model: WorkspaceWindowModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var sizes = DividerSizes()

    var body: some View {
        GeometryReader { proxy in
            let geometry = SplitGeometry(root: model.layout.root, size: proxy.size, fractions: sizes.fractions)
            ZStack(alignment: .topLeading) {
                if geometry.panes.isEmpty {
                    MainArea(entry: nil, model: model)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .contentShape(Rectangle())
                        .overlay {
                            if model.dropTarget != nil {
                                Rectangle().fill(ViewLeaf.dropFill).allowsHitTesting(false)
                            }
                        }
                        .onDrop(of: [.preSmartEntry], delegate: ViewDropDelegate(view: nil, size: proxy.size, model: model))
                }
                ForEach(geometry.panes) { pane in
                    ViewLeaf(view: pane.id, entry: model.entry(id: pane.entry), model: model)
                        .frame(width: pane.frame.width, height: pane.frame.height)
                        .position(x: pane.frame.midX, y: pane.frame.midY)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.94).combined(with: .opacity))
                }
                ForEach(geometry.dividers) { divider in
                    Color.clear
                        .frame(width: divider.frame.width, height: divider.frame.height)
                        .contentShape(Rectangle())
                        .pointerStyle(divider.horizontal ? .columnResize : .rowResize)
                        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("splitArea"))
                            .onChanged { sizes.fractions[divider.id] = divider.fraction(at: $0.location) })
                        .accessibilityElement()
                        .accessibilityLabel(divider.horizontal ? "Horizontal split divider" : "Vertical split divider")
                        .accessibilityAdjustableAction { direction in
                            let center = CGPoint(x: divider.frame.midX, y: divider.frame.midY)
                            sizes.fractions[divider.id] = divider.fraction(at: center) + (direction == .increment ? 0.05 : -0.05)
                        }
                        .position(x: divider.frame.midX, y: divider.frame.midY)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .coordinateSpace(name: "splitArea")
            .animation(reduceMotion ? nil : Motion.layout, value: model.layout.root)
            .onChange(of: geometry.dividers.map(\.id)) { _, ids in
                sizes.fractions = sizes.fractions.filter { ids.contains($0.key) }
            }
        }
        .padding(10)
        .background(Color(nsColor: .underPageBackgroundColor))
    }
}

private final class DividerSizes: ObservableObject {
    @Published var fractions: [SplitGeometry.Divider.ID: CGFloat] = [:]
}

private struct ViewLeaf: View {
    let view: MainAreaLayout.ViewID
    let entry: SmartEntry?
    @ObservedObject var model: WorkspaceWindowModel

    static let dropFill = Color.accentColor.opacity(0.22)

    var body: some View {
        GeometryReader { proxy in
            EntryCard(entry: entry, isPopup: false, fraction: 1, size: proxy.size, fullSize: proxy.size,
                      close: { model.closeView(view) })
                .overlay {
                    if model.layout.focusedView == view, model.layout.leaves.count > 1 {
                        RoundedRectangle(cornerRadius: PopupMetrics.cornerRadius)
                            .strokeBorder(Color.accentColor.opacity(0.65), lineWidth: 1)
                            .allowsHitTesting(false)
                    }
                }
                .contentShape(Rectangle())
                .overlay { dropHighlight(size: proxy.size).clipShape(.rect(cornerRadius: PopupMetrics.cornerRadius)) }
                .onDrop(of: [.preSmartEntry], delegate: ViewDropDelegate(view: view, size: proxy.size, model: model))
        }
        .background(FocusOnClick { model.focusView(view) })
    }

    @ViewBuilder
    private func dropHighlight(size: CGSize) -> some View {
        if let target = model.dropTarget, target.view == view {
            let bounds = CGRect(origin: .zero, size: size)
            let rect: CGRect = switch target.zone {
            case .replace: bounds
            case let .split(edge):
                // Top-left origin, so the top edge is `minYEdge`.
                bounds.divided(atDistance: edge == .left || edge == .right ? size.width / 2 : size.height / 2,
                               from: edge.rectEdge).slice
            }
            Rectangle()
                .fill(Self.dropFill)
                .overlay { Rectangle().strokeBorder(Color.accentColor, lineWidth: 2) }
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .allowsHitTesting(false)
        }
    }
}

private extension MainAreaLayout.Edge {
    var rectEdge: CGRectEdge {
        switch self {
        case .left: .minXEdge
        case .right: .maxXEdge
        case .top: .minYEdge
        case .bottom: .maxYEdge
        }
    }
}

private struct ViewDropDelegate: DropDelegate {
    let view: MainAreaLayout.ViewID?
    let size: CGSize
    let model: WorkspaceWindowModel

    func validateDrop(info: DropInfo) -> Bool { return info.hasItemsConforming(to: [.preSmartEntry]) }

    /// The dragged entry, read from the drag pasteboard: the drop's item providers only load
    /// asynchronously, too late for the hover highlight.
    private var draggedEntry: SmartEntry.ID? {
        NSPasteboard(name: .drag).data(forType: .init(UTType.preSmartEntry.identifier))
            .flatMap { String(data: $0, encoding: .utf8) }
    }

    private func zone(_ info: DropInfo) -> DropZone {
        guard let view else { return DropZone.zone(at: info.location, in: size) }
        return DropZone.zone(dragging: draggedEntry, over: view, in: model.layout, at: info.location, size: size)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let zone = zone(info)
        if model.dropTarget?.view != view || model.dropTarget?.zone != zone {
            model.dropTarget = (view, zone)
        }
        return DropProposal(operation: .copy)
    }

    func dropExited(info: DropInfo) {
        if model.dropTarget?.view == view { model.dropTarget = nil }
    }

    func performDrop(info: DropInfo) -> Bool {
        let zone = zone(info)
        model.dropTarget = nil
        guard let provider = info.itemProviders(for: [.preSmartEntry]).first else { return false }
        let view = view
        let model = model
        provider.loadDataRepresentation(forTypeIdentifier: UTType.preSmartEntry.identifier) { data, _ in
            guard let data, let id = String(data: data, encoding: .utf8) else { return }
            DispatchQueue.main.async { model.drop(entryID: id, on: view, zone: zone) }
        }
        return true
    }
}

/// Reports a left mouse-down inside its bounds without consuming it, so clicking in any
/// content (including AppKit text views) focuses the view.
private struct FocusOnClick: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.action = action
        return view
    }

    func updateNSView(_ view: MonitorView, context: Context) { view.action = action }

    final class MonitorView: NSView {
        var action: (() -> Void)?
        nonisolated(unsafe) private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                MainActor.assumeIsolated {
                    if let self, let window = self.window, event.window === window {
                        let point = self.convert(event.locationInWindow, from: nil)
                        if self.bounds.contains(point) { self.action?() }
                    }
                }
                return event
            }
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}

/// View › Open to the Right/Left/Above/Below and Close View.
struct ViewCommands: Commands {
    @FocusedObject private var window: WorkspaceWindowModel?

    var body: some Commands {
        CommandGroup(after: .sidebar) {
            Divider()
            // The split sides live in the sidebar row's context menu: the selected entry is
            // always the focused view's, so splitting it from here would do nothing.
            // No shortcut: ⌘W closes the window, and the obvious neighbors are taken.
            Button("Close View") { window?.closeView() }
                .disabled(window?.layout.focusedView == nil)
        }
    }

    static let sides: [(title: String, edge: MainAreaLayout.Edge)] = [
        ("Open to the Right", .right), ("Open to the Left", .left),
        ("Open Above", .top), ("Open Below", .bottom),
    ]
}
