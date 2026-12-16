import Foundation

/// Committed root pointer file (`.pre-plan`) written when a workspace stores its committed plan in
/// a non-standard folder (anything other than `docs/plan` or `plan`) so fresh clones and `pre-mcp`
/// discover the plan without relying on gitignored `.pre/settings.json`.
public struct PlanPointer: Equatable, Codable, Sendable {
    public var schemaVersion: Int
    public var folder: String

    public init(schemaVersion: Int = PlanJSON.schemaVersion, folder: String) {
        self.schemaVersion = schemaVersion
        self.folder = folder
    }
}

/// A resolved plan folder location for a workspace (local `.pre/plan/` or committed workspace folder).
public struct ResolvedPlanLocation: Equatable, Sendable {
    public enum Source: String, Equatable, Sendable {
        /// Explicitly configured via `plan.folder` setting.
        case setting
        /// Discovered via committed `.pre-plan` pointer file at the workspace root.
        case pointerFile
        /// Discovered at a standard committed folder (`docs/plan` or `plan`) containing `plan.json`.
        case standardFolder
        /// Default local storage at `<mainCheckout>/.pre/plan/`.
        case defaultLocal
    }

    /// Canonical absolute URL of the plan directory.
    public let directory: URL
    /// Normalized workspace-relative path (for example `.pre/plan` or `docs/plan`).
    public let relativePath: String
    /// True when stored inside the workspace tree (committed, branch-following in worktrees);
    /// false when stored locally under `<mainCheckout>/.pre/`.
    public let isCommitted: Bool
    /// How this location was determined.
    public let source: Source
    /// Main checkout URL when `directory` lives under `<main>/.pre/` (for `PreFolder.prepare`), else `nil`.
    public let preFolderMain: URL?

    public init(
        directory: URL,
        relativePath: String,
        isCommitted: Bool,
        source: Source,
        preFolderMain: URL?
    ) {
        self.directory = FileNode.canonical(directory)
        self.relativePath = relativePath
        self.isCommitted = isCommitted
        self.source = source
        self.preFolderMain = preFolderMain.map(FileNode.canonical)
    }

    /// Short human-readable status label for Settings and the Plan pane.
    public var kindLabel: String {
        switch (isCommitted, source) {
        case (false, _):
            return "local"
        case (true, .standardFolder):
            return "committed · discovered"
        case (true, .pointerFile):
            return "committed · via .pre-plan"
        case (true, .setting), (true, .defaultLocal):
            return "committed"
        }
    }
}

/// Outcome of moving a workspace's plan files between folders.
public struct PlanMoveResult: Equatable, Sendable {
    public let from: ResolvedPlanLocation
    public let to: ResolvedPlanLocation
    public let movedFiles: Bool
    public let wrotePointerFile: Bool
    public let removedPointerFile: Bool

    public init(
        from: ResolvedPlanLocation,
        to: ResolvedPlanLocation,
        movedFiles: Bool,
        wrotePointerFile: Bool,
        removedPointerFile: Bool
    ) {
        self.from = from
        self.to = to
        self.movedFiles = movedFiles
        self.wrotePointerFile = wrotePointerFile
        self.removedPointerFile = removedPointerFile
    }
}

/// Outcome of archiving a workspace's active plan into `.pre/plan-archive/<date-slug>/`.
public struct PlanArchiveResult: Equatable, Sendable {
    public let archiveDirectory: URL
    public let relativePath: String
    public let summaryURL: URL
    public let removedPointerFile: Bool

    public init(
        archiveDirectory: URL,
        relativePath: String,
        summaryURL: URL,
        removedPointerFile: Bool
    ) {
        self.archiveDirectory = FileNode.canonical(archiveDirectory)
        self.relativePath = relativePath
        self.summaryURL = FileNode.canonical(summaryURL)
        self.removedPointerFile = removedPointerFile
    }
}

/// Renders a readable Markdown snapshot (`PLAN.md`) of a `PlanDocument`.
public enum PlanMarkdownExporter {
    public static func render(_ document: PlanDocument, archivedAt: Date = Date()) -> String {
        var sections: [String] = []

        let goal = document.overview.goal.trimmingCharacters(in: .whitespacesAndNewlines)
        var header = "# \(goal.isEmpty ? "Project Plan" : goal)\n\n_Archived \(PlanJSON.isoCalendarDate(archivedAt))_"
        let intent = document.overview.intent.trimmingCharacters(in: .whitespacesAndNewlines)
        if !intent.isEmpty {
            header += "\n\n## Intent\n\n\(intent)"
        }
        sections.append(header)

        let summary = document.currentState.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let next = document.currentState.next.trimmingCharacters(in: .whitespacesAndNewlines)
        let checks = document.currentState.needsHumanCheck
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !summary.isEmpty || !next.isEmpty || !checks.isEmpty {
            var lines = ["## Current State"]
            if !summary.isEmpty { lines.append(summary) }
            if !next.isEmpty { lines.append("**Next:** \(next)") }
            if !checks.isEmpty {
                lines.append("**Needs Human Check:**\n" + checks.map { "- [ ] \($0)" }.joined(separator: "\n"))
            }
            sections.append(lines.joined(separator: "\n\n"))
        }

        if !document.steps.isEmpty {
            var blocks = ["## Steps"]
            for step in document.steps {
                var meta = [step.status.displayName]
                if step.priority != .normal { meta.append(step.priority.displayName) }
                if step.archived { meta.append("Archived") }
                var block = "### \(step.id). \(step.title)\n\n_\(meta.joined(separator: " · "))_"
                let instruction = step.instruction.trimmingCharacters(in: .whitespacesAndNewlines)
                if !instruction.isEmpty { block += "\n\n\(instruction)" }
                let check = step.completionCheck.trimmingCharacters(in: .whitespacesAndNewlines)
                if !check.isEmpty { block += "\n\n**Completion Check:** \(check)" }
                let blockerNote = step.blockerNote.trimmingCharacters(in: .whitespacesAndNewlines)
                if !step.blockerStepIDs.isEmpty || !blockerNote.isEmpty {
                    let parts = [
                        step.blockerStepIDs.isEmpty ? nil : "Steps \(step.blockerStepIDs.joined(separator: ", "))",
                        blockerNote.isEmpty ? nil : blockerNote,
                    ].compactMap { $0 }
                    block += "\n\n**Blockers:** \(parts.joined(separator: "; "))"
                }
                let notes = step.notes.trimmingCharacters(in: .whitespacesAndNewlines)
                if !notes.isEmpty { block += "\n\n**Notes:** \(notes)" }
                blocks.append(block)
            }
            sections.append(blocks.joined(separator: "\n\n"))
        }

        if !document.docs.isEmpty {
            var lines = ["## Docs", ""]
            for doc in document.docs {
                var line = "- `\(doc.path)`"
                let title = doc.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !title.isEmpty && title != doc.path { line += " (\(title))" }
                let note = doc.note.trimmingCharacters(in: .whitespacesAndNewlines)
                if !note.isEmpty { line += " — \(note)" }
                if doc.archived { line += " _(archived)_" }
                lines.append(line)
            }
            sections.append(lines.joined(separator: "\n"))
        }

        if !document.decisions.isEmpty {
            var blocks = ["## Decisions"]
            for decision in document.decisions {
                var meta = [decision.status.displayName]
                if let date = decision.date, !date.isEmpty { meta.append(date) }
                if decision.archived { meta.append("Archived") }
                var block = "### \(decision.title)\n\n_\(meta.joined(separator: " · "))_"
                let body = decision.body.trimmingCharacters(in: .whitespacesAndNewlines)
                if !body.isEmpty { block += "\n\n\(body)" }
                blocks.append(block)
            }
            sections.append(blocks.joined(separator: "\n\n"))
        }

        if !document.openQuestions.isEmpty {
            var lines = ["## Open Questions", ""]
            for item in document.openQuestions {
                var line = "- **\(item.question)**"
                if item.archived { line += " _(archived)_" }
                let notes = item.notes.trimmingCharacters(in: .whitespacesAndNewlines)
                if !notes.isEmpty { line += " — \(notes)" }
                lines.append(line)
            }
            sections.append(lines.joined(separator: "\n"))
        }

        if !document.logEntries.isEmpty {
            var blocks = ["## Handoff Log"]
            for entry in document.logEntries {
                let date = entry.date ?? PlanJSON.isoCalendarDate(entry.createdAt)
                var heading = "### \(date) — \(entry.title)"
                if entry.archived { heading += " _(archived)_" }
                let body = entry.body.trimmingCharacters(in: .whitespacesAndNewlines)
                blocks.append(body.isEmpty ? heading : "\(heading)\n\n\(body)")
            }
            sections.append(blocks.joined(separator: "\n\n"))
        }

        return sections.joined(separator: "\n\n") + "\n"
    }

