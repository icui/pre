import AppKit
import SwiftUI

/// AppKit tracks a segment click and a press-and-hold menu as distinct actions.
struct HistoryButtons: NSViewRepresentable {
    @ObservedObject var window: WorkspaceWindowModel
    /// Pane ID, or `nil` for the active popup.
    let pane: Int?

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSSegmentedControl {
        let control = NSSegmentedControl(labels: ["", ""], trackingMode: .momentary,
                                         target: context.coordinator, action: #selector(Coordinator.step(_:)))
        control.cell?.isBordered = false
        control.controlSize = .small
        for (index, name) in ["Back", "Forward"].enumerated() {
            let image = NSImage(systemSymbolName: index == 0 ? "chevron.left" : "chevron.right",
                                accessibilityDescription: name)
            control.setImage(image?.withSymbolConfiguration(.init(paletteColors: [.paneSecondaryLabel])),
                             forSegment: index)
            control.setWidth(25, forSegment: index)
            control.setToolTip(name + " (press and hold for history)", forSegment: index)
            control.setShowsMenuIndicator(false, forSegment: index)
        }
        return control
    }

    func updateNSView(_ control: NSSegmentedControl, context: Context) {
        let coordinator = context.coordinator
        coordinator.choose = { offset in
            if let pane { window.navigate(in: pane, offset: offset) }
            else { window.navigatePopup(offset: offset) }
        }
        for index in 0..<2 {
            let destinations = pane.map { window.destinations(in: $0, forward: index == 1) }
                ?? window.popupDestinations(forward: index == 1)
            coordinator.steps[index] = destinations.first?.offset
            control.setEnabled(!destinations.isEmpty, forSegment: index)
            let menu = NSMenu()
            for destination in destinations {
                let item = menu.addItem(withTitle: destination.title, action: #selector(Coordinator.jump(_:)),
                                        keyEquivalent: "")
                item.tag = destination.offset
                item.target = coordinator
            }
            control.setMenu(destinations.isEmpty ? nil : menu, forSegment: index)
        }
    }

    @MainActor final class Coordinator: NSObject {
        var choose: ((Int) -> Void)?
        var steps: [Int?] = [nil, nil]

        @objc func step(_ sender: NSSegmentedControl) {
            guard steps.indices.contains(sender.selectedSegment), let offset = steps[sender.selectedSegment] else { return }
            choose?(offset)
        }

        @objc func jump(_ item: NSMenuItem) { choose?(item.tag) }
    }
}
