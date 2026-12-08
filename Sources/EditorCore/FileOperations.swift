import Foundation

/// Errors reported for workspace file operations (New File, New Folder, Rename, Duplicate,
/// Move to Trash, and their undo/redo counterparts).
public enum FileOperationError: LocalizedError, Equatable, Sendable {
    case emptyName
    case invalidName(String)
    case alreadyExists(String)
    case notFound(String)
    case cannotModifyRoot
    case outsideWorkspace
    case trashUnavailable
    case underlying(String)

    public var errorDescription: String? {
        switch self {
        case .emptyName:
            "Enter a name."
        case let .invalidName(name):
            "“\(name)” isn’t a valid file or folder name."
        case let .alreadyExists(name):
            "“\(name)” already exists."
        case let .notFound(name):
            "“\(name)” could not be found."
        case .cannotModifyRoot:
            "A workspace root folder can’t be modified here."
        case .outsideWorkspace:
            "The destination must stay inside the workspace folder."
        case .trashUnavailable:
            "Couldn’t locate the trashed item."
        case let .underlying(message):
            message
        }
    }
}

/// Undoable file operation recorded in `FileOperationUndoStack`.
public enum FileOperationRecord: Equatable, Sendable {
    case createFile(url: URL, createdRoot: URL)
    case createFolder(url: URL, createdRoot: URL)
    case rename(from: URL, to: URL)
    case move(from: URL, to: URL)
    case copy(source: URL, destination: URL)
    case duplicate(source: URL, copy: URL)
    case trash(original: URL, trashed: URL)

    public var undoTitle: String {
        switch self {
        case let .createFile(url, _): "Undo New File “\(url.lastPathComponent)”"
        case let .createFolder(url, _): "Undo New Folder “\(url.lastPathComponent)”"
        case let .rename(_, to): "Undo Rename “\(to.lastPathComponent)”"
        case let .move(_, to): "Undo Move “\(to.lastPathComponent)”"
        case let .copy(_, destination): "Undo Paste “\(destination.lastPathComponent)”"
        case let .duplicate(_, copy): "Undo Duplicate “\(copy.lastPathComponent)”"
        case let .trash(original, _): "Undo Move “\(original.lastPathComponent)” to Trash"
        }
    }
}

/// Redo counterpart produced when undoing a `FileOperationRecord`.
public enum FileOperationRedo: Equatable, Sendable {
    case restoreCreatedFile(url: URL, createdRoot: URL, trashed: URL)
    case restoreCreatedFolder(url: URL, createdRoot: URL, trashed: URL)
    case rename(from: URL, to: URL)
    case move(from: URL, to: URL)
    case restoreCopy(source: URL, destination: URL, trashed: URL)
    case restoreDuplicate(source: URL, copy: URL, trashed: URL)
    case trash(original: URL)

    public var redoTitle: String {
        switch self {
        case let .restoreCreatedFile(url, _, _): "Redo New File “\(url.lastPathComponent)”"
        case let .restoreCreatedFolder(url, _, _): "Redo New Folder “\(url.lastPathComponent)”"
        case let .rename(from, _): "Redo Rename “\(from.lastPathComponent)”"
        case let .move(from, _): "Redo Move “\(from.lastPathComponent)”"
        case let .restoreCopy(_, destination, _): "Redo Paste “\(destination.lastPathComponent)”"
        case let .restoreDuplicate(_, copy, _): "Redo Duplicate “\(copy.lastPathComponent)”"
        case let .trash(original): "Redo Move “\(original.lastPathComponent)” to Trash"
        }
    }
}

/// Result of applying an undo or redo step on disk, carrying the explorer/buffer sync payload.
public struct FileOperationSync: Equatable, Sendable {
    public var changes: DiskChanges
    public var removedURL: URL?
    public var focusURL: URL?
    public var openURL: URL?

