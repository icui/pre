#if os(iOS)
import EditorCore
import PreFiles
import PreWorkspaceUI
import SwiftUI

/// Centered toolbar capsule showing the project title when idle; tapping it or pressing ⌘L
/// opens the animated Spotlight-style floating command palette anchored at top-center.
struct WorkspaceCommandBar: View {
    @EnvironmentObject private var model: IPadModel

    var body: some View {
        Button {
            model.setShowingCommands(!model.showingCommands)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Text(model.projectTitle)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.horizontal, 14)
            .frame(minWidth: 160, maxWidth: 360, minHeight: 34)
            .background(.regularMaterial, in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(PaneColors.separator.opacity(0.75), lineWidth: 0.5)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Command Bar, \(model.projectTitle)")
        .accessibilityHint("Opens search for files and commands.")
    }
}

/// Spotlight-style floating command palette anchored at top-center over the main area,
/// auto-focused on appear and dismissible via Escape or tapping outside.
struct CommandPaletteOverlay: View {
    @EnvironmentObject private var model: IPadModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: Bool
    @State private var query = ""
    @State private var selection = 0

    private enum Result: Identifiable {
        case entry(SmartEntry)
        case command(EditorCommand)
        case task(TaskDefinition)
        case project(Project)

        var id: String {
            switch self {
            case .entry(let entry): entry.id
            case .command(let command): "command:" + command.rawValue
            case .task(let task): "run-task:" + task.label
            case .project(let project): "project:" + project.id.value.uuidString
            }
        }

        var title: String {
            switch self {
            case .entry(let entry): entry.title
            case .command(let command): command.descriptor.title
            case .task(let task): task.label
            case .project(let project): project.name
            }
        }
    }

    private var results: [Result] {
        var entries = model.sidebar.visibleEntries
        var seen = Set(entries.map(\.id))
        if !query.isEmpty {
            for listing in model.listings.values {
                guard case .loaded(let items) = listing else { continue }
                for item in items {
                    let entry = model.entry(for: item.node.url, isDirectory: item.node.isDirectory)
                    if seen.insert(entry.id).inserted { entries.append(entry) }
                }
            }
        }
        let commands = IPadModel.menuCommands.filter {
            model.available($0)
                && !($0 == .home && seen.contains(SmartEntry.homeID))
                && !($0 == .settings && seen.contains(SmartEntry.settingsID))
                && !($0 == .userGuide && seen.contains(SmartEntry.userGuide.id))
        }
        // Running a task by its label, as ⌘L does on the Mac.
        let tasks = query.isEmpty ? [] : model.tasksCatalog.workspaceAndDetected.map(Result.task)
        let projects = model.library.projects
            .filter { $0.id != model.selectedProject || model.workspace == nil }
            .map(Result.project)
        let choices = tasks + entries.map(Result.entry) + projects + commands.map(Result.command)
        return choices.compactMap { choice in
            CommandRegistry.score(query, in: choice.title).map { ($0, choice) }
        }.sorted { $0.0 > $1.0 }.map { $0.1 }
    }

    var body: some View {
        let matches = results
        ZStack(alignment: .top) {
            Color.black.opacity(0.14)
                .ignoresSafeArea()
                .contentShape(.rect)
                .onTapGesture { dismiss() }
                .accessibilityLabel("Dismiss command palette")
                .accessibilityAddTraits(.isButton)

            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.body.weight(.medium))
                        .foregroundStyle(.paneSecondary)
                    TextField("Search files and commands", text: $query)
                        .focused($focused)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .submitLabel(.go)
                        .onChange(of: query) { selection = 0 }
                        .onKeyPress(.downArrow) {
                            selection = min(selection + 1, max(0, matches.count - 1))
                            return .handled
                        }
                        .onKeyPress(.upArrow) {
                            selection = max(0, selection - 1)
                            return .handled
                        }
                        .onKeyPress(.escape) {
                            dismiss()
                            return .handled
                        }
                        .onSubmit {
                            if matches.indices.contains(selection) { choose(matches[selection]) }
                        }
                    if !query.isEmpty {
                        Button {
                            query = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.paneTertiary)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Clear search")
                    }
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.paneSecondary)
                            .frame(width: 24, height: 24)
                            .background(Color.secondary.opacity(0.12), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Close")
                }
                .padding(.horizontal, 14)
                .frame(height: 48)

                Divider()

