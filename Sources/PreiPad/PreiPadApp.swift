#if os(iOS)
import Combine
import EditorCore
import PreCore
import PreHostClient
import PreHostUI
import PreWorkspaceUI
import SwiftUI

@main
struct PreiPadApp: App {
    @UIApplicationDelegateAdaptor(PreiPadAppDelegate.self) private var appDelegate
    private let projects: IPadProjects

    init() {
        SampleFixture.installIfRequested()
        #if canImport(PreGit)
        GitProbe.runIfRequested()
        GitRemoteProbe.runIfRequested()
        #endif
        HostProbe.runIfRequested()
        projects = IPadProjects()
    }

    var body: some Scene {
        let _ = (appDelegate.projects = projects)
        let projects = projects
        WindowGroup(id: ProjectWindow.sceneID, for: Identity<Workspace>.self) { @Sendable project in
            WindowContent(projects: projects, project: project)
        }
        .commands { IPadCommands() }
    }
}

final class PreiPadAppDelegate: NSObject, UIApplicationDelegate {
    weak var projects: IPadProjects?

    func application(_ application: UIApplication, didDiscardSceneSessions sceneSessions: Set<UISceneSession>) {
        let discarded = Set(sceneSessions.map(\.persistentIdentifier))
        projects?.discardStashedEdits(for: discarded)
    }
}

/// Only the catalog, device preferences and host connections span windows.
@MainActor
final class IPadProjects {
    var library = ProjectLibrary(documents: .documentsDirectory,
                                 listURL: .applicationSupportDirectory.appending(path: "Projects.json"))
    let hosts = HostsModel(listURL: ExecutionHostList.url(in: .applicationSupportDirectory), backend: IPadHostBackend(), localTarget: nil)
    let windows = NSHashTable<IPadModel>.weakObjects()
    /// Unsaved file edits from windows iPadOS disconnected in the background. Dropped when the
    /// scene session is discarded or when the project reopens.
    var stashedEdits: [Identity<Workspace>: (sessionID: String, buffers: [URL: Buffer])] = [:]
    private var didLaunchFirstWindow = false
    var taskTrust = TaskTrustStore.load(from: TaskTrustStore.defaultURL())
    let hostProfiles: HostAgentProfileStore
    private var profileChanges: AnyCancellable?

    init() {
        hostProfiles = HostAgentProfileStore(hosts: hosts)
        profileChanges = hostProfiles.objectWillChange.sink { [weak self] in self?.notifyWindows() }
    }

    func notifyWindows() {
        for window in windows.allObjects { window.objectWillChange.send() }
    }

    func stashEdits(_ buffers: [URL: Buffer], for project: Identity<Workspace>, sessionID: String) {
        let edited = buffers.filter { $0.value.isEdited }
        if edited.isEmpty {
            stashedEdits[project] = nil
        } else {
            stashedEdits[project] = (sessionID, edited)
        }
    }

    func takeStashedEdits(for project: Identity<Workspace>) -> [URL: Buffer] {
        stashedEdits.removeValue(forKey: project)?.buffers ?? [:]
    }

    func discardStashedEdits(for discardedSessions: Set<String>) {
        stashedEdits = stashedEdits.filter { !discardedSessions.contains($0.value.sessionID) }
    }

    func window(for id: Identity<Workspace>) -> IPadModel? {
        windows.allObjects.first { $0.selectedProject == id }
    }

