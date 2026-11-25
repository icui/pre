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

/// File › Open Folder…, Add Reference Folder… and Open Recent.
struct FolderCommands: Commands {
    @ObservedObject var registry: WorkspaceRegistry
    @FocusedObject private var window: WorkspaceWindowModel?
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button(EditorCommand.openFolder.descriptor.title) {
                registry.chooseFolder(from: window, openWindow: openWindow)
            }
            .commandShortcut(.openFolder, window?.commands ?? CommandRegistry())
            Button(EditorCommand.addReference.descriptor.title) {
                if let window { registry.chooseReferences(for: window) }
            }
            .commandShortcut(.addReference, window?.commands ?? CommandRegistry())
            .disabled(window?.mainFolder == nil)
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
            Button(EditorCommand.newChat.descriptor.title) {
                window?.newChat()
            }
            .commandShortcut(.newChat, window?.commands ?? CommandRegistry())
            .disabled(window == nil)
            Button(EditorCommand.newTerminal.descriptor.title) {
                window?.newTerminal()
            }
            .commandShortcut(.newTerminal, window?.commands ?? CommandRegistry())
            .disabled(window?.mainFolder == nil)
            Button(EditorCommand.showTerminal.descriptor.title) {
                window?.showTerminal()
            }
            .commandShortcut(.showTerminal, window?.commands ?? CommandRegistry())
            .disabled(window?.mainFolder == nil)
            Button(EditorCommand.newFile.descriptor.title) {
                window?.promptNewFile()
            }
            .commandShortcut(.newFile, window?.commands ?? CommandRegistry())
            .disabled(window?.canCreateNewItem != true)

            Button(EditorCommand.newFolder.descriptor.title) {
                window?.promptNewFolder()
            }
            .commandShortcut(.newFolder, window?.commands ?? CommandRegistry())
            .disabled(window?.canCreateNewItem != true)

            Button(EditorCommand.renameFile.descriptor.title) {
                window?.promptRename()
            }
            .commandShortcut(.renameFile, window?.commands ?? CommandRegistry())
            .disabled(window?.canMutateTargetFileItem != true)

            Button(EditorCommand.duplicateFile.descriptor.title) {
                _ = window?.duplicateItem()
            }
            .commandShortcut(.duplicateFile, window?.commands ?? CommandRegistry())
            .disabled(window?.canMutateTargetFileItem != true)

            Button(EditorCommand.moveToTrash.descriptor.title) {
                window?.requestMoveToTrash()
            }
            .commandShortcut(.moveToTrash, window?.commands ?? CommandRegistry())
            .disabled(window?.canMutateTargetFileItem != true)

            Button(EditorCommand.revealInFinder.descriptor.title) {
                window?.revealInFinder()
            }
            .commandShortcut(.revealInFinder, window?.commands ?? CommandRegistry())
            .disabled(window?.canRevealTargetInFinder != true)
        }
    }
}

/// View › Pin in Sidebar / Unpin from Sidebar for the selected sidebar entry.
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
        }
    }
}

/// Edit › Toggle Comment, Indent, Outdent; View › Toggle Word Wrap.
struct EditorCommands: Commands {
    @FocusedObject private var window: WorkspaceWindowModel?

