import PreWorkspaceUI
import EditorCore
import SwiftUI

@main
struct PreApp: App {
    @NSApplicationDelegateAdaptor(PreAppDelegate.self) private var appDelegate

    @Environment(\.openWindow) private var openWindow

    /// Keeps AppKit from adding menu items Pre draws itself or doesn't support. Runs before
    /// AppKit builds the menu; the app delegate's launch callbacks were too late on first launch.
    init() {
        // One window per folder, no window tabs: no Show Tab Bar / Show All Tabs.
        NSWindow.allowsAutomaticWindowTabbing = false
        // View › Enter Full Screen comes from `ViewCommands`.
        UserDefaults.standard.register(defaults: ["NSFullScreenMenuItemEverywhere": false])
    }

    var body: some Scene {
        let _ = appDelegate.workspaceWindowAction = openWindow
        // One window per folder: the value is the folder, so opening a folder that already has
        // a window brings that window forward, and restoration reopens each window's folder.
        WindowGroup(id: WorkspaceWindow.sceneID, for: URL.self) { $folder in
            if TextKitLab.enabled, Bundle.main.bundleIdentifier == "dev.ccui.pre.dev" {
                TextKitLab { url in
                    let buffer = FileBuffer(url: url)
                    let view = buffer.editorView
                    if !buffer.wordWrap { buffer.toggleWordWrap() }
                    return (buffer, view, view.scrollView)
                }
            } else {
                WorkspaceWindow(folder: $folder)
            }
        }
        .defaultSize(width: 1100, height: 720)
        // A thin title bar, about the height of Zed's.
        .windowToolbarStyle(.unifiedCompact)
        .commands {
            SettingsCommands(registry: .shared)
            FolderCommands(registry: .shared)
            CloseCommands()
            UndoCommands()
            ViewCommands()
            FindCommands()
            EditorCommands()
            GoCommands()
            ContextCommands(registry: .shared)
            GuideCommands()
            if Bundle.main.bundleIdentifier == "dev.ccui.pre.dev" {
                PrototypeCommands()
            }
        }
    }
}

/// Lets a person switch sidebar contents while the real entry sources don't exist yet.
/// Shown only in Pre Dev.
/// Also settable at launch: `open Pre.app --args -PreSidebarFixture overflow`; `workspace`,
/// the default, shows the window's real entries.
struct PrototypeCommands: Commands {
    @AppStorage(SidebarSource.defaultsKey) private var fixture = SidebarSource.workspace
    @AppStorage(SidebarSeparator.defaultsKey) private var separator = SidebarSeparator.gapLine.rawValue

    var body: some Commands {
        CommandMenu("Prototype") {
            Picker("Sidebar Contents", selection: $fixture) {
                Text("Workspace").tag(SidebarSource.workspace)
                Text("Mid-task").tag(SidebarFixture.midTask.rawValue)
                Text("Overflow").tag(SidebarFixture.overflow.rawValue)
                Text("Minimal").tag(SidebarFixture.minimal.rawValue)
            }
            .pickerStyle(.inline)
            Divider()
            Picker("Group Separator", selection: $separator) {
                Text("Gap").tag(SidebarSeparator.gap.rawValue)
                Text("Line").tag(SidebarSeparator.line.rawValue)
                Text("Gap with Line").tag(SidebarSeparator.gapLine.rawValue)
            }
            .pickerStyle(.inline)
            Divider()
            // Step 38: snapshot, disconnect and reviewed apply over localhost SSH.
            Button("Localhost Run Proof…") {
                guard let window = WorkspaceRegistry.shared.activeWindow, let root = window.git?.root,
                      let workspace = window.localWorkspace?.id else { return }
                window.runProof = RunProofController(root: root, workspace: workspace)
            }
        }
    }
}

extension SidebarFixture {
    static let defaultsKey = "PreSidebarFixture"
}
