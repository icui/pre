import AppKit
import EditorCore
import PreWorkspaceUI
import PreCore
import PreHostClient
import PreHostUI
import SwiftUI

/// Device-local host profile bindings (`AgentProfileBindings.json`) and live host profile lists
/// fetched from connected `pre-server` instances. Never reads from repository settings.
@MainActor
final class HostAgentProfileStore: ObservableObject {
    static let shared = HostAgentProfileStore()

    @Published private(set) var bindings = HostAgentProfileBindings.load()
    @Published private(set) var profilesByHost: [UUID: [HostAgentProfile]] = [:]
    @Published private(set) var loadingHosts: Set<UUID> = []
    @Published private(set) var errorsByHost: [UUID: String] = [:]
    /// Each host's list as the host last reported it, without unsaved edits. Saves replace only this list.
    private var hostLists: [UUID: [HostAgentProfile]] = [:]
    private var pendingSaves: [UUID: [HostAgentProfile]] = [:]
    private var pendingRenames: [UUID: [(old: String, new: String)]] = [:]

    func profileName(for sourceProject: URL?, hostID: UUID) -> String? {
        bindings.profileName(for: sourceProject, hostID: hostID)
    }

    func setProfileName(_ name: String?, for sourceProject: URL, hostID: UUID) {
        bindings.setProfileName(name, for: sourceProject, hostID: hostID)
        try? bindings.save()
    }

    /// The host's list as a chat just read it, unless edits here are still being saved.
    func note(_ profiles: [HostAgentProfile], on hostID: UUID) {
        guard pendingSaves[hostID] == nil, !loadingHosts.contains(hostID) else { return }
        hostLists[hostID] = profiles
        if profilesByHost[hostID] != profiles { profilesByHost[hostID] = profiles }
    }

    func load(host: ExecutionHostProfile) {
        guard !loadingHosts.contains(host.id) else { return }
        loadingHosts.insert(host.id)
        errorsByHost[host.id] = nil
        Task { [weak self] in
            do {
                let connection = try await ExecutionHostsModel.shared.backend.open(
                    host, workspace: ExecutionHostsModel.shared.list.device
                ) { _ in }
                defer { connection.close() }
                let profiles = try await connection.agentProfiles()
                guard let self else { return }
                self.loadingHosts.remove(host.id)
                // If the user edited profiles while Reload was in flight, keep their edits and drain the save.
                if self.pendingSaves[host.id] != nil {
                    self.drainSaves(for: host)
                } else {
                    self.hostLists[host.id] = profiles
                    self.profilesByHost[host.id] = profiles
                }
            } catch {
                guard let self else { return }
                self.loadingHosts.remove(host.id)
                self.errorsByHost[host.id] = error.localizedDescription
                if self.pendingSaves[host.id] != nil {
                    self.drainSaves(for: host)
                }
            }
        }
    }

    func save(_ profiles: [HostAgentProfile], to host: ExecutionHostProfile,
              renamed: (old: String, new: String)? = nil) {
        // Keep the latest edits in memory and coalesce saves while one is already in flight
        // so typing or editing multiple fields never drops changes or snaps text back.
        profilesByHost[host.id] = profiles
        pendingSaves[host.id] = profiles
        if let renamed {
            pendingRenames[host.id, default: []].append(renamed)
        }
        guard !loadingHosts.contains(host.id) else { return }
        drainSaves(for: host)
    }

