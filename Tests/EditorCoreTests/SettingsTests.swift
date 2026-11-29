import EditorCore
import Foundation
import Testing

@Suite("Settings schema, layering, JSONC and file persistence")
struct SettingsTests {
    private func makeTempDir() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "pre-settings-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("Built-in schema descriptors all have valid defaults and metadata")
    func builtInSchemaIsValid() {
        let registry = SettingsRegistry.builtIn
        #expect(!registry.descriptors.isEmpty)
        #expect(registry.sections.map(\.id) == ["editor", "workspace", "sidebar", "keyboard", "intelligence", "environment", "agents"])

        for descriptor in registry.descriptors {
            #expect(!descriptor.key.isEmpty)
            #expect(!descriptor.title.isEmpty)
            #expect(!descriptor.description.isEmpty)
            let validation = descriptor.valueType.validate(descriptor.defaultValue)
            if case .failure(let error) = validation {
                Issue.record("Default for \(descriptor.key) failed validation: \(error.message)")
            }
        }
    }

    @Test("Registry is extensible with custom sections, complex types and aliases")
    func registryExtensibilityAndAliases() throws {
        var registry = SettingsRegistry.builtIn
        let tasksSection = SettingSection(id: "tasks", title: "Tasks", order: 60)
        registry.register([
            SettingDescriptor(
                key: "files.exclude",
                title: "Exclude Patterns",
                description: "Glob patterns hidden from file search.",
                section: .workspace,
                valueType: .stringArray,
                defaultValue: .array([.string(".git")]),
                scope: .workspace,
                aliases: ["search.excludeGlobs"]
            ),
            SettingDescriptor(
                key: "tasks.env",
                title: "Task Environment",
                description: "Extra environment variables passed to tasks.",
                section: tasksSection,
                valueType: .object,
                defaultValue: .object([:]),
                scope: .workspace
            )
        ])

        let json = """
        {
            "search.excludeGlobs": ["node_modules", ".build"],
            "tasks.env": { "CI": "1", "JOBS": 4 }
        }
        """
        let raw = try JSONC.parseObject(from: Data(json.utf8))
        let layer = SettingsLayer.parse(raw: raw, kind: .workspace, registry: registry)
        let resolved = ResolvedSettings(registry: registry, global: .empty(kind: .global), workspace: layer)

        #expect(resolved.stringArray(for: SettingKey<[String]>("files.exclude")) == ["node_modules", ".build"])
        let envValue = resolved.resolve(key: "tasks.env")?.value
        #expect(envValue == .object(["CI": .string("1"), "JOBS": .int(4)]))
        // Alias emitted a deprecation warning without dropping the value.
        let aliasWarning = layer.diagnostics.first { $0.key == "search.excludeGlobs" }
        #expect(aliasWarning?.severity == .warning)
        #expect(aliasWarning?.message.contains("files.exclude") == true)
    }

    @Test("Layering precedence and provenance: default < global < workspace < global [lang] < workspace [lang]")
    func layeringAndLanguagePrecedence() throws {
        let globalRaw = try JSONC.parseObject(from: Data("""
        {
            "editor.tabSize": 2,
            "editor.insertSpaces": true,
            "editor.wordWrap": false,
            "[go]": {
                "editor.insertSpaces": false,
                "editor.tabSize": 8
            },
            "[c][cpp]": {
                "editor.tabSize": 2
            }
        }
        """.utf8))
        let workspaceRaw = try JSONC.parseObject(from: Data("""
        {
            "editor.tabSize": 3,
            "editor.wordWrap": true,
            "[Swift]": {
                "editor.tabSize": 4
            },
            "[go]": {
                "editor.tabSize": 4
            }
        }
        """.utf8))

        let globalLayer = SettingsLayer.parse(raw: globalRaw, kind: .global)
        let workspaceLayer = SettingsLayer.parse(raw: workspaceRaw, kind: .workspace)
        let resolved = ResolvedSettings(global: globalLayer, workspace: workspaceLayer)

        // Default (not set in either file)
        let fontSize = resolved.resolve(key: "editor.fontSize")
        #expect(fontSize?.value == .double(13))
        #expect(fontSize?.source == .default)

        // Global wins over default when workspace doesn't set it
        let insertSpaces = resolved.resolve(key: "editor.insertSpaces")
        #expect(insertSpaces?.value == .bool(true))
        #expect(insertSpaces?.source == .global)

        // Workspace wins over global for general files
        let generalTab = resolved.resolve(key: "editor.tabSize")
        #expect(generalTab?.value == .int(3))
        #expect(generalTab?.source == .workspace)
        #expect(generalTab?.globalValue == .int(2))
        #expect(generalTab?.workspaceValue == .int(3))
        #expect(generalTab?.isOverriddenInWorkspace == true)

        // Global [go] overrides workspace top-level insertSpaces, while workspace [go] overrides global [go] tabSize
        let goSpaces = resolved.resolve(key: "editor.insertSpaces", language: "go")
        #expect(goSpaces?.value == .bool(false))
        #expect(goSpaces?.source == .globalLanguage("go"))

        let goTab = resolved.resolve(key: "editor.tabSize", language: "go")
        #expect(goTab?.value == .int(4))
        #expect(goTab?.source == .workspaceLanguage("go"))

        // Case-insensitive [Swift] matches "swift"
        let swiftTab = resolved.resolve(key: "editor.tabSize", language: "swift")
        #expect(swiftTab?.value == .int(4))
        #expect(swiftTab?.source == .workspaceLanguage("swift"))

        // Multi-language selector "[c][cpp]" applies to both "c" and "cpp"
        #expect(resolved.int(for: .editorTabSize, language: "c") == 2)
        #expect(resolved.int(for: .editorTabSize, language: "cpp") == 2)
        #expect(resolved.resolve(key: "editor.tabSize", language: "cpp")?.source == .globalLanguage("cpp"))

        // EditorSettings convenience snapshot
        let swiftEditor = resolved.editorSettings(forLanguage: "swift")
        #expect(swiftEditor.tabSize == 4)
        #expect(swiftEditor.wordWrap == true)
        #expect(swiftEditor.insertSpaces == true)
    }