    func makeWindow(for project: Identity<Workspace>?) -> IPadModel {
        let first = !didLaunchFirstWindow
        didLaunchFirstWindow = true
        let model = IPadModel(projects: self)
        windows.add(model)
        model.hosts = hosts
        if let project, library.project(project) != nil {
            model.openProject(project)
        } else if first, UserDefaults.standard.string(forKey: "PreiPadFixture") == "sample",
                  let sample = library.projects.first(where: { $0.location == .appManaged(name: "Sample") }) {
            model.openProject(sample.id)
        }
        guard first else { return model }
        LayoutFixture.applyIfRequested(to: model)
        // `-PreiPadHosts YES` (simulator checks only, see docs/TEMPORARY.md) opens Settings › Hosts.
        if UserDefaults.standard.bool(forKey: "PreiPadHosts") { model.showHosts() }
        #if canImport(PreGit)
        GitSSHProbe.runIfRequested(model)
        #endif
        TaskProbe.runIfRequested(model)
        PresentationProbe.runIfRequested(model)
        RemoteBuildProbe.runIfRequested(model, hosts)
        TerminalProbe.runIfRequested(model, hosts)
        return model
    }
}

// The async renderer can call the scene builder. Create the model lazily on the main actor.
private struct WindowContent: View {
    let projects: IPadProjects
    @Binding var project: Identity<Workspace>?
    @State private var generation = 0

    nonisolated init(projects: IPadProjects, project: Binding<Identity<Workspace>?>) {
        self.projects = projects
        _project = project
    }

    var body: some View {
        ProjectWindow(projects: projects, project: $project) {
            project = nil
            generation += 1
        }
        .id(generation)
        .environmentObject(projects.hosts)
    }
}

struct ProjectWindow: View {
    static let sceneID = "workspace"

    @StateObject private var group: ProjectWorkspaces<IPadModel>
    private var model: IPadModel { group.active }
    @Binding var project: Identity<Workspace>?
    let resetToHome: () -> Void
    @Environment(\.openWindow) private var openWindow

    init(projects: IPadProjects, project: Binding<Identity<Workspace>?>, resetToHome: @escaping () -> Void) {
        let initial = project.wrappedValue
        _group = StateObject(wrappedValue: ProjectWorkspaces(projects.makeWindow(for: initial)))
        _project = project
        self.resetToHome = resetToHome
    }

    var body: some View {
        RootView()
            .environmentObject(model)
            .focusedSceneObject(model)
            .background {
                WindowSceneBridge(model: model, title: model.projectTitle,
                                  hasEdits: model.workspaces?.all.contains(where: \.checkoutHasEdits) ?? model.checkoutHasEdits)
                    .id(ObjectIdentifier(model))
            }
            // The split view and toolbar stay through a switch, so each workspace gets these as it's shown.
            .onChange(of: ObjectIdentifier(model), initial: true) {
                model.openWindow = openWindow
                model.resetWindow = resetToHome
            }
            .onAppear {
                if let id = model.selectedProject { group.restore(key: id.value.uuidString) }
            }
            .onChange(of: model.selectedProject, initial: true) { _, id in project = id }
    }
}

/// Configure the scene that owns this view, including when multiple windows are visible.
private struct WindowSceneBridge: UIViewRepresentable {
    let model: IPadModel
    let title: String
    let hasEdits: Bool

    final class Anchor: UIView {
        weak var model: IPadModel?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let scene = window?.windowScene, let model else { return }
            // A switch replaces this view, but the scene and its close confirmation survive.
            let owner = model.workspaces?.main ?? model
            NotificationCenter.default.removeObserver(owner, name: UIScene.didDisconnectNotification, object: nil)
            NotificationCenter.default.addObserver(owner, selector: #selector(IPadModel.handleSceneDisconnect(_:)),
                                                   name: UIScene.didDisconnectNotification, object: scene)
            configure(scene, title: model.projectTitle, hasEdits: model.workspaces?.all.contains(where: \.checkoutHasEdits) ?? model.checkoutHasEdits)
        }

        /// `UIWindowScene.isFullScreen` works only in Mac Catalyst, so compare sizes. Every
        /// window resize lays this view out.
        override func layoutSubviews() {
            super.layoutSubviews()
            guard let window, let screen = window.windowScene?.screen, let cardWindow = model?.cards.window else { return }
            let isFullScreen = window.bounds.size == screen.bounds.size
            guard cardWindow.isFullScreen != isFullScreen else { return }
            // Not during layout: the sidebar reads this.
            DispatchQueue.main.async { cardWindow.isFullScreen = isFullScreen }
        }