    static func folderSlug(for goal: String) -> String {
        let folded = goal
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
        var slug = ""
        var previousWasDash = false
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar), scalar.isASCII {
                slug.unicodeScalars.append(scalar)
                previousWasDash = false
            } else if !slug.isEmpty && !previousWasDash {
                slug.append("-")
                previousWasDash = true
            }
            if slug.count >= 48 { break }
        }
        let trimmed = slug.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return trimmed.isEmpty ? "plan" : trimmed
    }
}

/// Resolves where a workspace's plan and local-only plan state live, and validates item IDs and paths.
public enum PlanLocation {
    public static let defaultFolderName = "plan"
    public static let defaultRelativePath = ".pre/plan"
    public static let localStateFolderName = "plan-local"
    public static let archiveFolderName = "plan-archive"
    /// Committed folders discovered automatically in fresh clones and `pre-mcp` without `.pre/settings.json`.
    public static let standardCommittedFolders = ["docs/plan", "plan"]
    /// Committed root pointer file used when a committed plan lives outside `standardCommittedFolders`.
    public static let pointerFileName = ".pre-plan"
    /// Collection subfolders owned by a plan store (containing `<id>.json` item files).
    public static let planCollectionSubfolders = ["steps", "docs", "decisions", "questions", "log"]
    /// Top-level files and directories that belong to a plan store.
    public static let planEntryNames = ["plan.json", "current-state.json"] + planCollectionSubfolders

    private static let reservedPreSubfolders: Set<String> = [
        "plan-local", "plan-archive", "chats", "skills", "themes", "languages",
        "settings.json", "tasks.json", "main-area.json", "references.json",
        "terminal-history", ".gitignore",
    ]

    /// Resolves the main Git checkout for `workspace`. For a linked Git worktree, follows `.git`
    /// (`gitdir:` → `commondir`) to the main non-bare checkout so all worktrees of a repository
    /// share one local plan. Returns canonical `workspace` for a main checkout, bare repo,
    /// submodule, or non-Git folder.
    public static func mainCheckout(for workspace: URL, fileManager: FileManager = .default) -> URL {
        let canonicalWorkspace = FileNode.canonical(workspace)
        let dotGit = canonicalWorkspace.appending(path: ".git", directoryHint: .notDirectory)
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: dotGit.path, isDirectory: &isDir), !isDir.boolValue else {
            return canonicalWorkspace
        }
        guard let dotGitText = try? String(contentsOf: dotGit, encoding: .utf8) else {
            return canonicalWorkspace
        }
        guard let gitDirLine = dotGitText
            .split(whereSeparator: \.isNewline)
            .map({ $0.trimmingCharacters(in: .whitespaces) })
            .first(where: { $0.hasPrefix("gitdir:") })
        else {
            return canonicalWorkspace
        }
        let rawGitDir = String(gitDirLine.dropFirst("gitdir:".count)).trimmingCharacters(in: .whitespaces)
        guard !rawGitDir.isEmpty else { return canonicalWorkspace }

        let gitDirURL: URL = rawGitDir.hasPrefix("/")
            ? URL(filePath: rawGitDir, directoryHint: .isDirectory).standardizedFileURL
            : canonicalWorkspace.appending(path: rawGitDir, directoryHint: .isDirectory).standardizedFileURL

        let commonDirFile = gitDirURL.appending(path: "commondir", directoryHint: .notDirectory)
        guard let rawCommon = try? String(contentsOf: commonDirFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !rawCommon.isEmpty
        else {
            return canonicalWorkspace
        }

        let commonDirURL: URL = rawCommon.hasPrefix("/")
            ? URL(filePath: rawCommon, directoryHint: .isDirectory).standardizedFileURL
            : gitDirURL.appending(path: rawCommon, directoryHint: .isDirectory).standardizedFileURL

        guard commonDirURL.lastPathComponent == ".git" else {
            return canonicalWorkspace
        }
        let candidate = FileNode.canonical(commonDirURL.deletingLastPathComponent())
        var candidateIsDir: ObjCBool = false
        var candidateGitIsDir: ObjCBool = false
        guard fileManager.fileExists(atPath: candidate.path, isDirectory: &candidateIsDir),
              candidateIsDir.boolValue,
              fileManager.fileExists(atPath: candidate.appending(path: ".git").path, isDirectory: &candidateGitIsDir),
              candidateGitIsDir.boolValue
        else {
            return canonicalWorkspace
        }
        return candidate
    }

    /// Default local plan directory: `<mainCheckout>/.pre/plan/`.
    public static func defaultPlanDirectory(for workspace: URL, fileManager: FileManager = .default) -> URL {
        let main = mainCheckout(for: workspace, fileManager: fileManager)
        return FileNode.canonical(
            PreFolder.url(main: main).appending(path: defaultFolderName, directoryHint: .isDirectory)
        )
    }

