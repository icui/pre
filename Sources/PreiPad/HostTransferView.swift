#if os(iOS)
import EditorCore
import PreCore
import PreHostClient
import PreHostUI
import SwiftUI
#if canImport(PreGit)
import PreGit
#endif

/// Workspace › Send to Host… on iPad (step 31): preview exactly what goes to an execution host,
/// approve it, then send the repository's history and working changes over embedded SSH and have
/// the host rebuild them in a verified worktree. A folder without Git is offered Initialize Git.
@MainActor
final class IPadHostTransferController: ObservableObject, Identifiable {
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

    weak var model: IPadModel?
    let hostsModel: HostsModel
    let folder: URL
    /// Continue into a shell in the new copy, for New Terminal.
    let opensTerminal: Bool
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

    init(model: IPadModel, hosts: HostsModel, folder: URL, hostID: UUID? = nil, opensTerminal: Bool = false) {
        self.opensTerminal = opensTerminal
        self.model = model
        self.hostsModel = hosts
        self.folder = folder
        self.hostID = hostID ?? hosts.selected?.id ?? hosts.list.hosts.first?.id
        reload()
    }

    var hosts: [ExecutionHostProfile] { hostsModel.list.hosts }
    var host: ExecutionHostProfile? { hosts.first { $0.id == hostID } }

    var canSend: Bool {
        stage == .preview && host != nil && preview?.problems.isEmpty == true
    }

    func reload() {
        work?.cancel()
        problem = nil
        stage = .loading
        #if canImport(PreGit)
        work = Task { [weak self] in
            guard let self else { return }
            do {
                let root = try await Task.detached { try EmbeddedGitTransfer.repositoryRoot(self.folder) }.value
                let draftPaths = (model?.unsavedDrafts(in: root) ?? [:]).keys.sorted()
                let preview = try await Task.detached {
                    try EmbeddedGitTransfer.preview(workspace: self.folder, drafts: draftPaths)
                }.value
                guard !Task.isCancelled else { return }
                self.preview = preview
                untracked.formIntersection(preview.untracked)
                drafts.formIntersection(preview.drafts)
                stage = .preview
            } catch {
                guard !Task.isCancelled else { return }
                let hasRepo = (try? EmbeddedGitTransfer.repositoryRoot(folder)) != nil
                if !hasRepo {
                    stage = .notRepository
                } else {
                    problem = error.localizedDescription
                    stage = .preview
                }
            }
        }
        #else
        problem = "Embedded Git isn’t available in this build."
        stage = .preview
        #endif
    }

    func initializeGit() {
        #if canImport(PreGit)
        work = Task { [weak self] in
            guard let self else { return }
            do {
                try await Task.detached { try EmbeddedGitTransfer.initialize(self.folder) }.value
                model?.refreshGit()
                reload()
            } catch {
                problem = error.localizedDescription
            }
        }
        #endif
    }

