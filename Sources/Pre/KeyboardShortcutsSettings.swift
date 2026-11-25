import AppKit
import EditorCore
import SwiftUI

/// Records the next shortcut typed while a command row is recording. Menus and keybindings
/// don't see the keys meanwhile (`KeybindingDispatch.isRecording`); Escape cancels.
@MainActor
final class ShortcutRecorder: ObservableObject {
    @Published private(set) var command: EditorCommand?
    /// Where the recorded shortcut applies.
    @Published var scope: KeyScope = .global
    @Published private(set) var message: String?
    private var monitor: Any?
    private var onKey: ((String) -> Void)?

    func start(_ command: EditorCommand, onKey: @escaping (String) -> Void) {
        stop()
        self.command = command
        scope = command.defaultScope
        message = nil
        self.onKey = onKey
        KeybindingDispatch.isRecording = true
        let recordingWindow = NSApp.keyWindow
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let consumed = MainActor.assumeIsolated {
                guard event.window === recordingWindow else {
                    self?.stop()
                    return false
                }
                self?.handle(event)
                return true
            }
            return consumed ? nil : event
        }
    }

    func stop() {
        guard command != nil else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        command = nil
        onKey = nil
        message = nil
        KeybindingDispatch.isRecording = false
    }

    private func handle(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if event.keyCode == 53, flags.isEmpty { return stop() }
        guard let raw = KeybindingDispatch.shortcut(for: event) else {
            message = "Use ⌘ or ⌃ with a key. Esc cancels."
            return
        }
        switch KeyChord.normalize(raw) {
        case .success(let key):
            let record = onKey
            stop()
            record?(key)
        case .failure(let error):
            message = error.message
        }
    }
}

/// Settings › Keyboard: every command with its shortcuts, where each applies, and what it
/// replaces or clashes with. Edits go to the global settings file (keybindings are global).
struct KeyboardShortcutsSections: View {
    @ObservedObject var settings: SettingsManager
    let query: String
    @StateObject private var recorder = ShortcutRecorder()

    private var value: SettingValue? { settings.globalLayer.values["commands.keybindings"] }
    private var registry: CommandRegistry { CommandRegistry(overrides: value) }

    static func matches(_ command: EditorCommand, query: String, registry: CommandRegistry) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return true }
        let keys = (registry.bindings + registry.conflicts.keys).filter { $0.command == command }
        let words = [command.descriptor.title, command.rawValue, command.descriptor.category, "keyboard", "shortcut"]
            + keys.flatMap { [$0.key, KeyChord.display($0.key), $0.scope.title] }
        return words.contains { $0.lowercased().contains(q) }
    }

    var body: some View {
        let registry = registry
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
        let commands = EditorCommand.allCases.filter { Self.matches($0, query: query, registry: registry) }
        let categories = ["Pre", "File", "Edit", "View", "Go", "Sidebar", "Git"]
        ForEach(categories, id: \.self) { category in
            let rows = commands.filter { $0.descriptor.category == category }
            if !rows.isEmpty {
                Section(category == "Pre" ? "App" : category) {
                    ForEach(rows, id: \.self) { command in
                        KeyboardShortcutRow(command: command, registry: registry, recorder: recorder,
                                            write: { settings.setGlobal($0, forKey: "commands.keybindings") },
                                            value: value)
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
    @ObservedObject var recorder: ShortcutRecorder
    let write: (SettingValue?) -> Void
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
                        write(KeybindingEntry.removing(binding, from: value))
                    }
                }
                if isRecording {
                    Text(recorder.message ?? "Type a shortcut…")
                        .font(.callout)
                        .foregroundStyle(recorder.message == nil ? Color.accentColor : .orange)
                    Picker("Where", selection: $recorder.scope) {
                        ForEach(KeyScope.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .help("Where the shortcut applies; the more specific place wins.")
                    Button("Cancel") { recorder.stop() }
                } else {
                    Button {
                        recorder.start(command) { [recorder] key in
                            write(KeybindingEntry.adding(key, command: command, scope: recorder.scope, to: value))
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(.borderless)
                    .help("Record a shortcut")
                    .accessibilityLabel("Add shortcut for \(command.descriptor.title)")
                }
                Button("Reset") { write(KeybindingEntry.setting(value, command: command, key: nil, reset: true)) }
                    .buttonStyle(.borderless)
                    .disabled(!KeybindingEntry.customizes(command, in: value))
                    .accessibilityLabel("Reset shortcuts for \(command.descriptor.title)")
            }
            ForEach(Array(notes.enumerated()), id: \.offset) { _, note in
                Text(note.text)
                    .font(.caption)
                    .foregroundStyle(note.isProblem ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            }
        }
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
            .accessibilityLabel("Remove \(KeyChord.display(binding.key))")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Capsule().fill(Color.secondary.opacity(binding.source == .user ? 0.22 : 0.12)))
        .accessibilityElement(children: .contain)
    }
}
