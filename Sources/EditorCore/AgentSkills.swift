import Foundation

/// A reusable instruction set loaded from a `SKILL.md` file: Pre's own skills (bundled, global,
/// `.agents/skills`, `.pre/skills`), which work with every provider, or a skill a CLI installed
/// itself (its personal skills and enabled plugins), which only that provider can load.
public struct AgentSkill: Identifiable, Hashable, Sendable {
    public enum Source: String, Codable, Hashable, Sendable {
        case bundled
        case global
        case agents
        case pre
        /// Installed for Claude Code (`~/.claude/skills`, `.claude/skills`, or an enabled plugin).
        case claude
        /// Reported by Codex `skills/list` (its own skills and enabled plugins).
        case codex

        public var displayName: String {
            switch self {
            case .bundled: "Bundled"
            case .global: "Global"
            case .agents: ".agents"
            case .pre: ".pre"
            case .claude: "Claude Code"
            case .codex: "Codex"
            }
        }
    }

    public var name: String
    public var description: String
    public var body: String
    /// Path to `SKILL.md` on disk, if backed by a file.
    public var fileURL: URL?
    public var source: Source
    /// The only provider that can load this skill; nil for Pre's skills, which work with every provider.
    public var provider: ChatProvider?
    /// The CLI plugin that installed this skill, if any.
    public var plugin: String?

    /// Lookup key for pinned names (case-insensitive name).
    public var key: String { name.lowercased() }
    public var id: String { provider.map { "\($0.rawValue)/\(key)" } ?? key }

    public init(name: String, description: String = "", body: String, fileURL: URL? = nil, source: Source = .bundled,
                provider: ChatProvider? = nil, plugin: String? = nil) {
        self.name = name
        self.description = description
        self.body = body
        self.fileURL = fileURL
        self.source = source
        self.provider = provider
        self.plugin = plugin
    }

    /// Skills matching `query` typed in a picker. Names that start with the query (or whose
    /// `plugin:` suffix or a hyphenated word does) come first, then names containing it.
    /// Descriptions are searched only when no name matches, so a few letters narrow the list
    /// instead of matching nearly every long description.
    public static func matching(_ query: String, in skills: [AgentSkill]) -> [AgentSkill] {
        let query = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return skills }
        func wordPrefix(_ name: String) -> Bool {
            name.split(whereSeparator: { ":-_ ".contains($0) }).contains { $0.hasPrefix(query) }
        }
        let prefixed = skills.filter { $0.key.hasPrefix(query) || wordPrefix($0.key) }
        let containing = skills.filter { !prefixed.contains($0) && $0.key.contains(query) }
        let byName = prefixed + containing
        guard byName.isEmpty else { return byName }
        return skills.filter { $0.description.localizedCaseInsensitiveContains(query) }
    }

    /// Whether a chat with `provider` can use this skill.
    public func isAvailable(for provider: ChatProvider) -> Bool {
        self.provider == nil || self.provider == provider
    }

    /// Parses a `SKILL.md` file with optional YAML frontmatter (`---` ... `---`).
    public static func parse(markdown: String, fallbackName: String, fileURL: URL? = nil, source: Source = .bundled,
                             provider: ChatProvider? = nil, plugin: String? = nil) -> AgentSkill? {
        let normalized = markdown.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        var name = fallbackName.trimmingCharacters(in: .whitespacesAndNewlines)
        var description = ""
        var bodyLines = lines

        if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
           let endIndex = lines.dropFirst().firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) {
            for line in lines[1..<endIndex] {
                guard let colon = line.firstIndex(of: ":") else { continue }
                let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = unquote(String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces))
                switch key {
                case "name":
                    if !value.isEmpty { name = value }
                case "description":
                    if !value.isEmpty { description = value }
                default:
                    break
                }
            }
            bodyLines = Array(lines[(endIndex + 1)...])
        }

        let body = bodyLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !body.isEmpty else { return nil }
        return AgentSkill(name: name, description: description, body: body, fileURL: fileURL, source: source,
                          provider: provider, plugin: plugin)
    }

    private static func unquote(_ value: String) -> String {
        guard value.count >= 2 else { return value }
        if (value.hasPrefix("\"") && value.hasSuffix("\"")) || (value.hasPrefix("'") && value.hasSuffix("'")) {
            return String(value.dropFirst().dropLast())
        }
        return value
    }
}

/// Skills available to a workspace window: Pre's skills (bundled, global, workspace folders) for
/// every provider, plus each CLI's own installed skills, offered only in that provider's chats.
public struct SkillCatalog: Equatable, Sendable {
    public private(set) var skills: [AgentSkill]
    /// Host-provided skill root folders that CLIs wouldn't discover on their own (bundled, global,
    /// `.pre/skills/`), used for Codex `skills/extraRoots/set`.
    public private(set) var hostRootFolders: [URL]
    /// Subset of `hostRootFolders` containing `.claude-plugin/plugin.json`, passed to Claude via
    /// `--plugin-dir`.
    public private(set) var claudePluginFolders: [URL]

    public init(skills: [AgentSkill] = [], hostRootFolders: [URL] = [], claudePluginFolders: [URL]? = nil) {
        self.skills = skills
        self.hostRootFolders = hostRootFolders
        self.claudePluginFolders = claudePluginFolders ?? hostRootFolders.filter(Self.isClaudePluginFolder)
    }

