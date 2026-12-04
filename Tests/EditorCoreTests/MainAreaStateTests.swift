import Foundation
import Testing
@testable import EditorCore

@Suite struct MainAreaStateTests {
    private func file(_ name: String) -> SmartEntry { SmartEntry(id: name, kind: .file, title: name) }
    private func folder(_ name: String) -> SmartEntry { SmartEntry(id: name, kind: .mainFolder, title: name) }
    private let size = CGSize(width: 400, height: 200)

    @Test func sidePlacementSplitsRootWhenAxisMissingAndReusesSideWhenPresent() {
        var state = MainAreaState()
        let filePane = state.open(file("file:Parser.swift"))
        let chat1 = SmartEntry(id: "chat:1", kind: .chat, title: "Chat 1")
        let chat2 = SmartEntry(id: "chat:2", kind: .chat, title: "Chat 2")
        let term = SmartEntry(id: "terminal:1", kind: .terminal, title: "Terminal")
        let build = SmartEntry(id: "build:1", kind: .build, title: "Build")

        // Single pane + rightPane → splits right
        state.open(chat1, placement: .rightPane)
        let chatPane = state.layout.pane(containing: chat1.id)!
        #expect(state.layout.root == .split(.horizontal, first: .leaf(filePane, entry: "file:Parser.swift"),
                                            second: .leaf(chatPane, entry: chat1.id)))

        // Horizontal split + bottomPane → splits root at bottom
        state.open(term, placement: .bottomPane)
        let termPane = state.layout.pane(containing: term.id)!
        #expect(state.layout.root == .split(.vertical,
                                            first: .split(.horizontal,
                                                          first: .leaf(filePane, entry: "file:Parser.swift"),
                                                          second: .leaf(chatPane, entry: chat1.id)),
                                            second: .leaf(termPane, entry: term.id)))

        // Another bottomPane entry reuses the bottom pane instead of subdividing
        state.focus(filePane)
        state.open(build, placement: .bottomPane)
        #expect(state.layout.pane(containing: build.id) == termPane)
        #expect(state.layout.leaves.count == 3)

        // Another rightPane entry reuses the right pane instead of subdividing
        state.focus(filePane)
        state.open(chat2, placement: .rightPane)
        #expect(state.layout.pane(containing: chat2.id) == chatPane)
        #expect(state.layout.leaves.count == 3)
    }

    @Test func configuredPlacementAppliesGroupSetting() {
        let terminal = SmartEntry(id: "terminal:1", kind: .terminal, title: "Terminal")
        let newTerminal = SmartEntry(id: "terminal:2", kind: .terminal, title: "Terminal")
        var original = MainAreaState()
        let editor = original.open(file("notes"))
        let previous = original.open(terminal, at: .split(editor, .bottom))
        original.focus(editor)
        for placement in EntryPlacement.allCases {
            var state = original
            state.open(newTerminal, placement: placement)
            switch placement {
            case .currentPane:
                #expect(state.layout.entry(in: editor) == newTerminal.id)
                #expect(state.layout.entry(in: previous) == terminal.id)
            case .fullArea:
                #expect(state.layout.leaves.map(\.entry) == [newTerminal.id])
            case .popup:
                #expect(state.layout == original.layout)
                #expect(state.popup?.entry == newTerminal.id)
            case .leftPane:
                #expect(state.layout.root == .split(.horizontal,
                                                    first: .leaf(state.layout.pane(containing: newTerminal.id)!, entry: newTerminal.id),
                                                    second: original.layout.root!))
            case .rightPane:
                #expect(state.layout.root == .split(.horizontal,
                                                    first: original.layout.root!,
                                                    second: .leaf(state.layout.pane(containing: newTerminal.id)!, entry: newTerminal.id)))
            case .topPane:
                #expect(state.layout.entry(in: editor) == newTerminal.id)
                #expect(state.layout.leaves.count == 2)
            case .bottomPane:
                #expect(state.layout.entry(in: previous) == newTerminal.id)
                #expect(state.layout.leaves.count == 2)
            }
            // An entry already in a pane is only focused, whatever the setting.
            var shown = original
            shown.open(terminal, placement: placement)
            #expect(shown.layout.leaves.map(\.entry) == original.layout.leaves.map(\.entry))
            #expect(shown.layout.focusedPane == previous)
        }
        // Every placement group has a built-in setting with expected defaults.
        for group in EntryPlacementGroup.allCases {
            let descriptor = SettingsRegistry.builtIn.descriptor(forKey: group.key.rawValue)
            #expect(descriptor != nil)
            #expect(descriptor?.defaultValue == .string(group.defaultPlacement.rawValue))
        }
        #expect(EntryPlacementGroup.chats.defaultPlacement == .rightPane)
        #expect(EntryPlacementGroup.terminal.defaultPlacement == .bottomPane)
        #expect(EntryPlacementGroup.files.defaultPlacement == .currentPane)
        #expect(EntryPlacementGroup.sourceControl.defaultPlacement == .currentPane)
        #expect(EntryPlacementGroup.utilities.defaultPlacement == .popup)
        #expect(EntryPlacementGroup.navigation.defaultPlacement == .currentPane)
    }

    // MARK: Drop zones

    @Test func centerReplacesAndEdgesSplit() {
        #expect(DropZone.zone(at: CGPoint(x: 200, y: 100), in: size) == .replace)
        #expect(DropZone.zone(at: CGPoint(x: 390, y: 100), in: size) == .split(.right))
        #expect(DropZone.zone(at: CGPoint(x: 10, y: 100), in: size) == .split(.left))
        #expect(DropZone.zone(at: CGPoint(x: 200, y: 5), in: size) == .split(.top))
        #expect(DropZone.zone(at: CGPoint(x: 200, y: 195), in: size) == .split(.bottom))
    }

    @Test func bandIsAQuarterOfTheSize() {
        #expect(DropZone.zone(at: CGPoint(x: 99, y: 100), in: size) == .split(.left))
        #expect(DropZone.zone(at: CGPoint(x: 101, y: 100), in: size) == .replace)
        #expect(DropZone.zone(at: CGPoint(x: 200, y: 49), in: size) == .split(.top))
        #expect(DropZone.zone(at: CGPoint(x: 200, y: 51), in: size) == .replace)
    }

    @Test func cornersGoToTheNearerEdgeInProportion() {
        // 4 pt from the left (1%) vs 20 pt from the top (10%): left.
        #expect(DropZone.zone(at: CGPoint(x: 4, y: 20), in: size) == .split(.left))
        // 40 pt from the left (10%) vs 5 pt from the bottom (2.5%): bottom.
        #expect(DropZone.zone(at: CGPoint(x: 40, y: 195), in: size) == .split(.bottom))
        // Exact diagonal tie goes to the side.
        #expect(DropZone.zone(at: CGPoint(x: 0, y: 0), in: size) == .split(.left))
        #expect(DropZone.zone(at: CGPoint(x: 400, y: 200), in: size) == .split(.right))
    }

    @Test func anEntrysOwnPaneIsOneZone() {
        var layout = MainAreaLayout()
        let a = layout.open("a")
        let b = layout.open("b", at: .split(a, .right))
        let edge = CGPoint(x: 390, y: 100)
        #expect(DropZone.zone(dragging: "a", over: a, in: layout, at: edge, size: size) == .replace)
        #expect(DropZone.zone(dragging: "a", over: b, in: layout, at: edge, size: size) == .split(.right))
        #expect(DropZone.zone(dragging: nil, over: a, in: layout, at: edge, size: size) == .split(.right))
    }

    @Test func pointsOutsideClampAndEmptySizeReplaces() {
        #expect(DropZone.zone(at: CGPoint(x: 500, y: 100), in: size) == .split(.right))
        #expect(DropZone.zone(at: CGPoint(x: 5, y: 5), in: .zero) == .replace)
    }

    // MARK: Drops

    @Test func dropOnCenterReplacesAndOnEdgeSplits() {
        var state = MainAreaState()
        let a = state.open(file("a"))
        state.open(file("b"), at: DropZone.split(.right).location(in: a))
        #expect(state.layout.leaves.map(\.entry) == ["a", "b"])
        #expect(state.layout.root == .split(.horizontal, first: .leaf(a, entry: "a"), second: .leaf(2, entry: "b")))
        state.open(file("c"), at: DropZone.replace.location(in: a))
        #expect(state.layout.leaves.map(\.entry) == ["c", "b"])
        state.open(file("d"), at: DropZone.split(.top).location(in: 2))
        #expect(state.layout.root == .split(.horizontal, first: .leaf(a, entry: "c"),
                                            second: .split(.vertical, first: .leaf(3, entry: "d"), second: .leaf(2, entry: "b"))))
        #expect(state.layout.focusedEntry == "d")
    }

    @Test func droppingAnOpenEntryMovesIt() {
        var state = MainAreaState()
        let a = state.open(file("a"))
        let b = state.open(file("b"), at: .split(a, .right))
        let c = state.open(file("c"), at: .split(b, .right))
        state.open(file("a"), at: .split(c, .bottom))
        #expect(state.layout.leaves.map(\.entry).sorted() == ["a", "b", "c"])
        #expect(state.layout.leaves.count == 3)
        #expect(state.layout.pane(containing: "a") != a)
        // Dropped on its own pane: only focused.
        let own = state.layout.pane(containing: "b")!
        state.open(file("b"), at: .split(own, .left))
        #expect(state.layout.leaves.count == 3)
        #expect(state.layout.focusedPane == own)
    }

    // MARK: Default open

    @Test func defaultOpenReplacesFocusedPaneWithoutHiddenSplitMemory() {
        var state = MainAreaState()
        let lexer = state.open(file("lexer"))
        let tokens = state.open(file("tokens"), at: .split(lexer, .bottom))
        state.close(tokens)
        #expect(state.layout.leaves.map(\.entry) == ["lexer"])
        // Reopening replaces the focused pane instead of unexpectedly re-splitting.
        state.open(file("tokens"))
        #expect(state.layout.leaves.map(\.entry) == ["tokens"])
        #expect(state.layout.focusedPane == lexer)
    }

    @Test func openAlreadyShownEntryJustFocuses() {
        var state = MainAreaState()
        let a = state.open(file("a"))
        let b = state.open(file("b"), at: .split(a, .right))
        #expect(state.layout.focusedPane == b)
        state.open(file("a"))
        #expect(state.layout.focusedPane == a)
        #expect(state.layout.leaves.count == 2)
    }

    // MARK: Persistence

    private func tempFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "pre-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func fileRoundTripsLayoutSplitFractionsAndRecents() throws {
        let main = try tempFolder()
        defer { try? FileManager.default.removeItem(at: main) }
        let a = main.appending(path: "a.txt"), b = main.appending(path: "b.txt")
        try "a".write(to: a, atomically: true, encoding: .utf8)
        try "b".write(to: b, atomically: true, encoding: .utf8)
        var state = MainAreaState()
        let ida = SmartEntry(id: "file:" + a.path, kind: .file, title: "a.txt")
        let idb = SmartEntry(id: "file:" + b.path, kind: .file, title: "b.txt")
        let va = state.open(ida)
        let vb = state.open(idb, at: .split(va, .right))
        let divider = SplitGeometry.Divider.ID(first: va, second: vb)
        state.setSplitFraction(0.72, for: divider)
        let saved = MainAreaStore.File(state: state, recentFiles: [b.path, a.path])
        try MainAreaStore.save(saved, main: main)
        #expect(FileManager.default.fileExists(atPath: PreFolder.url(main: main).appending(path: ".gitignore").path))
        let loaded = try #require(MainAreaStore.load(main: main))
        #expect(loaded == saved)
        #expect(loaded.state.layout.focusedPane == 2)
        #expect(loaded.state.layout.splitFraction(for: divider) == 0.72)
        // Pane IDs keep counting after a restore.
        var restored = loaded.state
        let c = main.appending(path: "c.txt")
        try "c".write(to: c, atomically: true, encoding: .utf8)
        #expect(restored.open(SmartEntry(id: "file:" + c.path, kind: .file, title: "c"), at: .split(2, .bottom)) == 3)
        // Outer divider fraction survives adding a nested split.
        #expect(restored.layout.splitFraction(for: divider) == 0.72)
    }

    @Test func missingFileIsPrunedAndOuterSplitFractionSurvivesInnerCollapse() throws {
        let main = try tempFolder()
        defer { try? FileManager.default.removeItem(at: main) }
        let a = main.appending(path: "a.txt")
        let b = main.appending(path: "b.txt")
        let c = main.appending(path: "c.txt")
        try "a".write(to: a, atomically: true, encoding: .utf8)
        try "b".write(to: b, atomically: true, encoding: .utf8)
        try "c".write(to: c, atomically: true, encoding: .utf8)
        var state = MainAreaState()
        let ida = SmartEntry(id: "file:" + a.path, kind: .file, title: "a")
        let idb = SmartEntry(id: "file:" + b.path, kind: .file, title: "b")
        let idc = SmartEntry(id: "file:" + c.path, kind: .file, title: "c")
        let va = state.open(ida)
        let vb = state.open(idb, at: .split(va, .right))
        let vc = state.open(idc, at: .split(vb, .bottom))
        state.setSplitFraction(0.68, for: SplitGeometry.Divider.ID(first: va, second: vb))
        state.setSplitFraction(0.35, for: SplitGeometry.Divider.ID(first: vb, second: vc))
        try MainAreaStore.save(.init(state: state, recentFiles: [c.path, b.path, a.path]), main: main)
        // Delete b: the inner split (vb, vc) collapses to vc, and the outer split migrates from (va, vb) to (va, vc).
        try FileManager.default.removeItem(at: b)
        let loaded = try #require(MainAreaStore.load(main: main))
        #expect(loaded.state.layout.root == .split(.horizontal, first: .leaf(va, entry: ida.id), second: .leaf(vc, entry: idc.id)))
        #expect(loaded.state.layout.splitFraction(for: SplitGeometry.Divider.ID(first: va, second: vc)) == 0.68)
        #expect(loaded.state.layout.splitFractions.count == 1)
        #expect(loaded.recentFiles == [c.path, a.path])
    }

    @Test func fileReplacedByDirectoryIsPrunedOnLoad() throws {
        let main = try tempFolder()
        defer { try? FileManager.default.removeItem(at: main) }
        let a = main.appending(path: "a.txt")
        let b = main.appending(path: "b.txt")
        try "a".write(to: a, atomically: true, encoding: .utf8)
        try "b".write(to: b, atomically: true, encoding: .utf8)
        var state = MainAreaState()
        let ida = SmartEntry(id: "file:" + a.path, kind: .file, title: "a")
        let idb = SmartEntry(id: "file:" + b.path, kind: .file, title: "b")
        let va = state.open(ida)
        state.open(idb, at: .split(va, .right))
        try MainAreaStore.save(.init(state: state, recentFiles: [b.path, a.path]), main: main)
        // Replace b.txt with a directory of the same name: file: entry must be pruned cleanly.
        try FileManager.default.removeItem(at: b)
        try FileManager.default.createDirectory(at: b, withIntermediateDirectories: true)
        let loaded = try #require(MainAreaStore.load(main: main))
        #expect(loaded.state.layout.root == .leaf(va, entry: ida.id))
        #expect(loaded.recentFiles == [a.path])
    }

    @Test func missingFileIsPrunedAndItsSplitCollapses() throws {
        let main = try tempFolder()
        defer { try? FileManager.default.removeItem(at: main) }
        let a = main.appending(path: "a.txt"), b = main.appending(path: "b.txt")
        try "a".write(to: a, atomically: true, encoding: .utf8)
        try "b".write(to: b, atomically: true, encoding: .utf8)
        var state = MainAreaState()
        let ida = SmartEntry(id: "file:" + a.path, kind: .file, title: "a")
        let idb = SmartEntry(id: "file:" + b.path, kind: .file, title: "b")
        let va = state.open(ida)
        state.open(idb, at: .split(va, .right))
        try MainAreaStore.save(.init(state: state, recentFiles: [b.path, a.path]), main: main)
        try FileManager.default.removeItem(at: b)
        let loaded = try #require(MainAreaStore.load(main: main))
        #expect(loaded.state.layout.root == .leaf(va, entry: ida.id))
        #expect(loaded.state.layout.focusedPane == va)
        #expect(loaded.recentFiles == [a.path])
    }

    @Test func nothingIsWrittenForAnEmptyNeverSavedState() throws {
        let main = try tempFolder()
        defer { try? FileManager.default.removeItem(at: main) }
        try MainAreaStore.save(.init(state: MainAreaState(), recentFiles: []), main: main)
        #expect(!FileManager.default.fileExists(atPath: PreFolder.url(main: main).path))
        #expect(MainAreaStore.load(main: main) == nil)
    }
}
