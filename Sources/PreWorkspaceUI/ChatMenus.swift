import EditorCore
import ImageIO
import SwiftUI

/// Where a cached agent model catalog came from: this Mac's local CLIs or a remote execution host
/// (optionally scoped to one host agent profile).
public enum AgentModelCatalogScope: Hashable, Sendable {
    case local
    case host(UUID, profile: String?)

    public var normalized: AgentModelCatalogScope {
        switch self {
        case .local:
            return .local
        case .host(let id, let profile):
            let trimmed = profile?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .host(id, profile: trimmed?.isEmpty == false ? trimmed : nil)
        }
    }

    fileprivate static let localPrefix = "PreAgentModels."
    fileprivate static let hostPrefix = "PreHostAgentModels."

    fileprivate func storageKey(for provider: ChatProvider) -> String {
        switch normalized {
        case .local:
            return Self.localPrefix + provider.rawValue
        case .host(let id, let profile):
            return Self.hostPrefix + "\(id.uuidString).\(provider.rawValue).\(profile ?? "")"
        }
    }

    fileprivate static func parseHostStorageKey(_ key: String) -> (scope: AgentModelCatalogScope, provider: ChatProvider)? {
        guard key.hasPrefix(hostPrefix) else { return nil }
        let rest = key.dropFirst(hostPrefix.count)
        guard let firstDot = rest.firstIndex(of: ".") else { return nil }
        let idString = String(rest[..<firstDot])
        let afterID = rest[rest.index(after: firstDot)...]
        guard let secondDot = afterID.firstIndex(of: ".") else { return nil }
        let providerRaw = String(afterID[..<secondDot])
        let profileRaw = String(afterID[afterID.index(after: secondDot)...])
        guard let hostID = UUID(uuidString: idString),
              let provider = ChatProvider(rawValue: providerRaw) else { return nil }
        return (.host(hostID, profile: profileRaw.isEmpty ? nil : profileRaw), provider)
    }
}

/// Remembers the models each agent CLI last reported—locally on this Mac and per execution host/profile—
/// plus per-provider model and effort level visibility toggles, so Mac and iPad share the same picker behavior.
@MainActor
public final class AgentModelStore: ObservableObject {
    public static let shared = AgentModelStore()

    private struct CatalogKey: Hashable {
        let scope: AgentModelCatalogScope
        let provider: ChatProvider

        init(scope: AgentModelCatalogScope, provider: ChatProvider) {
            self.scope = scope.normalized
            self.provider = provider
        }
    }

    @Published private var catalogs: [CatalogKey: [AgentModelOption]] = [:]
    @Published private var hidden: [ChatProvider: Set<String>] = [:]
    @Published private var hiddenEfforts: [ChatProvider: Set<String>] = [:]
    @Published private var refreshingHostKeys: Set<CatalogKey> = []

    /// Sticky toggle in the Review split button's menu: when on, runs the review inline and sends
    /// findings back to the origin chat instead of opening a separate Plan chat.
    @Published public var reviewInAutoSendBack: Bool {
        didSet { UserDefaults.standard.set(reviewInAutoSendBack, forKey: Self.reviewInAutoKey) }
    }
    /// Sticky toggle in the Review split button's menu: when on, an inline auto-review's command
    /// approval requests are allowed automatically; edits and other tools still wait on the card.
    @Published public var reviewInAutoApproveCommands: Bool {
        didSet { UserDefaults.standard.set(reviewInAutoApproveCommands, forKey: Self.reviewInAutoApproveCommandsKey) }
    }

    public struct ReviewModelChoice: Codable, Equatable, Sendable {
        public var provider: ChatProvider
        public var model: String

        public init(provider: ChatProvider, model: String) {
            self.provider = provider
            self.model = model
        }
    }

    /// Up to the two most recently used selections for the Review split button, most recent first.
    @Published public var reviewInRecent: [ReviewModelChoice] {
        didSet {
            if let data = try? JSONEncoder().encode(reviewInRecent) {
                UserDefaults.standard.set(data, forKey: Self.reviewInRecentKey)
            }
        }
    }

    private static let reviewInAutoKey = "PreReviewInAutoSendBack"
    private static let reviewInAutoApproveCommandsKey = "PreReviewInAutoApproveCommands"
    private static let reviewInRecentKey = "PreReviewInRecentModels"
    private static let hiddenEffortsPrefix = "PreHiddenEffortLevels."