    /// The bundled `Skills` folder (`Contents/Resources/Skills` in the app bundle, or `docs/skills`
    /// in a source checkout for `scripts/test.sh`).
    public static func bundledFolder() -> URL? {
        if let resource = Bundle.main.resourceURL?.appendingPathComponent("Skills", isDirectory: true),
           isDirectory(resource) {
            return resource
        }
        let repoFallback = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // Sources/EditorCore
            .deletingLastPathComponent() // Sources
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("docs/skills", isDirectory: true)
        return isDirectory(repoFallback) ? repoFallback : nil
    }

    /// Global user skills folder (`~/Library/Application Support/Pre/skills`; see `AppSupport`).
    public static func defaultGlobalFolder() -> URL? {
        AppSupport.folder().appending(path: "skills", directoryHint: .isDirectory)
    }

    /// Skills bundled with Pre.
    public static let bundled: SkillCatalog = load(bundledFolder: bundledFolder())

    /// Loads skills from bundled, global, `.agents/skills`, and `.pre/skills` in increasing
    /// priority order. Higher-priority sources override lower-priority skills with the same name
    /// (case-insensitive), so personal `.pre/skills` overrides shared `.agents/skills`.
    public static func load(
        bundledFolder: URL? = bundledFolder(),
        globalFolder: URL? = nil,
        workspaceFolder: URL? = nil
    ) -> SkillCatalog {
        var byID: [String: AgentSkill] = [:]
        var order: [String] = []
        var hostRoots: [URL] = []

        func insert(_ skill: AgentSkill) {
            let key = skill.id
            if byID[key] == nil { order.append(key) }
            byID[key] = skill
        }

        func loadFolder(_ folder: URL?, source: AgentSkill.Source, isHostRoot: Bool) {
            guard let folder, isDirectory(folder) else { return }
            let standardized = folder.standardizedFileURL
            if isHostRoot, !hostRoots.contains(standardized) {
                hostRoots.append(standardized)
            }
            for skill in scanSkills(in: standardized, source: source) {
                insert(skill)
            }
        }

        loadFolder(bundledFolder, source: .bundled, isHostRoot: true)
        loadFolder(globalFolder, source: .global, isHostRoot: true)
        if let workspaceFolder {
            // CLIs already discover `<workspace>/.agents/skills/` natively, so don't add it to hostRoots.
            loadFolder(workspaceFolder.appendingPathComponent(".agents/skills", isDirectory: true),
                       source: .agents, isHostRoot: false)
            // Personal workspace skills in `.pre/skills/` take highest priority over shared `.agents/skills/`.
            loadFolder(workspaceFolder.appendingPathComponent(".pre/skills", isDirectory: true),
                       source: .pre, isHostRoot: true)
        }

        let resolved = order.compactMap { byID[$0] }
        return SkillCatalog(skills: resolved, hostRootFolders: hostRoots)
    }

    /// Replaces `provider`'s own skills. Ones that duplicate a Pre skill (same name or file, such
    /// as Codex reporting Pre's extra roots back) are dropped, because Pre's skill already covers them.
    public mutating func setNativeSkills(_ native: [AgentSkill], for provider: ChatProvider) {
        var kept = skills.filter { $0.provider != provider }
        let shared = kept.filter { $0.provider == nil }
        let sharedKeys = Set(shared.map(\.key))
        let sharedFiles = Set(shared.compactMap { $0.fileURL?.standardizedFileURL.path })
        var seen: Set<String> = []
        for var skill in native {
            skill.provider = provider
            guard !sharedKeys.contains(skill.key),
                  !(skill.fileURL.map { sharedFiles.contains($0.standardizedFileURL.path) } ?? false),
                  seen.insert(skill.key).inserted else { continue }
            kept.append(skill)
        }
        skills = kept
    }

    /// The skills a chat with `provider` can use: Pre's skills, then that provider's own.
    public func skills(for provider: ChatProvider) -> [AgentSkill] {
        skills.filter { $0.isAvailable(for: provider) }
    }

    /// The skill named `name` (case-insensitive), preferring Pre's skills, then `provider`'s own,
    /// then another CLI's (check `isAvailable(for:)` before sending it).
    public func skill(named name: String, for provider: ChatProvider? = nil) -> AgentSkill? {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return nil }
        let matches = skills.filter { $0.key == key }
        return matches.first { $0.provider == nil }
            ?? matches.first { $0.provider == provider }
            ?? matches.first
    }

    /// Resolves pinned skill names in order, deduplicated. With `provider`, names that only
    /// another CLI can load are left out.
    public func pinned(named names: [String], for provider: ChatProvider? = nil) -> [AgentSkill] {
        guard !names.isEmpty else { return [] }
        var seen: Set<String> = []
        var result: [AgentSkill] = []
        for name in names {
            if let skill = skill(named: name, for: provider),
               provider.map(skill.isAvailable(for:)) ?? true,
               seen.insert(skill.key).inserted {
                result.append(skill)
            }
        }
        return result
    }

    static func isClaudePluginFolder(_ folder: URL) -> Bool {
        let manifest = folder.appendingPathComponent(".claude-plugin/plugin.json")
        return FileManager.default.fileExists(atPath: manifest.path)
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    private static func scanSkills(in folder: URL, source: AgentSkill.Source) -> [AgentSkill] {
        let children = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        )) ?? []
        return children
            .sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
            .compactMap { child in
                let skillFile = child.appendingPathComponent("SKILL.md")
                guard let content = try? String(contentsOf: skillFile, encoding: .utf8) else { return nil }
                return AgentSkill.parse(markdown: content, fallbackName: child.lastPathComponent,
                                        fileURL: skillFile.standardizedFileURL, source: source)
            }
    }
}
