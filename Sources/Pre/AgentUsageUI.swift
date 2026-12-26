import EditorCore
import PreWorkspaceUI
import SwiftUI

/// Caches the latest 5-hour and weekly usage per agent provider and coordinates passive updates
/// (Claude `rate_limit_event`, Codex `account/rateLimits/updated`) with event-driven active reads
/// (Claude `get_usage` control request, Codex `account/rateLimits/read`, Antigravity `agy -p "/usage" --output-format json`).
@MainActor
final class AgentUsageStore: ObservableObject {
    static let shared = AgentUsageStore()

    /// Keyed by provider, execution target, and profile (`claude@local`, `claude@local:Acme`,
    /// `claude@host:<uuid>:Work`): each execution account is isolated.
    @Published private(set) var snapshots: [String: AgentRateLimitSnapshot] = [:]
    @Published private(set) var refreshing: Set<String> = []

    private var lastAttemptAt: [String: Date] = [:]
    private var lastPassiveUpdateAt: [String: Date] = [:]

    private static let defaultsPrefix = "PreAgentUsage."

    static func key(_ provider: ChatProvider, account: AgentAccountBinding) -> String {
        account.usageKey(providerRawValue: provider.rawValue)
    }

    private init() {
        let decoder = JSONDecoder()
        for (name, value) in UserDefaults.standard.dictionaryRepresentation() where name.hasPrefix(Self.defaultsPrefix) {
            if let data = value as? Data, let snapshot = try? decoder.decode(AgentRateLimitSnapshot.self, from: data) {
                snapshots[String(name.dropFirst(Self.defaultsPrefix.count))] = snapshot
            }
        }
    }

    func snapshot(for provider: ChatProvider, account: AgentAccountBinding) -> AgentRateLimitSnapshot? {
        snapshots[Self.key(provider, account: account)]
    }

    func isRefreshing(_ provider: ChatProvider, account: AgentAccountBinding) -> Bool {
        refreshing.contains(Self.key(provider, account: account))
    }

    func record(_ snapshot: AgentRateLimitSnapshot, account: AgentAccountBinding) {
        let key = Self.key(snapshot.provider, account: account)
        let merged = snapshots[key]?.merging(snapshot) ?? snapshot
        snapshots[key] = merged
        lastPassiveUpdateAt[key] = Date()
        if let data = try? JSONEncoder().encode(merged) {
            UserDefaults.standard.set(data, forKey: Self.defaultsPrefix + key)
        }
    }

    func receivedUpdate(for provider: ChatProvider, account: AgentAccountBinding, since date: Date) -> Bool {
        guard let last = lastPassiveUpdateAt[Self.key(provider, account: account)] else { return false }
        return last >= date
    }

    func refreshIfNeeded(for provider: ChatProvider, trigger: AgentUsageRefreshTrigger, using window: WorkspaceWindowModel) {
        let now = Date()
        let profile = window.agentProfile
        let account = window.activeAgentAccount(for: provider)
        let key = Self.key(provider, account: account)
        guard AgentUsageRefreshPolicy.default.shouldRefresh(
            provider: provider,
            trigger: trigger,
            snapshot: snapshots[key],
            lastAttemptAt: lastAttemptAt[key],
            isRefreshing: refreshing.contains(key),
            now: now
        ) else { return }

        refreshing.insert(key)
        lastAttemptAt[key] = now

        Task { [weak self, weak window] in
            defer { self?.refreshing.remove(key) }
            guard let window else { return }
            let fetched: AgentRateLimitSnapshot?
            let folder = window.mainFolder ?? FileManager.default.homeDirectoryForCurrentUser
            switch provider {
            case .codex:
                fetched = await window.fetchCodexRateLimits()
            case .antigravity:
                fetched = await AntigravityUsageFetcher.fetch(
                    executable: window.agentExecutable(.antigravity),
                    arguments: profile?.arguments(for: .antigravity) ?? [],
                    workingDirectory: folder,
                    environment: window.agentEnvironment(for: .antigravity, profile: profile)
                )
            case .claude:
                fetched = await ClaudeUsageFetcher.fetch(
                    executable: window.agentExecutable(.claude),
                    workingDirectory: folder,
                    environment: window.agentEnvironment(for: .claude, profile: profile),
                    onModels: { models in
                        Task { @MainActor in AgentModelStore.shared.update(models, for: .claude) }
                    }
                )
            case .fixture:
                fetched = nil
            }
            if let fetched {
                self?.record(fetched, account: account)
            }
        }
    }
}

