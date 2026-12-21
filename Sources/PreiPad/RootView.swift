#if os(iOS)
import EditorCore
import PreHostUI
import PreWorkspaceUI
import SwiftUI
import UniformTypeIdentifiers

struct PaneDrag: Codable, Transferable {
    let id: String
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: UTType(exportedAs: "dev.ccui.pre.pane-entry"))
            .visibility(.ownProcess)
    }
}

struct RootView: View {
    @EnvironmentObject private var model: IPadModel
    @EnvironmentObject private var hosts: HostsModel
    @Environment(\.scenePhase) private var scenePhase
    /// `-PreiPadHosts YES` (simulator checks only, see docs/TEMPORARY.md) opens Hosts at launch.
    @State private var isShowingHosts = UserDefaults.standard.bool(forKey: "PreiPadHosts")
    @State private var isNaming = false
    @State private var newName = ""
    @State private var isPicking = false
    /// `-PreiPadClone YES` (simulator checks only, see docs/TEMPORARY.md) opens Clone Repository at launch.
    @State private var isCloning = UserDefaults.standard.bool(forKey: "PreiPadClone")
    /// The project being pointed at a newly chosen folder, nil when adding a new one.
    @State private var reconnecting: Identity<Workspace>?
    /// The sidebar shows the open project's entries; Back returns to the project list.
    @State private var sidebarPath: [Identity<Workspace>] = []

    var body: some View {
        NavigationSplitView {
            NavigationStack(path: $sidebarPath) {
                ProjectList(chooseFolder: chooseFolder, open: openProject)
                    .toolbar {
                        Menu {
                            Button("New Project…", systemImage: "folder.badge.plus") {
                                newName = ""
                                isNaming = true
                            }
                            Button("Open Folder from Files…", systemImage: "folder") { chooseFolder(nil) }
                            Button("Clone Repository…", systemImage: "arrow.down.doc") { isCloning = true }
                        } label: {
                            Label("Add", systemImage: "plus")
                        }
                        Button("Hosts", systemImage: "server.rack") { isShowingHosts = true }
                            .accessibilityIdentifier("PreHostsButton")
                    }
                    .navigationDestination(for: Identity<Workspace>.self) { _ in
                        EntrySidebar(chooseFolder: chooseFolder)
                    }
            }
        } detail: {
            MainAreaView()
        }
        .onAppear {
            if let id = model.selectedProject, sidebarPath.isEmpty { sidebarPath = [id] }
        }
        .onChange(of: sidebarPath) { _, path in
            if path.isEmpty { model.select(nil) }
        }
        .alert("New Project", isPresented: $isNaming) {
            TextField("Name", text: $newName)
                .textInputAutocapitalization(.never)
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                model.createProject(named: newName)
                if let id = model.selectedProject { sidebarPath = [id] }
            }
        } message: {
            Text("Creates a folder in On My iPad › Pre.")
        }
        .fileImporter(isPresented: $isPicking, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url):
                model.addFolder(url, reconnecting: reconnecting)
                if let id = model.selectedProject { sidebarPath = [id] }
            case .failure(let error): model.message = error.localizedDescription
            }
        }
        .alert("Pre", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.message ?? "")
        }
        .sheet(isPresented: $isCloning) {
            CloneRepositoryView { id in sidebarPath = [id] }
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

    private func openProject(_ id: Identity<Workspace>) {
        model.select(id)
        sidebarPath = [id]
    }

    private func chooseFolder(_ project: Identity<Workspace>?) {
        reconnecting = project
        isPicking = true
    }
}

private struct ProjectList: View {
    @EnvironmentObject private var model: IPadModel
    let chooseFolder: (Identity<Workspace>?) -> Void
    let open: (Identity<Workspace>) -> Void

    var body: some View {
        let local = model.library.projects.filter(\.isAppManaged)
        let external = model.library.projects.filter { !$0.isAppManaged }
        List {
            Section("On This iPad") {
                ForEach(local) { project in
                    Button { open(project.id) } label: {
                        Label(project.name, systemImage: "folder")
                    }
                    .foregroundStyle(.primary)
                }
                if local.isEmpty {
                    Text("Use + to create a project.").foregroundStyle(.secondary)
                }
            }
            if !external.isEmpty {
                Section("From Files") {
                    ForEach(external) { project in
                        Button { open(project.id) } label: {
                            Label(project.name, systemImage: "folder.badge.person.crop")
                        }
                        .foregroundStyle(.primary)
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

/// The open project's smart entries: its folder pinned on top, then what was opened here,
/// most recent first. Rows use the same label as the Mac sidebar.
private struct EntrySidebar: View {
    @EnvironmentObject private var model: IPadModel
    let chooseFolder: (Identity<Workspace>?) -> Void

    var body: some View {
        Group {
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
            } else {
                let list = model.sidebar
                List {
                    ForEach(list.visiblePersistent) { row($0) }
                    if !list.recent.isEmpty {
                        Rectangle()
                            .fill(.separator)
                            .frame(height: 1)
                            .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12))
                            .listRowSeparator(.hidden)
                            .accessibilityHidden(true)
                        ForEach(list.recent) { row($0) }
                    }
                }
                .listStyle(.sidebar)
                .environment(\.defaultMinListRowHeight, 8)
            }
        }
        .navigationTitle(model.selectedProject.flatMap { model.library.project($0)?.name } ?? "Project")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ entry: SmartEntry) -> some View {
        let entry = model.decorated(entry)
        let selected = model.area.activeEntry == entry.id
        return Button {
            model.open(entry)
        } label: {
            SmartEntryLabel(entry: entry, selected: selected, emphasized: false,
                            isInPane: model.area.layout.pane(containing: entry.id) != nil,
                            modeSymbol: entry.url.map { model.previews.contains($0) } == true ? "eye" : nil)
                .frame(minHeight: 36)
                .accessibilityElement(children: .combine)
                .accessibilityLabel(entry.accessibilityLabel(modeLabel: nil, outsideLocation: nil, rankingReason: nil))
        }
        .listRowBackground(
            RoundedRectangle(cornerRadius: 12)
                .fill(selected ? Color.secondary.opacity(0.16) : .clear)
        )
        .draggable(PaneDrag(id: entry.id))
        .swipeActions(edge: .leading) {
            if model.area.layout.pane(containing: entry.id) == nil {
                Button("Popup", systemImage: "rectangle.on.rectangle") { model.showPopup(entry) }
            }
            if entry.kind != .mainFolder && entry.kind != .changes { pinAction(entry) }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if let url = entry.url, model.buffers[url]?.isEdited == true {
                Button("Save", systemImage: "square.and.arrow.down") { model.save(url) }
            } else if !entry.isPersistent {
                Button("Close", systemImage: "xmark") { model.closeEntry(entry.id) }
            }
        }
        .foregroundStyle(.primary)
        .contextMenu {
            if entry.kind != .mainFolder && entry.kind != .changes { pinAction(entry) }
            Button("Open as Popup", systemImage: "rectangle.on.rectangle") { model.showPopup(entry) }
            OpenInSplitButtons(entry: entry)
            if !entry.isPersistent {
                Divider()
                Button("Close", systemImage: "xmark", role: .destructive) { model.closeEntry(entry.id) }
            }
        }
    }

    private func pinAction(_ entry: SmartEntry) -> some View {
        Button(entry.isPersistent ? "Unpin" : "Pin", systemImage: entry.isPersistent ? "pin.slash" : "pin") {
            model.togglePin(entry)
        }
    }
}
#endif
