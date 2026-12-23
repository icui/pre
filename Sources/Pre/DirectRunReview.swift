import EditorCore
import SwiftUI

@MainActor
final class DirectRunReview: ObservableObject {
    weak var window: WorkspaceWindowModel?
    @Published var comparison: DirectComparison?
    @Published var review: RunReview?
    @Published var request: RunRevertRequest?
    @Published var issue: String?

    func finish() {
        guard let comparison else { return }
        self.comparison = nil
        Task { review = await comparison.review() }
    }

    func show(_ change: RunFileChange) {
        guard let root = window?.mainFolder else { return }
        let plan: RunRevertPlan = window?.unsavedDrafts(in: root)[change.path] != nil
            ? .init(path: change.path, unavailable: "Save your edits first.")
            : .make(for: change, root: root)
        request = RunRevertRequest(plans: [plan], changes: [change])
    }

    func revert(_ request: RunRevertRequest, choices: [String: [MergeSide]]) {
        guard let root = window?.mainFolder, let plan = request.plans.first else { return }
        do {
            guard window?.unsavedDrafts(in: root)[plan.path] == nil else { throw RunRevertPlan.ApplyError.changedSincePlanned }
            try plan.apply(choosing: choices[plan.path] ?? [], root: root)
            review?.revertedPaths.insert(plan.path)
            issue = nil
        } catch { issue = "Couldn’t revert \(plan.path). Check your edits and try again." }
    }
}

private struct DirectReviewBarContent: View {
    @ObservedObject var model: DirectRunReview

    var body: some View {
        HStack {
            if let comparison = model.comparison {
                Button("Check Changes") {
                    Task {
                        let review = await comparison.review()
                        if model.comparison === comparison { model.review = review }
                    }
                }
            }
            if let review = model.review {
                Menu("Changed Files (\(review.changes.count))") {
                    ForEach(review.changes) { change in
                        Button("Revert \(change.path)…") { model.show(change) }
                            .disabled(review.revertedPaths.contains(change.path))
                    }
                }.disabled(review.changes.isEmpty)
                if review.changesUnavailable || review.isTruncated { Text("Some changes unavailable") }
            }
            if let issue = model.issue { Text(issue).foregroundStyle(.red) }
            Spacer()
        }
        .controlSize(.small)
        .padding(6)
        .sheet(item: $model.request) { request in
            RunRevertSheet(request: request) { model.revert(request, choices: $0) }
        }
    }
}

struct DirectReviewBar: View {
    @ObservedObject var model: DirectRunReview
    var body: some View {
        if model.comparison != nil || model.review?.changes.isEmpty == false || model.review?.isTruncated == true || model.review?.changesUnavailable == true {
            DirectReviewBarContent(model: model)
        }
    }
}
