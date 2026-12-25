import PreCore
import PreHostClient
import SwiftUI

/// Settings › Hosts on Mac and iPad: on the Mac the Run on picker, and one section per host with its state,
/// identity, host key, Pre Server and connection controls. Each app adds its own way to add a
/// host (SSH aliases and key files on the Mac, this iPad's key on the iPad).
public struct HostsSections: View {
    @ObservedObject var model: HostsModel
    let explanation: String

    public init(model: HostsModel, explanation: String) {
        self.model = model
        self.explanation = explanation
    }

    public var body: some View {
        Section {
            // On iPad each project has its own choice (`RunLocationMenu`).
            if let local = model.localTarget {
                Picker("Run on", selection: Binding(get: { model.list.selected }, set: { model.select($0) })) {
                    Text(local).tag(UUID?.none)
                    ForEach(model.list.hosts) { host in
                        Text(host.name).tag(UUID?.some(host.id))
                    }
                }
                .accessibilityIdentifier("PreExecutionHostPicker")
            }
            Text(explanation)
                .font(.caption)
                .foregroundStyle(.secondary)
            if let error = model.saveError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        } header: {
            Text("Execution Host")
        }

        ForEach(model.list.hosts) { host in
            HostSection(model: model, session: model.session(host), isSelected: model.localTarget != nil && model.list.selected == host.id)
        }
    }
}

/// Where one host's new synced folders go. Applied when editing ends.
private struct SyncedFoldersField: View {
    @ObservedObject var model: HostsModel
    let host: ExecutionHostProfile
    private final class Draft: ObservableObject { @Published var text = "" }
    @StateObject private var draft = Draft()
    @FocusState private var isEditing: Bool

    private var isInvalid: Bool { !draft.text.trimmingCharacters(in: .whitespaces).isEmpty && ExecutionHostList.folder(draft.text) == nil }

    var body: some View {
        TextField("Synced folders", text: $draft.text, prompt: Text("Asked the first time you sync"))
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            #endif
            .focused($isEditing)
            .onSubmit(apply)
            .onChange(of: isEditing) { if !isEditing { apply() } }
            .onChange(of: model.syncedFolders(on: host.id), initial: true) { draft.text = model.syncedFolders(on: host.id) ?? "" }
            .onDisappear(perform: apply)
            .accessibilityIdentifier("PreSyncedFoldersField_\(host.name)")
        if isInvalid { Text("Start with ~/ or /, such as ~/synced.").font(.caption).foregroundStyle(.red) }
        Text("New projects each get a folder here, such as \(ExecutionHostList.folder(draft.text) ?? "~/synced")/app. To move one you already sync, choose Move Synced Folder… in its host menu.")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private func apply() {
        guard !isInvalid else { return }
        model.setSyncedFolders(ExecutionHostList.folder(draft.text), on: host.id)
    }
}

struct HostSection: View {
    @ObservedObject var model: HostsModel
    @ObservedObject var session: HostSession
    let isSelected: Bool
    private final class LocalState: ObservableObject {
        var keyLookup: Task<Void, Never>?
        /// The owner whose job counts the dialog shows; only that much work is stopped.
        @Published var stopping: OwnerStatus?
    }
    @StateObject private var local = LocalState()