    private func drainSaves(for host: ExecutionHostProfile) {
        guard let next = pendingSaves.removeValue(forKey: host.id) else { return }
        let renames = pendingRenames.removeValue(forKey: host.id) ?? []
        loadingHosts.insert(host.id)
        errorsByHost[host.id] = nil
        Task { [weak self] in
            do {
                let connection = try await ExecutionHostsModel.shared.backend.open(
                    host, workspace: ExecutionHostsModel.shared.list.device
                ) { _ in }
                defer { connection.close() }
                let saved: [HostAgentProfile]
                do {
                    saved = try await connection.saveAgentProfiles(next, replacing: self?.hostLists[host.id] ?? [])
                } catch HostConnectionError.failure(.agentProfilesChanged) {
                    // Another device saved first. Show its list; edits made on the old one can't be applied.
                    let current = try await connection.agentProfiles()
                    guard let self else { return }
                    self.loadingHosts.remove(host.id)
                    self.pendingSaves[host.id] = nil
                    self.pendingRenames[host.id] = nil
                    self.hostLists[host.id] = current
                    self.profilesByHost[host.id] = current
                    self.errorsByHost[host.id] = "Profiles on \(host.name) were changed elsewhere, so your last edit wasn’t saved. The current list is shown; make the edit again."
                    return
                }
                guard let self else { return }
                self.loadingHosts.remove(host.id)
                self.hostLists[host.id] = saved
                if !renames.isEmpty {
                    for rename in renames {
                        self.bindings.renameProfile(from: rename.old, to: rename.new, hostID: host.id)
                    }
                    try? self.bindings.save()
                }
                if self.pendingSaves[host.id] != nil {
                    self.drainSaves(for: host)
                } else {
                    self.profilesByHost[host.id] = saved
                }
            } catch {
                guard let self else { return }
                self.loadingHosts.remove(host.id)
                self.errorsByHost[host.id] = error.localizedDescription
                if self.pendingSaves[host.id] != nil {
                    self.drainSaves(for: host)
                }
            }
        }
    }
}

@MainActor
private final class ProfileExpansion: ObservableObject {
    @Published var expandedNames: Set<String> = []

    func isExpanded(_ name: String) -> Bool {
        expandedNames.contains(name)
    }

    func binding(for name: String) -> Binding<Bool> {
        Binding(
            get: { self.expandedNames.contains(name) },
            set: { expanded in
                if expanded {
                    self.expandedNames.insert(name)
                } else {
                    self.expandedNames.remove(name)
                }
            }
        )
    }
}

/// Settings › Profiles: named agent accounts chosen by the window's main folder (This Mac)
/// or bound per source project and execution host (remote hosts).
/// Always edits global/device storage, because a repository must not pick your account.
struct AgentProfilesSections: View {
    @ObservedObject var settings: SettingsManager
    @ObservedObject var window: WorkspaceWindowModel
    @ObservedObject private var hostsModel = ExecutionHostsModel.shared
    @ObservedObject private var hostProfiles = HostAgentProfileStore.shared
    @StateObject private var expansion = ProfileExpansion()

    private var profiles: [AgentProfile] {
        AgentProfile.list(settings.globalLayer.values[AgentProfile.settingKey])
    }

    private func write(_ profiles: [AgentProfile]) {
        settings.setGlobal(profiles.isEmpty ? nil : AgentProfile.settingValue(profiles), forKey: AgentProfile.settingKey)
    }

    private func update(_ index: Int, _ change: (inout AgentProfile) -> Void) {
        var list = profiles
        guard list.indices.contains(index) else { return }
        change(&list[index])
        write(list)
    }

    private func addProfile() {
        let names = Set(profiles.map(\.name))
        var name = "New Profile"
        var number = 2
        while names.contains(name) {
            name = "New Profile \(number)"
            number += 1
        }
        var profile = AgentProfile.suggested(name: name, avoiding: AgentProfile.configFolders(of: profiles))
        if let folder = window.mainFolder, AgentProfile.profile(for: folder, in: profiles) == nil {
            profile.folders = [Self.display(folder)]
        }
        write(profiles + [profile])
        expansion.expandedNames.insert(profile.name)
    }

