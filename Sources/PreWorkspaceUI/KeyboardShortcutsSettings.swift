import EditorCore
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Records the next shortcut typed while a command row is recording. `capture` starts and stops
/// the app's key capture, which keeps the keys from its menus; Escape cancels.
@MainActor
public final class ShortcutRecorder: ObservableObject {
    @Published private(set) var command: EditorCommand?
    /// Where the recorded shortcut applies.
    @Published var scope: KeyScope = .global
    /// Placement override when recording a pane-opening command: `nil` = default, `false` = pane, `true` = popup.
    @Published var popup: Bool? = nil
    @Published private(set) var message: String?
    private var onKey: ((String) -> Void)?
    private let capture: (ShortcutRecorder, Bool) -> Void

    init(capture: @escaping (ShortcutRecorder, Bool) -> Void) { self.capture = capture }

    func start(_ command: EditorCommand, onKey: @escaping (String) -> Void) {
        stop()
        self.command = command
        scope = command.defaultScope
        popup = nil
        message = nil
        self.onKey = onKey
        capture(self, true)
    }

    public func stop() {
        guard command != nil else { return }
        command = nil
        popup = nil
        onKey = nil
        message = nil
        capture(self, false)
    }

    /// A key typed while recording, such as `cmd+shift+f`; nil without ⌘ or ⌃.
    public func record(_ raw: String?) {
        guard let raw else {
            message = "Use ⌘ or ⌃ with a key. Esc cancels."
            return
        }
        switch KeyChord.normalize(raw) {
        case .success(let key):
            // Before `stop`, which clears the chosen place and placement.
            onKey?(key)
            stop()
        case .failure(let error):
            message = error.message
        }
    }
}

/// Settings › Keyboard: every command with its shortcuts, where each applies, and what it
/// replaces or clashes with. Edits go to the global settings file (keybindings are global).
public struct KeyboardShortcutsSections: View {
    public static let settingKey = "commands.keybindings"
    let value: SettingValue?
    let commands: [EditorCommand]
    let scopes: [KeyScope]
    let query: String
    let edit: (_ change: (SettingValue?) -> SettingValue?) -> Void
    @StateObject private var recorder: ShortcutRecorder

    /// `value` is the global `commands.keybindings`; `edit` applies a change to what's saved by then,
    /// which may have changed since this view was drawn. `commands` and `scopes` are the ones the app has.
    public init(value: SettingValue?, commands: [EditorCommand] = EditorCommand.allCases, scopes: [KeyScope] = KeyScope.allCases,
                query: String, capture: @escaping (ShortcutRecorder, Bool) -> Void, edit: @escaping (_ change: (SettingValue?) -> SettingValue?) -> Void) {
        self.value = value
        self.commands = commands
        self.scopes = scopes
        self.query = query
        self.edit = edit
        _recorder = StateObject(wrappedValue: ShortcutRecorder(capture: capture))
    }

    private var registry: CommandRegistry { CommandRegistry(overrides: value, commands: commands) }

    /// How many commands a Settings search finds.
    public static func matchCount(_ query: String, value: SettingValue?, commands: [EditorCommand] = EditorCommand.allCases) -> Int {
        let registry = CommandRegistry(overrides: value, commands: commands)
        return commands.filter { matches($0, query: query, registry: registry) }.count
    }

    private static func matches(_ command: EditorCommand, query: String, registry: CommandRegistry) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return true }
        let keys = (registry.bindings + registry.conflicts.keys).filter { $0.command == command }
        let words = [command.descriptor.title, command.rawValue, command.descriptor.category, "keyboard", "shortcut"]
            + keys.flatMap { [$0.key, KeyChord.display($0.key), $0.scope.title, $0.popup.map { $0 ? "popup" : "pane" } ?? ""] }
        return words.contains { $0.lowercased().contains(q) }
    }

    public var body: some View {
        let registry = registry
        Section {
            Text("Shortcuts apply in every window. A shortcut for a specific place (Text Editor, Terminal…) wins over one for Everywhere, and yours win over the built-in ones.")
                .font(.callout)
                .foregroundStyle(.paneSecondary)
        }
        let problems = registry.problems
        if !problems.isEmpty {
            Section("Shortcut Problems") {
                ForEach(problems, id: \.self) { problem in
                    Label(problem, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                        .font(.callout)
                }
            }
        }
        let commands = commands.filter { Self.matches($0, query: query, registry: registry) }
        let categories = ["Pre", "File", "Edit", "View", "Go", "Workspace", "Sidebar", "Git", "Tasks", "Plan", "Help"]
        ForEach(categories, id: \.self) { category in
            let rows = commands.filter { $0.descriptor.category == category }
            if !rows.isEmpty {
                Section(category == "Pre" ? "App" : category) {
                    ForEach(rows, id: \.self) { command in
                        KeyboardShortcutRow(command: command, registry: registry, scopes: scopes, recorder: recorder,
                                            edit: edit, value: value)
                    }
                }
            }
        }
        .onDisappear { recorder.stop() }
    }
}