    private init() {
        reviewInAutoSendBack = UserDefaults.standard.bool(forKey: Self.reviewInAutoKey)
        reviewInAutoApproveCommands = UserDefaults.standard.bool(forKey: Self.reviewInAutoApproveCommandsKey)
        if let data = UserDefaults.standard.data(forKey: Self.reviewInRecentKey),
           let decoded = try? JSONDecoder().decode([ReviewModelChoice].self, from: data) {
            reviewInRecent = Array(decoded.prefix(2))
        } else {
            reviewInRecent = []
        }
        let defaults = UserDefaults.standard
        let decoder = JSONDecoder()
        for provider in ChatProvider.allCases {
            hidden[provider] = Set(defaults.stringArray(forKey: "PreHiddenModels." + provider.rawValue) ?? [])
            hiddenEfforts[provider] = Set(defaults.stringArray(forKey: Self.hiddenEffortsPrefix + provider.rawValue) ?? [])
            if let data = defaults.data(forKey: AgentModelCatalogScope.local.storageKey(for: provider)),
               let models = try? decoder.decode([AgentModelOption].self, from: data) {
                catalogs[CatalogKey(scope: .local, provider: provider)] = models
            }
        }
        for (key, value) in defaults.dictionaryRepresentation()
        where key.hasPrefix(AgentModelCatalogScope.hostPrefix) {
            guard let data = value as? Data,
                  let parsed = AgentModelCatalogScope.parseHostStorageKey(key),
                  let models = try? decoder.decode([AgentModelOption].self, from: data) else { continue }
            catalogs[CatalogKey(scope: parsed.scope, provider: parsed.provider)] = models
        }
    }

    public func setReviewInSelection(provider: ChatProvider, model: String) {
        let choice = ReviewModelChoice(provider: provider, model: model)
        let updated = Array(([choice] + reviewInRecent.filter { $0 != choice }).prefix(2))
        guard updated != reviewInRecent else { return }
        reviewInRecent = updated
    }

    /// Resolves the Review button's provider/model against visible catalog entries.
    /// Respects an explicit card override; otherwise returns the most recent of the last two
    /// saved review models that differs from `avoiding`, or `nil` until the user picks one.
    public func reviewInSelection(
        avoiding: ReviewModelChoice? = nil,
        explicit: ReviewModelChoice? = nil,
        scope: AgentModelCatalogScope = .local
    ) -> (provider: ChatProvider, model: AgentModelOption)? {
        let providers: [ChatProvider] = [.claude, .codex, .antigravity]

        func visibleMatch(for choice: ReviewModelChoice) -> (provider: ChatProvider, model: AgentModelOption)? {
            guard providers.contains(choice.provider) else { return nil }
            let visible = models(for: choice.provider, scope: scope).filter { shows($0, for: choice.provider) }
            guard let match = visible.first(where: { $0.value == choice.model }) else { return nil }
            return (choice.provider, match)
        }

        if let explicit, let match = visibleMatch(for: explicit) {
            return match
        }
        for saved in reviewInRecent where saved != avoiding {
            if let match = visibleMatch(for: saved) {
                return match
            }
        }
        return nil
    }

    private func saveHidden(_ values: Set<String>, for provider: ChatProvider) {
        guard hidden[provider] != values else { return }
        hidden[provider] = values
        UserDefaults.standard.set(values.sorted(), forKey: "PreHiddenModels." + provider.rawValue)
    }

    public func shows(_ model: AgentModelOption, for provider: ChatProvider) -> Bool {
        hidden[provider]?.contains(model.value) != true
    }

    public func setShown(_ shown: Bool, model: AgentModelOption, provider: ChatProvider) {
        var values = hidden[provider] ?? []
        if shown { values.remove(model.value) } else { values.insert(model.value) }
        saveHidden(values, for: provider)
    }

    public func showsEffort(_ level: String, for provider: ChatProvider) -> Bool {
        hiddenEfforts[provider]?.contains(level) != true
    }

    public func setEffortShown(_ shown: Bool, level: String, provider: ChatProvider) {
        var values = hiddenEfforts[provider] ?? []
        if shown { values.remove(level) } else { values.insert(level) }
        hiddenEfforts[provider] = values
        UserDefaults.standard.set(values.sorted(), forKey: Self.hiddenEffortsPrefix + provider.rawValue)
    }

    public func models(for provider: ChatProvider, scope: AgentModelCatalogScope = .local) -> [AgentModelOption] {
        catalogs[CatalogKey(scope: scope, provider: provider)] ?? AgentModelOption.builtInModels(for: provider)
    }

