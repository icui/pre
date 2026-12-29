import EditorCore
import SwiftUI
#if canImport(AppKit)
import AppKit

extension NSColor {
    /// Card text, one notch stronger than the system label colors in Dark Mode (white at 92 /
    /// 68 / 40% instead of 85 / 55 / 25%), because the lifted card lowers their contrast.
    /// Light Mode keeps the system colors.
    public static let paneLabel = paneText(dark: 0.92, light: .labelColor)
    public static let paneSecondaryLabel = paneText(dark: 0.68, light: .secondaryLabelColor)
    public static let paneTertiaryLabel = paneText(dark: 0.40, light: .tertiaryLabelColor)

    private static func paneText(dark alpha: CGFloat, light: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(white: 1, alpha: alpha) : light
        }
    }

    /// The full-screen sidebar, lifted toward `entryCardBackground` so it stays close to panes
    /// while remaining subtly quieter than them above the canvas gutter.
    public static let paneSidebarBackground = NSColor(name: nil) { appearance in
        let base = NSColor.underPageBackgroundColor.usingColorSpace(.sRGB)
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return base?.blended(withFraction: 0.03, of: .white) ?? .underPageBackgroundColor
        }
        return base?.blended(withFraction: 0.5, of: .controlBackgroundColor) ?? .controlBackgroundColor
    }

    /// Lift dark cards above the system under-page surface. Resolve for the drawing
    /// appearance so embedded AppKit editors and SwiftUI cards change together.
    public static let entryCardBackground = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            let base = NSColor.underPageBackgroundColor.usingColorSpace(.sRGB)
            return base?.blended(withFraction: 0.045, of: .white) ?? .controlBackgroundColor
        }
        return .controlBackgroundColor
    }

    /// Soft recessed surface for editable form and filter fields on `entryCardBackground`.
    /// Lighter than raw `.textBackgroundColor` in Dark Mode so inputs read comfortably without
    /// looking harsh, while staying clearly recessed beneath cards and wells.
    public static let paneInputBackground = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return .underPageBackgroundColor
        }
        return .textBackgroundColor
    }
}
#else
import UIKit

extension UIColor {
    /// Match Mac's dark charcoal surface hierarchy on iPad instead of UIKit's pitch-black
    /// dark backgrounds, while keeping Light Mode on native UIKit system colors.
    public static let paneCanvasBackground = paneAdaptive(
        dark: UIColor(red: 0.1569, green: 0.1569, blue: 0.1569, alpha: 1),
        light: .systemGroupedBackground
    )
    /// The full-screen sidebar, lifted toward `entryCardBackground` to match the Mac.
    public static let paneSidebarBackground = paneAdaptive(
        dark: UIColor(red: 0.1917, green: 0.1917, blue: 0.1917, alpha: 1),
        light: UIColor(red: 0.976, green: 0.976, blue: 0.984, alpha: 1)
    )
    public static let entryCardBackground = paneAdaptive(
        dark: UIColor(red: 0.2085, green: 0.2085, blue: 0.2085, alpha: 1),
        light: .secondarySystemGroupedBackground
    )
    public static let paneInputBackground = paneAdaptive(
        dark: UIColor(red: 0.1569, green: 0.1569, blue: 0.1569, alpha: 1),
        light: .secondarySystemBackground
    )
    public static let paneTerminalBackground = paneAdaptive(
        dark: UIColor(red: 0.1176, green: 0.1176, blue: 0.1176, alpha: 1),
        light: .systemBackground
    )

    /// Card text, matching Mac's lifted Dark Mode label opacities (92 / 68 / 40% white) on
    /// `entryCardBackground` and keeping native UIKit label colors in Light Mode.
    public static let paneLabel = paneAdaptive(dark: UIColor(white: 1, alpha: 0.92), light: .label)
    public static let paneSecondaryLabel = paneAdaptive(dark: UIColor(white: 1, alpha: 0.68), light: .secondaryLabel)
    public static let paneTertiaryLabel = paneAdaptive(dark: UIColor(white: 1, alpha: 0.40), light: .tertiaryLabel)

