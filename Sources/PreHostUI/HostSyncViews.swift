import EditorCore
import PreCore
import PreHostClient
import PreWorkspaceUI
import SwiftUI

extension View {
    /// Shows what `sync` needs answered before it can go on, and Retrieve Changes for its synced
    /// folder. `onApply` runs after that wrote files.
    @ViewBuilder public func hostSyncReview(_ sync: HostSync?, drafts: @escaping (URL) -> [String: Data], onApply: @escaping () -> Void) -> some View {
        if let sync { modifier(HostSyncReviewPresenter(sync: sync, drafts: drafts, onApply: onApply)) } else { self }
    }
}

private struct HostSyncReviewPresenter: ViewModifier {
    @ObservedObject var sync: HostSync
    let drafts: (URL) -> [String: Data]
    let onApply: () -> Void
    /// Opens the list of host changes once Retrieve Changes has closed.
    @State private var showChanges: (() -> Void)?

    func body(content: Content) -> some View {
        content
            .sheet(item: $sync.review) { HostSyncReviewSheet(review: $0) }
            .background {
                Color.clear
                    .sheet(item: $sync.retrieval, onDismiss: {
                        showChanges?()
                        showChanges = nil
                    }) { retrieval in
                        RetrieveSheet(source: retrieval.source, worktree: retrieval.folder, root: retrieval.root, drafts: { drafts(retrieval.root) },
                                      hasKnownChanges: retrieval.hasKnownChanges,
                                      replace: retrieval.showChanges.map { show in { showChanges = show } }) { files, copiedAnyway, isCurrent in
                            onApply()
                            Task { await sync.noteRetrieved(files, copiedAnyway: copiedAnyway, isCurrent: isCurrent, for: retrieval.root, from: retrieval.host) }
                        }
                    }
                    .alert("Couldn’t Retrieve Changes", isPresented: Binding(get: { sync.retrievalProblem != nil }, set: { if !$0 { sync.retrievalProblem = nil } })) {
                        Button("OK") {}
                    } message: { Text(sync.retrievalProblem ?? "") }
            }
            .background {
                Color.clear
                    .alert("Remove the Synced Copy on \(sync.removal?.host.name ?? "the Host")?",
                           isPresented: Binding(get: { sync.removal != nil }, set: { if !$0 { sync.removal = nil } }), presenting: sync.removal) { removal in
                        Button(removal.folder.isDisposable ? "Remove" : "Remove Anyway", role: .destructive) { Task { await sync.confirm(removal) } }
                        Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
                    } message: { removal in Text(removal.message) }
            }
            .background {
                Color.clear
                    .alert("Couldn’t Bring Commits Here", isPresented: Binding(get: { sync.bringProblem != nil }, set: { if !$0 { sync.bringProblem = nil } })) {
                        Button("OK") {}
                    } message: { Text(sync.bringProblem ?? "") }
            }
            .background {
                Color.clear
                    .alert("Couldn’t Remove the Synced Copy", isPresented: Binding(get: { sync.removalProblem != nil }, set: { if !$0 { sync.removalProblem = nil } })) {
                        Button("OK") {}
                    } message: { Text(sync.removalProblem ?? "") }
            }
            .background {
                Color.clear
                    .alert("Couldn’t Move the Synced Copy", isPresented: Binding(get: { sync.moveProblem != nil }, set: { if !$0 { sync.moveProblem = nil } })) {
                        Button("OK") {}
                    } message: { Text(sync.moveProblem ?? "") }
            }
            .background {
                Color.clear
                    .alert(sync.worktreeQuestion?.title ?? "", isPresented: Binding(get: { sync.worktreeQuestion != nil }, set: { if !$0 { sync.worktreeQuestion?.finish(false) } }),
                           presenting: sync.worktreeQuestion) { question in
                        if question.kind.isDestructive {
                            Button(question.button, role: .destructive) { question.finish(.accepted) }
                            if let alternative = question.alternative { Button(alternative, role: .destructive) { question.finish(.alternative) } }
                            Button("Cancel", role: .cancel) { question.finish(.declined) }.keyboardShortcut(.defaultAction)
                        } else {
                            Button(question.button) { question.finish(.accepted) }.keyboardShortcut(.defaultAction)
                            if let alternative = question.alternative { Button(alternative) { question.finish(.alternative) } }
                            Button("Cancel", role: .cancel) { question.finish(.declined) }
                        }
                    } message: { Text($0.message) }
            }
            .background {
                Color.clear
                    .alert(sync.worktreeNaming?.title ?? "", isPresented: Binding(get: { sync.worktreeNaming != nil }, set: { if !$0 { sync.worktreeNaming?.finish(false) } }),
                           presenting: sync.worktreeNaming) { question in
                        TextField("Branch name", text: $sync.worktreeName)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                        Button(question.button) { question.finish(.accepted) }.keyboardShortcut(.defaultAction)
                        Button("Cancel", role: .cancel) { question.finish(.declined) }
                    } message: { Text($0.message) }
            }
            .background {
                Color.clear
                    .alert("Couldn’t Change the Worktree", isPresented: Binding(get: { sync.worktreeProblem != nil }, set: { if !$0 { sync.worktreeProblem = nil } })) {
                        Button("OK") {}
                    } message: { Text(sync.worktreeProblem ?? "") }
            }
            .background {
                Color.clear
                    .alert(sync.worktreeNotice?.title ?? "", isPresented: Binding(get: { sync.worktreeNotice != nil }, set: { if !$0 { sync.worktreeNotice = nil } }),
                           presenting: sync.worktreeNotice) { _ in
                        Button("OK") {}
                    } message: { Text($0.message) }
            }
    }
}

