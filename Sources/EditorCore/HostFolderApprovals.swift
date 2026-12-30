import Foundation
import PreCore

/// Where the person agreed to keep projects' worktrees on each host, on this device only. That's all it holds: which worktrees there are
/// and how branches stand comes from the host and Git each time.
public struct HostFolderApprovals: Codable, Equatable, Sendable {
    /// Host folders as typed, by project and host.
    private var roots: [String: String] = [:]

    public init() {}

    public struct Unreadable: Error, Equatable, LocalizedError {
        public let path: String
        public var errorDescription: String? {
            "Pre can’t read which host folders you approved, so nothing is sent. Repair or move away \(path), then try again."
        }
    }

    public static func url(in folder: URL = AppSupport.folder()) -> URL { folder.appending(path: "HostApprovals.json", directoryHint: .notDirectory) }

    /// No file means nothing was approved yet. One that can't be read is an error, or it would look the same.
    public static func load(from url: URL = url()) throws -> HostFolderApprovals {
        do { return try JSONDecoder().decode(HostFolderApprovals.self, from: Data(contentsOf: url)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return HostFolderApprovals() }
        catch { throw Unreadable(path: url.path) }
    }

    /// Approve `root` for a project on a host, or take that back with nil. An unreadable file is never written over.
    public static func setRoot(_ root: String?, of project: Identity<Workspace>, on host: UUID, in url: URL = url()) throws {
        var approvals = try load(from: url)
        approvals.roots[key(project, host)] = root
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(approvals).write(to: url, options: .atomic)
    }

    /// The approved folder, or nil when nothing may be sent there yet.
    public func root(of project: Identity<Workspace>, on host: UUID) -> String? { roots[Self.key(project, host)] }

    /// What to offer for another project: the folder most projects use on that host, or on any.
    public func suggestion(on host: UUID) -> String {
        func mostUsed(_ folders: [String]) -> String? {
            Dictionary(grouping: folders) { $0 }.max { ($0.value.count, $1.key) < ($1.value.count, $0.key) }?.key
        }
        return mostUsed(roots.filter { $0.key.hasSuffix("/\(host)") }.map(\.value)) ?? mostUsed(Array(roots.values)) ?? "~/worktrees"
    }

    private static func key(_ project: Identity<Workspace>, _ host: UUID) -> String { "\(project.value)/\(host)" }
}
