import AppKit
import EditorCore
import PreHostUI
import SwiftUI

/// Workspace › Tasks › Send to Host… (step 31): preview exactly what goes to a host, approve
/// it, then send the repository's history and working changes over SSH and have the host
/// rebuild them in a verified worktree. A folder without Git is offered Initialize Git first.
@MainActor
final class HostTransferController: ObservableObject, Identifiable {
    enum Stage: Equatable {
        case loading
        case notRepository
        case preview
        case sending
        case done
    }

    struct Outcome: Equatable {
        let host: String
        let project: HostProject
        let worktree: String
        let bytes: Int
        let phases: [(String, Duration)]

        static func == (a: Outcome, b: Outcome) -> Bool { a.worktree == b.worktree }
    }

    weak var window: WorkspaceWindowModel?
    let folder: URL
    /// Continue into a shell in the new copy, for New Terminal.
    let opensTerminal: Bool
    let terminalSplit: MainAreaLayout.Edge?
    let terminalAsPopup: Bool?
    @Published private(set) var stage = Stage.loading
    @Published var hostID: UUID?
    @Published private(set) var preview: GitTransfer.Preview?
    @Published var untracked: Set<String> = []
    @Published var drafts: Set<String> = []
    @Published private(set) var status = ""
    @Published private(set) var problem: String?
    @Published private(set) var outcome: Outcome?
    @Published private(set) var recovering = false
    private var work: Task<Void, Never>?

    init(window: WorkspaceWindowModel, folder: URL, hostID chosen: UUID? = nil, opensTerminal: Bool = false,
         splitting edge: MainAreaLayout.Edge? = nil, asPopup: Bool? = nil) {
        self.window = window
        self.folder = folder
        self.opensTerminal = opensTerminal
        self.terminalSplit = edge
        self.terminalAsPopup = asPopup
        let hosts = ExecutionHostsModel.shared.list.hosts
        if let chosen {
            hostID = chosen
        } else if case .remote(let id, _) = window.runDestinationPreference.host, hosts.contains(where: { $0.id == id }) {
            hostID = id
        } else {
            hostID = hosts.first?.id
        }
        reload()
    }

    var hosts: [ExecutionHostProfile] { ExecutionHostsModel.shared.list.hosts }
    var host: ExecutionHostProfile? { hosts.first { $0.id == hostID } }

    var canSend: Bool {
        stage == .preview && host != nil && preview?.problems.isEmpty == true
    }

    func reload() {
        work?.cancel()
        problem = nil
        stage = .loading
        work = Task { [weak self] in
            guard let self else { return }
            do {
                let drafts = try await currentDrafts()
                let preview = try await GitTransfer.preview(workspace: folder, drafts: drafts.keys.sorted())
                guard !Task.isCancelled else { return }
                self.preview = preview
                untracked.formIntersection(preview.untracked)
                self.drafts.formIntersection(preview.drafts)
                stage = .preview
            } catch {
                guard !Task.isCancelled else { return }
                if (try? await GitTransfer.repositoryRoot(folder)) == nil {
                    stage = .notRepository
                } else {
                    problem = error.localizedDescription
                    stage = .preview
                }
            }
        }
    }

    /// `git init` in the workspace folder, after the person chose Initialize Git.
    func initializeGit() {
        work = Task { [weak self] in
            guard let self else { return }
            do {
                try await GitTransfer.initialize(folder)
                window?.refreshGit(immediate: true)
                reload()
            } catch {
                problem = error.localizedDescription
            }
        }
    }

    func send() {
        guard let preview, let host, canSend else { return }
        let chosenUntracked = preview.untracked.filter(untracked.contains)
        let chosenDrafts = drafts
        stage = .sending
        problem = nil
        work = Task { [weak self] in
            guard let self else { return }
            let clock = ContinuousClock()
            var phases: [(String, Duration)] = []
            var last = clock.now
            func lap(_ name: String) { let now = clock.now; phases.append((name, now - last)); last = now }
            var connection: HostConnection?
            do {
                status = "Recording the approved version…"
                let allDrafts = try await currentDrafts().filter { chosenDrafts.contains($0.key) }
                let baseline = try await GitTransfer.capture(preview, untracked: chosenUntracked, drafts: allDrafts)
                lap("capture")
                let project = try HostProjectIDs.identity(for: preview.root)
                status = "Connecting to \(host.name)…"
                let session = ExecutionHostsModel.shared.session(host)
                let open = try await session.backend.open(host, workspace: project) { [weak self] stage in
                    switch stage {
                    case .connecting: self?.status = "Connecting to \(host.name)…"
                    case .installing(let artifact): self?.status = "Installing Pre Server for \(artifact.platform)…"
                    case .starting: self?.status = "Starting Pre Server…"
                    }
                }
                connection = open
                open.onRecovery = { [weak self] in self?.recovering = $0 }
                lap("connect")
                status = "Sending history and changes…"
                let report = try await open.send(baseline, project: preview.root.lastPathComponent, root: preview.root)
                lap("transfer")
                status = "Rebuilding and checking the copy on \(host.name)…"
                let tree = Worktree(workspace: project, host: Identity(host.id))
                let prepared = try await open.prepare(tree, baseline: baseline)
                let path = prepared.path
                lap("prepare")
                if opensTerminal, let window {
                    status = "Opening a terminal on \(host.name)…"
                    let record = try await RemoteTerminal.start(in: prepared.worktree, path: path, host: host, over: open)
                    open.onRecovery = nil
                    window.hostTransfer = nil
                    window.openHostTerminal(record, over: open, splitting: terminalSplit, asPopup: terminalAsPopup)
                    return
                }
                open.close()
                outcome = Outcome(host: host.name, project: report.project, worktree: path, bytes: report.bytes, phases: phases)
                stage = .done
            } catch {
                connection?.close()
                problem = error.localizedDescription
                stage = .preview
            }
            status = ""
        }
    }

