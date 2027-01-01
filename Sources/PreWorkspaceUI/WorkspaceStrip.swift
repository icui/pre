import EditorCore
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Colors that keep a white icon and name readable.
public enum WorkspaceColor: String, Codable, CaseIterable, Sendable {
    case blue, green, purple, orange, pink, teal, indigo, red

    var color: Color {
        switch self {
        case .blue: .blue
        case .green: .green
        case .purple: .purple
        case .orange: .orange
        case .pink: .pink
        case .teal: .teal
        case .indigo: .indigo
        case .red: .red
        }
    }
}

enum WorkspaceIcon {
    static let main = "house"
    /// Every one has a `.fill` variant. New workspaces take the first unused one.
    static let all = ["hammer", "sparkles", "ladybug", "paintbrush", "bolt", "shippingbox", "flag", "star",
                      "heart", "leaf", "flame", "book", "doc.text", "bubble.left", "wrench.and.screwdriver", "gearshape",
                      "lightbulb", "puzzlepiece", "gamecontroller", "camera", "cart", "paperplane", main]
}

enum StripMetrics {
    #if os(iOS)
    static let height: CGFloat = 38
    static let collapsed: CGFloat = 56
    static let gap: CGFloat = 8
    static let padding: CGFloat = 18
    static let spacing: CGFloat = 7
    static let icon: CGFloat = 17
    static let dot: CGFloat = 7
    static let font = Font.body.weight(.medium)
    static var nativeFont: UIFont { .systemFont(ofSize: UIFont.preferredFont(forTextStyle: .body).pointSize, weight: .medium) }
    #else
    static let height: CGFloat = 28
    static let collapsed: CGFloat = 38
    static let gap: CGFloat = 6
    static let padding: CGFloat = 12
    static let spacing: CGFloat = 5
    static let icon: CGFloat = 13
    static let dot: CGFloat = 6
    static let font = Font.body.weight(.medium)
    static var nativeFont: NSFont { .systemFont(ofSize: NSFont.preferredFont(forTextStyle: .body).pointSize, weight: .medium) }
    #endif

    /// Room for the icon, which varies a little by symbol.
    static var iconWidth: CGFloat { icon * 1.4 }

    static func textWidth(_ name: String) -> CGFloat {
        ceil((name as NSString).size(withAttributes: [.font: nativeFont]).width) + 1
    }
}

/// Where each pill is for the switcher's current position.
private struct StripLayout {
    var x: [CGFloat] = []
    var widths: [CGFloat] = []
    var expandedText: [CGFloat] = []
    /// Where the menu’s pill is, after the workspaces.
    var moreX: CGFloat = 0
    var total: CGFloat = 0
    var scroll: CGFloat = 0

    init(names: [String], expansions: [CGFloat], width: CGFloat) {
        typealias M = StripMetrics
        let others = CGFloat(names.count) * (M.collapsed + M.gap)
        // The selected pill fills the strip, always leaving room for part of a neighbor.
        let limit = max(width - M.collapsed - M.gap, M.collapsed)
        let chrome = 2 * M.padding + M.iconWidth + M.spacing
        var center: CGFloat = 0, weight: CGFloat = 0
        for (index, (name, expansion)) in zip(names, expansions).enumerated() {
            let full = min(max(M.textWidth(name) + chrome, width - others), limit)
            let pill = M.collapsed + (full - M.collapsed) * expansion
            x.append(total)
            widths.append(pill)
            expandedText.append(max(min(M.textWidth(name), full - chrome), 0))
            // The menu can't be selected, so the last workspace brings it fully into view.
            let trailing = index == names.count - 1 ? M.gap + M.collapsed : 0
            center += (total + (pill + trailing) / 2) * expansion
            weight += expansion
            total += pill + M.gap
        }
        moreX = total
        total += M.collapsed
        if weight > 0 { scroll = min(max(center / weight - width / 2, 0), max(total - width, 0)) }
    }
}

