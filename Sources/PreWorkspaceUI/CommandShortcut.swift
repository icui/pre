import EditorCore
import SwiftUI

public extension View {
    /// The command's shortcut from the registry (defaults or the person's keybindings), as a
    /// SwiftUI keyboard shortcut for a menu item or key command on either platform.
    func commandShortcut(_ command: EditorCommand, _ registry: CommandRegistry) -> some View {
        let parts = registry.menuShortcut(command)?.split(separator: "+") ?? []
        var modifiers: EventModifiers = []
        if parts.contains("cmd") { modifiers.insert(.command) }
        if parts.contains("ctrl") { modifiers.insert(.control) }
        if parts.contains("shift") { modifiers.insert(.shift) }
        if parts.contains("opt") { modifiers.insert(.option) }
        return keyboardShortcut(parts.last.map { key in
            let equivalent: KeyEquivalent
            switch key {
            case "return": equivalent = .return
            case "left": equivalent = .leftArrow
            case "right": equivalent = .rightArrow
            case "up": equivalent = .upArrow
            case "down": equivalent = .downArrow
            case "delete": equivalent = .delete
            default: equivalent = KeyEquivalent(Character(String(key)))
            }
            return KeyboardShortcut(equivalent, modifiers: modifiers)
        })
    }
}

