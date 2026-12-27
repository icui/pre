import EditorCore
import SwiftUI

/// Reads and writes the settings file being edited, for every setting row. Rows hide themselves
/// when the filter doesn't match them.
@MainActor
public struct SettingsEditContext {
    public let scope: SettingsLayerKind
    /// Both layers, whichever is being edited.
    public let settings: ResolvedSettings
    public let query: SettingsQuery
    public let highlightedKey: String?
    private let write: (SettingValue?, String) -> Void
    /// Nil where only global settings exist (iPad); rows then never mention scopes.
    fileprivate let switchScope: ((SettingsLayerKind) -> Void)?

    public init(scope: SettingsLayerKind = .global, settings: ResolvedSettings, query: SettingsQuery, highlightedKey: String?,
                write: @escaping (SettingValue?, String) -> Void, switchScope: ((SettingsLayerKind) -> Void)? = nil) {
        self.scope = scope
        self.settings = settings
        self.query = query
        self.highlightedKey = highlightedKey
        self.write = write
        self.switchScope = switchScope
    }

    /// The same context with no filter, for a row shown because a related one matched.
    public var unfiltered: SettingsEditContext {
        SettingsEditContext(scope: scope, settings: settings, query: SettingsQuery(), highlightedKey: highlightedKey,
                            write: write, switchScope: switchScope)
    }

    private var layer: SettingsLayer? { scope == .global ? settings.global : settings.workspace }

    /// The values in effect in this scope: a workspace's overrides don't show in Global.
    public var shown: ResolvedSettings {
        scope == .global ? ResolvedSettings(registry: settings.registry, global: settings.global) : settings
    }

    public var isFileMalformed: Bool { layer?.isMalformed == true }
    public var diagnostics: [SettingsDiagnostic] { layer?.diagnostics ?? [] }

    public func isReadOnly(_ descriptor: SettingDescriptor) -> Bool {
        isFileMalformed || (scope == .workspace && descriptor.scope == .global)
    }

    public func isReadOnly(_ key: String) -> Bool {
        settings.registry.descriptor(forKey: key).map(isReadOnly) ?? true
    }

    public func hasExplicitValue(forKey key: String) -> Bool { layer?.values[key] != nil }

    public func set(_ value: SettingValue, forKey key: String) { write(value, key) }
    public func reset(_ key: String) { write(nil, key) }

    public func matches<T>(_ key: SettingKey<T>) -> Bool {
        settings.registry.descriptor(forKey: key.rawValue).map(query.matches) ?? false
    }

    /// Whether to show a section holding these settings.
    public func matchesAny(_ keys: [String]) -> Bool {
        keys.contains { settings.registry.descriptor(forKey: $0).map(query.matches) ?? false }
    }
}

/// One registered setting: its title, control, Reset, and where it is overridden. The typed rows
/// below build on it; use it directly for a setting with a control of its own.
public struct SettingRow<Control: View>: View {
    private let key: String
    private let title: String?
    private let caption: String?
    private let controlIsLast: Bool
    private let context: SettingsEditContext
    private let onReset: () -> Void
    private let control: (SettingDescriptor, String) -> Control

    /// `title` and `caption` replace the registry's; an empty caption shows none.
    public init(_ key: String, title: String? = nil, caption: String? = nil, controlIsLast: Bool = false, context: SettingsEditContext,
                onReset: @escaping () -> Void = {}, @ViewBuilder control: @escaping (SettingDescriptor, String) -> Control) {
        self.key = key
        self.title = title
        self.caption = caption
        self.controlIsLast = controlIsLast
        self.context = context
        self.onReset = onReset
        self.control = control
    }