    public func isRefreshing(scope: AgentModelCatalogScope, providers: [ChatProvider]) -> Bool {
        let normalized = scope.normalized
        return providers.contains { refreshingHostKeys.contains(CatalogKey(scope: normalized, provider: $0)) }
    }

    public func update(_ models: [AgentModelOption], for provider: ChatProvider, scope: AgentModelCatalogScope = .local) {
        let normalized = scope.normalized
        let key = CatalogKey(scope: normalized, provider: provider)
        guard !models.isEmpty, catalogs[key] != models else { return }
        catalogs[key] = models
        UserDefaults.standard.set(try? JSONEncoder().encode(models), forKey: normalized.storageKey(for: provider))
    }

    public func clear(for provider: ChatProvider, scope: AgentModelCatalogScope = .local) {
        let normalized = scope.normalized
        let key = CatalogKey(scope: normalized, provider: provider)
        catalogs[key] = nil
        UserDefaults.standard.removeObject(forKey: normalized.storageKey(for: provider))
    }

    /// Queries `host` over a single `HostConnection` for the requested CLI providers' model catalogs.
    /// `executable` returns the command name to probe on the host's PATH, or `nil` to skip that provider.
    public func refreshHostCatalogs(
        providers: [ChatProvider],
        hostID: UUID,
        profile: String?,
        openConnection: @escaping @MainActor () async throws -> HostConnection,
        executable: (AgentProvider) -> String? = { $0.defaultExecutableName }
    ) {
        let scope = AgentModelCatalogScope.host(hostID, profile: profile).normalized
        let normalizedProfile: String? = if case .host(_, let p) = scope { p } else { nil }
        let targets: [(provider: ChatProvider, agent: AgentProvider, executable: String)] = providers.compactMap { provider in
            guard let agent = provider.agentProvider,
                  let exec = executable(agent), !exec.isEmpty else { return nil }
            let key = CatalogKey(scope: scope, provider: provider)
            guard !refreshingHostKeys.contains(key) else { return nil }
            return (provider, agent, exec)
        }
        guard !targets.isEmpty else { return }

        let keys = targets.map { CatalogKey(scope: scope, provider: $0.provider) }
        for key in keys { refreshingHostKeys.insert(key) }
        // Not tied to the view that asked: opening or closing the picker shouldn't drop the answer.
        Task { @MainActor [weak self] in
            defer {
                if let self {
                    for key in keys { self.refreshingHostKeys.remove(key) }
                }
            }

            guard let connection = try? await openConnection() else { return }
            defer { connection.close() }
            // For a new chat to say when its CLI isn't there.
            async let checked = try? HostToolStore.shared.check(targets.map(\.executable), on: hostID, profile: normalizedProfile, over: connection)

            await withTaskGroup(of: (ChatProvider, [AgentModelOption]?).self) { group in
                for target in targets {
                    group.addTask {
                        let result = try? await connection.agentModels(
                            for: target.agent,
                            executable: target.executable,
                            profile: normalizedProfile
                        )
                        return (target.provider, result)
                    }
                }
                for await (provider, models) in group {
                    guard let self, let models else { continue }
                    if models.isEmpty {
                        self.clear(for: provider, scope: scope)
                    } else {
                        self.update(models, for: provider, scope: scope)
                    }
                }
            }
            _ = await checked
        }
    }
}

/// Shared label formatting for the chat composer's model picker button ("Opus 5.5 · High", or "Claude").
public enum ChatModelLabel {
    public static func label(_ model: AgentModelOption, _ effort: String?, _ provider: ChatProvider) -> String {
        let name = model.isDefault && provider.agentProvider != nil ? provider.shortName : model.displayName
        return effort.map { "\(name) · \(AgentModelOption.effortLabel($0))" } ?? name
    }
}

/// The composer keeps the active permission visible as an icon while effort stays inside the picker.
public struct ChatModelButton: View {
    let name: String
    let permission: AgentPermissionLevel
    let effort: String?
    let action: () -> Void