    func send() {
        #if canImport(PreGit)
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
                let allDrafts = (model?.unsavedDrafts(in: preview.root) ?? [:]).filter { chosenDrafts.contains($0.key) }
                let baseline = try await Task.detached {
                    try EmbeddedGitTransfer.capture(preview, untracked: chosenUntracked, drafts: allDrafts)
                }.value
                lap("capture")
                let project = try HostProjectIDs.identity(for: preview.root)
                status = "Connecting to \(host.name)…"
                let open = try await hostsModel.backend.open(host, workspace: project) { [weak self] stage in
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
                let root = preview.root
                let report = try await open.send(baseline, project: root.lastPathComponent) { haves in
                    try await Task.detached { try EmbeddedGitTransfer.bundle(baseline, excluding: haves, root: root) }.value
                }
                lap("transfer")
                status = "Rebuilding and checking the copy on \(host.name)…"
                let tree = Worktree(workspace: project, host: Identity(host.id))
                let prepared = try await open.prepare(tree, baseline: baseline)
                let path = prepared.path
                lap("prepare")
                if opensTerminal, let model {
                    status = "Opening a terminal on \(host.name)…"
                    let record = try await RemoteTerminal.start(in: prepared.worktree, path: path, host: host, over: open)
                    open.onRecovery = nil
                    model.hostTransfer = nil
                    model.openHostTerminal(record, over: open)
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
        #endif
    }

    func cancel() {
        work?.cancel()
    }
}

struct IPadHostTransferSheet: View {
    @ObservedObject var transfer: IPadHostTransferController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                switch transfer.stage {
                case .loading:
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Reading the repository…").foregroundStyle(.secondary)
                        }
                    }
                case .notRepository:
                    Section {
                        Text("\(transfer.folder.lastPathComponent) isn’t a Git repository.").font(.headline)
                        Text("Hosts work on Git copies: Pre sends history and changes as Git objects and never copies folders. "
                             + "Initialize Git here to continue. Nothing is committed, and you choose which files to send.")
                            .foregroundStyle(.secondary)
                    }
                case .preview, .sending:
                    previewSections
                case .done:
                    doneSections
                }
                if let problem = transfer.problem {
                    Section {
                        Label(problem, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Send to Host")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if transfer.recovering {
                        Button("Stop Waiting") { transfer.cancel(); dismiss() }
                    } else if transfer.stage != .done {
                        Button("Cancel") { dismiss() }
                            .disabled(transfer.stage == .sending)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    switch transfer.stage {
                    case .notRepository:
                        Button("Initialize Git") { transfer.initializeGit() }
                    case .preview:
                        Button(transfer.opensTerminal ? "Send and Open Terminal" : "Send") { transfer.send() }
                            .disabled(!transfer.canSend)
                    case .sending:
                        ProgressView()
                    case .done:
                        Button("Done") { dismiss() }
                    case .loading:
                        EmptyView()
                    }
                }
            }
            .interactiveDismissDisabled(transfer.stage == .sending)
            .onDisappear { transfer.cancel() }
        }
        .accessibilityIdentifier("PreHostTransferSheet")
    }

    @ViewBuilder private var previewSections: some View {
        Section {
            if transfer.hosts.isEmpty {
                Text("Add and verify a host in Hosts first.").foregroundStyle(.secondary)
            } else {
                Picker("Host", selection: $transfer.hostID) {
                    ForEach(transfer.hosts) { Text($0.name).tag(UUID?.some($0.id)) }
                }
                .disabled(transfer.stage == .sending)
            }
        }
        if transfer.stage == .sending {
            Section {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(transfer.recovering ? "Checking the transfer. The host may still finish." : transfer.status).foregroundStyle(.secondary)
                }
            }
        }
        if let preview = transfer.preview {
            Section {
                summary(preview)
            } footer: {
                Text("Your branches, index and remotes stay as they are. Ignored files and .pre aren’t sent.")
            }
            if !preview.problems.isEmpty {
                Section {
                    ForEach(preview.problems, id: \.self) { problem in
                        Label(problem, systemImage: "xmark.octagon").foregroundStyle(.red)
                    }
                }
            }
            if !preview.warnings.isEmpty {
                Section {
                    ForEach(preview.warnings, id: \.self) { warning in
                        Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                }
            }
            if !preview.staged.isEmpty {
                Section("Staged") {
                    ForEach(preview.staged, id: \.self) { changeRow($0) }
                }
            }
            if !preview.unstaged.isEmpty {
                Section("Unstaged") {
                    ForEach(preview.unstaged, id: \.self) { changeRow($0) }
                }
            }
            if !preview.untracked.isEmpty {
                Section {
                    ForEach(preview.untracked, id: \.self) { path in
                        Toggle(isOn: binding(path, in: \.untracked)) { fileLabel(path) }
                    }
                } header: {
                    sectionHeader("Untracked: include by choice", all: preview.untracked, in: \.untracked)
                }
                .disabled(transfer.stage == .sending)
            }
            if !preview.drafts.isEmpty {
                Section {
                    ForEach(preview.drafts, id: \.self) { path in
                        Toggle(isOn: binding(path, in: \.drafts)) { fileLabel(path) }
                    }
                } header: {
                    sectionHeader("Unsaved edits: include by choice", all: preview.drafts, in: \.drafts)
                }
                .disabled(transfer.stage == .sending)
            }
            if transfer.stage == .preview {
                Section {
                    Button("Preview Again") { transfer.reload() }
                }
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
        var parts: [String] = []
        if !preview.staged.isEmpty { parts.append("\(preview.staged.count) staged") }
        if !preview.unstaged.isEmpty { parts.append("\(preview.unstaged.count) unstaged") }
        let changes = parts.isEmpty ? "No staged or unstaged changes." : "Changes: " + parts.joined(separator: ", ") + "."
        return VStack(alignment: .leading, spacing: 4) {
            Text("\(preview.root.lastPathComponent) · \(head)").font(.headline)
            Text(history).foregroundStyle(.secondary)
            Text(changes).foregroundStyle(.secondary)
        }
    }

    private func fileLabel(_ path: String) -> some View {
        HStack(spacing: 6) {
            Text(path).lineLimit(1).truncationMode(.middle)
            if GitTransfer.looksSecret(path) {
                Label("may hold a secret", systemImage: "key").font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private func changeRow(_ row: GitTransfer.Change) -> some View {
        HStack(spacing: 8) {
            Text(row.status).monospaced().foregroundStyle(.secondary).frame(width: 14)
            Text(row.description).lineLimit(1).truncationMode(.middle)
        }
    }

    private func sectionHeader(_ title: String, all: [String],
                               in key: ReferenceWritableKeyPath<IPadHostTransferController, Set<String>>) -> some View {
        HStack {
            Text(title)
            Spacer()
            Button(transfer[keyPath: key].count == all.count ? "Include None" : "Include All") {
                transfer[keyPath: key] = transfer[keyPath: key].count == all.count ? [] : Set(all)
            }
            .font(.caption)
        }
    }

    private func binding(_ path: String, in key: ReferenceWritableKeyPath<IPadHostTransferController, Set<String>>) -> Binding<Bool> {
        Binding(get: { transfer[keyPath: key].contains(path) },
                set: { if $0 { transfer[keyPath: key].insert(path) } else { transfer[keyPath: key].remove(path) } })
    }

    @ViewBuilder private var doneSections: some View {
        if let outcome = transfer.outcome {
            Section {
                Label("Ready on \(outcome.host)", systemImage: "checkmark.circle").font(.headline)
                LabeledContent("Host checkout", value: outcome.project.path + (outcome.project.created ? " (new)" : ""))
                LabeledContent("Worktree", value: outcome.worktree)
            } footer: {
                Text("HEAD, staged changes and files were checked on the host. Sent \(outcome.bytes.formatted(.byteCount(style: .file))) · "
                     + outcome.phases.map { "\($0.0) \(Self.ms($0.1))" }.joined(separator: ", ")
                     + ". A worktree no run uses is removed after a day.")
            }
        }
    }

    private static func ms(_ duration: Duration) -> String {
        let (seconds, attoseconds) = duration.components
        return "\(seconds * 1000 + attoseconds / 1_000_000_000_000_000) ms"
    }
}
#endif
