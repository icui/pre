import EditorCore
import SwiftUI

/// Settings › General › Panes.
public struct PanesSettingsSection: View {
    public static let keys = [SettingKey.utilitiesOpenAsPopups.rawValue, SettingKey.commandBarOpensPopups.rawValue]
    let context: SettingsEditContext

    public init(context: SettingsEditContext) { self.context = context }

    public var body: some View {
        if context.matchesAny(Self.keys) {
            Section("Panes") {
                SettingSwitchRow(.utilitiesOpenAsPopups, context: context)
                SettingSwitchRow(.commandBarOpensPopups, context: context)
            }
        }
    }
}

/// Settings › Editor › Diffs.
public struct DiffSettingsSection: View {
    public static let keys = [SettingKey.editorDiffLayout.rawValue]
    let context: SettingsEditContext

    public init(context: SettingsEditContext) { self.context = context }

    public var body: some View {
        if context.matchesAny(Self.keys) {
            Section("Diffs") {
                SettingPickerRow(.editorDiffLayout, context: context)
            }
        }
    }
}

/// Settings › Hosts › Remote Changes.
public struct RemotePrefetchSettingsSection: View {
    public static let keys = [
        SettingKey.hostsPrefetchRemoteChanges.rawValue,
        SettingKey.hostsPrefetchMaxFiles.rawValue,
        SettingKey.hostsPrefetchMaxMegabytes.rawValue
    ]
    let context: SettingsEditContext

    public init(context: SettingsEditContext) { self.context = context }

    public var body: some View {
        if context.matchesAny(Self.keys) {
            Section {
                SettingSwitchRow(.hostsPrefetchRemoteChanges, context: context)
                if context.shown.bool(for: .hostsPrefetchRemoteChanges) || !context.query.isEmpty {
                    SettingNumberRow(.hostsPrefetchMaxFiles, unit: ("file", "files"), step: 10, context: context)
                    SettingNumberRow(.hostsPrefetchMaxMegabytes, unit: ("MB", "MB"), step: 1, context: context)
                }
            } header: {
                Text("Remote Changes")
            } footer: {
                Text("Prefetched files stay in memory without changing your local folder, and are discarded if the host changes or memory runs low.")
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
            }
        }
    }
}

/// Settings › Sidebar: the order of the entries below the divider and how many closed ones show.
public struct SidebarSettingsSections: View {
    private struct Limit {
        let key: SettingKey<Int>
        let title: String
        let unit: (String, String)
    }

    private static let limits = [
        Limit(key: .sidebarFileLimit, title: "Recent Files", unit: ("file", "files")),
        Limit(key: .sidebarFolderLimit, title: "Recent Folders", unit: ("folder", "folders")),
        Limit(key: .sidebarHistoryLimit, title: "Past Terminals", unit: ("terminal", "terminals")),
        Limit(key: .sidebarCommitLimit, title: "Recent Commits", unit: ("commit", "commits")),
        Limit(key: .sidebarChatLimit, title: "Past Chats", unit: ("chat", "chats"))
    ]

    let context: SettingsEditContext
    private let limits: [Limit]

    /// `keepsPastTerminals` is false where closed terminals aren't kept (iPad).
    public init(context: SettingsEditContext, keepsPastTerminals: Bool = true) {
        self.context = context
        limits = Self.limits.filter { keepsPastTerminals || $0.key.rawValue != SettingKey.sidebarHistoryLimit.rawValue }
    }

    /// The settings these sections show, for the category's search matches.
    public static func keys(keepsPastTerminals: Bool = true) -> [String] {
        [SettingKey.sidebarOrder.rawValue, SettingKey.sidebarGroupOrder.rawValue]
            + limits.map(\.key.rawValue).filter { keepsPastTerminals || $0 != SettingKey.sidebarHistoryLimit.rawValue }
    }

    public var body: some View {
        if context.matches(.sidebarOrder) || context.matches(.sidebarGroupOrder) {
            Section("Layout") {
                SettingPickerRow(.sidebarOrder, context: context.unfiltered)
                if context.shown.string(for: .sidebarOrder) == DynamicSidebarMode.custom.rawValue {
                    groupOrderControls
                }
            }
        }
        if context.matchesAny(limits.map(\.key.rawValue)) {
            Section {
                ForEach(limits, id: \.key.rawValue) { limit in
                    SettingNumberRow(limit.key, title: limit.title, caption: "", unit: limit.unit, names: [-1: "Unlimited"], context: context)
                }
            } header: {
                Text("Visible History")
            } footer: {
                Text("How many closed, unpinned entries appear in the sidebar. Open panes and unsaved files always appear, and hidden items remain searchable in ⌘L.")
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
            }
        }
    }

    @ViewBuilder
    private var groupOrderControls: some View {
        let key = SettingKey<[String]>.sidebarGroupOrder.rawValue
        let groups = DynamicSidebarGroup.normalized(context.shown.stringArray(for: .sidebarGroupOrder))
        ForEach(groups.indices, id: \.self) { index in
            HStack {
                Text(groups[index].rawValue)
                Spacer()
                ForEach([-1, 1], id: \.self) { offset in
                    Button {
                        var reordered = groups
                        reordered.swapAt(index, index + offset)
                        context.set(.array(reordered.map { .string($0.rawValue) }), forKey: key)
                    } label: {
                        Image(systemName: offset < 0 ? "chevron.up" : "chevron.down")
                    }
                    .rowButtonStyle()
                    .accessibilityLabel("Move \(groups[index].rawValue) \(offset < 0 ? "up" : "down")")
                    .disabled(!groups.indices.contains(index + offset))
                }
            }
            .disabled(context.isReadOnly(key))
        }
        if context.hasExplicitValue(forKey: key) {
            Button("Reset Group Order") { context.reset(key) }
                .disabled(context.isReadOnly(key))
        }
    }
}