    public var body: some View {
        if let descriptor = context.settings.registry.descriptor(forKey: key), context.query.matches(descriptor) {
            let isReadOnly = context.isReadOnly(descriptor)
            let title = title ?? descriptor.title
            let caption = caption ?? descriptor.description
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent {
                    HStack(spacing: 8) {
                        if !controlIsLast { control(descriptor, title).disabled(isReadOnly) }
                        scopePill(descriptor)
                        if context.hasExplicitValue(forKey: key), !isReadOnly {
                            Button("Reset") {
                                onReset()
                                context.reset(key)
                            }
                            .controlSize(.small)
                            .rowButtonStyle()
                            .accessibilityLabel("Reset \(title)")
                        }
                        if controlIsLast { control(descriptor, title).disabled(isReadOnly) }
                    }
                } label: {
                    label(title, descriptor)
                }
                if !caption.isEmpty {
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(.paneSecondary)
                }
            }
            .settingRowHighlight(key: key, highlightedKey: context.highlightedKey)
        }
    }

    private func label(_ title: String, _ descriptor: SettingDescriptor) -> some View {
        HStack(spacing: 6) {
            Text(title)
            if let switchScope = context.switchScope, descriptor.scope == .global {
                Text("Global only")
                    .font(.caption2)
                    .foregroundStyle(.paneTertiary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(.quaternary, in: Capsule())
                if context.scope == .workspace {
                    Button("Edit in Global") { switchScope(.global) }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.tint)
                        .font(.caption)
                }
            }
        }
    }

    @ViewBuilder
    private func scopePill(_ descriptor: SettingDescriptor) -> some View {
        if let switchScope = context.switchScope {
            if context.scope == .global, let value = context.settings.resolve(descriptor: descriptor).workspaceValue {
                Button { switchScope(.workspace) } label: {
                    Text("Workspace: \(descriptor.format(value))")
                        .font(.caption)
                        .foregroundStyle(.paneSecondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Overridden in this workspace's .pre/settings.json. Click to edit in Workspace scope.")
            } else if context.scope == .workspace, descriptor.scope != .global, context.hasExplicitValue(forKey: descriptor.key) {
                Text("Overridden")
                    .font(.caption2)
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                    .help("Set in this workspace's .pre/settings.json")
            }
        }
    }
}

public struct SettingSwitchRow: View {
    let key: SettingKey<Bool>
    var title: String?
    let context: SettingsEditContext

    public init(_ key: SettingKey<Bool>, title: String? = nil, context: SettingsEditContext) {
        self.key = key
        self.title = title
        self.context = context
    }

    public var body: some View {
        SettingRow(key.rawValue, title: title, controlIsLast: true, context: context) { _, title in
            Toggle(title, isOn: Binding(
                get: { context.shown.bool(for: key) },
                set: { context.set(.bool($0), forKey: key.rawValue) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .accessibilityIdentifier("PreSetting_\(key.rawValue)")
        }
    }
}

/// A setting with a fixed list of values.
public struct SettingPickerRow: View {
    let key: SettingKey<String>
    var title: String?
    let context: SettingsEditContext

    public init(_ key: SettingKey<String>, title: String? = nil, context: SettingsEditContext) {
        self.key = key
        self.title = title
        self.context = context
    }

    public var body: some View {
        SettingRow(key.rawValue, title: title, context: context) { descriptor, title in
            if case .enumeration(let options) = descriptor.valueType {
                Picker(title, selection: Binding(
                    get: { context.shown.string(for: key) },
                    set: { context.set(.string($0), forKey: key.rawValue) }
                )) {
                    ForEach(options, id: \.value) { Text($0.label).tag($0.value) }
                }
                .labelsHidden()
                .fixedSize()
                .accessibilityIdentifier("PreSetting_\(key.rawValue)")
            }
        }
    }
}

/// A whole or decimal number, stepped within the range the registry allows.
public struct SettingNumberRow: View {
    private let key: String
    private let title: String?
    private let caption: String?
    private let step: Double
    private let context: SettingsEditContext
    private let value: () -> Double
    private let setting: (Double) -> SettingValue
    private let format: (Double) -> String

    /// `names` words values that mean something else, such as `[0: "Off"]`.
    public init(_ key: SettingKey<Int>, title: String? = nil, caption: String? = nil, unit: (one: String, many: String), step: Int = 1,
                names: [Int: String] = [:], context: SettingsEditContext) {
        self.key = key.rawValue
        self.title = title
        self.caption = caption
        self.step = Double(step)
        self.context = context
        value = { Double(context.shown.int(for: key)) }
        setting = { .int(Int($0)) }
        format = { names[Int($0)] ?? "\(Int($0)) \($0 == 1 ? unit.one : unit.many)" }
    }

    public init(_ key: SettingKey<Double>, title: String? = nil, unit: String, step: Double, context: SettingsEditContext) {
        self.key = key.rawValue
        self.title = title
        caption = nil
        self.step = step
        self.context = context
        value = { context.shown.double(for: key) }
        setting = { .double($0) }
        format = { $0.rounded(.towardZero) == $0 ? "\(Int($0)) \(unit)" : String(format: "%.1f %@", $0, unit) }
    }

    public var body: some View {
        SettingRow(key, title: title, caption: caption, context: context) { descriptor, _ in
            Stepper(format(value()), value: Binding(get: value, set: { context.set(setting($0), forKey: key) }),
                    in: Self.range(descriptor.valueType), step: step)
                .accessibilityIdentifier("PreSetting_\(key)")
        }
    }

    private static func range(_ type: SettingValueType) -> ClosedRange<Double> {
        switch type {
        case .int(let min, let max): Double(min ?? 0)...Double(max ?? 1_000_000)
        case .double(let min, let max): (min ?? 0)...(max ?? 1_000_000)
        default: 0...0
        }
    }
}

/// Text, saved once typing pauses, on Return, or when the field goes away.
public struct SettingTextRow: View {
    let key: SettingKey<String>
    var title: String?
    var caption: String?
    var monospaced: Bool
    let context: SettingsEditContext

    public init(_ key: SettingKey<String>, title: String? = nil, caption: String? = nil, monospaced: Bool = false,
                context: SettingsEditContext) {
        self.key = key
        self.title = title
        self.caption = caption
        self.monospaced = monospaced
        self.context = context
    }

    public var body: some View {
        SettingTextField(row: self, initial: context.shown.string(for: key))
            // A draft belongs to the file it was typed for.
            .id("\(key.rawValue).\(context.scope.rawValue)")
    }
}

private struct SettingTextField: View {
    @MainActor
    private final class Draft: ObservableObject {
        @Published var text: String
        private var pending: Task<Void, Never>?
        private var save: (() -> Void)?

        init(_ text: String) { self.text = text }

        func cancel() {
            pending?.cancel()
            pending = nil
            save = nil
        }

        func commitSoon(_ commit: @escaping (String) -> Void) {
            cancel()
            let current = text
            save = { commit(current) }
            pending = Task {
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled else { return }
                flush()
            }
        }

        /// Saves typing that is still waiting.
        func flush() {
            let save = save
            cancel()
            save?()
        }
    }

    let row: SettingTextRow
    @StateObject private var draft: Draft

    init(row: SettingTextRow, initial: String) {
        self.row = row
        _draft = StateObject(wrappedValue: Draft(initial))
    }

    var body: some View {
        let key = row.key.rawValue
        let context = row.context
        let current = context.shown.string(for: row.key)
        SettingRow(key, title: row.title, caption: row.caption, context: context, onReset: { draft.cancel() }) { descriptor, title in
            TextField(title, text: $draft.text, prompt: Text(descriptor.placeholder ?? ""))
                .font(row.monospaced ? .system(.body, design: .monospaced) : .body)
                .labelsHidden()
                .multilineTextAlignment(.leading)
                .paneTextField()
                .frame(maxWidth: 240)
                .onChange(of: draft.text) {
                    guard !context.isReadOnly(descriptor), draft.text != current else { return draft.cancel() }
                    draft.commitSoon { context.set(.string($0), forKey: key) }
                }
                .onSubmit {
                    guard !context.isReadOnly(descriptor) else { return }
                    draft.cancel()
                    context.set(.string(draft.text), forKey: key)
                }
                .onChange(of: current) {
                    draft.cancel()
                    if draft.text != current { draft.text = current }
                }
                .onDisappear { draft.flush() }
                .accessibilityIdentifier("PreSetting_\(key)")
        }
    }
}

extension View {
    /// Marks the row `SettingsNavigation.highlight(_:in:)` scrolls to and points out.
    public func settingRowHighlight(key: String, highlightedKey: String?) -> some View {
        let isHighlighted = highlightedKey == key
        return id(key)
            .padding(.vertical, isHighlighted ? 4 : 0)
            .padding(.horizontal, isHighlighted ? 6 : 0)
            .background {
                if isHighlighted {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.accentColor.opacity(0.12))
                }
            }
            .overlay {
                if isHighlighted {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.55), lineWidth: 1)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: isHighlighted)
    }
}