/// The project's workspaces as in Mail's categories: the selected one shows its icon and name in its color,
/// the others their icon. Tap one, or swipe across the strip. `more` is the last pill and moves with the rest.
struct WorkspaceStrip<Model: CheckoutModel, More: View>: View {
    @ObservedObject var group: ProjectWorkspaces<Model>
    @ObservedObject var switcher: WorkspaceSwitcher
    let edit: (ProjectWorkspaces<Model>.Item) -> Void
    let delete: (ProjectWorkspaces<Model>.Item) -> Void
    let more: More

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let items = group.items
            let layout = StripLayout(names: items.map(\.name), expansions: items.map { switcher.expansion($0.id) }, width: width)
            ZStack(alignment: .leading) {
                Color.clear
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    pill(item, width: layout.widths[index], text: layout.expandedText[index])
                        .offset(x: layout.x[index] - layout.scroll + switcher.pull)
                }
                more.offset(x: layout.moreX - layout.scroll + switcher.pull)
            }
            .frame(width: width, height: StripMetrics.height, alignment: .leading)
            .mask { edges(leading: layout.scroll, trailing: layout.total - width - layout.scroll) }
            .contentShape(Rectangle())
            .modifier(StripSwipe(distance: max(width * 0.6, 100), switcher: switcher,
                                 ids: { group.items.map(\.id) }, select: { group.activate($0) }))
        }
        .frame(height: StripMetrics.height)
        .disabled(group.working)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Workspaces")
        .accessibilityAddTraits(.isTabBar)
    }

    /// Pills fade out where more of the strip continues.
    private func edges(leading: CGFloat, trailing: CGFloat) -> some View {
        HStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(1 - min(max(leading / 16, 0), 1)), .black], startPoint: .leading, endPoint: .trailing)
                .frame(width: 14)
            Color.black
            LinearGradient(colors: [.black, .black.opacity(1 - min(max(trailing / 16, 0), 1))], startPoint: .leading, endPoint: .trailing)
                .frame(width: 14)
        }
    }

    private func pill(_ item: ProjectWorkspaces<Model>.Item, width: CGFloat, text: CGFloat) -> some View {
        let expansion = switcher.expansion(item.id)
        let isSelected = group.selected == item.id
        let isUnread = !isSelected && group.isUnread(item.id)
        return Button {
            if !switcher.ignoresTaps { group.activate(item.id) }
        } label: {
            HStack(spacing: StripMetrics.spacing * expansion) {
                PillIcon(symbol: group.symbol(item), isUnread: isUnread)
                Text(item.name)
                    .font(StripMetrics.font)
                    .lineLimit(1)
                    .frame(width: text, alignment: .leading)
                    // The name keeps its size and is uncovered as the pill grows.
                    .frame(width: text * expansion, alignment: .leading)
                    .clipped()
                    .opacity(expansion * expansion)
            }
            .foregroundStyle(Color.secondary.mix(with: .white, by: expansion))
            .frame(width: width, height: StripMetrics.height)
            .background {
                Capsule().fill(.fill.tertiary)
                Capsule().fill(group.color(item).color).opacity(expansion)
            }
            .clipShape(Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(PillButtonStyle())
        #if os(iOS)
        .contentShape([.contextMenuPreview, .hoverEffect], Capsule())
        .hoverEffect(.highlight)
        #endif
        .help(group.title(item))
        .contextMenu {
            Button("Edit Workspace…", systemImage: "pencil") { edit(item) }
            if item.id != group.items.first?.id {
                Button("Delete Workspace…", systemImage: "trash", role: .destructive) { delete(item) }
            }
        }
        .accessibilityLabel(group.title(item))
        .accessibilityValue(isUnread ? "Unread" : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct PillIcon: View {
    let symbol: String
    let isUnread: Bool

    var body: some View {
        Image(systemName: symbol)
            .symbolVariant(.fill)
            .font(.system(size: StripMetrics.icon, weight: .medium))
            .frame(width: StripMetrics.iconWidth)
            .overlay(alignment: .topTrailing) {
                if isUnread {
                    // Cut a ring out of the icon, as Mail does, so the dot reads on its own.
                    Circle().fill(.black)
                        .frame(width: StripMetrics.dot + 3, height: StripMetrics.dot + 3)
                        .blendMode(.destinationOut)
                        .overlay { Circle().frame(width: StripMetrics.dot, height: StripMetrics.dot) }
                        .offset(x: 2, y: -2)
                }
            }
            .compositingGroup()
    }
}

private struct PillButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.7 : 1)
            .animation(.easeOut(duration: configuration.isPressed ? 0.05 : 0.2), value: configuration.isPressed)
    }
}

/// Swiping across the strip. Rows and panes keep their own sideways swipes.
private struct StripSwipe: ViewModifier {
    let distance: CGFloat
    let switcher: WorkspaceSwitcher
    let ids: () -> [UUID]
    let select: (UUID) -> Void

    func body(content: Content) -> some View {
        #if os(iOS)
        content.gesture(StripPan(swipe: self))
        #else
        content.background { StripScroll(swipe: self) }
        #endif
    }

    @MainActor func began() { switcher.beginSwipe(in: ids()) }
    @MainActor func moved(_ translation: CGFloat) { switcher.swipe(translation, distance: distance) }
    @MainActor func ended(velocity: CGFloat, cancelled: Bool) {
        if let id = switcher.endSwipe(velocity: velocity, distance: distance, cancelled: cancelled) { select(id) }
    }
}

#if os(iOS)
/// One finger, or two on a trackpad.
private struct StripPan: UIGestureRecognizerRepresentable {
    let swipe: StripSwipe

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.allowedScrollTypesMask = .continuous
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        switch pan.state {
        case .began:
            swipe.began()
            swipe.moved(pan.translation(in: pan.view).x)
        case .changed: swipe.moved(pan.translation(in: pan.view).x)
        case .ended: swipe.ended(velocity: pan.velocity(in: pan.view).x, cancelled: false)
        case .cancelled, .failed: swipe.ended(velocity: 0, cancelled: true)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y)
        }

        /// Over the strip, this comes before the swipe that hides the sidebar.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                               shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer
        }
    }
}
#else
/// Two fingers on a trackpad. SwiftUI has no scroll gesture on the Mac, and the pills would take the events first.
private struct StripScroll: NSViewRepresentable {
    let swipe: StripSwipe

