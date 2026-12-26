import EditorCore
import PreWorkspaceUI
import SwiftUI

extension WorkspaceWindowModel {
    var branchChangesContext: BranchChangesContext {
        BranchChangesContext(git: git, service: gitService, revision: gitRevision,
                             pullRequestBase: gitHub.branch == git?.status.branch ? gitHub.pullRequest?.baseRefName : nil,
                             defaultBranch: configuredDefaultBranch)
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
        let base = model.git.flatMap { state.base(for: $0.status.branch) }
        VStack(spacing: 0) {
            BranchDiffCaption(base: base)
            Divider()
            DiffPatchView(
                document: content.splitDocument,
                unifiedText: content.text,
                entryID: entry.id,
                title: "Find in Diff",
                window: model
            )
        }
        .task(id: state.patchKey(model.branchChangesContext)) {
            guard content.loadedKey != state.patchKey(model.branchChangesContext) else { return }
            guard let patch = await state.patchText(for: entry.title, model.branchChangesContext) else { return }
            content.loadedKey = state.patchKey(model.branchChangesContext)
            content.text = GitColors.patch(patch)
            content.splitDocument = SplitDiffDocument.parse(patch)
        }
        .id(entry.id)
    }
}
