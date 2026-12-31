import EditorCore
import PreCore
import PreHostClient
import PreWorkspaceUI
import SwiftUI

extension View {
    /// Shows what `sync` needs answered before it can go on, what it has to say, and Manage Host Worktrees.
    @ViewBuilder public func hostBranchSync(_ sync: HostBranchSync?) -> some View {
        if let sync { modifier(HostBranchPresenter(sync: sync)) } else { self }
    }
}

private struct HostBranchPresenter: ViewModifier {
    @ObservedObject var sync: HostBranchSync

    func body(content: Content) -> some View {
        content
            // An open sheet has to show them itself.
            .modifier(HostBranchQuestions(sync: sync, isActive: sync.management == nil))
            .background {
                Color.clear.sheet(item: $sync.management) { HostWorktreesSheet(sync: sync, management: $0) }
            }
    }
}

struct HostBranchQuestions: ViewModifier {
    @ObservedObject var sync: HostBranchSync
    let isActive: Bool

    func body(content: Content) -> some View {
        content
            .sheet(item: Binding(get: { isActive ? sync.review : nil }, set: { if $0 == nil { decline(sync.review) } })) { HostBranchReviewSheet(review: $0) }
            .background {
                Color.clear
                    .alert(sync.question?.title ?? "", isPresented: Binding(get: { isActive && sync.question != nil }, set: { if !$0 { decline(sync.question) } }),
                           presenting: sync.question) { question in
                        Button(question.button, role: question.isDestructive ? .destructive : nil) { question.finish(.accepted) }
                            // Return shouldn't discard work.
                            .keyboardShortcut(question.isDestructive ? nil : .defaultAction)
                        if let alternative = question.alternative {
                            Button(alternative, role: question.isAlternativeDestructive ? .destructive : nil) { question.finish(.alternative) }
                        }
                        Button(question.cancel, role: .cancel) { question.finish(.declined) }
                    } message: { Text($0.message) }
            }
            .background {
                Color.clear
                    .alert(sync.notice?.title ?? "", isPresented: Binding(get: { isActive && sync.notice != nil }, set: { if !$0 { sync.notice = nil } }),
                           presenting: sync.notice) { _ in
                        Button("OK") {}
                    } message: { Text($0.message) }
            }
    }

    /// After the button that closed it, whose answer counts.
    private func decline(_ review: HostBranchReview?) { Task { review?.finish(nil) } }
    private func decline(_ question: HostBranchQuestion?) { Task { question?.finish(.declined) } }
}

