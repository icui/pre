import AppKit

/// UTF-16 offsets ↔ TextKit 2 locations for Pre's text views, whose content manager is an
/// `NSTextContentStorage` over an `NSTextStorage`.
extension NSTextLayoutManager {
    func offset(of location: NSTextLocation) -> Int {
        guard let content = textContentManager else { return 0 }
        return content.offset(from: content.documentRange.location, to: location)
    }

    func location(at offset: Int) -> NSTextLocation? {
        guard let content = textContentManager else { return nil }
        return content.location(content.documentRange.location, offsetBy: offset)
    }

    func textRange(for range: NSRange) -> NSTextRange? {
        guard let start = location(at: range.location) else { return nil }
        guard range.length > 0 else { return NSTextRange(location: start) }
        guard let end = textContentManager?.location(start, offsetBy: range.length) else { return nil }
        return NSTextRange(location: start, end: end)
    }

    /// The viewport as UTF-16 offsets. Every walk over layout fragments stops at its end: past
    /// the laid-out region, unlaid frames never advance, and an unbounded walk lays out and
    /// colors the whole document (5.8 s and 90 MiB on 50,000 rows; docs/textkit-validation.md).
    var viewportOffsets: Range<Int>? {
        guard let viewport = textViewportLayoutController.viewportRange else { return nil }
        return offset(of: viewport.location)..<offset(of: viewport.endLocation)
    }

    /// The caret or first segment rect for `range` in text container coordinates, laying out
    /// only the paragraph it is in.
    func segmentRect(for range: NSRange) -> CGRect? {
        guard let textRange = textRange(for: range) else { return nil }
        ensureLayout(for: NSTextRange(location: textRange.location))
        var rect: CGRect?
        enumerateTextSegments(in: textRange, type: .selection, options: [.rangeNotRequired]) { _, frame, _, _ in
            rect = frame
            return false
        }
        return rect
    }

    /// The lines holding `range`, in text container coordinates, laying out only those
    /// paragraphs. Nil when nothing is laid out there.
    func lineBounds(for range: NSRange) -> CGRect? {
        guard let start = location(at: range.location) else { return nil }
        let end = NSMaxRange(range)
        var bounds: CGRect?
        enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { fragment in
            guard offset(of: fragment.rangeInElement.location) < max(end, range.location + 1) else { return false }
            let frame = fragment.layoutFragmentFrame
            for line in fragment.textLineFragments {
                let rect = line.typographicBounds.offsetBy(dx: frame.minX, dy: frame.minY)
                bounds = bounds?.union(rect) ?? rect
            }
            return true
        }
        return bounds
    }
}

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
