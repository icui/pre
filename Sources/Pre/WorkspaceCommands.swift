import EditorCore
import AppKit
import SwiftUI

/// Pre › Settings… (`⌘,`): opens Settings inside the focused (or active) workspace window
/// as a popup smart entry, or opens a new Home window with Settings when zero windows are open.
struct SettingsCommands: Commands {
    @ObservedObject var registry: WorkspaceRegistry
    @FocusedObject private var window: WorkspaceWindowModel?
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button(EditorCommand.settings.descriptor.title) {
                openSettings()
            }
            .commandShortcut(.settings, window?.commands ?? CommandRegistry())
        }
    }

    private func openSettings() {
        if let target = window ?? registry.activeWindow ?? registry.windows.first {
            target.window?.makeKeyAndOrderFront(nil)
            target.showSettings()
        } else {
            registry.pendingUtility = .settings
            openWindow(id: WorkspaceWindow.sceneID)
        }
    }
}

/// File › Open… and Open Recent.
struct FolderCommands: Commands {
    @ObservedObject var registry: WorkspaceRegistry
    @FocusedObject private var window: WorkspaceWindowModel?
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Window") {
                openWindow(id: WorkspaceWindow.sceneID)
            }
            .keyboardShortcut(newWindowShortcut)
            windowCommandButton(.newFile, window)
            windowCommandButton(.newFolder, window)
            Divider()
            windowCommandButton(.openItem, window)
            Button("Clone Repository…") {
                if let target = window?.window ?? NSApp.mainWindow {
                    CloneRepository.present(on: target) { registry.open($0, from: window, openWindow: openWindow) }
                }
            }.disabled(window?.window == nil && NSApp.mainWindow == nil)
            Menu("Open Recent") {
                ForEach(registry.recents.urls, id: \.self) { url in
                    Button(url.lastPathComponent) {
                        registry.open(url, from: window, openWindow: openWindow)
                    }
                }
                Divider()
                Button("Clear Menu") { registry.clearRecents() }
                    .disabled(registry.recents.urls.isEmpty)
            }
            Divider()
            Button(EditorCommand.save.descriptor.title) { window?.saveActive() }
                .commandShortcut(.save, window?.commands ?? CommandRegistry())
                .disabled(window == nil)
            Button(EditorCommand.saveAll.descriptor.title) { window?.saveAll() }
                .commandShortcut(.saveAll, window?.commands ?? CommandRegistry())
                .disabled(window == nil)
            Divider()
            windowCommandButton(.renameFile, window)
            windowCommandButton(.duplicateFile, window)
            windowCommandButton(.moveToTrash, window)
            Divider()
            let target = window?.openContainingFolderTarget
            let folderTitle = target?.isEnclosing == true ? "Open Enclosing Folder"
                : target?.select != nil ? "Open Containing Folder" : EditorCommand.openContainingFolder.descriptor.title
            Button(folderTitle) {
                _ = window?.perform(.openContainingFolder)
            }
            .commandShortcut(.openContainingFolder, window?.commands ?? CommandRegistry())
            .disabled(window?.available(.openContainingFolder, entry: window?.selectedEntry) != true)
            windowCommandButton(.revealInFinder, window)
        }
    }

    private var newWindowShortcut: KeyboardShortcut? {
        if let window, window.commands.binding(forKey: "cmd+n", in: window.keyContext) != nil {
            return nil
        }
        return KeyboardShortcut("n", modifiers: .command)
    }
}

/// Keep the sidebar and full-screen titles in sync with the focused window.
struct ViewCommands: Commands {
    @FocusedObject private var swipeCommands: SwipeController.CommandState?
    @FocusedObject private var window: WorkspaceWindowModel?

