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

/// A borderless toolbar button: a flat fill on hover, a stronger one while pressed.
struct FlatToolbarButtonStyle: ButtonStyle {
    var isSelected = false
    var isSegment = false

    func makeBody(configuration: Configuration) -> some View {
        FlatToolbarButton(configuration: configuration, isSelected: isSelected, isSegment: isSegment)
    }

    private struct FlatToolbarButton: View {
        let configuration: ButtonStyleConfiguration
        let isSelected: Bool
        let isSegment: Bool
        @Environment(\.isEnabled) private var isEnabled
        @StateObject private var hover = HoverState()

        var body: some View {
            configuration.label
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(Color(nsColor: !isEnabled ? .disabledControlTextColor
                                       : isSelected ? .labelColor : .secondaryLabelColor))
                .frame(width: isSegment ? nil : 32, height: isSegment ? 24 : 28)
                .background {
                    RoundedRectangle(cornerRadius: isSegment ? 12 : 6)
                        .fill(isEnabled && configuration.isPressed ? AnyShapeStyle(.fill)
                              : isSelected ? AnyShapeStyle(.fill.secondary)
                              : isEnabled && hover.isHovering ? AnyShapeStyle(.fill.tertiary)
                              : AnyShapeStyle(.clear))
                }
                .contentShape(.rect(cornerRadius: isSegment ? 12 : 6))
                .onHover { hover.isHovering = $0 }
        }
    }
}

/// `@State` is unavailable with the Command Line Tools (see the native-editor skill).
@MainActor
final class HoverState: ObservableObject {
    @Published var isHovering = false
}
