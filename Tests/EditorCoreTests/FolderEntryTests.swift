import Foundation
import Testing
@testable import EditorCore

/// Folder entries: folders opened from an explorer or the unified input box.
struct FolderEntryTests {
    @Test func folderEntrySharesTheFolderIDAndShowsItsParentPath() {
        let main = URL(fileURLWithPath: "/w/pre")
        let entry = SmartEntry.folder(URL(fileURLWithPath: "/w/pre/Sources/Pre"), relativeTo: main)
        #expect(entry.id == SmartEntry.folderID(URL(fileURLWithPath: "/w/pre/Sources/Pre")))
        #expect(entry.kind == .folder)
        #expect(entry.title == "Pre")
        #expect(entry.detail == "Sources")
        #expect(!entry.isPersistent)
        #expect(SmartEntry.folder(URL(fileURLWithPath: "/w/pre/Sources"), relativeTo: main).detail == nil)
        #expect(SmartEntry.folder(URL(fileURLWithPath: "/Users/me/Library/Application Support/Pre/skills"), relativeTo: nil).detail == "Pre")
        #expect(entry.kind.showsExplorer && SmartEntry.Kind.referenceFolder.showsExplorer && !SmartEntry.Kind.file.showsExplorer)
        #expect(KeyContext.viewScope(for: .folder) == .explorer)
    }

    @Test func sidebarShowsThreeRecentFoldersByDefault() {
        #expect(SettingsRegistry.builtIn.descriptor(forKey: SettingKey.sidebarFolderLimit.rawValue)?.defaultValue == .int(3))
        var activity = DynamicSidebarOrder()
        let entries = (1...5).map { SmartEntry.folder(URL(fileURLWithPath: "/w/pre/d\($0)"), relativeTo: nil) }
        for entry in entries { activity.record(entry.id) }
        let file = SmartEntry.file(URL(fileURLWithPath: "/w/pre/a.swift"), relativeTo: nil)
        let sorted = activity.sorted(entries + [file], mode: .groups, custom: [], limits: [.folders: 3])
        #expect(sorted.filter { $0.kind == .folder }.map(\.title) == ["d5", "d4", "d3"])
        #expect(sorted.contains(file))
    }

    @Test func mainAreaStoreRoundTripsAndPrunesRecentFolders() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "pre-folders-\(UUID().uuidString)")
        let sub = dir.appending(path: "Sources")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let missing = "/tmp/pre-definitely-missing-\(UUID().uuidString)"

        try MainAreaStore.save(.init(state: MainAreaState(), recentFiles: [], recentFolders: [sub.path, missing]), main: dir)
        let loaded = try #require(MainAreaStore.load(main: dir))
        #expect(loaded.recentFolders == [sub.path])
        #expect(MainAreaStore.File(state: MainAreaState(), recentFiles: []).recentFolders == nil)
    }
}