    @Test("Scope enforcement rejects global-only keys in workspace and non-language keys in [lang]")
    func scopeEnforcement() throws {
        let workspaceRaw = try JSONC.parseObject(from: Data("""
        {
            "environment.pathOverride": "/evil/bin",
            "agent.claude.binary": "/tmp/fake-claude",
            "intelligence.enabled": false,
            "workspace.keepPreOutOfGit": false,
            "[swift]": {
                "editor.theme": "dark.json",
                "editor.tabSize": 2
            }
        }
        """.utf8))

        let workspaceLayer = SettingsLayer.parse(raw: workspaceRaw, kind: .workspace)
        let resolved = ResolvedSettings(global: .empty(kind: .global), workspace: workspaceLayer)

        // Global-only keys ignored in workspace
        #expect(resolved.string(for: .environmentPathOverride) == "")
        #expect(resolved.string(for: .agentClaudeBinary) == "")
        #expect(resolved.bool(for: .intelligenceEnabled) == true)

        // Valid workspace-scoped and language-scoped keys still applied
        #expect(resolved.bool(for: .workspaceKeepPreOutOfGit) == false)
        #expect(resolved.int(for: .editorTabSize, language: "swift") == 2)
        #expect(resolved.string(for: .editorTheme, language: "swift") == "")

        // Diagnostics recorded for each scope violation
        let diagKeys = Set(workspaceLayer.diagnostics.compactMap(\.key))
        #expect(diagKeys.contains("environment.pathOverride"))
        #expect(diagKeys.contains("agent.claude.binary"))
        #expect(diagKeys.contains("intelligence.enabled"))
        #expect(diagKeys.contains("[swift].editor.theme"))
    }

    @Test("Fault isolation: unknown keys, wrong types and out-of-range values keep valid keys intact")
    func faultIsolation() throws {
        let raw = try JSONC.parseObject(from: Data("""
        {
            "$schema": "https://example.com/pre-settings.schema.json",
            "editor.tabSize": "four",
            "editor.fontSize": 999,
            "editor.insertSpaces": false,
            "agent.defaultProvider": "unknown-agent",
            "future.experimentalFlag": true,
            "[]": { "editor.tabSize": 2 },
            "[swift]": "not-an-object"
        }
        """.utf8))

        let layer = SettingsLayer.parse(raw: raw, kind: .global)
        let resolved = ResolvedSettings(global: layer)

        // Valid key survived
        #expect(resolved.bool(for: .editorInsertSpaces) == false)
        // Invalid keys fell back to defaults
        #expect(resolved.int(for: .editorTabSize) == 4)
        #expect(resolved.double(for: .editorFontSize) == 13)
        #expect(resolved.string(for: .agentDefaultProvider) == "onDevice")
        // Unknown key tracked for inspection, $schema accepted silently
        #expect(layer.unknownKeys["future.experimentalFlag"] == .bool(true))
        #expect(!layer.diagnostics.contains { $0.key == "$schema" })

        let diagKeys = Set(layer.diagnostics.compactMap(\.key))
        #expect(diagKeys.contains("editor.tabSize"))
        #expect(diagKeys.contains("editor.fontSize"))
        #expect(diagKeys.contains("agent.defaultProvider"))
        #expect(diagKeys.contains("future.experimentalFlag"))
        #expect(diagKeys.contains("[]"))
        #expect(diagKeys.contains("[swift]"))
    }