    public init(session: ChatSession, model: AgentModelOption, effort: String?, action: @escaping () -> Void) {
        name = ChatModelLabel.label(model, nil, session.provider)
        permission = session.permission
        self.effort = effort
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: permission.symbolName)
                    .foregroundStyle(permission == .fullAccess ? Color.orange : Color.secondary)
                Text(name).fontWeight(.medium)
                Image(systemName: "chevron.down").font(.caption2.bold()).foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .font(.subheadline)
            .padding(.horizontal, 10)
            #if os(iOS)
            .padding(.vertical, 7)
            #else
            .padding(.vertical, 4)
            #endif
            .background(.secondary.opacity(0.12), in: Capsule())
            #if os(iOS)
            .frame(minHeight: 44)
            #endif
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: false, vertical: true)
        .layoutPriority(-1)
        .help("Permissions: \(permission.displayName). Choose model, thinking effort and permissions")
        .accessibilityLabel("Model: \(name), effort \(AgentModelOption.effortLabel(effort)), permissions: \(permission.displayName)")
    }
}

/// The empty message field's prompt and accessibility label, shared by Mac and iPad. They name
/// the host the chat runs on; `hostName` is nil when there is nowhere else to run.
public enum ChatComposerPrompt {
    public static func text(isRunning: Bool, willSteer: Bool = false) -> String {
        isRunning ? (willSteer ? "Add to the reply" : "Queue a follow-up") : "Message"
    }

    public static func accessibilityLabel(hostName: String?) -> String {
        hostName.map { "Chat message, runs on \($0)" } ?? "Chat message"
    }
}

/// Popover for choosing provider, model, thinking effort, and model visibility, shared by Mac and iPad.
public struct ChatModelPopover: View {
    public let session: ChatSession
    public let scope: AgentModelCatalogScope
    public let current: AgentModelOption
    public let effort: String?
    @ObservedObject public var store: AgentModelStore
    public let onSelectModel: (ChatProvider, AgentModelOption) -> Void
    let codexSandbox: CodexSandboxMode
    let onSelectPermission: (AgentPermissionLevel) -> Void
    let onOpenSettings: () -> Void
    public let onSelectEffort: (String?) -> Void

    public init(
        session: ChatSession,
        scope: AgentModelCatalogScope,
        current: AgentModelOption,
        effort: String?,
        store: AgentModelStore = .shared,
        onSelectModel: @escaping (ChatProvider, AgentModelOption) -> Void,
        onSelectEffort: @escaping (String?) -> Void,
        codexSandbox: CodexSandboxMode,
        onSelectPermission: @escaping (AgentPermissionLevel) -> Void,
        onOpenSettings: @escaping () -> Void
    ) {
        self.session = session
        self.scope = scope
        self.current = current
        self.effort = effort
        self.store = store
        self.onSelectModel = onSelectModel
        self.onSelectEffort = onSelectEffort
        self.codexSandbox = codexSandbox
        self.onSelectPermission = onSelectPermission
        self.onOpenSettings = onOpenSettings
    }

    private final class PickerState: ObservableObject {
        @Published var configuring = false
        @Published var showingEffortInfo = false
        @Published var listHeight: CGFloat = 0
        @Published var baseBottomBarHeight: CGFloat = 42
        @Published var effortHeight: CGFloat = 54
    }

    @StateObject private var state = PickerState()

    /// Fits six effort tabs (Claude's levels) at their natural 432 points, plus the side padding.
    private static let popoverWidth: CGFloat = 460
    private static let maxPopoverHeight: CGFloat = 500
    private static let topScrollMargin: CGFloat = 14

    private var visibleProviders: [ChatProvider] {
        if state.configuring { return [.claude, .codex, .antigravity] }
        guard session.canChangeProvider else { return [session.provider] }
        return [.claude, .codex, .antigravity]
    }

    private func models(for provider: ChatProvider) -> [AgentModelOption] {
        let models = store.models(for: provider, scope: scope)
        if state.configuring { return models }
        var choices = models.filter { store.shows($0, for: provider) }
        if provider == session.provider && !choices.contains(where: { $0.id == current.id }) {
            choices.insert(current, at: 0)
        }
        return choices
    }

    private func isCurrent(_ model: AgentModelOption, _ provider: ChatProvider) -> Bool {
        provider == session.provider && model.value == current.value
    }

