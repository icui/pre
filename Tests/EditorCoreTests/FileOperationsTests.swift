import Foundation
import Testing
@testable import EditorCore

@Suite struct FileOperationsTests {
    private func tempFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "pre-fileops-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return FileNode.canonical(url)
    }

    @Test func nameValidation() {
        #expect(FileOperations.validateName("  Notes.md  ", allowSubpaths: false) == .success("Notes.md"))
        #expect(FileOperations.validateName("", allowSubpaths: false) == .failure(.emptyName))
        #expect(FileOperations.validateName("   \n", allowSubpaths: true) == .failure(.emptyName))
        #expect(FileOperations.validateName(".", allowSubpaths: false) == .failure(.invalidName(".")))
        #expect(FileOperations.validateName("..", allowSubpaths: false) == .failure(.invalidName("..")))
        #expect(FileOperations.validateName("a/b", allowSubpaths: false) == .failure(.invalidName("a/b")))
        #expect(FileOperations.validateName("a:b", allowSubpaths: true) == .failure(.invalidName("a:b")))
        #expect(FileOperations.validateName("sub/File.swift", allowSubpaths: true) == .success("sub/File.swift"))
        #expect(FileOperations.validateName("sub//File.swift", allowSubpaths: true) == .failure(.invalidName("sub//File.swift")))
        #expect(FileOperations.validateName("../escape.txt", allowSubpaths: true) == .failure(.invalidName("../escape.txt")))
        #expect(FileOperations.validateName("/absolute.txt", allowSubpaths: true) == .failure(.invalidName("/absolute.txt")))
    }

    @Test func renameSelectionSelectsStemForRegularFilesOnly() {
        #expect(FileOperations.renameSelectionRange(for: "Hello.swift", isDirectory: false) == NSRange(location: 0, length: 5))
        #expect(FileOperations.renameSelectionRange(for: "archive.tar.gz", isDirectory: false) == NSRange(location: 0, length: 11))
        #expect(FileOperations.renameSelectionRange(for: ".gitignore", isDirectory: false) == NSRange(location: 0, length: 10))
        #expect(FileOperations.renameSelectionRange(for: ".env.local", isDirectory: false) == NSRange(location: 0, length: 4))
        #expect(FileOperations.renameSelectionRange(for: "Makefile", isDirectory: false) == NSRange(location: 0, length: 8))
        #expect(FileOperations.renameSelectionRange(for: "Release.v1", isDirectory: true) == NSRange(location: 0, length: 10))
    }

    @Test func duplicateNamingFollowsFinderConventions() throws {
        let dir = try tempFolder()
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appending(path: "Sample.swift")
        try "a".write(to: file, atomically: true, encoding: .utf8)
        let copy1 = FileOperations.duplicateURL(for: file)
        #expect(copy1.lastPathComponent == "Sample copy.swift")
        try "a".write(to: copy1, atomically: true, encoding: .utf8)

        let copy2 = FileOperations.duplicateURL(for: file)
        #expect(copy2.lastPathComponent == "Sample copy 2.swift")
        let fromCopy1 = FileOperations.duplicateURL(for: copy1)
        #expect(fromCopy1.lastPathComponent == "Sample copy 2.swift")

        let dotfile = dir.appending(path: ".gitignore")
        try "*.o".write(to: dotfile, atomically: true, encoding: .utf8)
        #expect(FileOperations.duplicateURL(for: dotfile).lastPathComponent == ".gitignore copy")

        let folder = dir.appending(path: "Docs.v1")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(FileOperations.duplicateURL(for: folder).lastPathComponent == "Docs.v1 copy")
    }

    @Test func createFileWithNestedSubpathUndoAndRedo() throws {
        let dir = try tempFolder()
        defer { try? FileManager.default.removeItem(at: dir) }

        let created = try FileOperations.createFile(named: "nested/dir/App.swift", in: dir)
        #expect(FileManager.default.fileExists(atPath: created.url.path))
        #expect(created.createdRoot == FileNode.canonical(dir.appending(path: "nested")))

        let record = FileOperationRecord.createFile(url: created.url, createdRoot: created.createdRoot)
        let (redo, undoSync) = try FileOperations.applyUndo(record)
        #expect(!FileManager.default.fileExists(atPath: created.createdRoot.path))
        #expect(undoSync.removedURL == created.createdRoot)

        let (restoredUndo, redoSync) = try FileOperations.applyRedo(redo)
        #expect(FileManager.default.fileExists(atPath: created.url.path))
        #expect(restoredUndo == record)
        #expect(redoSync.openURL == created.url)

        // Clean up Trash entry by undoing once more and deleting the trashed folder.
        let (finalRedo, _) = try FileOperations.applyUndo(restoredUndo)
        if case let .restoreCreatedFile(_, _, trashed) = finalRedo {
            try? FileManager.default.removeItem(at: trashed)
        }
    }

    @Test func createFolderUndoAndRedo() throws {
        let dir = try tempFolder()
        defer { try? FileManager.default.removeItem(at: dir) }

        let created = try FileOperations.createFolder(named: "Components", in: dir)
        var isDir: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: created.url.path, isDirectory: &isDir) && isDir.boolValue)

        let record = FileOperationRecord.createFolder(url: created.url, createdRoot: created.createdRoot)
        let (redo, _) = try FileOperations.applyUndo(record)
        #expect(!FileManager.default.fileExists(atPath: created.url.path))

        let (restored, _) = try FileOperations.applyRedo(redo)
        #expect(FileManager.default.fileExists(atPath: created.url.path))

        let (finalRedo, _) = try FileOperations.applyUndo(restored)
        if case let .restoreCreatedFolder(_, _, trashed) = finalRedo {
            try? FileManager.default.removeItem(at: trashed)
        }
    }

    @Test func renameIncludingCaseOnlyAndUndoRedo() throws {
        let dir = try tempFolder()
        defer { try? FileManager.default.removeItem(at: dir) }

        let original = FileNode.canonical(dir.appending(path: "notes.txt"))
        try "hello world".write(to: original, atomically: true, encoding: .utf8)

        let renamed = try FileOperations.rename(from: original, to: "Renamed.swift")
        #expect(renamed.lastPathComponent == "Renamed.swift")
        #expect(try String(contentsOf: renamed, encoding: .utf8) == "hello world")

        // Case-only rename on APFS succeeds without false alreadyExists error.
        let caseRenamed = try FileOperations.rename(from: renamed, to: "renamed.swift")
        #expect(caseRenamed.lastPathComponent == "renamed.swift")

        let record = FileOperationRecord.rename(from: original, to: caseRenamed)
        let (redo, undoSync) = try FileOperations.applyUndo(record)
        #expect(FileManager.default.fileExists(atPath: original.path))
        #expect(undoSync.changes.renames == [DiskChanges.Rename(from: caseRenamed, to: original)])

        let (_, redoSync) = try FileOperations.applyRedo(redo)
        #expect(FileManager.default.fileExists(atPath: caseRenamed.path))
        #expect(redoSync.changes.renames == [DiskChanges.Rename(from: original, to: caseRenamed)])
    }

    @Test func duplicateUndoAndRedo() throws {
        let dir = try tempFolder()
        defer { try? FileManager.default.removeItem(at: dir) }

        let source = FileNode.canonical(dir.appending(path: "Main.swift"))
        try "let x = 1\n".write(to: source, atomically: true, encoding: .utf8)

        let copy = try FileOperations.duplicate(at: source)
        #expect(copy.lastPathComponent == "Main copy.swift")
        #expect(try String(contentsOf: copy, encoding: .utf8) == "let x = 1\n")

        let record = FileOperationRecord.duplicate(source: source, copy: copy)
        let (redo, _) = try FileOperations.applyUndo(record)
        #expect(!FileManager.default.fileExists(atPath: copy.path))
        #expect(FileManager.default.fileExists(atPath: source.path))

        let (restored, _) = try FileOperations.applyRedo(redo)
        #expect(FileManager.default.fileExists(atPath: copy.path))

        let (finalRedo, _) = try FileOperations.applyUndo(restored)
        if case let .restoreDuplicate(_, _, trashed) = finalRedo {
            try? FileManager.default.removeItem(at: trashed)
        }
    }

    @Test func moveToTrashUndoAndRefusesOverwrite() throws {
        let dir = try tempFolder()
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = FileNode.canonical(dir.appending(path: "Disposable.txt"))
        try "important contents".write(to: file, atomically: true, encoding: .utf8)

        let trashed = try FileOperations.moveToTrash(at: file)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(FileManager.default.fileExists(atPath: trashed.path))

        let record = FileOperationRecord.trash(original: file, trashed: trashed)
        let (redo, sync) = try FileOperations.applyUndo(record)
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(try String(contentsOf: file, encoding: .utf8) == "important contents")
        #expect(sync.focusURL == file)

        // Redo moves it back to Trash.
        let (trashedAgain, _) = try FileOperations.applyRedo(redo)
        #expect(!FileManager.default.fileExists(atPath: file.path))

        // If a brand new file now exists at `file`, Undo refuses to overwrite it.
        try "new file".write(to: file, atomically: true, encoding: .utf8)
        #expect(throws: FileOperationError.alreadyExists("Disposable.txt")) {
            _ = try FileOperations.applyUndo(trashedAgain)
        }
        #expect(try String(contentsOf: file, encoding: .utf8) == "new file")

        if case let .trash(_, finalTrashed) = trashedAgain {
            try? FileManager.default.removeItem(at: finalTrashed)
        }
    }

    @Test func undoStackRespectsLimitAndClearsRedoOnNewAction() {
        var stack = FileOperationUndoStack(limit: 2)
        let a = URL(filePath: "/tmp/a.txt")
        let b = URL(filePath: "/tmp/b.txt")
        let c = URL(filePath: "/tmp/c.txt")
        stack.record(.trash(original: a, trashed: a))
        stack.record(.trash(original: b, trashed: b))
        stack.record(.trash(original: c, trashed: c))
        #expect(stack.undoItems.count == 2)
        #expect(stack.undoTitle == "Undo Move “c.txt” to Trash")

        _ = stack.popUndo()
        stack.pushRedo(.trash(original: c))
        #expect(stack.canRedo)
        #expect(stack.redoTitle == "Redo Move “c.txt” to Trash")

        stack.record(.rename(from: a, to: b))
        #expect(!stack.canRedo)
        #expect(stack.undoTitle == "Undo Rename “b.txt”")
    }

    @Test func enclosingFoldersWalksUpToFilesystemRoot() {
        let file = URL(filePath: "/Users/dev/project/Sources/Pre/PopupLayer.swift")
        let chain = FileOperations.enclosingFolders(for: file)
        #expect(chain.map(\.folder.path) == [
            "/Users/dev/project/Sources/Pre",
            "/Users/dev/project/Sources",
            "/Users/dev/project",
            "/Users/dev",
            "/Users",
            "/"
        ])
        #expect(chain.map(\.child.path) == [
            "/Users/dev/project/Sources/Pre/PopupLayer.swift",
            "/Users/dev/project/Sources/Pre",
            "/Users/dev/project/Sources",
            "/Users/dev/project",
            "/Users/dev",
            "/Users"
        ])

        // Trailing slashes and non-standardized segments normalize cleanly.
        let folder = URL(filePath: "/Users/dev/project/Sources/../Sources/", directoryHint: .isDirectory)
        let folderChain = FileOperations.enclosingFolders(for: folder)
        #expect(folderChain.first == FileOperations.EnclosingFolder(
            folder: URL(filePath: "/Users/dev/project"),
            child: URL(filePath: "/Users/dev/project/Sources")
        ))
        #expect(folderChain.last == FileOperations.EnclosingFolder(
            folder: URL(filePath: "/"),
            child: URL(filePath: "/Users")
        ))

        // Filesystem root has no enclosing folders.
        #expect(FileOperations.enclosingFolders(for: URL(filePath: "/")).isEmpty)
    }

    @Test func relativePathInsideAndOutsideRoot() {
        let root = URL(filePath: "/Users/dev/project")
        #expect(FileOperations.relativePath(
            of: URL(filePath: "/Users/dev/project/Sources/Pre/PopupLayer.swift"),
            from: root
        ) == "Sources/Pre/PopupLayer.swift")
        #expect(FileOperations.relativePath(
            of: URL(filePath: "/Users/dev/project/Sources/", directoryHint: .isDirectory),
            from: root
        ) == "Sources")
        #expect(FileOperations.relativePath(of: root, from: root) == nil)
        #expect(FileOperations.relativePath(of: URL(filePath: "/Users/dev/project-other/a.swift"), from: root) == nil)
        #expect(FileOperations.relativePath(of: URL(filePath: "/Users/dev"), from: root) == nil)
        #expect(FileOperations.relativePath(of: URL(filePath: "/Users/dev/project"), from: URL(filePath: "/")) == "Users/dev/project")
        #expect(FileOperations.relativePath(of: URL(filePath: "/"), from: URL(filePath: "/")) == nil)
    }
}
