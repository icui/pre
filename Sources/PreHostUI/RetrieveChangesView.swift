import EditorCore
import PreCore
import PreHostClient
import PreWorkspaceUI
import SwiftUI

/// One project's synced folder on a host. Each request opens its own connection and closes it.
@MainActor
public final class HostWorktreeSource {
    private let host: ExecutionHostProfile
    private let backend: any HostBackend
    private let project: () throws -> Identity<Workspace>
    /// Reads blobs from the repository here. With it, the host leaves out versions this side already has.
    private let localBlobs: ((Set<String>) async throws -> [String: Data])?

    public init(host: ExecutionHostProfile, backend: any HostBackend, localBlobs: ((Set<String>) async throws -> [String: Data])? = nil,
                project: @escaping () throws -> Identity<Workspace>) {
        self.localBlobs = localBlobs
        self.host = host
        self.backend = backend
        self.project = project
    }

    public var place: String { host.name }

    private func connected<T>(_ body: (HostConnection) async throws -> T) async throws -> T {
        let connection = try await backend.open(host, workspace: project()) { _ in }
        defer { connection.close() }
        return try await body(connection)
    }

    public func changes(_ id: String, run: ProcessRunID?, approved: Set<String> = []) async throws -> WorktreeChanges {
        try await connected { try await review(id, run: run, approved: approved, over: $0) }
    }

    func readFile(_ path: String, in worktree: String? = nil) async throws -> (data: Data, isTruncated: Bool) {
        try await connected { try await $0.readFile(path, in: worktree) }
    }

    func downloadFile(_ path: String, in worktree: String? = nil, to destination: URL, progress: (Double) -> Void) async throws {
        try await connected { try await $0.downloadFile(path, in: worktree, to: destination, progress: progress) }
    }

    /// The synced folder and what it changed, without contents.
    func changeList() async throws -> (folder: ManagedWorktreeStatus, list: HostChangeList) {
        try await connected { connection in
            guard let folder = try await connection.worktrees().first(where: \.isSyncedFolder) else {
                throw GitSnapshot.Failure.refused("There’s no synced copy on \(host.name).")
            }
            guard case .changeList(let list) = try await connection.call(.listChanges(worktree: folder.id)) else {
                throw HostConnectionError.unexpected("changeList")
            }
            return (folder, list)
        }
    }

    /// What a worktree on its own branch has that its last commit doesn't, without contents.
    func changeList(of worktree: String) async throws -> HostChangeList {
        try await connected {
            guard case .changeList(let list) = try await $0.call(.listChanges(worktree: worktree)) else { throw HostConnectionError.unexpected("changeList") }
            return list
        }
    }

    /// The contents of `paths` as `list` described them. When `maxBytes` is set, stops collecting
    /// batches once total content bytes reach the budget and trims retained files to fit.
    func contents(of paths: Set<String>, in list: HostChangeList, folder id: String, approved: Set<String>,
                  maxBytes: Int? = nil) async throws -> WorktreeChanges {
        let result = try await connected {
            try await review(id, run: nil, approved: approved, paths: paths, start: .init(startOf: list.revision),
                             maxBytes: maxBytes, over: $0)
        }
        guard result.baseline == list.baseline else { throw Self.moved }
        return result
    }

    private static let moved = GitSnapshot.Failure.refused("Files changed. Retrieve again.")

