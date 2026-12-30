import AppKit
import EditorCore
import PreWorkspaceUI
import SwiftUI

/// The title bar's right-click menu.
struct TitlebarItemsMenu: View {
    let window: WorkspaceWindowModel

    var body: some View {
        Button(HeaderCustomization.toolbarTitle + "…") { window.headerCustomization = .toolbar }
    }

    /// The same menu for AppKit views (the title bar's drag strip).
    @MainActor
    static func nsMenu(for window: WorkspaceWindowModel) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(ActionMenuItem(HeaderCustomization.toolbarTitle + "…") { [weak window] in
            window?.headerCustomization = .toolbar
        })
        return menu
    }
}