    public var body: some View {
        // The chat's own level keeps its tab while hidden, so the selection is never blank.
        let stops: [String?] = [nil] + current.effortLevels
            .filter { $0 == effort || store.showsEffort($0, for: session.provider) }
            .map(Optional.some)
        let providers = visibleProviders
        let anyModelHasEffort = providers.contains { provider in
            models(for: provider).contains { !$0.effortLevels.isEmpty }
        }
        let showEffort = !current.effortLevels.isEmpty
        // Keep the popover's total height steady when switching between models with and without effort:
        // applying maxHeight outside the safeAreaBars caps long lists to one height, and minHeight
        // reserves the effort controls' room on short lists that mix effort and non-effort models.
        let minPopoverHeight: CGFloat? = !state.configuring && anyModelHasEffort && !showEffort && state.listHeight > 0
            ? min(Self.maxPopoverHeight, Self.topScrollMargin + state.listHeight
                  + state.baseBottomBarHeight + state.effortHeight)
            : nil
        let isRefreshing = store.isRefreshing(scope: scope, providers: providers)

        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(providers.filter { !models(for: $0).isEmpty }, id: \.self) { provider in
                    Text(provider.displayName)
                        .font(.headline)
                        .padding(.top, provider == providers.first ? 0 : 8)
                    ForEach(models(for: provider)) { model in
                        if state.configuring {
                            Toggle(isOn: Binding(
                                get: { store.shows(model, for: provider) },
                                set: { store.setShown($0, model: model, provider: provider) })) {
                                Text(model.displayName)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .padding(.vertical, 3)
                        } else {
                            modelButton(model, provider: provider)
                        }
                    }
                }
                if !state.configuring {
                    HStack {
                        Button { state.configuring = true } label: {
                            HStack(spacing: 6) {
                                // Same leading column as the models' checkmarks.
                                Image(systemName: "checkmark").hidden()
                                    .overlay { Image(systemName: "slider.horizontal.3") }
                                Text("Configure Models…")
                                Spacer(minLength: 0)
                            }
                            .foregroundStyle(.paneSecondary)
                            #if os(iOS)
                            .padding(.vertical, 6)
                            #else
                            .padding(.vertical, 3)
                            #endif
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if isRefreshing { ProgressView().controlSize(.small) }
                    }
                    .padding(.top, 8)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if state.listHeight != $0 { state.listHeight = $0 } }
        }
        // A new list for each screen, so configuring starts at the top rather than at its button.
        .id(state.configuring)
        .contentMargins(.top, Self.topScrollMargin, for: .scrollContent)
        .scrollEdgeEffectStyle(.hard, for: .vertical)
        .safeAreaBar(edge: .top, spacing: 0) {
            if state.configuring {
                HStack {
                    Text("Model visibility").font(.headline)
                    Spacer()
                    if isRefreshing { ProgressView().controlSize(.small) }
                    Button("Done") { state.configuring = false }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
            }
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            if !state.configuring {
                VStack(alignment: .leading, spacing: 14) {
                    if showEffort {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                Text("Thinking effort").font(.headline)
                                Button("About Thinking Effort", systemImage: "info.circle") {
                                    state.showingEffortInfo.toggle()
                                }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                                .foregroundStyle(.secondary)
                                .help("What each level does, and which ones to show")
                                .popover(isPresented: $state.showingEffortInfo) { effortInfo }
                            }
                            // More tabs than this are wider than the popover and would push its contents out of view.
                            if stops.count > 6 {
                                let selected = stops.firstIndex(of: effort) ?? 0
                                ScrollView(.horizontal) { effortTabs(stops).padding(.horizontal, 14) }
                                    .scrollIndicators(.hidden)
                                    .defaultScrollAnchor(selected < stops.count / 2 ? .leading : .trailing)
                                    .padding(.horizontal, -14)
                            } else {
                                effortTabs(stops)
                            }
                        }
                        .onGeometryChange(for: CGFloat.self) { $0.size.height + 14 } action: { if state.effortHeight != $0 { state.effortHeight = $0 } }
                    }
                    ChatPermissionMenu(permission: session.permission, provider: session.provider,
                                       codexSandbox: codexSandbox, onSelect: onSelectPermission,
                                       onOpenSettings: onOpenSettings)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height + 24 } action: {
                            if state.baseBottomBarHeight != $0 { state.baseBottomBarHeight = $0 }
                        }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
        }
        .frame(width: Self.popoverWidth)
        .frame(minHeight: minPopoverHeight, maxHeight: Self.maxPopoverHeight)
    }

    private func effortTabs(_ stops: [String?]) -> some View {
        Picker("Thinking effort", selection: Binding(get: { effort }, set: { onSelectEffort($0) })) {
            ForEach(stops, id: \.self) { level in
                Text(Self.effortTabLabel(level))
                    .accessibilityLabel(AgentModelOption.effortLabel(level))
                    .tag(level)
            }
        }
        .pickerStyle(.tabs)
        .buttonSizing(.flexible)
        .labelsHidden()
    }

    /// Explains each level of the current model; the switches choose which ones get a tab.
    private var effortInfo: some View {
        VStack(alignment: .leading, spacing: 10) {
            effortInfoLabel(nil)
            ForEach(current.effortLevels, id: \.self) { level in
                Toggle(isOn: Binding(
                    get: { store.showsEffort(level, for: session.provider) },
                    set: { store.setEffortShown($0, level: level, provider: session.provider) })) {
                    effortInfoLabel(level)
                }
                .toggleStyle(.switch)
                .controlSize(.small)
            }
            Divider()
            Text("Levels you turn off are hidden for all \(session.provider.displayName) chats.")
                .font(.caption)
                .foregroundStyle(.paneSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: 300, alignment: .leading)
        .padding(14)
        .presentationCompactAdaptation(.popover)
    }

    private func effortInfoLabel(_ level: String?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(AgentModelOption.effortLabel(level)).fontWeight(.medium)
            if let text = current.effortDescription(level, provider: session.provider) {
                Text(text)
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// Shortened where the full name would crowd the other tabs.
    private static func effortTabLabel(_ level: String?) -> String {
        switch level {
        case "medium": "Med"
        case "xhigh": "XHigh"
        default: AgentModelOption.effortLabel(level)
        }
    }

    private func modelButton(_ model: AgentModelOption, provider: ChatProvider) -> some View {
        Button {
            onSelectModel(provider, model)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "checkmark").opacity(isCurrent(model, provider) ? 1 : 0)
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.displayName)
                    if !model.description.isEmpty {
                        Text(model.description).font(.caption).foregroundStyle(.paneSecondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(model.displayName)
        #if os(iOS)
        .padding(.vertical, 6)
        #else
        .padding(.vertical, 3)
        #endif
    }
}

private struct ChatPermissionMenu: View {
    let permission: AgentPermissionLevel
    let provider: ChatProvider
    let codexSandbox: CodexSandboxMode
    let onSelect: (AgentPermissionLevel) -> Void
    let onOpenSettings: () -> Void

    private final class Confirmation: ObservableObject {
        @Published var pending = false
        @Published var showingInfo = false
    }

    @StateObject private var confirmation = Confirmation()

    var body: some View {
        if confirmation.pending {
            VStack(alignment: .leading, spacing: 8) {
                Text(AgentPermissionLevel.fullAccess.summary(on: provider, codexSandbox: codexSandbox))
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Cancel", role: .cancel) { confirmation.pending = false }
                    Spacer()
                    Button("Allow Full Access", role: .destructive) {
                        confirmation.pending = false
                        onSelect(.fullAccess)
                    }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("Permissions").font(.headline)
                    Button("About Permissions", systemImage: "info.circle") { confirmation.showingInfo.toggle() }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("What each permission level allows")
                        .popover(isPresented: $confirmation.showingInfo) { info }
                }
                Picker("Permissions", selection: Binding(get: { permission }, set: { level in
                    guard level != permission else { return }
                    if level == .fullAccess {
                        confirmation.pending = true
                    } else {
                        onSelect(level)
                    }
                })) {
                    ForEach(AgentPermissionLevel.allCases) { level in
                        Text(Self.tabLabel(level))
                            .accessibilityLabel(level.displayName)
                            .tag(level)
                    }
                }
                .pickerStyle(.tabs)
                .buttonSizing(.flexible)
                .labelsHidden()
            }
        }
    }

    /// Shortened where the full name would crowd the other tabs.
    private static func tabLabel(_ level: AgentPermissionLevel) -> String {
        switch level {
        case .acceptEdits: "Edits"
        case .fullAccess: "Full"
        default: level.displayName
        }
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(AgentPermissionLevel.allCases) { level in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: level.symbolName)
                        .foregroundStyle(level == .fullAccess ? Color.orange : Color.secondary)
                        .frame(width: 20)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(level.displayName).fontWeight(.medium)
                        Text(level.summary(on: provider, codexSandbox: codexSandbox))
                            .font(.caption)
                            .foregroundStyle(.paneSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            Divider()
            Button("Permission Settings…") {
                confirmation.showingInfo = false
                onOpenSettings()
            }
        }
        .frame(width: 280, alignment: .leading)
        .padding(14)
        .presentationCompactAdaptation(.popover)
    }
}

/// Small spinner + secondary text shown while a turn is working, connecting, or loading changes.
public struct ChatWorkingLabel: View {
    public let text: String

    public init(text: String) {
        self.text = text
    }

    public var body: some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text(text).foregroundStyle(.paneSecondary)
        }
    }
}

/// Empty-chat explanation shared by Mac and iPad: provider, permission level, and host summary.
public struct ChatEmptyStateHeader: View {
    public let provider: ChatProvider
    public let permission: AgentPermissionLevel
    public let interactiveApprovals: Bool
    public let codexSandbox: CodexSandboxMode
    public let hostName: String?

    public init(
        provider: ChatProvider,
        permission: AgentPermissionLevel,
        interactiveApprovals: Bool = true,
        codexSandbox: CodexSandboxMode = .workspaceWrite,
        hostName: String? = nil
    ) {
        self.provider = provider
        self.permission = permission
        self.interactiveApprovals = interactiveApprovals
        self.codexSandbox = codexSandbox
        self.hostName = hostName
    }

    public var body: some View {
        Text("\(provider.displayName) · \(permission.displayName)")
            .font(.headline)
        Text(provider.descriptor.permissionsSummary(
            permission: permission,
            claudeInteractiveApprovals: interactiveApprovals,
            codexSandbox: codexSandbox,
            host: hostName
        ))
        .foregroundStyle(.paneSecondary)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Compact capsule pill for pinned or sent chat attachments (used on iPad to match Mac's pills).
public struct ChatCompactAttachmentPill: View {
    public let attachment: ChatAttachment
    let isPinned: Bool
    let onInclude: (() -> Void)?
    public let onRemove: (() -> Void)?

    /// `isPinned` marks one that goes with every message until it's removed.
    /// With `onInclude` it's a dashed suggestion from an open pane, not attached until tapped.
    public init(attachment: ChatAttachment, isPinned: Bool = false, onRemove: (() -> Void)? = nil, onInclude: (() -> Void)? = nil) {
        self.attachment = attachment
        self.isPinned = isPinned
        self.onInclude = onInclude
        self.onRemove = onRemove
    }

    public var body: some View {
        if let onInclude {
            Button(action: onInclude) {
                pill.foregroundStyle(.secondary)
                    .overlay {
                        Capsule().strokeBorder(Color.secondary.opacity(0.55), style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                    }
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Include \(attachment.title)")
        } else {
            pill
        }
    }

    private var pill: some View {
        HStack(spacing: 4) {
            if attachment.kind == .image, let path = attachment.path {
                ChatImageThumbnail(path: path, maxPixelSize: 64)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 18, height: 18)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
            } else {
                Image(systemName: symbol)
            }
            Text(attachment.title)
                .lineLimit(1)
            if isPinned {
                Image(systemName: "pin.fill")
                    .font(.caption2)
                    .foregroundStyle(.paneSecondary)
            }
            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.paneSecondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(attachment.title)")
            }
        }
        .font(.callout)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(Color.secondary.opacity(onInclude == nil ? 0.15 : 0.05)))
    }

    private var symbol: String {
        switch attachment.kind {
        case .file: "doc.text"
        case .selection: "text.cursor"
        case .findResults: "magnifyingglass"
        case .problems: "exclamationmark.triangle"
        case .changes: "plus.forwardslash.minus"
        case .reviewComment: "text.bubble"
        case .terminal: "terminal"
        case .build: "hammer"
        case .check: "xmark.octagon"
        case .helpTopic: "book"
        case .pane: "macwindow"
        case .image: "photo"
        }
    }
}

/// An image attachment's picture, read at `maxPixelSize` away from the main thread. A photo symbol
/// stands in until then, and when the file is gone.
public struct ChatImageThumbnail: View {
    let path: String
    let maxPixelSize: Int
    @State private var image: CGImage?

    public init(path: String, maxPixelSize: Int) {
        self.path = path
        self.maxPixelSize = maxPixelSize
    }

    public var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1).resizable()
            } else {
                Image(systemName: "photo")
            }
        }
        .task(id: path) {
            let (path, size) = (path, maxPixelSize)
            image = await Task.detached { Self.read(path, size) }.value
        }
    }