    @Test("JSONC supports line comments, block comments, strings with slashes and trailing commas")
    func jsoncParsing() throws {
        let jsonc = """
        // Global Pre settings
        {
            /* Multi-line
               block comment */
            "environment.pathOverride": "/opt/homebrew/bin:https://not-a-comment", // inline comment
            "editor.tabSize": 2,
            "[markdown]": {
                "editor.wordWrap": true,
            },
        }
        """
        let raw = try JSONC.parseObject(from: Data(jsonc.utf8))
        let layer = SettingsLayer.parse(raw: raw, kind: .global)
        let resolved = ResolvedSettings(global: layer)

        #expect(layer.diagnostics.isEmpty)
        #expect(resolved.string(for: .environmentPathOverride) == "/opt/homebrew/bin:https://not-a-comment")
        #expect(resolved.int(for: .editorTabSize) == 2)
        #expect(resolved.bool(for: .editorWordWrap, language: "markdown") == true)
    }

    @Test("Malformed files produce readable errors without affecting other layers or being clobbered on write")
    func malformedFileHandling() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let globalURL = dir.appending(path: "global.json")
        let workspaceURL = dir.appending(path: "workspace.json")

        try Data("{\n  \"editor.tabSize\": 2,\n  broken\n}".utf8).write(to: globalURL)
        try Data("{\"editor.wordWrap\": true}\n".utf8).write(to: workspaceURL)

        let globalLayer = SettingsFile.load(url: globalURL, kind: .global)
        let workspaceLayer = SettingsFile.load(url: workspaceURL, kind: .workspace)
        let resolved = ResolvedSettings(global: globalLayer, workspace: workspaceLayer)

        #expect(globalLayer.isMalformed == true)
        #expect(globalLayer.diagnostics.count == 1)
        #expect(globalLayer.diagnostics.first?.severity == .error)
        #expect(globalLayer.diagnostics.first?.formatted.contains(globalURL.path) == true)

        // Workspace layer keeps working even though global file is broken.
        #expect(resolved.bool(for: .editorWordWrap) == true)
        #expect(resolved.int(for: .editorTabSize) == 4)

