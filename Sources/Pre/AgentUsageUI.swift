import EditorCore
import SwiftUI

/// Caches the latest 5-hour and weekly usage per agent provider and coordinates passive updates
/// (Claude `rate_limit_event`, Codex `account/rateLimits/updated`) with event-driven active reads
/// (Codex `account/rateLimits/read`, Antigravity `agy -p "/usage" --output-format json`).
@MainActor
final class AgentUsageStore: ObservableObject {
    static let shared = AgentUsageStore()

    @Published private(set) var snapshots: [ChatProvider: AgentRateLimitSnapshot] = [:]
    @Published private(set) var refreshing: Set<ChatProvider> = []

    private var lastAttemptAt: [ChatProvider: Date] = [:]
    private var lastPassiveUpdateAt: [ChatProvider: Date] = [:]

    private static func defaultsKey(_ provider: ChatProvider) -> String {
        "PreAgentUsage.\(provider.rawValue)"
    }

    private init() {
        let decoder = JSONDecoder()
        for provider in ChatProvider.allCases {
            if let data = UserDefaults.standard.data(forKey: Self.defaultsKey(provider)),
               let snapshot = try? decoder.decode(AgentRateLimitSnapshot.self, from: data) {
                snapshots[provider] = snapshot
            }
        }
    }

    func snapshot(for provider: ChatProvider) -> AgentRateLimitSnapshot? {
        snapshots[provider]
    }

    func isRefreshing(_ provider: ChatProvider) -> Bool {
        refreshing.contains(provider)
    }

    func record(_ snapshot: AgentRateLimitSnapshot) {
        let merged = snapshots[snapshot.provider]?.merging(snapshot) ?? snapshot
        snapshots[snapshot.provider] = merged
        lastPassiveUpdateAt[snapshot.provider] = Date()
        if let data = try? JSONEncoder().encode(merged) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey(snapshot.provider))
        }
    }

    func receivedUpdate(for provider: ChatProvider, since date: Date) -> Bool {
        guard let last = lastPassiveUpdateAt[provider] else { return false }
        return last >= date
    }

    func refreshIfNeeded(for provider: ChatProvider, trigger: AgentUsageRefreshTrigger, using window: WorkspaceWindowModel) {
        let now = Date()
        guard AgentUsageRefreshPolicy.default.shouldRefresh(
            provider: provider,
            trigger: trigger,
            snapshot: snapshots[provider],
            lastAttemptAt: lastAttemptAt[provider],
            isRefreshing: refreshing.contains(provider),
            now: now
        ) else { return }

        refreshing.insert(provider)
        lastAttemptAt[provider] = now

        Task { [weak self, weak window] in
            defer { self?.refreshing.remove(provider) }
            guard let window else { return }
            let fetched: AgentRateLimitSnapshot?
            switch provider {
            case .codex:
                fetched = await window.fetchCodexRateLimits()
            case .antigravity:
                let executable = window.agentExecutable(.antigravity)
                let folder = window.mainFolder ?? FileManager.default.homeDirectoryForCurrentUser
                fetched = await AntigravityUsageFetcher.fetch(
                    executable: executable,
                    workingDirectory: folder,
                    environment: { await AppEnvironmentStore.shared.environment() }
                )
            case .claude, .fixture:
                fetched = nil
            }
            if let fetched {
                self?.record(fetched)
            }
        }
    }
}

/// Compact 5-hour & weekly usage button in the chat composer bar; clicking opens `AgentUsagePopover`.
struct ChatUsageBadge: View {
    @ObservedObject var window: WorkspaceWindowModel
    let session: ChatSession
    @ObservedObject private var store = AgentUsageStore.shared

    private final class PopoverState: ObservableObject {
        @Published var isPresented = false
    }

    @StateObject private var popover = PopoverState()

