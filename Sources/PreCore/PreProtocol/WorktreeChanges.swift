import Foundation

/// Only regular UTF-8 files cross the review boundary. Absence is distinct from empty text.
public struct WorktreeChanges: Codable, Equatable, Sendable {
    public struct File: Codable, Equatable, Sendable {
        public private(set) var before: Data?
        public let after: Data?
        public let beforeExecutable: Bool
        public let afterExecutable: Bool
        /// The blob `before` holds, when the sender left it out for the receiver to find in its own repository.
        public private(set) var beforeHash: String?
        public init(before: Data?, after: Data?, beforeExecutable: Bool = false, afterExecutable: Bool = false, beforeHash: String? = nil) {
            self.beforeHash = beforeHash
            self.beforeExecutable = beforeExecutable
            self.afterExecutable = afterExecutable
            self.before = before
            self.after = after
        }

        /// The same as if `before` had been sent.
        public mutating func fill(before data: Data) {
            before = data
            beforeHash = nil
        }
    }
    public struct Omission: Codable, Equatable, Sendable {
        public enum Reason: String, Codable, Sendable { case path, secretName, privateKey, link, lfs, binary, tooLarge, overLimit

            /// Held back only because it may be secret, so the person can choose to copy it.
            public var canCopyAnyway: Bool { self == .secretName || self == .privateKey }
        }
        public let path: String
        public let reason: Reason
        public init(path: String, reason: Reason) {
            self.path = path
            self.reason = reason
        }
    }

    /// Where the next batch starts, in the same tree, and what the earlier ones used of the limits.
    public struct Cursor: Codable, Equatable, Sendable {
        public let revision: CommitID
        public let index: Int
        public let files: Int
        public let bytes: Int
        public init(revision: CommitID, index: Int, files: Int, bytes: Int) {
            self.revision = revision
            self.index = index
            self.files = files
            self.bytes = bytes
        }

        /// The first batch of a tree captured earlier.
        public init(startOf revision: CommitID) { self.init(revision: revision, index: 0, files: 0, bytes: 0) }
    }

    /// Largest version of a file that's sent.
    public static let maxFileBytes = 1 << 20
    /// Contents in one reply. A larger file is sent alone.
    public static let maxBatchBytes = 1_500_000
    /// Contents and files in all batches together.
    public static let maxTotalBytes = 16 << 20
    public static let maxFiles = 500

    public let baseline: String
    public let revision: String
    public var files: [String: File] = [:]
    public var omitted: [Omission] = []
    /// Set while there are more batches.
    public var next: Cursor?
    public var skipped: Int { omitted.count }

    public init(baseline: String, revision: String) {
        self.baseline = baseline
        self.revision = revision
    }

    /// Ask for every batch and join them. Nil when the baseline moved in between.
    public static func collect(isolation: isolated (any Actor)? = #isolation,
                               _ batch: (Cursor?) async throws -> WorktreeChanges) async throws -> WorktreeChanges? {
        var all = try await batch(nil)
        while let cursor = all.next {
            let more = try await batch(cursor)
            guard more.baseline == all.baseline, more.revision == all.revision else { return nil }
            all.files.merge(more.files) { $1 }
            all.omitted += more.omitted
            all.next = more.next
        }
        return all
    }

    /// Paths that are never read or written here, whoever asks.
    public static func isSafe(_ path: String) -> Bool {
        let forbidden: Set<String> = ["", ".", "..", ".git", ".pre", ".ssh", ".aws", ".gnupg", ".config"]
        return !path.utf8.contains(0) && !path.contains("\\") && !path.contains(":") &&
            path.lowercased().components(separatedBy: "/").allSatisfy { !forbidden.contains($0) }
    }

    /// Names that usually hold secrets. The person can still copy one.
    public static func looksSecret(_ path: String) -> Bool {
        let secret: Set<String> = [".env", ".netrc", ".npmrc", ".pypirc", "credentials", "credentials.json",
                                   "id_rsa", "id_ed25519", "id_ecdsa"]
        return path.lowercased().components(separatedBy: "/").contains { name in
            secret.contains(name) || name.hasPrefix(".env.") || [".pem", ".key", ".p12", ".keystore"].contains(where: name.hasSuffix)
        }
    }
}
