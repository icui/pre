import Foundation

/// Where a keyboard shortcut applies (PLAN step 13b). Focus scopes name the control with the
/// keys; pane scopes name the kind of the focused pane. More specific scopes win.
public enum KeyScope: String, CaseIterable, Sendable {
    case global
    // The control with keyboard focus.
    case editor, terminal, chat, inputBox, sidebar
    // The focused pane's kind.
    case explorer, find, changes, problems, plan, settings

    public var title: String {
        switch self {
        case .global: "Everywhere"
        case .editor: "Text Editor"
        case .terminal: "Terminal"
        case .chat: "Chat"
        case .inputBox: "Input Box"
        case .sidebar: "Sidebar"
        case .explorer: "File Explorer"
        case .find: "Find"
        case .changes: "Changes"
        case .problems: "Problems"
        case .plan: "Plan"
        case .settings: "Settings"
        }
    }

    public var isFocusScope: Bool { [.editor, .terminal, .chat, .inputBox, .sidebar].contains(self) }
}

/// Where keyboard focus is: the focused control's scope, the focused pane's kind, then global.
public struct KeyContext: Equatable, Hashable, Sendable {
    public var focus: KeyScope?
    public var pane: KeyScope?

    public init(focus: KeyScope? = nil, pane: KeyScope? = nil) {
        self.focus = focus
        self.pane = pane
    }

    public static let global = KeyContext()

    /// Most specific first.
    public var scopes: [KeyScope] { [focus, pane].compactMap { $0 } + [.global] }

    /// 0 for the most specific scope that applies; nil when `scope` doesn't apply here.
    public func rank(_ scope: KeyScope) -> Int? { scopes.firstIndex(of: scope) }

    /// The focus scope for keys used anywhere inside a focused chat, file or terminal.
    public static func focusScope(for kind: SmartEntry.Kind?) -> KeyScope? {
        switch kind {
        case .chat: .chat
        case .file: .editor
        case .terminal: .terminal
        default: nil
        }
    }

    /// The pane scope for a focused entry kind, if it has one.
    public static func paneScope(for kind: SmartEntry.Kind?) -> KeyScope? {
        switch kind {
        case .mainFolder, .referenceFolder, .folder: .explorer
        case .find: .find
        case .changes, .diff, .worktrees, .github: .changes
        case .problems: .problems
        case .plan: .plan
        case .settings: .settings
        default: nil
        }
    }
}

public struct KeyBinding: Hashable, Sendable {
    public enum Source: Hashable, Sendable { case builtIn, user }
    /// Normalized: modifiers in `cmd+ctrl+opt+shift` order, then the key (`cmd+shift+f`).
    public let key: String
    public let command: EditorCommand
    public let scope: KeyScope
    public let source: Source
    /// Placement override for pane-opening commands: `nil` uses default placement, `true` forces
    /// a popup, and `false` forces a pane.
    public let popup: Bool?

    public init(key: String, command: EditorCommand, scope: KeyScope, source: Source, popup: Bool? = nil) {
        self.key = key
        self.command = command
        self.scope = scope
        self.source = source
        self.popup = popup
    }
}

/// Shortcut strings. Chords (VS Code's `cmd+k cmd+s`) are not supported: macOS menus can't
/// show or answer them, and Pre's habit is Just type with the input box (decided 2026-11-24).
public enum KeyChord {
    public static let specialKeys: Set<String> = ["return", "left", "right", "up", "down", "delete", "escape", "tab", "space"]
    static let modifierOrder = ["cmd", "ctrl", "opt", "shift"]
    /// The system's own menu shortcuts and ⌘1–⌘9 / ⌥⌘1–⌥⌘9 (the Go menu's entries) can't be rebound.
    public static let reserved: Set<String> = ["cmd+c", "cmd+x", "cmd+v", "cmd+a", "cmd+q", "cmd+h", "cmd+m"]

    public struct Invalid: Error, Equatable, Sendable { public let message: String }

