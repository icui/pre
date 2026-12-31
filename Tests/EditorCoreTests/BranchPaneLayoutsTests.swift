import Foundation
import Testing
@testable import EditorCore

@Suite struct BranchPaneLayoutsTests {
    private func layout(_ entries: String...) -> MainAreaLayout {
        var layout = MainAreaLayout()
        var previous: MainAreaLayout.PaneID?
        for entry in entries {
            if let previous {
                _ = layout.open(entry, at: .split(previous, .right))
            } else {
                previous = layout.open(entry)
            }
        }
        return layout
    }

    @Test func switchesBetweenBranchesAndStartsUnvisitedEmpty() {
        var store = BranchPaneLayouts()
        let mainLayout = layout("file:/repo/Main.swift", "persistent.changes")

        // Initial branch discovery records without swapping.
        #expect(store.reconcile(branch: "main", branches: ["main", "feature"], operation: nil,
                                enabled: true, currentLayout: mainLayout) == nil)
        #expect(store.activeBranch == "main")
        #expect(store.layouts["main"] == mainLayout)

        // Switching to an unvisited branch starts with empty panes.
        let fresh = store.reconcile(branch: "feature", branches: ["main", "feature"], operation: nil,
                                    enabled: true, currentLayout: mainLayout)
        #expect(fresh == MainAreaLayout())
        #expect(store.layouts["main"] == mainLayout)
        #expect(store.activeBranch == "feature")

        // User opens different panes on `feature`.
        let featureLayout = layout("file:/repo/Feature.swift", "chat:1")
        store.recordCurrent(featureLayout, branch: "feature", operation: nil, enabled: true)

        // Switching back to `main` restores `main`'s saved panes and saves `feature`'s.
        let restoredMain = store.reconcile(branch: "main", branches: ["main", "feature"], operation: nil,
                                           enabled: true, currentLayout: featureLayout)
        #expect(restoredMain == mainLayout)
        #expect(store.layouts["feature"] == featureLayout)

        // Switching back to `feature` restores `feature`'s saved panes.
        let restoredFeature = store.reconcile(branch: "feature", branches: ["main", "feature"], operation: nil,
                                              enabled: true, currentLayout: mainLayout)
        #expect(restoredFeature == featureLayout)
    }

    @Test func disabledDoesNotCreateWorkspaceFiles() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "pre-empty-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var store = BranchPaneLayouts()
        let state = MainAreaState()
        _ = store.reconcile(branch: "main", branches: ["main"], operation: nil,
                            enabled: false, currentLayout: state.layout)
        #expect(store.isEmpty)
        try MainAreaStore.save(.init(state: state, recentFiles: [], branchLayouts: store), main: dir)
        #expect(!FileManager.default.fileExists(atPath: dir.appending(path: ".pre").path))
    }

    @Test func disabledTracksActiveBranchWithoutSwapping() {
        var store = BranchPaneLayouts(layouts: ["main": layout("file:/repo/Main.swift")], activeBranch: "main")
        let current = layout("file:/repo/Main.swift")

        #expect(store.reconcile(branch: "feature", branches: ["main", "feature"], operation: nil,
                                enabled: false, currentLayout: current) == nil)
        #expect(store.activeBranch == "feature")
        #expect(store.layouts["feature"] == nil)

        // Enabling later while already on `feature` does not unexpectedly swap panes.
        #expect(store.reconcile(branch: "feature", branches: ["main", "feature"], operation: nil,
                                enabled: true, currentLayout: current) == nil)
    }

    @Test func transientPanesNeverReplaceNamedBranchLayouts() {
        let mainLayout = layout("file:/repo/Main.swift")
        var store = BranchPaneLayouts(layouts: ["main": mainLayout], activeBranch: "main")

        #expect(store.reconcile(branch: nil, branches: ["main"], operation: nil,
                                enabled: true, currentLayout: layout("file:/repo/Other.swift")) == nil)
        #expect(store.reconcile(branch: "feature", branches: ["main", "feature"], operation: .rebase,
                                enabled: true, currentLayout: layout("file:/repo/Other.swift")) == nil)
        #expect(store.activeBranch == nil)
        #expect(store.layouts == ["main": mainLayout])
        let temporary = layout("file:/repo/Temporary.swift")
        let restored = store.reconcile(branch: "main", branches: ["main"], operation: nil,
                                       enabled: true, currentLayout: temporary)
        #expect(restored == mainLayout)
        _ = store.reconcile(branch: nil, branches: ["main"], operation: nil,
                            enabled: true, currentLayout: mainLayout)
        // A branch created from a detached HEAD starts empty too.
        #expect(store.reconcile(branch: "feature", branches: ["main", "feature"], operation: nil,
                                enabled: true, currentLayout: temporary) == MainAreaLayout())
        #expect(store.layouts["main"] == mainLayout)
    }

    @Test(arguments: [("main", GitOperation.merge), (nil, .rebase)] as [(String?, GitOperation)])
    func panesOpenedDuringAnOperationStayOnItsBranch(head: String?, operation: GitOperation) {
        let mainLayout = layout("file:/repo/Main.swift")
        let featureLayout = layout("file:/repo/Feature.swift")
        let resolving = layout("file:/repo/Main.swift", "file:/repo/Conflict.swift")
        var store = BranchPaneLayouts(layouts: ["main": mainLayout, "feature": featureLayout], activeBranch: "main")
        let branches = ["main", "feature"]

        #expect(store.reconcile(branch: head, branches: branches, operation: operation,
                                enabled: true, currentLayout: mainLayout) == nil)
        store.recordCurrent(resolving, branch: head, operation: operation, enabled: true)
        #expect(store.layouts["main"] == mainLayout)

        // Ending on another branch shows its panes and leaves main's alone.
        var elsewhere = store
        #expect(elsewhere.reconcile(branch: "feature", branches: branches, operation: nil,
                                    enabled: true, currentLayout: resolving) == featureLayout)
        #expect(elsewhere.layouts["main"] == mainLayout)

        // Ending on the same branch keeps the panes.
        #expect(store.reconcile(branch: "main", branches: branches, operation: nil,
                                enabled: true, currentLayout: resolving) == nil)
        #expect(store.layouts["main"] == resolving)
    }

    @Test func preservesOutgoingBranchLayoutOnExternalCheckoutWhileClosed() {
        let featureFull = layout("file:/repo/OnlyOnFeature.swift", "file:/repo/Shared.swift")
        let mainSaved = layout("file:/repo/Main.swift")
        // Startup dropped feature's missing files, then opened the folder in the empty pane.
        let startup = layout("folder:/repo")
        var store = BranchPaneLayouts(
            layouts: ["feature": featureFull, "main": mainSaved],
            activeBranch: "feature"
        )

        let restored = store.reconcile(branch: "main", branches: ["main", "feature"], operation: nil,
                                       enabled: true, currentLayout: startup)
        #expect(restored == mainSaved)
        #expect(store.layouts["feature"] == featureFull)
    }

    @Test func prunesDeletedBranchesButKeepsUnbornActiveBranch() {
        var store = BranchPaneLayouts(
            layouts: ["main": layout("file:/repo/Main.swift"), "old": layout("file:/repo/Old.swift")],
            activeBranch: "main"
        )

        // Unborn repo reports no local branches yet; keep saved active branch.
        #expect(store.reconcile(branch: "main", branches: [], operation: nil,
                                enabled: true, currentLayout: layout("file:/repo/Main.swift")) == nil)
        #expect(store.layouts["main"] != nil)

        // Once branches list is populated, deleted branches are pruned.
        #expect(store.reconcile(branch: "main", branches: ["main"], operation: nil,
                                enabled: true, currentLayout: layout("file:/repo/Main.swift")) == nil)
        #expect(store.layouts.keys.sorted() == ["main"])
    }

    @Test func replaceLayoutKeepsUnrelatedPopupsAndRemovesConflictingPopup() {
        var state = MainAreaState()
        let a = SmartEntry(id: "file:/repo/A.swift", kind: .file, title: "A.swift")
        let b = SmartEntry(id: "file:/repo/B.swift", kind: .file, title: "B.swift")
        let settings = SmartEntry.settings()

        state.open(a)
        state.openPopup(settings)
        state.openPopup(b)

        state.replaceLayout(layout("file:/repo/B.swift"))
        #expect(state.layout.leaves.map(\.entry) == ["file:/repo/B.swift"])
        // `b` is now in a pane, so its popup is dropped; `settings` stays open without stale snapshots.
        #expect(state.popups.map(\.entry) == [SmartEntry.settingsID])
        #expect(state.popup?.cameFromPane == false)
    }

    @Test func mainAreaStoreRoundTripsBranchLayoutsWithoutPruningOtherBranches() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "pre-branch-panes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let existing = dir.appending(path: "Main.swift")
        try "let x = 1\n".write(to: existing, atomically: true, encoding: .utf8)
        let otherBranchFile = dir.appending(path: "OnlyOnFeature.swift")

        var state = MainAreaState()
        state.open(SmartEntry.file(existing, relativeTo: dir))
        let branchLayouts = BranchPaneLayouts(
            layouts: [
                "main": state.layout,
                "feature": layout("file:" + otherBranchFile.path)
            ],
            activeBranch: "main"
        )

        let pin = "file:" + otherBranchFile.path
        let deleted = "file:" + dir.appending(path: "Deleted.swift").path
        try MainAreaStore.save(.init(state: state, recentFiles: [existing.path], pinned: [pin, deleted],
                                     persistentOrder: [pin, deleted], branchLayouts: branchLayouts),
                               main: dir, keepOutOfGit: false)
        let loaded = try #require(MainAreaStore.load(main: dir))
        #expect(loaded.branchLayouts == branchLayouts)
        #expect(loaded.pinned == [pin])
        #expect(loaded.persistentOrder == [pin])
    }
}
