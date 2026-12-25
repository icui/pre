import Foundation
import PreCore

/// Profiles as `agent.profiles` settings, and the folder rule that picks one.
public extension AgentProfile {
    /// The global settings key (an object list; never read from workspace settings).
    static let settingKey = "agent.profiles"

    init?(_ value: SettingValue) {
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

    var settingValue: SettingValue {
        var object: [String: SettingValue] = ["name": .string(name), "folders": .array(folders.map { .string($0) })]
        if !claudeConfigDir.isEmpty { object["claudeConfigDir"] = .string(claudeConfigDir) }
        if !codexHome.isEmpty { object["codexHome"] = .string(codexHome) }
        if !antigravityDir.isEmpty { object["antigravityDir"] = .string(antigravityDir) }
        if !environment.isEmpty { object["environment"] = .object(environment.mapValues { .string($0) }) }
        return .object(object)
    }

    static func list(_ value: SettingValue?) -> [AgentProfile] {
        guard case .array(let items)? = value else { return [] }
        return items.compactMap(AgentProfile.init)
    }

    static func settingValue(_ profiles: [AgentProfile]) -> SettingValue {
        .array(profiles.map(\.settingValue))
    }

    /// The profile for a window whose main folder is `folder`: the one listing the longest folder
    /// that contains it (the most specific rule wins), or nil for the CLIs' default accounts.
    static func profile(for folder: URL?, in profiles: [AgentProfile]) -> AgentProfile? {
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

/// Device-local bindings from `(source project, execution host)` to a trusted host profile name.
/// Stored only in Application Support (`AgentProfileBindings.json`), never inside a repository's
/// `.pre/` folder, so a repository cannot override the execution account. Selection uses the
/// canonical source project path, independent of temporary worktree directory names.
public struct HostAgentProfileBindings: Codable, Equatable, Sendable {
    /// Keyed by source project (`HostProjectIDs.key`) → `[hostID.uuidString.lowercased(): profileName]`.
    public private(set) var projectHostProfiles: [String: [String: String]] = [:]

    public init() {}

    public static func defaultURL() -> URL {
        AppSupport.folder().appending(path: "AgentProfileBindings.json", directoryHint: .notDirectory)
    }

    public static func load(from url: URL = defaultURL()) -> HostAgentProfileBindings {
        guard let data = try? Data(contentsOf: url),
              let store = try? JSONDecoder().decode(HostAgentProfileBindings.self, from: data) else {
            return HostAgentProfileBindings()
        }
        return store
    }

    public func save(to url: URL = defaultURL()) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    /// Chosen host profile name for `sourceProject` on `hostID`, or nil for the host's default account.
    public func profileName(for sourceProject: URL?, hostID: UUID) -> String? {
        guard let sourceProject else { return nil }
        let projectKey = HostProjectIDs.key(for: sourceProject)
        let hostKey = hostID.uuidString.lowercased()
        let raw = projectHostProfiles[projectKey]?[hostKey]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (raw?.isEmpty == false) ? raw : nil
    }

    /// Binds `sourceProject` on `hostID` to `profileName` (or clears the binding for host default when nil/empty).
    public mutating func setProfileName(_ profileName: String?, for sourceProject: URL, hostID: UUID) {
        let projectKey = HostProjectIDs.key(for: sourceProject)
        let hostKey = hostID.uuidString.lowercased()
        let trimmed = profileName?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmed, !trimmed.isEmpty {
            projectHostProfiles[projectKey, default: [:]][hostKey] = trimmed
        } else {
            projectHostProfiles[projectKey]?.removeValue(forKey: hostKey)
            if projectHostProfiles[projectKey]?.isEmpty == true {
                projectHostProfiles.removeValue(forKey: projectKey)
            }
        }
    }

    /// Updates any project binding on `hostID` that referenced `oldName` to point to `newName`.
    public mutating func renameProfile(from oldName: String, to newName: String, hostID: UUID) {
        let hostKey = hostID.uuidString.lowercased()
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, oldName != trimmed else { return }
        for projectKey in Array(projectHostProfiles.keys) where projectHostProfiles[projectKey]?[hostKey] == oldName {
            projectHostProfiles[projectKey]?[hostKey] = trimmed
        }
    }

    /// Removes all bindings for a deleted execution host.
    public mutating func removeHost(_ hostID: UUID) {
        let hostKey = hostID.uuidString.lowercased()
        for projectKey in Array(projectHostProfiles.keys) {
            projectHostProfiles[projectKey]?.removeValue(forKey: hostKey)
            if projectHostProfiles[projectKey]?.isEmpty == true {
                projectHostProfiles.removeValue(forKey: projectKey)
            }
        }
    }
}

/// The resolved execution account for a project on a local or remote execution destination.
public struct ResolvedAgentAccount: Equatable, Sendable {
    public let binding: AgentAccountBinding
    /// Matched local Mac profile (non-nil only for `.local` with a folder match).
    public let localProfile: AgentProfile?
    /// Matched trusted host profile (non-nil only for `.host` when known and matched).
    public let hostProfile: HostAgentProfile?
    /// True when the project is bound to a named host profile that is no longer in the host's
    /// trusted profile list (refuse to silently fall back to another account).
    public let isMissingHostProfile: Bool

    public init(binding: AgentAccountBinding, localProfile: AgentProfile? = nil,
                hostProfile: HostAgentProfile? = nil, isMissingHostProfile: Bool = false) {
        self.binding = binding
        self.localProfile = localProfile
        self.hostProfile = hostProfile
        self.isMissingHostProfile = isMissingHostProfile
    }
}

/// Pure resolver binding local Mac runs by most specific main folder and remote host runs by
/// `(sourceProject, hostID)` against trusted device/host configuration only.
public enum AgentAccountResolver {
    public static func resolve(
        destination: TaskHost,
        sourceProject: URL?,
        provider: AgentProvider? = nil,
        localProfiles: [AgentProfile],
        hostBindings: HostAgentProfileBindings,
        trustedHostProfiles: [UUID: [HostAgentProfile]] = [:]
    ) -> ResolvedAgentAccount {
        switch destination {
        case .thisMac:
            let matched = AgentProfile.profile(for: sourceProject, in: localProfiles)
            let folder = provider.flatMap { matched?.configFolder(for: $0) }
            return ResolvedAgentAccount(binding: .local(profile: matched?.name, configFolder: folder), localProfile: matched)
        case .remote(let hostID, _):
            let chosenName = hostBindings.profileName(for: sourceProject, hostID: hostID)
            guard let chosenName else {
                return ResolvedAgentAccount(binding: .host(hostID, profile: nil))
            }
            if let known = trustedHostProfiles[hostID] {
                if let matched = known.first(where: { $0.name == chosenName }) {
                    return ResolvedAgentAccount(binding: .host(hostID, profile: matched.name,
                                                                       configFolder: provider.flatMap { matched.rawConfigFolder(for: $0.rawValue) }), hostProfile: matched)
                }
                return ResolvedAgentAccount(binding: .host(hostID, profile: chosenName), isMissingHostProfile: true)
            }
            return ResolvedAgentAccount(binding: .host(hostID, profile: chosenName))
        }
    }
}
