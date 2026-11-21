import AppKit
import EditorCore
import SwiftUI
import UniformTypeIdentifiers

/// Smart entries dragged from the sidebar to a view carry their ID under this type, which is
/// private to Pre: `NSTextView` accepts plain-text drops itself and would insert the ID.
extension UTType {
    static let preSmartEntry = UTType(exportedAs: "com.pre.smart-entry", conformingTo: .data)
}

/// The main area as its split tree. Splits use `HSplitView`/`VSplitView`, so dividers are
/// draggable; the proportions are not saved yet (each split starts equal).
struct MainAreaTree: View {
    @ObservedObject var model: WorkspaceWindowModel

    var body: some View {
        if let root = model.layout.root {
            SplitNodeView(node: root, model: model, isOnlyView: model.layout.leaves.count == 1)
        } else {
            GeometryReader { proxy in
                MainArea(entry: nil, model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .overlay {
                        if model.dropTarget != nil {
                            Rectangle().fill(Color.accentColor.opacity(0.22)).allowsHitTesting(false)
                        }
                    }
                    .onDrop(of: [.preSmartEntry], delegate: ViewDropDelegate(view: nil, size: proxy.size, model: model))
            }
        }
    }
}

private struct SplitNodeView: View {
    let node: MainAreaLayout.Node
    @ObservedObject var model: WorkspaceWindowModel
    let isOnlyView: Bool

    var body: some View {
        switch node {
        case let .leaf(view, entry):
            ViewLeaf(view: view, entry: model.entry(id: entry), model: model, showsHeader: !isOnlyView)
                .id(view)
        case let .split(axis, first, second):
            if axis == .horizontal {
                HSplitView {
                    SplitNodeView(node: first, model: model, isOnlyView: false)
                    SplitNodeView(node: second, model: model, isOnlyView: false)
                }
            } else {
                VSplitView {
                    SplitNodeView(node: first, model: model, isOnlyView: false)
                    SplitNodeView(node: second, model: model, isOnlyView: false)
                }
            }
        }
    }
}

/// One view: a small header naming its entry (emphasized with an accent line while focused),
/// the entry's content, and the drop-zone highlight while a sidebar entry is dragged over it.
private struct ViewLeaf: View {
    let view: MainAreaLayout.ViewID
    let entry: SmartEntry?
    @ObservedObject var model: WorkspaceWindowModel
    let showsHeader: Bool

    private var isFocused: Bool { model.layout.focusedView == view }

    var body: some View {
        GeometryReader { proxy in
            VStack(spacing: 0) {
                if showsHeader { header }
                MainArea(entry: entry, model: model)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .contentShape(Rectangle())
            .overlay { dropHighlight(size: proxy.size) }
            .onDrop(of: [.preSmartEntry], delegate: ViewDropDelegate(view: view, size: proxy.size, model: model))
        }
        // Clicks inside AppKit content (the text view) don't reach SwiftUI gestures.
        .background(FocusOnClick { model.focusView(view) })
    }

    private var header: some View {
        HStack(spacing: 5) {
            if let entry {
                Image(systemName: entry.kind.symbolName)
                Text(entry.title).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
        }
        .font(.caption.weight(isFocused ? .semibold : .regular))
        .foregroundStyle(isFocused ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
        .padding(.horizontal, 8)
        .frame(height: 22)
        .background(.bar)
        .overlay(alignment: .top) {
            Rectangle().fill(Color.accentColor).frame(height: 2).opacity(isFocused ? 1 : 0)
        }
        .overlay(alignment: .bottom) { Divider() }
        .contentShape(Rectangle())
        .onTapGesture { model.focusView(view) }
    }

    @ViewBuilder
    private func dropHighlight(size: CGSize) -> some View {
        if let target = model.dropTarget, target.view == view {
            let half = CGSize(width: size.width / 2, height: size.height / 2)
            let rect: CGRect = switch target.zone {
            case .replace: CGRect(origin: .zero, size: size)
            case .split(.left): CGRect(origin: .zero, size: CGSize(width: half.width, height: size.height))
            case .split(.right): CGRect(origin: CGPoint(x: half.width, y: 0), size: CGSize(width: half.width, height: size.height))
            case .split(.top): CGRect(origin: .zero, size: CGSize(width: size.width, height: half.height))
            case .split(.bottom): CGRect(origin: CGPoint(x: 0, y: half.height), size: CGSize(width: size.width, height: half.height))
            }
            Rectangle()
                .fill(Color.accentColor.opacity(0.22))
                .overlay { Rectangle().strokeBorder(Color.accentColor, lineWidth: 2) }
                .frame(width: rect.width, height: rect.height)
                .position(x: rect.midX, y: rect.midY)
                .allowsHitTesting(false)
        }
    }
}

private struct ViewDropDelegate: DropDelegate {
    let view: MainAreaLayout.ViewID?
    let size: CGSize
    let model: WorkspaceWindowModel

    func validateDrop(info: DropInfo) -> Bool { return info.hasItemsConforming(to: [.preSmartEntry]) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let zone = DropZone.zone(at: info.location, in: size)
        if model.dropTarget?.view != view || model.dropTarget?.zone != zone {
            model.dropTarget = (view, zone)
        }
        return DropProposal(operation: .copy)
    }

    func dropExited(info: DropInfo) {
        if model.dropTarget?.view == view { model.dropTarget = nil }
    }

    func performDrop(info: DropInfo) -> Bool {
        let zone = DropZone.zone(at: info.location, in: size)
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