    var body: some View {
        let snapshot = store.snapshot(for: session.provider)
        let isRefreshing = store.isRefreshing(session.provider)
        let modelValue = window.chatModel(session).option.value
        let resetDates = snapshot?.upcomingResetDates(forModel: modelValue) ?? []

        if session.provider.agentProvider != nil || snapshot != nil {
            TimelineView(.explicit(resetDates)) { context in
                let now = context.date
                let summary = snapshot?.compactSummary(forModel: modelValue, at: now)
                let status = snapshot?.worstStatus(forModel: modelValue, at: now) ?? .allowed
                Button {
                    popover.isPresented.toggle()
                } label: {
                    HStack(spacing: 4) {
                        if isRefreshing && summary == nil {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: Self.symbolName(for: status))
                                .font(.caption)
                        }
                        if let summary {
                            Text(summary)
                                .font(.caption)
                                .monospacedDigit()
                        }
                    }
                    .foregroundStyle(Self.tintColor(for: status))
                }
                .buttonStyle(.borderless)
                .fixedSize()
                .help(Self.helpText(provider: session.provider, summary: summary, snapshot: snapshot))
                .accessibilityLabel(Self.accessibilityText(provider: session.provider, summary: summary))
            }
            .popover(isPresented: $popover.isPresented, arrowEdge: .top) {
                AgentUsagePopover(window: window, provider: session.provider, modelValue: modelValue, store: store)
            }
            .onAppear {
                window.refreshAgentUsage(for: session.provider, trigger: .chatOpened)
            }
            .onChange(of: session.provider) { _, newProvider in
                window.refreshAgentUsage(for: newProvider, trigger: .chatOpened)
            }
        }
    }

    static func symbolName(for status: AgentRateLimitWindow.Status) -> String {
        switch status {
        case .allowed: "gauge.with.dots.needle.bottom.50percent"
        case .warning: "exclamationmark.triangle.fill"
        case .rejected: "exclamationmark.octagon.fill"
        }
    }

    static func tintColor(for status: AgentRateLimitWindow.Status) -> Color {
        switch status {
        case .allowed: .secondary
        case .warning: .orange
        case .rejected: .red
        }
    }

    static func helpText(provider: ChatProvider, summary: String?, snapshot: AgentRateLimitSnapshot?) -> String {
        if let summary {
            return "\(provider.displayName) usage: \(summary). Click for reset times and refresh."
        }
        if AgentUsageRefreshPolicy.supportsActiveRefresh(provider) {
            return "\(provider.displayName) usage. Click to view or refresh."
        }
        return "\(provider.displayName) usage updates automatically during replies."
    }

    static func accessibilityText(provider: ChatProvider, summary: String?) -> String {
        if let summary {
            return "\(provider.displayName) usage, \(summary)"
        }
        return "\(provider.displayName) usage"
    }
}

