import AppKit
import Combine
import EditorCore
import SwiftUI

/// The workspace file explorer that `Projects` opens. Kept by the window, so expanded folders
/// and the selection survive switching to another entry and back.
@MainActor
final class FileExplorerModel: ObservableObject {
    @Published var outline: FileOutline
    @Published var selection: URL?
    /// Window-coordinate frame (top-left origin) of the explorer's list, used to tell whether
    /// it holds keyboard focus.
    var listFrame: CGRect = .zero

    var root: URL { outline.root }

    init(root: URL) {
        outline = FileOutline(root: root)
    }
}

/// A flat `List` of the outline's visible rows, with the disclosure chevrons drawn here.
/// Nested `DisclosureGroup`s left stale rows on screen after collapsing and re-expanding.
struct FileExplorer: View {
    @ObservedObject var model: FileExplorerModel
    @ObservedObject var window: WorkspaceWindowModel
    @Environment(\.controlActiveState) private var controlActiveState

    private var listHasKeyFocus: Bool {
        guard controlActiveState == .key, let key = window.keyResponderFrame, !model.listFrame.isEmpty else {
            return false
        }
        return model.listFrame.contains(CGPoint(x: key.midX, y: key.midY))
    }

    var body: some View {
        let git = window.fixture == nil && model.root == window.mainFolder ? window.git : nil
        let isFocused = listHasKeyFocus
        List(selection: $model.selection) {
            ForEach(model.outline.rows) { row in
                FileExplorerRow(
                    row: row,
                    gitStatus: git?.badge(for: row.node.url),
                    isSelected: model.selection == row.node.url,
                    isListFocused: isFocused
                ) {
                    model.outline.toggle(row.node.url)
                }
                .tag(row.node.url)
                .listRowSeparator(.hidden)
            }
        }
        .scrollContentBackground(.hidden)
        .background {
            WindowFrameReader { model.listFrame = $0 }
        }
        // Double-click or Return: a folder opens or closes, a file opens in the main area.
        .contextMenu(forSelectionType: URL.self) { _ in
            EmptyView()
        } primaryAction: { urls in
            for url in urls {
                guard let row = model.outline.rows.first(where: { $0.id == url }) else { continue }
                if row.node.isDirectory {
                    model.outline.toggle(url)
                } else {
                    window.openFile(url, relativeTo: model.root)
                }
            }
        }
        .onKeyPress(.rightArrow) { moveSelection { $0.moveRight(from: $1) } }
        .onKeyPress(.leftArrow) { moveSelection { $0.moveLeft(from: $1) } }
        // Escape closes the popup this may be in, or gives the keys back to the window.
        .onExitCommand { window.escape() }
        .overlay {
            if let failure = model.outline.failures[model.root] {
                ContentUnavailableView("Can't Read Folder", systemImage: "exclamationmark.triangle",
                                       description: Text(failure))
            } else if model.outline.rows.isEmpty {
                ContentUnavailableView("Empty Folder", systemImage: "folder")
            }
        }
        .accessibilityLabel("Files in \(model.root.lastPathComponent)")
    }

    private func moveSelection(_ move: (inout FileOutline, URL) -> URL) -> KeyPress.Result {
        guard let selection = model.selection else { return .ignored }
        model.selection = move(&model.outline, selection)
        return .handled
    }
}

/// Reports this view's frame in window coordinates (top-left origin), even when hosted inside a
/// nested `NSHostingView` where SwiftUI's `.global` space is local to that host.
private struct WindowFrameReader: NSViewRepresentable {
    let onFrame: (CGRect) -> Void

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.onFrame = onFrame
        return view
    }

    func updateNSView(_ view: ReaderView, context: Context) {
        view.onFrame = onFrame
        view.reportFrame()
    }

    final class ReaderView: NSView {
        var onFrame: ((CGRect) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            reportFrame()
        }

        override func layout() {
            super.layout()
            reportFrame()
        }

        func reportFrame() {
            guard let content = window?.contentView else { return }
            var rect = convert(bounds, to: content)
            if !content.isFlipped { rect.origin.y = content.bounds.height - rect.maxY }
            onFrame?(rect)
        }
    }
}

struct FileExplorerRow: View {
    let row: FileOutline.Row
    var gitStatus: String? = nil
    var isSelected = false
    var isListFocused = false
    let toggle: () -> Void
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {
        let emphasized = isSelected && (prominence == .increased || isListFocused)
        HStack(spacing: 4) {
            if row.node.isDirectory {
                Button(action: toggle) {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(row.isExpanded ? 90 : 0))
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(row.isExpanded ? "Collapse \(row.node.name)" : "Expand \(row.node.name)")
            } else {
                Color.clear.frame(width: 16, height: 16)
            }
            Label(row.node.name, systemImage: row.node.isDirectory ? "folder" : "doc")
                .lineLimit(1)
                .truncationMode(.middle)
            if let gitStatus {
                Spacer(minLength: 4)
                GitStatusLabel(code: gitStatus, emphasized: emphasized)
                    .fixedSize()
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isStaticText)
                    .accessibilityLabel(SmartEntry.Badge.git(gitStatus).accessibilityText)
            }
        }
        .padding(.leading, CGFloat(row.depth) * 16)
    }
}