                if matches.isEmpty {
                    ContentUnavailableView.search(text: query)
                        .frame(height: 180)
                } else {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 2) {
                                ForEach(Array(matches.enumerated()), id: \.element.id) { index, match in
                                    let isSelected = index == selection
                                    Button {
                                        choose(match)
                                    } label: {
                                        row(for: match)
                                            .padding(.horizontal, 10)
                                            .frame(minHeight: 38)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .background(
                                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                    .fill(isSelected ? Color.accentColor.opacity(0.16) : .clear)
                                            )
                                            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    }
                                    .buttonStyle(.plain)
                                    .foregroundStyle(.primary)
                                    .id(match.id)
                                }
                            }
                            .padding(8)
                        }
                        .frame(maxHeight: 360)
                        .onChange(of: selection) {
                            if matches.indices.contains(selection) {
                                proxy.scrollTo(matches[selection].id, anchor: .center)
                            }
                        }
                    }
                }
            }
            .background(PaneColors.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(PaneColors.separator, lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.22), radius: 22, y: 10)
            .frame(maxWidth: 540)
            .padding(.horizontal, 20)
            .padding(.top, 14)
            .transition(reduceMotion ? .opacity : .scale(scale: Motion.inPlacePopupScale, anchor: .top).combined(with: .opacity))
        }
        .onAppear {
            focused = true
            Task { @MainActor in focused = true }
            if let root = model.workspace?.root { model.loadFolder(root) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Command Palette")
    }

    @ViewBuilder
    private func row(for match: Result) -> some View {
        switch match {
        case .entry(let entry):
            SmartEntryLabel(entry: model.decorated(entry), selected: false, emphasized: false)
        case .task(let task):
            HStack(spacing: 8) {
                Image(systemName: "play")
                    .font(.system(size: 13))
                    .foregroundStyle(.paneSecondary)
                    .frame(width: 20, alignment: .center)
                Text(task.label)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text("Run Task · \(task.source.displayName)")
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
            }
        case .command(let command):
            HStack(spacing: 8) {
                Image(systemName: "command")
                    .font(.system(size: 13))
                    .foregroundStyle(.paneSecondary)
                    .frame(width: 20, alignment: .center)
                Text(command.descriptor.title)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(command.descriptor.category)
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
            }
        case .project(let project):
            HStack(spacing: 8) {
                Image(systemName: project.isAppManaged ? "folder" : "folder.badge.person.crop")
                    .font(.system(size: 13))
                    .foregroundStyle(.paneSecondary)
                    .frame(width: 20, alignment: .center)
                Text(project.name)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text("Project")
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
            }
        }
    }

    private func choose(_ result: Result) {
        dismiss()
        switch result {
        case .entry(let entry): model.open(entry, fromCommandBar: true)
        case .command(let command): model.perform(command)
        case .task(let task): model.runTask(task)
        case .project(let project): model.select(project.id)
        }
    }

    private func dismiss() {
        model.setShowingCommands(false)
    }
}

struct WorkspaceSettings: View {
    @EnvironmentObject private var model: IPadModel

    var body: some View {
        Form {
            Section("Panes") {
                preference(.utilitiesOpenAsPopups)
                preference(.commandBarOpensPopups)
            }
            .listRowBackground(PaneColors.inputBackground)
            Section("Toolbar") {
                Toggle("Show Execution Host Button", isOn: Binding(
                    get: { model.showsRunLocationButton },
                    set: { model.setShowsRunLocationButton($0) }
                ))
            }
            .listRowBackground(PaneColors.inputBackground)
            Section("Git") {
                TextField("Author Name", text: Binding(
                    get: { model.gitAuthorName },
                    set: { model.gitAuthorName = $0 }
                ))
                .textContentType(.name)
                .autocorrectionDisabled()
                TextField("Author Email", text: Binding(
                    get: { model.gitAuthorEmail },
                    set: { model.gitAuthorEmail = $0 }
                ))
                .textContentType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            }
            .listRowBackground(PaneColors.inputBackground)
            GitCredentialsSection()
                .listRowBackground(PaneColors.inputBackground)
        }
        .scrollContentBackground(.hidden)
    }

    @ViewBuilder
    private func preference(_ key: SettingKey<Bool>) -> some View {
        if let descriptor = SettingsRegistry.builtIn.descriptor(forKey: key.rawValue) {
            Toggle(descriptor.title, isOn: Binding(
                get: { model.settings.bool(for: key) },
                set: { model.set(key, to: $0) }
            ))
        }
    }
}
#endif
