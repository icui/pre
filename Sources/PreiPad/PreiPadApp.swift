#if os(iOS)
import EditorCore
import PreHostClient
import PreHostUI
import PreWorkspaceUI
import SwiftUI

@main
struct PreiPadApp: App {
    private let model: IPadModel
    private let hosts: HostsModel

    init() {
        SampleFixture.installIfRequested()
        #if canImport(PreGit)
        GitProbe.runIfRequested()
        GitRemoteProbe.runIfRequested()
        #endif
        HostProbe.runIfRequested()
        let library = ProjectLibrary(documents: .documentsDirectory,
                                     listURL: .applicationSupportDirectory.appending(path: "Projects.json"))
        let model = IPadModel(library: library)
        LayoutFixture.applyIfRequested(to: model)
        // `-PreiPadHosts YES` (simulator checks only, see docs/TEMPORARY.md) opens Settings › Hosts.
        if UserDefaults.standard.bool(forKey: "PreiPadHosts") { model.showHosts() }
        self.model = model
        let hosts = HostsModel(listURL: ExecutionHostList.url(in: .applicationSupportDirectory), backend: IPadHostBackend(), localTarget: nil)
        model.hosts = hosts
        if !TextKitLab.enabled { model.connectRunHost() }
        #if canImport(PreGit)
        GitSSHProbe.runIfRequested(model)
        #endif
        TaskProbe.runIfRequested(model)
        PresentationProbe.runIfRequested(model)
        RemoteBuildProbe.runIfRequested(model, hosts)
        TerminalProbe.runIfRequested(model, hosts)
        self.hosts = hosts
    }

    var body: some Scene {
        // During card animations SwiftUI can call the lazy window builder on its
        // async renderer. Only return a value there. Observe changes in the views
        // and commands so workspace updates don't rebuild the scene.
        let root = WindowContent(model: model, hosts: hosts)
        WindowGroup { @Sendable in root }
            .commands { IPadCommands(model: model) }
    }
}

private struct WindowContent: View {
    let model: IPadModel
    let hosts: HostsModel

    var body: some View {
        if TextKitLab.enabled {
            TextKitLab()
        } else {
            RootView()
                .environmentObject(model)
                .environmentObject(hosts)
        }
    }
}

/// The iPad's menu bar and key commands: the Mac's command titles, shortcuts and availability
/// rules, routed to the same placement actions as taps.
struct IPadCommands: Commands {
    @ObservedObject var model: IPadModel

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            button(.settings)
        }
        CommandGroup(replacing: .saveItem) {
            button(.save)
            button(.close)
        }
        CommandGroup(after: .sidebar) {
            Divider()
            button(.home)
            button(.newChat)
            button(.newTerminalWithOptions)
            button(.nextUnread)
            button(.unifiedInput)
            button(.findInFiles)
            button(.togglePreview)
            button(.splitRight)
            button(.splitLeft)
            button(.splitAbove)
            button(.splitBelow)
            button(.closeSplit)
            button(.resetSplitSizes)
            Divider()
            button(.expandPopup)
        }
        CommandGroup(replacing: .help) {
            button(.userGuide)
        }
    }

    private func button(_ command: EditorCommand) -> some View {
        Button(command.descriptor.title) { model.perform(command) }
            .commandShortcut(command, model.commands)
            .disabled(!model.available(command))
    }
}