/// Detail popover opened from `ChatUsageBadge`: 5-hour and weekly progress bars, reset countdowns,
/// refresh button, and link to Settings › Agents.
struct AgentUsagePopover: View {
    @ObservedObject var window: WorkspaceWindowModel
    let provider: ChatProvider
    let modelValue: String?
    @ObservedObject var store: AgentUsageStore

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let now = context.date
            let snapshot = store.snapshot(for: provider)
            let isRefreshing = store.isRefreshing(provider)
            let canRefresh = AgentUsageRefreshPolicy.supportsActiveRefresh(provider)

            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 8) {
                    Text("\(provider.displayName) Usage")
                        .font(.headline)
                    Spacer(minLength: 12)
                    if canRefresh {
                        if isRefreshing {
                            ProgressView().controlSize(.small)
                        }
                        Button {
                            window.refreshAgentUsage(for: provider, trigger: .manual)
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.borderless)
                        .disabled(isRefreshing)
                        .help("Refresh \(provider.displayName) usage")
                        .accessibilityLabel("Refresh \(provider.displayName) usage")
                    }
                }

                if let snapshot, !snapshot.displayGroups.isEmpty {
                    AgentUsageSnapshotView(snapshot: snapshot, now: now, highlightModel: modelValue)
                } else if isRefreshing {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Checking usage…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text(canRefresh
                         ? "No usage recorded yet. Click Refresh to check your current limits."
                         : "No usage recorded yet. \(provider.displayName) reports 5-hour and weekly limits automatically during replies.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Divider()

                HStack {
                    if let snapshot {
                        Text("Updated \(Self.relativeTime(snapshot.updatedAt, relativeTo: now))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if !canRefresh {
                        Text("Updates on reply")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("All Providers…") {
                        window.showSettings(focusKey: SettingKey.agentDefaultProvider.rawValue)
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                }
            }
            .padding(14)
            .frame(width: 280)
        }
    }

    static func relativeTime(_ date: Date, relativeTo now: Date) -> String {
        let elapsed = Int(now.timeIntervalSince(date))
        if elapsed < 45 { return "just now" }
        let minutes = elapsed / 60
        if minutes < 60 { return "\(minutes)m ago" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h ago" }
        let days = hours / 24
        return "\(days)d ago"
    }
}

/// Reusable 5-hour and weekly bar rows for both the chat popover and Settings › Agents › Usage.
struct AgentUsageSnapshotView: View {
    let snapshot: AgentRateLimitSnapshot
    let now: Date
    var highlightModel: String? = nil

    var body: some View {
        let groups = snapshot.displayGroups
        let highlightedID = highlightModel.flatMap { snapshot.primaryGroup(forModel: $0)?.id }
        VStack(alignment: .leading, spacing: 10) {
            ForEach(groups) { group in
                VStack(alignment: .leading, spacing: 6) {
                    if let name = group.name, !name.isEmpty {
                        HStack(spacing: 6) {
                            Text(name)
                                .font(.subheadline.weight(.medium))
                            if groups.count > 1, group.id == highlightedID {
                                Text("Active")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.primary.opacity(0.08), in: Capsule())
                            }
                        }
                    }
                    if let fiveHour = group.fiveHour {
                        AgentUsageWindowRow(title: "5-hour", window: fiveHour, now: now)
                    }
                    if let weekly = group.weekly {
                        AgentUsageWindowRow(title: "Weekly", window: weekly, now: now)
                    }
                }
            }
        }
    }
}

private struct AgentUsageWindowRow: View {
    let title: String
    let window: AgentRateLimitWindow
    let now: Date

    var body: some View {
        let expired = window.isExpired(at: now)
        let tint: Color = if expired {
            .secondary
        } else {
            switch window.status {
            case .allowed: .accentColor
            case .warning: .orange
            case .rejected: .red
            }
        }

        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.callout)
                Spacer()
                if expired {
                    Text("Reset")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("\(window.usedPercent)% used")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(window.status == .allowed ? .primary : tint)
                }
            }
            ProgressView(value: expired ? 0 : window.usedFraction, total: 1.0)
                .tint(tint)
            if let resetsAt = window.resetsAt {
                Text(expired
                     ? "Window reset — refresh to update"
                     : "Resets \(AgentRateLimitSnapshot.formatResetCountdown(until: resetsAt, from: now))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// Settings › Agents › Usage section listing all three CLI providers with Refresh controls.
struct AgentUsageSettingsSection: View {
    @ObservedObject var window: WorkspaceWindowModel
    @ObservedObject private var store = AgentUsageStore.shared

    private static let providers: [ChatProvider] = [.claude, .codex, .antigravity]

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let now = context.date
            Section {
                ForEach(Self.providers, id: \.self) { provider in
                    let snapshot = store.snapshot(for: provider)
                    let isRefreshing = store.isRefreshing(provider)
                    let canRefresh = AgentUsageRefreshPolicy.supportsActiveRefresh(provider)

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(provider.displayName)
                                .font(.headline)
                            Spacer()
                            if let snapshot {
                                Text("Updated \(AgentUsagePopover.relativeTime(snapshot.updatedAt, relativeTo: now))")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if canRefresh {
                                if isRefreshing {
                                    ProgressView().controlSize(.small)
                                }
                                Button("Refresh") {
                                    window.refreshAgentUsage(for: provider, trigger: .manual)
                                }
                                .controlSize(.small)
                                .disabled(isRefreshing)
                            }
                        }
                        if let snapshot, !snapshot.displayGroups.isEmpty {
                            AgentUsageSnapshotView(snapshot: snapshot, now: now)
                        } else {
                            Text(canRefresh
                                 ? "No usage recorded yet."
                                 : "Updates automatically during \(provider.displayName) replies.")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
            } header: {
                Text("Usage")
            }
        }
    }
}
