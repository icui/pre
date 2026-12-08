import Foundation

/// One Git working tree reported by `git worktree list --porcelain` (PLAN step 15).
public struct GitWorktree: Identifiable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    /// Commit OID checked out in this worktree, or `nil` for a bare repository.
    public let head: String?
    /// Local branch name without `refs/heads/`, or `nil` when detached, unborn, or bare.
    public let branch: String?
    public let isBare: Bool
    public let isDetached: Bool
    /// The first entry returned by `git worktree list --porcelain` is always the main checkout.
    public let isMain: Bool
    /// Non-nil when the worktree is locked (empty string if locked without a reason).
    public let lockedReason: String?
    /// Non-nil when Git marks the worktree prunable (for example, its directory was deleted).
    public let prunableReason: String?

    public init(
        path: String,
        head: String? = nil,
        branch: String? = nil,
        isBare: Bool = false,
        isDetached: Bool = false,
        isMain: Bool = false,
        lockedReason: String? = nil,
        prunableReason: String? = nil
    ) {
        self.path = path
        self.head = head
        self.branch = branch
        self.isBare = isBare
        self.isDetached = isDetached
        self.isMain = isMain
        self.lockedReason = lockedReason
        self.prunableReason = prunableReason
    }

    public var url: URL {
        FileNode.canonical(URL(filePath: path, directoryHint: .notDirectory))
    }

    public var name: String {
        url.lastPathComponent
    }

    public var isLocked: Bool { lockedReason != nil }
    public var isPrunable: Bool { prunableReason != nil }
    public var shortHead: String? { head.map { String($0.prefix(7)) } }

    public var displayRef: String {
        if isBare { return "bare" }
        if let branch, !branch.isEmpty { return branch }
        if isDetached { return shortHead.map { "detached (\($0))" } ?? "detached" }
        return shortHead ?? "unborn"
    }

    /// Compares this worktree's path to `folder`, resolving symlinks (e.g. `/tmp` vs `/private/tmp`).
    public func matches(folder: URL) -> Bool {
        let lhs = url
        let rhs = FileNode.canonical(folder)
        if lhs.path == rhs.path { return true }
        return lhs.resolvingSymlinksInPath().standardizedFileURL.path
            == rhs.resolvingSymlinksInPath().standardizedFileURL.path
    }
}

public extension GitWorktree {
    /// Machine-readable, NUL-delimited worktree listing (handles spaces and newlines in paths).
    static let listArguments = ["worktree", "list", "--porcelain", "-z"]

    /// Removes stale administrative files for deleted worktrees.
    static let pruneArguments = ["worktree", "prune"]

    /// Parses `git worktree list --porcelain -z` output.
    static func parse(porcelainZ data: Data) -> [GitWorktree] {
        guard !data.isEmpty else { return [] }
        let fields = data.split(separator: 0, omittingEmptySubsequences: false)
            .map { String(decoding: $0, as: UTF8.self) }
        return parseStanzas(from: fields)
    }