    private func chooseFolder(for index: Int) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = "Windows whose main folder is inside these folders use this profile."
        guard panel.runModal() == .OK else { return }
        update(index) { profile in
            for url in panel.urls where !profile.folders.contains(Self.display(url)) {
                profile.folders.append(Self.display(url))
            }
        }
    }

    /// `~/work` rather than `/Users/me/work`.
    static func display(_ url: URL) -> String {
        let path = url.standardizedFileURL.path
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        if path == home { return "~" }
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    private func folderSummary(for profile: AgentProfile) -> String {
        switch profile.folders.count {
        case 0: return "No folders"
        case 1: return profile.folders[0]
        default: return "\(profile.folders[0]) +\(profile.folders.count - 1)"
        }
    }

    var body: some View {
        let profiles = profiles
        let activeName = window.agentProfile?.name

        Section {
            LabeledContent("This Window") {
                Text(activeName ?? "Default")
                    .foregroundStyle(.paneSecondary)
            }
        } header: {
            HStack {
                Text("Profiles")
                Spacer()
                Button("Add Profile") { addProfile() }
                    .controlSize(.small)
            }
        } footer: {
            Text("Profiles run Claude Code, Codex, and Antigravity with separate config folders for sign-in, settings, and history. The most specific matching folder wins; empty fields keep that agent's default account. Stored in global settings only.")
                .font(.caption)
                .foregroundStyle(.paneSecondary)
        }

        if !profiles.isEmpty {
            Section("Configured Profiles") {
                ForEach(Array(profiles.enumerated()), id: \.offset) { index, profile in
                    ClickableDisclosureGroup(isExpanded: expansion.binding(for: profile.name)) {
                        ProfileTextRow(title: "Name", value: profile.name, placeholder: "Name", monospaced: false) { value in
                            let trimmed = value.trimmingCharacters(in: .whitespaces)
                            guard !trimmed.isEmpty, !profiles.enumerated().contains(where: { $0.offset != index && $0.element.name == trimmed })
                            else { return }
                            let wasExpanded = expansion.expandedNames.remove(profile.name) != nil
                            let others = profiles.enumerated().filter { $0.offset != index }.map(\.element)
                            update(index) { $0 = $0.renamed(to: trimmed, avoiding: AgentProfile.configFolders(of: others)) }
                            if wasExpanded { expansion.expandedNames.insert(trimmed) }
                        }
                        // The disclosure group clips its content, which would cut the field's top edge.
                        .padding(.top, 6)
                        LabeledContent("Folders") {
                            VStack(alignment: .trailing, spacing: 4) {
                                ForEach(profile.folders, id: \.self) { folder in
                                    HStack(spacing: 6) {
                                        Text(folder)
                                            .font(.system(.body, design: .monospaced))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                            .popupSafeTextSelection()
                                        Button {
                                            update(index) { $0.folders.removeAll { $0 == folder } }
                                        } label: {
                                            Image(systemName: "minus.circle")
                                        }
                                        .buttonStyle(.borderless)
                                        .help("Remove \(folder)")
                                        .accessibilityLabel("Remove \(folder)")
                                    }
                                }
                                Button("Add Folder…") { chooseFolder(for: index) }
                                    .controlSize(.small)
                            }
                        }
                        ProfileTextRow(title: "Claude Code Folder", value: profile.claudeConfigDir, placeholder: "Default (~/.claude)") { value in
                            update(index) { $0.claudeConfigDir = value }
                        }
                        ProfileTextRow(title: "Codex Folder", value: profile.codexHome, placeholder: "Default (~/.codex)") { value in
                            update(index) { $0.codexHome = value }
                        }
                        ProfileTextRow(title: "Antigravity Folder", value: profile.antigravityDir, placeholder: "Default (~/.gemini)") { value in
                            update(index) { $0.antigravityDir = value }
                        }
                        if !profile.environment.isEmpty {
                            LabeledContent("Environment") {
                                Text(profile.environment.keys.sorted().joined(separator: ", "))
                                    .font(.system(.body, design: .monospaced))
                                    .foregroundStyle(.paneSecondary)
                                    .lineLimit(2)
                            }
                        }
                        HStack {
                            Spacer()
                            Button("Remove Profile", role: .destructive) {
                                expansion.expandedNames.remove(profile.name)
                                var list = profiles
                                list.remove(at: index)
                                write(list)
                            }
                            .controlSize(.small)
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Text(profile.name)
                                .fontWeight(.medium)
                            if activeName == profile.name {
                                Text("Active")
                                    .font(.caption2)
                                    .foregroundStyle(Color.accentColor)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                            }
                            Spacer()
                            Text(folderSummary(for: profile))
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.paneSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }
            }
        }

        if !hostsModel.list.hosts.isEmpty {
            ForEach(hostsModel.list.hosts) { host in
                HostProfilesSection(host: host, window: window, store: hostProfiles)
            }
        }
    }
}

/// Settings › Agents › Profiles section for one remote execution host: binds this project on that
/// host to a trusted host profile and edits the host's `~/.pre/agent-profiles.json`.
private struct HostProfilesSection: View {
    let host: ExecutionHostProfile
    @ObservedObject var window: WorkspaceWindowModel
    @ObservedObject var store: HostAgentProfileStore
    @StateObject private var expansion = ProfileExpansion()

    private var hasLoaded: Bool {
        store.profilesByHost[host.id] != nil
    }

    private var profiles: [HostAgentProfile] {
        store.profilesByHost[host.id] ?? []
    }

    /// Always asks for the name: projects on any device bind by name, so a generated one could
    /// silently reconnect projects still bound to a removed profile.
    private func promptHostProfile(information: String? = nil, name: String = "") {
        window.presentNameSheet(
            title: "Add Host Profile",
            information: information ?? "Name the profile to add on \(host.name).",
            placeholder: "Profile name",
            initialValue: name,
            selectionRange: nil,
            confirmTitle: "Add"
        ) { addHostProfile(named: $0) }
    }

    private func addHostProfile(named entered: String) {
        let name = entered.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hasLoaded, !name.isEmpty else { return NSSound.beep() }
        guard !profiles.contains(where: { $0.name == name }) else {
            // After the current sheet has closed.
            Task { promptHostProfile(information: "“\(name)” already exists on \(host.name). Choose another name.", name: name) }
            return
        }
        let added = HostAgentProfile.suggested(name: name, avoiding: HostAgentProfile.rawConfigFolders(of: profiles))
        store.save(profiles + [added], to: host)
        expansion.expandedNames.insert(added.name)
    }

    private func update(_ index: Int, renamed: (old: String, new: String)? = nil, _ change: (inout HostAgentProfile) -> Void) {
        var list = profiles
        guard list.indices.contains(index) else { return }
        change(&list[index])
        store.save(list, to: host, renamed: renamed)
    }

    var body: some View {
        let currentSelection = window.mainFolder.flatMap { store.profileName(for: $0, hostID: host.id) }
        let isLoading = store.loadingHosts.contains(host.id)

        Section {
            if let folder = window.mainFolder {
                Picker("This Project", selection: Binding<String?>(
                    get: { currentSelection },
                    set: { store.setProfileName($0, for: folder, hostID: host.id) }
                )) {
                    Text("Default").tag(String?.none)
                    ForEach(profiles) { profile in
                        Text(profile.name).tag(String?.some(profile.name))
                    }
                    if let currentSelection, !profiles.contains(where: { $0.name == currentSelection }) {
                        Text("\(currentSelection) (not on host)").tag(String?.some(currentSelection))
                    }
                }
            }
            if let error = store.errorsByHost[host.id] {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
            ForEach(Array(profiles.enumerated()), id: \.offset) { index, profile in
                ClickableDisclosureGroup(isExpanded: expansion.binding(for: profile.name)) {
                    ProfileTextRow(title: "Name", value: profile.name, placeholder: "Name", monospaced: false) { value in
                        let trimmed = value.trimmingCharacters(in: .whitespaces)
                        guard !trimmed.isEmpty,
                              !profiles.enumerated().contains(where: { $0.offset != index && $0.element.name == trimmed })
                        else { return }
                        let oldName = profile.name
                        let wasExpanded = expansion.expandedNames.remove(oldName) != nil
                        update(index, renamed: (old: oldName, new: trimmed)) { $0.name = trimmed }
                        if wasExpanded { expansion.expandedNames.insert(trimmed) }
                    }
                    // The disclosure group clips its content, which would cut the field's top edge.
                    .padding(.top, 6)
                    ProfileTextRow(title: "Claude Code Folder", value: profile.claudeConfigDir, placeholder: "Default (~/.claude)") { value in
                        update(index) { $0.claudeConfigDir = value }
                    }
                    ProfileTextRow(title: "Codex Folder", value: profile.codexHome, placeholder: "Default (~/.codex)") { value in
                        update(index) { $0.codexHome = value }
                    }
                    ProfileTextRow(title: "Antigravity Folder", value: profile.antigravityDir, placeholder: "Default (~/.gemini)") { value in
                        update(index) { $0.antigravityDir = value }
                    }
                    HStack {
                        Spacer()
                        Button("Remove Profile", role: .destructive) {
                            expansion.expandedNames.remove(profile.name)
                            var list = profiles
                            list.remove(at: index)
                            store.save(list, to: host)
                        }
                        .controlSize(.small)
                    }
                } label: {
                    HStack(spacing: 8) {
                        Text(profile.name)
                            .fontWeight(.medium)
                        if currentSelection == profile.name {
                            Text("Selected")
                                .font(.caption2)
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                        }
                        Spacer()
                    }
                }
            }
        } header: {
            HStack {
                Text("Host · \(host.name)")
                Spacer()
                if isLoading {
                    ProgressView().controlSize(.small)
                }
                Button("Reload") { store.load(host: host) }
                    .controlSize(.small)
                    .disabled(isLoading)
                Button("Add Host Profile…") { promptHostProfile() }
                    .controlSize(.small)
                    .disabled(isLoading || !hasLoaded)
            }
        } footer: {
            Text("Remote runs on \(host.name) bind to the trusted host profile chosen for this project, independent of temporary worktree paths. Provider credentials stay on \(host.name); project bindings are stored on this device only.")
                .font(.caption)
                .foregroundStyle(.paneSecondary)
        }
        .onAppear {
            if store.profilesByHost[host.id] == nil {
                store.load(host: host)
            }
        }
    }
}

@MainActor
private final class ProfileTextDraft: ObservableObject {
    @Published var text: String
    var pending: Task<Void, Never>?
    init(_ text: String) { self.text = text }
}

/// A text field that saves 350 ms after typing stops, or on Return.
private struct ProfileTextRow: View {
    let title: String
    let value: String
    let placeholder: String
    var monospaced = true
    let commit: (String) -> Void

    @StateObject private var draft: ProfileTextDraft

    init(title: String, value: String, placeholder: String, monospaced: Bool = true, commit: @escaping (String) -> Void) {
        self.title = title
        self.value = value
        self.placeholder = placeholder
        self.monospaced = monospaced
        self.commit = commit
        _draft = StateObject(wrappedValue: ProfileTextDraft(value))
    }

    var body: some View {
        LabeledContent(title) {
            TextField(title, text: $draft.text, prompt: Text(placeholder))
                .labelsHidden()
                .font(monospaced ? .system(.body, design: .monospaced) : .body)
                .multilineTextAlignment(.leading)
                .paneTextField()
                .frame(maxWidth: 240)
                .onChange(of: draft.text) {
                    guard draft.text != value else { return }
                    draft.pending?.cancel()
                    let current = draft.text
                    draft.pending = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(350))
                        guard !Task.isCancelled else { return }
                        commit(current)
                    }
                }
                .onSubmit {
                    draft.pending?.cancel()
                    if draft.text != value { commit(draft.text) }
                }
                .onChange(of: value) {
                    draft.pending?.cancel()
                    if draft.text != value { draft.text = value }
                }
                .onDisappear { draft.pending?.cancel() }
        }
    }
}