    public init(changes: DiskChanges, removedURL: URL? = nil, focusURL: URL? = nil, openURL: URL? = nil) {
        self.changes = changes
        self.removedURL = removedURL
        self.focusURL = focusURL
        self.openURL = openURL
    }
}

/// Per-window undo/redo stack for workspace file operations.
public struct FileOperationUndoStack: Equatable, Sendable {
    public private(set) var undoItems: [FileOperationRecord] = []
    public private(set) var redoItems: [FileOperationRedo] = []
    public let limit: Int

    public init(limit: Int = 50) {
        self.limit = max(1, limit)
    }

    public var canUndo: Bool { !undoItems.isEmpty }
    public var canRedo: Bool { !redoItems.isEmpty }
    public var undoTitle: String? { undoItems.last?.undoTitle }
    public var redoTitle: String? { redoItems.last?.redoTitle }

    public mutating func record(_ item: FileOperationRecord) {
        undoItems.append(item)
        if undoItems.count > limit {
            undoItems.removeFirst(undoItems.count - limit)
        }
        redoItems.removeAll()
    }

    public mutating func popUndo() -> FileOperationRecord? {
        undoItems.popLast()
    }

    public mutating func pushUndo(_ item: FileOperationRecord) {
        undoItems.append(item)
        if undoItems.count > limit {
            undoItems.removeFirst(undoItems.count - limit)
        }
    }

    public mutating func popRedo() -> FileOperationRedo? {
        redoItems.popLast()
    }

    public mutating func pushRedo(_ item: FileOperationRedo) {
        redoItems.append(item)
        if redoItems.count > limit {
            redoItems.removeFirst(redoItems.count - limit)
        }
    }

    public mutating func clear() {
        undoItems.removeAll()
        redoItems.removeAll()
    }
}