    /// Versions from before the change come from the repository here. The host sends the ones it lacks.
    private func review(_ id: String, run: ProcessRunID?, approved: Set<String>, paths: Set<String>? = nil,
                        start: WorktreeChanges.Cursor? = nil, maxBytes: Int? = nil,
                        over connection: HostConnection) async throws -> WorktreeChanges {
        var all = try await collect(over: connection, maxBytes: maxBytes) {
            .reviewWorktree(worktree: id, run: run, after: $0 ?? start, approved: approved, paths: paths, omitsBefore: self.localBlobs != nil)
        }
        let wanted = Set(all.files.values.compactMap(\.beforeHash))
        guard let localBlobs, !wanted.isEmpty else {
            if let maxBytes { all.files = Self.trim(all.files, toMaxBytes: maxBytes) }
            return all
        }
        let found = (try? await localBlobs(wanted)) ?? [:]
        var missing = Set<String>()
        for (path, file) in all.files {
            guard let hash = file.beforeHash else { continue }
            if let data = found[hash] { all.files[path]?.fill(before: data) } else { missing.insert(path) }
        }
        if !missing.isEmpty {
            let again = WorktreeChanges.Cursor(startOf: try CommitID(all.revision))
            let sent = try await collect(over: connection, maxBytes: maxBytes) {
                .reviewWorktree(worktree: id, run: run, after: $0 ?? again, approved: approved, paths: missing)
            }
            guard sent.baseline == all.baseline, sent.revision == all.revision else { throw Self.moved }
            if maxBytes == nil {
                guard missing.isSubset(of: sent.files.keys) else { throw Self.moved }
            }
            all.files.merge(sent.files) { $1 }
        }
        if let maxBytes {
            all.files = Self.trim(all.files, toMaxBytes: maxBytes)
        }
        return all
    }

    /// What one finished chat turn changed.
    public func chatChanges(_ run: ExecutionRun) async throws -> WorktreeChanges {
        try await connected {
            try await collect(over: $0) { .chatChanges(worktree: run.worktree.id.value.uuidString.lowercased(), run: run.id, after: $0) }
        }
    }

    /// The Changed files card for `session`'s turn `record`, which ended at `ended`. `sessions` are the
    /// project's chats: a file only another one's agent reported editing stays off the card.
    public func review(of record: HostTaskRecord, in session: ChatSession, among sessions: [ChatSession], ended: Date) async -> RunReview {
        let messageID = session.messages.last?.id
        // Agents report edits while they run, so one since this turn began is this turn's.
        let reported = Set(session.hostEdits.filter { $0.value >= record.startedAt }.keys)
        let elsewhere = Set(sessions.filter { other in other.id != session.id && session.place.map { other.place?.sharesFiles(with: $0) == true } == true }
            .flatMap { $0.hostEdits.filter { $0.value >= record.startedAt }.keys })
        let changes = try? await chatChanges(record.run)
        let review = await Task.detached(priority: .userInitiated) {
            changes.map { RunReview(host: $0, afterMessageID: messageID, reported: reported, elsewhere: elsewhere) }
        }.value
        var card = review ?? RunReview(afterMessageID: messageID, changes: [], changesUnavailable: true)
        card.hostTurnEnded = ended.timeIntervalSince1970
        return card
    }

    /// Every batch, stopping early if `maxBytes` is reached.
    private func collect(over connection: HostConnection, maxBytes: Int? = nil,
                         _ request: (WorktreeChanges.Cursor?) -> ServerRequest.Operation) async throws -> WorktreeChanges {
        func fetch(_ cursor: WorktreeChanges.Cursor?) async throws -> WorktreeChanges {
            guard case .worktreeChanges(let result) = try await connection.call(request(cursor)) else {
                throw HostConnectionError.unexpected("worktreeChanges")
            }
            return result
        }
        var all = try await fetch(nil)
        while let cursor = all.next {
            if let maxBytes, cursor.bytes >= maxBytes {
                all.next = nil
                break
            }
            let more = try await fetch(cursor)
            guard more.baseline == all.baseline, more.revision == all.revision else { throw Self.moved }
            all.files.merge(more.files) { $1 }
            all.omitted += more.omitted
            all.next = more.next
        }
        return all
    }

