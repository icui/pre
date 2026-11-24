import Foundation

public enum SettingsLayerKind: String, Equatable, Hashable, Sendable {
    case global
    case workspace

    public var displayName: String {
        switch self {
        case .global: return "Global"
        case .workspace: return "Workspace"
        }
    }
}

public struct SettingsDiagnostic: Equatable, Hashable, Sendable, Identifiable {
    public enum Severity: String, Equatable, Hashable, Sendable {
        case warning
        case error
    }

    public var id: String { "\(sourceURL?.path ?? layer.rawValue):\(key ?? ""):\(severity.rawValue):\(message)" }

    public let sourceURL: URL?
    public let layer: SettingsLayerKind
    public let key: String?
    public let severity: Severity
    public let message: String

    public init(
        sourceURL: URL?,
        layer: SettingsLayerKind,
        key: String? = nil,
        severity: Severity,
        message: String
    ) {
        self.sourceURL = sourceURL
        self.layer = layer
        self.key = key
        self.severity = severity
        self.message = message
    }

    /// Formatted consistently with `SyntaxFiles` problem strings (`<path>: <key>: <message>`).
    public var formatted: String {
        let prefix = sourceURL?.path ?? "\(layer.displayName) settings"
        if let key, !key.isEmpty {
            return "\(prefix): \(key): \(message)"
        }
        return "\(prefix): \(message)"
    }
}

/// One validated layer of settings (either global or workspace), parsed with fault isolation
/// so a bad key or unknown setting never drops other valid keys in the same file.
public struct SettingsLayer: Equatable, Sendable {
    public let kind: SettingsLayerKind
    public let sourceURL: URL?
    /// Validated top-level values keyed by canonical descriptor key.
    public let values: [String: SettingValue]
    /// Validated per-language overrides keyed by lowercased language ID -> canonical key -> value.
    public let languageOverrides: [String: [String: SettingValue]]
    /// Unknown keys encountered at top level (kept for inspection; never dropped on UI writes).
    public let unknownKeys: [String: SettingValue]
    /// True when the file existed on disk but failed JSON/JSONC syntax or top-level object parsing.
    public let isMalformed: Bool
    public let diagnostics: [SettingsDiagnostic]

    public init(
        kind: SettingsLayerKind,
        sourceURL: URL? = nil,
        values: [String: SettingValue] = [:],
        languageOverrides: [String: [String: SettingValue]] = [:],
        unknownKeys: [String: SettingValue] = [:],
        isMalformed: Bool = false,
        diagnostics: [SettingsDiagnostic] = []
    ) {
        self.kind = kind
        self.sourceURL = sourceURL
        self.values = values
        self.languageOverrides = languageOverrides
        self.unknownKeys = unknownKeys
        self.isMalformed = isMalformed
        self.diagnostics = diagnostics
    }

    public static func empty(kind: SettingsLayerKind, sourceURL: URL? = nil) -> SettingsLayer {
        SettingsLayer(kind: kind, sourceURL: sourceURL)
    }