    /// Parses newline-delimited `git worktree list --porcelain` output.
    static func parse(porcelain text: String) -> [GitWorktree] {
        guard !text.isEmpty else { return [] }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            line.hasSuffix("\r") ? String(line.dropLast()) : String(line)
        }
        return parseStanzas(from: lines)
    }

    private static func parseStanzas(from lines: [String]) -> [GitWorktree] {
        var result: [GitWorktree] = []
        var currentLines: [String] = []

        func flush() {
            guard !currentLines.isEmpty else { return }
            if let entry = parseStanza(currentLines, isMain: result.isEmpty) {
                result.append(entry)
            }
            currentLines.removeAll(keepingCapacity: true)
        }

        for line in lines {
            if line.isEmpty {
                flush()
            } else {
                currentLines.append(line)
            }
        }
        flush()
        return result
    }

    private static func parseStanza(_ lines: [String], isMain: Bool) -> GitWorktree? {
        var path: String?
        var head: String?
        var branch: String?
        var isBare = false
        var isDetached = false
        var lockedReason: String?
        var prunableReason: String?

        for line in lines {
            if line.hasPrefix("worktree ") {
                path = String(line.dropFirst("worktree ".count))
            } else if line.hasPrefix("HEAD ") {
                let sha = String(line.dropFirst("HEAD ".count))
                if !sha.isEmpty, sha != String(repeating: "0", count: sha.count) {
                    head = sha
                }
            } else if line.hasPrefix("branch ") {
                let ref = String(line.dropFirst("branch ".count))
                branch = ref.hasPrefix("refs/heads/") ? String(ref.dropFirst("refs/heads/".count)) : ref
            } else if line == "bare" {
                isBare = true
            } else if line == "detached" {
                isDetached = true
            } else if line == "locked" {
                lockedReason = ""
            } else if line.hasPrefix("locked ") {
                lockedReason = String(line.dropFirst("locked ".count))
            } else if line == "prunable" {
                prunableReason = ""
            } else if line.hasPrefix("prunable ") {
                prunableReason = String(line.dropFirst("prunable ".count))
            }
        }

        guard let path, !path.isEmpty else { return nil }
        return GitWorktree(
            path: path,
            head: head,
            branch: branch,
            isBare: isBare,
            isDetached: isDetached,
            isMain: isMain,
            lockedReason: lockedReason,
            prunableReason: prunableReason
        )
    }

    /// The primary non-bare checkout for this repository, if any.
    static func mainWorktree(in worktrees: [GitWorktree]) -> GitWorktree? {
        worktrees.first { $0.isMain && !$0.isBare }
    }

    /// The worktree entry corresponding to `folder`, if present.
    static func current(for folder: URL, in worktrees: [GitWorktree]) -> GitWorktree? {
        worktrees.first { $0.matches(folder: folder) }
    }

    /// When `folder` is a linked worktree, returns the main non-bare checkout so the window
    /// can offer a link back to it; returns `nil` when already in the main checkout or bare.
    static func mainCheckout(for folder: URL, in worktrees: [GitWorktree]) -> GitWorktree? {
        guard let main = mainWorktree(in: worktrees),
              let current = current(for: folder, in: worktrees),
              !current.isMain else {
            return nil
        }
        return main
    }

    /// Local branch names currently checked out in any worktree.
    static func checkedOutBranches(in worktrees: [GitWorktree]) -> Set<String> {
        Set(worktrees.compactMap(\.branch))
    }

    /// Turns a branch name (e.g. `feature/worktree-ui`) into a safe single folder name suffix.
    static func sanitizeFolderComponent(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "worktree" }
        var result = ""
        var lastWasDash = false
        for scalar in trimmed.unicodeScalars {
            let isAllowed = CharacterSet.alphanumerics.contains(scalar) || scalar == "_" || scalar == "." || scalar == "-"
            if isAllowed {
                if scalar == "-" {
                    if !lastWasDash {
                        result.append("-")
                        lastWasDash = true
                    }
                } else {
                    result.unicodeScalars.append(scalar)
                    lastWasDash = false
                }
            } else if !lastWasDash {
                result.append("-")
                lastWasDash = true
            }
        }
        let cleaned = result.trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        return cleaned.isEmpty ? "worktree" : cleaned
    }

    /// Default container directory for linked worktrees of `mainCheckout` (`<parent>/<repo>-worktrees`).
    static func defaultWorktreesDirectory(for mainCheckout: URL) -> URL {
        let base = FileNode.canonical(mainCheckout)
        let parent = base.deletingLastPathComponent()
        return FileNode.canonical(
            parent.appending(path: "\(base.lastPathComponent)-worktrees", directoryHint: .isDirectory)
        )
    }

    /// Suggests a directory inside `<parent>/<repo>-worktrees/<branch>`,
    /// appending `-2`, `-3`, … if that path already exists on disk.
    static func defaultPath(
        forBranch branch: String,
        mainCheckout: URL,
        fileManager: FileManager = .default
    ) -> URL {
        let container = defaultWorktreesDirectory(for: mainCheckout)
        let stem = sanitizeFolderComponent(branch)

        var candidate = container.appending(path: stem, directoryHint: .notDirectory)
        var counter = 2
        while fileManager.fileExists(atPath: candidate.path) {
            candidate = container.appending(path: "\(stem)-\(counter)", directoryHint: .notDirectory)
            counter += 1
        }
        return FileNode.canonical(candidate)
    }

    /// Deletes `<parent>/<repo>-worktrees` when `worktreeURL` lived directly inside it and
    /// removing that worktree left the folder empty (ignoring Finder's `.DS_Store`).
    /// Never removes custom parent directories or non-empty folders.
    @discardableResult
    static func removeEmptyWorktreesDirectoryIfNeeded(
        forRemovedWorktree worktreeURL: URL,
        mainCheckout: URL,
        fileManager: FileManager = .default
    ) -> Bool {
        let expectedContainer = defaultWorktreesDirectory(for: mainCheckout)
        let actualParent = FileNode.canonical(worktreeURL).deletingLastPathComponent()
        let expectedPath = expectedContainer.resolvingSymlinksInPath().standardizedFileURL.path
        let actualPath = actualParent.resolvingSymlinksInPath().standardizedFileURL.path
        guard actualPath == expectedPath else { return false }

        guard let contents = try? fileManager.contentsOfDirectory(atPath: expectedContainer.path) else {
            return false
        }
        guard contents.allSatisfy({ $0 == ".DS_Store" }) else { return false }
        for item in contents {
            try? fileManager.removeItem(at: expectedContainer.appending(path: item, directoryHint: .notDirectory))
        }
        // Use atomic `rmdir` (never recursive `removeItem`) so the kernel refuses removal
        // if a concurrent `git worktree add` created a new directory in the meantime.
        return rmdir(expectedContainer.path) == 0
    }

    /// Formats a window title so linked worktrees inside `<repo>-worktrees/<name>` still show
    /// which repository they belong to, without duplicating the repo name when already prefixed.
    static func windowTitle(folderName: String, mainCheckoutName: String?) -> String {
        guard let mainCheckoutName, !mainCheckoutName.isEmpty,
              folderName != mainCheckoutName,
              !folderName.hasPrefix("\(mainCheckoutName)-") else {
            return folderName
        }
        return "\(mainCheckoutName) — \(folderName)"
    }

    enum CreateMode: Equatable, Sendable {
        case newBranch(name: String, startPoint: String? = nil)
        case existingBranch(name: String)
        case detached(startPoint: String? = nil)
    }

    /// Builds `git worktree add` arguments, returning `nil` for empty or option-like inputs.
    static func addArguments(
        destination: String,
        mode: CreateMode,
        lockReason: String? = nil
    ) -> [String]? {
        let dest = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !dest.isEmpty else { return nil }

        var args = ["worktree", "add"]
        if let lockReason {
            args.append("--lock")
            let trimmedReason = lockReason.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedReason.isEmpty {
                args += ["--reason", trimmedReason]
            }
        }

        switch mode {
        case let .newBranch(rawName, rawStart):
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !name.hasPrefix("-") else { return nil }
            let start = rawStart?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let start, !start.isEmpty, start.hasPrefix("-") { return nil }
            args += ["-b", name, "--", dest]
            if let start, !start.isEmpty {
                args.append(start)
            }
        case let .existingBranch(rawName):
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !name.hasPrefix("-") else { return nil }
            args += ["--", dest, name]
        case let .detached(rawStart):
            let start = rawStart?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let start, !start.isEmpty, start.hasPrefix("-") { return nil }
            args += ["--detach", "--", dest]
            if let start, !start.isEmpty {
                args.append(start)
            }
        }
        return args
    }

    static func removeArguments(path: String, force: Bool = false) -> [String] {
        var args = ["worktree", "remove"]
        if force { args.append("--force") }
        args += ["--", path]
        return args
    }

    static func lockArguments(path: String, reason: String? = nil) -> [String] {
        var args = ["worktree", "lock"]
        if let reason {
            let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                args += ["--reason", trimmed]
            }
        }
        args += ["--", path]
        return args
    }

    static func unlockArguments(path: String) -> [String] {
        ["worktree", "unlock", "--", path]
    }

    /// True when `git worktree remove` failed because the worktree has modified or untracked files
    /// (stderr read with `LC_ALL=C`).
    static func failedAsDirty(_ stderr: String) -> Bool {
        stderr.contains("contains modified or untracked files")
    }

    /// True when `git worktree remove` failed because the worktree is locked (`LC_ALL=C`).
    static func failedAsLocked(_ stderr: String) -> Bool {
        stderr.contains("cannot remove a locked working tree")
    }
}