    /// Local-only plan state directory (kept outside the plan folder so step 19i can move and
    /// commit the plan cleanly while proposals and chat links stay local in `.pre/`).
    public static func localStateDirectory(for workspace: URL) -> URL {
        PreFolder.url(main: FileNode.canonical(workspace))
            .appending(path: localStateFolderName, directoryHint: .isDirectory)
    }

    /// Proposals directory for `workspace`: stays in gitignored `.pre/plan-local/proposals/`.
    /// Local plans share the main checkout's proposals across worktrees; committed plans follow
    /// each worktree's branch so proposals stay scoped to that worktree.
    public static func proposalsDirectory(
        for workspace: URL,
        planLocation: ResolvedPlanLocation? = nil,
        fileManager: FileManager = .default
    ) -> URL {
        let resolved = planLocation ?? (try? resolve(for: workspace, fileManager: fileManager))
        let owner = (resolved?.isCommitted == true)
            ? FileNode.canonical(workspace)
            : mainCheckout(for: workspace, fileManager: fileManager)
        return localStateDirectory(for: owner).appending(path: "proposals", directoryHint: .isDirectory)
    }

    public static func pointerFileURL(for workspace: URL) -> URL {
        FileNode.canonical(workspace).appending(path: pointerFileName, directoryHint: .notDirectory)
    }

    public static func isStandardCommittedFolder(_ normalizedPath: String) -> Bool {
        standardCommittedFolders.contains { $0.caseInsensitiveCompare(normalizedPath) == .orderedSame }
    }

    public static func isLocalRelativePath(_ normalizedPath: String) -> Bool {
        normalizedPath.split(separator: "/").first?.lowercased() == ".pre"
    }

