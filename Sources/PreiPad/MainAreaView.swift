#if os(iOS)
import EditorCore
import PreWorkspaceUI
import SwiftUI

/// The main area: panes in the shared split layout, draggable dividers, and the popup card on
/// top. Frames come from `SplitGeometry`, so a pane keeps its view when the tree changes.
struct MainAreaView: View {
    @EnvironmentObject private var model: IPadModel

    var body: some View {
        if model.workspace == nil {
            ContentUnavailableView("No Project Open", systemImage: "folder",
                                   description: Text("Choose a project, or use + to add one."))
        } else {
            GeometryReader { proxy in
                let layout = model.area.layout
                let geometry = SplitGeometry(root: layout.root, size: proxy.size, fractions: layout.splitFractionsCGFloat)
                ZStack(alignment: .topLeading) {
                    if geometry.panes.isEmpty {
                        BlankPane(pane: nil)
                    }
                    ForEach(geometry.panes) { pane in
                        PaneView(pane: pane.id, entryID: pane.entry, showsFocus: geometry.panes.count > 1)
                            .frame(width: pane.frame.width, height: pane.frame.height)
                            .offset(x: pane.frame.minX, y: pane.frame.minY)
                    }
                    ForEach(geometry.dividers) { divider in
                        DividerHandle(divider: divider)
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                .coordinateSpace(.named(MainAreaView.space))
                .overlay {
                    if let popup = model.area.popup {
                        PopupCard(entryID: popup.entry, size: proxy.size)
                            .transition(.scale(scale: 0.96).combined(with: .opacity))
                    }
                }
                .animation(.snappy(duration: 0.2), value: model.area.popups.map(\.entry))
            }
            .toolbar(.hidden, for: .navigationBar)
            .confirmationDialog(model.conflict.map { "“\($0.lastPathComponent)” changed since you opened it." } ?? "",
                                isPresented: Binding(get: { model.conflict != nil }, set: { if !$0 { model.conflict = nil } }),
                                titleVisibility: .visible) {
                if let url = model.conflict {
                    Button("Replace with My Version", role: .destructive) { model.save(url, force: true) }
                    Button("Discard My Changes and Reload") { model.reload(url) }
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    static let space = "PreMainArea"
}

/// The gap between two panes. Dragging resizes; a double tap resets to half.
private struct DividerHandle: View {
    @EnvironmentObject private var model: IPadModel
    let divider: SplitGeometry.Divider

    var body: some View {
        Color.clear
            .contentShape(Rectangle())
            .frame(width: divider.horizontal ? max(divider.frame.width, 20) : divider.frame.width,
                   height: divider.horizontal ? divider.frame.height : max(divider.frame.height, 20))
            .offset(x: divider.frame.midX - (divider.horizontal ? max(divider.frame.width, 20) : divider.frame.width) / 2,
                    y: divider.frame.midY - (divider.horizontal ? divider.frame.height : max(divider.frame.height, 20)) / 2)
            .gesture(
                DragGesture(minimumDistance: 2, coordinateSpace: .named(MainAreaView.space))
                    .onChanged { value in
                        model.setSplitFraction(Double(divider.fraction(at: value.location)), for: divider.id)
                    }
            )
            .onTapGesture(count: 2) { model.resetSplitFraction(for: divider.id) }
            .hoverEffect(.highlight)
            .accessibilityLabel(divider.horizontal ? "Vertical split divider" : "Horizontal split divider")
            .accessibilityHint("Drag to resize. Double-tap to reset.")
    }
}

/// One pane: a header with the entry's icon and title, history, layout menu and close, above
/// the entry's content. Tapping anywhere in it focuses it.
private struct PaneView: View {
    @EnvironmentObject private var model: IPadModel
    let pane: MainAreaLayout.PaneID
    let entryID: String?
    let showsFocus: Bool

    var body: some View {
        let focused = model.area.layout.focusedPane == pane
        VStack(spacing: 0) {
            if let entryID {
                let entry = model.entry(id: entryID)
                PaneHeader(entry: entry, title: entry?.title ?? "Unavailable", focused: focused && showsFocus) {
                    let layout = model.area.layout
                    let back = layout.destinations(in: pane, forward: false)
                    let forward = layout.destinations(in: pane, forward: true)
                    Button("Back", systemImage: "chevron.left") { model.navigate(in: pane, offset: -1) }
                        .disabled(back.isEmpty)
                    Button("Forward", systemImage: "chevron.right") { model.navigate(in: pane, offset: 1) }
                        .disabled(forward.isEmpty)
                    LayoutMenu(pane: pane)
                    Button("Close Pane", systemImage: "xmark") { model.close(pane) }
                }
                Divider()
                EntryContent(entryID: entryID, pane: pane, inPopup: false)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                BlankPane(pane: pane)
            }
        }
        .background(Color(uiColor: .systemBackground))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(focused && showsFocus ? Color.accentColor.opacity(0.6) : Color(uiColor: .separator),
                              lineWidth: focused && showsFocus ? 1.5 : 0.5)
        }
        .padding(4)
        .simultaneousGesture(TapGesture().onEnded { model.focus(pane) })
        .accessibilityElement(children: .contain)
        .accessibilityLabel(focused ? "Focused pane" : "Pane")
    }
}

/// The shared pane header: icon, title and trailing actions.
private struct PaneHeader<Actions: View>: View {
    let entry: SmartEntry?
    let title: String
    let focused: Bool
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        HStack(spacing: 6) {
            if let entry {
                SmartEntryIcon(entry: entry, isInPane: true, emphasized: false)
            }
            Text(title)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(focused ? Color.primary : Color.secondary)
            Spacer(minLength: 8)
            actions()
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 10)
        .frame(height: 40)
    }
}

private struct LayoutMenu: View {
    @EnvironmentObject private var model: IPadModel
    let pane: MainAreaLayout.PaneID

    var body: some View {
        Menu {
            Button("Split Right", systemImage: "rectangle.righthalf.inset.filled") { split(.right) }
            Button("Split Below", systemImage: "rectangle.bottomhalf.inset.filled") { split(.bottom) }
            if model.area.layout.slots.count > 1 {
                Divider()
                Button("Close Split", systemImage: "xmark.rectangle") { model.close(pane, collapseSlot: true) }
            }
        } label: {
            Label("Layout", systemImage: "ellipsis")
        }
    }

    private func split(_ edge: MainAreaLayout.Edge) {
        model.focus(pane)
        model.split(edge)
    }
}

/// An empty slot: a dashed outline with the project's entries to open here.
private struct BlankPane: View {
    @EnvironmentObject private var model: IPadModel
    let pane: MainAreaLayout.PaneID?

    var body: some View {
        VStack(spacing: 12) {
            Spacer(minLength: 0)
            let entries = Array(model.sidebar.visibleEntries.prefix(6))
            ForEach(entries) { entry in
                Button {
                    if let pane { model.focus(pane) }
                    model.open(entry)
                } label: {
                    SmartEntryLabel(entry: model.decorated(entry), selected: false, emphasized: false)
                        .frame(maxWidth: 280)
                }
                .buttonStyle(.bordered)
                .foregroundStyle(.primary)
            }
            if let pane, model.area.layout.slots.count > 1 {
                Button("Close Split", systemImage: "xmark.rectangle") { model.close(pane, collapseSlot: true) }
                    .buttonStyle(.borderless)
                    .padding(.top, 4)
            }
            Spacer(minLength: 0)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                .foregroundStyle(.tertiary)
        }
        .accessibilityLabel("Empty pane")
    }
}

/// The top popup, floating over the panes. Tapping outside dismisses it; Expand moves it into a pane.
private struct PopupCard: View {
    @EnvironmentObject private var model: IPadModel
    let entryID: String
    let size: CGSize

    var body: some View {
        let entry = model.entry(id: entryID)
        ZStack {
            Color.black.opacity(0.12)
                .ignoresSafeArea()
                .onTapGesture { model.closePopup() }
                .accessibilityLabel("Dismiss popup")
                .accessibilityAddTraits(.isButton)
            VStack(spacing: 0) {
                PaneHeader(entry: entry, title: entry?.title ?? "Unavailable", focused: true) {
                    Button("Expand to Pane", systemImage: "arrow.up.left.and.arrow.down.right") { model.expandPopup() }
                    Button("Close", systemImage: "xmark") { model.closePopup() }
                }
                Divider()
                EntryContent(entryID: entryID, pane: nil, inPopup: true)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(width: min(size.width - 48, max(size.width * 0.72, 520)),
                   height: min(size.height - 48, max(size.height * 0.78, 420)))
            .background(Color(uiColor: .systemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color(uiColor: .separator), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.18), radius: 24, y: 8)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Popup")
        }
    }
}

/// What an entry shows, in a pane or a popup.
private struct EntryContent: View {
    @EnvironmentObject private var model: IPadModel
    let entryID: String
    let pane: MainAreaLayout.PaneID?
    let inPopup: Bool

    var body: some View {
        if let entry = model.entry(id: entryID) {
            switch entry.kind {
            case .mainFolder, .folder:
                if let url = entry.url { ExplorerView(root: url, inPopup: inPopup) }
            case .file:
                if let url = entry.url { FileContent(url: url, pane: pane) }
            case .help:
                GuideView(library: model.guide)
            default:
                ContentUnavailableView("Not Available on iPad Yet", systemImage: entry.kind.symbolName)
            }
        } else {
            ContentUnavailableView("This Item Is No Longer Available", systemImage: "questionmark.folder")
        }
    }
}
#endif
