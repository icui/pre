import EditorCore
import SwiftUI

/// Temporary (step 38, Prototype › Localhost Run Proof): the narrow end-to-end path for a
/// remote run. Preview and approve the tracked edits, send them to Pre Server over localhost
/// SSH, run a fixed fixture that waits and edits the first approved file, disconnect and
/// reattach by run ID, review the result and apply or reject it. Remove once ordinary task and
/// review controls cover this flow (steps 29, 31, 36, 37). Listed in docs/TEMPORARY.md.
@MainActor
final class RunProofController: ObservableObject, Identifiable {
    enum Stage: Equatable {
        case preview, working, running, finished, reviewing, closed
    }

    let root: URL
    let workspace: Identity<Workspace>
    let destination: SSHDestination
    @Published private(set) var stage = Stage.preview
    @Published private(set) var plan: GitTransfer.Preview?
    @Published private(set) var status = "Reading the repository…"
    @Published private(set) var problem: String?
    @Published private(set) var log: [String] = []
    @Published private(set) var output = ""
    @Published private(set) var connected = false
    @Published private(set) var run: ProcessRunID?
    @Published private(set) var outcome: ProcessOutcome?
    @Published private(set) var patch = AttributedString()
    @Published private(set) var check: SnapshotTransfer.ApplyCheck?
    @Published private(set) var busy = false
    private var connection: HostConnection?
    @Published private(set) var recovering = false
    private var owner: UUID?
    private var cursor = 0
    private var baseline: GitBaseline?
    private var result: RunResult?

    static let knownHostsURL = AppSupport.folder().appending(path: "localhost_known_hosts")

    /// The fixture waits this long before editing, leaving time to disconnect.
    static let fixtureDelay = 12

    init(root: URL, workspace: Identity<Workspace>) {
        self.root = root
        self.workspace = workspace
        let defaults = UserDefaults.standard
        destination = SSHDestination(
            user: NSUserName(), host: "localhost",
            identityFile: defaults.string(forKey: "PreRunProofSSHKey") ?? NSHomeDirectory() + "/.ssh/pre_localhost_ed25519",
            knownHostsFile: Self.knownHostsURL.path)
        Task { await refreshPreview() }
    }

    /// The first modified regular file. Never a link, which the fixture's shell would follow out of
    /// the checkout; capture refuses if the previewed file is later swapped for one.
    var fixtureFile: String? {
        plan.map { $0.staged + $0.unstaged }?.first { change in
            var info = stat()
            return change.status == "M" && lstat(root.appending(path: change.path).path, &info) == 0
                && info.st_mode & S_IFMT == S_IFREG
        }?.path
    }

    func refreshPreview() async {
        await perform("Reading the repository…") {
            plan = try await GitTransfer.preview(workspace: root)
            status = fixtureFile == nil ? "Edit a tracked text file first, then preview again." : "Review what will be sent."
        }
    }

    func approve() async {
        guard let plan, let file = fixtureFile else { return }
        stage = .working
        await perform("Sending…") {
            let clock = ContinuousClock()
            var start = clock.now
            let lap: @MainActor (String) -> Void = { [self] text in
                log.append("\(text) (\((clock.now - start).formatted(.units(allowed: [.milliseconds]))))")
                start = clock.now
            }
            let baseline = try await GitTransfer.capture(plan)
            self.baseline = baseline
            lap("Captured baseline \(baseline.snapshot.value.prefix(9)) in a temporary index")
            try SSHDestination.writeLocalhostKnownHosts(to: Self.knownHostsURL)
            let connection = try await open()
            lap("Connected to Pre Server \(connection.info?.version ?? "") (pid \(connection.info?.pid ?? 0)) over SSH")
            let report = try await connection.send(baseline, project: root.lastPathComponent, root: root)
            lap("Sent \(report.bytes.formatted(.byteCount(style: .file))) of Git objects to \(report.project.path)")
            let worktree = Worktree(workspace: workspace, host: .init())
            let path = try await connection.prepare(worktree, baseline: baseline)
            lap("Prepared and verified \(path)")
            let argv = ["/bin/sh", "-c", """
                echo "Waiting \(Self.fixtureDelay) s before editing $1…"; sleep \(Self.fixtureDelay)
                printf '\\nEdited on the host by run %s.\\n' "$2" >> "$1"; echo "Changed $1."
                """, "sh", file, String(UUID().uuidString.prefix(8))]
            guard case .run(let info) = try await connection.performOnce(.start(worktree: worktree, task: RemoteTaskSpec(argv: argv))) else { return }
            connected = connection.isOpen
            owner = connection.info?.instance
            run = info.run.id
            lap("Started run \(info.run.id.rawValue.uuidString.prefix(8))")
            try await attach(connection, to: info.run)
        }
        // A failure after the run started leaves Reattach to pick it up.
        if problem != nil {
            connection?.close()
            stage = run == nil ? .preview : .running
        }
    }