/// Copies personal `.pre/` configuration files (settings, tasks) when creating a new worktree.
/// Window-local files with absolute paths (`main-area.json`, `references.json`, `terminal-history.json`)
/// are intentionally excluded so nothing leaks between windows.
public enum GitWorktreeDotPreCopy {
    public static let settingsFileName = "settings.json"
    public static let tasksFileName = "tasks.json"

    public struct Options: Equatable, Sendable {
        public var copySettings: Bool
        public var copyTasks: Bool

        public init(copySettings: Bool = true, copyTasks: Bool = true) {
            self.copySettings = copySettings
            self.copyTasks = copyTasks
        }

        public static let all = Options(copySettings: true, copyTasks: true)
        public static let none = Options(copySettings: false, copyTasks: false)
    }

    public struct Available: Equatable, Sendable {
        public let hasSettings: Bool
        public let hasTasks: Bool

        public init(hasSettings: Bool, hasTasks: Bool) {
            self.hasSettings = hasSettings
            self.hasTasks = hasTasks
        }

        public var isEmpty: Bool { !hasSettings && !hasTasks }
    }

    public static func available(in sourceFolder: URL, fileManager: FileManager = .default) -> Available {
        let preDir = PreFolder.url(main: sourceFolder)
        let settings = fileManager.fileExists(atPath: preDir.appending(path: settingsFileName, directoryHint: .notDirectory).path)
        let tasks = fileManager.fileExists(atPath: preDir.appending(path: tasksFileName, directoryHint: .notDirectory).path)
        return Available(hasSettings: settings, hasTasks: tasks)
    }

