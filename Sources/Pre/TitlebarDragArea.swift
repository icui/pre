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
    @ObservedObject private var destinations = RunDestinations.shared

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
                            .offset(x: max(FullScreenWindowButtons.width, main.minX - 40))
                    }
                    let edgeMargin: CGFloat = 12
                    let gap: CGFloat = 10
                    let leadingStart = max(main.minX + edgeMargin, minLeadingX(edgeMargin: edgeMargin))
                    let leadingInset = leadingStart - main.minX
                    let showsAllLeading = main.width - leadingInset >= 308
                    // The host outlasts the branch: it changes where commands run.
                    let showLeading = showsAllLeading || (main.width - leadingInset >= 220
                        && model.remoteHostName != nil && model.showsTitlebarItem(.host))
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
                        TitlebarLeadingControls(model: model, showsOnlyHost: !showsAllLeading)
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

                    if model.isFullScreen {
                        FullScreenWindowButtons()
                    }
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
        let leadingChromeStart: CGFloat
        if isFullScreen {
            leadingChromeStart = FullScreenWindowButtons.width
        } else if let zoom = window?.standardWindowButton(.zoomButton), !zoom.isHidden {
            leadingChromeStart = zoom.convert(zoom.bounds, to: nil).maxX + edgeMargin
        } else {
            leadingChromeStart = 73 + edgeMargin
        }
        if model.showsTitlebarItem(.sidebarToggle) {
            // The collapsed sidebar toggle toolbar item is 36 pt wide; leave an 8 pt gap after it.
            return leadingChromeStart + 36 + 8
        }
        return leadingChromeStart
    }
}

/// Keep the window toolbar hidden so revealing the buttons never moves the split view.
private struct FullScreenWindowButtons: View {
    static let width: CGFloat = 86
    @StateObject private var hover = Hover()

    private final class Hover: ObservableObject {
        @Published var visible = false
    }

    var body: some View {
        ZStack {
            Color.clear
            if hover.visible {
                WindowButtons()
            }
        }
        .frame(width: Self.width, height: TitlebarContent.fullScreenHeight)
        .contentShape(Rectangle())
        .onHover { hover.visible = $0 }
    }

    private struct WindowButtons: NSViewRepresentable {
        func makeNSView(context: Context) -> NSView {
            let strip = NSView(frame: NSRect(x: 0, y: 0, width: FullScreenWindowButtons.width, height: TitlebarContent.fullScreenHeight))
            let kinds: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
            for (index, kind) in kinds.enumerated() {
                guard let button = NSWindow.standardWindowButton(kind, for: [.titled, .closable, .miniaturizable, .resizable, .fullScreen]) else { continue }
                button.frame.origin = NSPoint(x: 20 + CGFloat(index) * 23 - button.frame.width / 2,
                                              y: (strip.bounds.height - button.frame.height) / 2)
                switch kind {
                case .closeButton: button.action = #selector(NSWindow.performClose(_:))
                case .zoomButton:
                    button.action = #selector(NSWindow.toggleFullScreen(_:))
                    button.setAccessibilityLabel("Exit Full Screen")
                default: button.isEnabled = false
                }
                strip.addSubview(button)
            }
            return strip
        }

        func updateNSView(_ view: NSView, context: Context) {}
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