    private static func paneAdaptive(dark: UIColor, light: UIColor) -> UIColor {
        UIColor { $0.userInterfaceStyle == .dark ? dark : light }
    }
}
#endif

extension ShapeStyle where Self == Color {
    /// Secondary and tertiary text inside entry cards. Use these instead of `.secondary` /
    /// `.tertiary`: SwiftUI derives those from the primary style's opacity, so a card-wide
    /// `foregroundStyle` can't raise them without also brightening dividers and control fills.
    public static var paneSecondary: Color { PaneColors.secondary }
    public static var paneTertiary: Color { PaneColors.tertiary }
}

/// Pane colors in SwiftUI form for views shared by the Mac and iPad.
public enum PaneColors {
    #if canImport(AppKit)
    public static var canvasBackground: Color { Color(nsColor: .underPageBackgroundColor) }
    public static var sidebarBackground: Color { Color(nsColor: .paneSidebarBackground) }
    public static var cardBackground: Color { Color(nsColor: .entryCardBackground) }
    public static var secondary: Color { Color(nsColor: .paneSecondaryLabel) }
    public static var tertiary: Color { Color(nsColor: .paneTertiaryLabel) }
    public static var placeholder: Color { Color(nsColor: .placeholderTextColor) }
    public static var inputBackground: Color { Color(nsColor: .paneInputBackground) }
    public static var separator: Color { Color(nsColor: .separatorColor) }
    /// The selected segment's raised surface, on a recessed capsule.
    public static let segmentThumb = Color(nsColor: NSColor(name: nil) { appearance in
        NSColor(white: 1, alpha: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 0.20 : 1)
    })
    #else
    public static var canvasBackground: Color { Color(uiColor: .paneCanvasBackground) }
    public static var sidebarBackground: Color { Color(uiColor: .paneSidebarBackground) }
    public static var cardBackground: Color { Color(uiColor: .entryCardBackground) }
    public static var secondary: Color { Color(uiColor: .paneSecondaryLabel) }
    public static var tertiary: Color { Color(uiColor: .paneTertiaryLabel) }
    public static var placeholder: Color { Color(uiColor: .placeholderText) }
    public static var inputBackground: Color { Color(uiColor: .paneInputBackground) }
    public static var separator: Color { Color(uiColor: .separator) }
    /// The selected segment's raised surface, on a recessed capsule.
    public static let segmentThumb = Color(uiColor: UIColor { UIColor(white: 1, alpha: $0.userInterfaceStyle == .dark ? 0.20 : 1) })
    #endif
}

/// Three depth levels of form, inspector and utility panes:
/// 1. **Pane canvas**: `PaneColors.cardBackground` directly (bars and footers separated by `Divider()`).
/// 2. **Contained card or read-only well** (`paneCardSurface`): `.fill.quaternary` lift and a hairline border.
/// 3. **Editable text** (`paneInputSurface`): recessed `PaneColors.inputBackground` and a hairline border (tint when focused).
extension View {
    /// Contained card, inline form container, or read-only code or command well.
    public func paneCardSurface(cornerRadius: CGFloat = 10) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return background(shape.fill(.fill.quaternary))
            .overlay(shape.strokeBorder(PaneColors.separator.opacity(0.7), lineWidth: 0.5))
    }

    /// Recessed editable text field surface shared across utility/form panes.
    public func paneInputSurface(isFocused: Bool = false, cornerRadius: CGFloat = 6) -> some View {
        background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(PaneColors.inputBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(
                    isFocused ? AnyShapeStyle(.tint) : AnyShapeStyle(PaneColors.separator.opacity(0.8)),
                    lineWidth: isFocused ? 1.5 : 0.5
                )
        )
    }

    /// Enables text selection except while occluded behind a floating popup, preventing
    /// SwiftUI selectable-text cursor rects from bleeding through the popup card.
    public func popupSafeTextSelection() -> some View {
        modifier(PopupSafeTextSelection())
    }
}

