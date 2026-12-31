import Foundation

/// This device's choice for one workspace: where its runs go unless a run overrides it. On a host they use the
/// worktree of the branch checked out here.
public struct RunDestinationPreference: Codable, Hashable, Sendable {
    public var host: TaskHost

    public init(host: TaskHost = .thisMac) { self.host = host }

    public var title: String { host.displayName }

    /// `verb`, naming where work runs unless that's this Mac: "Run on nuc".
    public func title(_ verb: String) -> String {
        host == .thisMac ? verb : "\(verb) on \(title)"
    }
}

/// Each workspace's run destination on this device, in Application Support (never in `.pre/`,
/// which other devices may share).
public struct RunDestinationStore: Codable, Equatable, Sendable {
    public private(set) var workspaces: [String: RunDestinationPreference] = [:]

    public init() {}

    public static func defaultURL() -> URL {
        AppSupport.folder().appending(path: "RunDestinations.json", directoryHint: .notDirectory)
    }

    public static func load(from url: URL = defaultURL()) -> RunDestinationStore {
        guard let data = try? Data(contentsOf: url),
              let store = try? JSONDecoder().decode(RunDestinationStore.self, from: data) else { return RunDestinationStore() }
        return store
    }

    public func save(to url: URL = defaultURL()) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    public func preference(for workspace: URL) -> RunDestinationPreference {
        workspaces[FileNode.canonical(workspace).path] ?? RunDestinationPreference()
    }

    public mutating func set(_ preference: RunDestinationPreference, for workspace: URL) {
        workspaces[FileNode.canonical(workspace).path] = preference == RunDestinationPreference() ? nil : preference
    }

    /// A new worktree at `folder` starts on its main checkout's host.
    public mutating func startWorktree(at folder: URL, from mainCheckout: URL) {
        set(preference(for: mainCheckout), for: folder)
    }
}