        func configure(_ scene: UIWindowScene, title: String, hasEdits: Bool) {
            if scene.title != title { scene.title = title }
            guard (scene.closureConfirmation != nil) != hasEdits else { return }
            let owner = model?.workspaces?.main ?? model
            scene.closureConfirmation = hasEdits ? UISceneClosureConfirmation(
                title: "Discard unsaved edits?", message: "Closing this window discards unsaved changes to files.",
                actions: [UIAlertAction(title: "Discard Changes", style: .destructive) { [weak owner] _ in
                    owner?.discardOnDisconnect = true
                }]
            ) : nil
        }
    }

    func makeUIView(context: Context) -> Anchor {
        let anchor = Anchor()
        anchor.model = model
        return anchor
    }

    func updateUIView(_ view: Anchor, context: Context) {
        if let scene = view.window?.windowScene { view.configure(scene, title: title, hasEdits: hasEdits) }
    }
}

/// The iPad's menu bar and key commands: the Mac's command titles, shortcuts and availability
/// rules, routed to the same placement actions as taps.
struct IPadCommands: Commands {
    @FocusedObject private var model: IPadModel?
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            button(.settings)
        }
        CommandGroup(replacing: .newItem) {
            Button("New Window") { openWindow(id: ProjectWindow.sceneID) }
                .keyboardShortcut(newWindowShortcut)
            button(.newFile)
            button(.newFolder)
            button(.openFolder)
            button(.newWorkspace)
        }
        CommandGroup(replacing: .saveItem) {
            button(.save)
            button(.close)
            button(.closeOtherPanes)
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            button(.clearTerminal)
            button(.clearTerminalScrollback)
        }
        CommandGroup(after: .textEditing) {
            Menu("Find") {
                button(.find)
                button(.findAndReplace)
                button(.findInFiles)
                Divider()
                button(.findNext)
                button(.findPrevious)
                Divider()
                button(.findSelection)
            }
        }
        CommandGroup(after: .sidebar) {
            Divider()
            button(.home)
            button(.newChat)
            button(.newTerminal)
            button(.newTerminalWithOptions)
            button(.showTerminal)
            button(.showProblems)
            button(.nextUnread)
            button(.unifiedInput)
            button(.showHistory)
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
        CommandMenu("Plan") {
            ForEach(PlanModel.menuGroups, id: \.self) { group in
                Section {
                    if group == PlanModel.statusCommands {
                        Menu("Step Status") { ForEach(group, id: \.self) { button($0) } }
                    } else {
                        ForEach(group, id: \.self) { button($0) }
                    }
                }
            }
        }
        CommandGroup(replacing: .help) {
            button(.userGuide)
        }
    }

    /// ⌘N, unless it does something else where the focus is, such as New Chat in a chat.
    private var newWindowShortcut: KeyboardShortcut? {
        if let model, model.isRecordingShortcut || model.commands.binding(forKey: "cmd+n", in: model.commands.context) != nil { return nil }
        return KeyboardShortcut("n", modifiers: .command)
    }

    @ViewBuilder private func button(_ command: EditorCommand) -> some View {
        if let model {
            Button(command.descriptor.title) { model.perform(command) }
                .keyboardShortcut(model.commands.menuBinding(command).flatMap { KeyboardShortcut(chord: $0.key) })
                .disabled(!model.available(command))
        }
    }
}

/// Answers to the shortcuts no menu item shows: a command's other shortcuts, and those that ask
/// for a pane or popup.
struct ShortcutsOutsideMenus: View {
    @EnvironmentObject private var model: IPadModel

