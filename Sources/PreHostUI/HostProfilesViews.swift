import EditorCore
import PreCore
import PreHostClient
import PreWorkspaceUI
import SwiftUI

/// Device-local host profile bindings (`AgentProfileBindings.json`) and live host profile lists
/// fetched from connected `pre-server` instances. Never reads from repository settings.
@MainActor
public final class HostAgentProfileStore: ObservableObject {
    @Published public private(set) var bindings = HostAgentProfileBindings.load()
    @Published public private(set) var profilesByHost: [UUID: [HostAgentProfile]] = [:]
    @Published public private(set) var loadingHosts: Set<UUID> = []
    @Published public private(set) var errorsByHost: [UUID: String] = [:]
    /// Each host's list as the host last reported it, without unsaved edits. Saves replace only this list.
    private var hostLists: [UUID: [HostAgentProfile]] = [:]
    private var pendingSaves: [UUID: [HostAgentProfile]] = [:]
    private var pendingRenames: [UUID: [(old: String, new: String)]] = [:]

    private let hosts: HostsModel

    public init(hosts: HostsModel) {
        self.hosts = hosts
    }

    public func profileName(for sourceProject: URL?, hostID: UUID) -> String? {
        bindings.profileName(for: sourceProject, hostID: hostID)
    }

    /// Keeps the previous choice when it can't be saved.
    public func setProfileName(_ name: String?, for sourceProject: URL, hostID: UUID) throws {
        var changed = bindings
        changed.setProfileName(name, for: sourceProject, hostID: hostID)
        try changed.save()
        bindings = changed
    }

    func chooseProfile(_ name: String?, for sourceProject: URL, hostID: UUID) {
        do {
            try setProfileName(name, for: sourceProject, hostID: hostID)
        } catch {
            errorsByHost[hostID] = "Couldn’t save the profile for this project: \(error.localizedDescription)"
        }
    }

    /// The host's list as a chat just read it, unless edits here are still being saved.
    public func note(_ profiles: [HostAgentProfile], on hostID: UUID) {
        guard pendingSaves[hostID] == nil, !loadingHosts.contains(hostID) else { return }
        hostLists[hostID] = profiles
        if profilesByHost[hostID] != profiles { profilesByHost[hostID] = profiles }
    }

