#if os(iOS)
import EditorCore
import PreHostUI
import PreWorkspaceUI
import SwiftUI

struct IPadChat: View {
    @EnvironmentObject private var model: IPadModel
    let id: String
    @State private var expanded: Set<UUID> = []
    @State private var choosingProfile = false

    var body: some View {
        if let session = model.chats.session(id) {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            if session.messages.isEmpty {
                                Text(session.provider.displayName).font(.headline)
                                Text(session.permission.summary(on: session.provider, codexSandbox: .workspaceWrite))
                                    .foregroundStyle(.secondary)
                            }
                            chatTranscript(session, expanded: $expanded) { IPadChatText(content: .plain($0)) } reply: {
                                IPadChatReply(text: $0)
                            } images: { _ in EmptyView() } attachments: { message in
                                ForEach(message.attachments) { Label($0.title, systemImage: "paperclip").font(.caption) }
                            } after: { item in
                                ForEach(session.reviews.filter { review in item.messageIDs.contains { $0 == review.afterMessageID } }) {
                                    IPadRunReviewCard(review: $0, session: session)
                                }
                            }
                            if session.isRunning { status }
                            if session.run.lastFailure?.kind == .missingLogin, !session.isRunning, let host = model.chatHost(session) {
                                HStack {
                                    Label("\(session.provider.displayName) can’t sign in on \(host.name)",
                                          systemImage: "person.crop.circle.badge.exclamationmark")
                                    Spacer()
                                    Button("Open Terminal") { model.newHostTerminal(on: host) }
                                }.font(.callout)
                            }
                            chatPrompts(session, approve: { model.answer(id, $0, $1) }) { request, response in
                                guard model.remoteChats[id]?.run.connection != nil,
                                      model.chatControls[id]?.answerUserInput(request.id, response) == true else { return }
                                model.chats.update(id) { $0.apply(.userInputResolved(id: request.id)) }
                                model.saveChats()
                            }
                            .disabled(model.remoteChats[id]?.run.connection == nil)
                            chatQueue(session, sendNow: { model.advanceChat(id, force: true) }, cancel: { model.stopChat(id) })
                            Color.clear.frame(height: 1).id("bottom")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                    }
                    .onChange(of: session.messages.last?.text.count, initial: true) { proxy.scrollTo("bottom", anchor: .bottom) }
                    .onChange(of: session.run.pendingApprovals.count + session.run.pendingUserInputs.count + session.queue.count + session.reviews.count) {
                        proxy.scrollTo("bottom", anchor: .bottom)
                    }
                }
                Divider()
                if let host = model.chatHost(session) {
                    composer(session, host)
                } else if session.place == nil {
                    Text("Tasks, terminals and chats need a host. Choose one for this project.").padding()
                    Menu("Choose Host") { IPadRunLocationMenu(isHeaded: false) }.padding(.bottom)
                } else {
                    Text("This chat stays on \(session.place?.host.displayName ?? "its original host"). Start a new chat to use another host.").padding()
                }
            }
            .onAppear { model.chats.markRead([id]) }
        }
    }

    @ViewBuilder private var status: some View {
        switch model.remoteChats[id]?.run.state {
        case .waiting(let problem), .stopped(let problem):
            Text(problem)
            Button("Retry") { model.remoteChats[id]?.run.retry() }
        case .attached: Text("Working…").foregroundStyle(.secondary)
        default: ProgressView("Connecting…")
        }
    }

    private func composer(_ session: ChatSession, _ host: ExecutionHostProfile) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(host.name, systemImage: "server.rack")
                Spacer()
                profileMenu(host)
            }.font(.callout)
            if !session.pinnedContext.isEmpty {
                ScrollView(.horizontal) {
                    HStack {
                        ForEach(session.pinnedContext) { pin in
                            Button(pin.attachment.title, systemImage: "xmark.circle") {
                                update { $0.pinnedContext.removeAll { $0.id == pin.id } }
                            }
                        }
                    }
                }
            }
            ChatComposerLayout(geometry: ChatComposerGeometry(rowHeight: 38)) {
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
                        if !model.buffers.keys.contains(where: { model.relativePath(for: $0) != nil }) { Text("Open a project file to pin it here.") }
                    }
                } label: { Image(systemName: "paperclip") }
                .accessibilityLabel("Pin Context")
                IPadChatField(text: Binding(get: { model.chatText[id] ?? "" }, set: { model.chatText[id] = $0 })) {
                    model.sendChat(id)
                }
                .overlay(alignment: .topLeading) {
                    if (model.chatText[id] ?? "").isEmpty {
                        Text(session.isRunning ? "Queue a follow-up" : "Message")
                            .foregroundStyle(.tertiary).allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                options(session)
                HStack {
                    if session.isRunning { Button("Stop", systemImage: "stop.fill") { model.stopChat(id) } }
                    Button("Send", systemImage: "arrow.up.circle.fill") { model.sendChat(id) }
                        .disabled((model.chatText[id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }.labelStyle(.iconOnly).font(.title2)
            }
        }.padding(12)
    }

    private func options(_ session: ChatSession) -> some View {
        Menu {
            Menu("Agent") {
                ForEach(ChatProvider.allCases.filter { $0.agentProvider != nil }, id: \.self) { provider in
                    Button(provider.displayName) { update { _ = $0.select(provider: provider) } }
                }
            }.disabled(!session.canChangeProvider)
            Menu("Model") {
                Button("Default") { update { $0.model = nil } }
                ForEach(session.provider.descriptor.builtInModels.filter { !$0.isDefault }) { option in
                    Button(option.displayName) { update { $0.model = option.value } }
                }
            }
            Section("Mode") {
                ForEach(AgentPermissionLevel.allCases) { mode in
                    Button(mode.displayName, systemImage: mode.symbolName) {
                        update { $0.permission = mode; $0.sessionGrants.removeAll() }
                    }
                }
            }
        } label: {
            Text("\(session.model ?? session.provider.shortName) · \(session.permission.displayName)").lineLimit(1)
        }
    }

    private func update(_ change: (inout ChatSession) -> Void) {
        model.chats.update(id, change)
        model.saveChats()
    }

    private func profileMenu(_ host: ExecutionHostProfile) -> some View {
        let name = model.chatBindings.profileName(for: model.workspace?.root, hostID: host.id)
        return Button(name ?? "Default Profile", systemImage: "person.crop.circle") {
            choosingProfile = true
        }
        .sheet(isPresented: $choosingProfile) {
            HostProfilePicker(host: host)
                .presentationDetents([.medium, .large])
        }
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