    var body: some View {
        ZStack {
            ForEach(model.commands.bindingsOutsideMenus, id: \.self) { binding in
                Button(binding.command.descriptor.title) { model.perform(binding.command, asPopup: binding.popup) }
                    .keyboardShortcut(KeyboardShortcut(chord: binding.key))
                    .disabled(!model.available(binding.command))
            }
            if model.escapeClosesFind {
                Button("Close Find") { model.activeFind?.closeFind() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        // UIKit rebuilds the menu bar before it looks up the next key.
        .onChange(of: model.menuShortcuts) { UIMenuSystem.main.setNeedsRebuild() }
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
    }
}
/// `-PreiPadLayout split` (simulator checks only, see docs/TEMPORARY.md): with the sample project
/// open, shows README in a pane, the project folder split to its right, and the guide as a popup,
/// so one launch shows panes, a split and a popup without tapping. `-PreiPadLayout diff` shows
/// `Changes.patch` as a diff in one pane, `diff-narrow` adds the project folder beside it,
/// `preview` writes sample files and previews the one `-PreiPadPreview` names (such as `page.html`),
/// `blank` closes the right split to show the structured empty pane with Restore, and `palette`
/// opens the floating command palette over a split. `agents` shows Settings › Agents, and `chat` a
/// written chat with code, a table, a link and changed files. `plan` writes a sample plan and shows
/// the part `-PreiPadPlan` names (see `PlanFixture`). `history` populates sample past chats and
/// closed terminals and opens History (pass `-PreiPadHistory terminals` for the Terminals segment
/// with the first closed terminal split beside it).
enum LayoutFixture {
    @MainActor
    static func applyIfRequested(to model: IPadModel) {
        let fixture = UserDefaults.standard.string(forKey: "PreiPadLayout")
        guard ["split", "diff", "diff-narrow", "preview", "blank", "palette", "changes", "branch-diff", "agents", "chat", "plan", "history"].contains(fixture ?? ""),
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
        if fixture == "preview" { return showPreview(model, root: root) }
        if fixture == "agents" { return model.showSettings(.agents) }
        if fixture == "chat" { return showChat(model) }
        if fixture == "plan" { return PlanFixture.show(in: model, root: root) }
        if fixture == "history" { return showHistory(model, root: root) }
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
            // A popover can't open before its toolbar button is on screen.
            Task {
                try? await Task.sleep(for: .seconds(1))
                model.commandPalette.open()
            }
            return
        }
        model.perform(.userGuide)
    }

    @MainActor
    private static func showPreview(_ model: IPadModel, root: URL) {
        let folder = root.appending(path: "Previews", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"240\" height=\"160\"><circle cx=\"120\" cy=\"80\" r=\"70\" fill=\"orange\"/></svg>"
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 500)
        func draw() { ("Sample" as NSString).draw(at: CGPoint(x: 40, y: 40), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 48), .foregroundColor: UIColor.systemBlue]) }
        let files: [String: Data] = [
            "drawing.svg": Data(svg.utf8),
            "style.css": Data("h1 { color: green }".utf8),
            "page.html": Data("<link rel=stylesheet href=style.css><h1>Green if styled</h1><img src=drawing.svg><p id=p></p><script>p.textContent = 'Script ran'</script>".utf8),
            "table.csv": Data("Name,Note,Count\r\nOne,\"a, b\",1\r\nTwo,\"say \"\"hi\"\"\",2\r\n".utf8),
            "types.ts": Data("export const answer: number = 42\n".utf8),
            "letter.rtf": Data("{\\rtf1\\ansi Hello from {\\b Quick Look}.}".utf8),
            "data.unknownformat": Data([0, 1, 2, 255, 254, 0]),
            "image.png": UIGraphicsImageRenderer(bounds: bounds).pngData { _ in draw() },
            "pages.pdf": UIGraphicsPDFRenderer(bounds: bounds).pdfData { pdf in for _ in 0..<3 { pdf.beginPage(); draw() } }
        ]
        for (name, data) in files { try? data.write(to: folder.appending(path: name)) }
        let url = folder.appending(path: UserDefaults.standard.string(forKey: "PreiPadPreview") ?? "page.html")
        model.open(model.entry(for: url, isDirectory: false))
        if model.canPreviewText(url) { model.previews.insert(url) }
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

    @MainActor
    private static func showHistory(_ model: IPadModel, root: URL) {
        for chat in model.chats.sessions where ["Refactor sidebar ranking", "Debug SSH host sync"].contains(chat.title) {
            model.chats.remove(chat.id)
        }
        let now = Date()
        let firstChat = model.addChat(provider: .claude)
        model.chats.update(firstChat.id) {
            $0.title = "Refactor sidebar ranking"
            $0.messages = [
                ChatMessage(role: .user, text: "Simplify the sidebar ranking rules."),
                ChatMessage(role: .assistant, text: "Updated `CuratedSidebarRanker` to prefer open panes.")
            ]
            $0.finished = now.addingTimeInterval(-900)
        }
        let secondChat = model.addChat(provider: .codex)
        model.chats.update(secondChat.id) {
            $0.title = "Debug SSH host sync"
            $0.messages = [
                ChatMessage(role: .user, text: "Why did sync retry after wake?"),
                ChatMessage(role: .assistant, text: "Checked `ReconnectController` backoff on wake.")
            ]
            $0.finished = now.addingTimeInterval(-7200)
        }
        model.saveChats()
        let buildID = TerminalHistory.idPrefix + "fixture-build"
        let testID = TerminalHistory.idPrefix + "fixture-test"
        model.updateTerminalHistory(removing: buildID)
        model.updateTerminalHistory(removing: testID)
        let buildTerminal = TerminalHistory(
            id: buildID,
            title: "nuc · swift build",
            command: "swift build",
            shell: "nuc",
            directory: URL(filePath: "/home/dev/sample"),
            started: now.addingTimeInterval(-2400),
            closed: now.addingTimeInterval(-1800),
            exitCode: 0,
            buffer: Data("$ swift build\nBuilding for debugging...\nBuild complete! (2.14s)\n".utf8),
            hostID: UUID(),
            hostName: "nuc",
            hostBranch: "main"
        )
        let testTerminal = TerminalHistory(
            id: testID,
            title: "mac · zsh",
            command: nil,
            shell: "mac",
            directory: URL(filePath: "/Users/dev/sample"),
            started: now.addingTimeInterval(-5400),
            closed: now.addingTimeInterval(-4800),
            exitCode: 1,
            buffer: Data("$ swift test\nTest run failed with 1 error.\n".utf8),
            hostID: UUID(),
            hostName: "mac"
        )
        model.updateTerminalHistory(adding: testTerminal)
        model.updateTerminalHistory(adding: buildTerminal)
        let segment: HistorySegment = UserDefaults.standard.string(forKey: "PreiPadHistory") == "terminals" ? .terminals : .chats
        model.showHistory(segment, asPopup: false)
        if segment == .terminals {
            model.open(buildTerminal.entry, splitting: .right)
        }
    }
}

/// `-PreiPadLayout plan` (simulator checks only, see docs/TEMPORARY.md): the sample project with a
/// plan. `-PreiPadPlan` picks what shows: a section (`steps`, `docs`, `decisions`, `log`, `archive`),
/// `step` for a step's popup, `narrow` for the plan beside the project folder, `new-step` for a new
/// step there, `chat` for a chat about a step with a proposal, `chat-done` without one, or `empty` for no plan.
enum PlanFixture {
    @MainActor
    static func show(in model: IPadModel, root: URL) {
        let part = UserDefaults.standard.string(forKey: "PreiPadPlan") ?? "steps"
        for chat in model.chats.sessions where chat.stepID == "2" { model.chats.remove(chat.id) }
        try? FileManager.default.removeItem(at: root.appending(path: ".pre/plan"))
        try? FileManager.default.removeItem(at: root.appending(path: ".pre/plan-local"))
        do { if part != "empty" { try write(to: root) } } catch { model.message = "\(error)" }
        let chat = model.addChat(provider: .claude, permission: .plan, skills: ["plan"], stepID: "2")
        let reply = ChatMessage(role: .assistant, text: "The list now has **swipe actions**. I proposed the follow-up as plan changes.")
        model.chats.update(chat.id) {
            $0.title = "Add swipe actions"
            $0.messages = [ChatMessage(role: .user, text: "Work on step 2.", skills: ["plan"]), reply]
        }
        if part != "empty", part != "chat-done" {
            try? PlanProposalStore(workspace: root).save(PlanProposal(
                id: "fixture", chatID: chat.id, agent: "claude", summary: "Marks the finished step done and adds what is left.",
                createdAt: .now, items: [
                    .init(id: 1, operation: .setStepStatus(id: "2", status: .done), base: []),
                    .init(id: 2, operation: .addStep(title: "Check VoiceOver", instruction: "Read each row and its actions aloud."), base: [])
                ], afterMessageID: reply.id))
        }
        model.plan.reloadAll()
        if let section = PlanPaneSection(rawValue: part) { model.plan.section = section }
        if part.hasPrefix("chat"), let chat = model.chats.session(chat.id) { return model.open(chat.entry) }
        model.open(.plan(for: model.plan.document))
        switch part {
        case "step":
            if let step = model.plan.activeStep("2") { model.openPlanStep(step, placement: .popup) }
        case "narrow", "new-step":
            if model.area.popup != nil { model.expandPopup() }
            if let main = model.mainEntry { model.open(main, splitting: .right) }
            if part == "new-step" { model.plan.perform(.addPlanStep) }
        default:
            if model.area.popup != nil { model.expandPopup() }
        }
    }