    /// Copies the selected `.pre/` files that exist in `sourceFolder` into `destinationFolder/.pre/`,
    /// preparing `.pre/.gitignore` according to `keepOutOfGit`. Never overwrites an existing file at
    /// the destination and creates no `.pre/` folder if nothing is copied. Returns copied file names.
    @discardableResult
    public static func copyPersonalFiles(
        from sourceFolder: URL,
        to destinationFolder: URL,
        options: Options,
        keepOutOfGit: Bool = true,
        fileManager: FileManager = .default
    ) throws -> [String] {
        var candidates: [String] = []
        if options.copySettings { candidates.append(settingsFileName) }
        if options.copyTasks { candidates.append(tasksFileName) }

        let sourcePre = PreFolder.url(main: sourceFolder)
        let destPre = PreFolder.url(main: destinationFolder)

        let toCopy = candidates.filter { name in
            let src = sourcePre.appending(path: name, directoryHint: .notDirectory)
            let dst = destPre.appending(path: name, directoryHint: .notDirectory)
            return fileManager.fileExists(atPath: src.path) && !fileManager.fileExists(atPath: dst.path)
        }
        guard !toCopy.isEmpty else { return [] }

        try PreFolder.prepare(main: destinationFolder, keepOutOfGit: keepOutOfGit, fileManager: fileManager)
        var copied: [String] = []
        for name in toCopy {
            let src = sourcePre.appending(path: name, directoryHint: .notDirectory)
            let dst = destPre.appending(path: name, directoryHint: .notDirectory)
            try fileManager.copyItem(at: src, to: dst)
            copied.append(name)
        }
        return copied
    }
}

/// Plan for provisioning an isolated Git worktree for an agent run (hook for PLAN step 20).
/// Creating the worktree locked protects it from automatic pruning while the run is active.
public struct IsolatedWorktreeRequest: Equatable, Sendable {
    public let runID: String
    public let baseRef: String
    public let branchName: String
    public let destination: URL
    public let copyDotPre: GitWorktreeDotPreCopy.Options
    public let lockReason: String

    public init(
        runID: String,
        baseRef: String,
        branchName: String,
        destination: URL,
        copyDotPre: GitWorktreeDotPreCopy.Options = .all,
        lockReason: String
    ) {
        self.runID = runID
        self.baseRef = baseRef
        self.branchName = branchName
        self.destination = FileNode.canonical(destination)
        self.copyDotPre = copyDotPre
        self.lockReason = lockReason
    }

    /// Builds a deterministic isolated-run plan placed under `<parent>/<repo>-worktrees/<runID>`
    /// (or `worktreesDirectory/<runID>`) on branch `pre/agent/<sanitizedRunID>`.
    public static func make(
        runID: String,
        mainCheckout: URL,
        baseRef: String = "HEAD",
        worktreesDirectory: URL? = nil,
        copyDotPre: GitWorktreeDotPreCopy.Options = .all
    ) -> IsolatedWorktreeRequest {
        let base = FileNode.canonical(mainCheckout)
        let slug = GitWorktree.sanitizeFolderComponent(runID)
        let container = worktreesDirectory.map(FileNode.canonical)
            ?? GitWorktree.defaultWorktreesDirectory(for: base)
        let destination = container.appending(path: slug, directoryHint: .notDirectory)
        return IsolatedWorktreeRequest(
            runID: runID,
            baseRef: baseRef,
            branchName: "pre/agent/\(slug)",
            destination: destination,
            copyDotPre: copyDotPre,
            lockReason: "Pre agent run \(slug)"
        )
    }

    public var addArguments: [String]? {
        GitWorktree.addArguments(
            destination: destination.path,
            mode: .newBranch(name: branchName, startPoint: baseRef),
            lockReason: lockReason
        )
    }

    public var unlockArguments: [String] {
        GitWorktree.unlockArguments(path: destination.path)
    }

    public func removeArguments(force: Bool = false) -> [String] {
        GitWorktree.removeArguments(path: destination.path, force: force)
    }
}

/// Host hook so PLAN step 20 (Change review / isolated agent runs) can provision and tear down
/// worktrees without coupling to UI types.
public protocol WorktreeProvisioning: Sendable {
    func createIsolatedWorktree(_ request: IsolatedWorktreeRequest, in repositoryRoot: URL) async throws -> GitWorktree
    func removeIsolatedWorktree(at path: URL, in repositoryRoot: URL, force: Bool) async throws
}