    nonisolated private static func read(_ path: String, _ size: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: size,
        ] as CFDictionary)
    }
}

/// The skills matching a `/name` being typed, above the message field. Six rows show at once.
public struct ChatSkillMatches: View {
    let matches: [AgentSkill]
    let selected: AgentSkill.ID
    let rowHeight: CGFloat
    let choose: (AgentSkill) -> Void

    public init(matches: [AgentSkill], selected: AgentSkill.ID, rowHeight: CGFloat, choose: @escaping (AgentSkill) -> Void) {
        self.matches = matches
        self.selected = selected
        self.rowHeight = rowHeight
        self.choose = choose
    }

    public var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(matches) { skill in
                        let highlighted = skill.id == selected
                        Button { choose(skill) } label: {
                            Label(skill.name, systemImage: "sparkles")
                                .padding(.horizontal, 6)
                                .frame(maxWidth: .infinity, minHeight: rowHeight, alignment: .leading)
                                .background(highlighted ? Color.accentColor.opacity(0.25) : .clear,
                                            in: RoundedRectangle(cornerRadius: 4))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(highlighted ? .isSelected : [])
                        .help(skill.description)
                        .id(skill.id)
                    }
                }
            }
            .onChange(of: selected) { _, id in proxy.scrollTo(id) }
        }
        .frame(height: min(CGFloat(matches.count), 6) * rowHeight)
    }
}