    func makeNSView(context: Context) -> Anchor { Anchor() }
    func updateNSView(_ view: Anchor, context: Context) { view.swipe = swipe }
    static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.stop() }

    final class Anchor: NSView {
        var swipe: StripSwipe?
        private var monitor: Any?
        private var translation: CGPoint = .zero
        private var velocity: CGFloat = 0
        private var lastTime: TimeInterval = 0
        /// Nil until the fingers pick a direction.
        private var isHorizontal: Bool?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                MainActor.assumeIsolated { self?.handle(event) == true } ? nil : event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            if isHorizontal == true { swipe?.ended(velocity: 0, cancelled: true) }
            isHorizontal = nil
        }

        /// True when the strip used the event.
        private func handle(_ event: NSEvent) -> Bool {
            guard event.window === window else { return false }
            let isInside = bounds.contains(convert(event.locationInWindow, from: nil))
            if event.phase.contains(.began) {
                guard isInside else { return false }
                translation = .zero
                velocity = 0
                lastTime = event.timestamp
                isHorizontal = nil
            }
            if !event.momentumPhase.isEmpty { return isInside }
            guard isInside || isHorizontal == true, !event.phase.isEmpty else { return false }
            // Follow the fingers: only with natural scrolling do the deltas already do that.
            let sign: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
            let deltaX = sign * event.scrollingDeltaX
            translation.x += deltaX
            translation.y += sign * event.scrollingDeltaY
            if isHorizontal == nil, max(abs(translation.x), abs(translation.y)) > 3 {
                isHorizontal = abs(translation.x) > abs(translation.y)
                if isHorizontal == true { swipe?.began() }
            }
            guard isHorizontal == true else { return false }
            if event.phase.contains(.changed) || event.phase.contains(.began) {
                let elapsed = event.timestamp - lastTime
                if elapsed > 0 { velocity = velocity * 0.4 + deltaX / elapsed * 0.6 }
                lastTime = event.timestamp
                swipe?.moved(translation.x)
            }
            if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                isHorizontal = nil
                // Fingers that stopped before lifting aren't a flick.
                swipe?.ended(velocity: event.timestamp - lastTime > 0.1 ? 0 : velocity, cancelled: event.phase.contains(.cancelled))
            }
            return true
        }
    }
}
#endif