    var body: some Commands {
        CommandGroup(replacing: .sidebar) {
            Button(window?.columnVisibility == .detailOnly ? "Show Sidebar" : "Hide Sidebar") {
                guard let window else { return }
                withAnimation(.smooth) {
                    window.columnVisibility = window.columnVisibility == .detailOnly ? .all : .detailOnly
                }
            }
            .keyboardShortcut("s", modifiers: [.control, .command])
            .disabled(window == nil)
            let entry = window?.selectedEntry
            let canToggle = entry.map { window?.canTogglePin($0) ?? false } ?? false
            Button(entry?.isPersistent == true ? "Unpin from Sidebar" : "Pin in Sidebar") {
                guard let window, let entry else { return }
                _ = window.dismissRevealedClose()
                window.togglePin(entry)
            }
            .commandShortcut(.togglePin, window?.commands ?? CommandRegistry())
            .disabled(!canToggle)
            windowCommandButton(.restoreDefaultEntries, window)
            Divider()
            Menu("Entry") {
                contextButtons([.openEntry, .peekEntry], window)
                Divider()
                contextButtons([.openRight, .openLeft, .openAbove, .openBelow], window)
                Divider()
                contextButtons([.closeEntry], window)
            }
            Menu("Layout") {
                windowCommandButton(.splitLeft, window)
                windowCommandButton(.splitRight, window)
                windowCommandButton(.splitAbove, window)
                windowCommandButton(.splitBelow, window)
                Divider()
                windowCommandButton(.resetSplitSizes, window)
                windowCommandButton(.closeSplit, window)
                Divider()
                Button(EditorCommand.expandPopup.descriptor.title) { swipeCommands?.controller?.expandPopup() }
                    .commandShortcut(.expandPopup, window?.commands ?? CommandRegistry())
                    .disabled(swipeCommands?.isPopupPresented != true)
            }
            Divider()
            windowCommandButton(.toggleWordWrap, window)
            windowCommandButton(.togglePreview, window)
            Divider()
            windowCommandButton(.zoomIn, window)
            windowCommandButton(.zoomOut, window)
            windowCommandButton(.resetZoom, window)
            Divider()
            Button(window?.isFullScreen == true ? "Exit Full Screen" : "Enter Full Screen") {
                window?.window?.toggleFullScreen(nil)
            }
            .keyboardShortcut("f", modifiers: [.control, .command])
            .disabled(window?.window == nil)
        }
    }
}

/// Edit menu additions.
struct EditorCommands: Commands {
    @FocusedObject private var window: WorkspaceWindowModel?

    var body: some Commands {
        CommandGroup(after: .pasteboard) {
            windowCommandButton(.pasteAndMatchStyle, window)
        }

        CommandGroup(after: .textEditing) {
            Divider()
            windowCommandButton(.toggleComment, window)
            windowCommandButton(.indent, window)
            windowCommandButton(.outdent, window)

            Divider()
            // Terminal's ⌘K; disabled outside a terminal.
            windowCommandButton(.clearTerminal, window)
            windowCommandButton(.clearTerminalScrollback, window)
        }
    }
}

/// The Go menu lists Previous/Next Cursor Position (⌃⌘← ⌃⌘→), Go to Line, Home,
/// the unified input box, and the focused window's persistent entries (hidden or not) so
/// the menu bar is a stable map of the app (DESIGN.md §2).
struct GoCommands: Commands {
    @FocusedObject private var window: WorkspaceWindowModel?

    var body: some Commands {
        CommandMenu("Go") {
            windowCommandButton(.unifiedInput, window)
            windowCommandButton(.goToLine, window)
            Divider()
            windowCommandButton(.previousCursorPosition, window)
            windowCommandButton(.nextCursorPosition, window)
            Divider()
            windowCommandButton(.previousPrompt, window)
            windowCommandButton(.nextPrompt, window)
            windowCommandButton(.nextUnread, window)
            Divider()
            windowCommandButton(.previousConflict, window)
            windowCommandButton(.nextConflict, window)
            Divider()
            // Finder's Home shortcut. Home is pinned only while the window has no folder.
            Button {
                window?.showHome()
            } label: {
                Label("Home", systemImage: SmartEntry.Kind.home.symbolName)
            }
            .commandShortcut(.home, window?.commands ?? CommandRegistry())
            .disabled(window == nil)
            windowCommandButton(.showHistory, window)
            Divider()
            let entries = (window?.persistentEntries ?? []).filter { $0.kind != .home }
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                let button = Button {
                    window?.open(entry, asConfigured: true)
                } label: {
                    Label(entry.title, systemImage: entry.kind.symbolName)
                }
                .disabled(window == nil)
                if index < 9 {
                    button.keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                } else {
                    button
                }
            }
        }
    }
}

/// Edit › Find. Routes in-page Find & Replace commands to the active `FileBuffer`'s modern
/// `EditorFindBar`, falling back to `NSTextFinder` if another responder handles it.
struct FindCommands: Commands {
    @FocusedObject private var window: WorkspaceWindowModel?
    var body: some Commands {
        CommandGroup(after: .textEditing) {
            Menu("Find") {
                windowCommandButton(.find, window)
                windowCommandButton(.findAndReplace, window)

                windowCommandButton(.findInFiles, window)

                Divider()

                windowCommandButton(.findNext, window)
                windowCommandButton(.findPrevious, window)

                windowCommandButton(.findSelection, window)
            }
        }
    }
}

