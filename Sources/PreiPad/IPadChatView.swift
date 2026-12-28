#if os(iOS)
import EditorCore
import PreHostUI
import PreWorkspaceUI
import SwiftUI

struct IPadChat: View {
    @EnvironmentObject private var model: IPadModel
    @ObservedObject private var modelStore = AgentModelStore.shared
    @ObservedObject private var hostSkills = HostSkillStore.shared
    let id: String
    @State private var expanded: Set<UUID> = []
    @State private var choosingModel = false
    @State private var choosingProfile = false
    @State private var slashIndex = 0
    @State private var slashDismissed = false
    /// The transcript stays at its end as output arrives, until the person scrolls up.
    @State private var isFollowing = true
    @State private var isScrolling = false
    /// Messages there were when the person scrolled up.
    @State private var seenCount = 0

    private static let rowHeight: CGFloat = 34

    var body: some View {
        if let session = model.chats.session(id) {
            let host = model.chatHost(session)
            VStack(spacing: 0) {
                transcript(session, host: host)
                Divider()
                if let host {
                    composer(session, host)
                } else if session.place == nil {
                    VStack(spacing: 8) {
                        Text("Tasks, terminals and chats need a host. Choose one for this project.")
                            .foregroundStyle(.paneSecondary)
                        Menu("Choose Host") { IPadRunLocationMenu(isHeaded: false) }
                            .buttonStyle(.bordered)
                    }
                    .padding(16)
                } else {
                    Text("This chat stays on \(session.place?.host.displayName ?? "its original host"). Start a new chat to use another host.")
                        .foregroundStyle(.paneSecondary)
                        .padding(16)
                }
            }
            .onAppear { model.chats.markRead([id]) }
        }
    }

    private func transcript(_ session: ChatSession, host: ExecutionHostProfile?) -> some View {
        ScrollViewReader { proxy in
            following(session, proxy, ScrollView {
                transcriptContent(session, host: host)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            })
            .overlay(alignment: .bottom) {
                if !isFollowing {
                    ChatJumpToLatestButton(isWaiting: !session.run.pendingApprovals.isEmpty || !session.run.pendingUserInputs.isEmpty,
                                           hasNew: conversationCount(session) > seenCount) {
                        isFollowing = true
                        withAnimation(.snappy) { proxy.scrollTo("bottom", anchor: .bottom) }
                    }
                }
            }
            .environment(\.openURL, OpenURLAction { model.openChatLink($0, in: id) ? .handled : .systemAction })
        }
    }

