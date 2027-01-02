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

    /// The menu's pill is round, which sets it apart from the workspaces.
    static var more: CGFloat { height }

    /// Room for the icon, which varies a little by symbol.
    static var iconWidth: CGFloat { icon * 1.4 }

    static func textWidth(_ name: String) -> CGFloat {
        ceil((name as NSString).size(withAttributes: [.font: nativeFont]).width) + 1
    }
}

/// Where each pill is for the switcher's current position.
struct StripLayout {
    var x: [CGFloat] = []
    var widths: [CGFloat] = []
    /// Where the menu’s pill is, after the workspaces.
    var moreX: CGFloat = 0
    var total: CGFloat = 0
    var scroll: CGFloat = 0

    private static var chrome: CGFloat { 2 * StripMetrics.padding + StripMetrics.iconWidth + StripMetrics.spacing }
    /// The selected pill fills the strip, always leaving room for part of a neighbor.
    private static func limit(_ width: CGFloat) -> CGFloat {
        max(width - StripMetrics.collapsed - StripMetrics.gap, StripMetrics.collapsed)
    }

    /// Room for a name in its expanded pill.
    static func textWidth(_ name: String, in width: CGFloat) -> CGFloat {
        max(min(StripMetrics.textWidth(name), limit(width) - chrome), 0)
    }

    init(textWidths: [CGFloat], expansions: [CGFloat], width: CGFloat) {
        typealias M = StripMetrics
        let others = CGFloat(textWidths.count - 1) * (M.collapsed + M.gap) + M.gap + M.more
        let limit = Self.limit(width)
        var center: CGFloat = 0, weight: CGFloat = 0
        for (index, (text, expansion)) in zip(textWidths, expansions).enumerated() {
            let full = min(max(text + Self.chrome, width - others), limit)
            let pill = M.collapsed + (full - M.collapsed) * expansion
            x.append(total)
            widths.append(pill)
            // The menu can't be selected, so the last workspace brings it fully into view.
            let trailing = index == textWidths.count - 1 ? M.gap + M.more : 0
            center += (total + (pill + trailing) / 2) * expansion
            weight += expansion
            total += pill + M.gap
        }
        moreX = total
        total += M.more
        if weight > 0 { scroll = min(max(center / weight - width / 2, 0), max(total - width, 0)) }
    }
}

/// The project's workspaces as in Mail's categories: the selected one shows its icon and name in its color,
/// the others their icon. Tap one, or swipe across the strip. `more` is the last pill and moves with the rest.
/// `StripLayers` draws and moves the pills; the buttons here are clear and sit where the pills come to rest.
struct WorkspaceStrip<Model: CheckoutModel, More: View>: View {
    @ObservedObject var group: ProjectWorkspaces<Model>
    /// Not observed: its motion goes straight to the layers.
    let switcher: WorkspaceSwitcher
    let edit: (ProjectWorkspaces<Model>.Item) -> Void
    let delete: (ProjectWorkspaces<Model>.Item) -> Void
    let more: More
    @Environment(\.self) private var environment

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let items = group.items
            let content = content(items, width: width)
            let layout = StripLayout(textWidths: content.pills.map(\.textWidth),
                                     expansions: items.map { $0.id == group.selected ? 1 : 0 }, width: width)
            ZStack(alignment: .leading) {
                StripLayers(content: content, switcher: switcher)
                    .frame(width: width, height: StripMetrics.height)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                    let x = layout.x[index] - layout.scroll
                    pill(item, content: content.pills[index], width: layout.widths[index])
                        .modifier(PillHover(x: x, width: layout.widths[index], stripWidth: width))
                        .offset(x: x)
                }
                more
                    .modifier(PillHover(x: layout.moreX - layout.scroll, width: StripMetrics.more, stripWidth: width,
                                        leading: StripMetrics.gap))
                    // Its button also covers the gap before it.
                    .offset(x: layout.moreX - layout.scroll - StripMetrics.gap)
            }
            .frame(width: width, height: StripMetrics.height, alignment: .leading)
            .clipped()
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

    private func content(_ items: [ProjectWorkspaces<Model>.Item], width: CGFloat) -> StripContent {
        #if os(iOS)
        let fill = Color(uiColor: .tertiarySystemFill)
        #else
        let fill = Color(nsColor: .tertiarySystemFill)
        #endif
        return StripContent(
            pills: items.map { item in
                StripContent.Pill(id: item.id, name: item.name, symbol: group.symbol(item),
                                  color: group.color(item).color.resolve(in: environment),
                                  isUnread: group.selected != item.id && group.isUnread(item.id),
                                  textWidth: StripLayout.textWidth(item.name, in: width))
            },
            width: width, fill: fill.resolve(in: environment), secondary: Color.secondary.resolve(in: environment),
            scale: environment.displayScale, fontSize: StripMetrics.nativeFont.pointSize)
    }

    private func pill(_ item: ProjectWorkspaces<Model>.Item, content: StripContent.Pill, width: CGFloat) -> some View {
        Button {
            if !switcher.ignoresTaps { group.activate(item.id) }
        } label: {
            Color.clear
                .frame(width: width, height: StripMetrics.height)
                .contentShape(Capsule())
        }
        .buttonStyle(PillButtonStyle { [switcher] in switcher.setPressed(item.id, $0) })
        #if os(iOS)
        .contentShape(.contextMenuPreview, Capsule())
        .contextMenu { menu(item) } preview: { PillPreview(pill: content) }
        #else
        .contextMenu { menu(item) }
        #endif
        .help(group.title(item))
        .accessibilityLabel(group.title(item))
        .accessibilityValue(content.isUnread ? "Unread" : "")
        .accessibilityAddTraits(group.selected == item.id ? .isSelected : [])
    }

    @ViewBuilder private func menu(_ item: ProjectWorkspaces<Model>.Item) -> some View {
        Button("Edit Workspace…", systemImage: "pencil") { edit(item) }
        if item.id != group.items.first?.id {
            Button("Delete Workspace…", systemImage: "trash", role: .destructive) { delete(item) }
        }
    }
}

