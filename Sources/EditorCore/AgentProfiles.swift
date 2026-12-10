import Foundation

/// A named set of agent accounts (Settings › Agents › Profiles, `agent.profiles`). Each CLI keeps
/// its sign-in, settings and history in one config folder, so a profile is just a different folder
/// per agent, chosen by the window's main folder. Empty folders leave that agent on its default
/// account. Profiles live only in global settings, so a repository can't pick an account.
public struct AgentProfile: Equatable, Hashable, Sendable, Identifiable {
    public var id: String { name }
    public var name: String
    /// Folders whose windows use this profile (matched against the window's main folder).
    public var folders: [String]
    /// `CLAUDE_CONFIG_DIR` for Claude Code.
    public var claudeConfigDir: String
    /// `CODEX_HOME` for Codex.
    public var codexHome: String
    /// `agy --gemini-dir` for Antigravity.
    public var antigravityDir: String
    /// Extra environment variables for every agent run under this profile.
    public var environment: [String: String]

    public init(name: String, folders: [String] = [], claudeConfigDir: String = "", codexHome: String = "",
                antigravityDir: String = "", environment: [String: String] = [:]) {
        self.name = name
        self.folders = folders
        self.claudeConfigDir = claudeConfigDir
        self.codexHome = codexHome
        self.antigravityDir = antigravityDir
        self.environment = environment
    }

    /// Suggested config folders for a profile named `name` (`~/.claude-<slug>` and so on), numbered
    /// (`-2`, `-3`…) past any folder in `used` (other profiles' folders) or already on disk, so two
    /// profiles never share an account by accident.
    public static func suggested(name: String, avoiding used: Set<String> = []) -> AgentProfile {
        let base = slug(name)
        let usedPaths = Set(used.map(expand))
        var number = 1
        while true {
            let suffix = number == 1 ? base : "\(base)-\(number)"
            let profile = AgentProfile(name: name, claudeConfigDir: "~/.claude-\(suffix)", codexHome: "~/.codex-\(suffix)",
                                       antigravityDir: "~/.gemini-\(suffix)")
            let paths = AgentProvider.allCases.compactMap(profile.configFolder(for:))
            if !paths.contains(where: { usedPaths.contains($0) || FileManager.default.fileExists(atPath: $0) }) {
                return profile
            }
            number += 1
        }
    }

    /// Every config folder these profiles set, for `suggested(name:avoiding:)`.
    public static func configFolders(of profiles: [AgentProfile]) -> Set<String> {
        Set(profiles.flatMap { profile in AgentProvider.allCases.compactMap(profile.configFolder(for:)) })
    }

    /// This profile renamed. A config folder that is still a suggestion for the old name and doesn't
    /// exist yet (nothing has signed in there) follows the new name; any other folder stays, so
    /// renaming never moves an account.
    public func renamed(to newName: String, avoiding used: Set<String>) -> AgentProfile {
        var result = self
        result.name = newName
        let next = Self.suggested(name: newName, avoiding: used)
        func follows(_ path: String, _ prefix: String) -> Bool {
            let stem = "~/.\(prefix)-" + Self.slug(name)
            let isSuggestion = path == stem || (path.hasPrefix(stem + "-") && Int(path.dropFirst(stem.count + 1)) != nil)
            return isSuggestion && !FileManager.default.fileExists(atPath: Self.expand(path))
        }
        if follows(claudeConfigDir, "claude") { result.claudeConfigDir = next.claudeConfigDir }
        if follows(codexHome, "codex") { result.codexHome = next.codexHome }
        if follows(antigravityDir, "gemini") { result.antigravityDir = next.antigravityDir }
        return result
    }

    static func slug(_ name: String) -> String {
        let slug = name.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
            .split(separator: "-").joined(separator: "-")
        return slug.isEmpty ? "profile" : slug
    }

