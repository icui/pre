import Foundation

/// A reusable instruction set loaded from a `SKILL.md` file (bundled in Pre, global, `.agents/skills`, or `.pre/skills`).
public struct AgentSkill: Identifiable, Hashable, Sendable {
    public enum Source: String, Codable, Hashable, Sendable {
        case bundled
        case global
        case agents
        case pre

        public var displayName: String {
            switch self {
            case .bundled: "Bundled"
            case .global: "Global"
            case .agents: ".agents"
            case .pre: ".pre"
            }
        }
    }

    public var name: String
    public var description: String
    public var body: String
    /// Path to `SKILL.md` on disk, if backed by a file.
    public var fileURL: URL?
    public var source: Source

    public var id: String { name.lowercased() }

    public init(name: String, description: String = "", body: String, fileURL: URL? = nil, source: Source = .bundled) {
        self.name = name
        self.description = description
        self.body = body
        self.fileURL = fileURL
        self.source = source
    }

    /// Parses a `SKILL.md` file with optional YAML frontmatter (`---` ... `---`).
    public static func parse(markdown: String, fallbackName: String, fileURL: URL? = nil, source: Source = .bundled) -> AgentSkill? {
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
        return AgentSkill(name: name, description: description, body: body, fileURL: fileURL, source: source)
    }

    private static func unquote(_ value: String) -> String {
        guard value.count >= 2 else { return value }
        if (value.hasPrefix("\"") && value.hasSuffix("\"")) || (value.hasPrefix("'") && value.hasSuffix("'")) {
            return String(value.dropFirst().dropLast())
        }
        return value
    }
}

/// Skills available to a workspace window: bundled skills and optional global/workspace skill folders.
public struct SkillCatalog: Equatable, Sendable {
    public struct OnDeviceSelection: Equatable, Sendable {
        public var pinned: [AgentSkill]
        public var relevant: [AgentSkill]

        public init(pinned: [AgentSkill] = [], relevant: [AgentSkill] = []) {
            self.pinned = pinned
            self.relevant = relevant
        }
    }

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

    /// Global user skills folder (`~/Library/Application Support/Pre/skills`).
    public static func defaultGlobalFolder() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Pre/skills", isDirectory: true)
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

    public func skill(named name: String) -> AgentSkill? {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return nil }
        return skills.first { $0.id == key }
    }

    /// Resolves pinned skill names in order, deduplicated.
    public func pinned(named names: [String]) -> [AgentSkill] {
        guard !names.isEmpty else { return [] }
        var seen: Set<String> = []
        var result: [AgentSkill] = []
        for name in names {
            if let skill = skill(named: name), seen.insert(skill.id).inserted {
                result.append(skill)
            }
        }
        return result
    }

    /// Selects skills for the on-device model within `tokenBudget`: pinned skills first (truncated
    /// only if a single pinned skill exceeds remaining budget), then relevant unpinned skills scored
    /// against `message` like `HelpContextSelector`.
    public func selectForOnDevice(message: String, pinned pinnedSkills: [AgentSkill], tokenBudget: Int) -> OnDeviceSelection {
        var remaining = max(0, tokenBudget)
        var includedPinned: [AgentSkill] = []
        var seen: Set<String> = []

        for skill in pinnedSkills {
            guard seen.insert(skill.id).inserted else { continue }
            let body = skill.body.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { continue }
            let cost = ChatPromptBuilder.estimatedTokens(body)
            if cost <= remaining {
                includedPinned.append(skill)
                remaining -= cost
            } else if remaining >= 40 {
                let charLimit = max(60, (remaining - 8) * 3)
                var truncated = skill
                truncated.body = String(body.prefix(charLimit)) + "\n…"
                includedPinned.append(truncated)
                remaining = 0
                break
            } else {
                break
            }
        }

        guard remaining >= 40 else {
            return OnDeviceSelection(pinned: includedPinned, relevant: [])
        }

        let messageWords = HelpContextSelector.words(message)
        guard !messageWords.isEmpty else {
            return OnDeviceSelection(pinned: includedPinned, relevant: [])
        }

        var scored: [(score: Int, skill: AgentSkill)] = []
        for skill in skills where !seen.contains(skill.id) {
            let nameWords = HelpContextSelector.words(skill.name)
            let descWords = HelpContextSelector.words(skill.description)
            let nameHits = messageWords.intersection(nameWords)
            let descHits = messageWords.intersection(descWords).subtracting(nameHits)
            guard !nameHits.isEmpty || !descHits.isEmpty else { continue }
            let bodyHits = messageWords.intersection(HelpContextSelector.words(skill.body))
                .subtracting(nameHits).subtracting(descHits)
            let score = nameHits.count * 4 + descHits.count * 2 + bodyHits.count
            guard score >= 4 else { continue }
            scored.append((score, skill))
        }

        scored.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.skill.name.localizedCaseInsensitiveCompare($1.skill.name) == .orderedAscending
        }

        var selectedRelevant: [AgentSkill] = []
        for candidate in scored {
            let formatted = Self.formattedRelevantSkill(candidate.skill)
            let cost = ChatPromptBuilder.estimatedTokens(formatted)
            guard cost <= remaining else { continue }
            selectedRelevant.append(candidate.skill)
            remaining -= cost
        }
        return OnDeviceSelection(pinned: includedPinned, relevant: selectedRelevant)
    }

    static func formattedRelevantSkill(_ skill: AgentSkill) -> String {
        "Skill (\(skill.name)):\n\(skill.body)"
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