/// Pure validation, naming and disk execution helpers for explorer and workspace file operations.
public enum FileOperations {
    /// Validates a user-entered file or folder name (or relative subpath when `allowSubpaths` is true).
    public static func validateName(_ raw: String, allowSubpaths: Bool) -> Result<String, FileOperationError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.emptyName) }
        guard !trimmed.contains("\0"), !trimmed.contains(":") else {
            return .failure(.invalidName(trimmed))
        }
        if !allowSubpaths {
            guard !trimmed.contains("/"), trimmed != ".", trimmed != ".." else {
                return .failure(.invalidName(trimmed))
            }
            return .success(trimmed)
        }
        let segments = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        guard segments.allSatisfy({ segment in
            !segment.isEmpty && segment != "." && segment != ".."
        }) else {
            return .failure(.invalidName(trimmed))
        }
        return .success(trimmed)
    }

    /// Finder-style initial selection range when renaming `name`: selects the stem before the
    /// final extension for regular files (not dotfiles like `.gitignore`), or the full name for folders.
    public static func renameSelectionRange(for name: String, isDirectory: Bool) -> NSRange {
        let ns = name as NSString
        guard !isDirectory else { return NSRange(location: 0, length: ns.length) }
        let dot = ns.range(of: ".", options: .backwards)
        guard dot.location != NSNotFound, dot.location > 0 else {
            return NSRange(location: 0, length: ns.length)
        }
        return NSRange(location: 0, length: dot.location)
    }

    /// Finder-style duplicate destination URL in the same parent folder:
    /// `foo.swift` -> `foo copy.swift` -> `foo copy 2.swift`, `Sources` -> `Sources copy`.
    public static func duplicateURL(for source: URL, fileManager: FileManager = .default) -> URL {
        let source = FileNode.canonical(source)
        let parent = source.deletingLastPathComponent()
        let name = source.lastPathComponent
        let isDirectory = isNonPackageDirectory(source, fileManager: fileManager)
        let (stem, ext) = splitName(name, isDirectory: isDirectory)
        let (baseStem, startIndex) = parseCopyStem(stem)

        var candidateIndex = startIndex
        while true {
            let suffix = candidateIndex <= 1 ? " copy" : " copy \(candidateIndex)"
            let candidateName = ext.isEmpty ? "\(baseStem)\(suffix)" : "\(baseStem)\(suffix).\(ext)"
            let candidate = FileNode.canonical(parent.appending(path: candidateName, directoryHint: .notDirectory))
            if !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
            candidateIndex += 1
        }
    }

    /// Creates an empty file (and any missing intermediate directories under `folder`).
    /// Returns both the created file URL and the highest newly created path under `folder`
    /// so Undo removes any intermediate directories created for this operation.
    public static func createFile(named rawName: String, in folder: URL,
                                  fileManager: FileManager = .default) throws -> (url: URL, createdRoot: URL) {
        let relative = try validateName(rawName, allowSubpaths: true).get()
        let folder = FileNode.canonical(folder)
        let (destination, createdRoot) = try resolveCreationTarget(relative: relative, in: folder, fileManager: fileManager)
        let parent = destination.deletingLastPathComponent()
        do {
            if !fileManager.fileExists(atPath: parent.path) {
                try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
            }
            try Data().write(to: destination, options: .withoutOverwriting)
        } catch {
            throw FileOperationError.underlying(error.localizedDescription)
        }
        return (destination, createdRoot)
    }

    /// Creates a new directory (and any missing intermediate directories under `folder`).
    public static func createFolder(named rawName: String, in folder: URL,
                                    fileManager: FileManager = .default) throws -> (url: URL, createdRoot: URL) {
        let relative = try validateName(rawName, allowSubpaths: true).get()
        let folder = FileNode.canonical(folder)
        let (destination, createdRoot) = try resolveCreationTarget(relative: relative, in: folder, fileManager: fileManager)
        do {
            try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
        } catch {
            throw FileOperationError.underlying(error.localizedDescription)
        }
        return (destination, createdRoot)
    }

    /// Renames `source` within its parent directory, handling case-only renames on case-insensitive APFS.
    public static func rename(from source: URL, to rawName: String,
                              fileManager: FileManager = .default) throws -> URL {
        let newName = try validateName(rawName, allowSubpaths: false).get()
        let source = FileNode.canonical(source)
        guard fileManager.fileExists(atPath: source.path) else {
            throw FileOperationError.notFound(source.lastPathComponent)
        }
        if source.lastPathComponent == newName {
            return source
        }
        let destination = FileNode.canonical(
            source.deletingLastPathComponent().appending(path: newName, directoryHint: .notDirectory)
        )
        if fileManager.fileExists(atPath: destination.path), !isSameFile(source, destination) {
            throw FileOperationError.alreadyExists(newName)
        }
        do {
            try fileManager.moveItem(at: source, to: destination)
        } catch {
            throw FileOperationError.underlying(error.localizedDescription)
        }
        return destination
    }

    /// Finder-style copy destination URL in `folder`: uses `source.lastPathComponent` if free,
    /// otherwise appends ` copy`, ` copy 2`, … before the extension.
    public static func copyDestinationURL(for source: URL, in folder: URL,
                                          fileManager: FileManager = .default) -> URL {
        let source = FileNode.canonical(source)
        let folder = FileNode.canonical(folder)
        let name = source.lastPathComponent
        let direct = FileNode.canonical(folder.appending(path: name, directoryHint: .notDirectory))
        if !fileManager.fileExists(atPath: direct.path) {
            return direct
        }
        let isDirectory = isNonPackageDirectory(source, fileManager: fileManager)
        let (stem, ext) = splitName(name, isDirectory: isDirectory)
        let (baseStem, startIndex) = parseCopyStem(stem)

        var candidateIndex = startIndex
        while true {
            let suffix = candidateIndex <= 1 ? " copy" : " copy \(candidateIndex)"
            let candidateName = ext.isEmpty ? "\(baseStem)\(suffix)" : "\(baseStem)\(suffix).\(ext)"
            let candidate = FileNode.canonical(folder.appending(path: candidateName, directoryHint: .notDirectory))
            if !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
            candidateIndex += 1
        }
    }

    /// Copies `source` into `folder`, using Finder-style copy naming if the name already exists.
    public static func copy(from source: URL, into folder: URL,
                            fileManager: FileManager = .default) throws -> URL {
        let source = FileNode.canonical(source)
        let folder = FileNode.canonical(folder)
        guard fileManager.fileExists(atPath: source.path) else {
            throw FileOperationError.notFound(source.lastPathComponent)
        }
        guard !DiskChanges.url(folder, isAtOrUnder: source) else {
            throw FileOperationError.underlying("Can’t copy “\(source.lastPathComponent)” into itself.")
        }
        let destination = copyDestinationURL(for: source, in: folder, fileManager: fileManager)
        do {
            try fileManager.copyItem(at: source, to: destination)
        } catch {
            throw FileOperationError.underlying(error.localizedDescription)
        }
        return destination
    }

    /// Moves `source` into `folder` (refusing to overwrite an existing item or move a folder into itself).
    public static func move(from source: URL, into folder: URL,
                            fileManager: FileManager = .default) throws -> URL {
        let source = FileNode.canonical(source)
        let folder = FileNode.canonical(folder)
        guard fileManager.fileExists(atPath: source.path) else {
            throw FileOperationError.notFound(source.lastPathComponent)
        }
        guard !DiskChanges.url(folder, isAtOrUnder: source) else {
            throw FileOperationError.underlying("Can’t move “\(source.lastPathComponent)” into itself.")
        }
        let destination = FileNode.canonical(folder.appending(path: source.lastPathComponent, directoryHint: .notDirectory))
        if destination == source { return source }
        guard !fileManager.fileExists(atPath: destination.path) else {
            throw FileOperationError.alreadyExists(source.lastPathComponent)
        }
        do {
            try fileManager.moveItem(at: source, to: destination)
        } catch {
            throw FileOperationError.underlying(error.localizedDescription)
        }
        return destination
    }

    /// Duplicates `source` into the same parent folder using Finder-style copy naming.
    public static func duplicate(at source: URL, fileManager: FileManager = .default) throws -> URL {
        let source = FileNode.canonical(source)
        guard fileManager.fileExists(atPath: source.path) else {
            throw FileOperationError.notFound(source.lastPathComponent)
        }
        let destination = duplicateURL(for: source, fileManager: fileManager)
        do {
            try fileManager.copyItem(at: source, to: destination)
        } catch {
            throw FileOperationError.underlying(error.localizedDescription)
        }
        return destination
    }

    /// Moves `source` to the user's Trash and returns its resulting URL inside Trash.
    public static func moveToTrash(at source: URL, fileManager: FileManager = .default) throws -> URL {
        let source = FileNode.canonical(source)
        guard fileManager.fileExists(atPath: source.path) else {
            throw FileOperationError.notFound(source.lastPathComponent)
        }
        var resulting: NSURL?
        do {
            try fileManager.trashItem(at: source, resultingItemURL: &resulting)
        } catch {
            throw FileOperationError.underlying(error.localizedDescription)
        }
        guard let trashed = resulting as URL? else {
            throw FileOperationError.trashUnavailable
        }
        return FileNode.canonical(trashed)
    }

    /// Restores a previously trashed item back to `original`, refusing to overwrite an existing item.
    public static func restoreFromTrash(trashed: URL, to original: URL,
                                        fileManager: FileManager = .default) throws {
        let trashed = FileNode.canonical(trashed)
        let original = FileNode.canonical(original)
        guard fileManager.fileExists(atPath: trashed.path) else {
            throw FileOperationError.notFound(original.lastPathComponent)
        }
        guard !fileManager.fileExists(atPath: original.path) else {
            throw FileOperationError.alreadyExists(original.lastPathComponent)
        }
        let parent = original.deletingLastPathComponent()
        do {
            if !fileManager.fileExists(atPath: parent.path) {
                try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
            }
            try fileManager.moveItem(at: trashed, to: original)
        } catch {
            throw FileOperationError.underlying(error.localizedDescription)
        }
    }

    /// Executes the inverse of `record` on disk and returns the redo record plus explorer/buffer sync info.
    public static func applyUndo(_ record: FileOperationRecord,
                                 fileManager: FileManager = .default) throws -> (redo: FileOperationRedo, sync: FileOperationSync) {
        switch record {
        case let .createFile(url, createdRoot):
            let trashed = try moveToTrash(at: createdRoot, fileManager: fileManager)
            let sync = FileOperationSync(
                changes: folderRefresh(for: createdRoot),
                removedURL: createdRoot,
                focusURL: nil
            )
            return (.restoreCreatedFile(url: url, createdRoot: createdRoot, trashed: trashed), sync)

        case let .createFolder(url, createdRoot):
            let trashed = try moveToTrash(at: createdRoot, fileManager: fileManager)
            let sync = FileOperationSync(
                changes: folderRefresh(for: createdRoot),
                removedURL: createdRoot,
                focusURL: nil
            )
            return (.restoreCreatedFolder(url: url, createdRoot: createdRoot, trashed: trashed), sync)

        case let .rename(from, to):
            _ = try rename(from: to, to: from.lastPathComponent, fileManager: fileManager)
            let sync = FileOperationSync(
                changes: renameChanges(from: to, to: from),
                focusURL: from
            )
            return (.rename(from: from, to: to), sync)

        case let .move(from, to):
            let restored = try move(from: to, into: from.deletingLastPathComponent(), fileManager: fileManager)
            let sync = FileOperationSync(
                changes: renameChanges(from: to, to: restored),
                focusURL: restored
            )
            return (.move(from: restored, to: to), sync)

        case let .copy(source, destination):
            let trashed = try moveToTrash(at: destination, fileManager: fileManager)
            let sync = FileOperationSync(
                changes: folderRefresh(for: destination),
                removedURL: destination,
                focusURL: fileManager.fileExists(atPath: source.path) ? source : nil
            )
            return (.restoreCopy(source: source, destination: destination, trashed: trashed), sync)

        case let .duplicate(source, copy):
            let trashed = try moveToTrash(at: copy, fileManager: fileManager)
            let sync = FileOperationSync(
                changes: folderRefresh(for: copy),
                removedURL: copy,
                focusURL: fileManager.fileExists(atPath: source.path) ? source : nil
            )
            return (.restoreDuplicate(source: source, copy: copy, trashed: trashed), sync)

        case let .trash(original, trashed):
            try restoreFromTrash(trashed: trashed, to: original, fileManager: fileManager)
            let sync = FileOperationSync(
                changes: folderRefresh(for: original),
                focusURL: original
            )
            return (.trash(original: original), sync)
        }
    }

    /// Re-applies `redo` on disk and returns the undo record plus explorer/buffer sync info.
    public static func applyRedo(_ redo: FileOperationRedo,
                                 fileManager: FileManager = .default) throws -> (undo: FileOperationRecord, sync: FileOperationSync) {
        switch redo {
        case let .restoreCreatedFile(url, createdRoot, trashed):
            try restoreFromTrash(trashed: trashed, to: createdRoot, fileManager: fileManager)
            let sync = FileOperationSync(
                changes: folderRefresh(for: createdRoot, alsoTouch: url),
                focusURL: url,
                openURL: url
            )
            return (.createFile(url: url, createdRoot: createdRoot), sync)

        case let .restoreCreatedFolder(url, createdRoot, trashed):
            try restoreFromTrash(trashed: trashed, to: createdRoot, fileManager: fileManager)
            let sync = FileOperationSync(
                changes: folderRefresh(for: createdRoot, alsoTouch: url),
                focusURL: url
            )
            return (.createFolder(url: url, createdRoot: createdRoot), sync)

        case let .rename(from, to):
            _ = try rename(from: from, to: to.lastPathComponent, fileManager: fileManager)
            let sync = FileOperationSync(
                changes: renameChanges(from: from, to: to),
                focusURL: to
            )
            return (.rename(from: from, to: to), sync)

        case let .move(from, to):
            let moved = try move(from: from, into: to.deletingLastPathComponent(), fileManager: fileManager)
            let sync = FileOperationSync(
                changes: renameChanges(from: from, to: moved),
                focusURL: moved
            )
            return (.move(from: from, to: moved), sync)

        case let .restoreCopy(source, destination, trashed):
            try restoreFromTrash(trashed: trashed, to: destination, fileManager: fileManager)
            let sync = FileOperationSync(
                changes: folderRefresh(for: destination),
                focusURL: destination
            )
            return (.copy(source: source, destination: destination), sync)

        case let .restoreDuplicate(source, copy, trashed):
            try restoreFromTrash(trashed: trashed, to: copy, fileManager: fileManager)
            let sync = FileOperationSync(
                changes: folderRefresh(for: copy),
                focusURL: copy
            )
            return (.duplicate(source: source, copy: copy), sync)

        case let .trash(original):
            let trashed = try moveToTrash(at: original, fileManager: fileManager)
            let sync = FileOperationSync(
                changes: folderRefresh(for: original),
                removedURL: original,
                focusURL: nil
            )
            return (.trash(original: original, trashed: trashed), sync)
        }
    }

    /// Synthesizes a `DiskChanges` batch for a rename performed inside Pre.
    public static func renameChanges(from oldURL: URL, to newURL: URL) -> DiskChanges {
        let oldURL = FileNode.canonical(oldURL)
        let newURL = FileNode.canonical(newURL)
        var changes = DiskChanges()
        changes.changed.insert(oldURL)
        changes.changed.insert(newURL)
        changes.folders.insert(FileNode.canonical(oldURL.deletingLastPathComponent()))
        changes.folders.insert(FileNode.canonical(newURL.deletingLastPathComponent()))
        changes.renames.append(DiskChanges.Rename(from: oldURL, to: newURL))
        return changes
    }

    /// Synthesizes a `DiskChanges` batch for a create/delete/restore performed inside Pre.
    public static func folderRefresh(for url: URL, alsoTouch extra: URL? = nil) -> DiskChanges {
        let url = FileNode.canonical(url)
        var changes = DiskChanges()
        changes.changed.insert(url)
        changes.folders.insert(FileNode.canonical(url.deletingLastPathComponent()))
        if let extra {
            let canonical = FileNode.canonical(extra)
            changes.changed.insert(canonical)
            changes.folders.insert(FileNode.canonical(canonical.deletingLastPathComponent()))
        }
        return changes
    }

    /// One step up a file or folder's ancestor chain: `folder` is the enclosing directory and
    /// `child` is the direct item inside `folder` along the path to the original item.
    public struct EnclosingFolder: Equatable, Hashable, Sendable {
        public let folder: URL
        public let child: URL

        public init(folder: URL, child: URL) {
            self.folder = folder
            self.child = child
        }
    }

    /// Returns all enclosing folders of `url`, from its immediate parent up to filesystem root `/`.
    /// Returns an empty array for `/`.
    public static func enclosingFolders(for url: URL) -> [EnclosingFolder] {
        var result: [EnclosingFolder] = []
        var current = FileNode.canonical(url)
        while true {
            let parent = FileNode.canonical(current.deletingLastPathComponent())
            if parent == current { break }
            result.append(EnclosingFolder(folder: parent, child: current))
            current = parent
        }
        return result
    }

    /// Returns `url`'s path relative to `root` when `url` lies strictly inside `root`, else `nil`.
    public static func relativePath(of url: URL, from root: URL) -> String? {
        let target = FileNode.canonical(url)
        let base = FileNode.canonical(root)
        guard target != base else { return nil }
        if base.path == "/" {
            return target.path.hasPrefix("/") ? String(target.path.dropFirst()) : nil
        }
        let prefix = base.path + "/"
        guard target.path.hasPrefix(prefix) else { return nil }
        return String(target.path.dropFirst(prefix.count))
    }

    // MARK: - Helpers

    private static func resolveCreationTarget(relative: String, in folder: URL,
                                              fileManager: FileManager) throws -> (destination: URL, createdRoot: URL) {
        let segments = relative.split(separator: "/").map(String.init)
        let baseResolved = folder.resolvingSymlinksInPath().standardizedFileURL
        var current = folder
        var firstMissing: URL?
        for segment in segments {
            current = FileNode.canonical(current.appending(path: segment, directoryHint: .notDirectory))
            if firstMissing == nil {
                if !fileManager.fileExists(atPath: current.path) {
                    firstMissing = current
                } else {
                    let resolved = current.resolvingSymlinksInPath().standardizedFileURL
                    guard resolved.pathComponents.starts(with: baseResolved.pathComponents) else {
                        throw FileOperationError.outsideWorkspace
                    }
                }
            }
        }
        if fileManager.fileExists(atPath: current.path) {
            throw FileOperationError.alreadyExists(relative)
        }
        // Check that any existing ancestor is a directory, not a regular file.
        var ancestor = current.deletingLastPathComponent()
        while ancestor.path.count >= folder.path.count {
            var isDir: ObjCBool = false
            if fileManager.fileExists(atPath: ancestor.path, isDirectory: &isDir) {
                guard isDir.boolValue else {
                    throw FileOperationError.invalidName(relative)
                }
                let resolved = ancestor.resolvingSymlinksInPath().standardizedFileURL
                guard resolved.pathComponents.starts(with: baseResolved.pathComponents) else {
                    throw FileOperationError.outsideWorkspace
                }
                break
            }
            let parent = ancestor.deletingLastPathComponent()
            if parent == ancestor { break }
            ancestor = parent
        }
        return (current, firstMissing ?? current)
    }

    private static func isNonPackageDirectory(_ url: URL, fileManager: FileManager) -> Bool {
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        let isPackage = (try? url.resourceValues(forKeys: [.isPackageKey]).isPackage) ?? false
        return !isPackage
    }

    private static func isSameFile(_ a: URL, _ b: URL) -> Bool {
        let idA = try? a.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier as? NSObject
        let idB = try? b.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier as? NSObject
        if let idA, let idB { return idA.isEqual(idB) }
        return false
    }

    private static func splitName(_ name: String, isDirectory: Bool) -> (stem: String, ext: String) {
        guard !isDirectory else { return (name, "") }
        let ns = name as NSString
        let dot = ns.range(of: ".", options: .backwards)
        guard dot.location != NSNotFound, dot.location > 0, dot.location + 1 < ns.length else {
            return (name, "")
        }
        return (ns.substring(to: dot.location), ns.substring(from: dot.location + 1))
    }

    /// Strips a trailing `" copy"` or `" copy N"` so duplicating `foo copy.swift` produces `foo copy 2.swift`.
    private static func parseCopyStem(_ stem: String) -> (base: String, nextIndex: Int) {
        if stem.hasSuffix(" copy") {
            let base = String(stem.dropLast(" copy".count))
            if !base.isEmpty { return (base, 2) }
        }
        if let range = stem.range(of: " copy ", options: .backwards) {
            let numberPart = stem[range.upperBound...]
            if !numberPart.isEmpty, numberPart.allSatisfy(\.isNumber), let n = Int(numberPart), n >= 2 {
                let base = String(stem[..<range.lowerBound])
                if !base.isEmpty { return (base, n + 1) }
            }
        }
        return (stem, 1)
    }
}
