import AppKit
import SwiftUI

/// Shared surface styling for Pre's form, inspector, and utility panes on `NSColor.entryCardBackground`.
///
/// Three consistent depth levels:
/// 1. **Pane canvas**: `NSColor.entryCardBackground` directly (bars/footers separated by `Divider()`, no `.bar` / dark `Form` backdrop mismatch).
/// 2. **Contained card / read-only well** (`.paneCardSurface`): `.fill.quaternary` lift + hairline `.separator` border.
/// 3. **Editable text input** (`.paneInputSurface`): recessed `NSColor.textBackgroundColor` + hairline `.separator` border (`.tint` when focused), matching `.textFieldStyle(.roundedBorder)`.
extension View {
    /// Contained card, inline form container, or read-only code/command well on `entryCardBackground`.
    func paneCardSurface(cornerRadius: CGFloat = 10) -> some View {
        background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(.fill.quaternary)
        )
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(.separator.opacity(0.7), lineWidth: 0.5)
        )
    }

    /// Recessed editable text field surface matching macOS `.textFieldStyle(.roundedBorder)`.
    func paneInputSurface(isFocused: Bool = false, cornerRadius: CGFloat = 6) -> some View {
        background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(
                    isFocused ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator.opacity(0.8)),
                    lineWidth: isFocused ? 1.5 : 0.5
                )
        )
    }
}
