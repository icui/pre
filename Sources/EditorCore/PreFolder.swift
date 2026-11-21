import Foundation

/// The main folder's `.pre/`: Pre's per-folder state (references, location memory, layouts,
/// tasks). It's personal and machine-specific (absolute paths), so by default it keeps itself
/// out of Git with its own `.gitignore` of `*`. Every Git client honors that, including agents
/// running `git add -A`, and nothing in the user's own `.gitignore` or `.git/` changes.
public enum PreFolder {
    public static let name = ".pre"
    /// Written by Pre; removed only when it still has exactly this content.
    public static let gitignoreContents = "# Written by Pre: this folder is personal state, so Git ignores it.\n*\n"
    /// User default; false lets `.pre/` be committed (the Settings switch, PLAN step 16).
    public static let keepOutOfGitKey = "PreKeepDotPreOutOfGit"

    public static func url(main: URL) -> URL {
        main.appending(path: name, directoryHint: .isDirectory)
    }

    static func gitignoreURL(main: URL) -> URL {
        url(main: main).appending(path: ".gitignore", directoryHint: .notDirectory)
    }

    /// Creates `.pre/` if needed and applies the Git setting. Call before writing into it.
    @discardableResult
    public static func prepare(main: URL, keepOutOfGit: Bool = true, fileManager: FileManager = .default) throws -> URL {
        let folder = url(main: main)
        try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
        try applyGitSetting(main: main, keepOutOfGit: keepOutOfGit, fileManager: fileManager)
        return folder
    }

    /// Writes or removes `.pre/.gitignore` to match the setting, if `.pre/` exists. A
    /// `.gitignore` the user edited is left alone either way.
    public static func applyGitSetting(main: URL, keepOutOfGit: Bool, fileManager: FileManager = .default) throws {
        guard fileManager.fileExists(atPath: url(main: main).path) else { return }
        let gitignore = gitignoreURL(main: main)
        let existing = try? String(contentsOf: gitignore, encoding: .utf8)
        if keepOutOfGit {
            if existing == nil { try Data(gitignoreContents.utf8).write(to: gitignore, options: .atomic) }
        } else if existing == gitignoreContents {
            try fileManager.removeItem(at: gitignore)
        }
    }
}
