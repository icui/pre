#if os(iOS)
import EditorCore
import PreHostUI
import PreWorkspaceUI
import SwiftUI

struct IPadChat: View {
    @EnvironmentObject private var model: IPadModel
    @ObservedObject private var modelStore = AgentModelStore.shared
    let id: String
    @State private var expanded: Set<UUID> = []
    @State private var choosingModel = false
    @State private var choosingProfile = false

    private static let rowHeight: CGFloat = 34

    var body: some View {
        if let session = model.chats.session(id) {
            let host = model.chatHost(session)
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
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
                            chatQueue(session, sendNow: { model.advanceChat(id, force: true) }, cancel: { model.stopChat(id) })
                            if model.loadingHostChanges.contains(id) {
                                ChatWorkingLabel(text: "Loading changed files…")
                            }
                            Color.clear.frame(height: 1).id("bottom")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                    }
                    .onChange(of: session.messages.last?.text.count, initial: true) { proxy.scrollTo("bottom", anchor: .bottom) }
                    .onChange(of: session.run.pendingApprovals.count + session.run.pendingUserInputs.count + session.queue.count + session.reviews.count) {
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                }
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

    @ViewBuilder
    private func messageAttachments(_ message: ChatMessage) -> some View {
        if !message.attachments.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(message.attachments) {
                        ChatCompactAttachmentPill(attachment: $0)
                    }
                }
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
    }

    private func emptyState(_ session: ChatSession, host: ExecutionHostProfile?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ChatEmptyStateHeader(
                provider: session.provider,
                permission: session.permission,
                interactiveApprovals: true,
                codexSandbox: .workspaceWrite,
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
            ChatWorkingLabel(text: "Sending to \(hostName)…")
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
        let refreshKey = "\(choosingModel)|\(host.id.uuidString)|\(profileName ?? "")|\(session.provider.rawValue)"
        return VStack(alignment: .leading, spacing: 8) {
            if !session.pinnedContext.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(session.pinnedContext) { pin in
                            ChatCompactAttachmentPill(attachment: pin.attachment) {
                                update { $0.pinnedContext.removeAll { $0.id == pin.id } }
                            }
                        }
                    }
                }
            }
            ChatComposerLayout(geometry: ChatComposerGeometry(rowHeight: Self.rowHeight)) {
                addContextButton
                IPadChatField(text: Binding(get: { model.chatText[id] ?? "" }, set: { model.chatText[id] = $0 })) {
                    model.sendChat(id)
                }
                .overlay(alignment: .topLeading) {
                    if (model.chatText[id] ?? "").isEmpty {
                        Text(session.isRunning ? "Queue a follow-up" : "Message")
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
        .sheet(isPresented: $choosingProfile) {
            HostProfilePicker(host: host)
                .presentationDetents([.medium, .large])
        }
    }

    private var addContextButton: some View {
        Menu {
            Section("Pin an open file") {
                ForEach(model.buffers.keys.sorted(by: { $0.path < $1.path }), id: \.self) { url in
                    if let path = model.relativePath(for: url), let buffer = model.buffers[url] {
                        Button(path) {
                            let file = ChatAttachment(kind: .file, title: url.lastPathComponent,
                                text: ChatAttachment.bounded(buffer.text), path: path)
                            update {
                                $0.pinnedContext.removeAll { $0.attachment.path == path }
                                $0.pinnedContext.append(PinnedChatContext(attachment: file, source: nil))
                            }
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
        .accessibilityLabel("Add Context")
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
            Label(host.name, systemImage: "server.rack")
                .font(.caption)
                .foregroundStyle(.paneSecondary)
                .lineLimit(1)
                .fixedSize()
                .accessibilityLabel("Runs on \(host.name)")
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
                codexSandbox: .workspaceWrite,
                onSelect: { level in
                    update {
                        if $0.permission != level {
                            $0.permission = level
                            $0.sessionGrants.removeAll()
                        }
                    }
                }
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
            .accessibilityLabel(session.isRunning ? "Queue follow-up" : "Send")
        }
    }

    private func update(_ change: (inout ChatSession) -> Void) {
        model.chats.update(id, change)
        model.saveChats()
    }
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
                    profiles = try await connection.agentProfiles()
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