    func disconnect() {
        connection?.close()
    }

    func reattach() async {
        guard let run else { return }
        await perform("Reconnecting…") {
            let connection = try await open()
            guard connection.info?.instance == owner,
                  case .runs(let runs) = try await connection.call(.runs),
                  let state = runs.first(where: { $0.run.id == run }) else {
                connection.close()
                throw HostConnectionError.closed("The original run is unavailable. Its outcome is unknown.")
            }
            try await attach(connection, to: state.run)
        }
    }

    func retrieve() async {
        guard let run, let connection, let baseline else { return }
        await perform("Retrieving the result…") {
            let result = try await connection.retrieveResult(run, root: root)
            self.result = result
            log.append("Retrieved result \(result.result.value.prefix(9)) (\(result.bundle.count.formatted(.byteCount(style: .file))))")
            patch = GitColors.patch(try await SnapshotTransfer.patch(result, root: root))
            check = try await SnapshotTransfer.check(result, baseline: baseline, root: root)
            stage = .reviewing
            status = "Review the host’s changes."
        }
    }

    func recheck() async {
        guard let result, let baseline else { return }
        await perform("Checking…") { check = try await SnapshotTransfer.check(result, baseline: baseline, root: root) }
    }

    func apply() async {
        guard let result, let plan, let baseline else { return }
        await perform("Applying…") {
            let paths = try await SnapshotTransfer.apply(result, baseline: baseline, root: root)
            let unchanged = try await SnapshotTransfer.state(root) == plan.state
            log.append("Applied \(paths.joined(separator: ", ")). Index, HEAD, branches and remotes "
                       + (unchanged ? "unchanged." : "changed since the preview."))
            check = try await SnapshotTransfer.check(result, baseline: baseline, root: root)
        }
        if problem != nil { await recheck() }
    }

    func reject() async {
        guard let run, let baseline else { return }
        await SnapshotTransfer.release(run: run, baseline: baseline, root: root)
        log.append("Rejected; the local files are unchanged and the private refs were removed.")
        result = nil
        check = nil
        stage = .closed
        status = "Rejected."
    }

    func close() {
        connection?.onClose = nil
        connection?.close()
    }

    // MARK: -

    private func open() async throws -> HostConnection {
        let connection = try await HostConnection.open(destination, artifacts: try ServerArtifacts.bundled(),
                                                       workspace: workspace) { [weak self] stage in
            if case .installing(let artifact) = stage { self?.log.append("Installing Pre Server \(artifact.release) for \(artifact.platform)…") }
        }
        self.connection = connection
        connection.onRecovery = { [weak self] in self?.recovering = $0 }
        connected = true
        connection.onClose = { [weak self, weak connection] detail in
            guard let self, self.connection === connection else { return }
            self.connected = false
            if self.stage == .running { self.status = "Disconnected. The run may still be running on the host." }
            self.log.append("Disconnected. \(detail)")
        }
        return connection
    }

    private func attach(_ connection: HostConnection, to run: ExecutionRun) async throws {
        connection.onEvent = { [weak self, weak connection] id, event in
            guard let self, let connection, self.connection === connection, id == run.id else { return }
            cursor = connection.cursors[id] ?? cursor
            switch event {
            case .output(_, let data), .pty(let data): output += String(decoding: data, as: UTF8.self)
            case .finished(let outcome): finished(outcome)
            }
        }
        let state = try await connection.resume(run, after: cursor)
        if state.gap { log.append("Some earlier output expired on the host.") }
        if let result = state.outcome ?? outcome { finished(result) }
        else {
            stage = .running
            status = "Running on the host. Disconnect to leave it running there."
        }
    }

