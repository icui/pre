import SwiftUI
#if canImport(AppKit)
import AppKit

/// Implemented by AppKit container views hosted via `NSViewRepresentable` (such as code editors,
/// search fields, and embedded terminals) so the Mac's `PopupEventOcclusionGuard` can drop all
/// tracking-area and cursor-update events destined for their entire subtree while occluded.
@MainActor
public protocol PopupOccludableView: NSView {
    var isOccludedByPopup: Bool { get }
}

public typealias FindFieldView = NSTextField

// MARK: - AppKit NSTextField Wrapper (instant focus, select-all, Esc & arrow handling)

public final class OccludableTextField: NSTextField, PopupOccludableView {
    /// True when the field's delegate handles Escape itself (e.g. closing an inline Find bar or form).
    public var handlesEscape = false
    public var isOccludedByPopup: Bool = false {
        didSet {
            guard oldValue != isOccludedByPopup else { return }
            window?.invalidateCursorRects(for: self)
        }
    }

    public override func hitTest(_ point: NSPoint) -> NSView? {
        if isOccludedByPopup { return nil }
        return super.hitTest(point)
    }

    public override func resetCursorRects() {
        if isOccludedByPopup { return }
        super.resetCursorRects()
    }

    public var onFocusChange: ((Bool) -> Void)?

    public override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocusChange?(true) }
        return ok
    }

    public override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        onFocusChange?(false)
    }

    public override func cursorUpdate(with event: NSEvent) {
        if isOccludedByPopup { return }
        super.cursorUpdate(with: event)
    }
}

public struct FindSearchField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let focusRequest: Int
    var canAutoFocus: Bool = true
    let accessibilityID: String
    let onTextChanged: () -> Void
    let onSubmit: () -> Void
    var onShiftSubmit: (() -> Void)? = nil
    let onEscape: () -> Void
    var onMoveDown: (() -> Void)? = nil
    var onMoveUp: (() -> Void)? = nil
    var onTab: (() -> Void)? = nil
    var onBacktab: (() -> Void)? = nil
    var onRegisterField: ((NSTextField) -> Void)? = nil
    @Environment(\.isOccludedByPopup) private var isOccluded

    public init(
        text: Binding<String>,
        placeholder: String,
        focusRequest: Int,
        canAutoFocus: Bool = true,
        accessibilityID: String,
        onTextChanged: @escaping () -> Void,
        onSubmit: @escaping () -> Void,
        onShiftSubmit: (() -> Void)? = nil,
        onEscape: @escaping () -> Void,
        onMoveDown: (() -> Void)? = nil,
        onMoveUp: (() -> Void)? = nil,
        onTab: (() -> Void)? = nil,
        onBacktab: (() -> Void)? = nil,
        onRegisterField: ((FindFieldView) -> Void)? = nil
    ) {
        _text = text
        self.placeholder = placeholder
        self.focusRequest = focusRequest
        self.canAutoFocus = canAutoFocus
        self.accessibilityID = accessibilityID
        self.onTextChanged = onTextChanged
        self.onSubmit = onSubmit
        self.onShiftSubmit = onShiftSubmit
        self.onEscape = onEscape
        self.onMoveDown = onMoveDown
        self.onMoveUp = onMoveUp
        self.onTab = onTab
        self.onBacktab = onBacktab
        self.onRegisterField = onRegisterField
    }

    public func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    public func makeNSView(context: Context) -> NSTextField {
        let field = OccludableTextField()
        field.isOccludedByPopup = isOccluded
        field.handlesEscape = true
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13)
        field.placeholderString = placeholder
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = context.coordinator
        field.setAccessibilityIdentifier(accessibilityID)
        field.stringValue = text
        context.coordinator.field = field
        onRegisterField?(field)
        return field
    }

    public func updateNSView(_ field: NSTextField, context: Context) {
        if let occludable = field as? OccludableTextField {
            occludable.isOccludedByPopup = isOccluded
        }
        context.coordinator.parent = self
        onRegisterField?(field)
        if field.placeholderString != placeholder {
            field.placeholderString = placeholder
        }
        if field.stringValue != text {
            field.stringValue = text
        }
        if canAutoFocus && focusRequest > 0 && context.coordinator.lastFocusRequest != focusRequest {
            context.coordinator.lastFocusRequest = focusRequest
            DispatchQueue.main.async {
                guard let window = field.window else { return }
                window.makeFirstResponder(field)
                if let editor = field.currentEditor() {
                    editor.selectAll(nil)
                }
            }
        }
    }

    @MainActor
    public final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: FindSearchField
        weak var field: NSTextField?
        var lastFocusRequest: Int = 0

        init(parent: FindSearchField) {
            self.parent = parent
        }

        public func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            let next = field.stringValue
            if parent.text != next {
                parent.text = next
                parent.onTextChanged()
            }
        }

        public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            switch commandSelector {
            case #selector(NSResponder.cancelOperation(_:)):
                parent.onEscape()
                return true
            case #selector(NSResponder.insertNewline(_:)),
                 #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                let shift = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
                if shift, let onShiftSubmit = parent.onShiftSubmit {
                    onShiftSubmit()
                } else {
                    parent.onSubmit()
                }
                return true
            case #selector(NSResponder.insertTab(_:)):
                if let onTab = parent.onTab {
                    onTab()
                    return true
                }
                return false
            case #selector(NSResponder.insertBacktab(_:)):
                if let onBacktab = parent.onBacktab {
                    onBacktab()
                    return true
                }
                return false
            case #selector(NSResponder.moveDown(_:)):
                if let onMoveDown = parent.onMoveDown {
                    onMoveDown()
                    return true
                }
                return false
            case #selector(NSResponder.moveUp(_:)):
                if let onMoveUp = parent.onMoveUp {
                    onMoveUp()
                    return true
                }
                return false
            default:
                return false
            }
        }
    }
}