struct HostBranchReviewSheet: View {
    @ObservedObject var review: HostBranchReview

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            content
            if let problem = review.problem {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if let output = review.output, !output.isEmpty { CommitOutput(text: output) }
            // The divergence choices are in a column with what each does.
            if case .diverged = review.kind {
                HStack {
                    Spacer()
                    cancel
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        cancel
                        Spacer()
                        buttons
                    }
                    VStack(alignment: .trailing, spacing: 8) {
                        buttons
                        cancel
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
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
        .onDisappear { review.finish(nil) }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("PreHostBranchReviewSheet")
    }

    private var cancel: some View {
        Button("Cancel", role: .cancel) { review.finish(nil) }.keyboardShortcut(.cancelAction)
    }

    /// The preferred answer last, where the default button goes.
    private var buttons: some View {
        ForEach(Array(review.offers.reversed()), id: \.self) { answer in
            Button(label(answer)) { review.finish(answer) }
                .keyboardShortcut(answer == review.offers.first ? .defaultAction : nil)
                .disabled(!review.canChoose(answer))
        }
    }

    private func label(_ answer: HostBranchReview.Answer) -> String {
        switch answer {
        case .approve: "Allow and \(review.work.verb)"
        case .undoCommit: "Undo Commit"
        case .keepCommit: "Keep Commit"
        case .commitOnHost: "Commit on Host"
        case .runAsItIs: "\(review.work.verb) There as It Is"
        case .commitAndRun: "Commit & \(review.work.verb)"
        case .moveAndRun: "Move & \(review.work.verb)"
        case .runCommitted: "\(review.work.verb) Committed State"
        case .mergeHostIntoLocal: "Merge Host into Local"
        case .mergeLocalIntoHost: "Merge Local into Host"
        case .resetHost: "Reset Host to Local…"
        }
    }

    private var title: String {
        switch review.kind {
        case .approve(let preview): "Send \(review.projectName ?? preview.root.lastPathComponent)’s Git History to \(review.host)?"
        case .hookAdditions: "Check the Last Commit on \(review.host)"
        case .localCommits(let commits, _, _): "\(commits.count == 1 ? "Your Latest Commit Isn’t" : "Your Latest \(commits.count) Commits Aren’t") on \(review.host)"
        case .diverged: "“\(review.branch)” Has New Commits on Both Sides"
        case .localEdits: "“\(review.branch)” Has Uncommitted Edits Here"
        }
    }

    /// "“Build” would run", for what happens with each choice.
    private var waiting: String {
        switch review.work {
        case .task(let name): "“\(name)”"
        case .chat: "The message"
        case .terminal: "The terminal"
        case .merge: "The merge"
        case .move: "The move"
        case .change: "The change"
        }
    }

    @ViewBuilder private var content: some View {
        switch review.kind {
        case .approve(let preview): approval(preview)
        case .hookAdditions(let additions):
            HookAdditionsNote(additions: additions, detail: "Undo Commit keeps every edit there, so you can check them and commit again. Keep Commit brings the commit to this device.")
        case .localCommits(let commits, let hold, let changes):
            text("\(HostBranchSync.explanation(hold)) \(commits.count == 1 ? "This commit from this device" : "These commits from this device") can’t go there now:")
            HostBranchLines(rows: commits)
            if let changes {
                text("Commit there first, and Pre then combines both sides. Or go on without \(commits.count == 1 ? "the commit" : "the commits") above.")
                heading("\(changes.count == 1 ? "1 uncommitted file" : "\(changes.count) uncommitted files") on \(review.host)")
                HostBranchLines(rows: changes.entries.map { "\($0.code)  \($0.path)" })
                commitFields("Commit message for \(review.host)")
                if review.signsHere { text("Commits here are signed. This one won’t be, as it’s made on \(review.host).") }
            } else {
                text("\(waiting) can start there without \(commits.count == 1 ? "it" : "them").")
            }
        case .diverged(let standing, let isHostClean, let canMergeHere, _): divergence(standing, isHostClean, canMergeHere)
        case .localEdits(let edits, let problem, let moves):
            text(moves ? "\(waiting) won’t see these edits unless they’re on \(review.host). Moving them there takes them from this device and leaves them uncommitted."
                 : "Only commits go to \(review.host). \(waiting) won’t see these edits unless you commit them.")
            HostBranchLines(rows: edits.map(\.path))
            if let problem { text(problem) } else if !moves { commitFields("Commit message for all of them") }
        }
    }

    private func commitFields(_ prompt: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Commit message", text: $review.message, prompt: Text(prompt), axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...6)
                .labelsHidden()
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .paneInputSurface()
                .accessibilityIdentifier("PreHostBranchMessage")
            HStack(spacing: 20) {
                Toggle("Sign Off", isOn: $review.signsOff)
                Toggle("Skip Hooks", isOn: $review.skipsHooks)
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .fixedSize()
        }
    }

    @ViewBuilder private func approval(_ preview: GitTransfer.CommitPreview) -> some View {
        text("Work on \(review.host) runs in a worktree: a folder there with your branch at its latest commit. Only commits go there. Uncommitted edits stay on this device until you move them.")
        VStack(alignment: .leading, spacing: 6) {
            if let options = review.options, !options.matches.isEmpty {
                heading("Project on \(review.host)")
                Picker("Project", selection: $review.project) {
                    ForEach(options.matches, id: \.id) { Text($0.folder).tag(Optional($0.id)) }
                    Text("Use a Separate Folder").tag(Identity<Workspace>?.none)
                }
                .labelsHidden()
                #if os(macOS)
                .pickerStyle(.radioGroup)
                #endif
                .accessibilityIdentifier("PreHostBranchProject")
                text(review.project == nil ? "This copy gets worktrees of its own there, as a fork would."
                    : "A project with the same first commit is already there, probably this one from another device. Both devices can then use the same host checkout for a branch.")
            }
            if !review.isFolderFixed {
                heading("Project folder on \(review.host)")
                HostFolderField(folder: $review.folder)
                    .accessibilityIdentifier("PreHostBranchFolder")
                text("Each branch you use there gets a folder in it.\(review.project == nil ? "" : " A change applies to your other devices too.")")
            }
        }
        text("Sends \(preview.commits == 1 ? "1 commit" : "\(preview.commits) commits")\(preview.unpushed > 0 && preview.hasRemotes ? ", \(preview.unpushed) not pushed" : ""). New commits go there before each run, without asking again.")
        ForEach(preview.warnings, id: \.self) { warning in
            Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func divergence(_ standing: HostBranchStanding, _ isHostClean: Bool, _ canMergeHere: Bool) -> some View {
        text("\(waiting) waits until you choose how to combine them. Nothing was changed on either side.")
        heading("Only on this device")
        HostBranchLines(rows: standing.localCommits)
        heading("Only on \(review.host)")
        HostBranchLines(rows: standing.hostCommits)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(review.offers, id: \.self) { answer in
                VStack(alignment: .leading, spacing: 3) {
                    Button(label(answer), role: answer == .resetHost ? .destructive : nil) { review.finish(answer) }
                        .buttonStyle(.bordered)
                        .disabled(!review.canChoose(answer))
                    Text(effect(answer, isHostClean, canMergeHere)).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func effect(_ answer: HostBranchReview.Answer, _ isHostClean: Bool, _ canMergeHere: Bool) -> String {
        switch answer {
        case .mergeHostIntoLocal: canMergeHere ? "Merges here, and the result goes to \(review.host)." : "Switch to “\(review.branch)” on this device to merge here."
        case .mergeLocalIntoHost: isHostClean ? "Merges on \(review.host), and the result comes here. A chat there can resolve conflicts." : "Commit the uncommitted files on \(review.host) in Changes first."
        default: "Discards the commits and uncommitted files that are only on \(review.host). Asks first."
        }
    }

    private func heading(_ string: String) -> some View { Text(string).fontWeight(.medium) }

    private func text(_ string: String) -> some View {
        Text(string).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// Commits or files, one a line, in a list as tall as it needs up to a limit.
private struct HostBranchLines: View {
    let rows: [String]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(Array(rows.enumerated()), id: \.offset) { Text($1).lineLimit(1).truncationMode(.middle) }
            }
            .padding(.horizontal, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
        }
        .frame(height: min(CGFloat(rows.count) * 21, 126))
        .padding(.horizontal, -20)
    }
}

/// A folder on a host, typed.
struct HostFolderField: View {
    @Binding var folder: String

    var body: some View {
        TextField("Folder", text: $folder, prompt: Text("~/worktrees"))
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
    }
}

/// A host folder with a button that asks for another.
struct HostFolderRow: View {
    let label: String
    let folder: String
    /// What a change does.
    let message: String
    let change: (String) -> Void
    @State private var isChanging = false
    @State private var typed = ""

    var body: some View {
        LabeledContent(label) {
            HStack {
                Text(folder).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                Button("Change…") {
                    typed = folder
                    isChanging = true
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Change \(label)")
            }
        }
        .alert(label, isPresented: $isChanging) {
            TextField("Folder", text: $typed)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif
                .autocorrectionDisabled()
            Button("Change") { if let folder = ExecutionHostList.folder(typed) { change(folder) } }
                .disabled(ExecutionHostList.folder(typed) == nil)
            Button("Cancel", role: .cancel) {}
        } message: { Text(message) }
    }
}