    /// Parses a raw top-level JSON object against `registry`, isolating invalid keys,
    /// scope violations, deprecated aliases, and unknown keys into diagnostics.
    public static func parse(
        raw: [String: SettingValue],
        kind: SettingsLayerKind,
        sourceURL: URL? = nil,
        registry: SettingsRegistry = .builtIn
    ) -> SettingsLayer {
        var values: [String: SettingValue] = [:]
        var canonicalSet = Set<String>()
        var languageOverrides: [String: [String: SettingValue]] = [:]
        var unknownKeys: [String: SettingValue] = [:]
        var diagnostics: [SettingsDiagnostic] = []

        for key in raw.keys.sorted() {
            guard let rawValue = raw[key] else { continue }

            // Standard JSON Schema reference is accepted silently.
            if key == "$schema" {
                if case .string = rawValue {
                    continue
                }
                diagnostics.append(SettingsDiagnostic(
                    sourceURL: sourceURL,
                    layer: kind,
                    key: key,
                    severity: .warning,
                    message: "expected string, found \(rawValue.typeName)"
                ))
                continue
            }

            // Per-language override block, e.g. "[swift]" or "[c][cpp]".
            if key.hasPrefix("[") && key.hasSuffix("]") {
                guard let languages = parseLanguageBlockKey(key) else {
                    diagnostics.append(SettingsDiagnostic(
                        sourceURL: sourceURL,
                        layer: kind,
                        key: key,
                        severity: .error,
                        message: "invalid language override selector (expected e.g. \"[swift]\")"
                    ))
                    continue
                }
                guard case .object(let nested) = rawValue else {
                    diagnostics.append(SettingsDiagnostic(
                        sourceURL: sourceURL,
                        layer: kind,
                        key: key,
                        severity: .error,
                        message: "language override block must be an object, found \(rawValue.typeName)"
                    ))
                    continue
                }
                parseLanguageBlock(
                    nested,
                    blockKey: key,
                    languages: languages,
                    kind: kind,
                    sourceURL: sourceURL,
                    registry: registry,
                    into: &languageOverrides,
                    diagnostics: &diagnostics
                )
                continue
            }

            guard let resolved = registry.resolveDescriptor(forKey: key) else {
                unknownKeys[key] = rawValue
                diagnostics.append(SettingsDiagnostic(
                    sourceURL: sourceURL,
                    layer: kind,
                    key: key,
                    severity: .warning,
                    message: "unknown setting"
                ))
                continue
            }

            let descriptor = resolved.descriptor
            if let alias = resolved.matchedAlias {
                diagnostics.append(SettingsDiagnostic(
                    sourceURL: sourceURL,
                    layer: kind,
                    key: alias,
                    severity: .warning,
                    message: "deprecated setting; use \"\(descriptor.key)\" instead"
                ))
            }

            if kind == .workspace && !descriptor.scope.allowsWorkspace {
                diagnostics.append(SettingsDiagnostic(
                    sourceURL: sourceURL,
                    layer: kind,
                    key: key,
                    severity: .warning,
                    message: "global-only setting is ignored in workspace settings"
                ))
                continue
            }

            switch descriptor.valueType.validate(rawValue) {
            case .success(let normalized):
                if resolved.matchedAlias == nil {
                    values[descriptor.key] = normalized
                    canonicalSet.insert(descriptor.key)
                } else if !canonicalSet.contains(descriptor.key) {
                    values[descriptor.key] = normalized
                }
            case .failure(let error):
                diagnostics.append(SettingsDiagnostic(
                    sourceURL: sourceURL,
                    layer: kind,
                    key: key,
                    severity: .error,
                    message: error.message
                ))
            }
        }

        return SettingsLayer(
            kind: kind,
            sourceURL: sourceURL,
            values: values,
            languageOverrides: languageOverrides,
            unknownKeys: unknownKeys,
            isMalformed: false,
            diagnostics: diagnostics
        )
    }

    /// Parses VS Code–style language override selectors: `"[swift]"` -> `["swift"]`,
    /// `"[c][cpp]"` -> `["c", "cpp"]`. Returns `nil` for empty or malformed bracket sequences.
    public static func parseLanguageBlockKey(_ key: String) -> [String]? {
        guard key.hasPrefix("[") && key.hasSuffix("]") else { return nil }
        var languages: [String] = []
        var index = key.startIndex

        while index < key.endIndex {
            guard key[index] == "[" else { return nil }
            let contentStart = key.index(after: index)
            guard let close = key[contentStart...].firstIndex(of: "]") else { return nil }
            let rawID = key[contentStart..<close].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !rawID.isEmpty, !rawID.contains("[") else { return nil }
            languages.append(rawID)
            index = key.index(after: close)
        }

        return languages.isEmpty ? nil : languages
    }