    /// Validates and normalizes a `plan.folder` relative path. Returns `nil` when `raw` is empty
    /// or whitespace-only (meaning "use discovery or default `.pre/plan`"). Rejects absolute paths,
    /// `..` traversal, `.git`, `.pre` itself, and reserved `.pre/` folders such as `.pre/plan-local`.
    public static func normalizePlanFolder(_ raw: String) throws -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
        if trimmed.isEmpty { return nil }
        guard !trimmed.hasPrefix("/"), !trimmed.contains("\0") else {
            throw PlanStoreError.invalidPlanFolder(raw)
        }
        let rawComponents = trimmed.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var cleaned: [String] = []
        for component in rawComponents {
            if component == "." { continue }
            if component == ".." { throw PlanStoreError.invalidPlanFolder(raw) }
            cleaned.append(component)
        }
        guard let first = cleaned.first else {
            throw PlanStoreError.invalidPlanFolder(raw)
        }
        let lowerFirst = first.lowercased()
        if lowerFirst == ".git" {
            throw PlanStoreError.invalidPlanFolder(raw)
        }
        if lowerFirst == ".pre" {
            guard cleaned.count >= 2 else {
                throw PlanStoreError.invalidPlanFolder(raw)
            }
            let second = cleaned[1].lowercased()
            if reservedPreSubfolders.contains(second) {
                throw PlanStoreError.invalidPlanFolder(raw)
            }
            cleaned[0] = ".pre"
        }
        return cleaned.joined(separator: "/")
    }

    /// Reads the committed `.pre-plan` pointer file at `<workspace>/.pre-plan`, if present.
    public static func readPointerFile(in workspace: URL, fileManager: FileManager = .default) throws -> String? {
        let url = pointerFileURL(for: workspace)
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
            return nil
        }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw PlanStoreError.corruptFile(path: pointerFileName, detail: error.localizedDescription)
        }
        let pointer: PlanPointer
        do {
            pointer = try PlanJSON.makeDecoder().decode(PlanPointer.self, from: data)
        } catch {
            throw PlanStoreError.corruptFile(path: pointerFileName, detail: error.localizedDescription)
        }
        guard pointer.schemaVersion == PlanJSON.schemaVersion else {
            throw PlanStoreError.unsupportedSchemaVersion(
                found: pointer.schemaVersion,
                expected: PlanJSON.schemaVersion,
                file: pointerFileName
            )
        }
        guard let normalized = try normalizePlanFolder(pointer.folder), !isLocalRelativePath(normalized) else {
            throw PlanStoreError.invalidPlanFolder(pointer.folder)
        }
        return normalized
    }

    /// Writes `<workspace>/.pre-plan` pointing at a committed plan folder.
    public static func writePointerFile(
        folder rawFolder: String,
        in workspace: URL,
        fileManager: FileManager = .default
    ) throws {
        guard let normalized = try normalizePlanFolder(rawFolder), !isLocalRelativePath(normalized) else {
            throw PlanStoreError.invalidPlanFolder(rawFolder)
        }
        let pointer = PlanPointer(folder: normalized)
        var data = try PlanJSON.makeEncoder().encode(pointer)
        data.append(0x0A)
        let url = pointerFileURL(for: workspace)
        try data.write(to: url, options: .atomic)
    }

    /// Removes `<workspace>/.pre-plan` if it exists. Returns `true` when a file was removed.
    @discardableResult
    public static func removePointerFileIfPresent(
        in workspace: URL,
        fileManager: FileManager = .default
    ) throws -> Bool {
        let url = pointerFileURL(for: workspace)
        guard fileManager.fileExists(atPath: url.path) else { return false }
        try fileManager.removeItem(at: url)
        return true
    }

    /// Reads `plan.folder` directly from `<workspace>/.pre/settings.json` (used by `pre-mcp` and
    /// standalone `PlanStore` callers that don't hold a `SettingsManager`).
    public static func workspaceConfiguredFolder(
        in workspace: URL,
        fileManager: FileManager = .default
    ) -> String? {
        let url = SettingsFile.workspaceURL(mainFolder: FileNode.canonical(workspace))
        guard fileManager.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let object = try? JSONC.parseObject(from: data),
              let value = object[SettingKey.planFolder.rawValue]?.stringValue
        else {
            return nil
        }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Resolves the active plan folder for `workspace`.
    ///
    /// Precedence:
    /// 1. Explicit workspace `plan.folder` (`configuredFolder`, or `.pre/settings.json` when `readWorkspaceSettings` is true).
    /// 2. Committed `<workspace>/.pre-plan` pointer file (for non-standard committed folders in fresh clones and worktrees).
    /// 3. Standard committed folders (`docs/plan`, `plan`) when `<workspace>/<folder>/plan.json` exists.
    /// 4. Optional `defaultFolder` (for example a global `plan.folder` default).
    /// 5. Default local plan at `<mainCheckout>/.pre/plan/`.
    public static func resolve(
        for workspace: URL,
        configuredFolder: String? = nil,
        defaultFolder: String? = nil,
        readWorkspaceSettings: Bool = true,
        fileManager: FileManager = .default
    ) throws -> ResolvedPlanLocation {
        let canonicalWorkspace = FileNode.canonical(workspace)
        let main = mainCheckout(for: canonicalWorkspace, fileManager: fileManager)

        let explicitRaw: String? = {
            if let configuredFolder {
                let trimmed = configuredFolder.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : trimmed
            }
            if readWorkspaceSettings {
                return workspaceConfiguredFolder(in: canonicalWorkspace, fileManager: fileManager)
            }
            return nil
        }()

        if let explicitRaw, let normalized = try normalizePlanFolder(explicitRaw) {
            return buildLocation(normalized: normalized, source: .setting, workspace: canonicalWorkspace, mainCheckout: main)
        }

        if let pointerFolder = try readPointerFile(in: canonicalWorkspace, fileManager: fileManager) {
            return buildLocation(normalized: pointerFolder, source: .pointerFile, workspace: canonicalWorkspace, mainCheckout: main)
        }

        for candidate in standardCommittedFolders {
            let dir = FileNode.canonical(canonicalWorkspace.appending(path: candidate, directoryHint: .isDirectory))
            let overview = dir.appending(path: PlanItemKey.overview.relativePath, directoryHint: .notDirectory)
            if fileManager.fileExists(atPath: overview.path) {
                return buildLocation(normalized: candidate, source: .standardFolder, workspace: canonicalWorkspace, mainCheckout: main)
            }
        }

        if let defaultFolder, let normalized = try normalizePlanFolder(defaultFolder) {
            return buildLocation(normalized: normalized, source: .setting, workspace: canonicalWorkspace, mainCheckout: main)
        }

        return buildLocation(normalized: defaultRelativePath, source: .defaultLocal, workspace: canonicalWorkspace, mainCheckout: main)
    }

    /// Resolves a destination folder entered by the user in Move Plan… (empty means default `.pre/plan`).
    public static func resolveTarget(
        relativePath raw: String,
        for workspace: URL,
        fileManager: FileManager = .default
    ) throws -> ResolvedPlanLocation {
        let canonicalWorkspace = FileNode.canonical(workspace)
        let main = mainCheckout(for: canonicalWorkspace, fileManager: fileManager)
        let normalized = try normalizePlanFolder(raw) ?? defaultRelativePath
        let source: ResolvedPlanLocation.Source = normalized == defaultRelativePath ? .defaultLocal : .setting
        return buildLocation(normalized: normalized, source: source, workspace: canonicalWorkspace, mainCheckout: main)
    }

    /// True when any disk event touches `<workspace>/.pre-plan` or a standard committed folder
    /// (`docs/plan`, `plan`), so switching Git branches or external writes trigger plan re-discovery.
    public static func affectsDiscovery(workspace: URL, events: [DiskEvent]) -> Bool {
        let canonicalWorkspace = FileNode.canonical(workspace)
        let pointer = pointerFileURL(for: canonicalWorkspace)
        let standards = standardCommittedFolders.map {
            FileNode.canonical(canonicalWorkspace.appending(path: $0, directoryHint: .isDirectory))
        }
        return events.contains { event in
            let url = FileNode.canonical(event.url)
            if url == pointer { return true }
            for dir in standards {
                if DiskChanges.url(url, isAtOrUnder: dir) { return true }
                if DiskChanges.url(dir, isAtOrUnder: url), event.isRenamed || event.mustRescan { return true }
            }
            return false
        }
    }

    private static func buildLocation(
        normalized: String,
        source: ResolvedPlanLocation.Source,
        workspace: URL,
        mainCheckout: URL
    ) -> ResolvedPlanLocation {
        if isLocalRelativePath(normalized) {
            let dir = FileNode.canonical(mainCheckout.appending(path: normalized, directoryHint: .isDirectory))
            return ResolvedPlanLocation(
                directory: dir,
                relativePath: normalized,
                isCommitted: false,
                source: source,
                preFolderMain: mainCheckout
            )
        }
        let dir = FileNode.canonical(workspace.appending(path: normalized, directoryHint: .isDirectory))
        return ResolvedPlanLocation(
            directory: dir,
            relativePath: normalized,
            isCommitted: true,
            source: source,
            preFolderMain: nil
        )
    }

    /// Validates a single-component plan item ID (for example `5b`, `19c`, `design`, `dec-1`).
    public static func validateID(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("."),
              trimmed.count <= 120
        else {
            throw PlanStoreError.invalidID(raw)
        }
        for scalar in trimmed.unicodeScalars {
            let allowed = (scalar.value >= 48 && scalar.value <= 57) // 0-9
                || (scalar.value >= 65 && scalar.value <= 90) // A-Z
                || (scalar.value >= 97 && scalar.value <= 122) // a-z
                || scalar == "-" || scalar == "_" || scalar == "."
            if !allowed {
                throw PlanStoreError.invalidID(raw)
            }
        }
        return trimmed
    }

    /// Validates and normalizes a workspace-relative linked doc path (for example `DESIGN.md`
    /// or `docs/archive/DESIGN-history.md`). Rejects absolute paths and `..` traversal.
    public static func normalizedDocPath(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
        guard !trimmed.isEmpty, !trimmed.hasPrefix("/"), !trimmed.contains("\0") else {
            throw PlanStoreError.invalidDocPath(raw)
        }
        let rawComponents = trimmed.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var cleaned: [String] = []
        for component in rawComponents {
            if component == "." { continue }
            if component == ".." { throw PlanStoreError.invalidDocPath(raw) }
            cleaned.append(component)
        }
        guard !cleaned.isEmpty else { throw PlanStoreError.invalidDocPath(raw) }
        return cleaned.joined(separator: "/")
    }
}

/// Structured, one-file-per-item JSON store for a project plan with typed operations and
/// in-memory session undo/redo (no persisted operation-log file).
public final class PlanStore {
    public static let schemaVersion = PlanJSON.schemaVersion

    private struct UndoRecord: Equatable {
        let operation: PlanOperation
        let actionTitle: String
        let before: PlanDocument
        let after: PlanDocument
        let touchedItems: Set<PlanItemKey>
    }

    public let planDirectory: URL
    /// When `planDirectory` lives inside `<main>/.pre/`, points to `<main>` so writes keep
    /// `.pre/.gitignore` consistent via `PreFolder.prepare`. `nil` for committed folders.
    public let preFolderMain: URL?
    /// Workspace root associated with this store, when opened via `workspace` (used to maintain `.pre-plan`).
    public let workspace: URL?
    /// Resolved location metadata when opened via `PlanStore.open(workspace:...)` or `init(workspace:)`.
    public let location: ResolvedPlanLocation?
    public var keepOutOfGit: Bool
    private let fileManager: FileManager

    public private(set) var document: PlanDocument?
    private var undoStack: [UndoRecord] = []
    private var redoStack: [UndoRecord] = []

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var undoCount: Int { undoStack.count }
    public var redoCount: Int { redoStack.count }
    public var undoActionTitle: String? { undoStack.last?.actionTitle }
    public var redoActionTitle: String? { redoStack.last?.actionTitle }

