import AppKit
import SwiftUI

/// The title bar band: a strip that drags the window, and the unified input box centered over
/// the main area. Both live in the window's content rather than the toolbar. The sidebar list
/// and main-area background extend under the transparent title bar, so outside toolbar items
/// a click hit their SwiftUI hosting views, which don't reliably drag the window. And a
/// toolbar item keeps the size AppKit gave it when it was created (the box was drawn 512 pt
/// wide but only 160 pt of it took clicks), so the box is laid out here instead.
struct TitlebarContent: View {
    @ObservedObject var model: WorkspaceWindowModel
    @ObservedObject var layoutState: SwipeController.LayoutState
    @StateObject private var metrics = TitlebarMetrics()

    var body: some View {
        GeometryReader { proxy in
            let height = proxy.safeAreaInsets.top
            let main = layoutState.mainAreaFrame
            ZStack(alignment: .topLeading) {
                DragStrip(clearFocus: model.escape, menu: { [weak model] in
                    model.map(TitlebarItemsMenu.nsMenu(for:))
                })
                    .frame(maxWidth: .infinity)
                    .frame(height: height)
                if main.width > 0 {
                    let edgeMargin: CGFloat = 12
                    let gap: CGFloat = 10
                    let showLeading = main.width >= 320
                    let leadingW = showLeading ? metrics.leadingWidth : 0
                    let trailingW = metrics.trailingWidth
                    let leadingReserve = leadingW > 0 ? edgeMargin + leadingW + gap : edgeMargin
                    let trailingReserve = trailingW > 0 ? edgeMargin + trailingW + gap : edgeMargin
                    let available = max(1, main.width - leadingReserve - trailingReserve)
                    let boxWidth = max(1, min(480, available))
                    let centeredLeft = main.minX + (main.width - boxWidth) / 2
                    let minLeft = main.minX + leadingReserve
                    let maxLeft = max(minLeft, main.maxX - trailingReserve - boxWidth)
                    let boxLeft = max(minLeft, min(centeredLeft, maxLeft))

                    if showLeading {
                        TitlebarLeadingControls(model: model)
                            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                                if abs(metrics.leadingWidth - width) > 0.5 {
                                    metrics.leadingWidth = width
                                }
                            }
                            .frame(height: 28, alignment: .leading)
                            .offset(x: main.minX + edgeMargin, y: (height - 28) / 2)
                    }

                    UnifiedInputBox(model: model, text: $model.inputText, title: model.mainFolder?.lastPathComponent ?? "Pre",
                                    fieldWidth: boxWidth,
                                    focusRequest: model.inputFocusRequest)
                        .frame(width: boxWidth)
                        .offset(x: boxLeft, y: (height - UnifiedInputBox.height) / 2)

                    TitlebarTrailingControls(model: model)
                        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
                            if abs(metrics.trailingWidth - width) > 0.5 {
                                metrics.trailingWidth = width
                            }
                        }
                        .frame(height: 28, alignment: .trailing)
                        .offset(x: main.maxX - edgeMargin - trailingW, y: (height - 28) / 2)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .ignoresSafeArea()
        }
    }
}

private struct DragStrip: NSViewRepresentable {
    let clearFocus: () -> Void
    /// The right-click menu that shows or hides title bar items.
    let menu: () -> NSMenu?

    func makeNSView(context: Context) -> StripView { StripView() }
    func updateNSView(_ view: StripView, context: Context) {
        view.clearFocus = clearFocus
        view.makeMenu = menu
    }

    /// Drags the window; a double-click zooms or minimizes as set in System Settings.
    final class StripView: NSView {
        var clearFocus: (() -> Void)?
        var makeMenu: (() -> NSMenu?)?
        override func menu(for event: NSEvent) -> NSMenu? { makeMenu?() }
        override var mouseDownCanMoveWindow: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            clearFocus?()
            if event.clickCount == 2 {
                switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
                case "Minimize": window.performMiniaturize(nil)
                case "None": break
                default: window.performZoom(nil)
                }
            } else {
                window.performDrag(with: event)
            }
        }
    }
}