    private static func parseLanguageBlock(
        _ nested: [String: SettingValue],
        blockKey: String,
        languages: [String],
        kind: SettingsLayerKind,
        sourceURL: URL?,
        registry: SettingsRegistry,
        into languageOverrides: inout [String: [String: SettingValue]],
        diagnostics: inout [SettingsDiagnostic]
    ) {
        var blockValues: [String: SettingValue] = [:]
        var canonicalSet = Set<String>()

        for key in nested.keys.sorted() {
            guard let rawValue = nested[key] else { continue }
            let fullKey = "\(blockKey).\(key)"

            guard let resolved = registry.resolveDescriptor(forKey: key) else {
                diagnostics.append(SettingsDiagnostic(
                    sourceURL: sourceURL,
                    layer: kind,
                    key: fullKey,
                    severity: .warning,
                    message: "unknown setting"
                ))
                continue
            }

            let descriptor = resolved.descriptor
            if let alias = resolved.matchedAlias {
                diagnostics.append(SettingsDiagnostic(
                    sourceURL: sourceURL,
                    layer: kind,
                    key: "\(blockKey).\(alias)",
                    severity: .warning,
                    message: "deprecated setting; use \"\(descriptor.key)\" instead"
                ))
            }

            guard descriptor.scope.allowsLanguage else {
                diagnostics.append(SettingsDiagnostic(
                    sourceURL: sourceURL,
                    layer: kind,
                    key: fullKey,
                    severity: .warning,
                    message: "cannot be overridden per language (scope: \(descriptor.scope.displayName))"
                ))
                continue
            }

            switch descriptor.valueType.validate(rawValue) {
            case .success(let normalized):
                if resolved.matchedAlias == nil {
                    blockValues[descriptor.key] = normalized
                    canonicalSet.insert(descriptor.key)
                } else if !canonicalSet.contains(descriptor.key) {
                    blockValues[descriptor.key] = normalized
                }
            case .failure(let error):
                diagnostics.append(SettingsDiagnostic(
                    sourceURL: sourceURL,
                    layer: kind,
                    key: fullKey,
                    severity: .error,
                    message: error.message
                ))
            }
        }

        guard !blockValues.isEmpty else { return }
        for language in languages {
            var existing = languageOverrides[language] ?? [:]
            for (k, v) in blockValues {
                existing[k] = v
            }
            languageOverrides[language] = existing
        }
    }
}

/// Provenance of a resolved setting value.
public enum SettingSource: Equatable, Hashable, Sendable {
    case `default`
    case global
    case workspace
    case globalLanguage(String)
    case workspaceLanguage(String)

    public var displayLabel: String {
        switch self {
        case .default: return "Default"
        case .global: return "Global"
        case .workspace: return "Workspace"
        case .globalLanguage(let lang): return "Global [\(lang)]"
        case .workspaceLanguage(let lang): return "Workspace [\(lang)]"
        }
    }

    public var isWorkspaceLayer: Bool {
        switch self {
        case .workspace, .workspaceLanguage: return true
        case .default, .global, .globalLanguage: return false
        }
    }
}

/// Fully resolved value for one setting, including provenance and individual layer values.
public struct ResolvedSetting: Equatable, Sendable, Identifiable {
    public var id: String { descriptor.key }

    public let descriptor: SettingDescriptor
    public let value: SettingValue
    public let source: SettingSource
    public let globalValue: SettingValue?
    public let workspaceValue: SettingValue?
    public let languageOverrideValue: SettingValue?

    public var isOverriddenInWorkspace: Bool {
        workspaceValue != nil
    }

    public var isModifiedFromDefault: Bool {
        source != .default && value != descriptor.defaultValue
    }
}

/// Summary of one per-language override entry for Settings UI inspection.
public struct LanguageSettingOverride: Equatable, Sendable, Identifiable {
    public var id: String { "\(language):\(descriptor.key)" }

    public let language: String
    public let descriptor: SettingDescriptor
    public let value: SettingValue
}

/// Resolved editor preferences for a single buffer (optionally specialized for its language ID).
public struct EditorSettings: Equatable, Sendable {
    public let theme: String
    public let fontFamily: String
    public let fontSize: Double
    public let tabSize: Int
    public let insertSpaces: Bool
    public let detectIndentation: Bool
    public let wordWrap: Bool
    public let lineNumbers: Bool

    public init(
        theme: String = "",
        fontFamily: String = "",
        fontSize: Double = 13,
        tabSize: Int = 4,
        insertSpaces: Bool = true,
        detectIndentation: Bool = true,
        wordWrap: Bool = false,
        lineNumbers: Bool = true
    ) {
        self.theme = theme
        self.fontFamily = fontFamily
        self.fontSize = fontSize
        self.tabSize = tabSize
        self.insertSpaces = insertSpaces
        self.detectIndentation = detectIndentation
        self.wordWrap = wordWrap
        self.lineNumbers = lineNumbers
    }
}

