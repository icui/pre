#if os(iOS)
import EditorCore
import PreHostUI
import PreWorkspaceUI
import QuickLook
import SwiftUI

struct IPadChat: View {
    @EnvironmentObject private var model: IPadModel
    @ObservedObject private var modelStore = AgentModelStore.shared
    @ObservedObject private var hostSkills = HostSkillStore.shared
    @Environment(CardWindow.self) private var window
    let id: String
    @StateObject private var navigator = ChatNavigator()
    @State private var choosingModel = false
    /// `-PreiPadContextPicker YES` (simulator checks only, see docs/TEMPORARY.md) starts with it open.
    @State private var choosingContext = UserDefaults.standard.bool(forKey: "PreiPadContextPicker")
    @State private var slashIndex = 0
    @State private var slashDismissed = false
    /// The transcript stays at its end as output arrives, until the person scrolls up.
    @State private var isFollowing = true
    @State private var isScrolling = false
    /// Messages there were when the person scrolled up.
    @State private var seenCount = 0
    /// A sent image being looked at.
    @State private var shownImage: URL?

    private static let rowHeight: CGFloat = 34

    var body: some View {
        if let session = model.chats.session(id) {
            let host = model.chatHost(session)
            VStack(spacing: 0) {
                FindPane(navigator, title: "Find in Chat") { transcript(session, host: host) }
                    .onAppear { navigator.messages = { [weak model = model, id] in model?.chats.session(id)?.messages ?? [] } }
                Divider()
                if let host {
                    composer(session, host)
                } else if session.place == nil {
                    VStack(spacing: 8) {
                        Text("Tasks, terminals and chats need a host. Choose one for this project.")
                            .foregroundStyle(.paneSecondary)
                        Menu("Choose Host") { IPadRunLocationMenu() }
                            .buttonStyle(.bordered)
                    }
                    .padding(16)
                } else {
                    Text("This chat stays on \(session.place?.host.displayName ?? "its original host"). Start a new chat to use another host.")
                        .foregroundStyle(.paneSecondary)
                        .padding(16)
                }
            }
            .onChange(of: window.isHidden, initial: true) { if !window.isHidden { model.chats.markRead([id]) } }
            .quickLookPreview($shownImage)
        }
    }

    private func transcript(_ session: ChatSession, host: ExecutionHostProfile?) -> some View {
        ScrollViewReader { proxy in
            following(session, proxy, searchable(session, ScrollView {
                transcriptContent(session, host: host)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
            }))
            .overlay(alignment: .bottom) {
                if !isFollowing {
                    ChatJumpToLatestButton(isWaiting: !session.run.pendingApprovals.isEmpty || !session.run.pendingUserInputs.isEmpty,
                                           hasNew: conversationCount(session) > seenCount) {
                        isFollowing = true
                        withAnimation(.snappy) { proxy.scrollTo("bottom", anchor: .bottom) }
                    }
                }
            }
            .environment(\.chatFindHighlight, navigator.highlight)
            .onChange(of: navigator.findScrollRequest) { scrollToMatch(session, proxy) }
            .environment(\.openURL, OpenURLAction { model.openChatLink($0, in: id) ? .handled : .systemAction })
        }
    }

    private func scrollToMatch(_ session: ChatSession, _ proxy: ScrollViewProxy) {
        guard let target = navigator.activeMatchMessage else { return }
        if isFollowing { seenCount = conversationCount(session) }
        isFollowing = false
        // A match inside collapsed tool calls opens the group first.
        if let item = ChatTranscript.items(session.messages).first(where: { $0.messageIDs.contains(target) }), case .activity = item {
            navigator.expandedGroups.insert(item.id)
        }
        // Lines up the match's place in its message with the same place in the view, so it's on
        // screen even in a reply taller than the pane.
        let anchor = UnitPoint(x: 0, y: navigator.activeMatchFraction)
        DispatchQueue.main.async {
            proxy.scrollTo(target, anchor: anchor)
            DispatchQueue.main.async { proxy.scrollTo(target, anchor: anchor) }
        }
    }

    private func searchable(_ session: ChatSession, _ transcript: some View) -> some View {
        transcript
            .onChange(of: session.messages.last?.text.count) { refreshFind() }
            .onChange(of: session.messages.count) { refreshFind() }
            // Typing in Find looks from the first message in view.
            .onScrollTargetVisibilityChange(idType: UUID.self, threshold: 0.01) { visible in
                let shown = Set(visible)
                navigator.topItemID = session.messages.first { shown.contains($0.id) }?.id
            }
    }