    /// Retains files in deterministic path order while total `before + after` bytes fit within `maxBytes`.
    /// Drops any file whose `beforeHash` was never filled so callers never see an incomplete baseline.
    private static func trim(_ files: [String: WorktreeChanges.File], toMaxBytes maxBytes: Int) -> [String: WorktreeChanges.File] {
        guard maxBytes > 0 else { return [:] }
        var kept: [String: WorktreeChanges.File] = [:]
        var used = 0
        for path in files.keys.sorted() {
            guard let file = files[path], file.beforeHash == nil else { continue }
            let size = (file.before?.count ?? 0) + (file.after?.count ?? 0)
            guard used + size <= maxBytes else { continue }
            kept[path] = file
            used += size
        }
        return kept
    }

    public func list() async throws -> [ManagedWorktreeStatus] { try await connected { try await $0.worktrees() } }

    public func remove(_ id: String, discardingChanges: Bool) async throws {
        try await connected { _ = try await $0.call(.removeWorktree(worktree: id, discardingChanges: discardingChanges)) }
    }
}

extension WorktreeChanges.Omission.Reason {
    var label: String {
        switch self {
        case .path: "Private or unsupported path"
        case .secretName: "May hold secrets"
        case .privateKey: "Contains a private key"
        case .link: "Link or submodule"
        case .lfs: "Git LFS pointer"
        case .binary: "Not UTF-8 text"
        case .tooLarge: "Larger than 1 MB"
        case .overLimit: "Over the limit for one retrieval"
        }
    }
}

