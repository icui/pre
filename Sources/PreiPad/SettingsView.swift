#if os(iOS)
import EditorCore
import PreHostClient
import PreHostUI
import PreWorkspaceUI
import SwiftUI

extension SettingsCategoryID {
    /// Author and saved sign-ins for the iPad's embedded Git; the Mac uses the person's own Git setup.
    static let git = SettingsCategoryID(title: "Git", symbolName: "arrow.triangle.branch")
}

/// Settings on the iPad: the shared frame with the categories the iPad can use. Global settings only.
struct IPadSettingsView: View {
    @EnvironmentObject private var model: IPadModel
    @EnvironmentObject private var hosts: HostsModel

    var body: some View {
        IPadSettingsContent(model: model, hosts: hosts, navigation: model.settingsNavigation)
    }
}

private struct IPadSettingsContent: View {
    @ObservedObject var model: IPadModel
    @ObservedObject var hosts: HostsModel
    @ObservedObject var navigation: AgentSettingsNavigation
    @State private var namePrompt: HostProfileNamePrompt?
    @State private var profileName = ""

    private static let hostsKeywords = ["host", "hosts", "ssh", "execution", "server", "remote", "public key", "fingerprint"]
    private static let gitKeywords = ["git", "author", "name", "email", "credentials", "token", "password", "ssh key"]
    private static let profileKeywords = ["profile", "account", "work", "sign in", "config", "claude_config_dir", "codex_home"]

    private var categories: [SettingsCategory] {
        func settings(_ keys: [String]) -> [SettingDescriptor] { keys.compactMap(model.settings.registry.descriptor(forKey:)) }
        let generalKeys = PanesSettingsSection.keys + [
            SettingKey.workspaceDefaultBranch.rawValue,
            SettingKey.intelligenceEnabled.rawValue,
            SettingKey.intelligenceAutoGenerateCommitMessage.rawValue,
            SettingKey.terminalHistoryLimit.rawValue
        ]
        return [
            SettingsCategory(.general, settings: settings(generalKeys)),
            SettingsCategory(.sidebar, settings: settings(SidebarSettingsSections.keys()),
                             keywords: model.workspace == nil ? [] : PinnedEntriesSection.keywords),
            SettingsCategory(.editor, settings: settings([SettingKey.editorLineNumbers.rawValue] + DiffSettingsSection.keys)),
            SettingsCategory(.keyboard, settings: settings([SettingKey.terminalOptionAsMeta.rawValue])) { query in
                KeyboardShortcutsSections.matchCount(query.text, value: keybindings, commands: IPadModel.shortcutCommands)
            },
            SettingsCategory(.hosts, keywords: Self.hostsKeywords),
            SettingsCategory(.git, keywords: Self.gitKeywords),
            SettingsCategory(.agents, group: "Agents", settings: settings(AgentSettingsSections<EmptyView>.hostKeys()),
                             keywords: AgentSettingsSections<EmptyView>.usageKeywords),
            SettingsCategory(.profiles, group: "Agents", keywords: Self.profileKeywords)
        ]
    }

    private var keybindings: SettingValue? { model.settings.global.values[KeyboardShortcutsSections.settingKey] }

    private func editContext(_ query: SettingsQuery = SettingsQuery()) -> SettingsEditContext {
        SettingsEditContext(settings: model.settings, query: query, highlightedKey: navigation.highlightedKey,
                            write: { model.set($1, to: $0) })
    }

    private var notice: SettingsNotice? {
        let context = editContext()
        guard context.isFileMalformed else { return nil }
        return SettingsNotice(message: "Settings can’t be read. Editing controls are paused.", detail: context.diagnostics.first?.message)
    }

