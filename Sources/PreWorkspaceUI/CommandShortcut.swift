import EditorCore
import SwiftUI

public extension KeyboardShortcut {
    /// A registry key such as `cmd+shift+f`.
    init?(chord: String) {
        let parts = chord.split(separator: "+")
        guard let key = parts.last else { return nil }
        var modifiers: EventModifiers = []
        if parts.contains("cmd") { modifiers.insert(.command) }
        if parts.contains("ctrl") { modifiers.insert(.control) }
        if parts.contains("shift") { modifiers.insert(.shift) }
        if parts.contains("opt") { modifiers.insert(.option) }
        let equivalent: KeyEquivalent
        switch key {
        case "return": equivalent = .return
        case "left": equivalent = .leftArrow
        case "right": equivalent = .rightArrow
        case "up": equivalent = .upArrow
        case "down": equivalent = .downArrow
        case "delete": equivalent = .delete
        case "escape": equivalent = .escape
        case "tab": equivalent = .tab
        case "space": equivalent = .space
        default:
            guard key.count == 1, let character = key.first else { return nil }
            equivalent = KeyEquivalent(character)
        }
        self.init(equivalent, modifiers: modifiers)
    }
}

public extension View {
    /// The command's shortcut from the registry (defaults or the person's keybindings), as a
    /// SwiftUI keyboard shortcut for a menu item or key command on either platform.
    func commandShortcut(_ command: EditorCommand, _ registry: CommandRegistry) -> some View {
        keyboardShortcut(registry.menuShortcut(command).flatMap(KeyboardShortcut.init(chord:)))
    }
}
