#if os(iOS)
import EditorCore
import PreWorkspaceUI
import SwiftUI

struct IPadPlan: View {
    let root: URL
    @Environment(\.dismiss) private var dismiss
    @State private var plan: PlanDocument?
    @State private var proposals: [PlanProposal] = []
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            List {
                if let failure {
                    Text(failure).foregroundStyle(.red)
                        .listRowBackground(PaneColors.cardBackground)
                }
                if let plan {
                    Text(plan.overview.goal).font(.headline)
                        .listRowBackground(PaneColors.cardBackground)
                    ForEach(proposals) { proposal in
                        PlanReviewCard(proposal: proposal, plan: plan,
                                       title: "\(proposal.actor.displayName) proposed plan changes") { item, accept in
                            load { store, inbox in
                                guard var current = inbox.loadAll().first(where: { $0.id == proposal.id }) else { return }
                                for pending in current.pendingItems where item == nil || pending.id == item {
                                    current = try accept
                                        ? inbox.accept(pending.id, of: current, in: store)
                                        : inbox.reject(pending.id, of: current)
                                }
                            }
                        }
                        .buttonStyle(.borderless)
                        .listRowBackground(PaneColors.cardBackground)
                    }
                    Section("Steps") {
                        ForEach(plan.activeSteps) { step in
                            DisclosureGroup {
                                Text(plan.stepDetailText(forStepID: step.id) ?? "").textSelection(.enabled)
                            } label: {
                                PlanStepLabel(step: step, isNext: plan.nextStep?.id == step.id,
                                              docCount: plan.docs(forStep: step.id).count)
                            }
                        }
                    }
                    .listRowBackground(PaneColors.cardBackground)
                } else if failure == nil {
                    Text("This project has no plan yet.")
                        .foregroundStyle(.paneSecondary)
                        .listRowBackground(PaneColors.cardBackground)
                }
            }
            .scrollContentBackground(.hidden)
            .background(PaneColors.canvasBackground)
            .navigationTitle("Project Plan")
            .toolbar { Button("Done") { dismiss() } }
            .onAppear { load() }
            .refreshable { load() }
        }
    }

    private func load(review: (PlanStore, PlanProposalStore) throws -> Void = { _, _ in }) {
        do {
            let store = try PlanStore.open(workspace: root)
            try store.reload()
            let inbox = PlanProposalStore(workspace: root, planLocation: store.location)
            try review(store, inbox)
            plan = store.document
            proposals = inbox.loadAll().filter { !$0.pendingItems.isEmpty }
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
    }
}
#endif