/// A skill attached to a chat or message.
public struct ChatSkillPill: View {
    let name: String
    var description: String? = nil
    /// Set when only another provider's CLI can load this skill: dimmed and not sent.
    var unavailableOwner: ChatProvider? = nil
    var remove: (() -> Void)? = nil

    public init(name: String, description: String? = nil, unavailableOwner: ChatProvider? = nil, remove: (() -> Void)? = nil) {
        self.name = name
        self.description = description
        self.unavailableOwner = unavailableOwner
        self.remove = remove
    }

    public var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 4) {
                Image(systemName: "sparkles")
                Text(name).lineLimit(1)
            }
            .padding(.leading, 8)
            .padding(.trailing, remove == nil ? 8 : 4)
            .padding(.vertical, 3)
            .help(unavailableOwner.map { "Only available in \($0.displayName); not sent with this model" }
                ?? (description?.isEmpty == false ? description! : "Skill: \(name)"))
            .opacity(unavailableOwner == nil ? 1 : 0.45)
            .strikethrough(unavailableOwner != nil)
            if let remove {
                Button(action: remove) {
                    Image(systemName: "xmark.circle.fill")
                        .padding(.trailing, 8)
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.paneSecondary)
                .accessibilityLabel("Remove skill \(name)")
                .help("Remove skill from this chat")
            }
        }
        .font(.callout)
        .background(Capsule().fill(Color.accentColor.opacity(0.12)))
    }
}

