import AppKit
import EditorCore
import PreWorkspaceUI

/// The unified input box's text field, for the input-box keybinding scope.
protocol UnifiedInputField: AnyObject {}
/// A file editor's text view, for the editor keybinding scope.
protocol CodeEditorTextView: AnyObject {}

extension WorkspaceWindowModel {
    /// The keybinding scope of the first responder (the field, when its field editor has focus).
    static func keyFocusScope(of responder: NSResponder?) -> KeyScope? {
        switch responder {
        case is PreTerminalView: .terminal
        case is UnifiedInputField: .inputBox
        case is CodeEditorTextView: .editor
        default: nil
        }
    }
}

/// Runs keybindings that no menu item answers to in the current context: a command's second
/// and later bindings (a menu item shows one shortcut). Menu items keep their own shortcuts,
/// resolved for the focused context (`CommandRegistry.menuShortcut`), so this passes those on.
@MainActor
enum KeybindingDispatch {
    private static var monitor: Any?
    /// While Settings records a shortcut, keys go to the recorder, not to commands.
    static var isRecording = false

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handle(event) ? nil : event
        }
    }

    private static func handle(_ event: NSEvent) -> Bool {
        guard !isRecording,
              let window = NSApp.keyWindow, window.attachedSheet == nil,
              let model = WorkspaceRegistry.shared.windows.first(where: { $0.window === window }) else { return false }
        if [48, 49, 53, 125, 126].contains(event.keyCode),
           event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
           let id = model.imagePasteChat, let editor = window.firstResponder as? NSTextView,
           !editor.hasMarkedText(), editor.selectedRange() == NSRange(location: editor.string.utf16.count, length: 0) {
            let composer = model.chatComposer(for: id)
            let matches = model.slashMatches(for: id)
            if !matches.isEmpty {
                let last = matches.count - 1
                let index = min(composer.slashIndex, last)
                switch event.keyCode {
                case 53: composer.slashDismissed = true
                case 48: model.chooseSlashSkill(matches[index], in: id)
                case 125: composer.slashIndex = min(index + 1, last)
                case 126: composer.slashIndex = max(index - 1, 0)
                default:
                    let name = composer.slashLine.dropFirst().lowercased()
                    guard let exact = matches.first(where: { $0.key == name }) else { return false }
                    model.chooseSlashSkill(exact, in: id)
                }
                return true
            }
        }
        if event.keyCode == 53,
           event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
           handleEscape(in: window, model: model) {
            return true
        }
        guard let key = shortcut(for: event) else { return false }
        // ⌥⌘1–⌥⌘9 open the Go menu's persistent entries in alternate placement (popup for
        // pane entries, pane for popup-default utilities), matching ⌘1–⌘9.
        if key.hasPrefix("cmd+opt+"), key.count == 9, let digit = key.last?.wholeNumberValue, (1...9).contains(digit) {
            let entries = model.persistentEntries.filter { $0.kind != .home }
            let index = digit - 1
            if entries.indices.contains(index) {
                let target = entries[index]
                model.open(target, asPopup: !model.opensAsPopup(target))
            } else {
                NSSound.beep()
            }
            return true
        }
        // ⌘V in a focused chat composer attaches an image, and pastes formatted text as Markdown.
        if key == "cmd+v", model.imagePasteChat != nil, let editor = window.firstResponder as? NSTextView,
           !(editor is CodeEditorTextView) {
            if model.pasteChatImages(.general) { return true }
            if editor.isEditable, !editor.hasMarkedText(), let markdown = PasteboardMarkdown.markdown(from: .general) {
                editor.breakUndoCoalescing()
                editor.insertText(markdown, replacementRange: editor.selectedRange())
                editor.breakUndoCoalescing()
                return true
            }
        }
        let registry = model.commands
        guard let binding = registry.binding(forKey: key, in: model.keyContext) else { return false }
        // Bindings with an explicit Pane/Popup override always run here so they carry `asPopup`
        // even when a menu item displays the same shortcut. Default shortcuts pass through to menus.
        if binding.popup == nil,
           registry.menuShortcut(binding.command) == key,
           menuItem(titled: binding.command.descriptor.title, in: NSApp.mainMenu) {
            return false
        }
        if !model.perform(binding.command, asPopup: binding.popup) { NSSound.beep() }
        return true
    }

    /// Plain Escape unfocuses any pane (or closes revealed swipe actions / popups) unless the
    /// active control owns Escape itself (terminal, input box, IME composition, Find bar, inline form).
    private static func handleEscape(in window: NSWindow, model: WorkspaceWindowModel) -> Bool {
        let responder = window.firstResponder
        // The editor's own cancelOperation closes its Find bar first, then unfocuses the pane.
        if let code = responder as? DiffCodeView, let selection = code.owner?.selection,
           selection.anchor != selection.head, !code.isOccludedByPopup { return false }
        if let table = responder as? PatchTableView, let coordinator = table.coordinator,
           let selection = coordinator.selection, selection.anchor != selection.head,
           !coordinator.patch.occluded { return false }
        if responder is PreTerminalView || responder is CodeEditorTextView { return false }
        if let textView = responder as? NSTextView, textView.hasMarkedText() { return false }
        let owner: NSResponder? = if let editor = responder as? NSTextView, editor.isFieldEditor,
                                     let delegate = editor.delegate as? NSResponder {
            delegate
        } else {
            responder
        }
        if owner is UnifiedInputField { return false }
        if let field = owner as? OccludableTextField, field.handlesEscape { return false }
        if let find = model.activeFindController, find.findState.isPresented {
            if let view = owner as? NSView,
               let findField = find.findState.findField,
               let bar = findField.superview?.superview,
               view.isDescendant(of: bar) {
                return false
            }
            find.closeFind()
            return true
        }
        model.escape()
        return true
    }

    private static var recordingMonitor: Any?

    /// Sends the key window's keys to Settings' recorder, or back to the commands.
    static func record(_ recorder: ShortcutRecorder, _ isOn: Bool) {
        if let recordingMonitor { NSEvent.removeMonitor(recordingMonitor) }
        recordingMonitor = nil
        isRecording = isOn
        guard isOn else { return }
        let window = NSApp.keyWindow
        recordingMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak recorder] event in
            let consumed = MainActor.assumeIsolated {
                guard let recorder, event.window === window else {
                    recorder?.stop()
                    return false
                }
                if event.keyCode == 53, event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
                    recorder.stop()
                } else {
                    recorder.record(shortcut(for: event))
                }
                return true
            }
            return consumed ? nil : event
        }
    }

    /// `cmd+shift+f` for an event with ⌘ or ⌃, nil otherwise.
    static func shortcut(for event: NSEvent) -> String? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.command) || flags.contains(.control) else { return nil }
        let special: [UInt16: String] = [36: "return", 123: "left", 124: "right", 125: "down", 126: "up",
                                         51: "delete", 53: "escape", 48: "tab", 49: "space"]
        guard let base = special[event.keyCode]
                ?? event.characters(byApplyingModifiers: [])?.lowercased(), base.count >= 1 else { return nil }
        var parts: [String] = []
        if flags.contains(.command) { parts.append("cmd") }
        if flags.contains(.control) { parts.append("ctrl") }
        if flags.contains(.option) { parts.append("opt") }
        if flags.contains(.shift) { parts.append("shift") }
        return (parts + [base]).joined(separator: "+")
    }

    private static func menuItem(titled title: String, in menu: NSMenu?) -> Bool {
        guard let menu else { return false }
        // SwiftUI fills its menus in lazily; update before searching, as the input box does.
        menu.update()
        return menu.items.contains { item in
            item.submenu.map { menuItem(titled: title, in: $0) } ?? (item.title == title)
        }
    }
}