/// Layered resolution over built-in defaults, global `settings.json`, and optional workspace
/// `.pre/settings.json`.
///
/// Precedence (lowest to highest, matching VS Code and Zed):
/// 1. Built-in schema default
/// 2. Global top-level (`~/Library/Application Support/Pre/settings.json`)
/// 3. Workspace top-level (`<mainFolder>/.pre/settings.json`, when scope allows workspace)
/// 4. Global per-language (`"[<lang>]"`, when scope allows language)
/// 5. Workspace per-language (`"[<lang>]"`, when scope allows language)
public struct ResolvedSettings: Equatable, Sendable {
    public let registry: SettingsRegistry
    public let global: SettingsLayer
    public let workspace: SettingsLayer?

    public init(
        registry: SettingsRegistry = .builtIn,
        global: SettingsLayer = .empty(kind: .global),
        workspace: SettingsLayer? = nil
    ) {
        self.registry = registry
        self.global = global
        self.workspace = workspace
    }

    public func resolve(key: String, language: String? = nil) -> ResolvedSetting? {
        guard let descriptor = registry.descriptor(forKey: key) else { return nil }
        return resolve(descriptor: descriptor, language: language)
    }

    public func resolve(descriptor: SettingDescriptor, language: String? = nil) -> ResolvedSetting {
        let key = descriptor.key
        var effective = descriptor.defaultValue
        var source: SettingSource = .default

        let globalVal = global.values[key]
        if let globalVal {
            effective = globalVal
            source = .global
        }

        let workspaceVal: SettingValue? = descriptor.scope.allowsWorkspace ? workspace?.values[key] : nil
        if let workspaceVal {
            effective = workspaceVal
            source = .workspace
        }

        var langOverrideVal: SettingValue?
        if let rawLang = language?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !rawLang.isEmpty,
           descriptor.scope.allowsLanguage {
            if let v = global.languageOverrides[rawLang]?[key] {
                effective = v
                source = .globalLanguage(rawLang)
                langOverrideVal = v
            }
            if let v = workspace?.languageOverrides[rawLang]?[key] {
                effective = v
                source = .workspaceLanguage(rawLang)
                langOverrideVal = v
            }
        }

        return ResolvedSetting(
            descriptor: descriptor,
            value: effective,
            source: source,
            globalValue: globalVal,
            workspaceValue: workspaceVal,
            languageOverrideValue: langOverrideVal
        )
    }

    public func bool(for key: SettingKey<Bool>, language: String? = nil) -> Bool {
        resolve(key: key.rawValue, language: language)?.value.boolValue ?? false
    }

    public func int(for key: SettingKey<Int>, language: String? = nil) -> Int {
        resolve(key: key.rawValue, language: language)?.value.intValue ?? 0
    }

    public func double(for key: SettingKey<Double>, language: String? = nil) -> Double {
        resolve(key: key.rawValue, language: language)?.value.doubleValue ?? 0
    }

    public func string(for key: SettingKey<String>, language: String? = nil) -> String {
        resolve(key: key.rawValue, language: language)?.value.stringValue ?? ""
    }

    public func stringArray(for key: SettingKey<[String]>, language: String? = nil) -> [String] {
        resolve(key: key.rawValue, language: language)?.value.stringArrayValue ?? []
    }

    public func editorSettings(forLanguage language: String? = nil) -> EditorSettings {
        EditorSettings(
            theme: string(for: .editorTheme, language: language),
            fontFamily: string(for: .editorFontFamily, language: language),
            fontSize: double(for: .editorFontSize, language: language),
            tabSize: int(for: .editorTabSize, language: language),
            insertSpaces: bool(for: .editorInsertSpaces, language: language),
            detectIndentation: bool(for: .editorDetectIndentation, language: language),
            wordWrap: bool(for: .editorWordWrap, language: language),
            lineNumbers: bool(for: .editorLineNumbers, language: language)
        )
    }