    func cancel() {
        work?.cancel()
    }

    /// Unsaved text of files in the repository, by repository-relative path.
    private func currentDrafts() async throws -> [String: Data] {
        guard let window, let root = try? await GitTransfer.repositoryRoot(folder) else { return [:] }
        return window.unsavedDrafts(in: root)
    }
}

struct HostTransferSheet: View {
    @ObservedObject var transfer: HostTransferController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Send to Host").font(.headline)
            switch transfer.stage {
            case .loading:
                ProgressView("Reading the repository…").controlSize(.small)
            case .notRepository:
                notRepository
            case .preview, .sending:
                previewBody
            case .done:
                doneBody
            }
            if let problem = transfer.problem {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            footer
        }
        .font(.callout)
        .padding(20)
        .frame(width: 600)
        .onDisappear { transfer.cancel() }
        .accessibilityIdentifier("PreHostTransferSheet")
    }

    // MARK: Stages

    @ViewBuilder private var notRepository: some View {
        Text("\(transfer.folder.lastPathComponent) isn’t a Git repository.").font(.body.weight(.medium))
        Text("Hosts work on Git copies: Pre sends history and changes as Git objects and never copies folders. "
             + "Initialize Git here to continue. Nothing is committed, and you choose which files to send.")
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var previewBody: some View {
        Form {
            Picker("Host", selection: $transfer.hostID) {
                if transfer.hosts.isEmpty { Text("No hosts").tag(UUID?.none) }
                ForEach(transfer.hosts) { Text($0.name).tag(UUID?.some($0.id)) }
            }
            .disabled(transfer.stage == .sending)
        }
        .formStyle(.columns)
        if transfer.hosts.isEmpty {
            Text("Add a host in Settings › Hosts first.").foregroundStyle(.secondary)
        }
        if let preview = transfer.preview {
            summary(preview)
            ForEach(preview.problems, id: \.self) { problem in
                Label(problem, systemImage: "xmark.octagon").foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(preview.warnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if preview.hasChanges || !preview.untracked.isEmpty || !preview.drafts.isEmpty {
                fileList(preview)
            }
        }
    }

    private func summary(_ preview: GitTransfer.Preview) -> some View {
        let branch = preview.branch ?? "detached HEAD"
        let head = preview.head.map { "\(branch) at \($0.value.prefix(9))" } ?? "\(branch), no commits yet"
        let history: String
        if preview.commits == 0 {
            history = "No history to send."
        } else {
            let commits = preview.commits == 1 ? "1 commit" : "\(preview.commits) commits"
            let pushed = preview.remotes.isEmpty ? "none on a remote"
                : preview.unpushed == 0 ? "all pushed" : "\(preview.unpushed) not pushed"
            history = "History: \(commits) (\(pushed))."
        }
        return VStack(alignment: .leading, spacing: 3) {
            Text("\(preview.root.lastPathComponent) · \(head)").font(.body.weight(.medium))
            Text(history).foregroundStyle(.secondary)
            Text(changeSummary(preview)).foregroundStyle(.secondary)
        }
    }

    private func changeSummary(_ preview: GitTransfer.Preview) -> String {
        var parts: [String] = []
        if !preview.staged.isEmpty { parts.append("\(preview.staged.count) staged") }
        if !preview.unstaged.isEmpty { parts.append("\(preview.unstaged.count) unstaged") }
        let changes = parts.isEmpty ? "No staged or unstaged changes" : "Changes: " + parts.joined(separator: ", ")
        return changes + ". Ignored files and .pre aren’t sent."
    }

    /// Staged and unstaged changes as they'll arrive, then untracked files and unsaved edits to
    /// include by choice (off until chosen).
    private func fileList(_ preview: GitTransfer.Preview) -> some View {
        List {
            if !preview.staged.isEmpty {
                Section("Staged") { ForEach(preview.staged, id: \.self) { change(row: $0) } }
            }
            if !preview.unstaged.isEmpty {
                Section("Unstaged") { ForEach(preview.unstaged, id: \.self) { change(row: $0) } }
            }
            if !preview.untracked.isEmpty {
                Section {
                    ForEach(preview.untracked, id: \.self) { path in
                        Toggle(isOn: binding(path, in: \.untracked)) { fileLabel(path) }
                        .toggleStyle(.checkbox)
                    }
                } header: {
                    sectionHeader("Untracked: include by choice", all: preview.untracked, in: \.untracked)
                }
            }
            if !preview.drafts.isEmpty {
                Section {
                    ForEach(preview.drafts, id: \.self) { path in
                        Toggle(isOn: binding(path, in: \.drafts)) { fileLabel(path) }
                            .toggleStyle(.checkbox)
                    }
                } header: {
                    sectionHeader("Unsaved edits: include by choice", all: preview.drafts, in: \.drafts)
                }
            }
        }
        .listStyle(.inset)
        .frame(minHeight: 200, idealHeight: 320, maxHeight: 420)
        .padding(.horizontal, -20)
        .disabled(transfer.stage == .sending)
    }

    private func fileLabel(_ path: String) -> some View {
        HStack(spacing: 6) {
            Text(path).lineLimit(1).truncationMode(.middle)
            if GitTransfer.looksSecret(path) {
                Label("may hold a secret", systemImage: "key").font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private func change(row: GitTransfer.Change) -> some View {
        HStack(spacing: 8) {
            Text(row.status).monospaced().foregroundStyle(.secondary).frame(width: 14)
            Text(row.description).lineLimit(1).truncationMode(.middle)
        }
    }

    private func sectionHeader(_ title: String, all: [String], in key: ReferenceWritableKeyPath<HostTransferController, Set<String>>) -> some View {
        HStack {
            Text(title)
            Spacer()
            Button(transfer[keyPath: key].count == all.count ? "Include None" : "Include All") {
                transfer[keyPath: key] = transfer[keyPath: key].count == all.count ? [] : Set(all)
            }
            .buttonStyle(.link).font(.caption)
        }
    }

    private func binding(_ path: String, in key: ReferenceWritableKeyPath<HostTransferController, Set<String>>) -> Binding<Bool> {
        Binding(get: { transfer[keyPath: key].contains(path) },
                set: { if $0 { transfer[keyPath: key].insert(path) } else { transfer[keyPath: key].remove(path) } })
    }

    @ViewBuilder private var doneBody: some View {
        if let outcome = transfer.outcome {
            Label("Ready on \(outcome.host)", systemImage: "checkmark.circle").font(.body.weight(.medium))
            VStack(alignment: .leading, spacing: 4) {
                Text("Host checkout: \(outcome.project.path)\(outcome.project.created ? " (new)" : "")")
                Text("Worktree: \(outcome.worktree)")
                Text("HEAD, staged changes and files were checked on the host. Your branches, index and remotes weren’t changed.")
                    .foregroundStyle(.secondary)
                Text("Sent \(outcome.bytes.formatted(.byteCount(style: .file))) · "
                     + outcome.phases.map { "\($0.0) \(Self.ms($0.1))" }.joined(separator: ", "))
                    .font(.caption).foregroundStyle(.secondary)
                Text("A worktree no run uses is removed after a day.").font(.caption).foregroundStyle(.secondary)
            }
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private var footer: some View {
        HStack {
            if transfer.stage == .sending {
                ProgressView().controlSize(.small)
                Text(transfer.recovering ? "Checking the transfer. The host may still finish." : transfer.status).foregroundStyle(.secondary)
            } else if transfer.stage == .preview {
                Text("Your branches, index and remotes stay as they are.").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            switch transfer.stage {
            case .notRepository:
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Initialize Git") { transfer.initializeGit() }.keyboardShortcut(.defaultAction)
            case .sending where transfer.recovering:
                Button("Stop Waiting") { transfer.cancel(); dismiss() }
            case .loading, .preview, .sending:
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                    .disabled(transfer.stage == .sending)
                if transfer.stage == .preview {
                    Button("Preview Again") { transfer.reload() }
                }
                Button(transfer.opensTerminal ? "Send and Open Terminal" : "Send") { transfer.send() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!transfer.canSend)
            case .done:
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
    }

    private static func ms(_ duration: Duration) -> String {
        let (seconds, attoseconds) = duration.components
        return "\(seconds * 1000 + attoseconds / 1_000_000_000_000_000) ms"
    }
}
