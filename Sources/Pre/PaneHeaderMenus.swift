import AppKit
import EditorCore
import PreHostClient
import PreWorkspaceUI
import SwiftUI

/// Right-click context menu for pane and popup headers, combining file, folder, and terminal
/// path actions (including a Finder-style Enclosing Folders submenu) with pane controls.
struct PaneHeaderContextMenu: View {
    let entry: SmartEntry?
    let isPopup: Bool
    @ObservedObject var window: WorkspaceWindowModel
    let close: () -> Void
    var closeSplit: (() -> Void)?
    var minimize: (() -> Void)?
    var expand: (() -> Void)?

    var body: some View {
        if let entry, let url = entry.url, entry.kind == .file || entry.kind.showsExplorer {
            let canonical = FileNode.canonical(url)
            let enclosing = FileOperations.enclosingFolders(for: canonical)
            let relative = window.relativePath(for: canonical)

            if entry.kind == .file {
                Button(EditorCommand.openContainingFolder.descriptor.title) {
                    window.openContainingFolder(canonical)
                }
                .disabled(!window.canOpenContainingFolder(canonical))

                if !enclosing.isEmpty {
                    Menu("Enclosing Folders") {
                        enclosingFolderItems(enclosing)
                    }
                }

                Button(EditorCommand.revealInFinder.descriptor.title) {
                    window.revealInFinder(canonical)
                }
                .disabled(!window.canRevealInFinder(canonical))

                Button("Copy Path") {
                    window.copyToPasteboard(canonical.path)
                }
                if let relative {
                    Button("Copy Relative Path") {
                        window.copyToPasteboard(relative)
                    }
                }
                if window.gitHubFileURL(canonical) != nil {
                    Button("Open on GitHub") { window.openFileOnGitHub(canonical) }
                }

                Divider()
                AddToChatAction(window: window) { window.fileChatContext(canonical) }
                Button("New Chat with File") { window.newChat(with: canonical) }

                if window.canMutateFileItem(canonical) {
                    Divider()
                    Button(EditorCommand.renameFile.descriptor.title) { window.promptRename(canonical) }
                    Button(EditorCommand.duplicateFile.descriptor.title) { _ = window.duplicateItem(canonical) }
                    Button(EditorCommand.moveToTrash.descriptor.title, role: .destructive) {
                        window.requestMoveToTrash(canonical)
                    }
                }
            } else {
                Button("Open Enclosing Folder") {
                    window.openEnclosingFolder(canonical)
                }
                .disabled(!window.canOpenEnclosingFolder(canonical))

                if !enclosing.isEmpty {
                    Menu("Enclosing Folders") {
                        enclosingFolderItems(enclosing)
                    }
                }

                Button(EditorCommand.revealInFinder.descriptor.title) {
                    window.revealInFinder(canonical)
                }
                .disabled(!window.canRevealInFinder(canonical))

                Button("Copy Path") {
                    window.copyToPasteboard(canonical.path)
                }
                if let relative {
                    Button("Copy Relative Path") {
                        window.copyToPasteboard(relative)
                    }
                }

                if entry.kind == .mainFolder {
                    let pre = PreFolder.url(main: canonical)
                    Button("Open .pre Folder") { window.openFolder(pre) }
                        .disabled(!FileManager.default.fileExists(atPath: pre.path))
                    Button("Reveal .pre in Finder") { NSWorkspace.shared.activateFileViewerSelecting([pre]) }
                        .disabled(!FileManager.default.fileExists(atPath: pre.path))
                }

                Divider()
                Button("New File…") { window.promptNewFile(in: canonical) }
                Button(EditorCommand.newFolder.descriptor.title) { window.promptNewFolder(in: canonical) }

                if window.canMutateFileItem(canonical) {
                    Divider()
                    Button(EditorCommand.renameFile.descriptor.title) { window.promptRename(canonical) }
                    Button(EditorCommand.duplicateFile.descriptor.title) { _ = window.duplicateItem(canonical) }
                    Button(EditorCommand.moveToTrash.descriptor.title, role: .destructive) {
                        window.requestMoveToTrash(canonical)
                    }
                }
            }

            Divider()
        } else if let entry, entry.kind == .terminal {
            if let controller = window.terminalControllers[entry.id] {
                if let remote = controller.remote {
                    HostTerminalHeaderMenuItems(remote: remote, window: window)
                } else if let fallback = window.terminals.session(entry.id)?.workingDirectory {
                    LocalTerminalHeaderMenuItems(controller: controller, fallbackDirectory: fallback, window: window)
                }
            } else if let directory = window.terminalDirectory(for: entry.id) {
                localTerminalDirectoryMenuItems(directory)
            }
        }
        if let entry {
            paneControls(for: entry)
        }
        Divider()
        Button(HeaderCustomization.paneHeaderTitle + "…") {
            window.headerCustomization = .paneHeader(entry?.kind, isPopup: isPopup)
        }
    }