    /// Top-level settings explicitly overridden in the workspace layer.
    public var workspaceOverrides: [ResolvedSetting] {
        guard let workspace else { return [] }
        return registry.descriptors.compactMap { descriptor in
            guard descriptor.scope.allowsWorkspace, workspace.values[descriptor.key] != nil else { return nil }
            return resolve(descriptor: descriptor)
        }
    }

    /// Per-language overrides declared in the workspace layer, sorted by language then key.
    public var workspaceLanguageOverrides: [LanguageSettingOverride] {
        languageOverrides(in: workspace)
    }

    /// Per-language overrides declared in the global layer, sorted by language then key.
    public var globalLanguageOverrides: [LanguageSettingOverride] {
        languageOverrides(in: global)
    }

    private func languageOverrides(in layer: SettingsLayer?) -> [LanguageSettingOverride] {
        guard let layer else { return [] }
        var items: [LanguageSettingOverride] = []
        for lang in layer.languageOverrides.keys.sorted() {
            guard let entries = layer.languageOverrides[lang] else { continue }
            for key in entries.keys.sorted() {
                if let descriptor = registry.descriptor(forKey: key), let value = entries[key] {
                    items.append(LanguageSettingOverride(language: lang, descriptor: descriptor, value: value))
                }
            }
        }
        return items
    }

    public var allDiagnostics: [SettingsDiagnostic] {
        global.diagnostics + (workspace?.diagnostics ?? [])
    }

    public var problemMessages: [String] {
        allDiagnostics.map(\.formatted)
    }
}

public enum SettingsWriteError: Error, Equatable, LocalizedError, Sendable {
    case malformedFile(URL, detail: String)
    case unknownKey(String)
    case scopeViolation(key: String, scope: SettingScope, target: SettingsLayerKind)
    case invalidValue(key: String, detail: String)

    public var errorDescription: String? {
        switch self {
        case .malformedFile(let url, let detail):
            return "Cannot update \(url.lastPathComponent) because it contains syntax errors (\(detail)). Fix or open the file to edit it."
        case .unknownKey(let key):
            return "Unknown setting key \"\(key)\"."
        case .scopeViolation(let key, let scope, let target):
            return "Setting \"\(key)\" (\(scope.displayName)) cannot be written to \(target.displayName.lowercased()) settings."
        case .invalidValue(let key, let detail):
            return "Invalid value for \"\(key)\": \(detail)."
        }
    }
}

/// File I/O for global (`~/Library/Application Support/Pre/settings.json`) and workspace
/// (`<mainFolder>/.pre/settings.json`) settings files.
public enum SettingsFile {
    public static let fileName = "settings.json"

    public static func globalURL(applicationSupport: URL = .applicationSupportDirectory) -> URL {
        applicationSupport
            .appending(path: "Pre", directoryHint: .isDirectory)
            .appending(path: fileName, directoryHint: .notDirectory)
    }

    public static func workspaceURL(mainFolder: URL) -> URL {
        PreFolder.url(main: mainFolder).appending(path: fileName, directoryHint: .notDirectory)
    }

    public static func load(
        url: URL,
        kind: SettingsLayerKind,
        registry: SettingsRegistry = .builtIn,
        fileManager: FileManager = .default
    ) -> SettingsLayer {
        guard fileManager.fileExists(atPath: url.path) else {
            return .empty(kind: kind, sourceURL: url)
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            return SettingsLayer(
                kind: kind,
                sourceURL: url,
                isMalformed: true,
                diagnostics: [SettingsDiagnostic(
                    sourceURL: url,
                    layer: kind,
                    severity: .error,
                    message: error.localizedDescription
                )]
            )
        }

        do {
            let raw = try JSONC.parseObject(from: data)
            return SettingsLayer.parse(raw: raw, kind: kind, sourceURL: url, registry: registry)
        } catch {
            return SettingsLayer(
                kind: kind,
                sourceURL: url,
                isMalformed: true,
                diagnostics: [SettingsDiagnostic(
                    sourceURL: url,
                    layer: kind,
                    severity: .error,
                    message: error.localizedDescription
                )]
            )
        }
    }