    private static func write(to root: URL) throws {
        let store = try PlanStore.open(workspace: root)
        _ = try store.createPlan(goal: "Ship the reading list", intent: "A small app for saving articles.\n\nKeep it fast and usable offline.")
        try store.apply([
            .addStep(id: "1", title: "Save articles", instruction: "Add a share extension that saves the page address."),
            .addStep(id: "2", title: "Add swipe actions to the list", instruction: "Swipe left to archive and right to mark as read.\n\nKeep the row height as it is."),
            .addStep(id: "3", title: "Sync between devices", instruction: "Use the shared folder."),
            .addStep(id: "4", title: "Search by title and site"),
            .addStep(id: "5", title: "Import bookmarks from another browser and keep their folders where possible"),
            .setStepStatus(id: "1", status: .done), .setStepStatus(id: "2", status: .started), .setStepStatus(id: "5", status: .deferred),
            .linkStepBlocker(stepID: "3", blockerStepID: "2"),
            .addDoc(id: "doc-readme", path: "README.md", title: "Overview", note: "What the app does.", stepIDs: ["2"]),
            .addDoc(id: "doc-gone", path: "Notes/design.md", title: nil, note: "", stepIDs: []),
            .addDecision(id: "dec-1", title: "Store articles as files", body: "Files sync through the shared folder and stay readable.",
                         status: .decided, date: "2026-12-20", stepIDs: ["3"]),
            .addOpenQuestion(id: "q-1", question: "Should archived articles sync?", notes: "They can be large.", stepIDs: ["3"]),
            .addLogEntry(id: "log-1", title: "Saving works", date: "2026-12-21", stepIDs: ["1"], body: "Saved 20 pages from Safari. Images load offline."),
            .setCurrentState(summary: "Saving works; the list needs actions.", next: "Finish swipe actions, then start sync.",
                             needsHumanCheck: ["Try the swipe on a real iPad"]),
            .addStep(id: "0", title: "Choose a name"), .setStepArchived(id: "0", archived: true)
        ], label: "Fixture", actor: .human)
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
