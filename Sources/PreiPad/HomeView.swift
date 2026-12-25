#if os(iOS)
import EditorCore
import PreFiles
import PreHostUI
import PreWorkspaceUI
import SwiftUI

/// The iPad Home pane: create, open, clone or switch projects, and manage execution hosts.
/// Replaces the old sidebar Projects stack so the sidebar stays identical to the Mac.
struct IPadHomeView: View {
    @EnvironmentObject private var model: IPadModel
    @EnvironmentObject private var hosts: HostsModel
    let inPopup: Bool

    var body: some View {
        let local = model.library.projects.filter(\.isAppManaged)
        let external = model.library.projects.filter { !$0.isAppManaged }

        List {
            if let error = model.projectError, let id = model.selectedProject {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(model.library.project(id)?.name ?? "Project", systemImage: "folder.badge.questionmark")
                            .font(.headline)
                        Text(error.localizedDescription)
                            .font(.subheadline)
                            .foregroundStyle(.paneSecondary)
                        HStack(spacing: 10) {
                            if case .accessLost = error {
                                Button("Choose Folder Again…") {
                                    model.beginChoosingFolder(reconnecting: id)
                                }
                                .buttonStyle(.borderedProminent)
                            }
                            Button("Try Again") {
                                model.select(id)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .listRowBackground(PaneColors.inputBackground)
            }

            Section {
                Button {
                    model.beginNewProject()
                } label: {
                    Label("New Project…", systemImage: "folder.badge.plus")
                }
                Button {
                    model.beginChoosingFolder()
                } label: {
                    Label("Open Folder from Files…", systemImage: "folder")
                }
                Button {
                    model.beginCloneRepository()
                } label: {
                    Label("Clone Repository…", systemImage: "arrow.down.doc")
                }
                Button {
                    model.showHosts()
                } label: {
                    HStack {
                        Label("Hosts…", systemImage: "server.rack")
                        Spacer()
                        if let host = hosts.selected {
                            Text(host.name)
                                .font(.subheadline)
                                .foregroundStyle(.paneSecondary)
                                .lineLimit(1)
                        }
                    }
                }
                .accessibilityIdentifier("PreHostsButton")
            }
            .foregroundStyle(.primary)
            .listRowBackground(PaneColors.inputBackground)

            Section("On This iPad") {
                if local.isEmpty {
                    Text("Use New Project or Clone Repository to add a project in On My iPad › Pre.")
                        .foregroundStyle(.paneSecondary)
                        .listRowBackground(PaneColors.inputBackground)
                } else {
                    ForEach(local) { project in
                        projectRow(project, symbol: "folder")
                    }
                }
            }

            if !external.isEmpty {
                Section("From Files") {
                    ForEach(external) { project in
                        projectRow(project, symbol: "folder.badge.person.crop")
                            .compactContextMenu(wholeRow: true) {
                                ContextMenuItem.button("Choose Folder Again…", systemImage: "folder") {
                                    model.beginChoosingFolder(reconnecting: project.id)
                                }
                                ContextMenuItem.button("Remove from List", systemImage: "minus.circle", role: .destructive) {
                                    model.remove(project.id)
                                }
                            }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
    }

    @ViewBuilder
    private func projectRow(_ project: Project, symbol: String) -> some View {
        let isOpen = project.id == model.selectedProject && model.workspace != nil
        Button {
            if isOpen {
                if inPopup { model.closePopup() }
            } else {
                model.select(project.id)
            }
        } label: {
            HStack {
                Label(project.name, systemImage: symbol)
                    .lineLimit(1)
                Spacer()
                if isOpen {
                    Image(systemName: "checkmark")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Current project")
                }
            }
        }
        .foregroundStyle(.primary)
        .listRowBackground(PaneColors.inputBackground)
    }
}
#endif
