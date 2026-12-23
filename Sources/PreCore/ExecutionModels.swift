import Foundation

/// Opaque identity, independent of checkout location or transport.
public struct Identity<Entity>: Hashable, Codable, Sendable {
    public let value: UUID
    public init(_ value: UUID = UUID()) { self.value = value }
}

/// The local project and the machine executing its runs.
public enum Workspace {}
public enum ExecutionHost {}

/// A working directory on a host. Direct execution needs only a folder.
public struct Worktree: Codable, Equatable, Sendable {
    public let id: Identity<Worktree>
    public let workspace: Identity<Workspace>
    public let host: Identity<ExecutionHost>

    public init(id: Identity<Worktree> = .init(), workspace: Identity<Workspace>, host: Identity<ExecutionHost>) {
        self.id = id
        self.workspace = workspace
        self.host = host
    }
}

public enum ExecutionError: Error, Equatable, Codable, Sendable {
    case invalidPath(String)
    case unsupported(RunKind)
    case unknownRun(ProcessRunID)
    /// Attempted to reattach to an existing run under a different execution account/profile.
    case accountMismatch
}

/// Lexical path for recorded files. Host filesystem containment is a separate check.
public struct RelativePath: Hashable, Codable, Sendable {
    public let value: String

    public init(_ value: String) throws {
        guard !value.utf8.contains(0),
              value.split(separator: "/", omittingEmptySubsequences: false)
                .allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw ExecutionError.invalidPath(value)
        }
        self.value = value
    }

    public init(from decoder: Decoder) throws {
        try self.init(decoder.singleValueContainer().decode(String.self))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}

/// Immutable file state. The capturing host supplies content digests.
public struct Snapshot: Codable, Equatable, Sendable {
    public let files: [RelativePath: Data]
    public init(files: [RelativePath: Data]) { self.files = files }
}

public struct ChangeSet: Equatable, Sendable {
    public let added, removed, modified: Set<RelativePath>

    public init(from before: Snapshot, to after: Snapshot) {
        let old = Set(before.files.keys), new = Set(after.files.keys)
        added = new.subtracting(old)
        removed = old.subtracting(new)
        modified = old.intersection(new).filter { before.files[$0] != after.files[$0] }
    }
}

public enum RunKind: String, Codable, Sendable { case task, terminal, agent }

public struct ExecutionRun: Codable, Equatable, Sendable {
    public let id: ProcessRunID
    public let worktree: Worktree
    public let kind: RunKind
    /// Immutable execution account binding for agent runs (nil for tasks and terminals).
    public let account: AgentAccountBinding?

    public init(id: ProcessRunID = ProcessRunID(), worktree: Worktree, kind: RunKind,
                account: AgentAccountBinding? = nil) {
        self.id = id
        self.worktree = worktree
        self.kind = kind
        self.account = account
    }
}
