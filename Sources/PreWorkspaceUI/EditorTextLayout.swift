#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif
import EditorCore

/// UTF-16 offsets ↔ TextKit 2 locations for Pre's text views, whose content manager is an
/// `NSTextContentStorage` over an `NSTextStorage`.
extension NSTextLayoutManager {
    public func offset(of location: NSTextLocation) -> Int {
        guard let content = textContentManager else { return 0 }
        return content.offset(from: content.documentRange.location, to: location)
    }

    public func location(at offset: Int) -> NSTextLocation? {
        guard let content = textContentManager else { return nil }
        return content.location(content.documentRange.location, offsetBy: offset)
    }

    public func textRange(for range: NSRange) -> NSTextRange? {
        guard let start = location(at: range.location) else { return nil }
        guard range.length > 0 else { return NSTextRange(location: start) }
        guard let end = textContentManager?.location(start, offsetBy: range.length) else { return nil }
        return NSTextRange(location: start, end: end)
    }

    /// The viewport as UTF-16 offsets. Every walk over layout fragments stops at its end: past
    /// the laid-out region, unlaid frames never advance, and an unbounded walk lays out and
    /// colors the whole document (5.8 s and 90 MiB on 50,000 rows; docs/textkit-validation.md).
    public var viewportOffsets: Range<Int>? {
        guard let viewport = textViewportLayoutController.viewportRange else { return nil }
        return offset(of: viewport.location)..<offset(of: viewport.endLocation)
    }

    /// The caret or first segment rect for `range` in text container coordinates, laying out
    /// only the paragraph it is in.
    public func segmentRect(for range: NSRange) -> CGRect? {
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
    public func lineBounds(for range: NSRange) -> CGRect? {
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

    /// Calls `body` with the number, rect and baseline of each line the viewport shows, for a
    /// line-number gutter. Only the first row of a wrapped line counts. Rects are in text
    /// container coordinates, and the walk stops at `bottom` or the viewport's end. `length` is
    /// the text's length, which must not be 0.
    public func enumerateNumberedLines(_ index: LineIndex, length: Int, above bottom: CGFloat,
                                       _ body: (_ number: Int, _ rect: CGRect, _ baseline: CGFloat) -> Void) {
        guard let viewport = textViewportLayoutController.viewportRange else { return }
        let end = offset(of: viewport.endLocation)
        enumerateTextLayoutFragments(from: viewport.location, options: [.ensuresLayout]) { fragment in
            let start = offset(of: fragment.rangeInElement.location)
            if start >= end && start < length { return false }
            let frame = fragment.layoutFragmentFrame
            if frame.minY > bottom { return false }
            for (position, line) in fragment.textLineFragments.enumerated() {
                let number: Int
                if position == 0, index.isLineStart(start) {
                    number = index.lineNumber(at: start)
                } else if line.characterRange.length == 0, line.characterRange.location > 0 {
                    // The empty last line after a trailing line break.
                    number = index.lineNumber(at: length)
                } else {
                    continue
                }
                body(number, line.typographicBounds.offsetBy(dx: frame.minX, dy: frame.minY), line.glyphOrigin.y)
            }
            return start < length
        }
    }
}
