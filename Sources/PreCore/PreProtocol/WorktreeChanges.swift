import Foundation

/// Only regular UTF-8 files cross the review boundary. Absence is distinct from empty text.
public struct WorktreeChanges: Codable, Equatable, Sendable {
    public struct File: Codable, Equatable, Sendable {
        public let before: Data?
        public let after: Data?
        public let beforeExecutable: Bool
        public let afterExecutable: Bool
        public init(before: Data?, after: Data?, beforeExecutable: Bool = false, afterExecutable: Bool = false) {
            self.beforeExecutable = beforeExecutable
            self.afterExecutable = afterExecutable
            self.before = before
            self.after = after
        }
    }
    public let baseline: String
    public let revision: String
    public var files: [String: File] = [:]
    public var omittedPaths: [String] = []
    public var skipped: Int { omittedPaths.count }

    public init(baseline: String, revision: String) {
        self.baseline = baseline
        self.revision = revision
    }

    public static func allowed(_ path: String) -> Bool {
        let forbidden: Set<String> = ["", ".", "..", ".git", ".pre", ".ssh", ".aws", ".gnupg", ".config",
            ".env", ".netrc", ".npmrc", ".pypirc", "credentials", "credentials.json", "id_rsa", "id_ed25519", "id_ecdsa"]
        return !path.utf8.contains(0) && !path.contains("\\") && !path.contains(":") &&
            path.lowercased().components(separatedBy: "/").allSatisfy { name in
                !forbidden.contains(name) && !name.hasPrefix(".env.") &&
                    ![".pem", ".key", ".p12", ".keystore"].contains(where: name.hasSuffix)
            }
    }
}