/// `-PreiPadFixture sample` (simulator checks only, see docs/TEMPORARY.md): writes a small
/// app-managed project and reopens its README, so a launch shows browsing and editing at once.
enum SampleFixture {
    static func installIfRequested() {
        guard UserDefaults.standard.string(forKey: "PreiPadFixture") == "sample" else { return }
        let root = URL.documentsDirectory.appending(path: "Sample", directoryHint: .isDirectory)
        var files = [
            "README.md": "# Sample\n\nAn app-managed project in On My iPad › Pre.\n",
            "Sources/App.swift": "import SwiftUI\n\n@main\nstruct App {}\n",
            "Notes/todo.txt": "Edit me, then press ⌘S.\n",
            "Changes.patch": """
            diff --git a/Sources/App.swift b/Sources/App.swift
            --- a/Sources/App.swift
            +++ b/Sources/App.swift
            @@ -1,4 +1,6 @@
             import SwiftUI
             
             @main
            -struct App {}
            +struct App {
            +    var title = "Sample"
            +}
            """
        ]
        // With a task fixture, a task to run it with (see FixtureTaskRunner).
        if UserDefaults.standard.string(forKey: "PreiPadTaskFixture") != nil {
            files[".pre/tasks.json"] = #"{"tasks": [{"label": "Build", "command": "swift", "args": ["build"]}]}"# + "\n"
        }
        for (path, text) in files {
            let url = root.appending(path: path)
            guard !FileManager.default.fileExists(atPath: url.path) else { continue }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
        var library = ProjectLibrary(documents: .documentsDirectory,
                                     listURL: .applicationSupportDirectory.appending(path: "Projects.json"))
        if let sample = library.projects.first(where: { $0.location == .appManaged(name: "Sample") }) {
            library.lastOpened = OpenedPlace(project: sample.id, file: try? RelativePath("README.md"))
            try? library.save()
        }
    }
}
/// `-PreiPadLayout split` (simulator checks only, see docs/TEMPORARY.md): with the sample project
/// open, shows README in a pane, the project folder split to its right, and the guide as a popup,
/// so one launch shows panes, a split and a popup without tapping. `-PreiPadLayout diff` shows
/// `Changes.patch` as a diff in one pane, `diff-narrow` adds the project folder beside it,
/// `blank` closes the right split to show the structured empty pane with Restore, and `palette`
/// opens the floating command palette over a split. `agents` shows Settings › Agents, and `chat` a
/// written chat with code, a table, a link and changed files.
enum LayoutFixture {
    @MainActor
    static func applyIfRequested(to model: IPadModel) {
        let fixture = UserDefaults.standard.string(forKey: "PreiPadLayout")
        guard ["split", "diff", "diff-narrow", "blank", "palette", "changes", "branch-diff", "agents", "chat"].contains(fixture ?? ""),
              let root = model.workspace?.root, let main = model.mainEntry else { return }
        for pane in model.area.layout.slots.map(\.pane) { model.close(pane, collapseSlot: true) }
        if let pane = model.area.layout.slots.first?.pane { model.close(pane) }
        if fixture == "diff" || fixture == "diff-narrow" {
            let patch = root.appending(path: "Changes.patch")
            model.open(model.entry(for: patch, isDirectory: false))
            model.previews.insert(patch)
            if fixture == "diff-narrow" { model.open(main, splitting: .right) }
            return
        }
        if fixture == "agents" { return model.showSettings(.agents) }
        if fixture == "chat" { return showChat(model) }
        if fixture == "changes" { return model.open(.changes(count: 0)) }
        if fixture == "branch-diff" {
            let path = UserDefaults.standard.string(forKey: "PreiPadBranchFile") ?? "README.md"
            return model.open(.branchDiff(path: path))
        }
        model.open(model.entry(for: root.appending(path: "README.md"), isDirectory: false))
        model.open(main, splitting: .right)
        if fixture == "blank" {
            if let right = model.area.layout.focusedPane { model.close(right) }
            return
        }
        if fixture == "palette" {
            model.setShowingCommands(true)
            return
        }
        model.perform(.userGuide)
    }

    @MainActor
    private static func showChat(_ model: IPadModel) {
        let chat = model.addChat()
        let file = ChatAttachment(kind: .file, title: "App.swift", text: "struct App {}", path: "Sources/App.swift")
        model.chats.update(chat.id) {
            $0.messages = [
                ChatMessage(role: .user, text: "Add a title to the app and compare the options.", attachments: [file], skills: ["plan"]),
                ChatMessage(role: .assistant, text: """
                The title is in [App.swift](Sources/App.swift). It uses `var` so a **preview** can change it:

                ```swift
                import SwiftUI

                struct App {
                    // Shown in the title bar.
                    var title = "Sample"
                    let limit: Int = 42
                }
                ```

                | Option | Changes at run time |
                | --- | --- |
                | `let` | No |
                | `var` | Yes |

                > Use `let` if nothing changes it.

                The area is $$A = \\pi r^2$$
                """)
            ]
            $0.pinnedContext = [PinnedChatContext(attachment: file, source: nil)]
            $0.addReview(changes: [RunFileChange(path: "Sources/App.swift", kind: .modified, before: .text("struct App {}\n"),
                                                 after: .text("struct App {\n    var title = \"Sample\"\n}\n"), isReported: true)])
        }
        if let chat = model.chats.session(chat.id) { model.open(chat.entry) }
    }
}
#else
@main
enum PreiPadUnsupportedHost {
    static func main() {
        fatalError("PreiPad is an iPadOS target; build it with scripts/build-ipad-sim.sh.")
    }
}
#endif
