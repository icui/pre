import EditorCore
import AppKit
import SwiftUI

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

/// The Go menu lists the focused window's persistent entries, hidden or not, so the menu bar
/// is a stable map of the app (DESIGN.md §2). Finder's Go menu mirrors its sidebar the same
/// way; ⌘1… follow Xcode's navigator shortcuts.
struct GoCommands: Commands {
    @FocusedObject private var window: WorkspaceWindowModel?

    var body: some Commands {
        CommandMenu("Go") {
            // Finder's Home shortcut. Home is pinned only while the window has no folder.
            Button {
                window?.showHome()
            } label: {
                Label("Home", systemImage: SmartEntry.Kind.home.symbolName)
            }
            .keyboardShortcut("h", modifiers: [.command, .shift])
            .disabled(window == nil)
            Divider()
            let entries = (window?.persistentEntries ?? []).filter { $0.kind != .home }
            ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                let button = Button {
                    window?.selection = entry.id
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
