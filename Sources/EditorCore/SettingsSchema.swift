import Foundation

/// Explicit scope boundary for a setting, inspired by VS Code's `ConfigurationScope`
/// and Zed's layered global / project / language settings.
public enum SettingScope: String, CaseIterable, Equatable, Hashable, Sendable {
    /// Machine-local or app-wide only (`~/Library/Application Support/Pre/settings.json`).
    /// Ignored with a diagnostic if placed in `.pre/settings.json` or a `[language]` block.
    case global

    /// Editable globally and overridable per workspace in `.pre/settings.json`.
    /// Ignored with a diagnostic if placed inside a `[language]` block.
    case workspace

    /// Editable globally, overridable per workspace, and overridable per language
    /// (`"[swift]": { ... }`) in either global or workspace settings files.
    case language

    public var allowsWorkspace: Bool {
        self != .global
    }

    public var allowsLanguage: Bool {
        self == .language
    }

    public var displayName: String {
        switch self {
        case .global: return "Global only"
        case .workspace: return "Global or workspace"
        case .language: return "Global, workspace, or language"
        }
    }
}

/// Governs how coding agents may interact with a setting (DESIGN.md §Human in the loop).
public enum SettingAgentPolicy: String, Equatable, Hashable, Sendable {
    /// Agents may inspect the schema and effective value, but may never propose or apply edits.
    /// Used for executable paths, `PATH` overrides, and permission/sandbox safeguards.
    case readOnly

    /// Agents may read the value and propose a change for explicit human confirmation.
    /// Agents never silently write settings without user approval.
    case proposeChange
}

/// Extensible UI/schema grouping for settings. Future steps (keybindings, terminal, tasks,
/// find) can define new sections without changing core storage or UI plumbing.
public struct SettingSection: Equatable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let order: Int

    public init(id: String, title: String, order: Int) {
        self.id = id
        self.title = title
        self.order = order
    }

    public static let editor = SettingSection(id: "editor", title: "Editor", order: 10)
    public static let workspace = SettingSection(id: "workspace", title: "Workspace", order: 20)
    public static let sidebar = SettingSection(id: "sidebar", title: "Sidebar", order: 22)
    public static let keyboard = SettingSection(id: "keyboard", title: "Keyboard", order: 25)
    public static let intelligence = SettingSection(id: "intelligence", title: "Intelligence", order: 30)
    public static let environment = SettingSection(id: "environment", title: "Environment", order: 40)
    public static let agents = SettingSection(id: "agents", title: "Agents", order: 50)
}

public struct SettingEnumOption: Equatable, Hashable, Sendable {
    public let value: String
    public let label: String
    public let description: String?

    public init(value: String, label: String, description: String? = nil) {
        self.value = value
        self.label = label
        self.description = description
    }
}

/// Declarative value type and validation constraints for a `SettingDescriptor`.
public enum SettingValueType: Equatable, Hashable, Sendable {
    case bool
    case int(min: Int? = nil, max: Int? = nil)
    case double(min: Double? = nil, max: Double? = nil)
    case string
    case enumeration([SettingEnumOption])
    case stringArray
    case object
    /// A list of objects.
    case objectList

    /// Validates and normalizes a raw JSON `SettingValue` against this type.
    public func validate(_ value: SettingValue) -> Result<SettingValue, SettingsValidationError> {
        switch self {
        case .bool:
            guard case .bool = value else {
                return .failure(SettingsValidationError("expected boolean, found \(value.typeName)"))
            }
            return .success(value)

        case .int(let min, let max):
            guard let n = value.intValue else {
                return .failure(SettingsValidationError("expected integer, found \(value.typeName)"))
            }
            if let min, n < min {
                return .failure(SettingsValidationError("value \(n) is below minimum \(min)"))
            }
            if let max, n > max {
                return .failure(SettingsValidationError("value \(n) exceeds maximum \(max)"))
            }
            return .success(.int(n))

        case .double(let min, let max):
            guard let d = value.doubleValue, d.isFinite else {
                return .failure(SettingsValidationError("expected number, found \(value.typeName)"))
            }
            if let min, d < min {
                return .failure(SettingsValidationError("value \(d) is below minimum \(min)"))
            }
            if let max, d > max {
                return .failure(SettingsValidationError("value \(d) exceeds maximum \(max)"))
            }
            return .success(.double(d))

        case .string:
            guard case .string = value else {
                return .failure(SettingsValidationError("expected string, found \(value.typeName)"))
            }
            return .success(value)

        case .enumeration(let options):
            guard case .string(let s) = value else {
                return .failure(SettingsValidationError("expected string, found \(value.typeName)"))
            }
            let allowed = options.map(\.value)
            guard allowed.contains(s) else {
                let choices = allowed.map { $0.isEmpty ? "\"\"" : "\"\($0)\"" }.joined(separator: ", ")
                return .failure(SettingsValidationError("invalid value \"\(s)\" (expected one of: \(choices))"))
            }
            return .success(value)

        case .stringArray:
            guard let items = value.stringArrayValue else {
                return .failure(SettingsValidationError("expected array of strings, found \(value.typeName)"))
            }
            return .success(.array(items.map(SettingValue.string)))

        case .object:
            guard case .object = value else {
                return .failure(SettingsValidationError("expected object, found \(value.typeName)"))
            }
            return .success(value)

        case .objectList:
            switch value {
            case .array(let items) where items.allSatisfy({ if case .object = $0 { true } else { false } }):
                return .success(value)
            default:
                return .failure(SettingsValidationError("expected a list of objects, found \(value.typeName)"))
            }
        }
    }