struct HostSyncReviewSheet: View {
    @ObservedObject var review: HostSyncReview

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            content
            HStack {
                if case .hostChanges = review.kind, let retrieve = review.retrieve {
                    Button("Retrieve Changes…") {
                        review.finish(false)
                        retrieve()
                    }
                }
                Spacer()
                Button(cancelTitle, role: .cancel) { review.finish(false) }.keyboardShortcut(.cancelAction)
                if case .hostChanges(let changes, _, let isPaused) = review.kind {
                    if review.task != nil, !isPaused, review.replacement == nil {
                        Button(review.isChat ? "Send with Host Versions" : "Run with Host Versions") { review.finish(true) }.keyboardShortcut(.defaultAction)
                    } else {
                        // Never the default: Return shouldn't discard work.
                        Button(replaceTitle(changes), role: .destructive) { review.finish(true) }
                            .buttonStyle(.borderedProminent).tint(.red).disabled(review.replacement == nil)
                    }
                } else {
                    Button(actionTitle) { review.finish(true) }.keyboardShortcut(.defaultAction).disabled(!canContinue)
                }
            }
        }
        .font(.callout)
        .padding(20)
        #if os(macOS)
        .frame(width: 560)
        #else
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(PaneColors.canvasBackground)
        #endif
        .onDisappear { review.finish(false) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("PreHostSyncReviewSheet")
    }

    private var title: String {
        switch review.kind {
        case .initialize(let folder): "\(folder.lastPathComponent) Isn’t a Git Repository"
        case .approve(let preview, _): "Keep \(preview.root.lastPathComponent) Synced to \(review.host)?"
        case .approveCommits(let preview): "Send \(preview.root.lastPathComponent)’s Commits to \(review.host)?"
        case .files: "New Files Not Sent to \(review.host)"
        case .hostChanges: "Files Changed on \(review.host)"
        case .move: "Move the Synced Copy on \(review.host)"
        }
    }

    private var cancelTitle: String {
        if case .hostChanges = review.kind { return review.task == nil ? "Keep Host Changes" : "Cancel" }
        return "Cancel"
    }

    private var actionTitle: String {
        switch review.kind {
        case .initialize: "Initialize Git"
        case .approve: "Sync"
        case .approveCommits: "Create Worktree"
        case .files where review.isChat: review.selected.isEmpty ? "Skip and Send" : "Sync Selected and Send"
        case .files where review.task != nil: review.selected.isEmpty ? "Skip and Run" : "Send Selected and Run"
        case .files: "Allow Selected"
        case .hostChanges: ""
        case .move: "Move"
        }
    }

    private func replaceTitle(_ changes: HostChanges) -> String {
        if review.replacesEverything { return "Replace Synced Copy with Local" }
        return review.selected.count > 1 ? "Replace \(review.selected.count) Files with Local" : "Replace with Local"
    }

    private var canContinue: Bool {
        if case .files = review.kind, review.task == nil { return !review.selected.isEmpty }
        if case .approve = review.kind { return review.chosenFolder != nil }
        if case .approveCommits = review.kind { return review.chosenFolder != nil }
        if case .move(let path, let typed) = review.kind { return review.chosenFolder.map { $0 != path && $0 != typed } ?? false }
        return true
    }

    @ViewBuilder private var content: some View {
        switch review.kind {
        case .initialize:
            text("Hosts get Git copies of a project, never folders. Initialize Git here to continue. Nothing is committed.")
        case .approve(let preview, let summary): approval(preview, summary)
        case .approveCommits(let preview): commitsApproval(preview)
        case .move(let path, _): move(from: path)
        case .files(let files):
            text(review.task.map { "“\($0)” won’t see these files unless you allow them. Selected files keep syncing as they change. You can allow skipped files later under Synced Copy in the location button’s menu." }
                 ?? "Allowed files are sent from now on, as they change.")
            FilePicks(review: review, files: files)
        case .hostChanges(let changes, let path, let isPaused):
            text(changes.summary + (isPaused ? " Sync is paused, and nothing was changed there." : " Everything else is synced.")
                 + (review.task.map { isPaused ? " “\($0)” didn’t start." : " “\($0)” would run with the host’s versions of these files." } ?? ""))
            if changes.needsWholeReplacement {
                if !changes.files.isEmpty { PathList(rows: changes.files.map { ($0.path, $0.isConflict ? "changed on both sides" : "") }) }
            } else {
                HostFilePicks(review: review, files: changes.files)
            }
            if changes.count > changes.files.count { text("And \(changes.count - changes.files.count) more. Selecting every file listed includes them.") }
            if changes.commits != nil { text("To keep those commits, cancel and choose Bring Commits Here in Changes or the location button’s menu.") }
            text(changes.needsWholeReplacement
                 ? "Replacing makes the synced copy match this device. The host’s edits, new files and any unbranched commits are lost. Ignored files stay, except where this device sends a file with the same path."
                 : "Retrieve Changes brings the host’s versions here. Replacing the selected files discards the host’s versions; files that aren’t on this device are deleted there.")
            Text(path).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }

    @ViewBuilder private func move(from path: String) -> some View {
        text("Everything in it goes along, including edits made there and build caches. Nothing is sent again. Some build tools remember full paths and may need a clean build.")
        VStack(alignment: .leading, spacing: 6) {
            Text("Now at").fontWeight(.medium)
            Text(path).font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
        }
        folderChoice
    }

    @ViewBuilder private func approval(_ preview: GitTransfer.Preview, _ summary: GitTransfer.Summary) -> some View {
        text(Self.syncedCopyExplanation(on: review.host) + " "
             + "Changes made on the host never come back by themselves.")
        folderChoice
        text(history(preview, summary) + " Tracked changes, staged files and future commits sync automatically, even if they contain secrets. Ignored untracked files and .pre stay private. Your branches, index and remotes stay as they are.")
        ForEach(summary.warnings(for: preview), id: \.self) { warning in
            Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
        if !preview.untracked.isEmpty {
            text("Choose untracked files to sync now and as they change.")
            FilePicks(review: review, files: preview.untracked)
        }
    }

    @ViewBuilder private func commitsApproval(_ preview: GitTransfer.CommitPreview) -> some View {
        text("A worktree is a separate folder on \(review.host) with its own branch, starting from your latest commit on \(preview.branch). Uncommitted edits stay on this device, and later saves aren’t sent to it.")
        folderChoice
        text("Worktrees go beside this folder. The folder itself is for a synced copy of your files, which isn’t made until you use one and agree to it.")
        text("Sends \(preview.commits == 1 ? "1 commit" : "\(preview.commits) commits")\(preview.unpushed > 0 && preview.hasRemotes ? ", \(preview.unpushed) not pushed" : ""), and new commits when you create more worktrees.")
        ForEach(GitTransfer.Summary(commits: preview.commits, unpushed: preview.unpushed, hasRemotes: preview.hasRemotes, changedFiles: 0, externalLinks: [])
            .warnings(isOnlyPartOf: preview.isOnlyPartOfRepository ? preview.workspace.lastPathComponent : nil), id: \.self) { warning in
            Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
    }

    private static func syncedCopyExplanation(on host: String) -> String {
        "Tasks, terminals and chats on \(host) run in a synced copy: a folder there that follows your saved files. Pre updates it as you save while connected, before each task or chat message and when you open a terminal, without asking again."
    }

    private var folderTitle: String {
        if case .move = review.kind { return "Move to" }
        return review.asksForLocation ? "Keep synced copies on \(review.host) in" : "Folder on \(review.host)"
    }

    private var folderChoice: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(folderTitle).fontWeight(.medium)
            folderField("Folder", $review.folder, prompt: "~/synced", id: "PreSyncedFolderField")
            if review.asksForLocation {
                text("Every project you sync to \(review.host) gets a folder here. You can change it in Settings › Hosts.")
                Text("Folder name").fontWeight(.medium).padding(.top, 6)
                folderField("Folder name", $review.folderName, prompt: "", id: "PreSyncedFolderNameField")
                if let folder = review.chosenFolder { text("Syncs to \(folder) on \(review.host).") }
            }
            if let problem = review.folderProblem {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            Label(HostSync.folderWarning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func folderField(_ title: String, _ value: Binding<String>, prompt: String, id: String) -> some View {
        TextField(title, text: value, prompt: Text(prompt))
            #if os(iOS)
            .textFieldStyle(.plain)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .paneInputSurface()
            .textInputAutocapitalization(.never)
            #else
            .textFieldStyle(.roundedBorder)
            #endif
            .labelsHidden()
            .autocorrectionDisabled()
            .accessibilityIdentifier(id)
    }

    private func history(_ preview: GitTransfer.Preview, _ summary: GitTransfer.Summary) -> String {
        let changed = summary.changedFiles
        let commits = summary.commits == 0 ? "no commits yet"
            : (summary.commits == 1 ? "1 commit" : "\(summary.commits) commits") + (summary.unpushed > 0 && summary.hasRemotes ? ", \(summary.unpushed) not pushed" : "")
        return "Sends \(preview.branch ?? "a detached HEAD") (\(commits)) with \(changed == 0 ? "no uncommitted changes" : changed == 1 ? "1 changed file" : "\(changed) changed files")."
    }

    private func text(_ string: String) -> some View {
        Text(string).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// Untracked files to send or not, none chosen at first.
private struct FilePicks: View {
    @ObservedObject var review: HostSyncReview
    let files: [String]

    /// What Select All picks: secrets are chosen one by one.
    private var ordinary: [String] { files.filter { !GitTransfer.looksSecret($0) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if ordinary.count > 1 {
                let all = review.selected.isSuperset(of: ordinary)
                Button(all ? "Select None" : "Select All") { if all { review.selected = [] } else { review.selected.formUnion(ordinary) } }
                    .buttonStyle(.borderless)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(files, id: \.self) { path in
                        Toggle(isOn: Binding(get: { review.selected.contains(path) },
                                             set: { if $0 { review.selected.insert(path) } else { review.selected.remove(path) } })) {
                            HStack(spacing: 6) {
                                Text(path).lineLimit(1).truncationMode(.middle)
                                if GitTransfer.looksSecret(path) {
                                    Label("may hold a secret", systemImage: "key").font(.caption).foregroundStyle(.orange).fixedSize()
                                }
                            }
                        }
                        #if os(macOS)
                        .toggleStyle(.checkbox)
                        #endif
                    }
                }
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: listHeight(files.count))
            .padding(.horizontal, -20)
        }
    }
}

/// Files changed on the host, to replace or not. None is chosen at first.
private struct HostFilePicks: View {
    @ObservedObject var review: HostSyncReview
    let files: [HostFile]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if files.count > 1 {
                Button(review.replacesEverything ? "Select None" : "Select All") {
                    review.selected = review.replacesEverything ? [] : Set(files.map(\.path))
                }
                .buttonStyle(.borderless)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(files) { file in
                        Toggle(isOn: Binding(get: { review.selected.contains(file.path) },
                                             set: { if $0 { review.selected.insert(file.path) } else { review.selected.remove(file.path) } })) {
                            HStack(spacing: 8) {
                                Text(file.path).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 0)
                                if file.isConflict { Text("changed on both sides").font(.caption).foregroundStyle(.orange).fixedSize() }
                            }
                        }
                        #if os(macOS)
                        .toggleStyle(.checkbox)
                        #endif
                    }
                }
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: listHeight(files.count))
            .padding(.horizontal, -20)
        }
    }
}

private struct PathList: View {
    let rows: [(path: String, detail: String)]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 8) {
                        Text(row.path).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                        Text(row.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 20)
            .textSelection(.enabled)
        }
        .frame(height: listHeight(rows.count))
        .padding(.horizontal, -20)
    }
}

