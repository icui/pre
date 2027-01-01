import AppKit

extension NSTextView {
    /// Changing rendering attributes doesn't redraw a TextKit 2 fragment that is already drawn
    /// (macOS 27), so the views showing fragments are marked for display.
    func redisplayTextSurfaces() {
        func mark(_ view: NSView) {
            view.needsDisplay = true
            view.subviews.forEach(mark)
        }
        mark(self)
    }

    /// The size the whole text takes at `width`, for read-only views sized to their content
    /// (chat replies, tables). Only a new width invalidates layout.
    func usedSize(width: CGFloat) -> CGSize? {
        guard let manager = textLayoutManager, let container = textContainer else { return nil }
        let size = NSSize(width: width, height: .greatestFiniteMagnitude)
        if container.size != size { container.size = size }
        manager.ensureLayout(for: manager.documentRange)
        return manager.usageBoundsForTextContainer.size
    }

    /// Display-only backgrounds (Find in Chat matches) that leave the text and undo untouched.
    func setBackgroundHighlights(_ ranges: [NSRange], color: NSColor) {
        guard let manager = textLayoutManager else { return }
        manager.removeRenderingAttribute(.backgroundColor, for: manager.documentRange)
        for range in ranges {
            if let textRange = manager.textRange(for: range) {
                manager.addRenderingAttribute(.backgroundColor, value: color, for: textRange)
            }
        }
        redisplayTextSurfaces()
    }
}
