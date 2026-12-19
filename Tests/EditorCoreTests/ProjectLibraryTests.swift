import Foundation
import PreCore
import Testing
@testable import PreFiles

/// The iPad's offline folder access, exercised through the same file system API on the Mac:
/// app-managed and bookmarked folders, reopening from the saved list, lost access, read-only
/// files, and coordinated writes that never replace content they didn't read.
@Suite struct ProjectLibraryTests {
    private let base: URL
    private var documents: URL { base.appending(path: "Documents", directoryHint: .isDirectory) }
    private var listURL: URL { base.appending(path: "Support/Projects.json") }

    init() throws {
        base = FileNode.canonical(FileManager.default.temporaryDirectory
            .appending(path: "pre-library-\(UUID().uuidString)", directoryHint: .isDirectory)
            .resolvingSymlinksInPath())
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
    }

    private func cleanUp() { try? FileManager.default.removeItem(at: base) }

    private func makeFolder(_ name: String, files: [String: String]) throws -> URL {
        let folder = base.appending(path: name, directoryHint: .isDirectory)
        for (path, text) in files {
            let url = folder.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        return folder
    }

    @Test func browseEditAndReopenAppManagedProject() throws {
        defer { cleanUp() }
        var library = ProjectLibrary(documents: documents, listURL: listURL)
        let project = try library.createProject(named: "Notes")
        let file = documents.appending(path: "Notes/a.txt")
        try Data("one\r\ntwo\r\n".utf8).write(to: file)

        let folder = try library.open(project.id)
        #expect(try CoordinatedFiles.children(of: folder.workspace.root, in: folder.workspace).map(\.name) == ["a.txt"])
        let text = try CoordinatedFiles.read(file)
        #expect(text.text == "one\ntwo\n")
        try CoordinatedFiles.write("one\ntwo\nthree\n", format: text.format, to: file, replacing: text.digest)
        #expect(try Data(contentsOf: file) == Data("one\r\ntwo\r\nthree\r\n".utf8))
        library.lastOpened = OpenedPlace(project: project.id, file: try RelativePath("a.txt"))
        try library.save()

        // Relaunch: same identity, same place, still readable.
        var reopened = ProjectLibrary(documents: documents, listURL: listURL)
        #expect(reopened.projects.map(\.id) == [project.id])
        #expect(reopened.lastOpened == OpenedPlace(project: project.id, file: try RelativePath("a.txt")))
        let again = try reopened.open(project.id)
        #expect(try CoordinatedFiles.read(again.workspace.url(for: try RelativePath("a.txt"))).text == "one\ntwo\nthree\n")
    }

    @Test func documentsFoldersAddedOrDeletedInFilesFollowTheList() throws {
        defer { cleanUp() }
        try FileManager.default.createDirectory(at: documents.appending(path: "FromFiles"), withIntermediateDirectories: true)
        var library = ProjectLibrary(documents: documents, listURL: listURL)
        #expect(library.projects.map(\.name) == ["FromFiles"])
        let id = library.projects[0].id
        try library.save()
        #expect(ProjectLibrary(documents: documents, listURL: listURL).projects.map(\.id) == [id])

        try FileManager.default.removeItem(at: documents.appending(path: "FromFiles"))
        library.reconcile()
        #expect(library.projects.isEmpty)
        #expect(throws: ProjectAccessError.unknownProject) { try library.open(id) }
    }

    @Test func rejectsBadOrDuplicateNames() throws {
        defer { cleanUp() }
        var library = ProjectLibrary(documents: documents, listURL: listURL)
        try library.createProject(named: "App")
        #expect(throws: ProjectAccessError.alreadyExists("App")) { try library.createProject(named: "App") }
        #expect(throws: ProjectAccessError.invalidName("a/b")) { try library.createProject(named: "a/b") }
        #expect(throws: ProjectAccessError.invalidName(".hidden")) { try library.createProject(named: ".hidden") }
    }

    @Test func bookmarkedFolderReopensAndIsNotAddedTwice() throws {
        defer { cleanUp() }
        let picked = try makeFolder("Picked", files: ["README.md": "hi\n"])
        var library = ProjectLibrary(documents: documents, listURL: listURL)
        let project = try library.addFolder(picked)
        #expect(try library.addFolder(picked).id == project.id)
        #expect(library.projects.count == 1)
        try library.save()

        var reopened = ProjectLibrary(documents: documents, listURL: listURL)
        let folder = try reopened.open(project.id)
        #expect(folder.workspace.root == FileNode.canonical(picked))
        #expect(try CoordinatedFiles.children(of: picked, in: folder.workspace).map(\.name) == ["README.md"])
    }

    @Test func lostAccessKeepsTheProjectAndCanBeReconnected() throws {
        defer { cleanUp() }
        let picked = try makeFolder("Picked", files: ["a.txt": "a"])
        var library = ProjectLibrary(documents: documents, listURL: listURL)
        let project = try library.addFolder(picked)
        try FileManager.default.removeItem(at: picked)

        #expect(throws: ProjectAccessError.accessLost(name: "Picked")) { try library.open(project.id) }
        #expect(library.project(project.id) != nil)

        let replacement = try makeFolder("Replacement", files: ["b.txt": "b"])
        try library.reconnect(project.id, to: replacement)
        let folder = try library.open(project.id)
        #expect(folder.workspace.id == project.id)
        #expect(try CoordinatedFiles.children(of: replacement, in: folder.workspace).map(\.name) == ["b.txt"])
    }

    @Test func unreadableFolderCountsAsLostAccess() throws {
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: base.appending(path: "Locked").path)
            cleanUp()
        }
        let picked = try makeFolder("Locked", files: ["a.txt": "a"])
        var library = ProjectLibrary(documents: documents, listURL: listURL)
        let project = try library.addFolder(picked)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: picked.path)
        #expect(throws: ProjectAccessError.accessLost(name: "Locked")) { try library.open(project.id) }
    }

    @Test func readOnlyFileReportsNoWriteAndIsLeftUnchanged() throws {
        defer { cleanUp() }
        let picked = try makeFolder("Picked", files: ["ro.txt": "keep\n"])
        let file = picked.appending(path: "ro.txt")
        var library = ProjectLibrary(documents: documents, listURL: listURL)
        let folder = try library.open(try library.addFolder(picked).id)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: picked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: picked.path) }

        #expect(try folder.workspace.access(to: file, in: folder.workspace.id) == .read)
        let text = try CoordinatedFiles.read(file)
        #expect(throws: (any Error).self) {
            try CoordinatedFiles.write("changed\n", format: text.format, to: file, replacing: text.digest)
        }
        #expect(try Data(contentsOf: file) == Data("keep\n".utf8))
    }

    @Test func saveRefusesToReplaceChangedOrUnreadableContent() throws {
        defer { cleanUp() }
        let picked = try makeFolder("Picked", files: ["a.txt": "mine\n", "b.txt": "theirs\n"])
        let a = picked.appending(path: "a.txt")
        let text = try CoordinatedFiles.read(a)
        try Data("edited elsewhere\n".utf8).write(to: a)
        #expect(throws: CoordinatedFileError.changedOnDisk(name: "a.txt")) {
            try CoordinatedFiles.write("mine, edited\n", format: text.format, to: a, replacing: text.digest)
        }
        #expect(try Data(contentsOf: a) == Data("edited elsewhere\n".utf8))

        // Content that can't be read (not downloaded, or locked) is never replaced.
        let b = picked.appending(path: "b.txt")
        let other = try CoordinatedFiles.read(b)
        try FileManager.default.setAttributes([.posixPermissions: 0o200], ofItemAtPath: b.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: b.path) }
        #expect(throws: (any Error).self) { try CoordinatedFiles.read(b) }
        #expect(throws: CoordinatedFileError.unreadable(name: "b.txt")) {
            try CoordinatedFiles.write("overwrite\n", format: other.format, to: b, replacing: other.digest)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: b.path)
        #expect(try Data(contentsOf: b) == Data("theirs\n".utf8))
    }

    @Test func removingAFilesFolderLeavesItsContents() throws {
        defer { cleanUp() }
        let picked = try makeFolder("Picked", files: ["a.txt": "a"])
        var library = ProjectLibrary(documents: documents, listURL: listURL)
        let project = try library.addFolder(picked)
        library.lastOpened = OpenedPlace(project: project.id, file: nil)
        library.remove(project.id)
        #expect(library.projects.isEmpty)
        #expect(library.lastOpened == nil)
        #expect(FileManager.default.fileExists(atPath: picked.appending(path: "a.txt").path))
    }
}
