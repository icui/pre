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
                    let controlsWidth: CGFloat = 66 // two 32pt toolbar buttons + 2pt spacing
                    let trailingMargin: CGFloat = 12
                    let controlsGap: CGFloat = 10
                    let trailingReserve = controlsWidth + trailingMargin + controlsGap
                    let boxWidth = max(1, min(480, main.width - 12 - trailingReserve))
                    let centeredLeft = main.minX + (main.width - boxWidth) / 2
                    let maxLeft = main.maxX - trailingReserve - boxWidth
                    let boxLeft = max(main.minX + 12, min(centeredLeft, maxLeft))
                    UnifiedInputBox(model: model, text: $model.inputText, title: model.mainFolder?.lastPathComponent ?? "Pre",
                                    fieldWidth: boxWidth,
                                    focusRequest: model.inputFocusRequest)
                        .frame(width: boxWidth)
                        .offset(x: boxLeft, y: (height - UnifiedInputBox.height) / 2)

                    HStack(spacing: 2) {
                        Button {
                            model.splitBlank(.right)
                        } label: {
                            Image(systemName: "rectangle.split.2x1")
                                .font(.system(size: 15, weight: .regular))
                        }
                        .buttonStyle(FlatToolbarButtonStyle())
                        .help("Split Right (⌘D)")
                        .accessibilityLabel("Split Right")

                        Button {
                            model.splitBlank(.bottom)
                        } label: {
                            Image(systemName: "rectangle.split.1x2")
                                .font(.system(size: 15, weight: .regular))
                        }
                        .buttonStyle(FlatToolbarButtonStyle())
                        .help("Split Below (⇧⌘D)")
                        .accessibilityLabel("Split Below")
                    }
                    .frame(width: controlsWidth, height: 28)
                    .offset(x: main.maxX - trailingMargin - controlsWidth, y: (height - 28) / 2)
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