    public func enumLabel(for value: String) -> String? {
        guard case .enumeration(let options) = self else { return nil }
        return options.first(where: { $0.value == value })?.label
    }
}

public struct SettingsValidationError: Error, Equatable, Sendable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }
}

/// Single-source-of-truth schema entry shared by the Settings UI, JSON file validation,
/// JSON Schema export, and future agent inspection/proposals.
public struct SettingDescriptor: Equatable, Hashable, Sendable, Identifiable {
    public var id: String { key }

    public let key: String
    public let title: String
    public let description: String
    public let section: SettingSection
    public let valueType: SettingValueType
    public let defaultValue: SettingValue
    public let scope: SettingScope
    public let agentPolicy: SettingAgentPolicy
    public let placeholder: String?

    public init(
        key: String,
        title: String,
        description: String,
        section: SettingSection,
        valueType: SettingValueType,
        defaultValue: SettingValue,
        scope: SettingScope,
        agentPolicy: SettingAgentPolicy = .proposeChange,
        placeholder: String? = nil
    ) {
        self.key = key
        self.title = title
        self.description = description
        self.section = section
        self.valueType = valueType
        self.defaultValue = defaultValue
        self.scope = scope
        self.agentPolicy = agentPolicy
        self.placeholder = placeholder
    }

    /// Formats a value using enum labels where available.
    public func format(_ value: SettingValue) -> String {
        if case .string(let s) = value, let label = valueType.enumLabel(for: s) {
            return label
        }
        return value.displayString
    }
}

/// Compile-time typed key handle for ergonomic, type-safe lookups against `ResolvedSettings`.
public struct SettingKey<Value: Sendable>: Hashable, Sendable {
    public let rawValue: String

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }
}

/// Where an entry that isn't shown yet opens from the sidebar, the Go menu, the input box,
/// or New Chat / New Terminal / running builds.
public enum EntryPlacement: String, CaseIterable, Sendable {
    case pane, popup

    public var label: String {
        switch self {
        case .pane: "Pane"
        case .popup: "Popup"
        }
    }
}

/// Groups of entry kinds in Settings › Sidebar › Where Entries Open, by what the entries are.
public enum EntryPlacementGroup: String, CaseIterable, Sendable {
    case files
    case chats
    case terminal
    case sourceControl
    case utilities
    case navigation

    public var key: SettingKey<String> { SettingKey<String>("sidebar.placement.\(rawValue)") }

    public var title: String {
        switch self {
        case .files: "Files"
        case .chats: "Chats"
        case .terminal: "Terminal"
        case .sourceControl: "Source Control"
        case .utilities: "Utilities"
        case .navigation: "Navigation"
        }
    }

    public var detail: String {
        switch self {
        case .files: "Files, folders, and the main and reference folder explorers."
        case .chats: "New Chat, past chats, and the workspace project plan."
        case .terminal: "New Terminal, past terminals, task output, Tasks, and Problems."
        case .sourceControl: "Changes, file diffs, commits, and Worktrees."
        case .utilities: "Find in Files, Settings, and Help."
        case .navigation: "Home, History, and Recently Closed."
        }
    }

    public var defaultPlacement: EntryPlacement {
        switch self {
        case .utilities: .popup
        case .files, .chats, .terminal, .sourceControl, .navigation: .pane
        }
    }
}

public extension SmartEntry.Kind {
    var placementGroup: EntryPlacementGroup {
        switch self {
        case .file, .folder, .mainFolder, .referenceFolder: .files
        case .chat, .plan: .chats
        case .terminal, .build, .tasksEditor, .problems: .terminal
        case .changes, .diff, .commit, .worktrees, .github: .sourceControl
        case .find, .settings, .help: .utilities
        case .home, .history, .recentlyClosed: .navigation
        }
    }
}

/// Where clicking or activating a match in Find in Files opens the target file by default.
public enum FindResultOpenMode: String, CaseIterable, Equatable, Hashable, Sendable {
    /// Opens matches in a pane when Find is a popup, and as a popup when Find is a pane.
    case automatic
    /// Opens the matched file as a popup (already-open panes focus in place).
    case popup
    /// Opens the matched file in a pane.
    case mainArea

    /// Resolves `.automatic` into a concrete placement (`.mainArea` when Find is a popup,
    /// `.popup` when Find is a docked pane); explicit modes return themselves unchanged.
    public func resolved(findIsPopup: Bool) -> FindResultOpenMode {
        switch self {
        case .automatic:
            return findIsPopup ? .mainArea : .popup
        case .popup, .mainArea:
            return self
        }
    }
}

public extension SettingKey where Value == [String] {
    static let sidebarGroupOrder = SettingKey<[String]>("sidebar.groupOrder")
    static let emptyPaneShortcuts = SettingKey<[String]>("mainArea.emptyPaneShortcuts")
    static let emptyPanePinnedFolders = SettingKey<[String]>("mainArea.emptyPanePinnedFolders")
    static let titlebarHiddenItems = SettingKey<[String]>("titlebar.hiddenItems")
    static let paneHeaderHiddenItems = SettingKey<[String]>("paneHeader.hiddenItems")
}