    /// The configured config folder for `provider`, `~` expanded, or nil when left empty.
    public func configFolder(for provider: AgentProvider) -> String? {
        let raw = switch provider {
        case .claude: claudeConfigDir
        case .codex: codexHome
        case .antigravity: antigravityDir
        }
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : Self.expand(trimmed)
    }

    /// Environment variables to add to the login-shell environment when launching `provider`.
    public func environment(for provider: AgentProvider) -> [String: String] {
        var env = environment
        if let folder = configFolder(for: provider) {
            switch provider {
            case .claude: env["CLAUDE_CONFIG_DIR"] = folder
            case .codex: env["CODEX_HOME"] = folder
            case .antigravity: break
            }
        }
        return env
    }

    /// Launch arguments for `provider` (Antigravity has no environment variable for its folder).
    public func arguments(for provider: AgentProvider) -> [String] {
        guard provider == .antigravity, let folder = configFolder(for: provider) else { return [] }
        return ["--gemini-dir", folder]
    }

    static func expand(_ path: String) -> String {
        guard path == "~" || path.hasPrefix("~/") else { return path }
        return FileManager.default.homeDirectoryForCurrentUser.path + path.dropFirst()
    }

    // MARK: Settings value

    /// The global settings key (an object list; never read from workspace settings).
    public static let settingKey = "agent.profiles"

    public init?(_ value: SettingValue) {
        guard let object = value.objectValue,
              let name = object["name"]?.stringValue?.trimmingCharacters(in: .whitespaces), !name.isEmpty
        else { return nil }
        var environment: [String: String] = [:]
        for (key, value) in object["environment"]?.objectValue ?? [:] {
            if let string = value.stringValue, !key.isEmpty { environment[key] = string }
        }
        self.init(name: name,
                  folders: object["folders"]?.stringArrayValue ?? [],
                  claudeConfigDir: object["claudeConfigDir"]?.stringValue ?? "",
                  codexHome: object["codexHome"]?.stringValue ?? "",
                  antigravityDir: object["antigravityDir"]?.stringValue ?? "",
                  environment: environment)
    }

    public var settingValue: SettingValue {
        var object: [String: SettingValue] = ["name": .string(name), "folders": .array(folders.map { .string($0) })]
        if !claudeConfigDir.isEmpty { object["claudeConfigDir"] = .string(claudeConfigDir) }
        if !codexHome.isEmpty { object["codexHome"] = .string(codexHome) }
        if !antigravityDir.isEmpty { object["antigravityDir"] = .string(antigravityDir) }
        if !environment.isEmpty { object["environment"] = .object(environment.mapValues { .string($0) }) }
        return .object(object)
    }

    public static func list(_ value: SettingValue?) -> [AgentProfile] {
        guard case .array(let items)? = value else { return [] }
        return items.compactMap(AgentProfile.init)
    }

    public static func settingValue(_ profiles: [AgentProfile]) -> SettingValue {
        .array(profiles.map(\.settingValue))
    }

    /// The profile for a window whose main folder is `folder`: the one listing the longest folder
    /// that contains it (the most specific rule wins), or nil for the CLIs' default accounts.
    public static func profile(for folder: URL?, in profiles: [AgentProfile]) -> AgentProfile? {
        guard let folder else { return nil }
        let path = folder.standardizedFileURL.resolvingSymlinksInPath().path
        var best: (profile: AgentProfile, length: Int)?
        for profile in profiles {
            for raw in profile.folders {
                let trimmed = raw.trimmingCharacters(in: .whitespaces)
                guard !trimmed.isEmpty else { continue }
                var rule = URL(filePath: expand(trimmed)).standardizedFileURL.resolvingSymlinksInPath().path
                while rule.count > 1, rule.hasSuffix("/") { rule.removeLast() }
                let matches = path == rule || path.hasPrefix(rule == "/" ? "/" : rule + "/")
                if matches, rule.count > (best?.length ?? -1) { best = (profile, rule.count) }
            }
        }
        return best?.profile
    }
}