    private func finished(_ result: ProcessOutcome) {
        outcome = result
        stage = .finished
        status = "The run ended with \(result). Retrieve its result to review."
    }

    private func perform(_ message: String, _ body: @MainActor () async throws -> Void) async {
        busy = true
        problem = nil
        let previous = status
        status = message
        do { try await body() } catch {
            problem = error.localizedDescription
            status = previous
        }
        busy = false
    }
}

struct RunProofSheet: View {
    @ObservedObject var proof: RunProofController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Localhost Run Proof").font(.headline)
            Text("\(NSUserName())@localhost · host key from /etc/ssh · \(proof.root.path)")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            if proof.stage == .preview { preview } else { progress }
            if let problem = proof.problem {
                Text(problem).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            HStack {
                Text(proof.recovering ? "Checking the request. The host may still finish." : proof.status).font(.callout).foregroundStyle(.secondary)
                if proof.busy { ProgressView().controlSize(.small) }
                Spacer()
                buttons
            }
        }
        .padding(20)
        .frame(width: 720)
        .onDisappear { proof.close() }
    }

    @ViewBuilder private var preview: some View {
        if let plan = proof.plan {
            Text("Send HEAD \(plan.head?.value.prefix(9) ?? "(no commits)") with these tracked changes. Untracked files and unsaved edits aren’t included. "
                 + "The fixture waits \(RunProofController.fixtureDelay) s, then adds a line to \(proof.fixtureFile ?? "the first modified file").")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            List(plan.staged + plan.unstaged, id: \.self) { change in
                HStack {
                    Text(change.status).monospaced().foregroundStyle(.secondary).frame(width: 18)
                    Text(change.description).lineLimit(1).truncationMode(.middle)
                }
            }
            .frame(height: 120)
        }
    }

    @ViewBuilder private var progress: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(proof.log.enumerated()), id: \.offset) { Text($0.element).font(.caption) }
        }
        .textSelection(.enabled)
        if !proof.output.isEmpty {
            Text(proof.output).font(.caption.monospaced()).padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 5))
        }
        if proof.stage == .reviewing {
            ScrollView {
                Text(proof.patch).font(.caption.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(6)
            }
            .frame(height: 200)
            .background(.quaternary.opacity(0.3), in: .rect(cornerRadius: 5))
            switch proof.check {
            case .ready: Text("The local revision and files still match the snapshot.").font(.callout)
            case .alreadyApplied: Label("Applied. The files match the result.", systemImage: "checkmark.circle").font(.callout)
            case .changedBase(let reasons):
                Label("Can’t apply: " + reasons.joined(separator: " ")
                      + " Your files are untouched; the result stays in refs/pre/results for later review.",
                      systemImage: "exclamationmark.triangle").font(.callout).fixedSize(horizontal: false, vertical: true)
            case nil: EmptyView()
            }
        }
    }

    @ViewBuilder private var buttons: some View {
        switch proof.stage {
        case .preview:
            Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Preview Again") { Task { await proof.refreshPreview() } }
            Button("Approve and Run") { Task { await proof.approve() } }
                .keyboardShortcut(.defaultAction).disabled(proof.busy || proof.fixtureFile == nil)
        case .working:
            if proof.recovering { Button("Stop Waiting") { dismiss() } }
        case .running, .finished:
            // Closing leaves the run on the host.
            Button("Close", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            if proof.connected {
                Button("Disconnect") { proof.disconnect() }
            } else {
                Button("Reattach") { Task { await proof.reattach() } }.disabled(proof.busy)
            }
            Button("Retrieve Result") { Task { await proof.retrieve() } }
                .keyboardShortcut(.defaultAction).disabled(proof.busy || !proof.connected || proof.outcome == nil)
        case .reviewing:
            Button("Recheck") { Task { await proof.recheck() } }.disabled(proof.busy)
            Button("Reject") { Task { await proof.reject() } }.disabled(proof.busy || proof.check == .alreadyApplied)
            Button("Apply") { Task { await proof.apply() } }.keyboardShortcut(.defaultAction)
                .disabled(proof.busy || !isReady)
            Button("Done") { dismiss() }
        case .closed:
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        }
    }

    private var isReady: Bool {
        if case .ready = proof.check { return true }
        return false
    }
}