/// Name, color and icon, and the branch for a new workspace.
@MainActor final class WorkspaceDraft: ObservableObject, Identifiable {
    /// Nil for a new workspace.
    let id: UUID?
    @Published var branch = ""
    @Published var name: String
    @Published var symbol: String
    @Published var color: WorkspaceColor

    init(id: UUID?, name: String, symbol: String, color: WorkspaceColor) {
        self.id = id
        self.name = name
        self.symbol = symbol
        self.color = color
    }

    var trimmedBranch: String { branch.trimmingCharacters(in: .whitespacesAndNewlines) }
    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    var isComplete: Bool { id == nil ? !trimmedBranch.isEmpty : !trimmedName.isEmpty }
}

struct WorkspaceEditor: View {
    @ObservedObject var draft: WorkspaceDraft
    let save: () -> Void
    @Environment(\.dismiss) private var dismiss

    private var title: String { draft.id == nil ? "New Workspace" : "Edit Workspace" }

    var body: some View {
        #if os(iOS)
        NavigationStack { form.navigationTitle(title).navigationBarTitleDisplayMode(.inline) }
        #else
        form.frame(width: 400).fixedSize(horizontal: false, vertical: true)
        #endif
    }

    private var form: some View {
        Form {
            if draft.id == nil {
                Section {
                    TextField("Branch", text: $draft.branch)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                    TextField("Name (optional)", text: $draft.name)
                } footer: { Text("Enter an existing branch or a new branch to create from the current commit.") }
            } else {
                Section { TextField("Name", text: $draft.name) }
            }
            Section("Color") {
                grid(WorkspaceColor.allCases, id: \.self) { choice in
                    swatch(isSelected: draft.color == choice, label: choice.rawValue.capitalized) { draft.color = choice } content: {
                        Circle().fill(choice.color)
                    }
                }
            }
            Section("Icon") {
                grid(WorkspaceIcon.all, id: \.self) { symbol in
                    let isSelected = draft.symbol == symbol
                    swatch(isSelected: isSelected, label: symbol.replacingOccurrences(of: ".", with: " ")) { draft.symbol = symbol } content: {
                        Circle().fill(isSelected ? AnyShapeStyle(draft.color.color) : AnyShapeStyle(.fill.tertiary))
                            .overlay {
                                Image(systemName: symbol).symbolVariant(.fill)
                                    .font(.system(size: Self.size * 0.45, weight: .medium))
                                    .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                            }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(draft.id == nil ? "Create" : "Done") {
                    dismiss()
                    save()
                }
                .disabled(!draft.isComplete)
            }
        }
    }

    #if os(iOS)
    private static let size: CGFloat = 40
    #else
    private static let size: CGFloat = 28
    #endif

    private func grid<Value: Hashable, Cell: View>(_ values: [Value], id: KeyPath<Value, Value>,
                                                   @ViewBuilder cell: @escaping (Value) -> Cell) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 8), spacing: 8) {
            ForEach(values, id: id, content: cell)
        }
        .padding(.vertical, 4)
    }

    private func swatch<Content: View>(isSelected: Bool, label: String, action: @escaping () -> Void,
                                       @ViewBuilder content: () -> Content) -> some View {
        Button(action: action) {
            content()
                .frame(width: Self.size, height: Self.size)
                .padding(4)
                .overlay { if isSelected { Circle().strokeBorder(.secondary, lineWidth: 2) } }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