    @ViewBuilder
    private func localTerminalDirectoryMenuItems(_ directory: URL) -> some View {
        LocalTerminalDirectoryMenuSection(directory: directory, window: window)
    }

    @ViewBuilder
    private func enclosingFolderItems(_ enclosing: [FileOperations.EnclosingFolder]) -> some View {
        EnclosingFolderMenuItems(enclosing: enclosing, window: window)
    }

    @ViewBuilder
    private func paneControls(for entry: SmartEntry) -> some View {
        let emptyPanePinURL = (entry.kind.showsExplorer ? entry.url : nil).flatMap {
            window.canPinFolderToEmptyPane($0) ? $0 : nil
        }
        let provisionalPane: MainAreaLayout.PaneID? = isPopup ? nil : window.layout.pane(containing: entry.id).flatMap {
            window.layout.isProvisional($0) ? $0 : nil
        }
        PaneControlMenuItems(
            isPopup: isPopup,
            keepPane: provisionalPane.map { pane in { window.commitProvisionalPane(pane) } },
            minimize: minimize,
            expand: expand,
            isPinnedInSidebar: window.canTogglePin(entry) ? entry.isPersistent : nil,
            toggleSidebarPin: window.canTogglePin(entry) ? { window.togglePin(entry) } : nil,
            isPinnedToEmptyPane: emptyPanePinURL.map { window.isFolderPinnedToEmptyPane($0) },
            toggleEmptyPanePin: emptyPanePinURL.map { url in { window.toggleEmptyPanePinnedFolder(url) } },
            close: close,
            canCloseSplit: window.layout.slots.count > 1,
            closeSplit: closeSplit
        )
    }
}

/// Transparent overlay on a file, folder, or local terminal pane title that intercepts ⌘-click
/// to present a Finder-style parent folder hierarchy menu. Plain clicks, drags, and right-clicks pass through.
struct PaneTitlePathPopup: NSViewRepresentable {
    let entry: SmartEntry
    let url: () -> URL?
    let window: WorkspaceWindowModel

    func makeNSView(context: Context) -> PathPopupView {
        let view = PathPopupView()
        view.update(entry: entry, url: url, windowModel: window)
        return view
    }

    func updateNSView(_ view: PathPopupView, context: Context) {
        view.update(entry: entry, url: url, windowModel: window)
    }

    final class PathPopupView: NSView {
        private var entry: SmartEntry?
        private var urlProvider: (() -> URL?)?
        private weak var windowModel: WorkspaceWindowModel?
        private var activeTarget: MenuTarget?

        override var isFlipped: Bool { true }
        override func isAccessibilityElement() -> Bool { false }

        func update(entry: SmartEntry, url: @escaping () -> URL?, windowModel: WorkspaceWindowModel) {
            self.entry = entry
            self.urlProvider = url
            self.windowModel = windowModel
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent,
                  event.type == .leftMouseDown,
                  event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command
            else { return nil }
            return super.hitTest(point)
        }

        override func mouseDown(with event: NSEvent) {
            guard let entry, let url = urlProvider?(), let windowModel else { return }
            let canonical = FileNode.canonical(url)
            let enclosing = FileOperations.enclosingFolders(for: canonical)
            let menu = NSMenu()
            menu.autoenablesItems = false

            let target = MenuTarget(windowModel: windowModel, currentFolder: entry.kind == .terminal ? canonical : nil, items: enclosing)
            activeTarget = target
            defer { activeTarget = nil }

            let currentItem: NSMenuItem
            if entry.kind == .terminal {
                currentItem = NSMenuItem(
                    title: PanePathMenuHelpers.displayName(for: canonical, in: windowModel),
                    action: #selector(MenuTarget.openCurrentFolder(_:)),
                    keyEquivalent: ""
                )
                currentItem.target = target
                currentItem.image = PanePathMenuHelpers.symbolImage(PanePathMenuHelpers.folderSymbol(for: canonical))
                currentItem.isEnabled = FileManager.default.fileExists(atPath: canonical.path)
            } else {
                let currentTitle = canonical.path == "/"
                    ? PanePathMenuHelpers.displayName(for: canonical, in: windowModel)
                    : entry.title
                currentItem = NSMenuItem(title: currentTitle, action: #selector(MenuTarget.ignoreCurrent(_:)), keyEquivalent: "")
                currentItem.target = target
                currentItem.image = IconPackRenderer.menuImage(for: entry, canonical: canonical)
                currentItem.isEnabled = true
            }
            menu.addItem(currentItem)

            for (index, item) in enclosing.enumerated() {
                let menuItem = NSMenuItem(
                    title: PanePathMenuHelpers.displayName(for: item.folder, in: windowModel),
                    action: #selector(MenuTarget.openEnclosing(_:)),
                    keyEquivalent: ""
                )
                menuItem.target = target
                menuItem.tag = index
                menuItem.image = PanePathMenuHelpers.symbolImage(PanePathMenuHelpers.folderSymbol(for: item.folder))
                menuItem.isEnabled = FileManager.default.fileExists(atPath: item.folder.path)
                menu.addItem(menuItem)
            }

            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.height + 2), in: self)
        }
    }

    @MainActor
    private final class MenuTarget: NSObject {
        weak var windowModel: WorkspaceWindowModel?
        let currentFolder: URL?
        let items: [FileOperations.EnclosingFolder]

        init(windowModel: WorkspaceWindowModel, currentFolder: URL?, items: [FileOperations.EnclosingFolder]) {
            self.windowModel = windowModel
            self.currentFolder = currentFolder
            self.items = items
        }

        @objc func ignoreCurrent(_ sender: NSMenuItem) {}

        @objc func openCurrentFolder(_ sender: NSMenuItem) {
            guard let currentFolder else { return }
            windowModel?.openFolder(currentFolder)
        }

        @objc func openEnclosing(_ sender: NSMenuItem) {
            let index = sender.tag
            guard index >= 0, index < items.count else { return }
            let item = items[index]
            windowModel?.openFolder(item.folder, selecting: item.child)
        }
    }
}