    /// Keeps the matches current while a reply streams, without moving the view.
    private func refreshFind() {
        if navigator.findState.isPresented { navigator.updateFindMatches(jumpToNearest: false) }
    }

    private func transcriptContent(_ session: ChatSession, host: ExecutionHostProfile?) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if session.messages.isEmpty {
                emptyState(session, host: host)
            }
            chatTranscript(session, expanded: $navigator.expandedGroups) { IPadChatText(content: .plain($0)) } reply: {
                IPadChatReply(text: $0)
            } images: { message in
                messageImages(message)
            } attachments: { message in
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
                    Button("Open Terminal") { model.newHostTerminal(on: host, branch: session.place?.branch) }
                }
                .font(.callout)
                .padding(10)
                .paneCardSurface(cornerRadius: 8)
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
        .scrollTargetLayout()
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
    private func messageImages(_ message: ChatMessage) -> some View {
        let images = message.attachments.filter { $0.kind == .image }
        if !images.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(images) { image in
                        if let path = image.path {
                            Button { shownImage = URL(fileURLWithPath: path) } label: {
                                ChatImageThumbnail(path: path, maxPixelSize: 480)
                                    .aspectRatio(contentMode: .fit)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                    .frame(maxWidth: 240, maxHeight: 160)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(image.title)
                            .contextMenu {
                                Button("Use Again", systemImage: "pin") { model.pin(image, to: id) }
                            }
                        }
                    }
                }
            }
            .defaultScrollAnchor(.trailing)
        }
    }

    @ViewBuilder
    private func messageAttachments(_ message: ChatMessage) -> some View {
        let attachments = message.attachments.filter { $0.kind != .image }
        if !message.skills.isEmpty || !attachments.isEmpty || message.helpTopic != nil {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(message.skills, id: \.self) { ChatSkillPill(name: $0) }
                    ForEach(attachments) { attachment in
                        ChatCompactAttachmentPill(attachment: attachment)
                            .contextMenu {
                                Button("Use Again", systemImage: "pin") { model.pin(attachment, to: id) }
                                attachmentOrigin(attachment)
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
                hostName: model.chatPlaceTitle(session)
            )
            if let hostName = host?.name ?? session.place?.host.displayName {
                Text(ChatPlace.explanation(host: hostName, branch: model.chatBranch(session)))
                    .foregroundStyle(.paneSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let target = model.hostChatTarget(session) {
                HostToolNotice(session: session, target: target, recheck: { await model.recheckHostTool(for: session) },
                               showHosts: { model.showHosts() })
            }
        }
    }

    @ViewBuilder
    private func status(hostName: String, session: ChatSession) -> some View {
        switch model.remoteChats[id]?.run.state {
        case nil where model.remoteChats[id] == nil:
            if let sync = model.hostBranches, let hostID = session.place?.host.hostID {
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
            .paneCardSurface(cornerRadius: 8)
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
        let images = model.chatImages[id] ?? []
        let suggestions = model.chatSuggestions(for: id, unsent: images, pinned: session.pinnedContext)
        let isPasting = model.pastingImages[id] != nil
        let isChoosingSkill = text.slashLine.hasPrefix("/")
        let refreshKey = "\(choosingModel)|\(host.id.uuidString)|\(profileName ?? "")|\(session.provider.rawValue)"
        return VStack(alignment: .leading, spacing: 8) {
            if !session.pinnedContext.isEmpty || !session.pinnedSkills.isEmpty || !images.isEmpty || isPasting || !suggestions.isEmpty {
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
                            ChatCompactAttachmentPill(attachment: pin.attachment, isPinned: true, onRemove: {
                                model.removeAttachment(pin.attachment, from: id)
                            })
                            .contextMenu { attachmentOrigin(pin.attachment) }
                        }
                        ForEach(images) { image in
                            ChatCompactAttachmentPill(attachment: image, onRemove: {
                                model.removeAttachment(image, from: id)
                            })
                            .contextMenu {
                                Button("Pin to This Chat", systemImage: "pin") { model.pin(image, to: id) }
                            }
                        }
                        if isPasting { ProgressView().controlSize(.small).accessibilityLabel("Adding image") }
                        ForEach(suggestions) { suggestion in
                            ChatCompactAttachmentPill(attachment: suggestion.label, onInclude: {
                                Task { model.pin(await suggestion.capture(), to: id, source: suggestion.id) }
                            })
                        }
                    }
                }
            }
            if let selected {
                ChatSkillMatches(matches: matches, selected: selected.id, rowHeight: 36, choose: chooseSlashSkill)
            }
            ChatComposerLayout(geometry: ChatComposerGeometry(rowHeight: Self.rowHeight)) {
                addContextButton(unsent: images)
                IPadChatField(text: Binding(
                    get: { model.chatText[id] ?? "" },
                    set: {
                        model.chatText[id] = $0
                        if !$0.isEmpty, let pane = model.area.layout.pane(containing: id) {
                            model.commitProvisional(pane)
                        }
                    }
                ), hostName: model.chatPlaceTitle(session) ?? host.name,
                              matchKey: matches.isEmpty ? nil : { handleMatchKey($0, matches) },
                              pasteImages: { model.pasteImages($0, into: id) }) {
                    model.sendChat(id)
                }
                .overlay(alignment: .topLeading) {
                    if (model.chatText[id] ?? "").isEmpty {
                        Text(ChatComposerPrompt.text(isRunning: session.isRunning, willSteer: model.willSteerChat(session)))
                            .lineLimit(1)
                            .foregroundStyle(.paneTertiary).allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                composerPickers(session, profileName: profileName)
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

    /// Where a snapshot was taken, which the agent is told too.
    @ViewBuilder
    private func attachmentOrigin(_ attachment: ChatAttachment) -> some View {
        if let origin = attachment.origin { Section(origin) { Text(attachment.path ?? attachment.title) } }
    }

    private func addContextButton(unsent: [ChatAttachment]) -> some View {
        Button { choosingContext = true } label: {
            Image(systemName: "plus.circle")
                .font(.title3)
        }
        .foregroundStyle(.secondary)
        .accessibilityLabel("Add Context or Skill")
        .popover(isPresented: $choosingContext, arrowEdge: .bottom) {
            ChatContextPicker(window: model, chatID: id, draft: model.chatText[id] ?? "", unsent: unsent, pick: { attachment in
                choosingContext = false
                model.pin(attachment, to: id)
            }, pickSkill: { skill in
                choosingContext = false
                update { $0.pinSkill(skill.name) }
            })
        }
    }

    private func composerPickers(_ session: ChatSession, profileName: String?) -> some View {
        let resolved = model.chatModel(session)
        let scope = model.chatModelScope(session)
        return HStack(alignment: .center, spacing: 8) {
            ChatModelButton(session: session, model: resolved.option, effort: resolved.effort) {
                choosingModel.toggle()
            }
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
                    },
                    codexSandbox: model.settings.codexSandbox,
                    onSelectPermission: { level in
                        update {
                            $0.permission = level
                            $0.sessionGrants.removeAll()
                        }
                    },
                    onOpenSettings: {
                        choosingModel = false
                        model.showAgentSetting(SettingKey<String>.agentPermissionLevel.rawValue)
                    }
                )
            }
            if session.provider.agentProvider != nil, let profileName {
                ChatProfileLabel(name: profileName) { model.showSettings(.profiles) }
            }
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
                .keyboardShortcut(window.isHidden || model.isRecordingShortcut ? nil : KeyboardShortcut(".", modifiers: .command))
                .accessibilityLabel("Stop")
            }
            Button {
                model.sendChat(id)
            } label: {
                Image(systemName: "arrow.up.circle.fill").font(.title2)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tint)
            .disabled(!model.canSendChat(session))
            .accessibilityLabel(session.isRunning ? (model.willSteerChat(session) ? "Add to the reply" : "Queue follow-up") : "Send")
        }
    }

    private func update(_ change: (inout ChatSession) -> Void) {
        model.chats.update(id, change)
        model.saveChats()
    }
}

/// What sending a message is doing: sending commits, then starting the reply.
private struct HostSendingLabel: View {
    @ObservedObject var sync: HostBranchSync
    let hostID: UUID
    let hostName: String

    var body: some View { ChatWorkingLabel(text: sync.activity[hostID] ?? "Sending to \(hostName)…") }
}
#endif