public extension SettingKey where Value == String {
    static let intelligencePullRequestDrafter = SettingKey<String>("intelligence.pullRequestDrafter")
    static let sidebarOrder = SettingKey<String>("sidebar.order")
    static let editorTheme = SettingKey<String>("editor.theme")
    static let findOpenResultIn = SettingKey<String>("find.openResultIn")
    static let planFolder = SettingKey<String>("plan.folder")
    static let editorFontFamily = SettingKey<String>("editor.fontFamily")
    static let editorDiffLayout = SettingKey<String>("editor.diffLayout")
    static let environmentPathOverride = SettingKey<String>("environment.pathOverride")
    static let agentDefaultProvider = SettingKey<String>("agent.defaultProvider")
    static let agentPermissionLevel = SettingKey<String>("agent.permissionLevel")
    static let agentClaudeBinary = SettingKey<String>("agent.claude.binary")
    static let agentClaudeModel = SettingKey<String>("agent.claude.model")
    static let agentClaudeEffort = SettingKey<String>("agent.claude.effort")
    static let agentCodexBinary = SettingKey<String>("agent.codex.binary")
    static let agentCodexModel = SettingKey<String>("agent.codex.model")
    static let agentCodexEffort = SettingKey<String>("agent.codex.effort")
    static let agentCodexSandbox = SettingKey<String>("agent.codex.sandbox")
    static let agentCodexProfile = SettingKey<String>("agent.codex.profile")
    static let agentAntigravityBinary = SettingKey<String>("agent.antigravity.binary")
    static let agentAntigravityModel = SettingKey<String>("agent.antigravity.model")
    static let agentAntigravityEffort = SettingKey<String>("agent.antigravity.effort")
    static let agentVoiceIdentifier = SettingKey<String>("agent.voice.identifier")
}

public extension SettingKey where Value == Double {
    static let editorFontSize = SettingKey<Double>("editor.fontSize")
    static let agentVoiceRate = SettingKey<Double>("agent.voice.rate")
    static let agentVoiceSilenceSeconds = SettingKey<Double>("agent.voice.silenceSeconds")
}

public extension SettingKey where Value == Int {
    static let sidebarFileLimit = SettingKey<Int>("sidebar.visibleRecentFiles")
    static let sidebarHistoryLimit = SettingKey<Int>("sidebar.visibleTerminalHistory")
    static let sidebarCommitLimit = SettingKey<Int>("sidebar.visibleRecentCommits")
    static let sidebarChatLimit = SettingKey<Int>("sidebar.visiblePastChats")
    static let sidebarFolderLimit = SettingKey<Int>("sidebar.visibleRecentFolders")
    static let terminalHistoryLimit = SettingKey<Int>("terminal.historyLimit")
    /// How many recent commits Git loads; the sidebar shows up to `sidebarCommitLimit` of them.
    static let loadedCommitCount = 20
    static let editorTabSize = SettingKey<Int>("editor.tabSize")
    static let emptyPaneShortcutColumns = SettingKey<Int>("mainArea.emptyPaneShortcutColumns")
    static let agentClaudeIdleTimeoutMinutes = SettingKey<Int>("agent.claude.idleTimeoutMinutes")
    static let agentCodexIdleTimeoutMinutes = SettingKey<Int>("agent.codex.idleTimeoutMinutes")
    static let agentAntigravityIdleTimeoutMinutes = SettingKey<Int>("agent.antigravity.idleTimeoutMinutes")
}

public extension SettingKey where Value == Bool {
    static let sidebarSuggestExtras = SettingKey<Bool>("sidebar.suggestExtraEntries")
    static let editorInsertSpaces = SettingKey<Bool>("editor.insertSpaces")
    static let editorDetectIndentation = SettingKey<Bool>("editor.detectIndentation")
    static let editorWordWrap = SettingKey<Bool>("editor.wordWrap")
    static let editorLineNumbers = SettingKey<Bool>("editor.lineNumbers")
    static let workspaceKeepPreOutOfGit = SettingKey<Bool>("workspace.keepPreOutOfGit")
    static let terminalOptionAsMeta = SettingKey<Bool>("terminal.optionAsMeta")
    static let intelligenceEnabled = SettingKey<Bool>("intelligence.enabled")
    static let intelligenceIntentAutoTrigger = SettingKey<Bool>("intelligence.intentAutoTrigger")
    static let intelligenceAutoGenerateCommitMessage = SettingKey<Bool>("intelligence.autoGenerateCommitMessage")
    static let agentClaudeInteractiveApprovals = SettingKey<Bool>("agent.claude.interactiveApprovals")
    static let agentVoiceEnabled = SettingKey<Bool>("agent.voice.enabled")
}

/// Open, extensible registry of setting descriptors (modeled after VS Code's configuration registry
/// and Zed's typed settings schema). New features register descriptors without altering storage,
/// layering, validation, or UI infrastructure.
public struct SettingsRegistry: Equatable, Sendable {
    public private(set) var descriptors: [SettingDescriptor]
    private var byKey: [String: SettingDescriptor]

    public init(descriptors: [SettingDescriptor] = []) {
        self.descriptors = []
        self.byKey = [:]
        register(descriptors)
    }

    public mutating func register(_ descriptor: SettingDescriptor) {
        if let existingIndex = descriptors.firstIndex(where: { $0.key == descriptor.key }) {
            descriptors[existingIndex] = descriptor
        } else {
            descriptors.append(descriptor)
        }
        byKey[descriptor.key] = descriptor
    }

    public mutating func register(_ newDescriptors: [SettingDescriptor]) {
        for descriptor in newDescriptors {
            register(descriptor)
        }
    }

    public func descriptor(forKey key: String) -> SettingDescriptor? {
        byKey[key]
    }

    public var sections: [SettingSection] {
        var seen: [String: SettingSection] = [:]
        for descriptor in descriptors {
            seen[descriptor.section.id] = descriptor.section
        }
        return seen.values.sorted {
            if $0.order != $1.order { return $0.order < $1.order }
            return $0.title < $1.title
        }
    }