private struct LocalTerminalHeaderMenuItems: View {
    @ObservedObject var controller: TerminalController
    let fallbackDirectory: URL
    @ObservedObject var window: WorkspaceWindowModel

    var body: some View {
        let mapped = TerminalSession.mappedDirectory(controller.directory ?? fallbackDirectory, workspaceRoot: window.mainFolder)
        LocalTerminalDirectoryMenuSection(directory: mapped, window: window)
    }
}

private struct HostTerminalHeaderMenuItems: View {
    @ObservedObject var remote: RemoteTerminal
    @ObservedObject var window: WorkspaceWindowModel

    var body: some View {
        let remotePath = remote.terminal?.directory ?? remote.record.path
        Button("Copy Remote Path") {
            window.copyToPasteboard(remotePath)
        }
        Divider()
    }
}

private struct LocalTerminalDirectoryMenuSection: View {
    let directory: URL
    @ObservedObject var window: WorkspaceWindowModel

    var body: some View {
        let canonical = FileNode.canonical(directory)
        let enclosing = FileOperations.enclosingFolders(for: canonical)
        let relative = window.relativePath(for: canonical)

        Button(EditorCommand.openContainingFolder.descriptor.title) {
            window.openContainingFolder(canonical)
        }
        .disabled(!window.canOpenContainingFolder(canonical))

        Button("Open Enclosing Folder") {
            window.openEnclosingFolder(canonical)
        }
        .disabled(!window.canOpenEnclosingFolder(canonical))

        if !enclosing.isEmpty {
            Menu("Enclosing Folders") {
                EnclosingFolderMenuItems(enclosing: enclosing, window: window)
            }
        }

        Button(EditorCommand.revealInFinder.descriptor.title) {
            window.revealInFinder(canonical)
        }
        .disabled(!window.canRevealInFinder(canonical))

        Button("Copy Path") {
            window.copyToPasteboard(canonical.path)
        }
        if let relative {
            Button("Copy Relative Path") {
                window.copyToPasteboard(relative)
            }
        }

        Divider()
    }
}

private struct EnclosingFolderMenuItems: View {
    let enclosing: [FileOperations.EnclosingFolder]
    @ObservedObject var window: WorkspaceWindowModel

    var body: some View {
        ForEach(enclosing, id: \.folder) { item in
            Button {
                window.openFolder(item.folder, selecting: item.child)
            } label: {
                Label(
                    PanePathMenuHelpers.displayName(for: item.folder, in: window),
                    systemImage: PanePathMenuHelpers.folderSymbol(for: item.folder)
                )
            }
            .disabled(!FileManager.default.fileExists(atPath: item.folder.path))
        }
    }
}

private enum PanePathMenuHelpers {
    @MainActor static func displayName(for url: URL, in window: WorkspaceWindowModel?) -> String {
        if let window, url == window.mainFolder, let name = window.projectName { return name }
        return ContextMenuLabels.enclosingFolderDisplayName(for: url)
    }

    static func folderSymbol(for url: URL) -> String {
        ContextMenuLabels.enclosingFolderSymbol(for: url)
    }

    static func symbolImage(_ name: String) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        image?.isTemplate = true
        return image
    }
}