    /// Resolves the plan location for `workspace` (workspace setting → `.pre-plan` → standard
    /// committed folder → optional global default → local `<mainCheckout>/.pre/plan/`) and
    /// opens a `PlanStore` there.
    public static func open(
        workspace: URL,
        configuredFolder: String? = nil,
        defaultFolder: String? = nil,
        readWorkspaceSettings: Bool = true,
        keepOutOfGit: Bool = true,
        fileManager: FileManager = .default
    ) throws -> PlanStore {
        let resolved = try PlanLocation.resolve(
            for: workspace,
            configuredFolder: configuredFolder,
            defaultFolder: defaultFolder,
            readWorkspaceSettings: readWorkspaceSettings,
            fileManager: fileManager
        )
        return PlanStore(
            planDirectory: resolved.directory,
            preFolderMain: resolved.preFolderMain,
            workspace: workspace,
            location: resolved,
            keepOutOfGit: keepOutOfGit,
            fileManager: fileManager
        )
    }

    /// Opens the resolved plan store for `workspace` (falling back to `<mainCheckout>/.pre/plan/`
    /// if a settings/pointer file is malformed).
    public convenience init(workspace: URL, keepOutOfGit: Bool = true, fileManager: FileManager = .default) {
        if let resolved = try? PlanLocation.resolve(for: workspace, fileManager: fileManager) {
            self.init(
                planDirectory: resolved.directory,
                preFolderMain: resolved.preFolderMain,
                workspace: workspace,
                location: resolved,
                keepOutOfGit: keepOutOfGit,
                fileManager: fileManager
            )
        } else {
            let main = PlanLocation.mainCheckout(for: workspace, fileManager: fileManager)
            let dir = PreFolder.url(main: main).appending(path: PlanLocation.defaultFolderName, directoryHint: .isDirectory)
            let fallback = ResolvedPlanLocation(
                directory: dir,
                relativePath: PlanLocation.defaultRelativePath,
                isCommitted: false,
                source: .defaultLocal,
                preFolderMain: main
            )
            self.init(
                planDirectory: dir,
                preFolderMain: main,
                workspace: workspace,
                location: fallback,
                keepOutOfGit: keepOutOfGit,
                fileManager: fileManager
            )
        }
    }

    /// Opens a plan store at an explicit directory (local `.pre/plan/` or a committed folder).
    public init(
        planDirectory: URL,
        preFolderMain: URL? = nil,
        workspace: URL? = nil,
        location: ResolvedPlanLocation? = nil,
        keepOutOfGit: Bool = true,
        fileManager: FileManager = .default
    ) {
        self.planDirectory = FileNode.canonical(planDirectory)
        self.preFolderMain = preFolderMain.map(FileNode.canonical)
        self.workspace = workspace.map(FileNode.canonical)
        self.location = location
        self.keepOutOfGit = keepOutOfGit
        self.fileManager = fileManager
    }

    // MARK: Moving Between Local and Committed Folders (step 19i)

    /// Moves plan files (`plan.json`, `current-state.json`, `steps/`, `docs/`, `decisions/`,
    /// `questions/`, `log/`) from `source` to `toRelativePath` while leaving local-only state
    /// (`.pre/plan-local/`, `.pre/chats/`) in `.pre/`.
    ///
    /// Writes `<workspace>/.pre-plan` when moving to a non-standard committed folder so fresh
    /// clones and `pre-mcp` discover it without `.pre/settings.json`, and removes `.pre-plan`
    /// when moving to a standard committed folder (`docs/plan`, `plan`) or back to local `.pre/`.
    @discardableResult
    public static func movePlan(
        workspace: URL,
        from source: ResolvedPlanLocation,
        toRelativePath rawTarget: String,
        keepOutOfGit: Bool = true,
        fileManager: FileManager = .default
    ) throws -> PlanMoveResult {
        let canonicalWorkspace = FileNode.canonical(workspace)
        let target = try PlanLocation.resolveTarget(
            relativePath: rawTarget,
            for: canonicalWorkspace,
            fileManager: fileManager
        )

        let sourceOverview = source.directory.appending(path: PlanItemKey.overview.relativePath, directoryHint: .notDirectory)
        guard fileManager.fileExists(atPath: sourceOverview.path) else {
            throw PlanStoreError.noPlan
        }

        if source.directory == target.directory {
            let (wrote, removed) = try syncPointerFile(for: target, in: canonicalWorkspace, fileManager: fileManager)
            return PlanMoveResult(
                from: source,
                to: target,
                movedFiles: false,
                wrotePointerFile: wrote,
                removedPointerFile: removed
            )
        }

        if DiskChanges.url(target.directory, isAtOrUnder: source.directory)
            || DiskChanges.url(source.directory, isAtOrUnder: target.directory)
        {
            throw PlanStoreError.moveConflict("The destination folder cannot be inside or contain the current plan folder.")
        }

        for entry in PlanLocation.planEntryNames {
            let destEntry = target.directory.appending(path: entry)
            if fileManager.fileExists(atPath: destEntry.path) {
                throw PlanStoreError.destinationAlreadyHasPlan(target.relativePath)
            }
        }

        if let preMain = target.preFolderMain,
           DiskChanges.url(target.directory, isAtOrUnder: PreFolder.url(main: preMain))
        {
            _ = try PreFolder.prepare(main: preMain, keepOutOfGit: keepOutOfGit, fileManager: fileManager)
        }
        try fileManager.createDirectory(at: target.directory, withIntermediateDirectories: true)

        var moved: [String] = []
        do {
            for entry in PlanLocation.planEntryNames {
                let srcEntry = source.directory.appending(path: entry)
                guard fileManager.fileExists(atPath: srcEntry.path) else { continue }
                let destEntry = target.directory.appending(path: entry)
                try fileManager.moveItem(at: srcEntry, to: destEntry)
                moved.append(entry)
            }
        } catch {
            // Roll back partially moved entries so the plan is never split across two folders.
            for entry in moved.reversed() {
                let srcEntry = source.directory.appending(path: entry)
                let destEntry = target.directory.appending(path: entry)
                try? fileManager.moveItem(at: destEntry, to: srcEntry)
            }
            throw error
        }

        if let remaining = try? fileManager.contentsOfDirectory(atPath: source.directory.path),
           remaining.isEmpty
        {
            try? fileManager.removeItem(at: source.directory)
        }

        let (wrote, removed) = try syncPointerFile(for: target, in: canonicalWorkspace, fileManager: fileManager)
        try moveProposalsIfNeeded(
            workspace: canonicalWorkspace,
            from: source,
            to: target,
            keepOutOfGit: keepOutOfGit,
            fileManager: fileManager
        )
        return PlanMoveResult(
            from: source,
            to: target,
            movedFiles: !moved.isEmpty,
            wrotePointerFile: wrote,
            removedPointerFile: removed
        )
    }

