import AppKit
import SwiftUI

/// Sits above native controls so dropping a Finder item over an editor opens it there.
struct ExternalFileDropTarget: NSViewRepresentable {
    let model: WorkspaceWindowModel

    func makeNSView(context: Context) -> Destination {
        let view = Destination()
        view.registerForDraggedTypes([.fileURL])
        return view
    }

    func updateNSView(_ view: Destination, context: Context) {
        view.model = model
    }

    final class Destination: NSView {
        weak var model: WorkspaceWindowModel?

        private var showsHighlight = false {
            didSet { if oldValue != showsHighlight { needsDisplay = true } }
        }

        override func draw(_ dirtyRect: NSRect) {
            guard showsHighlight else { return }
            let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 5),
                                       xRadius: 12, yRadius: 12)
            NSColor.controlAccentColor.withAlphaComponent(0.09).setFill()
            outline.fill()
            NSColor.controlAccentColor.setStroke()
            outline.lineWidth = 3
            outline.stroke()

            let label = NSAttributedString(string: "Drop to open in this window", attributes: [
                .font: NSFont.systemFont(ofSize: 15, weight: .semibold),
                .foregroundColor: NSColor.labelColor
            ])
            let size = label.size()
            let text = NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                              width: size.width, height: size.height)
            let badge = NSBezierPath(roundedRect: text.insetBy(dx: -15, dy: -9),
                                     xRadius: 10, yRadius: 10)
            NSColor.windowBackgroundColor.setFill()
            badge.fill()
            NSColor.separatorColor.setStroke()
            badge.stroke()
            label.draw(in: text)
        }

        // AppKit routes registered drag types independently of ordinary mouse hit testing.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            let operation: NSDragOperation = sender.draggingSource == nil
                ? sender.draggingSourceOperationMask.intersection(.copy) : []
            showsHighlight = !operation.isEmpty
            return operation
        }

        override func draggingExited(_ sender: NSDraggingInfo?) {
            showsHighlight = false
        }

        override func draggingEnded(_ sender: NSDraggingInfo) {
            showsHighlight = false
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            showsHighlight = false
            guard sender.draggingSource == nil, let model,
                  let urls = sender.draggingPasteboard.readObjects(
                      forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
                  ) as? [URL], !urls.isEmpty else { return false }
            for url in urls { model.openItem(url) }
            return true
        }
    }
}
