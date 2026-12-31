/// What a host answers about command-line tools: its login shell, and each tool looked up there.
public struct HostToolReport: Codable, Equatable, Sendable {
    public let shell: String
    public let tools: [ResolvedTool]

    public init(shell: String, tools: [ResolvedTool]) {
        self.shell = shell
        self.tools = tools
    }
}

/// Result of resolving a single CLI executable and checking its version.
public struct ResolvedTool: Codable, Equatable, Identifiable, Sendable {
    public enum Status: Codable, Equatable, Sendable {
        case found(path: String, version: String)
        case versionUnavailable(path: String, detail: String)
        case notFound
    }

    public let name: String
    public let status: Status

    public var id: String { name }

    public init(name: String, status: Status) {
        self.name = name
        self.status = status
    }

    public var executablePath: String? {
        switch status {
        case .found(let path, _), .versionUnavailable(let path, _): return path
        case .notFound: return nil
        }
    }

    public var version: String? {
        if case .found(_, let version) = status { return version }
        return nil
    }

    public var isAvailable: Bool {
        if case .found = status { return true }
        return false
    }
}