    /// Updates or removes a single top-level key in `url` while preserving all other keys
    /// (including unknown keys, `$schema`, and `[language]` override blocks).
    /// Refuses to overwrite a syntactically malformed file so hand edits are never lost.
    public static func update(
        key: String,
        value: SettingValue?,
        in url: URL,
        kind: SettingsLayerKind = .global,
        registry: SettingsRegistry = .builtIn,
        createPreFolder: URL? = nil,
        keepOutOfGit: Bool = true,
        fileManager: FileManager = .default
    ) throws {
        guard let descriptor = registry.descriptor(forKey: key) else {
            throw SettingsWriteError.unknownKey(key)
        }
        if kind == .workspace && !descriptor.scope.allowsWorkspace {
            throw SettingsWriteError.scopeViolation(key: key, scope: descriptor.scope, target: kind)
        }

        let normalizedValue: SettingValue?
        if let value {
            switch descriptor.valueType.validate(value) {
            case .success(let normalized):
                normalizedValue = normalized
            case .failure(let error):
                throw SettingsWriteError.invalidValue(key: key, detail: error.message)
            }
        } else {
            normalizedValue = nil
        }

        var object: [String: SettingValue] = [:]
        if fileManager.fileExists(atPath: url.path) {
            let data = try Data(contentsOf: url)
            do {
                object = try JSONC.parseObject(from: data)
            } catch {
                throw SettingsWriteError.malformedFile(url, detail: error.localizedDescription)
            }
        }

        // Remove any deprecated aliases for this key when writing its canonical value.
        for alias in descriptor.aliases {
            object.removeValue(forKey: alias)
        }

        if let normalizedValue {
            if kind == .global && normalizedValue == descriptor.defaultValue {
                object.removeValue(forKey: key)
            } else {
                object[key] = normalizedValue
            }
        } else {
            object.removeValue(forKey: key)
        }

        if let mainFolder = createPreFolder {
            try PreFolder.prepare(main: mainFolder, keepOutOfGit: keepOutOfGit, fileManager: fileManager)
        } else {
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }

        let encoded = try JSONC.encodeObject(object)
        try encoded.write(to: url, options: .atomic)
    }

    /// Ensures `url` exists on disk (creating its parent directory or `.pre/` as needed)
    /// without overwriting an existing file.
    public static func ensureExists(
        at url: URL,
        template: String = "{\n}\n",
        createPreFolder: URL? = nil,
        keepOutOfGit: Bool = true,
        fileManager: FileManager = .default
    ) throws {
        if fileManager.fileExists(atPath: url.path) { return }
        if let mainFolder = createPreFolder {
            try PreFolder.prepare(main: mainFolder, keepOutOfGit: keepOutOfGit, fileManager: fileManager)
        } else {
            try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        try Data(template.utf8).write(to: url, options: .atomic)
    }
}

/// Policy gate for future coding agents (steps 17–20) interacting with settings.
/// Agents may always read the schema and resolved values; they may never silently write
/// settings, and may only propose changes for `.proposeChange` keys (never safeguards/binaries).
public enum SettingsAgentBridge {
    public enum ProposalCheck: Equatable, Sendable {
        case allowedProposal(normalizedValue: SettingValue)
        case forbidden(reason: String)
        case unknownKey
    }

    public static func checkProposal(
        key: String,
        value: SettingValue,
        target: SettingsLayerKind,
        language: String? = nil,
        registry: SettingsRegistry = .builtIn
    ) -> ProposalCheck {
        guard let descriptor = registry.descriptor(forKey: key) else {
            return .unknownKey
        }
        guard descriptor.agentPolicy == .proposeChange else {
            return .forbidden(reason: "Setting \"\(key)\" is read-only for agents (security or safeguard setting).")
        }
        if target == .workspace && !descriptor.scope.allowsWorkspace {
            return .forbidden(reason: "Setting \"\(key)\" is global-only and cannot be set in workspace settings.")
        }
        if let language, !language.isEmpty, !descriptor.scope.allowsLanguage {
            return .forbidden(reason: "Setting \"\(key)\" does not support per-language overrides.")
        }
        switch descriptor.valueType.validate(value) {
        case .success(let normalized):
            return .allowedProposal(normalizedValue: normalized)
        case .failure(let error):
            return .forbidden(reason: error.message)
        }
    }
}