/// The pointer highlight on iPad. The system draws it above the strip's clipping and drops it for a cut shape,
/// so only pills entirely in view have one.
private struct PillHover: ViewModifier {
    let isEnabled: Bool
    /// The part of the button before the pill.
    let leading: CGFloat

    init(x: CGFloat, width: CGFloat, stripWidth: CGFloat, leading: CGFloat = 0) {
        self.leading = leading
        // Allow for rounding at the edges.
        isEnabled = x > -0.5 && x + width < stripWidth + 0.5
    }

    func body(content: Content) -> some View {
        #if os(iOS)
        content
            .contentShape(.hoverEffect, PillShape(leading: leading))
            .hoverEffect(.highlight, isEnabled: isEnabled)
        #else
        content
        #endif
    }
}

#if os(iOS)
private struct PillShape: Shape {
    let leading: CGFloat

    func path(in rect: CGRect) -> Path {
        Capsule().path(in: CGRect(x: rect.minX + leading, y: rect.minY, width: rect.width - leading, height: rect.height))
    }
}

/// What lifts when holding a pill, since its button is clear.
private struct PillPreview: View {
    let pill: StripContent.Pill

    var body: some View {
        HStack(spacing: StripMetrics.spacing) {
            PillIcon(symbol: pill.symbol, isUnread: pill.isUnread)
            Text(pill.name).font(StripMetrics.font).lineLimit(1)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, StripMetrics.padding)
        .frame(height: StripMetrics.height)
        .background(Color(pill.color))
    }
}
#endif

struct PillIcon: View {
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
    let pressed: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.onChange(of: configuration.isPressed) { _, isPressed in pressed(isPressed) }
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

/// A new workspace’s branch, or the base of an existing workspace’s branch.
@MainActor final class WorkspaceDraft: ObservableObject, Identifiable {
    /// Nil for a new workspace.
    let id: UUID?
    @Published var branch = ""
    @Published var name: String
    @Published var symbol: String
    @Published var color: WorkspaceColor

    let editingBranch: String?
    let defaultBranch: String?
    let localBases: [String]
    let originalBase: String?
    @Published var base: String?

    init(id: UUID?, name: String, symbol: String, color: WorkspaceColor,
         git: GitWorkspace? = nil, configuredDefault: String? = nil) {
        let current = git?.checkedOutBranch
        editingBranch = current
        defaultBranch = git?.defaultBranch(configured: configuredDefault)
        localBases = git?.branches.filter { $0 != current } ?? []
        originalBase = git?.recordedBase
        base = git?.recordedBase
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
                if let branch = draft.editingBranch, branch != draft.defaultBranch {
                    baseSection(for: branch)
                }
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

    private func baseSection(for branch: String) -> some View {
        let automatic = draft.defaultBranch.map { "Automatic (\($0))" } ?? "Automatic"
        let missing = draft.originalBase.flatMap { draft.localBases.contains($0) ? nil : $0 }
        return Section {
            Picker("Base Branch", selection: $draft.base) {
                Text(automatic).tag(String?.none)
                if let missing, draft.base == missing {
                    Text("Missing (\(missing))").tag(Optional(missing)).disabled(true)
                }
                ForEach(draft.localBases, id: \.self) { name in
                    Text(verbatim: name).tag(Optional(name))
                }
            }
            .pickerStyle(.menu)
        } footer: {
            if let missing, draft.base == missing {
                let fallback = draft.defaultBranch.map { "Using “\($0)” instead." } ?? "No default branch is available."
                Label("“\(missing)” is no longer available locally. \(fallback)", systemImage: "exclamationmark.triangle")
            } else {
                Text("Used for Update from Base and Sync and Merge on “\(branch)”. Changing it won’t merge any commits.")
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