    public static func normalize(_ raw: String) -> Result<String, Invalid> {
        let parts = raw.lowercased().replacingOccurrences(of: " ", with: "")
            .split(separator: "+", omittingEmptySubsequences: false).map(String.init)
        let modifiers = Set(parts.dropLast())
        guard let last = parts.last, last.count == 1 || specialKeys.contains(last),
              modifiers.contains("cmd") || modifiers.contains("ctrl"),
              modifiers.isSubset(of: modifierOrder), modifiers.count == parts.count - 1 else {
            return .failure(Invalid(message: "Invalid shortcut ‘\(raw)’ (use modifiers cmd, ctrl, opt, shift with cmd or ctrl, then one key)"))
        }
        let shortcut = (modifierOrder.filter(modifiers.contains) + [last]).joined(separator: "+")
        if reserved.contains(shortcut) || (("1"..."9").contains(last) && (modifiers == ["cmd"] || modifiers == ["cmd", "opt"])) {
            return .failure(Invalid(message: "Shortcut \(shortcut) is reserved for a standard menu item"))
        }
        return .success(shortcut)
    }

    /// `⇧⌘F` for `cmd+shift+f`, in the menu's modifier order.
    public static func display(_ shortcut: String) -> String {
        let parts = shortcut.split(separator: "+").map(String.init)
        guard let key = parts.last else { return shortcut }
        let symbols: [String: String] = ["ctrl": "⌃", "opt": "⌥", "shift": "⇧", "cmd": "⌘"]
        let mods = ["ctrl", "opt", "shift", "cmd"].filter(parts.dropLast().contains).compactMap { symbols[$0] }.joined()
        let keys: [String: String] = ["return": "↩", "left": "←", "right": "→", "up": "↑", "down": "↓",
                                      "delete": "⌫", "escape": "⎋", "tab": "⇥", "space": "Space"]
        return mods + (keys[key] ?? key.uppercased())
    }
}

/// One entry of the `commands.keybindings` setting.
public struct KeybindingEntry: Equatable, Sendable {
    public var key: String?
    /// The command ID; a leading `-` in the file sets `removes`.
    public var command: String
    public var when: String?
    /// `{"command": "-find"}` removes `find`'s bindings (only `key`'s, when given).
    public var removes: Bool
    /// Placement override for pane-opening commands: `nil` = default, `true` = popup, `false` = pane.
    public var popup: Bool?

    public init(key: String?, command: String, when: String? = nil, removes: Bool = false, popup: Bool? = nil) {
        self.key = key
        self.command = command
        self.when = when
        self.removes = removes
        self.popup = popup
    }

    /// Reads the setting: a list of `{key, command, when, popup}` objects.
    public static func entries(from value: SettingValue?, problems: inout [String]) -> [KeybindingEntry] {
        switch value {
        case .array(let items):
            return items.enumerated().compactMap { index, item in
                guard case .object(let fields) = item, case .string(var command)? = fields["command"] else {
                    problems.append("Keybinding \(index + 1) needs a \"command\".")
                    return nil
                }
                let removes = command.hasPrefix("-")
                if removes { command.removeFirst() }
                var key: String?
                if let raw = fields["key"] {
                    guard case .string(let k) = raw else {
                        problems.append("Keybinding \(index + 1) has a non-string \"key\".")
                        return nil
                    }
                    key = k
                }
                var popup: Bool?
                if let rawPopup = fields["popup"] {
                    guard case .bool(let flag) = rawPopup else {
                        problems.append("Keybinding \(index + 1) for ‘\(command)’ has a non-boolean \"popup\".")
                        return nil
                    }
                    popup = flag
                }
                if !removes, key?.isEmpty ?? true {
                    problems.append("Keybinding \(index + 1) for ‘\(command)’ needs a \"key\".")
                    return nil
                }
                return KeybindingEntry(key: key, command: command, when: fields["when"]?.stringValue,
                                       removes: removes, popup: popup)
            }
        case nil, .null:
            return []
        default:
            problems.append("Expected a list of keybindings.")
            return []
        }
    }