/// The line above a reply's code block or table: what it is, and Copy.
public struct ChatBlockHeader: View {
    let title: String
    let copyHelp: String
    let copy: () -> Void

    public init(_ title: String, copyHelp: String, copy: @escaping () -> Void) {
        self.title = title
        self.copyHelp = copyHelp
        self.copy = copy
    }

    public var body: some View {
        HStack {
            Text(title).font(.caption).foregroundStyle(.paneSecondary)
            Spacer()
            Button(action: copy) { Label("Copy", systemImage: "doc.on.doc") }
                .buttonStyle(.borderless)
                .font(.caption)
                .help(copyHelp)
                .accessibilityLabel(copyHelp)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }
}

/// A round glass button floating over the end of the transcript. A dot marks new messages
/// (accent) or a request waiting for you (orange); the tooltip says which.
public struct ChatJumpToLatestButton: View {
    let isWaiting: Bool
    let hasNew: Bool
    let action: () -> Void

    public init(isWaiting: Bool, hasNew: Bool, action: @escaping () -> Void) {
        self.isWaiting = isWaiting
        self.hasNew = hasNew
        self.action = action
    }

    public var body: some View {
        let title = isWaiting ? "Jump to Latest – Waiting for You" : hasNew ? "Jump to Latest – New Messages" : "Jump to Latest"
        Button(action: action) {
            Image(systemName: "arrow.down")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 20, height: 20)
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .overlay(alignment: .topTrailing) {
            if isWaiting || hasNew {
                Circle()
                    .fill(isWaiting ? Color.orange : Color.accentColor)
                    .frame(width: 8, height: 8)
                    .offset(x: 1, y: -1)
                    .allowsHitTesting(false)
            }
        }
        .help(title)
        .accessibilityLabel(title)
        .padding(.bottom, 12)
    }
}