        // Writing through SettingsFile.update refuses to overwrite the broken file.
        #expect(throws: SettingsWriteError.self) {
            try SettingsFile.update(key: "editor.tabSize", value: .int(8), in: globalURL, kind: .global)
        }
        let stillBroken = try String(contentsOf: globalURL, encoding: .utf8)
        #expect(stillBroken.contains("broken"))

        // Non-object top-level JSON is also reported cleanly.
        let arrayURL = dir.appending(path: "array.json")
        try Data("[1, 2, 3]".utf8).write(to: arrayURL)
        let arrayLayer = SettingsFile.load(url: arrayURL, kind: .global)
        #expect(arrayLayer.isMalformed == true)
        #expect(arrayLayer.diagnostics.first?.message.contains("top-level JSON object") == true)
    }

    @Test("SettingsFile.update preserves unknown keys and language blocks, and handles default elision by layer")
    func nonDestructiveFileUpdates() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let globalURL = dir.appending(path: "settings.json")
        try Data("""
        {
            "$schema": "./schema.json",
            "future.key": ["a", "b"],
            "[swift]": {
                "editor.tabSize": 2
            }
        }
        """.utf8).write(to: globalURL)

        // Update one global key
        try SettingsFile.update(key: "editor.fontSize", value: .double(15), in: globalURL, kind: .global)
        let afterSet = try JSONC.parseObject(from: Data(contentsOf: globalURL))
        #expect(afterSet["$schema"] == .string("./schema.json"))
        #expect(afterSet["future.key"] == .array([.string("a"), .string("b")]))
        #expect(afterSet["[swift]"] == .object(["editor.tabSize": .int(2)]))
        #expect(afterSet["editor.fontSize"]?.doubleValue == 15)

        // Resetting global key to default removes it cleanly while preserving everything else
        try SettingsFile.update(key: "editor.fontSize", value: .double(13), in: globalURL, kind: .global)
        let afterReset = try JSONC.parseObject(from: Data(contentsOf: globalURL))
        #expect(afterReset["editor.fontSize"] == nil)
        #expect(afterReset["future.key"] == .array([.string("a"), .string("b")]))

        // Workspace layer keeps explicit default value (e.g. tabSize=4 overriding global tabSize=2)
        let mainFolder = dir.appending(path: "repo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: mainFolder, withIntermediateDirectories: true)
        let workspaceURL = SettingsFile.workspaceURL(mainFolder: mainFolder)
        try SettingsFile.update(
            key: "editor.tabSize",
            value: .int(4),
            in: workspaceURL,
            kind: .workspace,
            createPreFolder: mainFolder,
            keepOutOfGit: true
        )
        let wsRaw = try JSONC.parseObject(from: Data(contentsOf: workspaceURL))
        #expect(wsRaw["editor.tabSize"] == .int(4))
        #expect(FileManager.default.fileExists(atPath: PreFolder.url(main: mainFolder).appending(path: ".gitignore").path))
    }

    @Test("JSON Schema export encodes properties, constraints, scopes and language patternProperties")
    func jsonSchemaExport() throws {
        let data = try SettingsRegistry.builtIn.exportJSONSchema()
        let root = try JSONC.parseObject(from: data)

        #expect(root["$schema"] == .string("https://json-schema.org/draft/2020-12/schema"))
        let properties = try #require(root["properties"]?.objectValue)
        let tabSize = try #require(properties["editor.tabSize"]?.objectValue)
        #expect(tabSize["type"] == .string("integer"))
        #expect(tabSize["minimum"] == .int(1))
        #expect(tabSize["maximum"] == .int(16))
        #expect(tabSize["x-pre-scope"] == .string("language"))

        let permLevel = try #require(properties["agent.permissionLevel"]?.objectValue)
        #expect(permLevel["x-pre-agentPolicy"] == .string("readOnly"))
        let allowedLevels = try #require(permLevel["enum"]?.stringArrayValue)
        #expect(allowedLevels == ["readOnly", "ask", "acceptEdits", "auto"])

        let patternProps = try #require(root["patternProperties"]?.objectValue)
        let langBlock = try #require(patternProps["^(\\[[^\\]]+\\])+$"]?.objectValue)
        let langProps = try #require(langBlock["properties"]?.objectValue)
        #expect(langProps["editor.tabSize"] != nil)
        #expect(langProps["environment.pathOverride"] == nil)
        #expect(langProps["editor.theme"] == nil)
    }

    @Test("Agent policy forbids modifying safeguards and binaries while allowing ordinary proposals")
    func agentAccessPolicy() {
        // Ordinary editor preference can be proposed
        let ok = SettingsAgentBridge.checkProposal(
            key: "editor.tabSize",
            value: .int(2),
            target: .workspace,
            language: "swift"
        )
        #expect(ok == .allowedProposal(normalizedValue: .int(2)))

        // Security / safeguard / binary settings are read-only for agents
        for readOnlyKey in [
            "environment.pathOverride",
            "agent.permissionLevel",
            "agent.claude.binary",
            "agent.claude.interactiveApprovals",
            "agent.codex.binary",
            "agent.codex.sandbox"
        ] {
            let check = SettingsAgentBridge.checkProposal(
                key: readOnlyKey,
                value: .string("auto"),
                target: .global
            )
            if case .forbidden = check {
                // expected
            } else {
                Issue.record("Expected \(readOnlyKey) to be forbidden for agents, got \(check)")
            }
        }

        // Scope check still enforced for allowed keys
        let badScope = SettingsAgentBridge.checkProposal(
            key: "intelligence.enabled",
            value: .bool(false),
            target: .workspace
        )
        if case .forbidden = badScope {
            // expected
        } else {
            Issue.record("Expected global-only key to be forbidden in workspace target")
        }

        let badLang = SettingsAgentBridge.checkProposal(
            key: "editor.theme",
            value: .string("dark.json"),
            target: .workspace,
            language: "swift"
        )
        if case .forbidden = badLang {
            // expected
        } else {
            Issue.record("Expected non-language key to be forbidden in language block")
        }
    }

    @Test("Settings smart entry lifecycle: dynamic entry, pinning, popup close/undo, and default location")
    func settingsSmartEntryLifecycle() {
        // Without a folder (Home window): hidden until opened, then dynamic
        var homeOnly = WindowFolders()
        #expect(homeOnly.entries.map(\.id) == [SmartEntry.homeID])
        homeOnly.isSettingsShown = true
        #expect(homeOnly.entries.map(\.id) == [SmartEntry.homeID, SmartEntry.settingsID])
        #expect(homeOnly.entries.last?.kind == .settings)
        #expect(homeOnly.entries.last?.isPersistent == false)

        // With a main folder: dynamic by default and pinnable
        let main = URL(fileURLWithPath: "/tmp/settings-entry-repo")
        var withFolder = WindowFolders(main: main)
        withFolder.isSettingsShown = true
        let settingsEntry = withFolder.entries.first { $0.id == SmartEntry.settingsID }
        #expect(settingsEntry != nil)
        #expect(settingsEntry?.isPersistent == false)

        var pins = SidebarPins()
        #expect(SidebarPins.canToggle(settingsEntry!, hasMainFolder: true))
        pins.toggle(SmartEntry.settingsID, defaultPersistent: false)
        let applied = pins.apply(to: withFolder.entries)
        #expect(applied.first(where: { $0.id == SmartEntry.settingsID })?.isPersistent == true)

        // Left-swipe actions: immediate close when dynamic, Hide confirm when pinned
        #expect(SidebarSwipeActions.for(SmartEntry.settings(pinned: false), isUnsaved: false) == nil)
        #expect(SidebarSwipeActions.for(SmartEntry.settings(pinned: true), isUnsaved: false) == .confirm("Hide"))

        // Closing Settings popup from sidebar hides it and ⌘Z undo restores it
        var area = MainAreaState()
        let fileEntry = SmartEntry.file(main.appending(path: "a.swift"), relativeTo: main)
        area.open(fileEntry)
        area.openPopup(SmartEntry.settings(pinned: false))
        #expect(area.popup?.entry == SmartEntry.settingsID)

        var close = SidebarClose()
        var recents = RecentFiles()
        close.close(SmartEntry.settings(pinned: false), area: &area, recents: &recents)
        #expect(area.popup == nil)
        #expect(close.hidden.contains(SmartEntry.settingsID))

        let undone = close.undo(area: &area, recents: &recents)
        #expect(undone?.entry.id == SmartEntry.settingsID)
        #expect(!close.hidden.contains(SmartEntry.settingsID))
        #expect(area.popup?.entry == SmartEntry.settingsID)

        // Default docked location replaces the focused pane
        let loc = DefaultLocation.location(for: .settings, in: area.layout)
        #expect(loc == area.layout.focusedPane.map { .replace($0) })
    }

    @Test("find.openResultIn defaults to automatic, resolves popup vs pane context, validates values, and supports workspace overrides")
    func findOpenResultInSetting() {
        let defaults = ResolvedSettings(registry: .builtIn)
        #expect(defaults.string(for: .findOpenResultIn) == FindResultOpenMode.automatic.rawValue)

        // Automatic resolves to mainArea when Find is a popup and popup when Find is a docked pane
        #expect(FindResultOpenMode.automatic.resolved(findIsPopup: true) == .mainArea)
        #expect(FindResultOpenMode.automatic.resolved(findIsPopup: false) == .popup)
        // Explicit overrides remain strict regardless of Find's container
        #expect(FindResultOpenMode.popup.resolved(findIsPopup: true) == .popup)
        #expect(FindResultOpenMode.popup.resolved(findIsPopup: false) == .popup)
        #expect(FindResultOpenMode.mainArea.resolved(findIsPopup: true) == .mainArea)
        #expect(FindResultOpenMode.mainArea.resolved(findIsPopup: false) == .mainArea)
        #expect(FindResultOpenMode.split.resolved(findIsPopup: true) == .split)
        #expect(FindResultOpenMode.split.resolved(findIsPopup: false) == .split)

        let globalLayer = SettingsLayer.parse(
            raw: ["find.openResultIn": .string("popup")],
            kind: .global,
            registry: .builtIn
        )
        let workspaceLayer = SettingsLayer.parse(
            raw: ["find.openResultIn": .string("split")],
            kind: .workspace,
            registry: .builtIn
        )
        #expect(globalLayer.diagnostics.isEmpty)
        #expect(workspaceLayer.diagnostics.isEmpty)

        let globalOnly = ResolvedSettings(registry: .builtIn, global: globalLayer)
        #expect(globalOnly.string(for: .findOpenResultIn) == FindResultOpenMode.popup.rawValue)

        let overridden = ResolvedSettings(registry: .builtIn, global: globalLayer, workspace: workspaceLayer)
        #expect(overridden.string(for: .findOpenResultIn) == FindResultOpenMode.split.rawValue)

        let invalid = SettingsLayer.parse(
            raw: ["find.openResultIn": .string("floating")],
            kind: .global,
            registry: .builtIn
        )
        #expect(!invalid.diagnostics.isEmpty)
        let fallback = ResolvedSettings(registry: .builtIn, global: invalid)
        #expect(fallback.string(for: .findOpenResultIn) == FindResultOpenMode.automatic.rawValue)
    }
}
