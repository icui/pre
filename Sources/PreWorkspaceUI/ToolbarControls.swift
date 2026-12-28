import SwiftUI

/// Colors of the flat toolbar buttons and segmented capsules both apps share.
private enum ToolbarColors {
    static let track = adaptive(dark: .black.opacity(0.22), light: .black.opacity(0.06))
    static let trackBorder = adaptive(dark: .white.opacity(0.08), light: .black.opacity(0.08))
    static let thumbBorder = adaptive(dark: .white.opacity(0.14), light: .black.opacity(0.08))
    static let thumbShadow = adaptive(dark: .black.opacity(0.30), light: .black.opacity(0.10))

    #if canImport(AppKit)
    static let disabled = Color(nsColor: .disabledControlTextColor)
    static let label = Color(nsColor: .labelColor)
    static let secondary = Color(nsColor: .secondaryLabelColor)

    private static func adaptive(dark: Color, light: Color) -> Color {
        let dark = NSColor(dark), light = NSColor(light)
        return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light })
    }
    #else
    static let disabled = Color(uiColor: .tertiaryLabel)
    static let label = Color(uiColor: .label)
    static let secondary = Color(uiColor: .secondaryLabel)

    private static func adaptive(dark: Color, light: Color) -> Color {
        let dark = UIColor(dark), light = UIColor(light)
        return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }
    #endif
}

/// Shared segmented-control capsule: a recessed track holding segments (such as
/// `ToolbarTextSegment`) whose active one renders as an elevated thumb.
public struct CardHeaderCapsule<Content: View>: View {
    let accessibilityLabel: String
    let content: () -> Content

    public init(accessibilityLabel: String, @ViewBuilder content: @escaping () -> Content) {
        self.accessibilityLabel = accessibilityLabel
        self.content = content
    }

    public var body: some View {
        HStack(spacing: 2) {
            content()
        }
        .padding(2)
        .background { Capsule().fill(ToolbarColors.track) }
        .overlay { Capsule().strokeBorder(ToolbarColors.trackBorder, lineWidth: 0.5) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
    }
}

public struct ToolbarTextSegment: View {
    let title: String
    let isSelected: Bool
    let helpText: String
    let action: () -> Void

    public init(title: String, isSelected: Bool, helpText: String, action: @escaping () -> Void) {
        self.title = title
        self.isSelected = isSelected
        self.helpText = helpText
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            // Size to the medium-weight title so selection doesn't change the segment width.
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .hidden()
                .overlay {
                    Text(title)
                        .font(.system(size: 12, weight: isSelected ? .medium : .regular))
                }
                .padding(.horizontal, 10)
                .frame(height: 24)
        }
        .buttonStyle(FlatToolbarButtonStyle(isSelected: isSelected, isSegment: true))
        .help(helpText)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// A borderless toolbar button: a flat fill on hover, a stronger one while pressed.
public struct FlatToolbarButtonStyle: ButtonStyle {
    var isSelected: Bool
    var isSegment: Bool
    var flexibleWidth: Bool
    /// Smaller (26×22) target for buttons inside list rows.
    var isCompact: Bool
    /// Uses the elevated active surface while pressed (e.g. `Menu` buttons while their menu is open).
    var elevatesWhenPressed: Bool
    /// Fixed width of a plain button.
    var width: CGFloat

    public init(isSelected: Bool = false, isSegment: Bool = false, flexibleWidth: Bool = false,
                isCompact: Bool = false, elevatesWhenPressed: Bool = false, width: CGFloat = 32) {
        self.isSelected = isSelected
        self.isSegment = isSegment
        self.flexibleWidth = flexibleWidth
        self.isCompact = isCompact
        self.elevatesWhenPressed = elevatesWhenPressed
        self.width = width
    }

    public func makeBody(configuration: Configuration) -> some View {
        FlatToolbarButton(configuration: configuration, isSelected: isSelected,
                          isSegment: isSegment, flexibleWidth: flexibleWidth, isCompact: isCompact,
                          elevatesWhenPressed: elevatesWhenPressed, width: width)
    }

    private struct FlatToolbarButton: View {
        let configuration: ButtonStyleConfiguration
        let isSelected: Bool
        let isSegment: Bool
        let flexibleWidth: Bool
        let isCompact: Bool
        let elevatesWhenPressed: Bool
        let width: CGFloat
        @Environment(\.isEnabled) private var isEnabled
        @StateObject private var hover = HoverState()

        var body: some View {
            let isActive = isSelected || (elevatesWhenPressed && isEnabled && configuration.isPressed)
            configuration.label
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(!isEnabled ? ToolbarColors.disabled : isActive ? ToolbarColors.label : ToolbarColors.secondary)
                .padding(.horizontal, flexibleWidth ? 7 : 0)
                .frame(minWidth: flexibleWidth ? 32 : nil)
                .frame(width: (isSegment || flexibleWidth) ? nil : isCompact ? 26 : width,
                       height: isSegment ? 24 : isCompact ? 22 : 28)
                .background {
                    if isActive {
                        let shape = RoundedRectangle(cornerRadius: isSegment ? 12 : 6, style: .continuous)
                        shape
                            .fill(PaneColors.segmentThumb)
                            .shadow(color: ToolbarColors.thumbShadow, radius: 1.5, y: 0.5)
                            .overlay {
                                shape
                                    .strokeBorder(ToolbarColors.thumbBorder, lineWidth: 0.5)
                            }
                    } else {
                        RoundedRectangle(cornerRadius: isSegment ? 12 : 6, style: .continuous)
                            .fill(isEnabled && configuration.isPressed ? AnyShapeStyle(.fill)
                                  : isEnabled && hover.isHovering ? AnyShapeStyle(.fill.tertiary)
                                  : AnyShapeStyle(.clear))
                    }
                }
                #if os(iOS)
                // Touches count a little above and below the drawn button, without changing the layout.
                .padding(.vertical, isCompact ? 0 : 8)
                .contentShape(Rectangle())
                .padding(.vertical, isCompact ? 0 : -8)
                #else
                .contentShape(.rect(cornerRadius: isSegment ? 12 : 6))
                #endif
                .onHover { hover.isHovering = $0 }
        }
    }
}

/// `@State` is unavailable with the Command Line Tools (see the native-editor skill).
@MainActor
public final class HoverState: ObservableObject {
    @Published public var isHovering = false

    public init() {}
}
