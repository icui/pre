import EditorCore
import PreHostUI
import PreWorkspaceUI
import SwiftUI

extension WorkspaceWindowModel {
    var branchChangesContext: BranchChangesContext {
        BranchChangesContext(git: git, service: gitService, revision: gitRevision,
                             pullRequestBase: gitHub.branch == git?.status.branch ? gitHub.pullRequest?.baseRefName : nil,
                             defaultBranch: configuredDefaultBranch,
                             targets: { [weak self] in self?.branchTarget($0) })
    }

    private func branchTarget(_ worktree: String) -> BranchChangesTarget? {
        git.flatMap { hostSync.branchTarget(worktree, root: $0.root) }
    }
}

/// One file's combined diff over the branch's commits, read-only.
struct BranchFileDiffView: View {
    let entry: SmartEntry
    @ObservedObject var model: WorkspaceWindowModel
    @ObservedObject var state: BranchChangesState
    @StateObject private var content: PatchContent

    init(entry: SmartEntry, model: WorkspaceWindowModel, state: BranchChangesState) {
        self.entry = entry
        self.model = model
        self.state = state
        _content = StateObject(wrappedValue: model.patchContent(for: "branch:" + entry.id, entryID: entry.id))
    }

    var body: some View {
        let context = model.branchChangesContext.showing(SmartEntry.branchDiffWorktree(entry.id))
        let base = state.base(for: context.branch)
        VStack(spacing: 0) {
            BranchDiffCaption(base: base, context: context)
            Divider()
            DiffPatchView(
                document: content.splitDocument,
                unifiedText: content.text,
                entryID: entry.id,
                title: "Find in Diff",
                window: model
            )
        }
        .task(id: state.patchKey(context)) {
            guard content.loadedKey != state.patchKey(context) else { return }
            guard let patch = await state.patchText(for: entry.title, context) else { return }
            content.loadedKey = state.patchKey(context)
            content.text = GitColors.patch(patch)
            content.splitDocument = SplitDiffDocument.parse(patch)
        }
        .id(entry.id)
    }
}