/// File › Close Pane (⌘W), Close Other Panes (⌥⌘W) and Close Window (⇧⌘W). Panes are the
/// window's tabs, so ⌘W closes the open popup or the focused pane first, and the window only
/// once no pane is left, as closing the last tab does in Safari.
struct CloseCommands: Commands {
    @FocusedObject private var window: WorkspaceWindowModel?
    @FocusedObject private var swipeCommands: SwipeController.CommandState?

    var body: some Commands {
        // Replaces the standard Close and Close All, which would close the whole window.
        CommandGroup(replacing: .saveItem) {
            Button(closeTitle) { close() }
                .commandShortcut(.close, window?.commands ?? CommandRegistry())
            windowCommandButton(.closeOtherPanes, window)
            windowCommandButton(.reopenClosedPane, window)
            Button(EditorCommand.closeWindow.descriptor.title) { NSApp.keyWindow?.performClose(nil) }
                .commandShortcut(.closeWindow, window?.commands ?? CommandRegistry())
        }
    }

    private var closeTitle: String {
        if swipeCommands?.isPopupPresented == true { return "Close Popup" }
        if let pane = window?.layout.focusedPane {
            if window?.layout.isBlank(pane) == true {
                return (window?.layout.slots.count ?? 0) > 1 ? "Remove Empty Pane" : "Close Window"
            }
            return "Close Pane"
        }
        return "Close Window"
    }

    private func close() {
        // Another kind of window (an alert, etc.) is closed as usual.
        guard let window, let key = NSApp.keyWindow, key === window.window else {
            NSApp.keyWindow?.performClose(nil)
            return
        }
        if let swipe = swipeCommands?.controller, swipe.popup?.isPresented == true {
            swipe.dismissPopup()
        } else if let pane = window.layout.focusedPane {
            if window.layout.isBlank(pane), window.layout.slots.count <= 1 {
                key.performClose(nil)
            } else {
                window.requestClosePane(pane)
            }
        } else {
            key.performClose(nil)
        }
    }
}

/// Workspace › Tasks: lists user-defined workspace and global tasks, Show Problems (⇧⌘M),
/// Configure Tasks…, and Edit Workspace / Global Tasks / Create Example Tasks File.
struct TasksMenu: View {
    let window: WorkspaceWindowModel?

    var body: some View {
        Menu("Tasks") {
            if let window { TaskItems(window: window) } else { Text("No Tasks Defined") }
            Divider()
            RunDestinationMenus(window: window)
            Divider()
            windowCommandButton(.configureTasks, window)
            windowCommandButton(.editWorkspaceTasks, window)
            windowCommandButton(.editGlobalTasks, window)
            windowCommandButton(.createExampleTasks, window)
        }
    }
}

/// Observes the window, so tasks added while it is open are listed.
private struct TaskItems: View {
    @ObservedObject var window: WorkspaceWindowModel

    var body: some View {
        if window.tasksCatalog.tasks.isEmpty {
            Text("No Tasks Defined")
        } else {
            ForEach(window.tasksCatalog.tasks, id: \.label) { task in
                Button(task.label) { window.runTask(task) }
                    .disabled(window.mainFolder == nil)
            }
        }
    }
}

/// Edit › Undo and Redo. With text focused they send the standard actions; otherwise they
/// undo/redo workspace file operations, sidebar closes, or the focused pane's file buffer.
struct UndoCommands: Commands {
    @FocusedObject private var window: WorkspaceWindowModel?

    var body: some Commands {
        CommandGroup(replacing: .undoRedo) {
            Button(window?.windowUndoTitle ?? "Undo") { Self.perform(undo: true, window: window) }
                .commandShortcut(.undo, window?.commands ?? CommandRegistry())
            Button(window?.windowRedoTitle ?? "Redo") { Self.perform(undo: false, window: window) }
                .commandShortcut(.redo, window?.commands ?? CommandRegistry())
        }
    }

    static func perform(undo: Bool, window: WorkspaceWindowModel?) {
        if let window, NSApp.keyWindow === window.window {
            if undo, window.performWindowUndo() { return }
            if !undo, window.performWindowRedo() { return }
        }
        guard let window, NSApp.keyWindow === window.window, let buffer = window.unfocusedUndoBuffer else {
            NSApp.sendAction(undo ? Selector(("undo:")) : Selector(("redo:")), to: nil, from: nil)
            return
        }
        let manager = buffer.undoManager
        guard undo ? manager.canUndo : manager.canRedo else { NSSound.beep(); return }
        buffer.textView?.breakUndoCoalescing()
        if undo { manager.undo() } else { manager.redo() }
    }
}
