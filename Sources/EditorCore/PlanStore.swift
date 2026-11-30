import Foundation

/// Resolves where a workspace's plan and local-only plan state live, and validates item IDs and paths.
public enum PlanLocation {
    public static let defaultFolderName = "plan"
    public static let localStateFolderName = "plan-local"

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

    /// Opens the default local plan store for `workspace` (resolving linked Git worktrees to
    /// their main checkout's `.pre/plan/`).
    public convenience init(workspace: URL, keepOutOfGit: Bool = true, fileManager: FileManager = .default) {
        let main = PlanLocation.mainCheckout(for: workspace, fileManager: fileManager)
        let dir = PreFolder.url(main: main).appending(path: PlanLocation.defaultFolderName, directoryHint: .isDirectory)
        self.init(planDirectory: dir, preFolderMain: main, keepOutOfGit: keepOutOfGit, fileManager: fileManager)
    }

    /// Opens a plan store at an explicit directory (local `.pre/plan/` or a committed folder).
    public init(
        planDirectory: URL,
        preFolderMain: URL? = nil,
        keepOutOfGit: Bool = true,
        fileManager: FileManager = .default
    ) {
        self.planDirectory = FileNode.canonical(planDirectory)
        self.preFolderMain = preFolderMain.map(FileNode.canonical)
        self.keepOutOfGit = keepOutOfGit
        self.fileManager = fileManager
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

    public func deletePlan() throws {
        if fileManager.fileExists(atPath: planDirectory.path) {
            try fileManager.removeItem(at: planDirectory)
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