/// Compact 5-hour & weekly dual-ring usage indicators in the chat pane's top toolbar; clicking opens `AgentUsagePopover`.
struct ChatUsageBadge: View {
    @ObservedObject var window: WorkspaceWindowModel
    let session: ChatSession
    @ObservedObject private var store = AgentUsageStore.shared

    private final class PopoverState: ObservableObject {
        @Published var isPresented = false
    }

    @StateObject private var popover = PopoverState()

    var body: some View {
        let account = window.chatAccount(session)
        let snapshot = store.snapshot(for: session.provider, account: account)
        let isRefreshing = store.isRefreshing(session.provider, account: account)
        let modelValue = window.chatModel(session).option.value

        if session.provider.agentProvider != nil || snapshot != nil {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                let now = context.date
                let group = snapshot?.primaryGroup(forModel: modelValue)
                let summary = snapshot?.compactSummary(forModel: modelValue, at: now)
                Button {
                    popover.isPresented.toggle()
                } label: {
                    if let group, group.fiveHour != nil || group.weekly != nil {
                        HStack(spacing: 8) {
                            if let fiveHour = group.fiveHour {
                                UsageWindowBadge(
                                    label: "5h",
                                    window: fiveHour,
                                    windowDuration: AgentRateLimitWindow.fiveHourDuration,
                                    now: now
                                )
                            }
                            if let weekly = group.weekly {
                                UsageWindowBadge(
                                    label: "7d",
                                    window: weekly,
                                    windowDuration: AgentRateLimitWindow.weeklyDuration,
                                    now: now
                                )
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
                .help(Self.helpText(provider: session.provider, group: group, now: now))
                .accessibilityLabel(Self.accessibilityText(provider: session.provider, summary: summary))
            }
            .popover(isPresented: $popover.isPresented, arrowEdge: .bottom) {
                AgentUsagePopover(window: window, session: session, provider: session.provider, modelValue: modelValue, store: store)
            }
            .onAppear {
                if !account.isRemote { window.refreshAgentUsage(for: session.provider, trigger: .chatOpened) }
            }
            .onChange(of: session.provider) { _, newProvider in
                if !account.isRemote { window.refreshAgentUsage(for: newProvider, trigger: .chatOpened) }
            }
        }
    }

    static func tintColor(for pace: AgentRateLimitWindow.Pace) -> Color {
        switch pace {
        case .onPace: .primary.opacity(0.70)
        case .ahead: .orange
        case .high: .red
        }
    }

    static func labelColor(for pace: AgentRateLimitWindow.Pace) -> Color {
        switch pace {
        case .onPace: .secondary
        case .ahead: .orange
        case .high: .red
        }
    }

    static func helpText(provider: ChatProvider, group: AgentRateLimitGroup?, now: Date) -> String {
        if let group {
            var parts: [String] = []
            if let fiveHour = group.fiveHour {
                parts.append(windowHelp("5h", fiveHour, duration: AgentRateLimitWindow.fiveHourDuration, now: now))
            }
            if let weekly = group.weekly {
                parts.append(windowHelp("7d", weekly, duration: AgentRateLimitWindow.weeklyDuration, now: now))
            }
            if !parts.isEmpty {
                return "\(provider.displayName) usage — \(parts.joined(separator: ", ")). Outer ring: usage, inner ring: time elapsed. Click for details."
            }
        }
        if AgentUsageRefreshPolicy.supportsActiveRefresh(provider) {
            return "\(provider.displayName) usage. Click to view or refresh."
        }
        return "\(provider.displayName) usage updates automatically during replies."
    }

    private static func windowHelp(_ label: String, _ window: AgentRateLimitWindow, duration: TimeInterval, now: Date) -> String {
        if window.isExpired(at: now) { return "\(label): reset" }
        if let elapsed = window.elapsedFraction(windowDuration: duration, at: now) {
            let elapsedPercent = Int((elapsed * 100).rounded())
            return "\(label): \(window.usedPercent)% used (\(elapsedPercent)% elapsed)"
        }
        return "\(label): \(window.usedPercent)% used"
    }

    static func accessibilityText(provider: ChatProvider, summary: String?) -> String {
        if let summary {
            return "\(provider.displayName) usage, \(summary)"
        }
        return "\(provider.displayName) usage"
    }
}

/// One labeled dual-ring indicator (`5h` or `7d`) in the chat pane's top toolbar.
private struct UsageWindowBadge: View {
    let label: String
    let window: AgentRateLimitWindow
    let windowDuration: TimeInterval
    let now: Date

    var body: some View {
        let expired = window.isExpired(at: now)
        let pace = window.pace(windowDuration: windowDuration, at: now)
        let labelTint: Color = expired ? .secondary : ChatUsageBadge.labelColor(for: pace)
        HStack(spacing: 4) {
            Text(label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(labelTint)
            UsageProgressRing(window: window, windowDuration: windowDuration, now: now)
        }
    }
}

/// Concentric circular gauge: outer ring shows token usage %, inner ring shows elapsed time % in the window.
/// Outer ring tints orange when usage is ahead of elapsed time, and red when well ahead or limit reached.
private struct UsageProgressRing: View {
    let window: AgentRateLimitWindow
    let windowDuration: TimeInterval
    let now: Date

    private static let size: CGFloat = 18
    private static let outerLineWidth: CGFloat = 2.2
    private static let innerLineWidth: CGFloat = 1.5
    private static let innerInset: CGFloat = 4.25

    var body: some View {
        let expired = window.isExpired(at: now)
        let pace = window.pace(windowDuration: windowDuration, at: now)
        let usageTint = ChatUsageBadge.tintColor(for: pace)
        let elapsed = expired ? nil : window.elapsedFraction(windowDuration: windowDuration, at: now)

        ZStack {
            if expired {
                Circle()
                    .stroke(
                        Color.primary.opacity(0.28),
                        style: StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: [2.5, 2.5])
                    )
                    .padding(Self.outerLineWidth / 2)
            } else {
                // Outer ring: token usage
                Circle()
                    .stroke(Color.primary.opacity(0.14), lineWidth: Self.outerLineWidth)
                    .padding(Self.outerLineWidth / 2)
                if window.usedFraction > 0 {
                    Circle()
                        .trim(from: 0, to: window.usedFraction)
                        .stroke(
                            usageTint,
                            style: StrokeStyle(lineWidth: Self.outerLineWidth, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                        .padding(Self.outerLineWidth / 2)
                }

                // Inner ring: elapsed time within the window
                if let elapsed {
                    Circle()
                        .stroke(Color.primary.opacity(0.09), lineWidth: Self.innerLineWidth)
                        .padding(Self.innerInset)
                    if elapsed > 0 {
                        Circle()
                            .trim(from: 0, to: elapsed)
                            .stroke(
                                Color.primary.opacity(0.38),
                                style: StrokeStyle(lineWidth: Self.innerLineWidth, lineCap: .round)
                            )
                            .rotationEffect(.degrees(-90))
                            .padding(Self.innerInset)
                    }
                }
            }
        }
        .frame(width: Self.size, height: Self.size)
    }
}

/// Detail popover opened from `ChatUsageBadge`: 5-hour and weekly progress bars, reset countdowns,
/// refresh button, and link to Settings › Agents.
struct AgentUsagePopover: View {
    @ObservedObject var window: WorkspaceWindowModel
    let session: ChatSession
    let provider: ChatProvider
    let modelValue: String?
    @ObservedObject var store: AgentUsageStore

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            let now = context.date
            let account = window.chatAccount(session)
            let snapshot = store.snapshot(for: provider, account: account)
            let isRefreshing = store.isRefreshing(provider, account: account)
            let canRefresh = !account.isRemote && AgentUsageRefreshPolicy.supportsActiveRefresh(provider)

            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 8) {
                    Text("\(provider.displayName) Usage" + (window.chatProfileName(session).map { " · \($0)" } ?? ""))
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
                        AgentUsageWindowRow(
                            title: "5-hour",
                            window: fiveHour,
                            windowDuration: AgentRateLimitWindow.fiveHourDuration,
                            now: now
                        )
                    }
                    if let weekly = group.weekly {
                        AgentUsageWindowRow(
                            title: "Weekly",
                            window: weekly,
                            windowDuration: AgentRateLimitWindow.weeklyDuration,
                            now: now
                        )
                    }
                }
            }
        }
    }
}