    var body: some View {
        Section {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle().fill(statusColor).frame(width: 8, height: 8)
                Text(session.statusText)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityIdentifier("PreHostStatus_\(session.profile.name)")
                buttons
            }
            if let owner = session.stoppableOwner {
                Button("Stop Everything and Update…", role: .destructive) { local.stopping = owner }
                    .rowButtonStyle()
                    .accessibilityIdentifier("PreStopHostJobsButton")
                    .confirmationDialog("Stop everything Pre is running on \(session.profile.name)?",
                                        isPresented: Binding { local.stopping != nil } set: { if !$0 { local.stopping = nil } },
                                        titleVisibility: .visible, presenting: local.stopping) { owner in
                        Button("Stop Everything and Update", role: .destructive) { session.connect(stopping: owner) }
                        Button("Cancel", role: .cancel) {}
                    } message: { owner in
                        Text("Running tasks and terminals to stop: \(owner.activeRuns). Unread results to discard: \(owner.unfetchedResults). This includes work started from your other devices. Unsaved work in terminals is lost. Files on the host stay.")
                    }
            }
            if let reaches = session.reaches {
                LabeledContent("Reaches", value: reaches)
            } else {
                LabeledContent("Address", value: session.profile.address.summary)
            }
            if !session.fingerprints.isEmpty {
                LabeledContent("Host key") {
                    VStack(alignment: .trailing, spacing: 2) {
                        ForEach(session.fingerprints, id: \.self) { Text($0).font(.caption.monospaced()) }
                    }
                    .textSelection(.enabled)
                }
            }
            if let info = session.info {
                LabeledContent("Pre Server", value: "\(info.version) on \(session.artifact?.platform.description ?? "?") · pid \(info.pid)")
                LabeledContent("Release", value: info.release)
                LabeledContent("Can run", value: info.capabilities.isEmpty ? "Nothing yet" : info.capabilities.map(\.label).joined(separator: ", "))
            }
            SyncedFoldersField(model: model, host: session.profile)
            if session.changedKeyTrustedInPre {
                HStack {
                    Text("The old key was trusted in Pre. Forget it only if you know the host was reinstalled.")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Button("Forget Trusted Key") { Task { await session.forgetTrustedKey() } }
                        .accessibilityIdentifier("PreForgetHostKeyButton")
                }
            }
            if session.stoppedError.map(Self.isUnknownKey) == true || session.offered != nil || session.keyProblem != nil || session.fetchingKey {
                keyTrust
            }
        } header: {
            HStack {
                Text(session.profile.name)
                if isSelected { Text("· Run on").foregroundStyle(.secondary) }
                Spacer()
                Button("Remove", role: .destructive) { model.remove(session.profile.id) }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
            }
        }
    }

    @ViewBuilder private var buttons: some View {
        switch session.state {
        case .connecting, .waiting:
            button("Cancel") { session.cancel() }
            if case .waiting = session.state { button("Retry Now") { session.retry() } }
        case .connected:
            button("Disconnect") { session.disconnect() }
        case .needsRetry, .stopped:
            button("Retry") { session.retry() }
        case .idle, .cancelled:
            button("Connect") { session.connect() }
        }
    }

    private func button(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .rowButtonStyle()
            .accessibilityIdentifier("PreHost_\(session.profile.name)_\(title)")
    }

    @ViewBuilder private var keyTrust: some View {
        if let offered = session.offered {
            VStack(alignment: .leading, spacing: 6) {
                Text("The host offered this key. Trust it only if it matches the host's own key (\(session.backend.hostKeyHint)).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(offered.fingerprints, id: \.self) { Text($0).font(.callout.monospaced()).textSelection(.enabled) }
                HStack {
                    Button("Trust and Connect") { session.trustOffered() }
                        .accessibilityIdentifier("PreTrustHostKeyButton")
                    Button("Don't Trust") { session.dismissOffered() }
                }
                .rowButtonStyle()
            }
        } else {
            HStack {
                if let problem = session.keyProblem {
                    Text(problem).font(.caption).foregroundStyle(.red).textSelection(.enabled)
                }
                Spacer(minLength: 0)
                Button(session.fetchingKey ? "Getting Key…" : "Show Host Key…") {
                    local.keyLookup = Task { await session.fetchKey() }
                }
                .rowButtonStyle()
                .disabled(session.fetchingKey)
                .accessibilityIdentifier("PreShowHostKeyButton")
                .onDisappear { local.keyLookup?.cancel() }
            }
        }
    }

    private static func isUnknownKey(_ error: ServerConnectError) -> Bool {
        if case .unknownHostKey = error { return true }
        return false
    }

    private var statusColor: Color {
        switch session.state {
        case .connected: .green
        case .connecting, .waiting: .orange
        case .needsRetry: .yellow
        case .stopped: .red
        case .idle, .cancelled: .secondary
        }
    }
}

private extension RunKind {
    var label: String {
        switch self {
        case .task: "tasks"
        case .terminal: "terminals"
        case .agent: "agents"
        }
    }
}

extension View {
    /// Push buttons on the Mac. In an iPad form, a row with several default buttons fires all of
    /// them on a tap anywhere in the row; borderless buttons each take only their own taps.
    @ViewBuilder public func rowButtonStyle() -> some View {
        #if os(iOS)
        buttonStyle(.borderless)
        #else
        self
        #endif
    }
}
