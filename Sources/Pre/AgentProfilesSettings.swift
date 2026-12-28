import AppKit
import EditorCore
import PreHostUI
import PreWorkspaceUI
import SwiftUI

extension HostAgentProfileStore {
    static let shared = HostAgentProfileStore(hosts: ExecutionHostsModel.shared)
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

    private func update(_ name: String, _ change: (inout AgentProfile) -> Void) {
        var list = profiles
        guard let index = list.firstIndex(where: { $0.name == name }) else { return }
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

    private func chooseFolder(for name: String) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = "Windows whose main folder is inside these folders use this profile."
        guard panel.runModal() == .OK else { return }
        update(name) { profile in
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
                            update(profile.name) { $0 = $0.renamed(to: trimmed, avoiding: AgentProfile.configFolders(of: others)) }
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
                                            update(profile.name) { $0.folders.removeAll { $0 == folder } }
                                        } label: {
                                            Image(systemName: "minus.circle")
                                        }
                                        .buttonStyle(.borderless)
                                        .help("Remove \(folder)")
                                        .accessibilityLabel("Remove \(folder)")
                                    }
                                }
                                Button("Add Folder…") { chooseFolder(for: profile.name) }
                                    .controlSize(.small)
                            }
                        }
                        ProfileTextRow(title: "Claude Code Folder", value: profile.claudeConfigDir, placeholder: "Default (~/.claude)") { value in
                            update(profile.name) { $0.claudeConfigDir = value }
                        }
                        ProfileTextRow(title: "Codex Folder", value: profile.codexHome, placeholder: "Default (~/.codex)") { value in
                            update(profile.name) { $0.codexHome = value }
                        }
                        ProfileTextRow(title: "Antigravity Folder", value: profile.antigravityDir, placeholder: "Default (~/.gemini)") { value in
                            update(profile.name) { $0.antigravityDir = value }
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
                HostProfilesSection(host: host, project: window.mainFolder, store: hostProfiles) { prompt in
                    window.presentNameSheet(
                        title: "Add Host Profile",
                        information: prompt.information,
                        placeholder: "Profile name",
                        initialValue: prompt.name,
                        selectionRange: nil,
                        confirmTitle: "Add"
                    ) { name in
                        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return NSSound.beep() }
                        prompt.add(name)
                    }
                }
            }
        }
    }
}