private struct AgentUsageWindowRow: View {
    let title: String
    let window: AgentRateLimitWindow
    let windowDuration: TimeInterval
    let now: Date

    var body: some View {
        let expired = window.isExpired(at: now)
        let pace = window.pace(windowDuration: windowDuration, at: now)
        let elapsed = expired ? nil : window.elapsedFraction(windowDuration: windowDuration, at: now)
        let tint: Color = if expired {
            .secondary
        } else {
            switch pace {
            case .onPace: .accentColor
            case .ahead: .orange
            case .high: .red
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
                        .foregroundStyle(pace == .onPace ? .primary : tint)
                }
            }
            ProgressView(value: expired ? 0 : window.usedFraction, total: 1.0)
                .tint(tint)
                .overlay {
                    if let elapsed {
                        GeometryReader { geo in
                            Capsule()
                                .fill(Color.primary.opacity(0.65))
                                .frame(width: 2, height: 10)
                                .position(x: max(1, min(geo.size.width - 1, geo.size.width * elapsed)),
                                          y: geo.size.height / 2)
                        }
                        .allowsHitTesting(false)
                    }
                }
            if let resetsAt = window.resetsAt {
                let subtitle: String = if expired {
                    "Window reset — refresh to update"
                } else if let elapsed {
                    "Resets \(AgentRateLimitSnapshot.formatResetCountdown(until: resetsAt, from: now)) · \(Int((elapsed * 100).rounded()))% elapsed"
                } else {
                    "Resets \(AgentRateLimitSnapshot.formatResetCountdown(until: resetsAt, from: now))"
                }
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// Single-provider usage block for Settings › Agents (and search results), with Refresh control.
struct AgentProviderUsageView: View {
    @ObservedObject var window: WorkspaceWindowModel
    let provider: ChatProvider
    var showProviderTitle: Bool = false
    @ObservedObject private var store = AgentUsageStore.shared

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            content(now: context.date)
        }
    }

    @ViewBuilder
    private func content(now: Date) -> some View {
        let account = window.activeAgentAccount(for: provider)
        let snapshot = store.snapshot(for: provider, account: account)
        let isRefreshing = store.isRefreshing(provider, account: account)
        let canRefresh = AgentUsageRefreshPolicy.supportsActiveRefresh(provider)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(showProviderTitle ? provider.displayName : usageLabel)
                    .font(showProviderTitle ? .headline : .callout.weight(.medium))
                Spacer()
                if let snapshot {
                    Text("Updated \(AgentUsagePopover.relativeTime(snapshot.updatedAt, relativeTo: now))")
                        .font(.caption)
                        .foregroundStyle(.paneSecondary)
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
                    .foregroundStyle(.paneSecondary)
            }
        }
        .padding(.vertical, 2)
    }

    private var usageLabel: String {
        if let profile = window.agentProfile {
            return "Usage · \(profile.name)"
        }
        return "Usage"
    }
}
