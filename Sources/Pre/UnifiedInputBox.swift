import AppKit
import SwiftUI

/// The single place to search, create and run, centered in the main area's title bar.
/// Its popover sheet comes in step 5.
struct UnifiedInputBox: View {
    @Binding var text: String
    /// Changes when Go › Search, Create, Run (⌘K) asks for focus.
    var focusRequest: Int
    @StateObject private var field = InputFieldState()

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            InputTextField(text: $text, placeholder: "Search, create, run", state: field)
        }
        .padding(.horizontal, 9)
        .frame(height: 28)
        .background {
            RoundedRectangle(cornerRadius: 8).fill(.fill.quaternary)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(field.isFocused ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator),
                              lineWidth: field.isFocused ? 2 : 0.5)
        }
        .contentShape(.rect)
        .onTapGesture { field.focus() }
        .onChange(of: focusRequest) { field.focus() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Unified input")
    }
}

@MainActor
final class InputFieldState: ObservableObject {
    @Published var isFocused = false
    weak var textField: NSTextField?

    /// The field sits in the toolbar's own hosting view, so `@FocusState` can't take focus
    /// from the sidebar list or a text view; making it first responder directly can.
    func focus() {
        guard let textField, let window = textField.window else { return }
        window.makeFirstResponder(textField)
    }
}

/// A borderless AppKit text field: Escape clears it and gives focus back to the window.
private struct InputTextField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let state: InputFieldState

    func makeNSView(context: Context) -> NSTextField {
        let field = FocusReportingTextField()
        field.onFocus = { [weak state] in state?.isFocused = true }
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.placeholderString = placeholder
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.delegate = context.coordinator
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        state.textField = field
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
        state.textField = field
    }

    final class FocusReportingTextField: NSTextField {
        var onFocus: (() -> Void)?
        /// What last had focus other than this field, so Escape can hand focus back (an
        /// editor keeps its selection) instead of leaving nothing focused. Watched on the
        /// window, because by the time `becomeFirstResponder` runs the window has already
        /// taken focus from the previous responder.
        weak var previousResponder: NSResponder?
        private var observation: NSKeyValueObservation?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observation = window?.observe(\.firstResponder, options: [.new]) { [weak self] window, _ in
                MainActor.assumeIsolated {
                    guard let self, let responder = window.firstResponder, responder !== window,
                          responder !== self, (responder as? NSTextView)?.isFieldEditor != true else { return }
                    self.previousResponder = responder
                }
            }
        }

        override func becomeFirstResponder() -> Bool {
            let became = super.becomeFirstResponder()
            if became { onFocus?() }
            return became
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: InputTextField
        init(parent: InputTextField) { self.parent = parent }

        func controlTextDidEndEditing(_ notification: Notification) { parent.state.isFocused = false }
        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
            parent.text = ""
            control.stringValue = ""
            let previous = (control as? FocusReportingTextField)?.previousResponder
            if let view = previous as? NSView, view.window === control.window {
                control.window?.makeFirstResponder(view)
            } else {
                control.window?.makeFirstResponder(nil)
            }
            return true
        }
    }
}
