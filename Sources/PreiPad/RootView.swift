#if os(iOS)
import PreCore
import PreFiles
import PreHostUI
import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @EnvironmentObject private var model: IPadModel
    @EnvironmentObject private var hosts: HostsModel
    @Environment(\.scenePhase) private var scenePhase
    /// `-PreiPadHosts YES` (simulator checks only, see docs/TEMPORARY.md) opens Hosts at launch.
    @State private var isShowingHosts = UserDefaults.standard.bool(forKey: "PreiPadHosts")
    @State private var isNaming = false
    @State private var newName = ""
    @State private var isPicking = false
    /// The project being pointed at a newly chosen folder, nil when adding a new one.
    @State private var reconnecting: Identity<Workspace>?

    var body: some View {
        NavigationSplitView {
            ProjectList(chooseFolder: chooseFolder)
                .toolbar {
                    Menu {
                        Button("New Project…", systemImage: "folder.badge.plus") {
                            newName = ""
                            isNaming = true
                        }
                        Button("Open Folder from Files…", systemImage: "folder") { chooseFolder(nil) }
                    } label: {
                        Label("Add", systemImage: "plus")
                    }
                    Button("Hosts", systemImage: "server.rack") { isShowingHosts = true }
                        .accessibilityIdentifier("PreHostsButton")
                }
        } content: {
            ProjectContent(chooseFolder: chooseFolder)
        } detail: {
            EditorView()
        }
        .alert("New Project", isPresented: $isNaming) {
            TextField("Name", text: $newName)
                .textInputAutocapitalization(.never)
            Button("Cancel", role: .cancel) {}
            Button("Create") { model.createProject(named: newName) }
        } message: {
            Text("Creates a folder in On My iPad › Pre.")
        }
        .fileImporter(isPresented: $isPicking, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url): model.addFolder(url, reconnecting: reconnecting)
            case .failure(let error): model.message = error.localizedDescription
            }
        }
        .alert("Pre", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.message ?? "")
        }
        .sheet(isPresented: $isShowingHosts) {
            HostsView(model: hosts)
                .presentationSizing(.page)
        }
        .onChange(of: scenePhase) { _, phase in
            // Folders may have been added, renamed or deleted in Files meanwhile.
            if phase == .active { model.refreshProjects() }
            // Back in the foreground: retry a host connection now instead of after its backoff.
            if phase == .active { hosts.noteWake() }
        }
    }

    private func chooseFolder(_ project: Identity<Workspace>?) {
        reconnecting = project
        isPicking = true
    }
}

private struct ProjectList: View {
    @EnvironmentObject private var model: IPadModel
    let chooseFolder: (Identity<Workspace>?) -> Void

    var body: some View {
        let selection = Binding<Identity<Workspace>?>(get: { model.selectedProject }, set: { model.select($0) })
        let local = model.library.projects.filter(\.isAppManaged)
        let external = model.library.projects.filter { !$0.isAppManaged }
        List(selection: selection) {
            Section("On This iPad") {
                ForEach(local) { project in
                    Label(project.name, systemImage: "folder").tag(project.id)
                }
                if local.isEmpty {
                    Text("Use + to create a project.").foregroundStyle(.secondary)
                }
            }
            if !external.isEmpty {
                Section("From Files") {
                    ForEach(external) { project in
                        Label(project.name, systemImage: "folder.badge.person.crop")
                            .tag(project.id)
                            .contextMenu {
                                Button("Choose Folder Again…", systemImage: "folder") { chooseFolder(project.id) }
                                Button("Remove from List", systemImage: "minus.circle", role: .destructive) {
                                    model.remove(project.id)
                                }
                            }
                    }
                }
            }
        }
        .navigationTitle("Projects")
    }
}

/// The selected project's folders, one level per pushed list.
private struct ProjectContent: View {
    @EnvironmentObject private var model: IPadModel
    let chooseFolder: (Identity<Workspace>?) -> Void

    var body: some View {
        if let error = model.projectError, let id = model.selectedProject {
            ContentUnavailableView {
                Label(model.library.project(id)?.name ?? "Project", systemImage: "folder.badge.questionmark")
            } description: {
                Text(error.localizedDescription)
            } actions: {
                if case .accessLost = error {
                    Button("Choose Folder Again…") { chooseFolder(id) }
                        .buttonStyle(.borderedProminent)
                }
                Button("Try Again") { model.select(id) }
            }
        } else if let workspace = model.workspace {
            NavigationStack(path: $model.folderPath) {
                FolderView(url: workspace.root)
                    .navigationDestination(for: URL.self) { FolderView(url: $0) }
            }
            .id(workspace.id)
        } else {
            ContentUnavailableView("No Project Selected", systemImage: "folder",
                                   description: Text("Choose a project, or use + to add one."))
        }
    }
}

private struct FolderView: View {
    @EnvironmentObject private var model: IPadModel
    let url: URL
    @State private var items: [(node: FileNode, availability: FileAvailability)] = []
    @State private var error: String?
    @State private var isLoaded = false

    var body: some View {
        Group {
            if let error {
                ContentUnavailableView {
                    Label("Can’t Show This Folder", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") { Task { await load() } }
                }
            } else if isLoaded, items.isEmpty {
                ContentUnavailableView("Empty Folder", systemImage: "folder")
            } else {
                List(items, id: \.node.url) { item in
                    row(item.node, availability: item.availability)
                }
                .refreshable { await load() }
            }
        }
        .navigationTitle(url.lastPathComponent)
        .task(id: url) { await load() }
    }

    @ViewBuilder
    private func row(_ node: FileNode, availability: FileAvailability) -> some View {
        if node.isDirectory {
            NavigationLink(value: node.url) {
                Label(node.name, systemImage: "folder")
            }
        } else {
            Button {
                model.open(node.url)
            } label: {
                HStack {
                    Label(node.name, systemImage: "doc.text")
                    Spacer()
                    if model.buffers[node.url]?.isEdited == true {
                        Image(systemName: "circle.fill").font(.system(size: 7)).foregroundStyle(.secondary)
                            .accessibilityLabel("Edited")
                    }
                    if availability == .notDownloaded {
                        Image(systemName: "icloud.and.arrow.down").foregroundStyle(.secondary)
                            .accessibilityLabel("Not downloaded")
                    }
                }
            }
            .foregroundStyle(.primary)
            .listRowBackground(model.selectedFile == node.url ? Color.accentColor.opacity(0.15) : nil)
        }
    }

    private func load() async {
        do {
            items = try await model.children(of: url)
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        isLoaded = true
    }
}
#endif
