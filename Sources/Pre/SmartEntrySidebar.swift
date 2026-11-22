import EditorCore
import SwiftUI
import UniformTypeIdentifiers

/// The sidebar holds exactly two kinds of element: smart entries, and the unified input box
/// pinned at the bottom. Entries scroll as one list underneath the box.
struct SmartEntrySidebar: View {
    let list: SidebarList
    @Binding var selection: SmartEntry.ID?
    @Binding var inputText: String
    @AppStorage(SidebarSeparator.defaultsKey) private var separatorName = SidebarSeparator.gapLine.rawValue
    /// Not observed here: the line's position changes every frame while scrolling, and only
    /// the line overlay should redraw then, not the list.
    @StateObject private var lineGeometry = SeparatorLineGeometry()

    private var separator: SidebarSeparator { SidebarSeparator(rawValue: separatorName) ?? .gapLine }

    var body: some View {
        List(selection: $selection) {
            switch separator {
            case .gap, .gapLine:
                // Two sections: the system's section spacing separates them. Rows keep one
                // height; `.gapLine` draws its line in the gap from an overlay, since the list
                // clips anything drawn inside its rows.
                Section {
                    ForEach(list.visiblePersistent) { entry in
                        SidebarEntryRow(entry: entry)
                            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { y in
                                if entry.id == list.visiblePersistent.last?.id { lineGeometry.line.upper = y }
                            }
                            .onDisappear {
                                if entry.id == list.visiblePersistent.last?.id { lineGeometry.line.upper = nil }
                            }
                    }
                }
                if !list.recent.isEmpty {
                    Section {
                        ForEach(list.recent) { entry in
                            SidebarEntryRow(entry: entry)
                                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { y in
                                    if entry.id == list.recent.first?.id { lineGeometry.line.lower = y }
                                }
                                .onDisappear {
                                    if entry.id == list.recent.first?.id { lineGeometry.line.lower = nil }
                                }
                        }
                    }
                }
            case .line:
                // The native row separator: no extra space, so every row keeps one height.
                ForEach(list.visiblePersistent) { entry in
                    let isLast = entry.id == list.visiblePersistent.last?.id && !list.recent.isEmpty
                    SidebarEntryRow(entry: entry)
                        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                        .listRowSeparator(isLast ? .visible : .hidden, edges: .bottom)
                }
                ForEach(list.recent) { entry in
                    SidebarEntryRow(entry: entry)
                        .listRowSeparator(.hidden)
                }
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if separator == .gapLine, !list.recent.isEmpty {
                SeparatorLineOverlay(line: lineGeometry.line)
            }
        }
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

/// A smart entry as it sits in the sidebar: reports its frame for swipe hit-testing, follows
/// the fingers during a left swipe (a right swipe turns it into the popup card), and offers the menu equivalent of the swipe.
struct SidebarEntryRow: View {
    let entry: SmartEntry
    @EnvironmentObject private var swipe: SwipeController
    @EnvironmentObject private var window: WorkspaceWindowModel

    private var offset: Double { swipe.swipingID == entry.id ? swipe.offset : 0 }
    private var progress: Double { swipe.swipingID == entry.id ? swipe.progress : 0 }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var rowOpacity: Double {
        // Hidden for as long as its popup exists, open or not: the entry has left the sidebar
        // to become the popup, and its empty slot is where it returns.
        guard let popup = swipe.popup, popup.entry.id == entry.id else { return 1 }
        return reduceMotion ? 1 - PopupHandoff.ramp(popup.fraction, 0, 0.3) : 0
    }

    var body: some View {
        SmartEntryRow(entry: entry)
            .offset(x: offset)
            .background(alignment: .trailing) {
                Image(systemName: "xmark")
                    .foregroundStyle(.secondary)
                    .opacity(offset < 0 ? progress : 0)
            }
            .opacity(rowOpacity)
            .background {
                if let popup = swipe.popup, popup.entry.id == entry.id, window.selection == entry.id {
                    // The list measures the label inside the native selection pill.
                    RoundedRectangle(cornerRadius: 8)
                        .fill(popup.sourceSelectionIsEmphasized ? Color.accentColor : Color(nsColor: .unemphasizedSelectedContentBackgroundColor))
                        .padding(.horizontal, -6)
                        .padding(.vertical, -6)
                        .opacity(1 - PopupHandoff.ramp(popup.fraction, 0, 0.3))
                        .allowsHitTesting(false)
                }
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                swipe.rowFrames[entry.id] = frame
            }
            .onDisappear { swipe.rowFrames[entry.id] = nil }
            .contentShape(Rectangle())
            .overlay {
                EntryDragPointer(entry: entry, open: { window.open(entry) }, beginDrag: swipe.beginRowDrag)
            }
            .contextMenu {
                Button("Open") { window.open(entry) }
                ForEach(ViewCommands.sides, id: \.title) { side in
                    Button(side.title) { window.open(entry, splitting: side.edge) }
                }
                Divider()
                Button("Open as Popup") { swipe.presentPopup(entry) }
                if entry.kind == .mainFolder, let url = entry.url {
                    let pre = PreFolder.url(main: url)
                    Divider()
                    // `.pre/` is hidden in the explorer; this is the way to it.
                    Button("Reveal .pre in Finder") { NSWorkspace.shared.activateFileViewerSelecting([pre]) }
                        .disabled(!FileManager.default.fileExists(atPath: pre.path))
                }
                if entry.kind == .referenceFolder, let url = entry.url {
                    Divider()
                    // The left swipe does the same once closing lands (PLAN step 2).
                    Button("Remove Reference") { window.removeReference(url) }
                }
            }
    }
}

/// Keep a press pending until AppKit distinguishes a click from a drag. The list
/// otherwise starts tracking selection and can sweep through rows on the way out.
struct EntryDragPointer: NSViewRepresentable {
    let entry: SmartEntry
    var open: () -> Void = {}
    var beginDrag: () -> Void = {}

    func makeNSView(context: Context) -> PointerView { PointerView() }

    func updateNSView(_ view: PointerView, context: Context) {
        view.row = self
    }

    final class PointerView: NSView, NSDraggingSource {
        var row: EntryDragPointer?
        private var pressedAt: CGPoint?

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent, event.type == .leftMouseDown,
                  event.modifierFlags.intersection([.control, .shift, .command, .option]).isEmpty
            else { return nil }
            return super.hitTest(point)
        }

        override func mouseDown(with event: NSEvent) {
            pressedAt = event.locationInWindow
            if let list = enclosingScrollView?.documentView { window?.makeFirstResponder(list) }
        }

        override func mouseUp(with event: NSEvent) {
            defer { pressedAt = nil }
            if pressedAt != nil, bounds.contains(convert(event.locationInWindow, from: nil)) { row?.open() }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let pressedAt, let row,
                  hypot(event.locationInWindow.x - pressedAt.x, event.locationInWindow.y - pressedAt.y) >= 4
            else { return }
            self.pressedAt = nil
            row.beginDrag()
            let payload = NSPasteboardItem()
            payload.setData(Data(row.entry.id.utf8), forType: .init(UTType.preSmartEntry.identifier))
            let item = NSDraggingItem(pasteboardWriter: payload)
            let label = NSTextField(labelWithString: row.entry.title)
            label.sizeToFit()
            let image = label.bitmapImageRepForCachingDisplay(in: label.bounds)
            if let image { label.cacheDisplay(in: label.bounds, to: image) }
            let preview = NSImage(size: label.bounds.size)
            if let image { preview.addRepresentation(image) }
            item.setDraggingFrame(CGRect(origin: convert(pressedAt, from: nil), size: preview.size), contents: preview)
            beginDraggingSession(with: [item], event: event, source: self)
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .withinApplication ? .copy : []
        }
    }
}

struct SmartEntryRow: View {
    @EnvironmentObject private var window: WorkspaceWindowModel
    let entry: SmartEntry
    /// The popup card draws a copy of the row outside the list, where the list's vibrant
    /// text and icon tint don't apply; `standalone` supplies them so the copy matches the row
    /// exactly and the card can start without a jump.
    var standalone = false
    var selectionIsEmphasized = false

    private var usesSelectionForeground: Bool {
        selectionIsEmphasized && window.selection == entry.id
    }

    var body: some View {
        HStack(spacing: 6) {
            Label {
                HStack(spacing: 4) {
                    Text(entry.title)
                        .bold(window.selection == entry.id)
                        // Match the native sidebar’s tighter letter spacing for a selected title.
                        .tracking(standalone && window.selection == entry.id ? -0.3 : 0)
                        // A style here would override the list's own, so only the copy sets one.
                        .foregroundStyle(standalone ? AnyShapeStyle(usesSelectionForeground ? Color.white : Color(nsColor: .textColor)) : AnyShapeStyle(.foreground))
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
                if standalone {
                    Image(systemName: entry.kind.symbolName)
                        .foregroundStyle(usesSelectionForeground ? Color.white : Color.accentColor)
                } else {
                    Image(systemName: entry.kind.symbolName)
                }
            }
            .labelStyle(SmartEntryLabelStyle(standalone: standalone))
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

/// Inside the sidebar list the system styles labels (icon size, width and tint), and only
/// for its default label style. Outside the list, the popup card's copy imitates those
/// metrics so it starts as an exact copy of the row. Measured at the default sidebar size.
struct SmartEntryLabelStyle: LabelStyle {
    var standalone: Bool

    func makeBody(configuration: Configuration) -> some View {
        if standalone {
            HStack(spacing: Self.spacing) {
                configuration.icon
                    .font(.system(size: Self.iconSize))
                    .frame(width: Self.iconWidth, alignment: .center)
                configuration.title
            }
            // The list draws its label 1 pt inside the row frame it reports (measured at 8 pt of travel).
            .offset(Self.offset)
        } else {
            Label(configuration)
        }
    }

    static let iconSize: CGFloat = 17
    static let iconWidth: CGFloat = 24
    static let spacing: CGFloat = 5
    static let offset = CGSize(width: 1, height: 0)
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
        case .home: "house"
        case .mainFolder: "folder"
        case .referenceFolder: "books.vertical"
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
    /// The section gap alone.
    case gap
    /// The native row separator, with no extra space.
    case line
    /// A line drawn in the middle of the section gap, so it has room while every row keeps
    /// the same height.
    case gapLine
    static let defaultsKey = "PreSidebarSeparator"
}

/// Where the separator line goes, in global coordinates, from the rows on either side.
@MainActor
final class SeparatorLineGeometry: ObservableObject {
    /// Rows scrolled out of the list stop reporting and disappear; the line then follows the
    /// remaining one at the last known distance, and hides once both are gone.
    final class Line: ObservableObject {
        @Published var upper: CGFloat? { didSet { remember() } }
        @Published var lower: CGFloat? { didSet { remember() } }
        private var gap: CGFloat = 0

        var y: CGFloat? {
            switch (upper, lower) {
            case let (upper?, lower?): (upper + lower) / 2
            case let (upper?, nil): upper + gap / 2
            case let (nil, lower?): lower - gap / 2
            case (nil, nil): nil
            }
        }

        private func remember() {
            if let upper, let lower { gap = lower - upper }
        }
    }
    let line = Line()
}

/// Draws the separator line over the list, in the middle of the gap between the groups.
/// The list clips drawing inside rows, so the line lives above it and follows the rows'
/// reported frames as the list scrolls. It hides under the toolbar and the input box.
private struct SeparatorLineOverlay: View {
    @ObservedObject var line: SeparatorLineGeometry.Line

    var body: some View {
        GeometryReader { proxy in
            let frame = proxy.frame(in: .global)
            if let lineY = line.y {
                let y = lineY - frame.minY
                let visible = y > proxy.safeAreaInsets.top && y < frame.height - proxy.safeAreaInsets.bottom
                Rectangle()
                    .fill(.separator)
                    .frame(height: 1 / (NSScreen.main?.backingScaleFactor ?? 2))
                    .padding(.horizontal, 16)
                    .position(x: frame.width / 2, y: y)
                    .opacity(visible ? 1 : 0)
            }
        }
        .allowsHitTesting(false)
    }
}


