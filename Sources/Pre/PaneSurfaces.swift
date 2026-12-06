import AppKit
import SwiftUI

extension NSColor {
    /// Card text, one notch stronger than the system label colors in Dark Mode (white at 92 /
    /// 68 / 40% instead of 85 / 55 / 25%), because the lifted card lowers their contrast.
    /// Light Mode keeps the system colors.
    static let paneLabel = paneText(dark: 0.92, light: .labelColor)
    static let paneSecondaryLabel = paneText(dark: 0.68, light: .secondaryLabelColor)
    static let paneTertiaryLabel = paneText(dark: 0.40, light: .tertiaryLabelColor)

    private static func paneText(dark alpha: CGFloat, light: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(white: 1, alpha: alpha) : light
        }
    }

    /// Soft recessed surface for editable form and filter fields on `entryCardBackground`.
    /// Lighter than raw `.textBackgroundColor` in Dark Mode so inputs read comfortably without
    /// looking harsh, while staying clearly recessed beneath cards and wells.
    static let paneInputBackground = NSColor(name: nil) { appearance in
        if appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
            return .underPageBackgroundColor
        }
        return .textBackgroundColor
    }
}

/// Shared surface styling for Pre's form, inspector, and utility panes on `NSColor.entryCardBackground`.
///
/// Three consistent depth levels:
/// 1. **Pane canvas**: `NSColor.entryCardBackground` directly (bars/footers separated by `Divider()`).
/// 2. **Contained card / read-only well** (`.paneCardSurface`): `.fill.quaternary` lift + hairline `.separator` border.
/// 3. **Editable text input** (`.paneInputSurface`): soft recessed `NSColor.paneInputBackground` + hairline `.separator` border (`.tint` when focused).
extension View {
    /// Contained card, inline form container, or read-only code/command well on `entryCardBackground`.
    func paneCardSurface(cornerRadius: CGFloat = 10) -> some View {
        background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(.fill.quaternary)
        )
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.7), lineWidth: 0.5)
        )
    }

    /// Recessed editable text field surface shared across utility/form panes.
    func paneInputSurface(isFocused: Bool = false, cornerRadius: CGFloat = 6) -> some View {
        background(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color(nsColor: .paneInputBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(
                    isFocused ? AnyShapeStyle(.tint) : AnyShapeStyle(Color(nsColor: .separatorColor).opacity(0.8)),
                    lineWidth: isFocused ? 1.5 : 0.5
                )
        )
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

extension ShapeStyle where Self == Color {
    /// Secondary and tertiary text inside entry cards. Use these instead of `.secondary` /
    /// `.tertiary`: SwiftUI derives those from the primary style's opacity, so a card-wide
    /// `foregroundStyle` can't raise them without also brightening dividers and control fills.
    static var paneSecondary: Color { Color(nsColor: .paneSecondaryLabel) }
    static var paneTertiary: Color { Color(nsColor: .paneTertiaryLabel) }
}

extension View {
    func paneTextField() -> some View { modifier(PaneTextFieldStyle()) }
}

@MainActor
private final class PaneInputFocusState: ObservableObject {
    @Published var isFocused = false
    weak var field: OccludableTextField?

    func focus() {
        guard let field, let window = field.window else { return }
        if window.firstResponder !== field.currentEditor() {
            window.makeFirstResponder(field)
        }
    }
}

/// Single-line editable form field styled with `paneInputSurface` and backed by
/// `OccludableTextField` so focus rings, IME, `PopupCursorShield`, Return/Esc, and Just-Type
/// exclusion behave consistently across `WorktreesView` and `TasksEditorView`.
struct PaneInputField: View {
    @Binding var text: String
    let placeholder: String
    var font: NSFont = .systemFont(ofSize: 13)
    var focusRequest: Int = 0
    var accessibilityID: String = ""
    var onTextChanged: () -> Void = {}
    var onSubmit: (() -> Void)? = nil
    var onEscape: (() -> Void)? = nil
    var onTab: (() -> Void)? = nil
    @StateObject private var focus = PaneInputFocusState()

    var body: some View {
        PaneAppKitTextField(
            text: $text,
            placeholder: placeholder,
            font: font,
            focusRequest: focusRequest,
            accessibilityID: accessibilityID,
            onRegisterField: { focus.field = $0 },
            onFocusChange: { focused in
                if focus.isFocused != focused { focus.isFocused = focused }
            },
            onTextChanged: onTextChanged,
            onSubmit: onSubmit,
            onEscape: onEscape,
            onTab: onTab
        )
        .frame(maxWidth: .infinity, minHeight: 20, maxHeight: 20)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .paneInputSurface(isFocused: focus.isFocused, cornerRadius: 6)
        .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .onTapGesture { focus.focus() }
    }
}

private struct PaneAppKitTextField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let font: NSFont
    let focusRequest: Int
    let accessibilityID: String
    let onRegisterField: (OccludableTextField) -> Void
    let onFocusChange: (Bool) -> Void
    let onTextChanged: () -> Void
    let onSubmit: (() -> Void)?
    let onEscape: (() -> Void)?
    let onTab: (() -> Void)?
    @Environment(\.isOccludedByPopup) private var isOccluded

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> OccludableTextField {
        let field = OccludableTextField()
        field.isOccludedByPopup = isOccluded
        field.handlesEscape = onEscape != nil
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = font
        field.placeholderString = placeholder
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = context.coordinator
        field.onFocusChange = onFocusChange
        if !accessibilityID.isEmpty {
            field.setAccessibilityIdentifier(accessibilityID)
        }
        field.stringValue = text
        onRegisterField(field)
        return field
    }

    func updateNSView(_ field: OccludableTextField, context: Context) {
        field.isOccludedByPopup = isOccluded
        field.handlesEscape = onEscape != nil
        field.onFocusChange = onFocusChange
        onRegisterField(field)
        context.coordinator.parent = self
        if field.font != font {
            field.font = font
        }
        if field.placeholderString != placeholder {
            field.placeholderString = placeholder
        }
        if field.stringValue != text {
            field.stringValue = text
        }
        if focusRequest > 0 && context.coordinator.lastFocusRequest != focusRequest {
            context.coordinator.lastFocusRequest = focusRequest
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak field] in
                guard let field, let window = field.window else { return }
                window.makeFirstResponder(field)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: PaneAppKitTextField
        var lastFocusRequest: Int = 0

        init(parent: PaneAppKitTextField) {
            self.parent = parent
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            parent.onFocusChange(true)
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            parent.onFocusChange(false)
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            let next = field.stringValue
            if parent.text != next {
                parent.text = next
                parent.onTextChanged()
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch commandSelector {
            case #selector(NSResponder.cancelOperation(_:)):
                if let onEscape = parent.onEscape {
                    onEscape()
                    return true
                }
                return false
            case #selector(NSResponder.insertNewline(_:)),
                 #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                if let onSubmit = parent.onSubmit {
                    onSubmit()
                    return true
                }
                return false
            case #selector(NSResponder.insertTab(_:)):
                if let onTab = parent.onTab {
                    onTab()
                    return true
                }
                return false
            default:
                return false
            }
        }
    }
}