/// Choose text changes from the synced folder to write to the files here.
struct RetrieveSheet: View {
    let source: HostWorktreeSource
    let worktree: ManagedWorktreeStatus
    let root: URL
    let drafts: () -> [String: Data]
    /// The last sync found host changes, whether or not the preview can show them.
    let hasKnownChanges: Bool
    /// Goes on to choose host versions to discard, after this closes. Nil when that's where this came from.
    let replace: (() -> Void)?
    let onApply: ([String: String], Set<String>, Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var state = Selection()
    private final class Selection: ObservableObject {
        @Published var request = Request()
        @Published var review: ChangeRetrieval?
        @Published var selected = Set<String>()
        @Published var problem: String?
        @Published var applying = false
        /// What `review` last showed.
        var shown: Request?
    }

    private struct Request: Hashable {
        var run: ProcessRunID?
        /// Files that may hold secrets, chosen with Copy Anyway.
        var approved = Set<String>()
    }

    private var previewsChanges: Bool {
        guard let review = state.review else { return false }
        return !review.items.isEmpty || review.result.skipped > 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Retrieve Changes").font(.title2.bold())
            Text("Synced copy · \(source.place) → \(root.lastPathComponent)")
            Picker("Result", selection: Binding(get: { state.request.run }, set: { state.request = Request(run: $0) })) {
                Text("Current files").tag(ProcessRunID?.none)
                ForEach(worktree.uses.filter { worktree.savedResults.contains($0.run) }.reversed(), id: \.run) { use in
                    Text("\(use.label) · \(use.started.formatted())").tag(Optional(use.run))
                }
            }
            if let problem = state.problem { Text(problem).foregroundStyle(.red) }
            if let review = state.review {
                if review.items.isEmpty { Text("No new text changes.") }
                // Files whose local edits would be discarded are chosen one by one.
                let clean = Set(review.items.filter { $0.warning == nil && $0.caution == nil }.map(\.id))
                if clean.count > 1 {
                    let all = clean.isSubset(of: state.selected)
                    Button(all ? "Select None" : "Select All") {
                        if all { state.selected = [] } else { state.selected.formUnion(clean) }
                    }
                    .buttonStyle(.borderless)
                }
                List {
                    ForEach(review.items) { item in
                        VStack(alignment: .leading) {
                            Toggle("\(item.change.kind.code)   \(item.id)", isOn: Binding(
                                get: { state.selected.contains(item.id) },
                                set: { if $0 { state.selected.insert(item.id) } else { state.selected.remove(item.id) } }
                            )).disabled(item.warning != nil)
                            if let mode = item.modeChange { Text(mode).font(.caption) }
                            if let warning = item.warning { Text(warning).foregroundStyle(.orange) }
                            if let caution = item.caution { Text(caution + " Applying takes the host’s version and discards yours.").foregroundStyle(.orange) }
                            Text(item.change.hunks.map(\.text).joined(separator: "\n"))
                                .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        }
                        #if os(iOS)
                        .listRowBackground(PaneColors.cardBackground)
                        #endif
                    }
                    if !review.result.omitted.isEmpty {
                        Section {
                            ForEach(review.result.omitted, id: \.path) { file in
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(verbatim: file.path).textSelection(.enabled)
                                        Text(file.reason.label).font(.caption).foregroundStyle(.secondary)
                                    }
                                    if file.reason.canCopyAnyway {
                                        Spacer()
                                        Button("Copy Anyway") { state.request.approved.insert(file.path) }
                                            .buttonStyle(.bordered)
                                            .help("Show this file above, selected to copy with Apply Selected")
                                            .accessibilityLabel("Copy \(file.path) anyway")
                                    }
                                }
                            }
                        } header: {
                            Text("Omitted files (\(review.result.skipped))")
                        } footer: {
                            if state.request.run == nil, review.result.omitted.contains(where: { $0.reason == .overLimit }) {
                                Text("For files over the retrieval limit, apply the changes above, sync, then retrieve again.")
                            }
                        }
                    }
                }
                #if os(iOS)
                .scrollContentBackground(.hidden)
                #endif
            } else if state.problem == nil { ProgressView() }
            Spacer()
            HStack {
                Button("Cancel") { dismiss() }
                if let replace, state.request.run == nil, hasKnownChanges || previewsChanges {
                    Button("Replace with Local…") {
                        replace()
                        dismiss()
                    }
                }
                Spacer()
                Button("Apply Selected (\(state.selected.count))") {
                    guard let review = state.review else { return }
                    state.applying = true
                    let isCurrent = state.request.run == nil
                    Task {
                        defer { state.applying = false }
                        do {
                            let latest = try await source.changes(worktree.id, run: state.request.run, approved: state.request.approved)
                            // A failure partway can leave some files written.
                            var applied: [String: String] = [:]
                            defer { onApply(applied, state.request.approved, isCurrent) }
                            try review.apply(state.selected, latest: latest, drafts: drafts()) { applied[$0] = $1 }
                            dismiss()
                        } catch { state.problem = error.localizedDescription }
                    }
                }.disabled(state.selected.isEmpty || state.review == nil || state.problem != nil)
            }
        }
        .disabled(state.applying)
        .interactiveDismissDisabled(state.applying)
        .padding()
        #if os(macOS)
        .frame(minWidth: 580, minHeight: 480)
        #else
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(PaneColors.canvasBackground)
        #endif
        .task(id: state.request) {
            let request = state.request
            // Copy Anyway keeps what was selected; another result starts over.
            let previous = state.shown?.run == request.run ? state.shown : nil
            let kept = previous == nil ? [] : state.selected
            state.review = nil
            state.problem = nil
            do {
                let project = try HostProjectIDs.identity(for: root)
                let result = try await source.changes(worktree.id, run: request.run, approved: request.approved)
                try Task.checkCancellation()
                let position = worktree.uses.firstIndex { $0.run == request.run } ?? worktree.uses.count
                let review = try ChangeRetrieval(result: result, root: root, drafts: drafts(),
                                                 key: "\(project.value)/\(worktree.id)", position: position,
                                                 offersTheirs: true, approved: request.approved)
                let added = request.approved.subtracting(previous?.approved ?? [])
                state.selected = Set(review.items.filter {
                    $0.warning == nil && $0.caution == nil && (kept.contains($0.id) || added.contains($0.id))
                }.map(\.id))
                state.shown = request
                state.review = review
            } catch {
                if !Task.isCancelled { state.problem = error.localizedDescription }
            }
        }
    }
}