/// A SwiftUI `TextField` drawn like `PaneInputField` (plain field on `paneInputSurface`, tint
/// border while focused). Use it instead of `.roundedBorder`, whose own fill doesn't match cards.
private struct PaneTextFieldStyle: ViewModifier {
    @FocusState private var isFocused: Bool

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .focused($isFocused)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .paneInputSurface(isFocused: isFocused, cornerRadius: 6)
    }
}

extension View {
    public func paneTextField() -> some View { modifier(PaneTextFieldStyle()) }
}

extension View {
    /// Push buttons on the Mac. In an iPad form, a row with several default buttons fires all of
    /// them on a tap anywhere in the row; borderless buttons each take only their own taps.
    @ViewBuilder public func rowButtonStyle() -> some View {
        #if os(iOS)
        buttonStyle(.borderless)
        #else
        self
        #endif
    }
}

private struct PopupOccludedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True for views rendered in a background pane behind an active floating popup (or inside
    /// a non-interactive Core Animation opening clone). Used to suppress AppKit hit-testing,
    /// cursor rects, tracking-area cursor updates, and SwiftUI selectable-text I-beam bleed.
    public var isOccludedByPopup: Bool {
        get { self[PopupOccludedKey.self] }
        set { self[PopupOccludedKey.self] = newValue }
    }
}

private struct PopupSafeTextSelection: ViewModifier {
    #if !os(iOS)
    @Environment(\.isOccludedByPopup) private var isOccluded
    #endif

    func body(content: Content) -> some View {
        #if os(iOS)
        // The covered card already blocks touches. Switching selection rebuilds the text and
        // installs recognizers while SwiftUI is updating.
        content.textSelection(.enabled)
        #else
        if isOccluded {
            content.textSelection(.disabled)
        } else {
            content.textSelection(.enabled)
        }
        #endif
    }
}

/// Translucent accent drop-zone highlight shared by Mac and iPad main-area panes.
/// Rounds only the corners the highlight shares with the pane so it follows the card's shape.
public struct DropZoneHighlight: View {
    public static let fill = Color.accentColor.opacity(0.22)

    public let zone: DropZone
    public let size: CGSize

    public init(zone: DropZone, size: CGSize) {
        self.zone = zone
        self.size = size
    }

    public var body: some View {
        let bounds = CGRect(origin: .zero, size: size)
        let rect: CGRect = switch zone {
        case .replace: bounds
        case let .split(edge):
            bounds.divided(
                atDistance: edge == .left || edge == .right ? size.width / 2 : size.height / 2,
                from: rectEdge(for: edge)
            ).slice
        }
        let r = PopupMetrics.cornerRadius
        let shape: UnevenRoundedRectangle = switch zone {
        case .replace: UnevenRoundedRectangle(cornerRadii: .init(topLeading: r, bottomLeading: r, bottomTrailing: r, topTrailing: r))
        case .split(.left): UnevenRoundedRectangle(cornerRadii: .init(topLeading: r, bottomLeading: r))
        case .split(.right): UnevenRoundedRectangle(cornerRadii: .init(bottomTrailing: r, topTrailing: r))
        case .split(.top): UnevenRoundedRectangle(cornerRadii: .init(topLeading: r, topTrailing: r))
        case .split(.bottom): UnevenRoundedRectangle(cornerRadii: .init(bottomLeading: r, bottomTrailing: r))
        }
        shape
            .fill(Self.fill)
            .overlay { shape.strokeBorder(Color.accentColor, lineWidth: 2) }
            .frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)
            .allowsHitTesting(false)
    }

    private func rectEdge(for edge: MainAreaLayout.Edge) -> CGRectEdge {
        switch edge {
        case .left: .minXEdge
        case .right: .maxXEdge
        case .top: .minYEdge
        case .bottom: .maxYEdge
        }
    }
}