/// Tall enough for a few files without leaving a gap below them.
private func listHeight(_ count: Int) -> CGFloat {
    #if os(macOS)
    min(CGFloat(count) * 22, 220)
    #else
    min(CGFloat(count) * 40, 320)
    #endif
}

/// The host menu's sync items: how the synced folder stands, Update Synced Copy and files held back.
public struct HostSyncMenu: View {
    @ObservedObject var sync: HostSync
    let root: URL
    let host: ExecutionHostProfile
    /// The menu around this one already offers what the last sync found.
    let omitsKnownChanges: Bool
    let syncNow: () -> Void
    let showChanges: () -> Void
    let reviewFiles: () -> Void

    public init(sync: HostSync, root: URL, host: ExecutionHostProfile, omitsKnownChanges: Bool = false, syncNow: @escaping () -> Void,
                showChanges: @escaping () -> Void, reviewFiles: @escaping () -> Void) {
        self.sync = sync
        self.root = root
        self.host = host
        self.omitsKnownChanges = omitsKnownChanges
        self.syncNow = syncNow
        self.showChanges = showChanges
        self.reviewFiles = reviewFiles
    }

    public var body: some View {
        let record = sync.record(root: root, host: host.id)
        let busy = sync.activity[host.id]
        Section {
            Text(busy ?? Self.state(record))
            Button(record.pending == nil ? "Update Synced Copy" : "Review and Update Synced Copy…", action: syncNow).disabled(busy != nil)
            if record.synced != nil, !(omitsKnownChanges && record.changes != nil) {
                Button(Self.retrieveTitle(record)) { Task { await sync.retrieve(root, from: host, showChanges: showChanges) } }.disabled(busy != nil)
            }
            if !record.held.isEmpty {
                Button(record.held.count == 1 ? "1 File Not Sent…" : "\(record.held.count) Files Not Sent…", action: reviewFiles).disabled(busy != nil)
            }
            #if os(iOS)
            if record.approved {
                Toggle("Pause Syncing",
                       isOn: Binding(get: { record.pausesSaves == true }, set: { sync.setPaused($0, for: root, on: host) }))
            }
            #endif
        }
        if record.synced != nil {
            Section {
                Button("Move Synced Copy…") { Task { await sync.move(root, on: host) } }.disabled(busy != nil)
                Button("Remove Synced Copy…", role: .destructive) { Task { await sync.askToRemove(root, from: host) } }.disabled(busy != nil)
            }
        }
    }

    /// Counts what the last sync found. There may be more since, so it's offered without any too.
    static func retrieveTitle(_ record: HostSyncRecord, from host: String? = nil) -> String {
        let source = host.map { " from \($0)" } ?? ""
        return switch record.changes?.retrievableCount ?? 0 {
        case 0: "Retrieve Changes\(source)…"
        case 1: "Retrieve 1 Changed File\(source)…"
        case let count: "Retrieve \(count) Changed Files\(source)…"
        }
    }

    public static func state(_ record: HostSyncRecord) -> String {
        if let pending = record.pending { return pending }
        guard let synced = record.synced else { return "Synced copy: not synced yet" }
        let time = Calendar.current.isDateInToday(synced) ? synced.formatted(date: .omitted, time: .shortened)
            : synced.formatted(date: .abbreviated, time: .shortened)
        return record.pausesSaves == true ? "Syncing paused, last updated \(time)" : "Synced copy: updated \(time)"
    }
}
