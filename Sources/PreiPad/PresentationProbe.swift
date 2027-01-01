#if os(iOS)
import EditorCore
import PreCore
import PreHostClient
import PreWorkspaceUI
import SwiftUI
import UIKit

/// `-PreiPadPresentationProbe YES` with `-PreiPadFixture sample` (simulator checks only, see
/// docs/TEMPORARY.md): moves README between pane, popup and sidebar through the same model calls
/// as the buttons and gestures, including reopening before a card has finished closing, and
/// prints whether its text view, selection and unsaved text survive.
@MainActor
enum PresentationProbe {
    private static var gaps: [Double] = []
    private static var lastFrame: CFTimeInterval = 0
    private static var failures = 0

    @MainActor private final class Ticker: NSObject {
        @objc func tick(_ link: CADisplayLink) {
            if PresentationProbe.lastFrame > 0 {
                PresentationProbe.gaps.append(link.timestamp - PresentationProbe.lastFrame)
            }
            PresentationProbe.lastFrame = link.timestamp
        }
    }
    private static let ticker = Ticker()

    static func runIfRequested(_ model: IPadModel) {
        guard UserDefaults.standard.bool(forKey: "PreiPadPresentationProbe") else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            if UserDefaults.standard.string(forKey: "PreiPadLayout") == "chat" {
                await chat(model)
                await terminal(model)
                return log("done failures=\(failures)")
            }
            for pane in model.area.layout.slots.map(\.pane) { model.close(pane, collapseSlot: true) }
            await wait(300)
            if UserDefaults.standard.string(forKey: "PreiPadLayout") == "windows" {
                await windows(model)
                return log("done failures=\(failures)")
            }
            // Slowed down, only the moves a recording needs to show.
            if Motion.scale > 1 { await show(model) } else { await run(model) }
            log("done failures=\(failures)")
        }
    }

    private static func log(_ text: String) { print("[presentation] \(text)"); fflush(stdout) }

    private static func check(_ name: String, _ passed: Bool, _ detail: String = "") {
        if !passed { failures += 1 }
        log("\(passed ? "ok  " : "FAIL") \(name) \(detail)")
    }

    private static func wait(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }

    private static var window: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
    }

    private static func views<T: UIView>(_ type: T.Type, in root: UIView?) -> [T] {
        guard let root else { return [] }
        return (root as? T).map { [$0] } ?? [] + root.subviews.flatMap { views(type, in: $0) }
    }

    private static func editors(containing marker: String) -> [UITextView] {
        views(UITextView.self, in: window).filter { $0.text.contains(marker) }
    }

    private static func describe(_ view: UIView?) -> String {
        guard let view else { return "none" }
        let f = view.convert(view.bounds, to: nil)
        return "\(ObjectIdentifier(view).hashValue & 0xffffff) [\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height))]"
    }

    private static func layoutFile() -> UInt64 {
        let folder = URL.applicationSupportDirectory.appending(path: "Layouts")
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.reduce(0) { sum, url in
            sum &+ (((try? FileManager.default.attributesOfItem(atPath: url.path))?[.systemFileNumber] as? UInt64) ?? 0)
        }
    }

    private static func run(_ model: IPadModel) async {
        guard let root = model.workspace?.root, let main = model.mainEntry else { return log("no workspace") }
        let link = CADisplayLink(target: ticker, selector: #selector(Ticker.tick(_:)))
        link.add(to: .main, forMode: .common)
        let url = root.appending(path: "README.md")
        let readme = model.entry(for: url, isDirectory: false)
        model.open(readme)
        await wait(800)
        model.binding(for: url).wrappedValue = "# Probe draft\n\nUnsaved text that must survive.\n"
        await wait(300)
        guard let first = editors(containing: "Probe draft").first else { return log("no editor") }
        let selection = NSRange(location: 4, length: 5)
        first.becomeFirstResponder()
        first.selectedRange = selection
        await wait(200)

        func editorState(_ step: String) {
            let found = editors(containing: "Probe draft")
            check(step, found.count == 1 && found.first === first && found.first?.selectedRange == selection,
                  "editors=\(found.count) same=\(found.first === first) sel=\(found.first.map { "\($0.selectedRange)" } ?? "-") focus=\(found.first?.isFirstResponder == true) \(describe(found.first))")
        }
        editorState("pane")
        let hasRow = model.cards.row(readme.id) != nil
        model.showPopup(readme, fromSidebar: true)
        check("sidebar floats the existing pane", hasRow && model.area.popup?.entry == readme.id
              && model.cards.state.moves[readme.id] == nil && model.cards.overlay?.subviews.isEmpty == true)
        await wait(600)
        editorState("pane to popup")
        model.expandPopup()
        await wait(600)
        editorState("popup to pane")
        if let pane = model.area.layout.focusedPane { model.minimizePane(pane) }
        await wait(60)
        model.open(readme)
        await wait(30)
        editorState("reopened after 60 ms, sampled 30 ms later")
        await wait(700)
        editorState("reopened, settled")
        model.showPopup(readme)
        await wait(50)
        model.closePopup()
        await wait(50)
        model.showPopup(readme)
        await wait(600)
        editorState("popup closed and reopened mid-flight")
        model.expandPopup()
        await wait(500)

        func leftovers(_ step: String) {
            check(step, model.cards.overlay?.subviews.isEmpty == true && model.cards.state.moves.isEmpty,
                  "overlay=\(model.cards.overlay?.subviews.count ?? -1) moves=\(model.cards.state.moves.count)")
        }

        // A pinch: drift back, then a change of target, then past the threshold.
        let middle = CGPoint(x: model.canvasFrame.width / 2, y: model.canvasFrame.height / 2)
        let before = model.area
        _ = model.cards.beginPinch(at: middle)
        model.cards.changePinch(scale: 0.8)
        await wait(80)
        model.cards.cancelTracking()
        await wait(300)
        check("pinch cancelled", model.area == before && model.cards.tracking.pinched == nil)
        editorState("after cancelled pinch")
        if let stale = model.cards.beginPinch(at: middle) {
            model.showPopup(readme)
            await wait(50)
            model.minimizeCard(stale)
            check("pinch on a replaced card", model.area.popup?.entry == readme.id)
            await wait(400)
            model.expandPopup()
            await wait(400)
        }
        if let target = model.cards.beginPinch(at: middle) {
            model.cards.changePinch(scale: 0.7)
            await wait(80)
            model.minimizeCard(target)
            check("pinch minimizes", !model.area.shownEntries.contains(readme.id))
            await path("pinch to sidebar", model, samples: 4)
            model.open(readme)
            await path("turned around", model, samples: 6)
            await wait(500)
            editorState("pinched and reopened")
        }
        leftovers("settled")

        model.closePopup()
        if let pane = model.area.layout.pane(containing: readme.id) { model.minimizePane(pane) }
        await wait(500)
        model.showPopup(readme, fromSidebar: true)
        await path("row to popup", model, samples: 8)
        await wait(500)
        leftovers("popup landed")
        model.closePopup()
        await wait(60)
        model.cards.settle()
        leftovers("settled early")
        model.open(readme)
        await wait(500)

        gaps = []
        lastFrame = 0
        var most = 0
        for index in 0..<30 {
            if let pane = model.area.layout.pane(containing: readme.id) { model.minimizePane(pane) }
            await wait(20 + index * 7 % 160)
            if index.isMultiple(of: 2) { model.open(readme) } else { model.showPopup(readme, fromSidebar: true) }
            await wait(20 + index * 11 % 160)
            most = max(most, editors(containing: "Probe draft").count)
            if model.area.popup != nil { model.expandPopup() }
            await wait(20)
        }
        await wait(600)
        let late = gaps.filter { $0 > 0.025 }.count
        check("30 rapid reversals", most <= 1 && editors(containing: "Probe draft").count == 1,
              "most at once=\(most) frames=\(gaps.count) late=\(late) worst=\(Int((gaps.max() ?? 0) * 1000)) ms")
        leftovers("after reversals")

        // The window changes size while a card is on its way.
        if let pane = model.area.layout.pane(containing: readme.id) { model.minimizePane(pane) }
        await wait(50)
        let canvas = model.canvasFrame
        model.canvasFrame = canvas.insetBy(dx: 40, dy: 0)
        leftovers("resized mid-flight")
        model.canvasFrame = canvas
        model.open(readme)
        await wait(500)

        model.reduceMotion = true
        model.showPopup(readme, fromSidebar: true)
        await wait(400)
        model.closePopup()
        await wait(30)
        model.open(readme)
        await wait(400)
        check("Reduce Motion", editors(containing: "Probe draft").count == 1 && model.area.layout.pane(containing: readme.id) != nil)
        leftovers("Reduce Motion settled")
        model.reduceMotion = false

        model.open(main, splitting: .right)
        await wait(600)
        divider(model)
        await stackedPopups(model, root: root, main: main, readme: readme)
        check("draft kept", model.buffers[url]?.isEdited == true && model.buffers[url]?.text.contains("Unsaved text") == true)
    }

    private static func stackedPopups(_ model: IPadModel, root: URL, main: SmartEntry, readme: SmartEntry) async {
        // From a pane, openLink opens a popup for an entry not in a pane, and focuses one that is.
        let diff = SmartEntry.gitDiff(group: "Unstaged", path: "README.md")
        model.openLink(readme)
        check("link from pane focuses existing pane", model.area.popups.isEmpty && model.area.layout.focusedEntry == readme.id)
        model.openLink(diff)
        await wait(300)
        check("link from pane opens new popup", model.area.popups.map(\.entry) == [diff.id])
        model.closePopup()
        await wait(300)

        // From a popup, Working Changes (showChanges), links to entries in panes, and folder/utility
        // actions all stack a new popup, and reopening the top popup stays a popup.
        let changes = model.git?.changes ?? .changes(count: 0)
        model.showPopup(changes)
        await wait(300)
        model.showChanges(diff, of: nil, group: "Unstaged")
        await wait(300)
        check("Working Changes stacks popup", model.area.popups.map(\.entry) == [changes.id, diff.id])
        model.openLink(readme)
        await wait(300)
        check("link to pane entry stacks popup", model.area.popups.map(\.entry) == [changes.id, diff.id, readme.id])
        model.openFromView(readme, inPopup: true)
        check("reopening top popup stays popup", model.area.popups.map(\.entry) == [changes.id, diff.id, readme.id])
        model.closePopup()
        await wait(300)
        check("closing stacked popup returns entry to pane",
              model.area.popups.map(\.entry) == [changes.id, diff.id] && model.area.layout.pane(containing: readme.id) != nil)
        model.openContainingFolder(root.appending(path: "README.md"))
        await wait(300)
        check("Open Containing Folder stacks popup", model.area.popups.map(\.entry) == [changes.id, diff.id, main.id],
              "popups=\(model.area.popups.map(\.entry))")
        model.showProblems()
        await wait(300)
        check("Show Problems stacks popup", model.area.popups.last?.entry == SmartEntry.problemsID && model.area.popups.count == 4,
              "popups=\(model.area.popups.map(\.entry))")
        while model.area.popup != nil {
            model.closePopup()
            await wait(250)
        }
        await wait(400)
        check("stacked popups dismissed cleanly", model.area.popups.isEmpty && model.cards.state.moves.isEmpty,
              "popups=\(model.area.popups.count) moves=\(model.cards.state.moves.count)")
    }

    /// `-PreiPadLayout chat`: Settings opens and closes over a chat.
    private static func chat(_ model: IPadModel) async {
        let link = CADisplayLink(target: ticker, selector: #selector(Ticker.tick(_:)))
        link.add(to: .main, forMode: .common)
        await wait(500)
        func texts() -> [ObjectIdentifier] {
            views(UITextView.self, in: window).filter { $0.text.contains("Changes at run time") || $0.text.contains("changes it") || $0.text.contains("title is in") }
                .map { ObjectIdentifier($0) }
        }
        let before = texts()
        gaps = []
        lastFrame = 0
        for index in 0..<20 {
            model.perform(.settings)
            await wait(30 + index * 13 % 260)
            model.closePopup()
            await wait(30 + index * 17 % 260)
        }
        await wait(600)
        check("Settings over a chat", !before.isEmpty && texts() == before && model.area.popups.isEmpty && model.cards.state.moves.isEmpty,
              "texts=\(before.count) same=\(texts() == before) frames=\(gaps.count) late=\(gaps.filter { $0 > 0.025 }.count) worst=\(Int((gaps.max() ?? 0) * 1000)) ms")
    }

    /// A terminal with the keyboard, minimized and reopened over the chat. Its host doesn't
    /// exist, so nothing connects; the view and its scrollback are real.
    private static func terminal(_ model: IPadModel) async {
        let record = HostTerminalRecord(hostID: UUID(), hostName: "probe", instance: UUID(),
                                        run: ExecutionRun(worktree: Worktree(workspace: .init(), host: .init()), kind: .terminal),
                                        path: "/")
        // Resolve a starting terminal while its sidebar animation still covers the canvas.
        guard let root = model.workspace?.root else { return check("terminal workspace", false) }
        let starting = model.terminals.add(startingOn: record.hostID, hostName: record.hostName,
                                           directory: nil, workingDirectory: root)
        model.showPopup(starting.entry, fromSidebar: true, sourceEntryID: SmartEntry.terminalLauncherID)
        check("terminal opens under cover", model.cards.state.moves[starting.id] != nil
              && model.cards.overlay?.subviews.count == 2)
        guard let session = model.terminals.started(starting.id, as: record) else { return check("terminal started", false) }
        model.renameInLayout(starting.id, to: session.entry)
        await wait(500)
        check("terminal started during opening", model.cards.state.topPopup?.entry == session.id
              && model.cards.state.moves.isEmpty && model.cards.overlay?.subviews.isEmpty == true)
        guard let terminal = model.hostTerminals[session.id]?.view else { return check("terminal", false, "no view") }
        for line in 0..<300 { terminal.feed(text: "line \(line)\r\n") }
        _ = terminal.becomeFirstResponder()
        await wait(400)
        let focused = terminal.isFirstResponder
        var attached = 0
        func size() -> String { "\(terminal.getTerminal().cols)x\(terminal.getTerminal().rows)" }
        gaps = []
        lastFrame = 0
        for index in 0..<30 {
            // As a pinch does it.
            let target = model.cards.beginPinch(at: CGPoint(x: model.canvasFrame.width / 2, y: model.canvasFrame.height / 2))
            for step in 1...4 { model.cards.changePinch(scale: 1 - CGFloat(step) * 0.08); await wait(12) }
            if let target { model.minimizeCard(target) }
            await wait(10 + index * 17 % 240)
            if index.isMultiple(of: 2) { model.showPopup(session.entry) } else { model.open(session.entry); await wait(30); model.showPopup(session.entry) }
            _ = terminal.becomeFirstResponder()
            await wait(20 + index * 7 % 120)
            attached = max(attached, views(IPadTerminalView.self, in: window).count)
        }
        await wait(700)
        let late = gaps.filter { $0 > 0.025 }.count, worst = Int((gaps.max() ?? 0) * 1000), frames = gaps.count
        // A pinch only scales the terminal. Its rows and columns stay.
        let resting = size()
        var resized = false
        let pinched = model.cards.beginPinch(at: CGPoint(x: model.canvasFrame.width / 2, y: model.canvasFrame.height / 2)) != nil
        for step in 1...10 { model.cards.changePinch(scale: 1 - CGFloat(step) * 0.04); await wait(30); resized = resized || size() != resting }
        model.cards.cancelTracking()
        await wait(400)
        let text = String(decoding: terminal.getTerminal().getBufferAsData(), as: UTF8.self)
        check("focused terminal, 30 pinches", focused && attached == 1 && pinched && !resized && size() == resting && terminal.window != nil && text.contains("line 0") && text.contains("line 299"),
              "focused=\(focused) attached=\(attached) resized while scaling=\(resized) size=\(size()) moves=\(model.cards.state.moves.count) frames=\(frames) late=\(late) worst=\(worst) ms")
        func key(_ command: EditorCommand) -> String? { model.commands.menuBinding(command)?.key }
        // What UIKit would match a key press against, from the terminal up.
        func answers(_ input: String, _ flags: UIKeyModifierFlags) -> Bool {
            sequence(first: terminal as UIResponder, next: \.next).contains {
                $0.keyCommands?.contains { $0.input == input && $0.modifierFlags == flags } == true
            }
        }
        check("terminal shortcuts", key(.clearTerminal) == "cmd+k" && key(.clearTerminalScrollback) == "cmd+opt+k"
              && key(.newTerminal) == "cmd+n" && key(.showTerminal) == "cmd+j" && key(.newChat) == nil && answers("`", .control),
              "clear=\(key(.clearTerminal) ?? "-") new=\(key(.newTerminal) ?? "-") show=\(key(.showTerminal) ?? "-") chat=\(key(.newChat) ?? "-") ctrl+`=\(answers("`", .control))")
        // A popup's close button answers Esc, except where a terminal takes it.
        func popupTakesEscape() -> Bool {
            var controller = window?.rootViewController
            while let next = controller?.presentedViewController { controller = next }
            return (controller?.keyCommands ?? []).contains { $0.input == UIKeyCommand.inputEscape }
        }
        let terminalKeepsEscape = model.area.popup?.entry == session.id && !popupTakesEscape()
        model.showPopup(.settings())
        await wait(600)
        let settingsTakes = popupTakesEscape()
        model.closePopup()
        await wait(600)
        check("Esc in popups", terminalKeepsEscape && settingsTakes, "terminal keeps=\(terminalKeepsEscape) settings closes=\(settingsTakes)")
        check("Option types characters", !terminal.optionAsMetaKey)
        model.perform(.clearTerminal)
        await wait(200)
        check("Clear Screen", !String(decoding: terminal.getTerminal().getBufferAsData(), as: UTF8.self).contains("line"))
        model.closePopup()
        await wait(600)
        model.open(model.entry(for: root.appending(path: "README.md"), isDirectory: false), asPopup: false)
        await wait(600)
        check("file and pane shortcuts", key(.newFile) == "cmd+n" && key(.newFolder) == "cmd+shift+n" && key(.openFolder) == "cmd+shift+o"
              && key(.closeOtherPanes) == "cmd+opt+w" && key(.showProblems) == "cmd+shift+m")
        model.perform(.newFile)
        check("New File beside the file", model.fileAction == .file && model.actionURL.map(FileNode.canonical) == FileNode.canonical(root),
              "at \(model.actionURL?.path ?? "-")")
        model.fileAction = nil
        await wait(600)
        let paneBefore = model.area.layout
        model.perform(.newFile, asPopup: true)
        model.fileAction = nil
        model.actionName = "probe-\(UUID().uuidString).txt"
        let created = model.actionURL?.appending(path: model.actionName)
        model.apply(.file)
        await wait(1000)
        check("New File as a popup", model.area.popup?.entry == created.map { model.entry(for: $0, isDirectory: false).id } && model.area.layout == paneBefore)
        model.closePopup()
        if let created { try? FileManager.default.removeItem(at: created) }
        await wait(600)
        let before = model.area.activeEntry
        let chatKey = key(.newChat)
        model.perform(.showTerminal)
        await wait(800)
        let shown = model.focusedTerminalID == session.id, typing = terminal.isFirstResponder
        model.perform(.showTerminal)
        await wait(800)
        check("Show Terminal and back", before != session.id && shown && typing && model.area.activeEntry == before && chatKey == "cmd+k",
              "before=\(before ?? "-") shown=\(shown) typing=\(typing) after=\(model.area.activeEntry ?? "-") chat=\(chatKey ?? "-")")
        // One whose host can't be reached, opened last, doesn't stand in for the working one.
        let failed = model.terminals.add(startingOn: UUID(), hostName: "unreachable", directory: nil, workingDirectory: root)
        model.open(failed.entry, asPopup: false)
        model.terminals.setFailure("unreachable", for: failed.id)
        await wait(600)
        let failedKeys = key(.clearTerminal) == nil && key(.newChat) == "cmd+k"
        model.open(model.entry(for: root.appending(path: "README.md"), isDirectory: false), asPopup: false)
        await wait(600)
        model.perform(.showTerminal)
        await wait(800)
        check("Show Terminal skips a failed one", failedKeys && model.focusedTerminalID == session.id,
              "failedKeys=\(failedKeys) after=\(model.area.activeEntry ?? "-")")
        model.terminals.remove(failed.id)
        model.removeFromLayout(failed.id)
        model.forgetHostTerminal(session.id)
        await wait(400)
        check("terminal removed", views(IPadTerminalView.self, in: window).isEmpty && model.cards.overlay?.subviews.isEmpty == true)
    }

    /// `-PreiPadLayout windows`: cards move in the window in use while a second one is open.
    private static func windows(_ model: IPadModel) async {
        guard let root = model.workspace?.root else { return log("no workspace") }
        let readme = model.entry(for: root.appending(path: "README.md"), isDirectory: false)
        func scenes() -> [UIWindowScene] { UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene } }
        guard let first = scenes().first else { return log("no workspace") }
        func moves(_ step: String, in scene: UIWindowScene?) async {
            model.open(readme)
            await wait(700)
            let hasRow = model.cards.row(readme.id) != nil
            let frame = model.cards.canvas.map { $0.convert($0.bounds, to: nil) }
            let canvasMatches = frame.map { abs($0.minX - model.canvasFrame.minX) < 1 && abs($0.width - model.canvasFrame.width) < 1 } == true
            if let pane = model.area.layout.pane(containing: readme.id) { model.minimizePane(pane) }
            let overlay = model.cards.overlay
            check(step, scene != nil && overlay?.window?.windowScene === scene && model.cards.canvas?.window?.windowScene === scene
                  && overlay?.subviews.count == 1 && hasRow && canvasMatches,
                  "scenes=\(scenes().count) moving=\(overlay?.subviews.count ?? -1) row=\(hasRow) canvas=\(canvasMatches)")
            await wait(700)
        }
        await moves("one window", in: first)
        let draft = model.binding(for: root.appending(path: "README.md"))
        let original = draft.wrappedValue
        draft.wrappedValue += "Window draft"
        let name = "Window-\(UUID().uuidString)"
        model.createProject(named: name)
        guard let temporary = model.library.projects.first(where: { $0.name == name }) else {
            return check("temporary project created", false)
        }
        defer {
            try? FileManager.default.removeItem(at: model.library.documents.appending(path: name))
            try? FileManager.default.removeItem(at: model.layoutURL(temporary.id))
            model.refreshProjects()
        }
        await wait(3000)
        let second = scenes().first { $0 !== first }
        let other = model.projects.windows.allObjects.first { $0 !== model }
        check("independent project", second != nil && other?.workspace?.root.lastPathComponent == name
              && other?.cards.canvas?.window?.windowScene === second && model.workspace?.root == root)
        check("unsaved changes belong to first window", first.closureConfirmation != nil
              && second?.closureConfirmation == nil && draft.wrappedValue == original + "Window draft"
              && other?.buffers.isEmpty == true)
        draft.wrappedValue = original
        if let id = model.selectedProject { other?.openProject(id) }
        await wait(2500)
        check("reuse project", scenes().count == 2 && first.activationState == .foregroundActive && first.closureConfirmation == nil)
        await moves("back in the first", in: first)
        func close(_ scene: UIWindowScene) async {
            if scene.activationState != .foregroundActive {
                UIApplication.shared.activateSceneSession(for: .init(session: scene.session)) { log("activate before close: \($0)") }
                for _ in 0..<30 where scene.activationState != .foregroundActive { await wait(100) }
            }
            UIApplication.shared.requestSceneSessionDestruction(scene.session, options: nil) { log("closing: \($0)") }
            for tick in 0..<20 where scenes().contains(scene) {
                await wait(500)
                if [0, 4, 9, 19].contains(tick) {
                    log("close t=\(tick+1) state=\(scene.activationState.rawValue) connected=\(scenes().count) sessions=\(UIApplication.shared.openSessions.count)")
                }
            }
        }
        guard let second else { return }
        // Simulate a background scene reclamation while an edit is unsaved, then verify
        // reopening restores the draft, and verify discarding a session drops stashed edits.
        if let other, let otherRoot = other.workspace?.root {
            let note = otherRoot.appending(path: "Note.txt")
            try? "Original\n".write(to: note, atomically: true, encoding: .utf8)
            other.open(other.entry(for: note, isDirectory: false))
            await wait(400)
            other.binding(for: note).wrappedValue = "Edited in background\n"
            NotificationCenter.default.post(name: UIScene.didDisconnectNotification, object: second)
            check("background disconnect stashes edits", model.projects.stashedEdits[temporary.id]?.buffers[note]?.text == "Edited in background\n")
            // Re-registering isn't needed because we'll close `second` now, which discards the session.
            // First keep a copy to verify discard clears stashed edits for that session.
            let stashed = model.projects.stashedEdits[temporary.id]?.buffers ?? [:]
            model.projects.discardStashedEdits(for: [second.session.persistentIdentifier])
            check("discarded session drops stashed edits", model.projects.stashedEdits[temporary.id] == nil)
            // Put it back so reopening in the empty window below verifies restore end-to-end.
            model.projects.stashEdits(stashed, for: temporary.id, sessionID: "reclaimed")
        }
        await close(second)
        check("closed project released", model.projects.window(for: temporary.id) == nil, "scenes=\(scenes().count) models=\(model.projects.windows.count)")
        check("home disabled in project window", !model.available(.home) && model.entry(id: SmartEntry.homeID) == nil)
        model.openNewWindow()
        await wait(2400)
        guard let empty = model.projects.windows.allObjects.first(where: { $0 !== model && $0.selectedProject == nil }),
              let scene = empty.cards.canvas?.window?.windowScene else { return check("empty window", false) }
        let hadHome = empty.available(.home)
        empty.openProject(temporary.id)
        await wait(1000)
        let noteURL = empty.workspace?.root.appending(path: "Note.txt")
        let restoredDraft = noteURL.flatMap { empty.buffers[$0]?.text } == "Edited in background\n"
        check("empty window opens in place and restores draft", scenes().count == 2 && empty.workspace?.id == temporary.id
              && empty.cards.canvas?.window?.windowScene === scene && scene.title == name && hadHome && !empty.available(.home)
              && restoredDraft && scene.closureConfirmation != nil,
              "scenes=\(scenes().count) title=\(scene.title ?? "-") opened=\(empty.workspace?.id == temporary.id) draft=\(restoredDraft)")
        // Deleting the folder in Files while unsaved edits exist keeps the window and warns once.
        try? FileManager.default.removeItem(at: model.library.documents.appending(path: name))
        empty.refreshProjects()
        await wait(400)
        check("missing folder keeps unsaved edits", empty.isConnected && noteURL.flatMap { empty.buffers[$0]?.isEdited } == true && empty.message != nil)
        empty.message = nil
        // Once edits are gone, refreshProjects returns the window cleanly to an empty Home.
        if let noteURL { empty.dropFileState(at: noteURL) }
        empty.refreshProjects()
        await wait(800)
        let reset = model.projects.windows.allObjects.first { $0 !== model }
        check("missing folder resets clean window to home", !empty.isConnected && reset != nil && reset?.selectedProject == nil
              && reset?.available(.home) == true && scene.title == "Pre",
              "models=\(model.projects.windows.count) title=\(scene.title ?? "-")")
        await close(scene)
    }

    private static func show(_ model: IPadModel) async {
        guard let root = model.workspace?.root else { return log("no workspace") }
        let readme = model.entry(for: root.appending(path: "README.md"), isDirectory: false)
        let beat = Int(Motion.duration * 1000)
        model.open(readme)
        await wait(beat * 2)
        if let pane = model.area.layout.pane(containing: readme.id) {
            model.minimizePane(pane)
            await path("pane to row", model, samples: 6)
            await wait(beat)
        }
        model.showPopup(readme, fromSidebar: true)
        await path("row to popup", model, samples: 6)
        await wait(beat)
        model.closePopup()
        await wait(beat / 4)
        model.open(readme)
        await path("reopened as pane", model, samples: 6)
        await wait(beat)
    }

    /// Where the moving card is on screen, in window coordinates.
    private static func path(_ name: String, _ model: IPadModel, samples: Int) async {
        var frames: [String] = []
        for _ in 0..<samples {
            if let overlay = model.cards.overlay, let layer = overlay.subviews.last?.layer {
                let f = overlay.layer.convert((layer.presentation() ?? layer).frame, to: nil)
                frames.append("\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height))")
            } else { frames.append("landed") }
            await wait(Int(25 * Motion.scale))
        }
        log("     \(name): \(frames.joined(separator: " | "))")
    }

    private static func divider(_ model: IPadModel) {
        guard let id = SplitGeometry(root: model.area.layout.root, size: CGSize(width: 900, height: 900)).dividers.first?.id else {
            return log("no divider")
        }
        let last = layoutFile()
        model.setSplitFraction(0.42, for: id)
        check("divider commit saves", layoutFile() != last && model.area.layout.splitFractions.values.contains(0.42))
    }
}
#endif
