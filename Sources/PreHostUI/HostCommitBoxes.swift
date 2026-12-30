import EditorCore
import PreCore
import PreHostClient
import PreWorkspaceUI
import SwiftUI

/// What the commit boxes on hosts read from their window.
@MainActor
public struct HostCommitContext {
    let repo: GitWorkspace
    /// A commit is being made on this device.
    let isCommittingHere: Bool
    let canPush: Bool
    let shortcutEnabled: Bool
    /// Without a commit box for the files here, ⌘Return goes to the synced copy's.
    let hasLocalBox: Bool
    let provider: any InterfaceIntelligenceProvider
    let draftsAutomatically: Bool
    /// The most to read from the host for a draft.
    let maxDraftBytes: Int

    public init(_ model: some GitChangesModel, repo: GitWorkspace, provider: any InterfaceIntelligenceProvider, maxDraftBytes: Int) {
        self.repo = repo
        isCommittingHere = model.isCommitting
        canPush = repo.pushArguments != nil && model.remoteAction == nil
        shortcutEnabled = model.commitShortcutEnabled
        hasLocalBox = repo.offersCommit(model.commitOptions)
        self.provider = provider
        draftsAutomatically = model.autoGenerateCommitMessageEnabled
        self.maxDraftBytes = maxDraftBytes
    }

    /// Why the branch here can't take a commit made on a host, or nil.
    var blocker: String? {
        if repo.operation != nil { return "Finish the merge, rebase or cherry-pick on this device first." }
        if repo.status.changes.contains(where: { $0.index != "." && $0.index != "?" }) {
            return "Commit or unstage your local staged changes first."
        }
        return nil
    }
}

/// Commits everything in a host's synced copy, then brings the commit to the branch here.
struct SyncedCommitBox: View {
    @ObservedObject var state: RemoteChangesState
    let context: RemoteChangesContext
    let commitContext: HostCommitContext
    let host: ExecutionHostProfile

    var body: some View {
        let key = state.suggestionKey(for: context.root), suggested = state.suggestedMessage(context)
        let typed = state.messages[host.id] ?? "", message = GitCommit.isBlank(typed) ? suggested ?? "" : typed
        let isBusy = state.isApplying || commitContext.isCommittingHere
        let isDisabled = isBusy || commitContext.blocker != nil || GitCommit.isBlank(message)
        CommitMessageBox(
            message: Binding(get: { state.messages[host.id] ?? "" }, set: { state.messages[host.id] = $0 }),
            draft: !commitContext.provider.availability().isAvailable ? nil : CommitMessageDraft(
                suggested: suggested, isBusy: state.isDrafting,
                unavailable: key != nil ? nil : state.isTruncated ? "Too many remote files to summarize" : "No changes to summarize",
                isDisabled: isBusy
            ) { state.draftMessage(context, asked: true) },
            isDisabled: isDisabled, optionsDisabled: isBusy, hostBox: "synced " + host.id.uuidString, isDefault: !commitContext.hasLocalBox,
            shortcutEnabled: commitContext.shortcutEnabled, identifier: "PreSyncedCommit"
        ) {
            commit(message, thenPush: false)
        } leading: {
            NoCommitScope()
        } options: {
            Toggle("Sign Off", isOn: $state.commitOptions.signOff)
            Toggle("Skip Hooks", isOn: $state.commitOptions.skipHooks)
            Divider()
            Button("Commit & Push") { commit(message, thenPush: true) }
                .disabled(isDisabled || !commitContext.canPush)
        } caption: {
            let count = state.changedCount == 1 ? "1 file" : "\(state.changedCount) files"
            Text(([commitContext.blocker ?? "Commits \(count) on \(host.name), then brings the commit here",
                   state.commitOptions.signOff ? "Signed off" : nil, state.commitOptions.skipHooks ? "Hooks skipped" : nil] as [String?])
                .compactMap { $0 }.joined(separator: " · "))
                .fixedSize(horizontal: false, vertical: true)
        }
        // Diffs opened or fetched since are enough for a draft.
        .task(id: key) { state.draftMessage(context, asked: false) }
        .onChange(of: GitCommit.isBlank(typed)) { state.draftMessage(context, asked: false) }
    }

    private func commit(_ message: String, thenPush: Bool) {
        Task { await state.commitOnHost(context, message: message, expectedHost: host.id, thenPush: thenPush) }
    }
}

/// Why the last commit on a host wasn't made, with what Git or a hook printed.
struct CommitFailureNote: View {
    let failure: String
    let output: String?
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(failure).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Dismiss", action: dismiss).buttonStyle(.borderless)
            }
            if let output { CommitOutput(text: output) }
        }
        .font(.caption)
    }
}

/// What's being done on a host, under its commit box.
struct HostCommitProgress: View {
    let text: String
    /// Stops a commit being made, while there is one.
    let cancel: (() -> Void)?

    var body: some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text(text)
            Spacer(minLength: 8)
            if let cancel {
                Button("Cancel Commit", action: cancel)
                    .buttonStyle(.borderless)
                    .help("Stop the commit and the hook it’s running")
                    .accessibilityIdentifier("PreHostCancelCommit")
            }
        }
    }
}
