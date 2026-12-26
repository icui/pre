import EditorCore
import PreWorkspaceUI
import SwiftUI

@MainActor
final class DirectRunReview: ObservableObject {
    weak var window: WorkspaceWindowModel?
    @Published var comparison: DirectComparison?
    @Published var review: RunReview?
    @Published var request: RunRevertRequest?
    @Published var issue: String?
    @Published var isChecking = false

    var isVisible: Bool {
        comparison != nil
            || review?.changes.isEmpty == false
            || review?.isTruncated == true
            || review?.changesUnavailable == true
    }

    func check() {
        guard let comparison, !isChecking else { return }
        isChecking = true
        Task {
            let result = await comparison.review()
            if self.comparison === comparison { self.review = result }
            self.isChecking = false
        }
    }

    func finish() {
        guard let comparison else { return }
        self.comparison = nil
        isChecking = true
        Task {
            review = await comparison.review()
            isChecking = false
        }
    }

    func show(_ change: RunFileChange) {
        guard let root = window?.mainFolder else { return }
        issue = nil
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

struct DirectReviewHeaderButton: View {
    @ObservedObject var model: DirectRunReview

    @MainActor
    private final class PopoverState: ObservableObject {
        @Published var isPresented = false
    }

    @StateObject private var popover = PopoverState()

    var body: some View {
        if model.isVisible {
            let count = model.review?.changes.count ?? 0
            let helpText: String = if count > 0 {
                count == 1 ? "1 Changed File" : "\(count) Changed Files"
            } else if model.comparison != nil {
                "Check Changes"
            } else {
                "Changed Files"
            }
            Button {
                popover.isPresented.toggle()
                if popover.isPresented, model.comparison != nil {
                    model.check()
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "plusminus.circle")
                    if count > 0 {
                        Text("\(count)").font(.callout).monospacedDigit()
                    }
                }
            }
            .buttonStyle(FlatToolbarButtonStyle(isSelected: popover.isPresented, flexibleWidth: count > 0))
            .fixedSize()
            .help(helpText)
            .accessibilityLabel(helpText)
            .accessibilityIdentifier("PreDirectReviewButton")
            .popover(isPresented: $popover.isPresented, arrowEdge: .bottom) {
                DirectReviewPopover(model: model) {
                    popover.isPresented = false
                }
            }
            .sheet(item: $model.request, onDismiss: {
                if model.issue != nil { popover.isPresented = true }
            }) { request in
                RunRevertSheet(request: request) { model.revert(request, choices: $0) }
            }
        }
    }
}

private struct DirectReviewPopover: View {
    @ObservedObject var model: DirectRunReview
    let dismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Changed Files").font(.headline)
                Spacer()
                if model.isChecking {
                    ProgressView().controlSize(.small)
                        // The refresh button's size, so the popover doesn't jump when a check ends.
                        .frame(width: 32, height: 28)
                } else if model.comparison != nil {
                    Button {
                        model.check()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(FlatToolbarButtonStyle())
                    .help("Check Changes")
                    .accessibilityLabel("Check Changes")
                }
            }
            .padding(.horizontal, 14)
            if let review = model.review {
                if review.changes.isEmpty {
                    Text("No changed files.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 14)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(review.changes) { change in
                                HStack(spacing: 8) {
                                    Text(change.path)
                                        .font(.callout)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .help(change.path)
                                    Spacer(minLength: 4)
                                    if review.revertedPaths.contains(change.path) {
                                        Text("Reverted")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    } else {
                                        Button("Revert…") {
                                            dismiss()
                                            model.show(change)
                                        }
                                        .controlSize(.small)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                    }
                    .frame(maxHeight: 240)
                    .fixedSize(horizontal: false, vertical: true)
                }
                if review.changesUnavailable || review.isTruncated {
                    Text("Some changes unavailable.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 14)
                }
            } else if model.isChecking {
                Text("Checking for changes…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 14)
            }
            if let issue = model.issue {
                Text(issue)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 14)
            }
        }
        .padding(.vertical, 14)
        .frame(width: 320, alignment: .leading)
    }
}