private struct KeyboardShortcutRow: View {
    let command: EditorCommand
    let registry: CommandRegistry
    let scopes: [KeyScope]
    @ObservedObject var recorder: ShortcutRecorder
    let edit: (_ change: (SettingValue?) -> SettingValue?) -> Void
    let value: SettingValue?

    private var bindings: [KeyBinding] {
        let conflicts = registry.conflicts.keys.filter { $0.command == command && $0.source == .user }
        return registry.bindings.filter { $0.command == command } + conflicts.sorted { ($0.key, $0.scope.rawValue) < ($1.key, $1.scope.rawValue) }
    }
    private var isRecording: Bool { recorder.command == command }

    /// What this command's bindings replaced, what replaced its built-in ones, and clashes.
    private var notes: [(text: String, isProblem: Bool)] {
        var notes: [(String, Bool)] = []
        for pair in registry.shadowed {
            if pair.winner.command == command {
                notes.append(("\(KeyChord.display(pair.winner.key)) overrides \(pair.loser.command.descriptor.title)", false))
            } else if pair.loser.command == command {
                notes.append(("\(KeyChord.display(pair.loser.key)) is used by \(pair.winner.command.descriptor.title)", false))
            }
        }
        for binding in bindings where binding.scope != .global {
            for other in registry.bindings where other.key == binding.key && other.scope == .global && other.command != command {
                notes.append(("\(KeyChord.display(binding.key)) overrides \(other.command.descriptor.title) in \(binding.scope.title)", false))
            }
        }
        for problem in Set(registry.conflicts.filter { $0.key.command == command }.values).sorted() {
            notes.append((problem, true))
        }
        return notes
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(command.descriptor.title)
                    .help(command.rawValue)
                Spacer(minLength: 8)
                ForEach(bindings, id: \.self) { binding in
                    ShortcutPill(binding: binding) {
                        edit { KeybindingEntry.removing(binding, from: $0) }
                    }
                }
                if isRecording {
                    #if os(macOS)
                    recordingControls
                    #endif
                } else {
                    Button {
                        recorder.start(command) { [recorder] key in
                            edit { KeybindingEntry.adding(key, command: command, scope: recorder.scope,
                                                          popup: recorder.popup, to: $0) }
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(.borderless)
                    .help("Record a shortcut")
                    .accessibilityLabel("Add shortcut for \(command.descriptor.title)")
                }
                Button("Reset") { edit { KeybindingEntry.setting($0, command: command, key: nil, reset: true) } }
                    .buttonStyle(.borderless)
                    .disabled(!KeybindingEntry.customizes(command, in: value))
                    .accessibilityLabel("Reset shortcuts for \(command.descriptor.title)")
            }
            #if os(iOS)
            // A line of their own: the row has no room for them in a narrow pane.
            if isRecording {
                HStack(spacing: 6) { recordingControls }
                    .background { ShortcutCapture(recorder: recorder) }
            }
            #endif
            ForEach(Array(notes.enumerated()), id: \.offset) { _, note in
                Text(note.text)
                    .font(.caption)
                    .foregroundStyle(note.isProblem ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            }
        }
    }

    @ViewBuilder private var recordingControls: some View {
        Text(recorder.message ?? "Type a shortcut…")
            .font(.callout)
            .foregroundStyle(recorder.message == nil ? Color.accentColor : .orange)
        Picker("Where", selection: $recorder.scope) {
            ForEach(scopes, id: \.self) { Text($0.title).tag($0) }
        }
        .labelsHidden()
        .fixedSize()
        .help("Where the shortcut applies; the more specific place wins.")
        if command.supportsPopupBinding {
            Picker("Open in", selection: $recorder.popup) {
                Text("Default").tag(Bool?.none)
                Text("Pane").tag(Bool?.some(false))
                Text("Popup").tag(Bool?.some(true))
            }
            .labelsHidden()
            .fixedSize()
            .help("Open this command's target using its default placement, always in a pane, or always as a popup.")
        }
        Button("Cancel") { recorder.stop() }
    }
}

/// One shortcut: its keys, where it applies when that isn't everywhere, and a remove button.
private struct ShortcutPill: View {
    let binding: KeyBinding
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 3) {
            Text(KeyChord.display(binding.key))
                .font(.callout.monospaced())
            if let popup = binding.popup {
                Text(popup ? "Popup" : "Pane")
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
            }
            if binding.scope != .global {
                Text(binding.scope.title)
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
            }
            Button(action: remove) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.paneSecondary)
            }
            .buttonStyle(.plain)
            .help("Remove this shortcut")
            .accessibilityLabel("Remove \(KeyChord.display(binding.key))\(binding.popup.map { $0 ? " (Popup)" : " (Pane)" } ?? "")")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Capsule().fill(Color.secondary.opacity(binding.source == .user ? 0.22 : 0.12)))
        .accessibilityElement(children: .contain)
    }
}