    public func load(host: ExecutionHostProfile) {
        guard !loadingHosts.contains(host.id) else { return }
        loadingHosts.insert(host.id)
        errorsByHost[host.id] = nil
        Task { [weak self, hosts] in
            do {
                let connection = try await hosts.backend.open(host, workspace: hosts.list.device) { _ in }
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

    public func save(_ profiles: [HostAgentProfile], to host: ExecutionHostProfile,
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
        Task { [weak self, hosts] in
            do {
                let connection = try await hosts.backend.open(host, workspace: hosts.list.device) { _ in }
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

/// Which profiles are open in Settings › Profiles, by name.
@MainActor
public final class ProfileExpansion: ObservableObject {
    @Published public var expandedNames: Set<String> = []

    public init() {}

    public func binding(for name: String) -> Binding<Bool> {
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

/// A new host profile's name to ask for. `add` takes the entered name and asks again if it's taken.
public struct HostProfileNamePrompt {
    public let information: String
    public let name: String
    public let isAvailable: (String) -> Bool
    public let add: @MainActor (String) -> Void
}

/// Settings › Agents › Profiles section for one remote execution host: binds this project on that
/// host to a trusted host profile and edits the host's `~/.pre/agent-profiles.json`.
public struct HostProfilesSection: View {
    private let host: ExecutionHostProfile
    /// The open project, whose profile on this host is chosen here.
    private let project: URL?
    @ObservedObject private var store: HostAgentProfileStore
    /// Asks for a new profile's name in the app's own dialog.
    private let askName: (HostProfileNamePrompt) -> Void
    @StateObject private var expansion = ProfileExpansion()

    public init(host: ExecutionHostProfile, project: URL?, store: HostAgentProfileStore,
                askName: @escaping (HostProfileNamePrompt) -> Void) {
        self.host = host
        self.project = project
        self.store = store
        self.askName = askName
    }

    private var hasLoaded: Bool {
        store.profilesByHost[host.id] != nil
    }

    private var profiles: [HostAgentProfile] {
        store.profilesByHost[host.id] ?? []
    }

    /// Always asks for the name: projects on any device bind by name, so a generated one could
    /// silently reconnect projects still bound to a removed profile.
    private func promptHostProfile(information: String? = nil, name: String = "") {
        askName(HostProfileNamePrompt(
            information: information ?? "Name the profile to add on \(host.name).",
            name: name,
            isAvailable: { entered in !profiles.contains { $0.name == entered } },
            add: { addHostProfile(named: $0) }
        ))
    }

    private func addHostProfile(named entered: String) {
        let name = entered.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hasLoaded, !name.isEmpty else { return }
        guard !profiles.contains(where: { $0.name == name }) else {
            // After the current sheet has closed.
            Task { promptHostProfile(information: "“\(name)” already exists on \(host.name). Choose another name.", name: name) }
            return
        }
        let added = HostAgentProfile.suggested(name: name, avoiding: HostAgentProfile.rawConfigFolders(of: profiles))
        store.save(profiles + [added], to: host)
        expansion.expandedNames.insert(added.name)
    }

    private func update(_ name: String, renamed: (old: String, new: String)? = nil, _ change: (inout HostAgentProfile) -> Void) {
        var list = profiles
        guard let index = list.firstIndex(where: { $0.name == name }) else { return }
        change(&list[index])
        store.save(list, to: host, renamed: renamed)
    }

    public var body: some View {
        let currentSelection = project.flatMap { store.profileName(for: $0, hostID: host.id) }
        let isLoading = store.loadingHosts.contains(host.id)

        Section {
            if let project {
                Picker("This Project", selection: Binding<String?>(
                    get: { currentSelection },
                    set: { store.chooseProfile($0, for: project, hostID: host.id) }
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
                        update(profile.name, renamed: (old: oldName, new: trimmed)) { $0.name = trimmed }
                        if wasExpanded { expansion.expandedNames.insert(trimmed) }
                    }
                    // The disclosure group clips its content, which would cut the field's top edge.
                    .padding(.top, 6)
                    ProfileTextRow(title: "Claude Code Folder", value: profile.claudeConfigDir, placeholder: "Default (~/.claude)") { value in
                        update(profile.name) { $0.claudeConfigDir = value }
                    }
                    ProfileTextRow(title: "Codex Folder", value: profile.codexHome, placeholder: "Default (~/.codex)") { value in
                        update(profile.name) { $0.codexHome = value }
                    }
                    ProfileTextRow(title: "Antigravity Folder", value: profile.antigravityDir, placeholder: "Default (~/.gemini)") { value in
                        update(profile.name) { $0.antigravityDir = value }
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
                        .rowButtonStyle()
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
                    .rowButtonStyle()
                    .disabled(isLoading)
                Button("Add Host Profile…") { promptHostProfile() }
                    .controlSize(.small)
                    .rowButtonStyle()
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
    private var pending: Task<Void, Never>?
    init(_ text: String) { self.text = text }

    func cancel() {
        pending?.cancel()
        pending = nil
    }

    func edit(_ text: String, saved: String, commit: @escaping (String) -> Void) {
        cancel()
        self.text = text
        guard text != saved else { return }
        pending = Task {
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard !Task.isCancelled else { return }
            pending = nil
            commit(text)
        }
    }

    func flush(_ commit: (String) -> Void) {
        guard pending != nil else { return }
        cancel()
        commit(text)
    }
}

/// A text field that saves 350 ms after typing stops, on Return, or when the field disappears.
public struct ProfileTextRow: View {
    private let title: String
    private let value: String
    private let placeholder: String
    private let monospaced: Bool
    private let commit: (String) -> Void

    @StateObject private var draft: ProfileTextDraft

    public init(title: String, value: String, placeholder: String, monospaced: Bool = true, commit: @escaping (String) -> Void) {
        self.title = title
        self.value = value
        self.placeholder = placeholder
        self.monospaced = monospaced
        self.commit = commit
        _draft = StateObject(wrappedValue: ProfileTextDraft(value))
    }

    public var body: some View {
        LabeledContent(title) {
            TextField(title, text: Binding(
                get: { draft.text },
                set: { draft.edit($0, saved: value, commit: commit) }
            ), prompt: Text(placeholder))
                .labelsHidden()
                .font(monospaced ? .system(.body, design: .monospaced) : .body)
                .multilineTextAlignment(.leading)
                #if os(iOS)
                .textInputAutocapitalization(monospaced ? .never : .words)
                .autocorrectionDisabled()
                #endif
                .paneTextField()
                .frame(maxWidth: 240)
                .onSubmit { draft.flush(commit) }
                .onChange(of: value) {
                    draft.cancel()
                    if draft.text != value { draft.text = value }
                }
                .onDisappear { draft.flush(commit) }
        }
    }
}