    /// The setting with `key` added to `command`'s bindings in `scope` (its default when nil).
    public static func adding(_ key: String, command: EditorCommand, scope: KeyScope? = nil,
                              popup: Bool? = nil, to value: SettingValue?) -> SettingValue? {
        var list = normalizedList(value)
        let when = scope.flatMap { $0 == command.defaultScope ? nil : $0.rawValue }
        let effectivePopup = command.supportsPopupBinding ? popup : nil
        list.removeAll { !$0.removes && $0.command == command.rawValue && $0.key == key && $0.when == when }
        // Adding back a removed built-in shortcut just drops its removal.
        let targetScope = scope ?? command.defaultScope
        if command.builtInBindings.contains(where: { $0.key == key && $0.scope == targetScope && $0.popup == effectivePopup }),
           let index = list.firstIndex(where: {
               $0.removes && $0.command == command.rawValue && $0.key == key
                   && ($0.when == nil || $0.when == targetScope.rawValue)
           }) {
            list.remove(at: index)
        } else {
            list.append(KeybindingEntry(key: key, command: command.rawValue, when: when, popup: effectivePopup))
        }
        return list.isEmpty ? nil : .array(list.map(\.settingValue))
    }

    /// The setting without `binding`: the person's entry is dropped; a built-in one gets a
    /// `"-command"` entry for its key.
    public static func removing(_ binding: KeyBinding, from value: SettingValue?) -> SettingValue? {
        var list = normalizedList(value)
        switch binding.source {
        case .user:
            list.removeAll { !$0.removes && $0.command == binding.command.rawValue && $0.key == binding.key
                && ($0.when ?? binding.command.defaultScope.rawValue) == binding.scope.rawValue }
        case .builtIn:
            list.append(KeybindingEntry(key: binding.key, command: binding.command.rawValue,
                                        when: binding.scope.rawValue, removes: true))
        }
        return list.isEmpty ? nil : .array(list.map(\.settingValue))
    }

    /// True when the setting has entries for `command` (Reset applies).
    public static func customizes(_ command: EditorCommand, in value: SettingValue?) -> Bool {
        normalizedList(value).contains { $0.command == command.rawValue }
    }

    /// The entries with their keys normalized.
    static func normalizedList(_ value: SettingValue?) -> [KeybindingEntry] {
        var ignored: [String] = []
        return entries(from: value, problems: &ignored).map { entry in
            var entry = entry
            if let raw = entry.key, case .success(let normalized) = KeyChord.normalize(raw) {
                entry.key = normalized
            }
            return entry
        }
    }

    var settingValue: SettingValue {
        var fields: [String: SettingValue] = ["command": .string((removes ? "-" : "") + command)]
        if let key { fields["key"] = .string(key) }
        if let when { fields["when"] = .string(when) }
        if let popup, !removes { fields["popup"] = .bool(popup) }
        return .object(fields)
    }

    /// The setting with `command`'s entries replaced: `key` binds it (in `when`, or its default
    /// scope), nil removes its built-in shortcut, and `reset` drops the person's entries for it
    /// so the default returns.
    public static func setting(_ value: SettingValue?, command: EditorCommand, key: String?,
                               when: KeyScope? = nil, reset: Bool = false) -> SettingValue? {
        var entries = normalizedList(value)
        entries.removeAll { $0.command == command.rawValue }
        if !reset {
            entries.append(KeybindingEntry(key: nil, command: command.rawValue, removes: true))
            if let key {
                entries.append(KeybindingEntry(key: key, command: command.rawValue,
                                               when: when.flatMap { $0 == command.defaultScope ? nil : $0.rawValue }))
            }
        }
        return entries.isEmpty ? nil : .array(entries.map(\.settingValue))
    }
}
