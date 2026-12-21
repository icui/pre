#if os(iOS)
import EditorCore
import PreWorkspaceUI
import SwiftUI

struct WorkspaceCommandBar: View {
    @EnvironmentObject private var model: IPadModel

    var body: some View {
        Button {
            model.perform(.unifiedInput)
        } label: {
            HStack {
                Image(systemName: "magnifyingglass")
                Text("Search files and commands").lineLimit(1)
                Spacer(minLength: 0)
                Text("⌘L").font(.caption)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .frame(maxWidth: 420, minHeight: 36)
            .background(.regularMaterial, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Command Bar")
        .popover(isPresented: $model.showingCommands) {
            CommandResults()
                .frame(idealWidth: 460, idealHeight: 480)
        }
    }
}

private struct CommandResults: View {
    @EnvironmentObject private var model: IPadModel
    @FocusState private var focused: Bool
    @State private var query = ""
    @State private var selection = 0

    private enum Result: Identifiable {
        case entry(SmartEntry)
        case command(EditorCommand)

        var id: String {
            switch self {
            case .entry(let entry): entry.id
            case .command(let command): "command:" + command.rawValue
            }
        }

        var title: String {
            switch self {
            case .entry(let entry): entry.title
            case .command(let command): command.descriptor.title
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
            model.available($0) && !($0 == .settings && seen.contains(SmartEntry.settingsID))
                && !($0 == .userGuide && seen.contains(SmartEntry.userGuide.id))
        }
        let choices = entries.map(Result.entry) + commands.map(Result.command)
        return choices.compactMap { choice in
            CommandRegistry.score(query, in: choice.title).map { ($0, choice) }
        }.sorted { $0.0 > $1.0 }.map { $0.1 }
    }

    var body: some View {
        let matches = results
        VStack(spacing: 0) {
            TextField("Search files and commands", text: $query)
                .focused($focused)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onChange(of: query) { selection = 0 }
                .onKeyPress(.downArrow) {
                    selection = min(selection + 1, max(0, matches.count - 1))
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    selection = max(0, selection - 1)
                    return .handled
                }
                .onSubmit { if matches.indices.contains(selection) { choose(matches[selection]) } }
                .padding()
            Divider()
            ScrollViewReader { proxy in
                List(matches) { match in
                    Button {
                        choose(match)
                    } label: {
                        switch match {
                        case .entry(let entry):
                            SmartEntryLabel(entry: model.decorated(entry), selected: false, emphasized: false)
                        case .command(let command):
                            HStack {
                                Label(command.descriptor.title, systemImage: "command")
                                Spacer()
                                Text(command.descriptor.category).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .foregroundStyle(.primary)
                    .listRowBackground(matches.indices.contains(selection) && matches[selection].id == match.id
                                       ? Color.secondary.opacity(0.15) : .clear)
                }
                .listStyle(.plain)
                .onChange(of: selection) {
                    if matches.indices.contains(selection) { proxy.scrollTo(matches[selection].id) }
                }
            }
            .overlay { if matches.isEmpty { ContentUnavailableView.search(text: query) } }
        }
        .onAppear {
            focused = true
            if let root = model.workspace?.root { model.loadFolder(root) }
        }
    }

    private func choose(_ result: Result) {
        model.showingCommands = false
        switch result {
        case .entry(let entry): model.open(entry, fromCommandBar: true)
        case .command(let command): model.perform(command)
        }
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
            GitCredentialsSection()
        }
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
