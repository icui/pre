import Foundation

/// Where an agent CLI executes and owns its credentials.
public enum AgentAccountTarget: Codable, Hashable, Sendable {
    /// Local Mac (`agent.profiles` matched by most specific main folder).
    case local
    /// Remote execution host (`ExecutionHostProfile.id`), using a trusted host profile.
    case host(UUID)
}

/// Immutable execution account identity bound to a chat session, run, approval, or usage snapshot.
/// Local runs bind to `.local` + matched local profile name; remote runs bind to `.host(id)` +
/// trusted host profile name. `profileName == nil` selects the executing machine's default account.
public struct AgentAccountBinding: Codable, Hashable, Sendable {
    public let target: AgentAccountTarget
    public let profileName: String?
    /// The profile's config folder for the provider, as the executing machine has it (nil for the
    /// CLI's default folder). Included in identity so editing a profile's folder without renaming it still resets
    /// session IDs, session approval grants, and usage isolation.
    public let configFolder: String?

    public init(target: AgentAccountTarget, profileName: String? = nil, configFolder: String? = nil) {
        self.target = target
        let trimmed = profileName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.profileName = (trimmed?.isEmpty == false) ? trimmed : nil
        let trimmedFolder = configFolder?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.configFolder = (trimmedFolder?.isEmpty == false) ? trimmedFolder : nil
    }

    public static func local(profile: String? = nil, configFolder: String? = nil) -> AgentAccountBinding {
        AgentAccountBinding(target: .local, profileName: profile, configFolder: configFolder)
    }

    public static func host(_ hostID: UUID, profile: String? = nil, configFolder: String? = nil) -> AgentAccountBinding {
        AgentAccountBinding(target: .host(hostID), profileName: profile, configFolder: configFolder)
    }

    /// Whether both bindings use the same sign-in, so a chat can keep its session. A local profile's
    /// name is only a label: renaming it, or matching one with no folder for this provider, changes
    /// nothing. On a host the name selects the account.
    public func isSameAccount(as other: AgentAccountBinding) -> Bool {
        target == other.target && configFolder == other.configFolder
            && (target == .local || profileName == other.profileName)
    }

    public var displayName: String {
        profileName ?? "Default"
    }

    public var isRemote: Bool {
        if case .host = target { return true }
        return false
    }

    /// Stable isolation key for 5-hour/weekly usage snapshots: separates providers, hosts, profiles,
    /// and underlying config folders.
    public func usageKey(providerRawValue: String) -> String {
        let scope: String = switch target {
        case .local: "local"
        case .host(let id): "host:\(id.uuidString.lowercased())"
        }
        var key = if let profileName {
            "\(providerRawValue)@\(scope):\(profileName)"
        } else {
            "\(providerRawValue)@\(scope)"
        }
        if let configFolder {
            key += "[\(configFolder)]"
        }
        return key
    }
}

/// A trusted named CLI profile stored on an execution host (`~/.pre/agent-profiles.json`).
/// Holds only config folder paths and optional non-credential environment variables on the host;
/// provider credentials stay inside those folders on the executing machine and never cross the wire.
/// Unlike local Mac profiles, host profiles have no folder rules: remote runs bind by source project
/// and host, independent of temporary worktree directory names.
public struct HostAgentProfile: Codable, Hashable, Sendable, Identifiable {
    public var id: String { name }
    public var name: String
    /// `CLAUDE_CONFIG_DIR` on the host.
    public var claudeConfigDir: String
    /// `CODEX_HOME` on the host.
    public var codexHome: String
    /// `agy --gemini-dir` on the host.
    public var antigravityDir: String
    /// Optional extra environment variables applied on the host.
    public var environment: [String: String]

    public init(name: String, claudeConfigDir: String = "", codexHome: String = "",
                antigravityDir: String = "", environment: [String: String] = [:]) {
        self.name = name
        self.claudeConfigDir = claudeConfigDir
        self.codexHome = codexHome
        self.antigravityDir = antigravityDir
        self.environment = environment
    }

    private enum CodingKeys: String, CodingKey {
        case name, claudeConfigDir, codexHome, antigravityDir, environment
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        claudeConfigDir = try container.decodeIfPresent(String.self, forKey: .claudeConfigDir) ?? ""
        codexHome = try container.decodeIfPresent(String.self, forKey: .codexHome) ?? ""
        antigravityDir = try container.decodeIfPresent(String.self, forKey: .antigravityDir) ?? ""
        environment = try container.decodeIfPresent([String: String].self, forKey: .environment) ?? [:]
    }