    var body: some Commands {
        CommandGroup(after: .textEditing) {
            Divider()
            Button(EditorCommand.toggleComment.descriptor.title) {
                window?.activeEditorBuffer?.toggleComment()
            }
            .commandShortcut(.toggleComment, window?.commands ?? CommandRegistry())
            .disabled(window?.activeEditorBuffer?.canToggleComment != true)

            Button(EditorCommand.indent.descriptor.title) {
                window?.activeEditorBuffer?.indent()
            }
            .commandShortcut(.indent, window?.commands ?? CommandRegistry())
            .disabled(window?.activeEditorBuffer == nil)

            Button(EditorCommand.outdent.descriptor.title) {
                window?.activeEditorBuffer?.outdent()
            }
            .commandShortcut(.outdent, window?.commands ?? CommandRegistry())
            .disabled(window?.activeEditorBuffer == nil)

            Divider()
            // Terminal's ⌘K; disabled outside a terminal.
            Button(EditorCommand.clearTerminal.descriptor.title) {
                window?.focusedTerminal?.clearScreen()
            }
            .commandShortcut(.clearTerminal, window?.commands ?? CommandRegistry())
            .disabled(window?.focusedTerminal == nil)

            Button(EditorCommand.clearTerminalScrollback.descriptor.title) {
                window?.focusedTerminal?.clearScrollback()
            }
            .commandShortcut(.clearTerminalScrollback, window?.commands ?? CommandRegistry())
            .disabled(window?.focusedTerminal == nil)
        }

        CommandGroup(after: .sidebar) {
            Divider()
            Button(EditorCommand.toggleWordWrap.descriptor.title) {
                window?.activeEditorBuffer?.toggleWordWrap()
            }
            .commandShortcut(.toggleWordWrap, window?.commands ?? CommandRegistry())
            .disabled(window?.activeEditorBuffer == nil)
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
            Button(EditorCommand.previousCursorPosition.descriptor.title) {
                window?.goToPreviousCursorPosition()
            }
            .commandShortcut(.previousCursorPosition, window?.commands ?? CommandRegistry())
            .disabled(window?.canGoToPreviousCursorPosition != true)

            Button(EditorCommand.nextCursorPosition.descriptor.title) {
                window?.goToNextCursorPosition()
            }
            .commandShortcut(.nextCursorPosition, window?.commands ?? CommandRegistry())
            .disabled(window?.canGoToNextCursorPosition != true)

            Button(EditorCommand.goToLine.descriptor.title) {
                window?.beginGoToLine()
            }
            .commandShortcut(.goToLine, window?.commands ?? CommandRegistry())
            .disabled(window?.activeEditorBuffer == nil)

            Divider()
            // Finder's Home shortcut. Home is pinned only while the window has no folder.
            Button {
                window?.showHome()
            } label: {
                Label("Home", systemImage: SmartEntry.Kind.home.symbolName)
            }
            .commandShortcut(.home, window?.commands ?? CommandRegistry())
            .disabled(window == nil)
            Button(EditorCommand.unifiedInput.descriptor.title) {
                window?.inputFocusRequest += 1
            }
            .commandShortcut(.unifiedInput, window?.commands ?? CommandRegistry())
            .disabled(window == nil)
            Divider()
            let entries = (window?.persistentEntries ?? []).filter { $0.kind != .home }
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                let button = Button {
                    window?.open(entry)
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
                Button(EditorCommand.find.descriptor.title) {
                    if let buffer = window?.activeEditorBuffer {
                        buffer.presentFindBar(showReplace: false)
                    } else {
                        sendTextFinder(.showFindInterface)
                    }
                }
                .commandShortcut(.find, window?.commands ?? CommandRegistry())
                .disabled(window?.activeEditorBuffer == nil)

                Button(EditorCommand.findAndReplace.descriptor.title) {
                    if let buffer = window?.activeEditorBuffer {
                        buffer.presentFindBar(showReplace: true)
                    } else {
                        sendTextFinder(.showReplaceInterface)
                    }
                }
                .commandShortcut(.findAndReplace, window?.commands ?? CommandRegistry())
                .disabled(window?.activeEditorBuffer == nil)

                Button(EditorCommand.findInFiles.descriptor.title) {
                    window?.showFindInFiles()
                }
                .commandShortcut(.findInFiles, window?.commands ?? CommandRegistry())
                .disabled(window?.mainFolder == nil)

                Divider()

                Button(EditorCommand.findNext.descriptor.title) {
                    if let buffer = window?.activeEditorBuffer {
                        buffer.findNext()
                    } else {
                        sendTextFinder(.nextMatch)
                    }
                }
                .commandShortcut(.findNext, window?.commands ?? CommandRegistry())
                .disabled(window?.activeEditorBuffer == nil)

                Button(EditorCommand.findPrevious.descriptor.title) {
                    if let buffer = window?.activeEditorBuffer {
                        buffer.findPrevious()
                    } else {
                        sendTextFinder(.previousMatch)
                    }
                }
                .commandShortcut(.findPrevious, window?.commands ?? CommandRegistry())
                .disabled(window?.activeEditorBuffer == nil)

                Button(EditorCommand.findSelection.descriptor.title) {
                    if let buffer = window?.activeEditorBuffer {
                        buffer.useSelectionForFind()
                    } else {
                        sendTextFinder(.setSearchString)
                    }
                }
                .commandShortcut(.findSelection, window?.commands ?? CommandRegistry())
                .disabled(window?.activeEditorBuffer == nil)
            }
        }
    }

