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

        // AppKit routes registered drag types independently of ordinary mouse hit testing.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            guard sender.draggingSource == nil else { return [] }
            return sender.draggingSourceOperationMask.intersection(.copy)
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            guard sender.draggingSource == nil, let model,
                  let urls = sender.draggingPasteboard.readObjects(
                      forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]
                  ) as? [URL], !urls.isEmpty else { return false }
            for url in urls { model.openItem(url) }
            return true
        }
    }
}