    var body: some View {
        SettingsFrame(navigation: navigation, categories: categories, notice: notice) { text, _ in
            TextField("Filter settings…", text: text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .accessibilityIdentifier("PreSettingsSearchField")
        } content: { category, query in
            sections(for: category, editContext(query))
        }
        .alert("Add Host Profile", isPresented: Binding(get: { namePrompt != nil }, set: { if !$0 { namePrompt = nil } }),
               presenting: namePrompt) { prompt in
            let name = profileName.trimmingCharacters(in: .whitespacesAndNewlines)
            TextField("Profile name", text: $profileName)
                .autocorrectionDisabled()
            Button("Cancel", role: .cancel) {}
            Button("Add") { prompt.add(name) }
                .disabled(name.isEmpty || !prompt.isAvailable(name))
        } message: { prompt in
            Text("\(prompt.information) Choose a name this host doesn’t have yet.")
        }
    }

    @ViewBuilder
    private func sections(for category: SettingsCategoryID, _ context: SettingsEditContext) -> some View {
        switch category {
        case .general:
            if context.matches(.workspaceDefaultBranch) {
                Section("Workspace") {
                    SettingTextRow(.workspaceDefaultBranch, monospaced: true, context: context)
                }
            }
            PanesSettingsSection(context: context)
            if context.matchesAny([SettingKey.intelligenceEnabled.rawValue, SettingKey.intelligenceAutoGenerateCommitMessage.rawValue]) {
                Section("Intelligence") {
                    SettingSwitchRow(.intelligenceEnabled, context: context)
                    SettingSwitchRow(.intelligenceAutoGenerateCommitMessage, context: context)
                    if context.matches(.intelligenceEnabled) {
                        LabeledContent("Model Status") {
                            Text(model.intelligenceAvailability.statusSummary)
                                .font(.caption)
                                .foregroundStyle(.paneSecondary)
                                .accessibilityIdentifier("PreIntelligenceStatusLabel")
                        }
                    }
                }
            }
            if context.matches(.terminalHistoryLimit) {
                Section("Terminal") {
                    SettingNumberRow(.terminalHistoryLimit, unit: ("terminal", "terminals"), context: context)
                }
            }
        case .sidebar:
            if model.workspace != nil, context.query.matches(keywords: PinnedEntriesSection.keywords) {
                PinnedEntriesSection(defaults: model.pinnedEntryDefaults, pins: model.pins, hidden: model.sidebarClose.hidden,
                                     setVisible: model.setPinnedEntry,
                                     move: model.movePinnedEntry, restore: model.restoreDefaultEntries)
            }
            SidebarSettingsSections(context: context)
        case .editor:
            if context.matches(.editorLineNumbers) {
                Section("Display") { SettingSwitchRow(.editorLineNumbers, context: context) }
            }
            DiffSettingsSection(context: context)
        case .hosts:
            HostsSections(model: hosts, explanation: "Pre connects over SSH with this iPad’s key when work needs a host, and installs Pre Server there if needed. Each project chooses where its tasks, terminals and new chats run with the location button in its toolbar.", tools: model.hostTools)
            Section {
                Button("Add Host…", systemImage: "plus") { model.isAddingHost = true }
                    .accessibilityIdentifier("PreAddHostButton")
            } footer: {
                Text("Enter the host's address, user and port. The iPad reads no SSH configuration, so SSH aliases and jump hosts from a Mac don't apply; it signs in with this iPad's key only.")
            }
            DeviceKeySection(footer: "Add this line to ~/.ssh/authorized_keys on each host. The private key was made on this iPad and stays in its Keychain; it is never copied or synced.",
                             isHighlighted: navigation.highlightedKey == DeviceKeySection.rowID)
        case .git:
            Section {
                TextField("Author Name", text: Binding(get: { model.gitAuthorName }, set: { model.gitAuthorName = $0 }))
                    .textContentType(.name)
                    .autocorrectionDisabled()
                TextField("Author Email", text: Binding(get: { model.gitAuthorEmail }, set: { model.gitAuthorEmail = $0 }))
                    .textContentType(.emailAddress)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("Author")
            } footer: {
                Text("Used for the commits you make on this iPad.")
            }
            GitCredentialsSection()
            Section {
                Button("This iPad's SSH Key", systemImage: "key") {
                    navigation.highlight(DeviceKeySection.rowID, in: .hosts)
                }
                .accessibilityIdentifier("PreShowDeviceKeyButton")
            } footer: {
                Text("SSH remotes sign in with the same key as hosts. It’s in Hosts.")
            }
        case .keyboard:
            if context.matches(.terminalOptionAsMeta) {
                Section("Terminal") {
                    SettingSwitchRow(.terminalOptionAsMeta, context: context)
                }
            }
            KeyboardShortcutsSections(value: keybindings, commands: IPadModel.shortcutCommands, scopes: IPadModel.shortcutScopes,
                                      query: context.query.text, capture: { [model] _, isOn in model.isRecordingShortcut = isOn },
                                      edit: { change in
                                          let key = KeyboardShortcutsSections.settingKey
                                          model.set(key, to: change(model.settings.global.values[key]))
                                      })
                .disabled(context.isReadOnly(KeyboardShortcutsSections.settingKey))
        case .agents:
            agentsSections(context)
        case .profiles:
            profilesSections
        default:
            EmptyView()
        }
    }

    /// Agents only run on hosts here, so there are no folder-based profiles like the Mac's own.
    @ViewBuilder
    private var profilesSections: some View {
        if hosts.list.hosts.isEmpty {
            Section {
                Text("Profiles are kept on execution hosts. Add a host to set them up.")
                    .foregroundStyle(.paneSecondary)
                Button("Open Hosts") { navigation.show(.hosts) }
            }
        }
        ForEach(hosts.list.hosts) { host in
            HostProfilesSection(host: host, project: model.workspace?.root, store: model.hostProfiles) { prompt in
                profileName = prompt.name
                namePrompt = prompt
            }
        }
    }

    /// Chats run on the project's host, so models and usage are that host's.
    private func agentsSections(_ context: SettingsEditContext) -> some View {
        let host = model.runHost
        let profile = host.flatMap(model.chatProfileName)
        return AgentSettingsSections(context: context, navigation: navigation, runsLocally: false,
                                     modelScope: host.map { .host($0.id, profile: profile) } ?? .local, accountName: profile ?? host?.name) { provider in
            if let host { model.refreshHostModels([provider], on: host) }
        } usage: { provider, showsTitle in
            if let host, let account = model.chatAccount(provider.agentProvider, on: host) {
                AgentAccountUsageView(provider: provider, account: account, showProviderTitle: showsTitle,
                                      refresh: { model.refreshHostUsage(for: provider, account: account, trigger: .manual) })
            } else if !showsTitle || provider == .claude {
                Text("Choose a host for the open project to see its models and usage.").foregroundStyle(.paneSecondary)
            }
        }
    }
}
#endif