#if os(iOS)
/// Takes the hardware keyboard while a row records.
private struct ShortcutCapture: UIViewRepresentable {
    let recorder: ShortcutRecorder

    final class KeyView: UIView {
        var recorder: ShortcutRecorder?
        /// The row this view records for.
        var command: EditorCommand?

        override var canBecomeFirstResponder: Bool { true }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { takeFocus() } else { stop() }
        }

        /// After the current update, which may still be laying this view out.
        func takeFocus() {
            DispatchQueue.main.async { [weak self] in
                guard let self, window != nil, !isFirstResponder else { return }
                _ = becomeFirstResponder()
            }
        }

        @objc func stop() {
            DispatchQueue.main.async { [recorder, command] in
                // Another row may have started recording, which removed this one.
                if recorder?.command == command { recorder?.stop() }
            }
        }

        /// Ahead of the popup's own Escape, which would close Settings.
        override var keyCommands: [UIKeyCommand]? {
            let cancel = UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(stop))
            cancel.wantsPriorityOverSystemBehavior = true
            return [cancel]
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            let modifiers = UIKeyboardHIDUsage.keyboardLeftControl.rawValue...UIKeyboardHIDUsage.keyboardRightGUI.rawValue
            guard let key = presses.compactMap(\.key).first, !modifiers.contains(key.keyCode.rawValue) else {
                return super.pressesBegan(presses, with: event)
            }
            recorder?.record(Self.shortcut(for: key))
        }

        private static func shortcut(for key: UIKey) -> String? {
            let flags = key.modifierFlags
            guard flags.contains(.command) || flags.contains(.control) else { return nil }
            let base: String = switch key.keyCode {
            case .keyboardReturnOrEnter: "return"
            case .keyboardLeftArrow: "left"
            case .keyboardRightArrow: "right"
            case .keyboardDownArrow: "down"
            case .keyboardUpArrow: "up"
            case .keyboardDeleteOrBackspace: "delete"
            case .keyboardEscape: "escape"
            case .keyboardTab: "tab"
            case .keyboardSpacebar: "space"
            default: key.charactersIgnoringModifiers.lowercased()
            }
            var parts: [String] = []
            if flags.contains(.command) { parts.append("cmd") }
            if flags.contains(.control) { parts.append("ctrl") }
            if flags.contains(.alternate) { parts.append("opt") }
            if flags.contains(.shift) { parts.append("shift") }
            return (parts + [base]).joined(separator: "+")
        }
    }

    func makeUIView(context: Context) -> KeyView {
        let view = KeyView()
        view.recorder = recorder
        view.command = recorder.command
        // Typing in a field, such as the Settings filter, ends recording.
        for name in [UITextField.textDidBeginEditingNotification, UITextView.textDidBeginEditingNotification] {
            NotificationCenter.default.addObserver(view, selector: #selector(KeyView.stop), name: name, object: nil)
        }
        return view
    }

    /// Choosing a place or placement from a menu can take focus; this runs after the choice.
    func updateUIView(_ view: KeyView, context: Context) { view.takeFocus() }
}
#endif
