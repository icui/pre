import EditorCore
import SwiftUI

/// Caches the latest 5-hour and weekly usage per agent provider and coordinates passive updates
/// (Claude `rate_limit_event`, Codex `account/rateLimits/updated`) with event-driven active reads
/// (Claude `get_usage` control request, Codex `account/rateLimits/read`, Antigravity `agy -p "/usage" --output-format json`).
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
            case .claude:
                fetched = await ClaudeUsageFetcher.fetch(
                    executable: window.agentExecutable(.claude),
                    workingDirectory: window.mainFolder ?? FileManager.default.homeDirectoryForCurrentUser,
                    environment: { await AppEnvironmentStore.shared.environment() }
                )
            case .fixture:
                fetched = nil
            }
            if let fetched {
                self?.record(fetched)
            }
        }
    }
}

/// Compact 5-hour & weekly circular usage rings in the chat pane's top toolbar; clicking opens `AgentUsagePopover`.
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
            // Redraw at each reset, but read the clock: an explicit schedule's first `context.date`
            // is its first (future) entry, which made a live window look already reset (`5h —`).
            TimelineView(.explicit(resetDates)) { _ in
                let now = Date()
                let group = snapshot?.primaryGroup(forModel: modelValue)
                let summary = snapshot?.compactSummary(forModel: modelValue, at: now)
                Button {
                    popover.isPresented.toggle()
                } label: {
                    if let group, group.fiveHour != nil || group.weekly != nil {
                        HStack(spacing: 8) {
                            if let fiveHour = group.fiveHour {
                                UsageWindowBadge(label: "5h", window: fiveHour, now: now)
                            }
                            if let weekly = group.weekly {
                                UsageWindowBadge(label: "7d", window: weekly, now: now)
                            }
                        }
                    } else if isRefreshing {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "gauge.with.dots.needle.bottom.50percent")
                    }
                }
                .buttonStyle(FlatToolbarButtonStyle(isSelected: popover.isPresented, flexibleWidth: true))
                .fixedSize()
                .help(Self.helpText(provider: session.provider, summary: summary, snapshot: snapshot))
                .accessibilityLabel(Self.accessibilityText(provider: session.provider, summary: summary))
            }
            .popover(isPresented: $popover.isPresented, arrowEdge: .bottom) {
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

/// One labeled circular progress ring (`5h` or `7d`) in the chat pane's top toolbar.
private struct UsageWindowBadge: View {
    let label: String
    let window: AgentRateLimitWindow
    let now: Date

    var body: some View {
        let expired = window.isExpired(at: now)
        let tint: Color = expired ? .secondary : ChatUsageBadge.tintColor(for: window.status)
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tint)
            UsageProgressRing(window: window, now: now)
        }
    }
}

/// Compact circular progress ring for one rate-limit window (5-hour or weekly).
private struct UsageProgressRing: View {
    let window: AgentRateLimitWindow
    let now: Date

    private static let size: CGFloat = 14
    private static let lineWidth: CGFloat = 2.0

    var body: some View {
        let expired = window.isExpired(at: now)
        let tint = ChatUsageBadge.tintColor(for: window.status)

        ZStack {
            if expired {
                Circle()
                    .stroke(
                        Color.primary.opacity(0.28),
                        style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [2.25, 2.25])
                    )
            } else {
                Circle()
                    .stroke(Color.primary.opacity(0.16), lineWidth: Self.lineWidth)
                if window.usedFraction > 0 {
                    Circle()
                        .trim(from: 0, to: window.usedFraction)
                        .stroke(
                            tint,
                            style: StrokeStyle(lineWidth: Self.lineWidth, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                }
            }
        }
        .padding(Self.lineWidth / 2)
        .frame(width: Self.size, height: Self.size)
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