    private func transcriptContent(_ session: ChatSession, host: ExecutionHostProfile?) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if session.messages.isEmpty {
                emptyState(session, host: host)
            }
            chatTranscript(session, expanded: $expanded) { IPadChatText(content: .plain($0)) } reply: {
                IPadChatReply(text: $0)
            } images: { _ in EmptyView() } attachments: { message in
                messageAttachments(message)
            } after: { item in
                itemReviews(item, in: session)
            }
            if session.isRunning { status(hostName: host?.name ?? session.place?.host.displayName ?? "the host", session: session) }
            if session.run.lastFailure?.kind == .missingLogin, !session.isRunning, let host {
                HStack(spacing: 8) {
                    Label("\(session.provider.displayName) can’t sign in on \(host.name)",
                          systemImage: "person.crop.circle.badge.exclamationmark")
                    Spacer()
                    Button("Open Terminal") { model.newHostTerminal(on: host) }
                }
                .font(.callout)
                .padding(10)
                .chatCardSurface()
            }
            chatPrompts(session, approve: { model.answer(id, $0, $1) }) { request, response in
                guard model.remoteChats[id]?.run.connection != nil,
                      model.chatControls[id]?.answerUserInput(request.id, response) == true else { return }
                model.chats.update(id) { $0.apply(.userInputResolved(id: request.id)) }
                model.saveChats()
            }
            .disabled(model.remoteChats[id]?.run.connection == nil)
            // Proposals that came before the chat's first message.
            planProposals { proposal in !session.messages.contains { $0.id == proposal.afterMessageID } }
            chatQueue(session, sendNow: { model.advanceChat(id, force: true) }, cancel: { model.stopChat(id) })
            if model.loadingHostChanges.contains(id) {
                ChatWorkingLabel(text: "Loading changed files…")
            }
            if let step = model.plan.stepToMarkDone(in: session) {
                PlanStepDoneButton(plan: model.plan, step: step, session: session,
                                   askAgent: host == nil ? nil : { model.askAgentToProposeStepDone(id) })
            }
            Color.clear.frame(height: 1).id("bottom")
        }
    }

    /// Keeps the end in view as output arrives, unless the person has scrolled up.
    private func following(_ session: ChatSession, _ proxy: ScrollViewProxy, _ transcript: some View) -> some View {
        let updates = session.run.pendingApprovals.count + session.run.pendingUserInputs.count + session.reviews.count
            + model.plan.pendingProposals(chatID: id).count
        return transcript
            .onChange(of: session.messages.last?.text.count, initial: true) { followOutput(proxy) }
            .onChange(of: session.messages.count) {
                // Sending or steering returns to the end.
                if session.messages.last?.role == .user {
                    isFollowing = true
                    proxy.scrollTo("bottom", anchor: .bottom)
                } else {
                    followOutput(proxy)
                }
            }
            .onChange(of: session.queue.count) { old, new in
                if new > old {
                    isFollowing = true
                    proxy.scrollTo("bottom", anchor: .bottom)
                } else {
                    followOutput(proxy)
                }
            }
            .onChange(of: updates) {
                followOutput(proxy)
            }
            .onScrollGeometryChange(for: ScrollMetrics.self) { geometry in
                ScrollMetrics(offset: geometry.contentOffset.y, toBottom: geometry.contentSize.height - geometry.visibleRect.maxY)
            } action: { old, new in
                // As on the Mac: growing content leaves the offset alone, so only the person moves it back.
                let movedUp = new.offset < old.offset - 1 && new.toBottom > 1
                if movedUp, isScrolling {
                    if isFollowing { seenCount = conversationCount(session) }
                    isFollowing = false
                } else if new.toBottom < 24 {
                    isFollowing = true
                }
            }
            .onScrollPhaseChange { _, phase in
                isScrolling = phase == .interacting || phase == .decelerating || phase == .tracking
            }
    }

    private struct ScrollMetrics: Equatable {
        var offset: CGFloat
        var toBottom: CGFloat
    }

    private func conversationCount(_ session: ChatSession) -> Int { session.messages.count { $0.role.isConversation } }

    private func followOutput(_ proxy: ScrollViewProxy) {
        // A programmatic scroll mid-gesture would cut the gesture off.
        if isFollowing, !isScrolling { proxy.scrollTo("bottom", anchor: .bottom) }
    }

    @ViewBuilder
    private func messageAttachments(_ message: ChatMessage) -> some View {
        if !message.skills.isEmpty || !message.attachments.isEmpty || message.helpTopic != nil {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(message.skills, id: \.self) { ChatSkillPill(name: $0) }
                    ForEach(message.attachments) { attachment in
                        ChatCompactAttachmentPill(attachment: attachment)
                            .contextMenu {
                                Button("Use Again", systemImage: "pin") { model.pin(attachment, to: id) }
                            }
                    }
                    if let topic = message.helpTopic {
                        ChatCompactAttachmentPill(attachment: ChatAttachment(kind: .helpTopic, title: "Help: " + topic, text: ""))
                    }
                }
                .foregroundStyle(.paneSecondary)
            }
            .defaultScrollAnchor(.trailing)
        }
    }

    @ViewBuilder
    private func itemReviews(_ item: ChatTranscriptItem, in session: ChatSession) -> some View {
        let matching = session.reviews.filter { review in
            item.messageIDs.contains { $0 == review.afterMessageID }
        }
        ForEach(matching) { review in
            IPadRunReviewCard(review: review, session: session)
        }
        planProposals { proposal in item.messageIDs.contains { $0 == proposal.afterMessageID } }
    }

    private func planProposals(_ isShown: @escaping (PlanProposal) -> Bool) -> some View {
        ForEach(model.plan.proposals.filter { $0.chatID == id && isShown($0) }) { PlanProposalCard(plan: model.plan, proposal: $0) }
    }

    private func emptyState(_ session: ChatSession, host: ExecutionHostProfile?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ChatEmptyStateHeader(
                provider: session.provider,
                permission: session.permission,
                interactiveApprovals: model.settings.bool(for: .agentClaudeInteractiveApprovals),
                codexSandbox: model.settings.codexSandbox,
                hostName: host?.name ?? session.place?.host.displayName
            )
            if let hostName = host?.name ?? session.place?.host.displayName {
                Text("It uses the CLI and account set up on \(hostName). Your saved files are sent before each message.")
                    .foregroundStyle(.paneSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private func status(hostName: String, session: ChatSession) -> some View {
        switch model.remoteChats[id]?.run.state {
        case nil where model.remoteChats[id] == nil:
            if let sync = model.hostSync, let hostID = session.place?.host.hostID {
                HostSendingLabel(sync: sync, hostID: hostID, hostName: hostName)
            } else {
                ChatWorkingLabel(text: "Sending to \(hostName)…")
            }
        case .connecting, .waiting:
            ChatWorkingLabel(text: "Reconnecting to \(hostName)… The reply goes on there.")
        case .stopped(let problem):
            HStack(spacing: 8) {
                Label("Can’t follow the reply on \(hostName). \(problem)", systemImage: "exclamationmark.triangle")
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Retry") { model.remoteChats[id]?.run.retry() }
            }
            .font(.callout)
            .padding(10)
            .chatCardSurface()
        default:
            if session.streamingMessageID == nil {
                ChatWorkingLabel(text: "Working…")
            }
        }
    }

    private func composer(_ session: ChatSession, _ host: ExecutionHostProfile) -> some View {
        let profileName = model.chatProfileName(for: host)
        let text = model.chatText[id] ?? ""
        let skills = model.chatSkills(session)
        let matches = slashDismissed ? [] : session.slashMatches(in: text, catalog: skills)
        let selected = matches.isEmpty ? nil : matches[min(slashIndex, matches.count - 1)]
        let isChoosingSkill = text.slashLine.hasPrefix("/")
        let refreshKey = "\(choosingModel)|\(host.id.uuidString)|\(profileName ?? "")|\(session.provider.rawValue)"
        return VStack(alignment: .leading, spacing: 8) {
            if !session.pinnedContext.isEmpty || !session.pinnedSkills.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(session.pinnedSkills, id: \.self) { name in
                            let skill = skills.skill(named: name, for: session.provider)
                            ChatSkillPill(name: name, description: skill?.description,
                                          unavailableOwner: skill.flatMap { $0.isAvailable(for: session.provider) ? nil : $0.provider }) {
                                update { $0.unpinSkill(name) }
                            }
                        }
                        ForEach(session.pinnedContext) { pin in
                            ChatCompactAttachmentPill(attachment: pin.attachment, isPinned: true) {
                                update { $0.pinnedContext.removeAll { $0.id == pin.id } }
                            }
                        }
                    }
                }
            }
            if let selected {
                ChatSkillMatches(matches: matches, selected: selected.id, rowHeight: 36, choose: chooseSlashSkill)
            }
            ChatComposerLayout(geometry: ChatComposerGeometry(rowHeight: Self.rowHeight)) {
                addContextButton(session.attachableSkills(skills))
                IPadChatField(text: Binding(get: { model.chatText[id] ?? "" }, set: { model.chatText[id] = $0 }), hostName: host.name,
                              matchKey: matches.isEmpty ? nil : { handleMatchKey($0, matches) }) {
                    model.sendChat(id)
                }
                .overlay(alignment: .topLeading) {
                    if (model.chatText[id] ?? "").isEmpty {
                        Text(ChatComposerPrompt.text(isRunning: session.isRunning, willSteer: model.willSteerChat(session), hostName: host.name))
                            .lineLimit(1)
                            .foregroundStyle(.paneTertiary).allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                composerPickers(session, host: host, profileName: profileName)
                composerSendActions(session)
            }
        }
        .padding(12)
        .task(id: refreshKey) {
            model.refreshHostModels(for: session, allProviders: choosingModel && session.canChangeProvider)
        }
        .task(id: model.hostSkillsKey(session, isChoosing: isChoosingSkill)) {
            model.refreshHostSkills(for: session, isChoosing: isChoosingSkill)
        }
        .onChange(of: text) { old, new in
            slashIndex = 0
            if !new.slashLine.hasPrefix("/") || new.filter(\.isNewline) != old.filter(\.isNewline) { slashDismissed = false }
        }
        .sheet(isPresented: $choosingProfile) {
            HostProfilePicker(host: host)
                .presentationDetents([.medium, .large])
        }
    }

    private func chooseSlashSkill(_ skill: AgentSkill) {
        let text = model.chatText[id] ?? ""
        model.chatText[id] = String(text.dropLast(text.slashLine.count))
        update { $0.pinSkill(skill.name) }
    }

    /// A key pressed while skills match the `/name` being typed. False types it as usual.
    private func handleMatchKey(_ key: IPadChatField.MatchKey, _ matches: [AgentSkill]) -> Bool {
        let index = min(slashIndex, matches.count - 1)
        switch key {
        case .up: slashIndex = max(index - 1, 0)
        case .down: slashIndex = min(index + 1, matches.count - 1)
        case .choose: chooseSlashSkill(matches[index])
        case .dismiss: slashDismissed = true
        case .space:
            // A full name followed by Space attaches that skill.
            let name = (model.chatText[id] ?? "").slashLine.dropFirst().lowercased()
            guard let exact = matches.first(where: { $0.key == name }) else { return false }
            chooseSlashSkill(exact)
        }
        return true
    }

    private func addContextButton(_ skills: [AgentSkill]) -> some View {
        Menu {
            if !skills.isEmpty {
                Menu("Attach Skill", systemImage: "sparkles") {
                    ForEach(skills) { skill in
                        Button(skill.name) { update { $0.pinSkill(skill.name) } }
                    }
                }
            }
            Section("Pin an open file") {
                ForEach(model.buffers.keys.sorted(by: { $0.path < $1.path }), id: \.self) { url in
                    if let path = model.relativePath(for: url), let buffer = model.buffers[url] {
                        Button(path) {
                            let file = ChatAttachment(kind: .file, title: url.lastPathComponent,
                                text: ChatAttachment.bounded(buffer.text), path: path)
                            model.pin(file, to: id)
                        }
                    }
                }
                if !model.buffers.keys.contains(where: { model.relativePath(for: $0) != nil }) {
                    Text("Open a project file to pin it here.")
                }
            }
        } label: {
            Image(systemName: "plus.circle")
                .font(.title3)
        }
        .foregroundStyle(.secondary)
        .accessibilityLabel("Add Context or Skill")
    }

    private func composerPickers(_ session: ChatSession, host: ExecutionHostProfile, profileName: String?) -> some View {
        let resolved = model.chatModel(session)
        let scope = model.chatModelScope(session)
        return HStack(alignment: .center, spacing: 8) {
            Button {
                choosingModel.toggle()
            } label: {
                ZStack(alignment: .trailing) {
                    ForEach(ChatModelLabel.labels(resolved.option, session.provider), id: \.self) {
                        Text($0).lineLimit(1).hidden()
                    }
                    Text(ChatModelLabel.label(resolved.option, resolved.effort, session.provider))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(-1)
            .accessibilityLabel("Model: \(resolved.option.displayName), effort \(AgentModelOption.effortLabel(resolved.effort))")
            // On iOS this is the popover's own edge, so a bottom arrow opens it above the composer.
            .popover(isPresented: $choosingModel, arrowEdge: .bottom) {
                ChatModelPopover(
                    session: session,
                    scope: scope,
                    current: resolved.option,
                    effort: resolved.effort,
                    store: modelStore,
                    onSelectModel: { provider, chosen in
                        update { s in
                            _ = s.select(provider: provider)
                            s.model = provider.agentProvider == nil ? nil : chosen.value
                            if let effort = model.chatModel(s).effort, !chosen.effortLevels.contains(effort) {
                                s.effort = AgentModelOption.defaultValue
                            }
                        }
                    },
                    onSelectEffort: { level in
                        update { $0.effort = level ?? AgentModelOption.defaultValue }
                    }
                )
            }
            Button {
                choosingProfile = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "person.crop.circle")
                    if let profileName {
                        Text(profileName).lineLimit(1)
                    }
                }
                .font(.caption)
                .foregroundStyle(.paneSecondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(.quaternary, in: Capsule())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityLabel("Host Profile: \(profileName ?? "Default Profile")")
            ChatPermissionMenu(
                permission: session.permission,
                provider: session.provider,
                codexSandbox: model.settings.codexSandbox,
                onSelect: { level in
                    update {
                        if $0.permission != level {
                            $0.permission = level
                            $0.sessionGrants.removeAll()
                        }
                    }
                },
                onOpenSettings: { model.showAgentSetting(SettingKey<String>.agentPermissionLevel.rawValue) }
            )
        }
    }

    private func composerSendActions(_ session: ChatSession) -> some View {
        HStack(alignment: .center, spacing: 8) {
            if session.isRunning {
                Button {
                    model.stopChat(id)
                } label: {
                    Image(systemName: "stop.circle.fill").font(.title2)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(".", modifiers: .command)
                .accessibilityLabel("Stop")
            }
            Button {
                model.sendChat(id)
            } label: {
                Image(systemName: "arrow.up.circle.fill").font(.title2)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tint)
            .disabled((model.chatText[id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .accessibilityLabel(session.isRunning ? (model.willSteerChat(session) ? "Add to the reply" : "Queue follow-up") : "Send")
        }
    }

    private func update(_ change: (inout ChatSession) -> Void) {
        model.chats.update(id, change)
        model.saveChats()
    }
}

/// What sending a message is doing: syncing files, then starting the reply.
private struct HostSendingLabel: View {
    @ObservedObject var sync: HostSync
    let hostID: UUID
    let hostName: String

    var body: some View { ChatWorkingLabel(text: sync.activity[hostID] ?? "Sending to \(hostName)…") }
}

private struct HostProfilePicker: View {
    @EnvironmentObject private var model: IPadModel
    @EnvironmentObject private var hosts: HostsModel
    @Environment(\.dismiss) private var dismiss
    let host: ExecutionHostProfile
    @State private var profiles: [HostAgentProfile]?
    @State private var problem: String?
    @State private var attempt = 0

    var body: some View {
        NavigationStack {
            List {
                Section {
                    choice(nil)
                    if let profiles {
                        ForEach(profiles) { profile in choice(profile.name) }
                        if profiles.isEmpty { Text("No other profiles on this host.").foregroundStyle(.secondary) }
                    } else if problem == nil {
                        ProgressView("Loading profiles…")
                    }
                } header: {
                    Text(host.name)
                } footer: {
                    Text("This choice applies to chats in this project on this host. Changing accounts starts a new session with recent chat history on the next message.")
                }
                if let problem {
                    Text(problem)
                    if profiles == nil { Button("Retry") { attempt += 1 } }
                }
            }
            .navigationTitle("Host Profile")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cancel") { dismiss() } }
            .task(id: attempt) {
                guard let root = model.workspace?.root else { return }
                problem = nil
                do {
                    let workspace = try HostProjectIDs.identity(for: model.git?.root ?? root)
                    let connection = try await hosts.backend.open(host, workspace: workspace) { _ in }
                    defer { connection.close() }
                    let loaded = try await connection.agentProfiles()
                    profiles = loaded
                    model.chatProfiles[host.id] = loaded
                } catch { problem = error.localizedDescription }
            }
        }
    }

    private func choice(_ name: String?) -> some View {
        let selected = name == model.chatBindings.profileName(for: model.workspace?.root, hostID: host.id)
        return Button {
            guard let root = model.workspace?.root else { return }
            var bindings = model.chatBindings
            bindings.setProfileName(name, for: root, hostID: host.id)
            do {
                try bindings.save()
                model.chatBindings = bindings
                dismiss()
            } catch { problem = error.localizedDescription }
        } label: {
            HStack {
                Text(name ?? "Default Profile")
                Spacer()
                if selected { Image(systemName: "checkmark") }
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
#endif
