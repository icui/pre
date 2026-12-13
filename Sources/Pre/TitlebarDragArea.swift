import AppKit
import SwiftUI

/// The title bar band: a strip that drags the window, and the unified input box and controls
/// centered over the main area. Both live in the window's content rather than the toolbar. With
/// `.toolbarBackgroundVisibility(.hidden)`, `NSTitlebarView` only hit-tests toolbar items (such as
/// the sidebar's `ToolbarSpacer`) and lets clicks elsewhere fall through to the content view. And a
/// toolbar item keeps the size AppKit gave it when it was created (the box was drawn 512 pt wide
/// but only 160 pt of it took clicks), so the box and controls are laid out here instead.
struct TitlebarContent: View {
    static let fullScreenHeight: CGFloat = 40

    @ObservedObject var model: WorkspaceWindowModel
    @ObservedObject var layoutState: SwipeController.LayoutState
    @StateObject private var metrics = TitlebarMetrics()

    var body: some View {
        let makeMenu: () -> NSMenu? = { [weak model] in
            model.map(TitlebarItemsMenu.nsMenu(for:))
        }
        GeometryReader { proxy in
            let height = model.isFullScreen ? Self.fullScreenHeight : proxy.safeAreaInsets.top
            let main = layoutState.mainAreaFrame
            ZStack(alignment: .topLeading) {
                DragStrip(clearFocus: model.escape, menu: makeMenu)
                    .frame(maxWidth: .infinity)
                    .frame(height: height)
                if main.width > 0 {
                    // Over the main area the strip reaches down to the panes, so the empty gap
                    // above them drags the window like the band itself.
                    DragStrip(clearFocus: model.escape, menu: makeMenu)
                        .frame(width: main.width, height: max(height, main.minY + MainAreaTree.topInset))
                        .offset(x: main.minX)
                    if model.isFullScreen && model.showsTitlebarItem(.sidebarToggle) {
                        SidebarToggleButton(columnVisibility: $model.columnVisibility)
                            .contextMenu { TitlebarItemsMenu(window: model) }
                            .frame(width: 36, height: height)
                            .offset(x: max(12, main.minX - 40))
                    }
                    let edgeMargin: CGFloat = 12
                    let gap: CGFloat = 10
                    let leadingStart = max(main.minX + edgeMargin, minLeadingX(edgeMargin: edgeMargin))
                    let leadingInset = leadingStart - main.minX
                    let showLeading = main.width - leadingInset >= 308
                    let leadingW = showLeading ? metrics.leadingWidth : 0
                    let trailingW = metrics.trailingWidth
                    let leadingReserve = leadingW > 0 ? leadingInset + leadingW + gap : leadingInset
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
                            .offset(x: leadingStart, y: (height - 28) / 2)
                    }

                    UnifiedInputBox(model: model, text: $model.inputText, title: model.windowDisplayTitle,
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

    /// Minimum X coordinate in window space that clears the traffic lights and, when visible,
    /// the collapsed sidebar toggle button beside them.
    private func minLeadingX(edgeMargin: CGFloat) -> CGFloat {
        let window = model.window
        let isFullScreen = window?.styleMask.contains(.fullScreen) == true
        let trafficLightsMaxX: CGFloat
        if isFullScreen {
            trafficLightsMaxX = 0
        } else if let zoom = window?.standardWindowButton(.zoomButton), !zoom.isHidden {
            trafficLightsMaxX = zoom.convert(zoom.bounds, to: nil).maxX
        } else {
            trafficLightsMaxX = 73
        }
        let leadingChromeStart = trafficLightsMaxX > 0 ? trafficLightsMaxX + edgeMargin : edgeMargin
        if model.showsTitlebarItem(.sidebarToggle) {
            // The collapsed sidebar toggle toolbar item is 36 pt wide; leave an 8 pt gap after it.
            return leadingChromeStart + 36 + 8
        }
        return leadingChromeStart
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

    /// Drags the window directly via `mouseDragged` (on macOS 26/27 with a hidden toolbar
    /// background, `NSWindow.performDrag(with:)` from a content view fails to begin a move, and
    /// `NSTitlebarView` ignores custom subviews). A double-click zooms or minimizes as set in
    /// System Settings.
    final class StripView: NSView {
        var clearFocus: (() -> Void)?
        var makeMenu: (() -> NSMenu?)?
        private var dragStartMouse: NSPoint?
        private var dragStartOrigin: NSPoint?

        override func menu(for event: NSEvent) -> NSMenu? { makeMenu?() }
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let window else { return }
            clearFocus?()
            if event.clickCount == 2 {
                dragStartMouse = nil
                dragStartOrigin = nil
                switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
                case "Minimize": window.performMiniaturize(nil)
                case "None": break
                default: window.performZoom(nil)
                }
                return
            }
            guard !window.styleMask.contains(.fullScreen) else { return }
            dragStartMouse = window.convertPoint(toScreen: event.locationInWindow)
            dragStartOrigin = window.frame.origin
        }

        override func mouseDragged(with event: NSEvent) {
            guard let window, let startMouse = dragStartMouse, let startOrigin = dragStartOrigin else { return }
            let current = window.convertPoint(toScreen: event.locationInWindow)
            var nextOrigin = NSPoint(
                x: startOrigin.x + (current.x - startMouse.x),
                y: startOrigin.y + (current.y - startMouse.y)
            )
            // Keep the title bar below the menu bar unless another display sits above this screen.
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(current) }) ?? window.screen {
                let hasScreenAbove = NSScreen.screens.contains { $0 !== screen && $0.frame.minY >= screen.frame.maxY - 1 }
                if !hasScreenAbove {
                    let maxOriginY = screen.visibleFrame.maxY - window.frame.height
                    if nextOrigin.y > maxOriginY {
                        nextOrigin.y = maxOriginY
                    }
                }
            }
            window.setFrameOrigin(nextOrigin)
        }

        override func mouseUp(with event: NSEvent) {
            dragStartMouse = nil
            dragStartOrigin = nil
        }
    }
}