    private static func moveProposalsIfNeeded(
        workspace: URL,
        from source: ResolvedPlanLocation,
        to target: ResolvedPlanLocation,
        keepOutOfGit: Bool,
        fileManager: FileManager
    ) throws {
        let sourceDir = PlanLocation.proposalsDirectory(for: workspace, planLocation: source, fileManager: fileManager)
        let targetDir = PlanLocation.proposalsDirectory(for: workspace, planLocation: target, fileManager: fileManager)
        guard sourceDir != targetDir else { return }
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: sourceDir.path, isDirectory: &isDir), isDir.boolValue else { return }
        let files = (try fileManager.contentsOfDirectory(at: sourceDir, includingPropertiesForKeys: nil))
            .filter { $0.pathExtension == "json" }
        guard !files.isEmpty else { return }
        let targetOwner = target.isCommitted
            ? workspace
            : PlanLocation.mainCheckout(for: workspace, fileManager: fileManager)
        _ = try PreFolder.prepare(main: targetOwner, keepOutOfGit: keepOutOfGit, fileManager: fileManager)
        try fileManager.createDirectory(at: targetDir, withIntermediateDirectories: true)
        for file in files {
            let dest = targetDir.appending(path: file.lastPathComponent, directoryHint: .notDirectory)
            if !fileManager.fileExists(atPath: dest.path) {
                try fileManager.moveItem(at: file, to: dest)
            }
        }
    }

    private static func syncPointerFile(
        for target: ResolvedPlanLocation,
        in workspace: URL,
        fileManager: FileManager
    ) throws -> (wrote: Bool, removed: Bool) {
        if target.isCommitted && !PlanLocation.isStandardCommittedFolder(target.relativePath) {
            try PlanLocation.writePointerFile(folder: target.relativePath, in: workspace, fileManager: fileManager)
            return (true, false)
        } else {
            let removed = try PlanLocation.removePointerFileIfPresent(in: workspace, fileManager: fileManager)
            return (false, removed)
        }
    }

    // MARK: Reading

    /// Loads the plan from `directory`, returning `nil` when `plan.json` does not exist.
    public static func load(from directory: URL, fileManager: FileManager = .default) throws -> PlanDocument? {
        let root = FileNode.canonical(directory)
        let overviewURL = root.appending(path: PlanItemKey.overview.relativePath, directoryHint: .notDirectory)
        guard fileManager.fileExists(atPath: overviewURL.path) else { return nil }

        let decoder = PlanJSON.makeDecoder()
        let overview: PlanOverview = try decodeFile(overviewURL, relativePath: PlanItemKey.overview.relativePath, decoder: decoder)
        try validateSchema(overview.schemaVersion, file: PlanItemKey.overview.relativePath)

        let currentStateURL = root.appending(path: PlanItemKey.currentState.relativePath, directoryHint: .notDirectory)
        let currentState: PlanCurrentState
        if fileManager.fileExists(atPath: currentStateURL.path) {
            currentState = try decodeFile(currentStateURL, relativePath: PlanItemKey.currentState.relativePath, decoder: decoder)
            try validateSchema(currentState.schemaVersion, file: PlanItemKey.currentState.relativePath)
        } else {
            currentState = PlanCurrentState(updatedAt: overview.updatedAt, updatedBy: overview.updatedBy)
        }

        let steps: [PlanStep] = try loadCollection(
            subfolder: "steps",
            in: root,
            decoder: decoder,
            fileManager: fileManager,
            schemaVersion: \.schemaVersion
        )
        let docs: [PlanDoc] = try loadCollection(
            subfolder: "docs",
            in: root,
            decoder: decoder,
            fileManager: fileManager,
            schemaVersion: \.schemaVersion
        )
        let decisions: [PlanDecision] = try loadCollection(
            subfolder: "decisions",
            in: root,
            decoder: decoder,
            fileManager: fileManager,
            schemaVersion: \.schemaVersion
        )
        let openQuestions: [PlanOpenQuestion] = try loadCollection(
            subfolder: "questions",
            in: root,
            decoder: decoder,
            fileManager: fileManager,
            schemaVersion: \.schemaVersion
        )
        let logEntries: [PlanLogEntry] = try loadCollection(
            subfolder: "log",
            in: root,
            decoder: decoder,
            fileManager: fileManager,
            schemaVersion: \.schemaVersion
        )

        return PlanDocument(
            overview: overview,
            currentState: currentState,
            steps: steps,
            docs: docs,
            decisions: decisions,
            openQuestions: openQuestions,
            logEntries: logEntries
        )
    }

    /// Reloads from disk. Returns `false` and keeps the in-memory undo stack intact when the
    /// on-disk content matches the current in-memory snapshot (for example after our own write).
    /// Returns `true` and clears session undo/redo when an outside change is detected.
    @discardableResult
    public func reload() throws -> Bool {
        let loaded = try Self.load(from: planDirectory, fileManager: fileManager)
        guard loaded != document else { return false }
        document = loaded
        undoStack.removeAll()
        redoStack.removeAll()
        return true
    }

    // MARK: Creating, Mutating, Undo / Redo, Deleting

    @discardableResult
    public func createPlan(
        goal: String,
        intent: String = "",
        actor: PlanActor = .human,
        at rawNow: Date = Date()
    ) throws -> PlanDocument {
        let overviewURL = fileURL(for: .overview)
        if document != nil || fileManager.fileExists(atPath: overviewURL.path) {
            throw PlanStoreError.planAlreadyExists
        }
        let now = PlanJSON.normalizeDate(rawNow)
        let overview = PlanOverview(goal: goal, intent: intent, updatedAt: now, updatedBy: actor)
        let currentState = PlanCurrentState(updatedAt: now, updatedBy: actor)
        let created = PlanDocument(overview: overview, currentState: currentState)

        try prepareRootFolder()
        try sync(items: [.overview, .currentState], from: created)
        if let workspace, let location,
           location.isCommitted && !PlanLocation.isStandardCommittedFolder(location.relativePath)
        {
            try PlanLocation.writePointerFile(folder: location.relativePath, in: workspace, fileManager: fileManager)
        }
        document = created
        undoStack.removeAll()
        redoStack.removeAll()
        return created
    }

    @discardableResult
    public func apply(
        _ operation: PlanOperation,
        actor: PlanActor = .human,
        at now: Date = Date()
    ) throws -> PlanMutation {
        try apply([operation], label: operation.actionTitle, actor: actor, at: now)
    }

    /// Applies one or more operations atomically as a single in-memory undo step and a single
    /// minimal set of file writes.
    @discardableResult
    public func apply(
        _ operations: [PlanOperation],
        label: String? = nil,
        actor: PlanActor = .human,
        at now: Date = Date()
    ) throws -> PlanMutation {
        guard let initial = document else { throw PlanStoreError.noPlan }
        guard let first = operations.first else {
            return PlanMutation(document: initial, touchedItems: [])
        }
        var working = initial
        var touched: Set<PlanItemKey> = []
        var lastCreatedID: String?
        for operation in operations {
            let stepMutation = try PlanOperationEngine.apply(operation, to: working, actor: actor, at: now)
            working = stepMutation.document
            touched.formUnion(stepMutation.touchedItems)
            if let createdID = stepMutation.createdID {
                lastCreatedID = createdID
            }
        }
        let mutation = PlanMutation(document: working, touchedItems: touched, createdID: lastCreatedID)
        guard mutation.didChange else { return mutation }

        try prepareRootFolder()
        try sync(items: mutation.touchedItems, from: mutation.document)

        undoStack.append(UndoRecord(
            operation: first,
            actionTitle: label ?? first.actionTitle,
            before: initial,
            after: mutation.document,
            touchedItems: mutation.touchedItems
        ))
        redoStack.removeAll()
        document = mutation.document
        return mutation
    }

    @discardableResult
    public func undo() throws -> PlanOperation? {
        guard let record = undoStack.popLast() else { return nil }
        try prepareRootFolder()
        try sync(items: record.touchedItems, from: record.before)
        document = record.before
        redoStack.append(record)
        return record.operation
    }

    @discardableResult
    public func redo() throws -> PlanOperation? {
        guard let record = redoStack.popLast() else { return nil }
        try prepareRootFolder()
        try sync(items: record.touchedItems, from: record.after)
        document = record.after
        undoStack.append(record)
        return record.operation
    }

    /// Moves the active plan's files into `.pre/plan-archive/<date-slug>/`, writes a readable
    /// `PLAN.md` summary alongside them, removes `.pre-plan` if it pointed to this plan, and
    /// clears the active plan so the workspace can start a fresh one.
    @discardableResult
    public func archivePlan(at now: Date = Date()) throws -> PlanArchiveResult {
        let snapshot: PlanDocument
        if let current = document {
            snapshot = current
        } else if let loaded = try Self.load(from: planDirectory, fileManager: fileManager) {
            snapshot = loaded
        } else {
            throw PlanStoreError.noPlan
        }

        let archiveOwner = preFolderMain ?? workspace.map { PlanLocation.mainCheckout(for: $0, fileManager: fileManager) }
        let archiveRoot: URL
        if let archiveOwner {
            _ = try PreFolder.prepare(main: archiveOwner, keepOutOfGit: keepOutOfGit, fileManager: fileManager)
            archiveRoot = PreFolder.url(main: archiveOwner).appending(path: PlanLocation.archiveFolderName, directoryHint: .isDirectory)
        } else {
            archiveRoot = planDirectory.deletingLastPathComponent().appending(path: PlanLocation.archiveFolderName, directoryHint: .isDirectory)
        }

        let baseName = "\(PlanJSON.isoCalendarDate(now))-\(PlanMarkdownExporter.folderSlug(for: snapshot.overview.goal))"
        var folderName = baseName
        var suffix = 2
        while fileManager.fileExists(atPath: archiveRoot.appending(path: folderName, directoryHint: .isDirectory).path) {
            folderName = "\(baseName)-\(suffix)"
            suffix += 1
        }
        let archiveDirectory = archiveRoot.appending(path: folderName, directoryHint: .isDirectory)
        try fileManager.createDirectory(at: archiveDirectory, withIntermediateDirectories: true)

        var moved: [(source: URL, destination: URL)] = []
        do {
            for file in [PlanItemKey.overview.relativePath, PlanItemKey.currentState.relativePath] {
                let src = planDirectory.appending(path: file, directoryHint: .notDirectory)
                guard fileManager.fileExists(atPath: src.path) else { continue }
                let dest = archiveDirectory.appending(path: file, directoryHint: .notDirectory)
                try fileManager.moveItem(at: src, to: dest)
                moved.append((src, dest))
            }
            for subfolder in PlanLocation.planCollectionSubfolders {
                let srcDir = planDirectory.appending(path: subfolder, directoryHint: .isDirectory)
                var isDir: ObjCBool = false
                guard fileManager.fileExists(atPath: srcDir.path, isDirectory: &isDir), isDir.boolValue else { continue }
                let jsonFiles = (try fileManager.contentsOfDirectory(at: srcDir, includingPropertiesForKeys: nil))
                    .filter { $0.pathExtension == "json" }
                guard !jsonFiles.isEmpty else { continue }
                let destDir = archiveDirectory.appending(path: subfolder, directoryHint: .isDirectory)
                try fileManager.createDirectory(at: destDir, withIntermediateDirectories: true)
                for child in jsonFiles {
                    let dest = destDir.appending(path: child.lastPathComponent, directoryHint: .notDirectory)
                    try fileManager.moveItem(at: child, to: dest)
                    moved.append((child, dest))
                }
            }
            let summaryURL = archiveDirectory.appending(path: "PLAN.md", directoryHint: .notDirectory)
            let markdown = PlanMarkdownExporter.render(snapshot, archivedAt: now)
            try Data(markdown.utf8).write(to: summaryURL, options: .atomic)
        } catch {
            for pair in moved.reversed() {
                try? fileManager.moveItem(at: pair.destination, to: pair.source)
            }
            try? fileManager.removeItem(at: archiveDirectory)
            throw error
        }

        for subfolder in PlanLocation.planCollectionSubfolders {
            let srcDir = planDirectory.appending(path: subfolder, directoryHint: .isDirectory)
            if let remaining = try? fileManager.contentsOfDirectory(atPath: srcDir.path), remaining.isEmpty {
                try? fileManager.removeItem(at: srcDir)
            }
        }
        if let remaining = try? fileManager.contentsOfDirectory(atPath: planDirectory.path), remaining.isEmpty {
            try? fileManager.removeItem(at: planDirectory)
        }

        var removedPointer = false
        if let workspace, let location, location.isCommitted,
           let pointed = try? PlanLocation.readPointerFile(in: workspace, fileManager: fileManager),
           pointed == location.relativePath
        {
            removedPointer = (try? PlanLocation.removePointerFileIfPresent(in: workspace, fileManager: fileManager)) ?? false
        }

        document = nil
        undoStack.removeAll()
        redoStack.removeAll()

        return PlanArchiveResult(
            archiveDirectory: archiveDirectory,
            relativePath: ".pre/\(PlanLocation.archiveFolderName)/\(folderName)",
            summaryURL: archiveDirectory.appending(path: "PLAN.md", directoryHint: .notDirectory),
            removedPointerFile: removedPointer
        )
    }

    public func deletePlan() throws {
        if fileManager.fileExists(atPath: planDirectory.path) {
            for file in [PlanItemKey.overview.relativePath, PlanItemKey.currentState.relativePath] {
                let url = planDirectory.appending(path: file, directoryHint: .notDirectory)
                if fileManager.fileExists(atPath: url.path) {
                    try fileManager.removeItem(at: url)
                }
            }
            for subfolder in PlanLocation.planCollectionSubfolders {
                let dir = planDirectory.appending(path: subfolder, directoryHint: .isDirectory)
                var isDir: ObjCBool = false
                guard fileManager.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { continue }
                let children = try fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
                for child in children where child.pathExtension == "json" {
                    try fileManager.removeItem(at: child)
                }
                if let remaining = try? fileManager.contentsOfDirectory(atPath: dir.path), remaining.isEmpty {
                    try fileManager.removeItem(at: dir)
                }
            }
            if let remaining = try? fileManager.contentsOfDirectory(atPath: planDirectory.path), remaining.isEmpty {
                try? fileManager.removeItem(at: planDirectory)
            }
        }
        if let workspace, let location, location.isCommitted,
           let pointed = try? PlanLocation.readPointerFile(in: workspace, fileManager: fileManager),
           pointed == location.relativePath
        {
            _ = try? PlanLocation.removePointerFileIfPresent(in: workspace, fileManager: fileManager)
        }
        document = nil
        undoStack.removeAll()
        redoStack.removeAll()
    }

    public func fileURL(for key: PlanItemKey) -> URL {
        planDirectory.appending(path: key.relativePath, directoryHint: .notDirectory)
    }

    // MARK: Persistence Helpers

    private func prepareRootFolder() throws {
        if let preFolderMain, DiskChanges.url(planDirectory, isAtOrUnder: PreFolder.url(main: preFolderMain)) {
            _ = try PreFolder.prepare(main: preFolderMain, keepOutOfGit: keepOutOfGit, fileManager: fileManager)
        }
        try fileManager.createDirectory(at: planDirectory, withIntermediateDirectories: true)
    }

    private func sync(items: Set<PlanItemKey>, from target: PlanDocument) throws {
        let encoder = PlanJSON.makeEncoder()
        for key in items {
            let url = fileURL(for: key)
            switch key {
            case .overview:
                try writeJSON(target.overview, to: url, encoder: encoder)
            case .currentState:
                try writeJSON(target.currentState, to: url, encoder: encoder)
            case let .step(id):
                if let item = target.step(id: id) {
                    try writeJSON(item, to: url, encoder: encoder)
                } else {
                    try removeIfPresent(url)
                }
            case let .doc(id):
                if let item = target.doc(id: id) {
                    try writeJSON(item, to: url, encoder: encoder)
                } else {
                    try removeIfPresent(url)
                }
            case let .decision(id):
                if let item = target.decision(id: id) {
                    try writeJSON(item, to: url, encoder: encoder)
                } else {
                    try removeIfPresent(url)
                }
            case let .openQuestion(id):
                if let item = target.openQuestion(id: id) {
                    try writeJSON(item, to: url, encoder: encoder)
                } else {
                    try removeIfPresent(url)
                }
            case let .logEntry(id):
                if let item = target.logEntry(id: id) {
                    try writeJSON(item, to: url, encoder: encoder)
                } else {
                    try removeIfPresent(url)
                }
            }
        }
    }

    private func writeJSON<T: Encodable>(_ value: T, to url: URL, encoder: JSONEncoder) throws {
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var data = try encoder.encode(value)
        data.append(0x0A) // trailing newline for clean Git diffs
        try data.write(to: url, options: .atomic)
    }

    private func removeIfPresent(_ url: URL) throws {
        if fileManager.fileExists(atPath: url.path) {
            try fileManager.removeItem(at: url)
        }
    }

    private static func validateSchema(_ found: Int, file: String) throws {
        guard found == PlanJSON.schemaVersion else {
            throw PlanStoreError.unsupportedSchemaVersion(
                found: found,
                expected: PlanJSON.schemaVersion,
                file: file
            )
        }
    }

    private static func decodeFile<T: Decodable>(_ url: URL, relativePath: String, decoder: JSONDecoder) throws -> T {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw PlanStoreError.corruptFile(path: relativePath, detail: error.localizedDescription)
        }
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw PlanStoreError.corruptFile(path: relativePath, detail: error.localizedDescription)
        }
    }

    private static func loadCollection<T: Decodable>(
        subfolder: String,
        in root: URL,
        decoder: JSONDecoder,
        fileManager: FileManager,
        schemaVersion: KeyPath<T, Int>
    ) throws -> [T] {
        let dir = root.appending(path: subfolder, directoryHint: .isDirectory)
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else {
            return []
        }
        let files = (try fileManager.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var items: [T] = []
        items.reserveCapacity(files.count)
        for file in files {
            let relative = "\(subfolder)/\(file.lastPathComponent)"
            let decoded: T = try decodeFile(file, relativePath: relative, decoder: decoder)
            try validateSchema(decoded[keyPath: schemaVersion], file: relative)
            items.append(decoded)
        }
        return items
    }
}