    private func sendTextFinder(_ action: NSTextFinder.Action) {
        let item = NSMenuItem()
        item.tag = action.rawValue
        NSApp.sendAction(#selector(NSResponder.performTextFinderAction(_:)), to: nil, from: item)
    }
}

/// File › Close View (⌘W), Close Window (⇧⌘W), Save (⌘S) and Save All (⌥⌘S). Views are the
/// window's tabs, so ⌘W closes the open popup or the focused view first, and the window only
/// once no view is left, as closing the last tab does in Safari.
struct CloseAndSaveCommands: Commands {
    @FocusedObject private var window: WorkspaceWindowModel?
    @FocusedObject private var swipeCommands: SwipeController.CommandState?

    var body: some Commands {
        // Replaces the standard Close and Close All, which would close the whole window.
        CommandGroup(replacing: .saveItem) {
            Button(closeTitle) { close() }
                .commandShortcut(.close, window?.commands ?? CommandRegistry())
            Button(EditorCommand.closeWindow.descriptor.title) { NSApp.keyWindow?.performClose(nil) }
                .commandShortcut(.closeWindow, window?.commands ?? CommandRegistry())
            Button(EditorCommand.expandPopup.descriptor.title) { swipeCommands?.controller?.expandPopup() }
                .commandShortcut(.expandPopup, window?.commands ?? CommandRegistry())
                .disabled(swipeCommands?.isPopupPresented != true)
            Divider()
            Button(EditorCommand.compare.descriptor.title) {
                if let entry = window?.comparisonEntry { window?.fileModes[entry.id] = .comparison }
            }
            .commandShortcut(.compare, window?.commands ?? CommandRegistry())
            .disabled(window?.comparisonEntry == nil)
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
        if window?.layout.focusedView != nil { return "Close View" }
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
        } else if window.layout.focusedView != nil {
            window.requestCloseView()
        } else {
            key.performClose(nil)
        }
    }
}

/// Tasks menu: lists user-defined workspace and global tasks, Show Problems (⇧⌘M),
/// Configure Tasks…, and Edit Workspace / Global Tasks / Create Example Tasks File.
struct TaskCommands: Commands {
    @FocusedObject private var window: WorkspaceWindowModel?

    var body: some Commands {
        CommandMenu("Tasks") {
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
            Button(EditorCommand.showProblems.descriptor.title) {
                window?.showProblems()
            }
            .commandShortcut(.showProblems, window?.commands ?? CommandRegistry())
            .disabled(window == nil)
            Divider()
            Button(EditorCommand.configureTasks.descriptor.title) {
                window?.showTasksEditor(asPopup: true)
            }
            .commandShortcut(.configureTasks, window?.commands ?? CommandRegistry())
            .disabled(window == nil)
            Button(EditorCommand.editWorkspaceTasks.descriptor.title) {
                window?.editWorkspaceTasks()
            }
            .commandShortcut(.editWorkspaceTasks, window?.commands ?? CommandRegistry())
            .disabled(window?.mainFolder == nil)
            Button(EditorCommand.editGlobalTasks.descriptor.title) {
                window?.editGlobalTasks()
            }
            .commandShortcut(.editGlobalTasks, window?.commands ?? CommandRegistry())
            .disabled(window == nil)
            Button(EditorCommand.createExampleTasks.descriptor.title) {
                window?.createExampleTasks()
            }
            .commandShortcut(.createExampleTasks, window?.commands ?? CommandRegistry())
            .disabled(window?.mainFolder == nil)
        }
    }
}

/// Edit › Undo and Redo. With text focused they send the standard actions; otherwise they
/// undo/redo workspace file operations, sidebar closes, or the focused view's file buffer.
struct UndoCommands: Commands {
    @FocusedObject private var window: WorkspaceWindowModel?

    var body: some Commands {
        CommandGroup(replacing: .undoRedo) {
            Button(window?.windowUndoTitle ?? "Undo") { perform(undo: true) }
                .commandShortcut(.undo, window?.commands ?? CommandRegistry())
            Button(window?.windowRedoTitle ?? "Redo") { perform(undo: false) }
                .commandShortcut(.redo, window?.commands ?? CommandRegistry())
        }
    }

    private func perform(undo: Bool) {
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
