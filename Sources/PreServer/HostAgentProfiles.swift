#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation
import PreExecution

/// `~/.pre/agent-profiles.json`: trusted CLI profiles owned by this host account.
/// Only config folder paths and non-credential environment variables are stored here; provider
/// credentials stay inside those config folders on this host. Never read from any repository.
public struct HostAgentProfiles: Codable, Equatable, Sendable {
    public var profiles: [HostAgentProfile] = []

    public init(profiles: [HostAgentProfile] = []) {
        self.profiles = profiles
    }

    public static func url(home: String) -> URL {
        URL(fileURLWithPath: home + "/.pre/agent-profiles.json")
    }

    public static func load(home: String) throws -> HostAgentProfiles {
        let url = url(home: home)
        guard FileManager.default.fileExists(atPath: url.path) else { return HostAgentProfiles() }
        try HostPaths.check(url.path, directory: false)
        let decoded = try JSONDecoder().decode(HostAgentProfiles.self, from: Data(contentsOf: url))
        return try HostAgentProfiles(profiles: validate(decoded.profiles))
    }

    /// Writes `profiles` only if the stored list is still `expected`, so a client holding a stale
    /// copy can't drop another device's changes.
    @discardableResult
    public static func save(_ profiles: [HostAgentProfile], replacing expected: [HostAgentProfile],
                            home: String, uid: uid_t = getuid()) throws -> [HostAgentProfile] {
        let cleaned = try validate(profiles)
        guard try load(home: home).profiles == expected else { throw ServerFailure.agentProfilesChanged }
        try RuntimeDirectory.ensurePrivate(base: home, components: [".pre"], uid: uid, verifyBase: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try HostPaths.writePrivate(encoder.encode(HostAgentProfiles(profiles: cleaned)), to: url(home: home).path)
        return cleaned
    }

    /// Resolves a trusted profile by name on this host.
    /// `nil` selects the host account's default CLI folders; an unknown name is rejected so a run
    /// never silently falls back to another account.
    public static func resolve(name: String?, home: String) throws -> HostAgentProfile? {
        guard let raw = name?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let stored = try load(home: home)
        guard let matched = stored.profiles.first(where: { $0.name == raw }) else {
            throw ServerFailure.invalidRequest(message: "Unknown host agent profile: \(raw)")
        }
        return matched
    }

    private static func validate(_ profiles: [HostAgentProfile]) throws -> [HostAgentProfile] {
        var seen: Set<String> = []
        var cleaned: [HostAgentProfile] = []
        for profile in profiles {
            let valid = try profile.validated()
            guard seen.insert(valid.name).inserted else {
                throw ServerFailure.invalidRequest(message: "Duplicate host agent profile: \(valid.name)")
            }
            cleaned.append(valid)
        }
        return cleaned
    }
}