    public func descriptors(in section: SettingSection) -> [SettingDescriptor] {
        descriptors.filter { $0.section.id == section.id }
    }

    /// Exports this registry as a Draft 2020-12 JSON Schema, including top-level properties,
    /// scope/agent-policy metadata, and `patternProperties` for `"[language]"` override blocks.
    public func exportJSONSchema(title: String = "Pre Settings") throws -> Data {
        var topProperties: [String: SettingValue] = [
            "$schema": .object([
                "type": .string("string"),
                "description": .string("Optional JSON Schema reference for editor validation.")
            ])
        ]
        var languageProperties: [String: SettingValue] = [:]

        for descriptor in descriptors {
            let prop = jsonSchemaProperty(for: descriptor)
            topProperties[descriptor.key] = prop
            if descriptor.scope.allowsLanguage {
                languageProperties[descriptor.key] = prop
            }
        }

        let schema: [String: SettingValue] = [
            "$schema": .string("https://json-schema.org/draft/2020-12/schema"),
            "title": .string(title),
            "type": .string("object"),
            "properties": .object(topProperties),
            "patternProperties": .object([
                "^(\\[[^\\]]+\\])+$": .object([
                    "type": .string("object"),
                    "description": .string("Per-language settings overrides (e.g. \"[swift]\" or \"[c][cpp]\")."),
                    "properties": .object(languageProperties)
                ])
            ])
        ]
        return try JSONC.encodeObject(schema)
    }

    private func jsonSchemaProperty(for descriptor: SettingDescriptor) -> SettingValue {
        var obj: [String: SettingValue] = [
            "description": .string(descriptor.description),
            "default": descriptor.defaultValue,
            "x-pre-scope": .string(descriptor.scope.rawValue),
            "x-pre-agentPolicy": .string(descriptor.agentPolicy.rawValue)
        ]

        switch descriptor.valueType {
        case .bool:
            obj["type"] = .string("boolean")
        case .int(let min, let max):
            obj["type"] = .string("integer")
            if let min { obj["minimum"] = .int(min) }
            if let max { obj["maximum"] = .int(max) }
        case .double(let min, let max):
            obj["type"] = .string("number")
            if let min { obj["minimum"] = .double(min) }
            if let max { obj["maximum"] = .double(max) }
        case .string:
            obj["type"] = .string("string")
        case .enumeration(let options):
            obj["type"] = .string("string")
            obj["enum"] = .array(options.map { .string($0.value) })
        case .stringArray:
            obj["type"] = .string("array")
            obj["items"] = .object(["type": .string("string")])
        case .object:
            obj["type"] = .string("object")
        case .objectList:
            obj["type"] = .string("array")
            obj["items"] = .object(["type": .string("object")])
        }

        return .object(obj)
    }