#else
import UIKit

public typealias FindFieldView = UITextField

/// The find bar's text field on iPad, with the Mac field's keys: Return and ⇧Return step through
/// matches, Tab moves between Find and Replace, and Esc closes the bar.
public struct FindSearchField: UIViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let focusRequest: Int
    let canAutoFocus: Bool
    let accessibilityID: String
    let onTextChanged: () -> Void
    let onSubmit: () -> Void
    let onShiftSubmit: (() -> Void)?
    let onEscape: () -> Void
    let onMoveDown: (() -> Void)?
    let onMoveUp: (() -> Void)?
    let onTab: (() -> Void)?
    let onBacktab: (() -> Void)?
    let onRegisterField: ((FindFieldView) -> Void)?

    public init(
        text: Binding<String>,
        placeholder: String,
        focusRequest: Int,
        canAutoFocus: Bool = true,
        accessibilityID: String,
        onTextChanged: @escaping () -> Void,
        onSubmit: @escaping () -> Void,
        onShiftSubmit: (() -> Void)? = nil,
        onEscape: @escaping () -> Void,
        onMoveDown: (() -> Void)? = nil,
        onMoveUp: (() -> Void)? = nil,
        onTab: (() -> Void)? = nil,
        onBacktab: (() -> Void)? = nil,
        onRegisterField: ((FindFieldView) -> Void)? = nil
    ) {
        _text = text
        self.placeholder = placeholder
        self.focusRequest = focusRequest
        self.canAutoFocus = canAutoFocus
        self.accessibilityID = accessibilityID
        self.onTextChanged = onTextChanged
        self.onSubmit = onSubmit
        self.onShiftSubmit = onShiftSubmit
        self.onEscape = onEscape
        self.onMoveDown = onMoveDown
        self.onMoveUp = onMoveUp
        self.onTab = onTab
        self.onBacktab = onBacktab
        self.onRegisterField = onRegisterField
    }

    public func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    public func makeUIView(context: Context) -> KeyField {
        let field = KeyField()
        field.font = .preferredFont(forTextStyle: .callout)
        field.adjustsFontForContentSizeCategory = true
        field.textColor = .paneLabel
        field.placeholder = placeholder
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.spellCheckingType = .no
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.smartInsertDeleteType = .no
        field.inlinePredictionType = .no
        field.returnKeyType = .search
        field.accessibilityIdentifier = accessibilityID
        field.accessibilityLabel = placeholder.trimmingCharacters(in: CharacterSet(charactersIn: "…"))
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.text = text
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        onRegisterField?(field)
        return field
    }

    public func updateUIView(_ field: KeyField, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        field.onShiftSubmit = onShiftSubmit
        field.onEscape = onEscape
        field.onMoveDown = onMoveDown
        field.onMoveUp = onMoveUp
        field.onTab = onTab
        field.onBacktab = onBacktab
        onRegisterField?(field)
        if field.text != text { field.text = text }
        if canAutoFocus, focusRequest > 0, coordinator.lastFocusRequest != focusRequest {
            coordinator.lastFocusRequest = focusRequest
            field.focusWhenShown()
        }
    }

    @MainActor
    public final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: FindSearchField
        var lastFocusRequest = 0

        init(parent: FindSearchField) { self.parent = parent }

        @objc func changed(_ field: UITextField) {
            let next = field.text ?? ""
            guard parent.text != next else { return }
            parent.text = next
            parent.onTextChanged()
        }

        public func textFieldShouldReturn(_ field: UITextField) -> Bool {
            parent.onSubmit()
            return false
        }
    }

    public final class KeyField: UITextField {
        fileprivate var onShiftSubmit: (() -> Void)?
        fileprivate var onEscape: (() -> Void)?
        fileprivate var onMoveDown: (() -> Void)?
        fileprivate var onMoveUp: (() -> Void)?
        fileprivate var onTab: (() -> Void)?
        fileprivate var onBacktab: (() -> Void)?
        private var wantsFocus = false

        /// Takes the keyboard with its text selected, now or once the bar is on screen.
        func focusWhenShown() {
            wantsFocus = true
            DispatchQueue.main.async { self.takeWantedFocus() }
        }

        private func takeWantedFocus() {
            guard wantsFocus, window != nil, isFirstResponder || becomeFirstResponder() else { return }
            wantsFocus = false
            selectAll(nil)
        }

        public override func didMoveToWindow() {
            super.didMoveToWindow()
            if wantsFocus, window != nil { DispatchQueue.main.async { self.takeWantedFocus() } }
        }

        /// Keeps the iPadOS shortcut bar off the bottom of the screen with a hardware keyboard.
        public override var inputAssistantItem: UITextInputAssistantItem {
            let item = super.inputAssistantItem
            if !item.leadingBarButtonGroups.isEmpty { item.leadingBarButtonGroups = [] }
            if !item.trailingBarButtonGroups.isEmpty { item.trailingBarButtonGroups = [] }
            return item
        }

        public override var keyCommands: [UIKeyCommand]? {
            // An input method takes these keys while it is composing.
            guard markedTextRange == nil else { return nil }
            var commands = [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escape))]
            if onShiftSubmit != nil { commands.append(UIKeyCommand(input: "\r", modifierFlags: .shift, action: #selector(shiftSubmit))) }
            if onTab != nil { commands.append(UIKeyCommand(input: "\t", modifierFlags: [], action: #selector(tab))) }
            if onBacktab != nil { commands.append(UIKeyCommand(input: "\t", modifierFlags: .shift, action: #selector(backtab))) }
            if onMoveDown != nil { commands.append(UIKeyCommand(input: UIKeyCommand.inputDownArrow, modifierFlags: [], action: #selector(moveDown))) }
            if onMoveUp != nil { commands.append(UIKeyCommand(input: UIKeyCommand.inputUpArrow, modifierFlags: [], action: #selector(moveUp))) }
            commands.forEach { $0.wantsPriorityOverSystemBehavior = true }
            return commands
        }

        @objc private func escape() { onEscape?() }
        @objc private func shiftSubmit() { onShiftSubmit?() }
        @objc private func moveDown() { onMoveDown?() }
        @objc private func moveUp() { onMoveUp?() }
        @objc private func tab() { onTab?() }
        @objc private func backtab() { onBacktab?() }
    }
}
#endif
