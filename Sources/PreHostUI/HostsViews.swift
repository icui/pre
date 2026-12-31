import PreCore
import PreHostClient
import PreWorkspaceUI
import SwiftUI

/// Settings › Hosts on Mac and iPad: one section per host with its state,
/// identity, host key, Pre Server and connection controls. Each app adds its own way to add a
/// host (SSH aliases and key files on the Mac, this iPad's key on the iPad).
public struct HostsSections: View {
    @ObservedObject var model: HostsModel
    let explanation: String
    /// The commands each host's Tools list looks up.
    let tools: [String]

    public init(model: HostsModel, explanation: String, tools: [String]) {
        self.model = model
        self.tools = tools
        self.explanation = explanation
    }

    public var body: some View {
        Section {
            Text(explanation)
                .font(.caption)
                .foregroundStyle(.secondary)
            if let error = model.saveError {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        } header: {
            Text("Execution Hosts")
        }

        ForEach(model.list.hosts) { host in
            HostSection(model: model, session: model.session(host), tools: tools)
        }
    }
}

struct HostSection: View {
    @ObservedObject var model: HostsModel
    @ObservedObject var session: HostSession
    let tools: [String]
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
                        Text("Running work to stop: \(owner.activeRuns). Unread results to discard: \(owner.unfetchedResults). This includes chats and work started from your other devices, and disconnects any other copy of Pre using this host. Unsaved work in terminals is lost. Files on the host stay.")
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
                HostToolsRow(session: session, names: tools)
            }
            if let location = session.worktreeLocation {
                HostFolderRow(label: "Worktree location", folder: location,
                              message: "Each new project gets a folder here, from all your devices. Existing projects stay where they are.") { session.setWorktreeLocation($0) }
                    .accessibilityIdentifier("PreHostWorktreeLocation")
            }
            if let problem = session.locationProblem { Text(problem).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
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

/// The host's command-line tools. It asks the host when opened, or on Check Now.
private struct HostToolsRow: View {
    @ObservedObject var session: HostSession
    let names: [String]
    private final class LocalState: ObservableObject {
        @Published var isExpanded = false
    }
    @StateObject private var local = LocalState()

    var body: some View {
        DisclosureGroup(isExpanded: $local.isExpanded) {
            if let report = session.toolReport {
                ForEach(report.tools) { tool in
                    ToolRow(tool: tool, need: tool.name == "git" ? "Work in a project needs Git on the host." : nil)
                }
                LabeledContent("Login shell", value: report.shell)
            }
            if let problem = session.toolProblem {
                Text(problem).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Text("To add a tool, install it in a terminal on the host.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button("Check Now") { session.checkTools(names, rereadingShell: true) }
                    .rowButtonStyle()
                    .disabled(session.isCheckingTools)
                    .accessibilityIdentifier("PreCheckHostToolsButton")
            }
        } label: {
            HStack {
                Text("Tools")
                Spacer(minLength: 0)
                if session.isCheckingTools {
                    ProgressView().controlSize(.small)
                } else if let tools = session.toolReport?.tools {
                    Text(Self.summary(tools)).foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityIdentifier("PreHostTools_\(session.profile.name)")
        .task(id: local.isExpanded) {
            if local.isExpanded, session.toolReport == nil { session.checkTools(names, rereadingShell: false) }
        }
    }

    /// "1 not working, 2 not found": a tool that's there but fails its version check isn't fine.
    private static func summary(_ tools: [ResolvedTool]) -> String {
        let missing = tools.filter { $0.status == .notFound }.count
        let broken = tools.filter { !$0.isAvailable }.count - missing
        let problems = [broken > 0 ? "\(broken) not working" : nil, missing > 0 ? "\(missing) not found" : nil].compactMap(\.self)
        return problems.isEmpty ? "All found" : problems.joined(separator: ", ")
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