    /// Pre's built-in settings schema.
    public static let builtIn = SettingsRegistry(descriptors: [
        SettingDescriptor(
            key: "commands.keybindings", title: "Keyboard Shortcuts",
            description: "A list of {\"key\": \"cmd+shift+j\", \"command\": \"home\", \"when\": \"editor\"}; \"-home\" removes home's shortcut. when is a scope (global, editor, terminal, inputBox, sidebar, explorer, find, changes, settings); the more specific scope wins, and yours beat the built-in ones.",
            section: .keyboard, valueType: .objectList, defaultValue: .array([]), scope: .global,
            agentPolicy: .proposeChange
        ),
        SettingDescriptor(
            key: SettingKey.terminalOptionAsMeta.rawValue,
            title: "Use Option as Meta in Terminals",
            description: "Option sends Escape plus the key (for Emacs and shell word motions) instead of typing special characters such as ∂ or ü.",
            section: .keyboard,
            valueType: .bool,
            defaultValue: .bool(false),
            scope: .global,
            agentPolicy: .proposeChange
        ),
        SettingDescriptor(
            key: SettingKey.terminalHistoryLimit.rawValue, title: "Closed Terminals to Keep",
            description: "Maximum number of archived terminals per workspace. Zero clears history and disables recording.",
            section: .environment, valueType: .int(min: 0, max: 100), defaultValue: .int(20),
            scope: .global, agentPolicy: .proposeChange
        ),
        // MARK: Editor
        SettingDescriptor(
            key: SettingKey.editorTheme.rawValue,
            title: "Theme",
            description: "Syntax highlighting theme file name (empty uses the built-in theme).",
            section: .editor,
            valueType: .string,
            defaultValue: .string(""),
            scope: .workspace,
            agentPolicy: .proposeChange
        ),
        SettingDescriptor(
            key: SettingKey.editorFontFamily.rawValue,
            title: "Font Family",
            description: "Editor font family name (empty uses the system monospaced font).",
            section: .editor,
            valueType: .string,
            defaultValue: .string(""),
            scope: .language,
            agentPolicy: .proposeChange,
            placeholder: "System Monospaced"
        ),
        SettingDescriptor(
            key: SettingKey.editorFontSize.rawValue,
            title: "Font Size",
            description: "Editor font size in points.",
            section: .editor,
            valueType: .double(min: 8, max: 72),
            defaultValue: .double(13),
            scope: .language,
            agentPolicy: .proposeChange
        ),
        SettingDescriptor(
            key: SettingKey.editorTabSize.rawValue,
            title: "Tab Width",
            description: "Number of spaces a tab character displays as and indents by.",
            section: .editor,
            valueType: .int(min: 1, max: 16),
            defaultValue: .int(4),
            scope: .language,
            agentPolicy: .proposeChange
        ),
        SettingDescriptor(
            key: SettingKey.editorInsertSpaces.rawValue,
            title: "Insert Spaces",
            description: "Insert spaces instead of tab characters when indenting.",
            section: .editor,
            valueType: .bool,
            defaultValue: .bool(true),
            scope: .language,
            agentPolicy: .proposeChange
        ),
        SettingDescriptor(
            key: SettingKey.editorDetectIndentation.rawValue,
            title: "Detect Indentation",
            description: "Infer tab width and spaces vs. tabs from a file's contents when opening it.",
            section: .editor,
            valueType: .bool,
            defaultValue: .bool(true),
            scope: .language,
            agentPolicy: .proposeChange
        ),
        SettingDescriptor(
            key: SettingKey.editorWordWrap.rawValue,
            title: "Word Wrap",
            description: "Wrap long lines to fit the editor width.",
            section: .editor,
            valueType: .bool,
            defaultValue: .bool(false),
            scope: .language,
            agentPolicy: .proposeChange
        ),
        SettingDescriptor(
            key: SettingKey.editorLineNumbers.rawValue,
            title: "Line Numbers",
            description: "Show the line-number gutter in code editors.",
            section: .editor,
            valueType: .bool,
            defaultValue: .bool(true),
            scope: .language,
            agentPolicy: .proposeChange
        ),
        SettingDescriptor(
            key: SettingKey.editorDiffLayout.rawValue,
            title: "Diff Layout",
            description: "Show diffs side by side in two columns when the pane is wide enough (falling back to unified in narrow panes and popups), or always use a single-column unified layout.",
            section: .editor,
            valueType: .enumeration([
                SettingEnumOption(value: "split", label: "Split"),
                SettingEnumOption(value: "unified", label: "Unified")
            ]),
            defaultValue: .string("split"),
            scope: .workspace,
            agentPolicy: .proposeChange
        ),

        SettingDescriptor(key: SettingKey.sidebarFileLimit.rawValue, title: "Visible Recent Files",
            description: "How many closed unpinned files appear in the sidebar (open panes and unsaved files always appear). Other recent files remain searchable.",
            section: .sidebar, valueType: .int(min: -1, max: 20), defaultValue: .int(8),
            scope: .workspace, agentPolicy: .proposeChange),
        SettingDescriptor(key: SettingKey.sidebarFolderLimit.rawValue, title: "Visible Recent Folders",
            description: "How many closed unpinned folders appear in the sidebar (open panes always appear). Other recent folders remain searchable.",
            section: .sidebar, valueType: .int(min: -1, max: 20), defaultValue: .int(3),
            scope: .workspace, agentPolicy: .proposeChange),
        SettingDescriptor(key: SettingKey.sidebarHistoryLimit.rawValue, title: "Visible Past Terminals",
            description: "How many closed archived terminals appear in the sidebar (open panes always appear). Search all retained terminals in the unified input.",
            section: .sidebar, valueType: .int(min: -1, max: 100), defaultValue: .int(1),
            scope: .workspace, agentPolicy: .proposeChange),
        SettingDescriptor(key: SettingKey.sidebarCommitLimit.rawValue, title: "Visible Recent Commits",
            description: "How many closed recent commits appear in the sidebar (open panes always appear). Search the latest \(SettingKey.loadedCommitCount) in the unified input.",
            section: .sidebar, valueType: .int(min: 0, max: SettingKey.loadedCommitCount), defaultValue: .int(3),
            scope: .workspace, agentPolicy: .proposeChange),
        SettingDescriptor(key: SettingKey.sidebarChatLimit.rawValue, title: "Visible Past Chats",
            description: "How many closed finished chats appear in the sidebar (open panes always appear). Search all past chats in the unified input.",
            section: .sidebar, valueType: .int(min: -1, max: 100), defaultValue: .int(3),
            scope: .workspace, agentPolicy: .proposeChange),
        SettingDescriptor(key: SettingKey.sidebarSuggestExtras.rawValue, title: "Suggest One Extra Entry per Group",
            description: "Uses the on-device model to show one more entry in a limited group when it relates to your current work. Hover the entry to see why.",
            section: .sidebar, valueType: .bool, defaultValue: .bool(true),
            scope: .workspace, agentPolicy: .proposeChange),
    ] + EntryPlacementGroup.allCases.map { group in
        SettingDescriptor(key: group.key.rawValue, title: group.title,
            description: group.detail,
            section: .sidebar, valueType: .enumeration(EntryPlacement.allCases.map {
                SettingEnumOption(value: $0.rawValue, label: $0.label)
            }), defaultValue: .string(group.defaultPlacement.rawValue), scope: .workspace, agentPolicy: .proposeChange)
    } + [
        SettingDescriptor(key: SettingKey.sidebarOrder.rawValue, title: "Dynamic Entry Order",
            description: "Order the sidebar entries below the divider.",
            section: .sidebar, valueType: .enumeration(DynamicSidebarMode.allCases.map {
                SettingEnumOption(value: $0.rawValue, label: $0.title)
            }), defaultValue: .string(DynamicSidebarMode.groups.rawValue), scope: .workspace, agentPolicy: .proposeChange),
        SettingDescriptor(key: SettingKey.sidebarGroupOrder.rawValue, title: "Custom Group Order",
            description: "Move dynamic groups up or down in Custom Group Order mode.",
            section: .sidebar, valueType: .stringArray,
            defaultValue: .array(DynamicSidebarGroup.allCases.map { .string($0.rawValue) }),
            scope: .workspace, agentPolicy: .proposeChange),

        // MARK: Workspace
        SettingDescriptor(key: SettingKey.emptyPaneShortcuts.rawValue, title: "Empty Pane Shortcuts",
            description: "Buttons shown in an empty pane slot: \(EmptyPaneShortcut.allCases.map(\.rawValue).joined(separator: ", ")).",
            section: .workspace, valueType: .stringArray,
            defaultValue: .array(EmptyPaneShortcut.defaults.map { .string($0.rawValue) }),
            scope: .global, agentPolicy: .proposeChange),
        SettingDescriptor(key: SettingKey.emptyPaneShortcutColumns.rawValue, title: "Shortcut Columns",
            description: "Maximum number of icon tile columns shown in an empty pane (\(EmptyPaneShortcut.columnRange.lowerBound)–\(EmptyPaneShortcut.columnRange.upperBound)).",
            section: .workspace, valueType: .int(min: EmptyPaneShortcut.columnRange.lowerBound, max: EmptyPaneShortcut.columnRange.upperBound),
            defaultValue: .int(EmptyPaneShortcut.defaultColumns),
            scope: .global, agentPolicy: .proposeChange),
        SettingDescriptor(key: SettingKey.emptyPanePinnedFolders.rawValue, title: "Pinned Folders",
            description: "Workspace folders pinned as shortcut tiles in an empty pane.",
            section: .workspace, valueType: .stringArray, defaultValue: .array([]),
            scope: .workspace, agentPolicy: .proposeChange),
        SettingDescriptor(key: SettingKey.titlebarHiddenItems.rawValue, title: "Hidden Title Bar Items",
            description: "Title bar items to hide: \(TitlebarItem.allCases.map(\.rawValue).joined(separator: ", ")). Right-click the title bar to change.",
            section: .workspace, valueType: .stringArray,
            defaultValue: .array(TitlebarItem.defaultHidden.map { .string($0.rawValue) }),
            scope: .global, agentPolicy: .proposeChange),
        SettingDescriptor(key: SettingKey.paneHeaderHiddenItems.rawValue, title: "Hidden Pane Header Items",
            description: "Pane and popup header controls to hide: \(PaneHeaderItem.allCases.map(\.rawValue).joined(separator: ", ")). Right-click a pane header to change.",
            section: .workspace, valueType: .stringArray, defaultValue: .array([]),
            scope: .global, agentPolicy: .proposeChange),
        SettingDescriptor(
            key: SettingKey.workspaceKeepPreOutOfGit.rawValue,
            title: "Keep .pre/ out of Git",
            description: "Write a .pre/.gitignore file so personal workspace state stays untracked.",
            section: .workspace,
            valueType: .bool,
            defaultValue: .bool(true),
            scope: .workspace,
            agentPolicy: .proposeChange
        ),
        SettingDescriptor(
            key: SettingKey.findOpenResultIn.rawValue,
            title: "Open Find Results In",
            description: "Where clicking or pressing Return on a Find in Files match opens the file. Automatic opens in the main area from a Find popup, and as a popup from a Find pane (already-open panes focus in place).",
            section: .workspace,
            valueType: .enumeration([
                SettingEnumOption(value: FindResultOpenMode.automatic.rawValue, label: "Automatic"),
                SettingEnumOption(value: FindResultOpenMode.popup.rawValue, label: "Popup"),
                SettingEnumOption(value: FindResultOpenMode.mainArea.rawValue, label: "Pane")
            ]),
            defaultValue: .string(FindResultOpenMode.automatic.rawValue),
            scope: .workspace,
            agentPolicy: .proposeChange
        ),
        SettingDescriptor(
            key: SettingKey.planFolder.rawValue,
            title: "Plan Folder",
            description: "Workspace-relative folder for the project plan (for example docs/plan). Leave empty to use a discovered committed plan or the main checkout’s .pre/plan/.",
            section: .workspace,
            valueType: .string,
            defaultValue: .string(""),
            scope: .workspace,
            agentPolicy: .proposeChange,
            placeholder: ".pre/plan (or discovered)"
        ),

        // MARK: Intelligence
        SettingDescriptor(
            key: SettingKey.intelligenceEnabled.rawValue,
            title: "On-Device Model",
            description: "Use Apple's on-device Foundation Model for intent previews, search plans, chat context, commit messages, chat and terminal titles, and extra sidebar entries.",
            section: .intelligence,
            valueType: .bool,
            defaultValue: .bool(true),
            scope: .global,
            agentPolicy: .proposeChange
        ),
        SettingDescriptor(
            key: SettingKey.intelligenceIntentAutoTrigger.rawValue,
            title: "Auto-Predict Intent While Typing",
            description: "Automatically interpret free-form input in the unified input box and natural-language queries in Find in Files while typing. Pressing Tab (unified input) or clicking Propose (Find in Files) always triggers immediately.",
            section: .intelligence,
            valueType: .bool,
            defaultValue: .bool(true),
            scope: .global,
            agentPolicy: .proposeChange
        ),
        SettingDescriptor(
            key: SettingKey.intelligenceAutoGenerateCommitMessage.rawValue,
            title: "Auto-Generate Commit Message",
            description: "Automatically draft a commit message in Changes using the on-device model and show it as placeholder text. Clicking Commit without entering text uses the suggested message.",
            section: .intelligence,
            valueType: .bool,
            defaultValue: .bool(true),
            scope: .global,
            agentPolicy: .proposeChange
        ),
        SettingDescriptor(
            key: SettingKey.intelligencePullRequestDrafter.rawValue,
            title: "Draft Pull Requests With",
            description: "Who writes the title and summary in Create Pull Request. Claude Code, Codex and Antigravity read the branch’s commits and diff, run with the model set under Agents, and use your account.",
            section: .intelligence,
            valueType: .enumeration(PullRequestDrafter.allCases.map {
                SettingEnumOption(value: $0.rawValue, label: $0.label)
            }),
            defaultValue: .string(PullRequestDrafter.onDevice.rawValue),
            scope: .global,
            agentPolicy: .readOnly
        ),

        // MARK: Environment
        SettingDescriptor(
            key: SettingKey.environmentPathOverride.rawValue,
            title: "PATH Override",
            description: "Colon-separated directories prepended to your login shell's PATH.",
            section: .environment,
            valueType: .string,
            defaultValue: .string(""),
            scope: .global,
            agentPolicy: .readOnly,
            placeholder: "/opt/homebrew/bin:~/.local/bin"
        ),

        // MARK: Agents
        SettingDescriptor(
            key: SettingKey.agentDefaultProvider.rawValue,
            title: "Default Provider",
            description: "Which CLI answers a new chat.",
            section: .agents,
            valueType: .enumeration([
                SettingEnumOption(value: "claude", label: "Claude Code"),
                SettingEnumOption(value: "codex", label: "Codex"),
                SettingEnumOption(value: "antigravity", label: "Antigravity")
            ]),
            defaultValue: .string("claude"),
            scope: .workspace,
            agentPolicy: .proposeChange
        ),
        SettingDescriptor(
            key: SettingKey.agentPermissionLevel.rawValue,
            title: "Default Permission",
            description: "How much autonomy new chats start with.",
            section: .agents,
            valueType: .enumeration(AgentPermissionLevel.allCases.map {
                SettingEnumOption(value: $0.rawValue, label: $0.displayName, description: $0.summary)
            }),
            defaultValue: .string(AgentPermissionLevel.ask.rawValue),
            scope: .workspace,
            agentPolicy: .readOnly
        ),
        SettingDescriptor(
            key: AgentProfile.settingKey, title: "Profiles",
            description: "Named agent accounts: a list of {\"name\": \"Acme\", \"folders\": [\"~/work\"], \"claudeConfigDir\": \"~/.claude-acme\", \"codexHome\": \"~/.codex-acme\", \"antigravityDir\": \"~/.gemini-acme\", \"environment\": {}}. A window whose main folder is inside one of a profile's folders runs its agents with that profile's config folders; the longest matching folder wins. Empty folders keep that agent's default account.",
            section: .agents, valueType: .objectList, defaultValue: .array([]), scope: .global,
            agentPolicy: .readOnly
        ),
        SettingDescriptor(
            key: SettingKey.agentClaudeBinary.rawValue,
            title: "Claude Binary",
            description: "Optional path to the claude executable (empty resolves from PATH).",
            section: .agents,
            valueType: .string,
            defaultValue: .string(""),
            scope: .global,
            agentPolicy: .readOnly,
            placeholder: "Auto (from PATH)"
        ),
        SettingDescriptor(
            key: SettingKey.agentClaudeModel.rawValue,
            title: "Claude Model",
            description: "Optional model passed to Claude Code via --model (empty uses CLI default).",
            section: .agents,
            valueType: .string,
            defaultValue: .string(""),
            scope: .workspace,
            agentPolicy: .proposeChange,
            placeholder: "CLI default"
        ),
        SettingDescriptor(
            key: SettingKey.agentClaudeInteractiveApprovals.rawValue,
            title: "Claude Interactive Approvals",
            description: "Prompt inside Pre for Claude Code tool approvals when supported.",
            section: .agents,
            valueType: .bool,
            defaultValue: .bool(true),
            scope: .workspace,
            agentPolicy: .readOnly
        ),
        SettingDescriptor(
            key: SettingKey.agentClaudeEffort.rawValue,
            title: "Claude Reasoning Effort",
            description: "Optional reasoning effort passed to Claude Code via --effort.",
            section: .agents,
            valueType: .enumeration([
                SettingEnumOption(value: "", label: "CLI Default"),
                SettingEnumOption(value: "low", label: "Low"),
                SettingEnumOption(value: "medium", label: "Medium"),
                SettingEnumOption(value: "high", label: "High"),
                SettingEnumOption(value: "xhigh", label: "Extra High"),
                SettingEnumOption(value: "max", label: "Max")
            ]),
            defaultValue: .string(""),
            scope: .workspace,
            agentPolicy: .proposeChange
        ),
        SettingDescriptor(
            key: SettingKey.agentClaudeIdleTimeoutMinutes.rawValue,
            title: "Claude Idle Timeout",
            description: "Stop an idle Claude chat process after this many minutes (0 = Off). Claude runs one process per open chat, so this defaults to 15 minutes; chats resume automatically on the next message.",
            section: .agents,
            valueType: .int(min: 0, max: 1440),
            defaultValue: .int(15),
            scope: .global,
            agentPolicy: .proposeChange
        ),
        SettingDescriptor(
            key: SettingKey.agentCodexBinary.rawValue,
            title: "Codex Binary",
            description: "Optional path to the codex executable (empty resolves from PATH).",
            section: .agents,
            valueType: .string,
            defaultValue: .string(""),
            scope: .global,
            agentPolicy: .readOnly,
            placeholder: "Auto (from PATH)"
        ),
        SettingDescriptor(
            key: SettingKey.agentCodexModel.rawValue,
            title: "Codex Model",
            description: "Optional model for Codex turns (empty uses the CLI default).",
            section: .agents,
            valueType: .string,
            defaultValue: .string(""),
            scope: .workspace,
            agentPolicy: .proposeChange,
            placeholder: "CLI default"
        ),
        SettingDescriptor(
            key: SettingKey.agentCodexEffort.rawValue,
            title: "Codex Reasoning Effort",
            description: "Optional reasoning effort for Codex turns (empty uses the CLI default).",
            section: .agents,
            valueType: .enumeration([
                SettingEnumOption(value: "", label: "CLI Default"),
                SettingEnumOption(value: "low", label: "Low"),
                SettingEnumOption(value: "medium", label: "Medium"),
                SettingEnumOption(value: "high", label: "High"),
                SettingEnumOption(value: "xhigh", label: "Extra High")
            ]),
            defaultValue: .string(""),
            scope: .workspace,
            agentPolicy: .proposeChange
        ),
        SettingDescriptor(
            key: SettingKey.agentCodexSandbox.rawValue,
            title: "Codex Sandbox",
            description: "Maximum filesystem sandbox for writable Codex turns. Plan-level chats always use Read Only.",
            section: .agents,
            valueType: .enumeration([
                SettingEnumOption(value: "read-only", label: "Read Only"),
                SettingEnumOption(value: "workspace-write", label: "Workspace Write"),
                SettingEnumOption(value: "danger-full-access", label: "Full Access")
            ]),
            defaultValue: .string("workspace-write"),
            scope: .workspace,
            agentPolicy: .readOnly
        ),
        SettingDescriptor(
            key: SettingKey.agentCodexProfile.rawValue,
            title: "Codex Profile",
            description: "Optional named Codex config profile (codex app-server -c profile=…).",
            section: .agents,
            valueType: .string,
            defaultValue: .string(""),
            scope: .workspace,
            agentPolicy: .proposeChange,
            placeholder: "None"
        ),
        SettingDescriptor(
            key: SettingKey.agentCodexIdleTimeoutMinutes.rawValue,
            title: "Codex Idle Timeout",
            description: "Stop the window's idle Codex process after this many minutes (0 = Off). Off by default since all Codex chats in a window share one process; resumes automatically on the next message.",
            section: .agents,
            valueType: .int(min: 0, max: 1440),
            defaultValue: .int(0),
            scope: .global,
            agentPolicy: .proposeChange
        ),
        SettingDescriptor(
            key: SettingKey.agentAntigravityBinary.rawValue,
            title: "Antigravity Binary",
            description: "Optional path to the agy executable (empty resolves from PATH). Chats run it as `agy acp`.",
            section: .agents,
            valueType: .string,
            defaultValue: .string(""),
            scope: .global,
            agentPolicy: .readOnly,
            placeholder: "Auto (from PATH)"
        ),
        SettingDescriptor(
            key: SettingKey.agentAntigravityModel.rawValue,
            title: "Antigravity Model",
            description: "Optional model for Antigravity turns (empty uses the CLI default).",
            section: .agents,
            valueType: .string,
            defaultValue: .string(""),
            scope: .workspace,
            agentPolicy: .proposeChange,
            placeholder: "CLI default"
        ),
        SettingDescriptor(
            key: SettingKey.agentAntigravityEffort.rawValue,
            title: "Antigravity Reasoning Effort",
            description: "Optional thinking level for Antigravity turns (empty uses the CLI default).",
            section: .agents,
            valueType: .enumeration([
                SettingEnumOption(value: "", label: "CLI Default"),
                SettingEnumOption(value: "low", label: "Low"),
                SettingEnumOption(value: "medium", label: "Medium"),
                SettingEnumOption(value: "high", label: "High"),
                SettingEnumOption(value: "xhigh", label: "Extra High")
            ]),
            defaultValue: .string(""),
            scope: .workspace,
            agentPolicy: .proposeChange
        ),
        SettingDescriptor(
            key: SettingKey.agentAntigravityIdleTimeoutMinutes.rawValue,
            title: "Antigravity Idle Timeout",
            description: "Stop the window's idle Antigravity process after this many minutes (0 = Off). Off by default since all Antigravity chats in a window share one process; resumes automatically on the next message.",
            section: .agents,
            valueType: .int(min: 0, max: 1440),
            defaultValue: .int(0),
            scope: .global,
            agentPolicy: .proposeChange
        ),
        SettingDescriptor(
            key: SettingKey.agentVoiceEnabled.rawValue,
            title: "Enable Voice Mode",
            description: "Show the Voice Mode button in chat panes and enable hands-free voice shortcuts.",
            section: .agents,
            valueType: .bool,
            defaultValue: .bool(true),
            scope: .global,
            agentPolicy: .proposeChange
        ),
        SettingDescriptor(
            key: SettingKey.agentVoiceIdentifier.rawValue,
            title: "Voice",
            description: "Spoken voice for chat Voice Mode. Automatic uses your macOS System Voice and prefers its Enhanced or Premium variant.",
            section: .agents,
            valueType: .string,
            defaultValue: .string(""),
            scope: .global,
            agentPolicy: .proposeChange,
            placeholder: "System Default"
        ),
        SettingDescriptor(
            key: SettingKey.agentVoiceRate.rawValue,
            title: "Speaking Rate",
            description: "Speech speed multiplier for Voice Mode replies (1.0× is the macOS default).",
            section: .agents,
            valueType: .double(min: 0.5, max: 2.0),
            defaultValue: .double(1.0),
            scope: .global,
            agentPolicy: .proposeChange
        ),
        SettingDescriptor(
            key: SettingKey.agentVoiceSilenceSeconds.rawValue,
            title: "Silence Before Sending",
            description: "Seconds of silence after you stop talking before Voice Mode automatically sends your message.",
            section: .agents,
            valueType: .double(min: 0.6, max: 4.0),
            defaultValue: .double(1.6),
            scope: .global,
            agentPolicy: .proposeChange
        )
    ])
}
