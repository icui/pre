import Foundation

/// The skills Claude Code installs for itself, read from its own files so Pre can offer them in
/// Claude chats without starting the CLI: personal `~/.claude/skills/<name>/SKILL.md`, project
/// `<workspace>/.claude/skills/<name>/SKILL.md`, and the skills of every plugin that
/// `enabledPlugins` turns on (user, project and local settings), found through
/// `~/.claude/plugins/installed_plugins.json` (Claude Code 2.1.329).
public enum ClaudeNativeSkills {
    public static func scan(claudeHome: URL = FileManager.default.homeDirectoryForCurrentUser
                                .appendingPathComponent(".claude", isDirectory: true),
                            workspace: URL?) -> [AgentSkill] {
        var skills: [AgentSkill] = []
        skills += skillDirectories(in: claudeHome.appendingPathComponent("skills", isDirectory: true))
            .compactMap { load($0, plugin: nil) }
        if let workspace {
            skills += skillDirectories(in: workspace.appendingPathComponent(".claude/skills", isDirectory: true))
                .compactMap { load($0, plugin: nil) }
        }
        for plugin in enabledPluginFolders(claudeHome: claudeHome, workspace: workspace) {
            let name = pluginName(at: plugin.folder) ?? plugin.name
            for folder in pluginSkillFolders(plugin.folder) {
                guard var skill = load(folder, plugin: name) else { continue }
                // Claude names plugin skills `<plugin>:<skill>`.
                skill.name = "\(name):\(skill.name)"
                skills.append(skill)
            }
        }
        return skills
    }

    /// Install folders of the plugins that are turned on. Later settings files override earlier
    /// ones: `~/.claude/settings.json`, then `.claude/settings.json`, then `.claude/settings.local.json`.
    static func enabledPluginFolders(claudeHome: URL, workspace: URL?) -> [(name: String, folder: URL)] {
        var settingsFiles = [claudeHome.appendingPathComponent("settings.json")]
        if let workspace {
            settingsFiles.append(workspace.appendingPathComponent(".claude/settings.json"))
            settingsFiles.append(workspace.appendingPathComponent(".claude/settings.local.json"))
        }
        var enabled: [String: Bool] = [:]
        var order: [String] = []
        for file in settingsFiles {
            guard let json = readJSON(file), let plugins = json["enabledPlugins"] as? [String: Any] else { continue }
            for (id, value) in plugins.sorted(by: { $0.key < $1.key }) {
                if enabled[id] == nil { order.append(id) }
                enabled[id] = value as? Bool ?? false
            }
        }
        let installed = readJSON(claudeHome.appendingPathComponent("plugins/installed_plugins.json"))?["plugins"]
            as? [String: Any] ?? [:]
        let workspacePath = workspace?.standardizedFileURL.path
        return order.compactMap { id in
            guard enabled[id] == true, let installs = installed[id] as? [[String: Any]] else { return nil }
            // User installs apply everywhere; project and local ones only to their own folder.
            let install = installs.last { entry in
                guard let project = entry["projectPath"] as? String else { return true }
                return URL(fileURLWithPath: project).standardizedFileURL.path == workspacePath
            }
            guard let path = install?["installPath"] as? String else { return nil }
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            guard isDirectory(folder) else { return nil }
            return (String(id.split(separator: "@").first ?? Substring(id)), folder)
        }
    }

    /// Skill folders of one plugin: `skills/<name>/` plus any paths its manifest's `skills` field
    /// lists (a skill folder, or a folder of skill folders).
    static func pluginSkillFolders(_ plugin: URL) -> [URL] {
        var folders = skillDirectories(in: plugin.appendingPathComponent("skills", isDirectory: true))
        let manifest = readJSON(plugin.appendingPathComponent(".claude-plugin/plugin.json"))
        let declared: [String] = (manifest?["skills"] as? [String]) ?? (manifest?["skills"] as? String).map { [$0] } ?? []
        for path in declared {
            let folder = plugin.appendingPathComponent(path, isDirectory: true).standardizedFileURL
            if hasSkillFile(folder) {
                folders.append(folder)
            } else {
                folders += skillDirectories(in: folder)
            }
        }
        var seen: Set<String> = []
        return folders.filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    private static func pluginName(at folder: URL) -> String? {
        (readJSON(folder.appendingPathComponent(".claude-plugin/plugin.json"))?["name"] as? String)
            .flatMap { $0.isEmpty ? nil : $0 }
    }

    private static func load(_ folder: URL, plugin: String?) -> AgentSkill? {
        let file = folder.appendingPathComponent("SKILL.md")
        guard let content = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        return AgentSkill.parse(markdown: content, fallbackName: folder.lastPathComponent,
                                fileURL: file.standardizedFileURL, source: .claude,
                                provider: .claude, plugin: plugin)
    }

    /// Direct subfolders of `folder` that contain a `SKILL.md`, sorted by name.
    private static func skillDirectories(in folder: URL) -> [URL] {
        let children = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        )) ?? []
        return children
            .filter(hasSkillFile)
            .sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
            .map(\.standardizedFileURL)
    }

    private static func hasSkillFile(_ folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent("SKILL.md").path)
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    private static func readJSON(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}
