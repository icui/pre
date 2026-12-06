import AppKit
import EditorCore
import SwiftUI

/// The title bar's right-click menu, as in VS Code: one checked item per title bar button.
struct TitlebarItemsMenu: View {
    @ObservedObject var window: WorkspaceWindowModel

    var body: some View {
        ForEach(TitlebarItem.allCases, id: \.self) { item in
            Toggle(item.title, isOn: Binding(
                get: { window.showsTitlebarItem(item) },
                set: { _ in window.toggleTitlebarItem(item) }
            ))
        }
    }

    /// The same menu for AppKit views (the title bar's drag strip).
    @MainActor
    static func nsMenu(for window: WorkspaceWindowModel) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in TitlebarItem.allCases {
            let menuItem = ActionMenuItem(item.title) { [weak window] in window?.toggleTitlebarItem(item) }
            menuItem.state = window.showsTitlebarItem(item) ? .on : .off
            menu.addItem(menuItem)
        }
        return menu
    }
}

/// Checked items for the header controls this entry kind can show, for the header's
/// right-click menu. Close isn't listed; it always shows.
struct PaneHeaderItemsMenu: View {
    let kind: SmartEntry.Kind?
    let isPopup: Bool
    @ObservedObject var window: WorkspaceWindowModel

    var body: some View {
        Section("Show in Header") {
            ForEach(PaneHeaderItem.items(for: kind, isPopup: isPopup), id: \.self) { item in
                Toggle(item.title, isOn: Binding(
                    get: { window.showsPaneHeaderItem(item) },
                    set: { _ in window.togglePaneHeaderItem(item) }
                ))
            }
        }
    }
}
