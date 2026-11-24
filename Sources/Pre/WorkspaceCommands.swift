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
            Button("Settings…") {
                openSettings()
            }
            .keyboardShortcut(",", modifiers: .command)
        }
    }

    private func openSettings() {
        if let target = window ?? registry.activeWindow ?? registry.windows.first {
            target.window?.makeKeyAndOrderFront(nil)
            target.showSettings()
        } else {
            registry.requestOpenSettingsOnNextWindow()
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
            Button("Open Folder…") {
                registry.chooseFolder(from: window, openWindow: openWindow)
            }
            .keyboardShortcut("o")
            Button("Add Reference Folder…") {
                if let window { registry.chooseReferences(for: window) }
            }
            .keyboardShortcut("o", modifiers: [.command, .option])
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
            .disabled(!canToggle)
        }
    }
}

/// The Go menu lists the focused window's persistent entries, hidden or not, so the menu bar
/// is a stable map of the app (DESIGN.md §2). Finder's Go menu mirrors its sidebar the same
/// way; ⌘1… follow Xcode's navigator shortcuts.
struct GoCommands: Commands {
    @FocusedObject private var window: WorkspaceWindowModel?

    var body: some Commands {
        CommandMenu("Go") {
            ForEach([false, true], id: \.self) { forward in
                let view = window?.layout.focusedView
                let next = view.flatMap { window?.destinations(in: $0, forward: forward).first?.offset }
                Button(forward ? "Forward" : "Back") {
                    if let view, let next { window?.navigate(in: view, offset: next) }
                }
                .keyboardShortcut(forward ? "]" : "[")
                .disabled(next == nil)
            }
            Divider()
            // Finder's Home shortcut. Home is pinned only while the window has no folder.
            Button {
                window?.showHome()
            } label: {
                Label("Home", systemImage: SmartEntry.Kind.home.symbolName)
            }
            .keyboardShortcut("h", modifiers: [.command, .shift])
            .disabled(window == nil)
            Button("Search, Create, Run…") {
                window?.inputFocusRequest += 1
            }
            .keyboardShortcut("k")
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

/// Edit › Find. SwiftUI's default Edit menu has no Find items, so ⌘F did nothing. These send
/// the standard text-finder action down the responder chain to the focused text view
/// (`usesFindBar`), and are disabled when none handles it.
struct FindCommands: Commands {
    var body: some Commands {
        CommandGroup(after: .textEditing) {
            Menu("Find") {
                finder("Find…", .showFindInterface, "f", [.command])
                finder("Find Next", .nextMatch, "g", [.command])
                finder("Find Previous", .previousMatch, "g", [.command, .shift])
                finder("Use Selection for Find", .setSearchString, "e", [.command])
            }
        }
    }

    private func finder(_ title: String, _ action: NSTextFinder.Action, _ key: KeyEquivalent,
                        _ modifiers: EventModifiers) -> some View {
        Button(title) {
            let item = NSMenuItem()
            item.tag = action.rawValue
            NSApp.sendAction(#selector(NSResponder.performTextFinderAction(_:)), to: nil, from: item)
        }
        .keyboardShortcut(key, modifiers: modifiers)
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
                .keyboardShortcut("w")
            Button("Close Window") { NSApp.keyWindow?.performClose(nil) }
                .keyboardShortcut("w", modifiers: [.command, .shift])
            Button("Expand Popup to View") { swipeCommands?.controller?.expandPopup() }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(swipeCommands?.isPopupPresented != true)
            Divider()
            Button("Compare with Last Commit") {
                if let entry = window?.comparisonEntry { window?.fileModes[entry.id] = .comparison }
            }
            .disabled(window?.comparisonEntry == nil)
            Button("Save") { window?.saveActive() }
                .keyboardShortcut("s")
                .disabled(window == nil)
            Button("Save All") { window?.saveAll() }
                .keyboardShortcut("s", modifiers: [.command, .option])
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

/// Edit › Undo and Redo. With text focused they send the standard actions; otherwise they
/// act on the focused view's file, so ⌘Z still works after a click on its sidebar row.
struct UndoCommands: Commands {
    @FocusedObject private var window: WorkspaceWindowModel?

    var body: some Commands {
        CommandGroup(replacing: .undoRedo) {
            Button(window?.sidebarUndoTitle ?? "Undo") { perform(undo: true) }
                .keyboardShortcut("z")
            Button("Redo") { perform(undo: false) }
                .keyboardShortcut("z", modifiers: [.command, .shift])
        }
    }

    private func perform(undo: Bool) {
        if undo, let window, NSApp.keyWindow === window.window, window.undoesSidebarClose {
            window.undoSidebarClose()
            return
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
