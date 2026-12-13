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

/// File › Open…, Open Workspace Folder…, Add Reference Folder… and Open Recent.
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
            windowCommandButton(.openItem, window)
            Button(EditorCommand.openFolder.descriptor.title) {
                registry.chooseFolder(from: window, openWindow: openWindow)
            }
            .commandShortcut(.openFolder, window?.commands ?? CommandRegistry())
            windowCommandButton(.addReference, window)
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
            windowCommandButton(.newChat, window)
            windowCommandButton(.toggleVoiceMode, window)
            windowCommandButton(.toggleVoiceMute, window)
            windowCommandButton(.newTerminal, window)
            windowCommandButton(.showTerminal, window)
            windowCommandButton(.newFile, window)
            windowCommandButton(.newFolder, window)

            windowCommandButton(.renameFile, window)
            windowCommandButton(.duplicateFile, window)

            windowCommandButton(.moveToTrash, window)
            Button(window?.openContainingFolderTarget?.isEnclosing == true
                   ? "Open Enclosing Folder"
                   : EditorCommand.openContainingFolder.descriptor.title) {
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

/// View › Show / Hide Sidebar, titled from the window's sidebar state. AppKit's own item validated
/// against the responder chain, so its title went stale. Full Screen is in `SidebarPinCommands`
/// for the same reason (AppKit's item also vanished when SwiftUI rebuilt the menu).
struct ViewCommands: Commands {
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
        }
    }
}

/// View › Pin in Sidebar / Unpin from Sidebar for the selected sidebar entry, and Enter / Exit
/// Full Screen.
struct SidebarPinCommands: Commands {
    @FocusedObject private var window: WorkspaceWindowModel?

    var body: some Commands {
        CommandGroup(after: .sidebar) {
            let entry = window?.selectedEntry
            let canToggle = entry.map { window?.canTogglePin($0) ?? false } ?? false
            Button(entry?.isPersistent == true ? "Unpin from Sidebar" : "Pin in Sidebar") {
                guard let window, let entry else { return }
                _ = window.dismissRevealedClose()
                window.togglePin(entry)
            }
            .commandShortcut(.togglePin, window?.commands ?? CommandRegistry())
            .disabled(!canToggle)
            Divider()
            // With the View menu's other items in `ViewCommands`, a second `after: .sidebar`
            // group there replaced this one, so Full Screen lives here.
            Button(window?.isFullScreen == true ? "Exit Full Screen" : "Enter Full Screen") {
                window?.window?.toggleFullScreen(nil)
            }
            .keyboardShortcut("f", modifiers: [.control, .command])
            .disabled(window?.window == nil)
        }
    }
}

/// Edit › Paste and Match Style, Toggle Comment, Indent, Outdent; View › Toggle Word Wrap.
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

        CommandGroup(after: .sidebar) {
            Divider()
            Menu("Layout") {
                windowCommandButton(.splitLeft, window)
                windowCommandButton(.splitRight, window)
                windowCommandButton(.splitAbove, window)
                windowCommandButton(.splitBelow, window)
                Divider()
                windowCommandButton(.resetSplitSizes, window)
            }
            Divider()
            windowCommandButton(.toggleWordWrap, window)
            windowCommandButton(.togglePreview, window)
            Divider()
            windowCommandButton(.zoomIn, window)
            windowCommandButton(.zoomOut, window)
            windowCommandButton(.resetZoom, window)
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
            windowCommandButton(.previousCursorPosition, window)
            windowCommandButton(.nextCursorPosition, window)
            windowCommandButton(.previousPrompt, window)
            windowCommandButton(.nextPrompt, window)
            windowCommandButton(.previousConflict, window)
            windowCommandButton(.nextConflict, window)

            windowCommandButton(.goToLine, window)

            Divider()
            // Finder's Home shortcut. Home is pinned only while the window has no folder.
            Button {
                window?.showHome()
            } label: {
                Label("Home", systemImage: SmartEntry.Kind.home.symbolName)
            }
            .commandShortcut(.home, window?.commands ?? CommandRegistry())
            .disabled(window == nil)
            windowCommandButton(.unifiedInput, window)
            windowCommandButton(.showHistory, window)
            windowCommandButton(.nextUnread, window)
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
            Divider()
            windowCommandButton(.restoreDefaultEntries, window)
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

/// File › Close Pane (⌘W), Close Split (⌥⇧⌘W), Close Other Panes (⌥⌘W), Close Window (⇧⌘W), Save (⌘S) and Save All (⌥⌘S). Panes are the
/// window's tabs, so ⌘W closes the open popup or the focused pane first, and the window only
/// once no pane is left, as closing the last tab does in Safari.
struct CloseAndSaveCommands: Commands {
    @FocusedObject private var window: WorkspaceWindowModel?
    @FocusedObject private var swipeCommands: SwipeController.CommandState?

    var body: some Commands {
        // Replaces the standard Close and Close All, which would close the whole window.
        CommandGroup(replacing: .saveItem) {
            Button(closeTitle) { close() }
                .commandShortcut(.close, window?.commands ?? CommandRegistry())
            windowCommandButton(.closeSplit, window)
            windowCommandButton(.closeOtherPanes, window)
            windowCommandButton(.reopenClosedPane, window)
            Button(EditorCommand.closeWindow.descriptor.title) { NSApp.keyWindow?.performClose(nil) }
                .commandShortcut(.closeWindow, window?.commands ?? CommandRegistry())
            Button(EditorCommand.expandPopup.descriptor.title) { swipeCommands?.controller?.expandPopup() }
                .commandShortcut(.expandPopup, window?.commands ?? CommandRegistry())
                .disabled(swipeCommands?.isPopupPresented != true)
            Divider()
            windowCommandButton(.compare, window)
            Button(EditorCommand.save.descriptor.title) { window?.saveActive() }
                .commandShortcut(.save, window?.commands ?? CommandRegistry())
                .disabled(window == nil)
            Button(EditorCommand.saveAll.descriptor.title) { window?.saveAll() }
                .commandShortcut(.saveAll, window?.commands ?? CommandRegistry())
                .disabled(window == nil)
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
            let tasks = window?.tasksCatalog.tasks ?? []
            if tasks.isEmpty {
                Text("No Tasks Defined")
            } else {
                ForEach(tasks, id: \.label) { task in
                    Button(task.label) {
                        window?.runTask(task)
                    }
                    .disabled(window?.mainFolder == nil)
                }
            }
            Divider()
            windowCommandButton(.showProblems, window)
            Divider()
            windowCommandButton(.configureTasks, window)
            windowCommandButton(.editWorkspaceTasks, window)
            windowCommandButton(.editGlobalTasks, window)
            windowCommandButton(.createExampleTasks, window)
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
