import EditorCore
import Foundation
import Testing

struct RecentFoldersTests {
    @Test func notingMovesAFolderToTheFrontWithoutDuplicates() {
        var recents = RecentFolders(paths: ["/a", "/b", "/c"])
        recents.note(URL(fileURLWithPath: "/c/"))
        #expect(recents.paths == ["/c", "/a", "/b"])
        recents.note(URL(fileURLWithPath: "/d/../d"))
        #expect(recents.paths == ["/d", "/c", "/a", "/b"])
    }

    @Test func theListStopsAtItsLimit() {
        var recents = RecentFolders(paths: ["/a", "/b"], limit: 2)
        recents.note(URL(fileURLWithPath: "/c"))
        #expect(recents.paths == ["/c", "/a"])
        #expect(RecentFolders(paths: ["/a", "/a", "/b", "/c"], limit: 2).paths == ["/a", "/b"])
    }

    @Test func missingFoldersAndFilesAreDropped() throws {
        let root = try TemporaryFolder()
        let folder = root.url.appending(path: "kept")
        let file = root.url.appending(path: "file.txt")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: file)
        var recents = RecentFolders(paths: [folder.path, root.url.appending(path: "gone").path, file.path])
        recents.removeMissing()
        #expect(recents.urls.map(\.lastPathComponent) == ["kept"])
    }

    @Test func removeAndClear() {
        var recents = RecentFolders(paths: ["/a", "/b"])
        recents.remove(URL(fileURLWithPath: "/a"))
        #expect(recents.paths == ["/b"])
        recents.clear()
        #expect(recents.paths.isEmpty)
    }
}

/// A folder under the temporary directory, removed when the value is released.
final class TemporaryFolder {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appending(path: "EditorCoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)
            .standardizedFileURL
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: url) }
}
