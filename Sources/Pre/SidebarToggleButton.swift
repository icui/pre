import PreWorkspaceUI
import SwiftUI

/// Replaces the system sidebar toggle, whose glass capsule doesn't match the flat sidebar rows.
/// The icon is larger, and a flat rounded rectangle appears only while hovered or pressed.
struct SidebarToggleButton: View {
    @Binding var columnVisibility: NavigationSplitViewVisibility

    var body: some View {
        Button {
            withAnimation(.smooth) {
                columnVisibility = columnVisibility == .detailOnly ? .all : .detailOnly
            }
        } label: {
            Image(systemName: "sidebar.left")
                .font(.system(size: 18, weight: .regular))
        }
        .buttonStyle(FlatToolbarButtonStyle())
        .help(columnVisibility == .detailOnly ? "Show Sidebar" : "Hide Sidebar")
        .accessibilityLabel(columnVisibility == .detailOnly ? "Show Sidebar" : "Hide Sidebar")
    }
}
