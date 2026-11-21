import EditorCore
import Foundation
import Testing

struct WindowFoldersTests {
    private let main = URL(fileURLWithPath: "/w/pre")
    private let lib = URL(fileURLWithPath: "/w/lib")

    @Test func withoutAFolderHomeIsPinned() {
        let folders = WindowFolders()
        #expect(folders.entries.map(\.title) == ["Home", "Workspaces"])
        let allPinned = folders.entries.allSatisfy { $0.isPersistent }
        #expect(allPinned)
    }

    @Test func theMainFolderReplacesHomeAndReferencesFollowIt() {
        var folders = WindowFolders()
        let setMain = folders.setMain(main)
        let added = folders.addReference(lib)
        #expect(setMain && added == .added)
        #expect(folders.entries.map(\.title) == ["pre", "lib", "Workspaces"])
        #expect(folders.entries.map(\.kind) == [.mainFolder, .referenceFolder, .workspaces])
        #expect(folders.folder(for: SmartEntry.folderID(lib)) == FileNode.canonical(lib))
    }

    @Test func homeOpenedLaterIsAnUnpinnedEntry() {
        var folders = WindowFolders(main: main)
        folders.isHomeShown = true
        let home = folders.entries.last
        #expect(home?.id == SmartEntry.homeID)
        #expect(home?.isPersistent == false)
    }

    @Test func referencesNeedAMainFolderAndAreNotDuplicated() {
        var folders = WindowFolders()
        let results = [
            folders.addReference(lib),
            { folders.setMain(main); return .added }(),
            folders.addReference(URL(fileURLWithPath: "/w/pre/")),
            folders.addReference(lib),
            folders.addReference(URL(fileURLWithPath: "/w/x/../lib")),
        ]
        #expect(results == [.noMainFolder, .added, .alreadyMain, .added, .alreadyReferenced])
        let replaced = folders.setMain(lib)
        #expect(!replaced)
        folders.removeReference(lib)
        #expect(folders.references.isEmpty)
    }

    @Test func referencesRoundTripThroughDotPre() throws {
        let root = try TemporaryFolder()
        let main = root.url.appending(path: "main")
        let lib = root.url.appending(path: "lib")
        for url in [main, lib] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        try ReferenceStore.save([], main: main)
        #expect(!FileManager.default.fileExists(atPath: main.appending(path: ".pre").path))
        try ReferenceStore.save([lib, root.url.appending(path: "gone")], main: main)
        #expect(ReferenceStore.load(main: main) == [FileNode.canonical(lib)])
    }
}
