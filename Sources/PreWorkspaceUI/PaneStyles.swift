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
    public static var cardBackground: Color { Color(nsColor: .entryCardBackground) }
    public static var secondary: Color { Color(nsColor: .paneSecondaryLabel) }
    public static var tertiary: Color { Color(nsColor: .paneTertiaryLabel) }
    public static var placeholder: Color { Color(nsColor: .placeholderTextColor) }
    public static var inputBackground: Color { Color(nsColor: .paneInputBackground) }
    public static var separator: Color { Color(nsColor: .separatorColor) }
    #else
    public static var cardBackground: Color { Color(uiColor: .secondarySystemGroupedBackground) }
    public static var secondary: Color { Color(uiColor: .secondaryLabel) }
    public static var tertiary: Color { Color(uiColor: .tertiaryLabel) }
    public static var placeholder: Color { Color(uiColor: .placeholderText) }
    public static var inputBackground: Color { Color(uiColor: .secondarySystemBackground) }
    public static var separator: Color { Color(uiColor: .separator) }
    #endif
}

extension View {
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
    @Environment(\.isOccludedByPopup) private var isOccluded

    func body(content: Content) -> some View {
        if isOccluded {
            content.textSelection(.disabled)
        } else {
            content.textSelection(.enabled)
        }
    }
}