/// Watches a plan folder (even before it exists, or across a linked worktree into the main
/// checkout's `.pre/plan/`) and notifies the main actor whenever relevant files change.
public final class PlanFolderWatcher: @unchecked Sendable {
    public let planDirectory: URL
    public let watchedAnchor: URL
    private var watcher: FolderWatcher?

    public init?(
        planDirectory: URL,
        latency: TimeInterval = 0.1,
        fileManager: FileManager = .default,
        onChange: @escaping @MainActor () -> Void
    ) {
        let canonicalPlan = FileNode.canonical(planDirectory)
        guard let anchor = Self.nearestExistingParent(of: canonicalPlan, fileManager: fileManager) else {
            return nil
        }
        self.planDirectory = canonicalPlan
        self.watchedAnchor = anchor
        self.watcher = FolderWatcher(folders: [anchor], latency: latency) { events in
            if Self.affects(planDirectory: canonicalPlan, events: events) {
                onChange()
            }
        }
        if self.watcher == nil { return nil }
    }

    deinit { stop() }

    public func stop() {
        watcher?.stop()
        watcher = nil
    }

    /// True when any FSEvent touches `planDirectory` itself, a file beneath it, or an ancestor
    /// undergoing a rename/rescan.
    public static func affects(planDirectory: URL, events: [DiskEvent]) -> Bool {
        let canonicalPlan = FileNode.canonical(planDirectory)
        return events.contains { event in
            let eventURL = FileNode.canonical(event.url)
            if DiskChanges.url(eventURL, isAtOrUnder: canonicalPlan) {
                return true
            }
            if DiskChanges.url(canonicalPlan, isAtOrUnder: eventURL), event.isRenamed || event.mustRescan {
                return true
            }
            return false
        }
    }

    private static func nearestExistingParent(of planDirectory: URL, fileManager: FileManager) -> URL? {
        // Watch the parent (or nearest existing ancestor above it) so creating, editing, or
        // deleting `planDirectory` itself all fire events on the same FSEvent stream.
        var current = FileNode.canonical(planDirectory.deletingLastPathComponent())
        while true {
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: current.path, isDirectory: &isDir), isDir.boolValue {
                return current
            }
            let parent = FileNode.canonical(current.deletingLastPathComponent())
            if parent == current { return nil }
            current = parent
        }
    }
}
