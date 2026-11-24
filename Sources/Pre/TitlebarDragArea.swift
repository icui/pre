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

    var body: some View {
        GeometryReader { proxy in
            let height = proxy.safeAreaInsets.top
            let main = layoutState.mainAreaFrame
            ZStack(alignment: .topLeading) {
                DragStrip(clearFocus: model.escape)
                    .frame(maxWidth: .infinity)
                    .frame(height: height)
                if main.width > 0 {
                    UnifiedInputBox(model: model, text: $model.inputText, title: model.mainFolder?.lastPathComponent ?? "Pre",
                                    fieldWidth: min(520, max(160, main.width / 2)),
                                    focusRequest: model.inputFocusRequest)
                        .frame(width: max(0, main.width - 24))
                        .offset(x: main.minX + 12, y: (height - UnifiedInputBox.height) / 2)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .ignoresSafeArea()
        }
    }
}

private struct DragStrip: NSViewRepresentable {
    let clearFocus: () -> Void

    func makeNSView(context: Context) -> StripView { StripView() }
    func updateNSView(_ view: StripView, context: Context) { view.clearFocus = clearFocus }

    /// Drags the window; a double-click zooms or minimizes as set in System Settings.
    final class StripView: NSView {
        var clearFocus: (() -> Void)?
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