    /// Suggested config folders for a host profile named `name`, numbered past any path in `used`.
    public static func suggested(name: String, avoiding used: Set<String> = []) -> HostAgentProfile {
        let base = slug(name)
        var number = 1
        while true {
            let suffix = number == 1 ? base : "\(base)-\(number)"
            let profile = HostAgentProfile(
                name: name,
                claudeConfigDir: "~/.claude-\(suffix)",
                codexHome: "~/.codex-\(suffix)",
                antigravityDir: "~/.gemini-\(suffix)"
            )
            let paths = [profile.claudeConfigDir, profile.codexHome, profile.antigravityDir]
            if !paths.contains(where: { used.contains($0) }) {
                return profile
            }
            number += 1
        }
    }

    public static func rawConfigFolders(of profiles: [HostAgentProfile]) -> Set<String> {
        Set(profiles.flatMap { [$0.claudeConfigDir, $0.codexHome, $0.antigravityDir] }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty })
    }

    static func slug(_ name: String) -> String {
        let slug = name.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
            .split(separator: "-").joined(separator: "-")
        return slug.isEmpty ? "profile" : slug
    }

    /// Expands leading `~` against the executing host's `home` directory (never the client's home).
    public static func expand(_ path: String, home: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed == "~" || trimmed.hasPrefix("~/") else { return trimmed }
        let base = home.hasSuffix("/") && home.count > 1 ? String(home.dropLast()) : home
        return base + trimmed.dropFirst()
    }

    /// The provider's config folder as written, or nil for the CLI's default. A chat's account
    /// includes it, so moving a profile to another folder isn't taken for the same sign-in.
    public func rawConfigFolder(for providerRawValue: String) -> String? {
        let raw = switch providerRawValue {
        case "claude": claudeConfigDir
        case "codex": codexHome
        case "antigravity": antigravityDir
        default: ""
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Resolved config folder on the executing host for `providerRawValue` (`"claude"`, `"codex"`, `"antigravity"`).
    public func configFolder(for providerRawValue: String, home: String) -> String? {
        rawConfigFolder(for: providerRawValue).map { Self.expand($0, home: home) }
    }

    /// Environment additions on the executing host for `providerRawValue`.
    public func environment(for providerRawValue: String, home: String) -> [String: String] {
        var env = environment
        if let folder = configFolder(for: providerRawValue, home: home) {
            switch providerRawValue {
            case "claude": env["CLAUDE_CONFIG_DIR"] = folder
            case "codex": env["CODEX_HOME"] = folder
            default: break
            }
        }
        return env
    }

    /// Extra CLI arguments on the executing host for `providerRawValue`.
    public func arguments(for providerRawValue: String, home: String) -> [String] {
        guard providerRawValue == "antigravity", let folder = configFolder(for: providerRawValue, home: home) else {
            return []
        }
        return ["--gemini-dir", folder]
    }

    /// Returns a normalized copy or throws `ExecutionError.invalidPath` when unsafe.
    public func validated() throws -> HostAgentProfile {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty,
              !trimmedName.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw ExecutionError.invalidPath("Invalid host profile name")
        }
        let claude = claudeConfigDir.trimmingCharacters(in: .whitespacesAndNewlines)
        let codex = codexHome.trimmingCharacters(in: .whitespacesAndNewlines)
        let agy = antigravityDir.trimmingCharacters(in: .whitespacesAndNewlines)
        for path in [claude, codex, agy] where path.utf8.contains(0) {
            throw ExecutionError.invalidPath("Invalid config folder path")
        }
        var cleanEnv: [String: String] = [:]
        for (key, value) in environment {
            guard !key.isEmpty, !key.utf8.contains(0), !key.contains("="), !value.utf8.contains(0) else {
                throw ExecutionError.invalidPath("Invalid profile environment entry")
            }
            cleanEnv[key] = value
        }
        return HostAgentProfile(name: trimmedName, claudeConfigDir: claude, codexHome: codex,
                                antigravityDir: agy, environment: cleanEnv)
    }
}
