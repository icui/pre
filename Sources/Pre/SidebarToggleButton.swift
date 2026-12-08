import AppKit
import SwiftUI

private enum SegmentThumbStyle {
    static let fill = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.20) : NSColor(white: 1, alpha: 1.0)
    }

    static let border = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.14) : NSColor(white: 0, alpha: 0.08)
    }

    static let shadow = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 0, alpha: 0.30) : NSColor(white: 0, alpha: 0.10)
    }
}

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
    var flexibleWidth = false
    /// Smaller (26×22) target for buttons inside list rows.
    var isCompact = false
    /// Uses the elevated active surface while pressed (e.g. `Menu` buttons while their menu is open).
    var elevatesWhenPressed = false
    /// Optional explicit width (e.g. 20 pt for a slim dropdown chevron beside a split button).
    var customWidth: CGFloat? = nil

    func makeBody(configuration: Configuration) -> some View {
        FlatToolbarButton(configuration: configuration, isSelected: isSelected,
                          isSegment: isSegment, flexibleWidth: flexibleWidth, isCompact: isCompact,
                          elevatesWhenPressed: elevatesWhenPressed, customWidth: customWidth)
    }

    private struct FlatToolbarButton: View {
        let configuration: ButtonStyleConfiguration
        let isSelected: Bool
        let isSegment: Bool
        let flexibleWidth: Bool
        let isCompact: Bool
        let elevatesWhenPressed: Bool
        let customWidth: CGFloat?
        @Environment(\.isEnabled) private var isEnabled
        @StateObject private var hover = HoverState()

        var body: some View {
            let isActive = isSelected || (elevatesWhenPressed && isEnabled && configuration.isPressed)
            configuration.label
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(Color(nsColor: !isEnabled ? .disabledControlTextColor
                                       : isActive ? .labelColor : .secondaryLabelColor))
                .padding(.horizontal, flexibleWidth ? 7 : 0)
                .frame(minWidth: flexibleWidth ? 32 : nil)
                .frame(width: customWidth ?? ((isSegment || flexibleWidth) ? nil : isCompact ? 26 : 32),
                       height: isSegment ? 24 : isCompact ? 22 : 28)
                .background {
                    if isActive {
                        let shape = RoundedRectangle(cornerRadius: isSegment ? 12 : 6, style: .continuous)
                        shape
                            .fill(Color(nsColor: SegmentThumbStyle.fill))
                            .shadow(color: Color(nsColor: SegmentThumbStyle.shadow), radius: 1.5, y: 0.5)
                            .overlay {
                                shape
                                    .strokeBorder(Color(nsColor: SegmentThumbStyle.border), lineWidth: 0.5)
                            }
                    } else {
                        RoundedRectangle(cornerRadius: isSegment ? 12 : 6, style: .continuous)
                            .fill(isEnabled && configuration.isPressed ? AnyShapeStyle(.fill)
                                  : isEnabled && hover.isHovering ? AnyShapeStyle(.fill.tertiary)
                                  : AnyShapeStyle(.clear))
                    }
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
