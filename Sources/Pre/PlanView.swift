import AppKit
import EditorCore
import PreWorkspaceUI
import SwiftUI

/// Local UI state for `PlanView` (`@StateObject` instead of `@State`, per CLT macOS 27.2 SDK limits).
@MainActor
private final class PlanViewUIState: ObservableObject {
    @Published var showIntentEditor = false
    @Published var quickDocPath = ""
    @Published var newHumanCheck = ""
}

private struct PlanStepFramePreferenceKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// Direct-manipulation in-place drag sorting for `PlanStepListColumn` (no translucent OS drag preview).
@MainActor
private final class PlanStepDragState: ObservableObject {
    struct ActiveDrag: Equatable {
        let stepID: String
        let items: [PlanStepListItem]
        let sourceIndex: Int
        let itemMinYs: [Double]
        let itemHeights: [Double]
        var targetIndex: Int
    }

    /// Un-offset layout frames in `"PlanStepList"` coordinate space (non-`@Published` so
    /// preference updates never cause redraws).
    var measuredFrames: [String: CGRect] = [:]

    @Published var active: ActiveDrag?
    @Published var dragTranslationY: CGFloat = 0
    @Published var settlingStepID: String?
    @Published var settlingOffsetY: CGFloat = 0

    var isDragging: Bool { active != nil }

    func isDraggingStep(_ stepID: String) -> Bool {
        active?.stepID == stepID
    }

    var targetGroup: PlanDocument.StepGroup? {
        guard let active,
              let dest = PlanStepOrdering.dropTarget(
                  movingIndex: active.sourceIndex,
                  toIndex: active.targetIndex,
                  in: active.items
              ) else { return nil }
        return dest.group
    }

    func update(stepID: String, items: [PlanStepListItem], translationY: CGFloat) {
        if active == nil || active?.stepID != stepID {
            guard let sourceIndex = items.firstIndex(where: { $0.id == "step:\(stepID)" }),
                  sourceIndex >= 1 else { return }
            var minYs: [Double] = []
            var heights: [Double] = []
            minYs.reserveCapacity(items.count)
            heights.reserveCapacity(items.count)
            for item in items {
                guard let rect = measuredFrames[item.id] else { return }
                minYs.append(Double(rect.minY))
                heights.append(Double(rect.height))
            }
            settlingStepID = nil
            settlingOffsetY = 0
            dragTranslationY = 0
            active = ActiveDrag(
                stepID: stepID,
                items: items,
                sourceIndex: sourceIndex,
                itemMinYs: minYs,
                itemHeights: heights,
                targetIndex: sourceIndex
            )
        }
        guard let current = active else { return }
        let clampedTranslation = clampedOffset(translationY, for: current)
        // Update dragged row's Y 1:1 with zero animation lag.
        dragTranslationY = clampedTranslation

        let draggedCenterY = current.itemMinYs[current.sourceIndex]
            + current.itemHeights[current.sourceIndex] / 2.0
            + Double(clampedTranslation)
        let nextTarget = PlanStepOrdering.dragTargetIndex(
            draggedCenterY: draggedCenterY,
            sourceIndex: current.sourceIndex,
            itemMinYs: current.itemMinYs,
            itemHeights: current.itemHeights
        )
        if nextTarget != current.targetIndex {
            withAnimation(.snappy(duration: 0.18)) {
                active?.targetIndex = nextTarget
            }
        }
    }

    func finish(commit: (PlanDocument.StepGroup, String?) -> Bool) {
        guard let current = active else { return }
        let sourceTopY = current.itemMinYs[current.sourceIndex]
        let visualTopY = sourceTopY + Double(dragTranslationY)

        if current.targetIndex != current.sourceIndex,
           let dest = PlanStepOrdering.dropTarget(
               movingIndex: current.sourceIndex,
               toIndex: current.targetIndex,
               in: current.items
           ) {
            let settledY = PlanStepOrdering.settledTopY(
                sourceIndex: current.sourceIndex,
                targetIndex: current.targetIndex,
                itemMinYs: current.itemMinYs,
                itemHeights: current.itemHeights
            )
            let residual = CGFloat(visualTopY - settledY)
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                active = nil
                dragTranslationY = 0
                if commit(dest.group, dest.beforeStepID), abs(residual) > 0.5 {
                    settlingStepID = current.stepID
                    settlingOffsetY = residual
                }
            }
            if settlingStepID == current.stepID {
                withAnimation(.snappy(duration: 0.16)) {
                    settlingOffsetY = 0
                }
            }
        } else {
            withAnimation(.snappy(duration: 0.18)) {
                active = nil
                dragTranslationY = 0
            }
        }
    }

    func cancel() {
        active = nil
        dragTranslationY = 0
        settlingStepID = nil
        settlingOffsetY = 0
    }

    func offsetY(forItemID itemID: String) -> CGFloat {
        if let active {
            if itemID == "step:\(active.stepID)" {
                return dragTranslationY
            }
            if let frozenIndex = active.items.firstIndex(where: { $0.id == itemID }) {
                return CGFloat(PlanStepOrdering.dragDisplacement(
                    forIndex: frozenIndex,
                    sourceIndex: active.sourceIndex,
                    targetIndex: active.targetIndex,
                    draggedHeight: active.itemHeights[active.sourceIndex]
                ))
            }
            return 0
        }
        if let settlingStepID, itemID == "step:\(settlingStepID)" {
            return settlingOffsetY
        }
        return 0
    }

    private func clampedOffset(_ raw: CGFloat, for drag: ActiveDrag) -> CGFloat {
        guard let firstHeight = drag.itemHeights.first,
              let firstMinY = drag.itemMinYs.first,
              let lastMinY = drag.itemMinYs.last,
              let lastHeight = drag.itemHeights.last else { return raw }
        let sourceMinY = drag.itemMinYs[drag.sourceIndex]
        let draggedHeight = drag.itemHeights[drag.sourceIndex]
        let minTopY = firstMinY + firstHeight - 6
        let maxTopY = lastMinY + lastHeight - draggedHeight + 6
        let desired = sourceMinY + Double(raw)
        let clamped = min(max(desired, minTopY), max(minTopY, maxTopY))
        return CGFloat(clamped - sourceMinY)
    }
}

@MainActor
private final class PlanDraftBox: ObservableObject {
    @Published var text: String
    init(_ initial: String) { self.text = initial }
}

/// The persistent Plan pane (PLAN step 19g): empty state (New Plan / Draft with Agent),
/// inline-editable Overview, grouped Steps with drag-and-drop & Step Detail inspector,
/// linked Docs, Decisions & Open Questions, Current State & Handoff Log, and Archive.
struct PlanView: View {
    @ObservedObject var window: WorkspaceWindowModel
    @StateObject private var ui = PlanViewUIState()
    @FocusState private var goalFocused: Bool

    var body: some View {
        let _ = window.planMutationRevision
        Group {
            if let plan = window.projectPlan {
                activePlanView(plan)
            } else {
                emptyPlanView
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("PrePlanView")
        .onChange(of: window.planGoalFocusRequest) { _, _ in
            goalFocused = true
        }
    }

    // MARK: - Empty State

    private var emptyPlanView: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 24)
            Image(systemName: SmartEntry.Kind.plan.symbolName)
                .font(.system(size: 38, weight: .light))
                .foregroundStyle(.paneSecondary)

            VStack(spacing: 6) {
                Text(window.planLoadError != nil ? "Couldn’t Load Plan" : "No Project Plan")
                    .font(.title3.weight(.semibold))
                Text(window.planLoadError ?? "Track your goal, prioritized steps, blockers, linked docs, decisions, and handoff log in this workspace.")
                    .font(.callout)
                    .foregroundStyle(.paneSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
            }

            if window.planLoadError != nil {
                Button("Retry") { window.reloadPlan() }
                    .buttonStyle(.borderedProminent)
            } else {
                VStack(spacing: 12) {
                    TextField("Project goal (optional)", text: $window.planEmptyGoalDraft)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 360)
                        .onSubmit { _ = window.perform(.newPlan) }
                        .accessibilityIdentifier("PlanEmptyGoalField")

                    HStack(spacing: 10) {
                        Button("New Plan") { _ = window.perform(.newPlan) }
                            .buttonStyle(.borderedProminent)
                            .accessibilityIdentifier("PlanNewPlanButton")

                        Button("Draft with Agent") { _ = window.perform(.draftPlanWithAgent) }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("PlanDraftWithAgentButton")
                    }

                    Text("Have existing Markdown notes? Choose Draft with Agent and attach them with +.")
                        .font(.caption)
                        .foregroundStyle(.paneSecondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 380)

                    if let location = window.planLocation, location.isCommitted {
                        Text("New plans will be created in \(location.relativePath)/.")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.paneTertiary)
                    }
                }
            }
            Spacer(minLength: 24)
        }
        .padding(24)
    }

    // MARK: - Active Plan Shell

    private func activePlanView(_ plan: PlanDocument) -> some View {
        VStack(spacing: 0) {
            planHeader(plan)
            Divider()
            pendingProposals
            sectionBar(plan)
            Divider()
            sectionBody(plan)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// Agent proposals waiting for an answer, from any chat in this workspace (step 19h).
    @ViewBuilder
    private var pendingProposals: some View {
        let pending = window.pendingPlanProposals()
        if !pending.isEmpty {
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(pending) { PlanProposalCard(window: window, proposal: $0, showsSource: true) }
                }
                .padding(12)
            }
            .frame(maxHeight: 260)
            .fixedSize(horizontal: false, vertical: true)
            Divider()
        }
    }

    private func planHeader(_ plan: PlanDocument) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                PlanInlineTextField(
                    value: plan.overview.goal,
                    placeholder: "Project goal",
                    font: .title3.weight(.semibold),
                    externalFocus: $goalFocused
                ) { updated in
                    let trimmed = updated.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty, trimmed != plan.overview.goal else { return }
                    _ = window.applyPlanOperation(.setGoal(trimmed))
                }
                .accessibilityIdentifier("PlanGoalField")

                Spacer(minLength: 8)

                Button {
                    _ = window.perform(.addPlanStep)
                } label: {
                    Label("Add Step", systemImage: "plus")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("PlanAddStepButton")

                if window.planStore?.canUndo == true {
                    Button {
                        window.undoPlan()
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                    }
                    .buttonStyle(.borderless)
                    .help(window.planUndoTitle ?? "Undo")
                    .accessibilityLabel(window.planUndoTitle ?? "Undo Plan Change")
                }

                if window.planStore?.canRedo == true {
                    Button {
                        window.redoPlan()
                    } label: {
                        Image(systemName: "arrow.uturn.forward")
                    }
                    .buttonStyle(.borderless)
                    .help(window.planRedoTitle ?? "Redo")
                    .accessibilityLabel(window.planRedoTitle ?? "Redo Plan Change")
                }

                Menu {
                    Button(EditorCommand.archiveDonePlanSteps.descriptor.title) {
                        _ = window.perform(.archiveDonePlanSteps)
                    }
                    .disabled(!window.planCommandContext.allows(.archiveDonePlanSteps))

                    Button(EditorCommand.revisePlanInChat.descriptor.title) {
                        _ = window.perform(.revisePlanInChat)
                    }

                    Button(EditorCommand.movePlanFolder.descriptor.title) {
                        _ = window.perform(.movePlanFolder)
                    }

                    Button(EditorCommand.archivePlan.descriptor.title) {
                        _ = window.perform(.archivePlan)
                    }

                    Divider()

                    Button(EditorCommand.deletePlan.descriptor.title, role: .destructive) {
                        _ = window.perform(.deletePlan)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("Plan Actions")
            }

            HStack(spacing: 6) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        ui.showIntentEditor.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: ui.showIntentEditor ? "chevron.down" : "chevron.right")
                            .font(.caption2)
                        Text(plan.overview.intent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                             ? "Add intent…"
                             : (ui.showIntentEditor ? "Intent" : plan.overview.intent.replacingOccurrences(of: "\n", with: " ")))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .font(.callout)
                    .foregroundStyle(.paneSecondary)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Spacer()
                if let location = window.planLocation {
                    Button {
                        _ = window.perform(.movePlanFolder)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: location.isCommitted ? "folder.badge.gearshape" : "folder")
                                .font(.caption2)
                            Text("\(location.relativePath)/")
                                .font(.system(.caption, design: .monospaced))
                        }
                        .foregroundStyle(.paneSecondary)
                    }
                    .buttonStyle(.plain)
                    .help("Plan folder: \(location.relativePath)/ (\(location.kindLabel)). Click to move.")
                    .accessibilityIdentifier("PlanLocationButton")
                }
            }

            if ui.showIntentEditor {
                PlanInlineTextEditor(
                    value: plan.overview.intent,
                    placeholder: "Describe product intent, constraints, or scope (Markdown supported)…",
                    minHeight: 72
                ) { updated in
                    guard updated != plan.overview.intent else { return }
                    _ = window.applyPlanOperation(.setIntent(updated))
                }
                .accessibilityIdentifier("PlanIntentEditor")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private func sectionBar(_ plan: PlanDocument) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            CardHeaderCapsule(accessibilityLabel: "Plan Section") {
                ForEach(PlanPaneSection.allCases) { section in
                    ToolbarTextSegment(
                        title: sectionTitle(section, in: plan),
                        isSelected: window.selectedPlanSection == section,
                        helpText: "Show \(section.title)"
                    ) {
                        window.selectedPlanSection = section
                    }
                    .accessibilityIdentifier("PlanSection_\(section.rawValue)")
                }
            }
            .accessibilityIdentifier("PlanSectionPicker")
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    private func sectionTitle(_ section: PlanPaneSection, in plan: PlanDocument) -> String {
        switch section {
        case .steps:
            let count = plan.activeSteps.count
            return count > 0 ? "Steps (\(count))" : "Steps"
        case .docs:
            let count = plan.activeDocs.count
            return count > 0 ? "Docs (\(count))" : "Docs"
        case .decisions:
            let count = plan.activeDecisions.count + plan.activeOpenQuestions.count
            return count > 0 ? "Decisions (\(count))" : "Decisions"
        case .log:
            let count = plan.activeLogEntries.count
            return count > 0 ? "Log (\(count))" : "Log"
        case .archive:
            let count = plan.archivedSteps.count + plan.archivedDocs.count
                + plan.archivedDecisions.count + plan.archivedOpenQuestions.count
                + plan.archivedLogEntries.count
            return count > 0 ? "Archive (\(count))" : "Archive"
        }
    }

    @ViewBuilder
    private func sectionBody(_ plan: PlanDocument) -> some View {
        switch window.selectedPlanSection {
        case .steps:
            PlanStepsWorkspace(window: window, plan: plan)
        case .docs:
            PlanDocsSection(window: window, plan: plan, ui: ui)
        case .decisions:
            PlanDecisionsSection(window: window, plan: plan)
        case .log:
            PlanLogSection(window: window, plan: plan, ui: ui)
        case .archive:
            PlanArchiveSection(window: window, plan: plan)
        }
    }
}

// MARK: - Steps Section (Grouped List + Responsive Detail Inspector)

@MainActor
private final class PlanStepsSplitState: ObservableObject {
    @Published var isStackedDetailOpen = false
}

private struct PlanStepsWorkspace: View {
    @ObservedObject var window: WorkspaceWindowModel
    let plan: PlanDocument
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var splitState = PlanStepsSplitState()
    @AppStorage("plan.stepsSideBySideFraction") private var sideBySideFraction = 0.42
    @AppStorage("plan.stepsStackedFraction") private var stackedFraction = 0.38

    private var selectedStep: PlanStep? {
        guard let stepID = window.selectedPlanStepID,
              let step = plan.step(id: stepID),
              !step.archived else { return nil }
        return step
    }

    var body: some View {
        GeometryReader { proxy in
            let sideBySide = proxy.size.width >= 660
            let showsDetail = sideBySide || (selectedStep != nil && splitState.isStackedDetailOpen)
            let handle: CGFloat = 8
            let extent = sideBySide ? proxy.size.width : proxy.size.height
            let available = max(0, extent - handle)
            let fraction = sideBySide ? $sideBySideFraction : $stackedFraction
            let minimum = min(sideBySide ? 240.0 : 140.0, available / 2)
            let maximum = available - min(sideBySide ? 300.0 : 160.0, available / 2)
            let length = min(max(available * fraction.wrappedValue, minimum), maximum)
            let detailExtent = max(0, available - length)
            let resize: (CGFloat) -> Void = { position in
                guard available > 0 else { return }
                fraction.wrappedValue = min(max(position, minimum), maximum) / available
            }
            let layout = sideBySide ? AnyLayout(HStackLayout(spacing: 0)) : AnyLayout(VStackLayout(spacing: 0))
            layout {
                stepList(sideBySide: sideBySide, showsSelection: showsDetail)
                    .frame(
                        width: sideBySide ? length : nil,
                        height: sideBySide ? nil : (showsDetail ? length : proxy.size.height)
                    )
                    .frame(maxWidth: sideBySide ? nil : .infinity, maxHeight: sideBySide ? .infinity : nil)
                if showsDetail {
                    if sideBySide {
                        splitDivider(
                            sideBySide: true,
                            handle: handle,
                            length: length,
                            available: available,
                            resize: resize
                        )
                        stepDetailContainer(sideBySide: true)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        VStack(spacing: 0) {
                            splitDivider(
                                sideBySide: false,
                                handle: handle,
                                length: length,
                                available: available,
                                resize: resize
                            )
                            stepDetailContainer(sideBySide: false)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        .frame(height: handle + detailExtent)
                        .background(Color(nsColor: .entryCardBackground))
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom))
                        .zIndex(1)
                    }
                }
            }
            .clipped()
            .coordinateSpace(name: "planStepsSplit")
            .onAppear {
                if window.planStepIDToFocus != nil {
                    splitState.isStackedDetailOpen = true
                }
            }
            .onChange(of: window.planStepIDToFocus) { _, newID in
                if newID != nil {
                    withAnimation(Motion.spring) {
                        splitState.isStackedDetailOpen = true
                    }
                }
            }
        }
    }

    private func splitDivider(
        sideBySide: Bool,
        handle: CGFloat,
        length: CGFloat,
        available: CGFloat,
        resize: @escaping (CGFloat) -> Void
    ) -> some View {
        Color.clear
            .overlay {
                Rectangle().fill(.separator)
                    .frame(width: sideBySide ? 1 : nil, height: sideBySide ? nil : 1)
            }
            .frame(width: sideBySide ? handle : nil, height: sideBySide ? nil : handle)
            .contentShape(Rectangle())
            .pointerStyle(sideBySide ? .columnResize : .rowResize)
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("planStepsSplit"))
                    .onChanged { drag in
                        resize((sideBySide ? drag.location.x : drag.location.y) - handle / 2)
                    }
            )
            .accessibilityElement()
            .accessibilityLabel("Plan steps divider")
            .accessibilityValue(Text(length / max(available, 1), format: .percent))
            .accessibilityAdjustableAction { direction in
                resize(length + (direction == .increment ? 0.05 : -0.05) * available)
            }
    }

    private func stepList(sideBySide: Bool, showsSelection: Bool) -> some View {
        PlanStepListColumn(
            window: window,
            plan: plan,
            showsSelection: showsSelection,
            onSelectStep: { stepID in
                let placement = LinkPlacement.forClick
                if placement != .popup {
                    window.selectedPlanStepID = stepID
                    window.openPlanStep(stepID, placement: placement)
                } else if !sideBySide {
                    if window.selectedPlanStepID == stepID, splitState.isStackedDetailOpen {
                        withAnimation(Motion.spring) {
                            splitState.isStackedDetailOpen = false
                        }
                    } else {
                        window.selectedPlanStepID = stepID
                        if !splitState.isStackedDetailOpen {
                            withAnimation(Motion.spring) {
                                splitState.isStackedDetailOpen = true
                            }
                        }
                    }
                } else {
                    window.selectedPlanStepID = stepID
                }
            }
        )
    }

    @ViewBuilder
    private func stepDetailContainer(sideBySide: Bool) -> some View {
        if let step = selectedStep {
            PlanStepDetailView(
                window: window,
                plan: plan,
                step: step,
                compactTopPadding: !sideBySide,
                onOpenAsPopup: { window.openPlanStep(step.id, placement: .popup) },
                onCloseDetail: sideBySide ? nil : {
                    withAnimation(Motion.spring) {
                        splitState.isStackedDetailOpen = false
                    }
                }
            )
            .id(step.id)
        } else {
            ContentUnavailableView {
                Label(plan.activeSteps.isEmpty ? "No Steps Yet" : "Select a Step", systemImage: "checklist")
            } description: {
                Text(plan.activeSteps.isEmpty
                     ? "Add a step to outline what to build next."
                     : "Choose a step to edit its instruction, completion check, blockers, and linked docs.")
            } actions: {
                if plan.activeSteps.isEmpty {
                    Button("Add Step") { _ = window.perform(.addPlanStep) }
                        .buttonStyle(.borderedProminent)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct PlanStepListColumn: View {
    @ObservedObject var window: WorkspaceWindowModel
    let plan: PlanDocument
    var showsSelection: Bool = true
    let onSelectStep: (String) -> Void
    @StateObject private var drag = PlanStepDragState()

    var body: some View {
        let items = PlanStepOrdering.flatListItems(in: plan)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                currentStateBanner

                if plan.activeSteps.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("No active steps.")
                            .font(.callout)
                            .foregroundStyle(.paneSecondary)
                        Button {
                            _ = window.perform(.addPlanStep)
                        } label: {
                            Label("Add First Step", systemImage: "plus")
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .paneCardSurface(cornerRadius: 8)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(items) { item in
                            listItemView(item, items: items)
                                .background(
                                    GeometryReader { proxy in
                                        Color.clear.preference(
                                            key: PlanStepFramePreferenceKey.self,
                                            value: [item.id: proxy.frame(in: .named("PlanStepList"))]
                                        )
                                    }
                                )
                                .offset(y: drag.offsetY(forItemID: item.id))
                                .zIndex(isDraggedItem(item) ? 10 : 0)
                        }
                    }
                    .coordinateSpace(name: "PlanStepList")
                    .onPreferenceChange(PlanStepFramePreferenceKey.self) { frames in
                        drag.measuredFrames = frames
                    }
                }
            }
            .padding(14)
        }
        .onChange(of: window.planMutationRevision) { _, _ in
            if drag.active != nil {
                drag.cancel()
            }
        }
        .onDisappear {
            drag.cancel()
        }
    }

    private func isDraggedItem(_ item: PlanStepListItem) -> Bool {
        if case .step(let id, _) = item {
            return drag.isDraggingStep(id)
        }
        return false
    }

    @ViewBuilder
    private func listItemView(_ item: PlanStepListItem, items: [PlanStepListItem]) -> some View {
        switch item {
        case .groupHeader(let group):
            stepGroupHeader(group)
        case .step(let id, _):
            if let step = plan.step(id: id) {
                stepRow(step, items: items)
            }
        }
    }

    @ViewBuilder
    private var currentStateBanner: some View {
        let nextText = plan.currentState.next.trimmingCharacters(in: .whitespacesAndNewlines)
        let checks = plan.currentState.needsHumanCheck
        if !nextText.isEmpty || !checks.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("Current State")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.paneSecondary)
                    if !checks.isEmpty {
                        Text("\(checks.count) to check")
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(0.16), in: Capsule())
                            .foregroundStyle(.orange)
                    }
                    Spacer()
                    Button {
                        window.selectedPlanSection = .log
                    } label: {
                        HStack(spacing: 2) {
                            Text("Handoff Log")
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                        }
                        .font(.caption)
                        .foregroundStyle(.paneSecondary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Open Current State summary and Handoff Log")
                }

                if !nextText.isEmpty {
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Next")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.paneSecondary)
                            Text(nextText)
                                .font(.callout)
                                .lineLimit(3)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 4)
                        Button {
                            window.clearPlanNext()
                        } label: {
                            Label("Done", systemImage: "checkmark")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("Clear this Next handoff note (⌘Z to undo)")
                        .accessibilityIdentifier("PlanClearNextButton")
                    }
                }

                if !checks.isEmpty {
                    if !nextText.isEmpty { Divider() }
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Needs Your Check")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
                        ForEach(Array(checks.enumerated()), id: \.offset) { index, item in
                            Toggle(isOn: Binding(
                                get: { false },
                                set: { if $0 { window.completePlanHumanCheck(at: index) } }
                            )) {
                                Text(item)
                                    .font(.callout)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .toggleStyle(.checkbox)
                            .help("Mark checked and remove (⌘Z to undo)")
                            .accessibilityLabel("Check off: \(item)")
                        }
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .paneCardSurface(cornerRadius: 8)
        }
    }

    private func stepGroupHeader(_ group: PlanDocument.StepGroup) -> some View {
        let steps = plan.steps(in: group)
        let isTargetGroup = drag.isDragging && drag.targetGroup == group
        return HStack(spacing: 6) {
            Text(group.displayName)
                .font(.caption.weight(.semibold))
                .foregroundStyle(isTargetGroup ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.paneSecondary))
            if !steps.isEmpty {
                Text("\(steps.count)")
                    .font(.caption2)
                    .foregroundStyle(.paneSecondary)
            }
            Spacer()
            if group == .done && !steps.isEmpty {
                Button("Archive Done") {
                    _ = window.perform(.archiveDonePlanSteps)
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .accessibilityIdentifier("PlanArchiveDoneButton")
            }
        }
        .padding(.horizontal, 6)
        .padding(.top, group == .now ? 2 : 14)
        .padding(.bottom, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func stepRow(_ step: PlanStep, items: [PlanStepListItem]) -> some View {
        let isSelected = showsSelection && window.selectedPlanStepID == step.id
        let isNext = plan.nextStep?.id == step.id
        let blockerCount = step.blockerStepIDs.count
        let docCount = plan.docs(forStep: step.id).count
        let chatCount = window.chats.sessions(forStep: step.id).count
        let isDraggingThis = drag.isDraggingStep(step.id)

        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Menu {
                ForEach(PlanStep.Status.allCases, id: \.self) { status in
                    Button {
                        window.selectedPlanStepID = step.id
                        _ = window.perform(status.editorCommand)
                    } label: {
                        Label(status.displayName, systemImage: status.symbolName)
                    }
                }
            } label: {
                Image(systemName: step.status.symbolName)
                    .foregroundStyle(step.status.tintColor)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Change status (\(step.status.displayName))")
            .accessibilityLabel("Step \(step.id) status: \(step.status.displayName)")

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(step.id)
                        .font(.caption.monospaced().weight(.medium))
                        .foregroundStyle(.paneSecondary)
                    Text(step.title)
                        .font(.callout.weight(isNext ? .semibold : .regular))
                        .strikethrough(step.status == .done)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                }

                HStack(spacing: 6) {
                    if isNext {
                        planPill("Next", color: .accentColor)
                    }
                    if step.status == .blocked {
                        planPill(blockerCount > 0 ? "Blocked (\(blockerCount))" : "Blocked", color: .orange)
                    } else if blockerCount > 0 {
                        planPill("Depends on \(blockerCount)", color: .secondary)
                    }
                    if step.priority != .normal {
                        planPill(step.priority.displayName, color: .secondary)
                    }
                    if docCount > 0 {
                        Label("\(docCount)", systemImage: "doc.text")
                            .font(.caption2)
                            .foregroundStyle(.paneSecondary)
                    }
                    if chatCount > 0 {
                        Label("\(chatCount)", systemImage: "bubble.left")
                            .font(.caption2)
                            .foregroundStyle(.paneSecondary)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
        )
        .paneCardSurface(cornerRadius: 8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isDraggingThis ? Color(nsColor: .entryCardBackground) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    isDraggingThis
                        ? Color.accentColor.opacity(0.65)
                        : (isSelected ? Color.accentColor.opacity(0.6) : Color.clear),
                    lineWidth: 1
                )
        )
        .shadow(
            color: isDraggingThis ? Color.black.opacity(0.24) : .clear,
            radius: isDraggingThis ? 8 : 0,
            y: isDraggingThis ? 4 : 0
        )
        .contentShape(Rectangle())
        .onTapGesture {
            onSelectStep(step.id)
        }
        .gesture(
            DragGesture(minimumDistance: 5, coordinateSpace: .named("PlanStepList"))
                .onChanged { value in
                    drag.update(stepID: step.id, items: items, translationY: value.translation.height)
                }
                .onEnded { _ in
                    drag.finish { targetGroup, beforeStepID in
                        window.dropPlanStep(step.id, toGroup: targetGroup, before: beforeStepID, animated: false)
                    }
                }
        )
        .contextMenu {
            Button("Open as Popup") {
                window.openPlanStep(step.id, placement: .popup)
            }
            Button("Open in Pane") {
                window.openPlanStep(step.id, placement: .pane)
            }

            Divider()

            Menu("Status") {
                ForEach(PlanStep.Status.allCases, id: \.self) { status in
                    Button {
                        window.selectedPlanStepID = step.id
                        _ = window.perform(status.editorCommand)
                    } label: {
                        Label(status.displayName, systemImage: status.symbolName)
                    }
                    .disabled(step.status == status)
                }
            }
            Button(EditorCommand.startPlanStepInChat.descriptor.title) {
                window.selectedPlanStepID = step.id
                _ = window.perform(.startPlanStepInChat)
            }
            .disabled(step.status == .done)

            Divider()

            Button(EditorCommand.movePlanStepUp.descriptor.title) {
                window.selectedPlanStepID = step.id
                _ = window.perform(.movePlanStepUp)
            }
            .disabled(PlanStepOrdering.moveUpOperation(stepID: step.id, in: plan) == nil)

            Button(EditorCommand.movePlanStepDown.descriptor.title) {
                window.selectedPlanStepID = step.id
                _ = window.perform(.movePlanStepDown)
            }
            .disabled(PlanStepOrdering.moveDownOperation(stepID: step.id, in: plan) == nil)

            Divider()

            Button("Archive Step") {
                _ = window.applyPlanOperation(.setStepArchived(id: step.id, archived: true), resignTextFocus: true)
            }

            Button(EditorCommand.deletePlanStep.descriptor.title, role: .destructive) {
                window.selectedPlanStepID = step.id
                _ = window.perform(.deletePlanStep)
            }
        }
        .accessibilityIdentifier("PlanStepRow-\(step.id)")
        .padding(.vertical, 3)
    }
}

/// Standalone card for a single plan step, presented as a Pre popup or expanded into a docked pane.
struct PlanStepStandaloneView: View {
    @ObservedObject var window: WorkspaceWindowModel
    let stepID: String
    let entryID: SmartEntry.ID

    var body: some View {
        let _ = window.planMutationRevision
        if let plan = window.projectPlan,
           let step = plan.step(id: stepID),
           !step.archived {
            let orderedIDs: [String] = PlanStepOrdering.flatListItems(in: plan).compactMap { item in
                if case .step(let id, _) = item { return id }
                return nil
            }
            let currentIndex = orderedIDs.firstIndex(of: step.id)
            let previousStepID = currentIndex.flatMap { $0 > 0 ? orderedIDs[$0 - 1] : nil }
            let nextStepID = currentIndex.flatMap { $0 + 1 < orderedIDs.count ? orderedIDs[$0 + 1] : nil }

            PlanStepDetailView(
                window: window,
                plan: plan,
                step: step,
                previousStepID: previousStepID,
                nextStepID: nextStepID,
                onSelectStep: { targetID in
                    window.showPlanStep(replacing: entryID, with: targetID)
                },
                onOpenPlanSection: { section in
                    window.openPlanSectionFromStep(section)
                }
            )
            .id(step.id)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView {
                Label("Step Not Available", systemImage: SmartEntry.Kind.plan.symbolName)
            } description: {
                Text("Step \(stepID) was removed or archived.")
            } actions: {
                Button("Open Plan") { window.showPlan() }
                    .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - Step Detail Inspector

private struct PlanStepDetailView: View {
    @ObservedObject private var models = AgentModelStore.shared
    @ObservedObject var window: WorkspaceWindowModel
    let plan: PlanDocument
    let step: PlanStep
    var compactTopPadding: Bool = false
    var previousStepID: String? = nil
    var nextStepID: String? = nil
    var onSelectStep: ((String) -> Void)? = nil
    var onOpenPlanSection: ((PlanPaneSection) -> Void)? = nil
    var onOpenAsPopup: (() -> Void)? = nil
    var onCloseDetail: (() -> Void)? = nil
    @FocusState private var titleFocused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerSection
                Divider()
                instructionSection
                completionCheckSection
                notesSection
                Divider()
                blockersSection
                linkedDocsSection
                relatedSection
                metadataFooter
            }
            .padding(.horizontal, 16)
            .padding(.top, compactTopPadding ? 10 : 14)
            .padding(.bottom, 16)
            .frame(maxWidth: 740, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear {
            if window.planStepIDToFocus == step.id {
                window.planStepIDToFocus = nil
                DispatchQueue.main.async { titleFocused = true }
            }
        }
        .accessibilityIdentifier("PlanStepDetail-\(step.id)")
    }

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Step \(step.id)")
                    .font(.caption.monospaced().weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.14), in: Capsule())

                if let onSelectStep, (previousStepID != nil || nextStepID != nil) {
                    HStack(spacing: 2) {
                        Button {
                            if let previousStepID { onSelectStep(previousStepID) }
                        } label: {
                            Image(systemName: "chevron.up")
                                .font(.caption.weight(.medium))
                        }
                        .buttonStyle(.borderless)
                        .disabled(previousStepID == nil)
                        .help("Previous Step")
                        .accessibilityLabel("Previous Step")
                        .accessibilityIdentifier("PlanStepPreviousButton")

                        Button {
                            if let nextStepID { onSelectStep(nextStepID) }
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.caption.weight(.medium))
                        }
                        .buttonStyle(.borderless)
                        .disabled(nextStepID == nil)
                        .help("Next Step")
                        .accessibilityLabel("Next Step")
                        .accessibilityIdentifier("PlanStepNextButton")
                    }
                }

                Spacer()

                if let onOpenAsPopup {
                    Button {
                        onOpenAsPopup()
                    } label: {
                        Image(systemName: "macwindow.on.rectangle")
                    }
                    .buttonStyle(.borderless)
                    .help("Open as Popup")
                    .accessibilityLabel("Open Step as Popup")
                    .accessibilityIdentifier("PlanStepOpenAsPopupButton")
                }

                if step.status != .done {
                    Menu {
                        ForEach([ChatProvider.claude, .codex, .antigravity], id: \.self) { provider in
                            let choices = models.models(for: provider).filter { models.shows($0, for: provider) }
                            if !choices.isEmpty {
                                Section(provider.shortName) {
                                    ForEach(choices) { model in
                                        Button(model.displayName) {
                                            window.selectedPlanStepID = step.id
                                            window.startPlanStep(step.id, provider: provider, model: model.value)
                                        }
                                    }
                                }
                            }
                        }
                    } label: {
                        Label("Start in Chat", systemImage: "bubble.left.and.text.bubble.right")
                    } primaryAction: {
                        window.selectedPlanStepID = step.id
                        _ = window.perform(.startPlanStepInChat)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.borderedProminent)
                    .task { await models.refreshCodexCatalog(codexHome: window.agentProfile?.configFolder(for: .codex)) }
                    .controlSize(.small)
                }

                Button {
                    window.selectedPlanStepID = step.id
                    _ = window.perform(.movePlanStepUp)
                } label: {
                    Image(systemName: "arrow.up")
                }
                .buttonStyle(.borderless)
                .disabled(PlanStepOrdering.moveUpOperation(stepID: step.id, in: plan) == nil)
                .help("Move Step Up")

                Button {
                    window.selectedPlanStepID = step.id
                    _ = window.perform(.movePlanStepDown)
                } label: {
                    Image(systemName: "arrow.down")
                }
                .buttonStyle(.borderless)
                .disabled(PlanStepOrdering.moveDownOperation(stepID: step.id, in: plan) == nil)
                .help("Move Step Down")

                Menu {
                    Button("Archive Step") {
                        _ = window.applyPlanOperation(.setStepArchived(id: step.id, archived: true), resignTextFocus: true)
                    }
                    Divider()
                    Button("Delete Step", role: .destructive) {
                        window.selectedPlanStepID = step.id
                        _ = window.perform(.deletePlanStep)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()

                if let onCloseDetail {
                    Button {
                        onCloseDetail()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.borderless)
                    .help("Close Detail")
                    .accessibilityLabel("Close Step Detail")
                    .accessibilityIdentifier("PlanStepCloseDetailButton")
                }
            }

            PlanInlineTextField(
                value: step.title,
                placeholder: "Step title",
                font: .title3.weight(.semibold),
                externalFocus: $titleFocused
            ) { updated in
                let trimmed = updated.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, trimmed != step.title else { return }
                _ = window.applyPlanOperation(.updateStep(id: step.id, title: trimmed))
            }
            .accessibilityIdentifier("PlanStepTitleField")

            HStack(spacing: 12) {
                Menu {
                    ForEach(PlanStep.Status.allCases, id: \.self) { status in
                        Button {
                            window.selectedPlanStepID = step.id
                            _ = window.perform(status.editorCommand)
                        } label: {
                            Label(status.displayName, systemImage: status.symbolName)
                        }
                    }
                } label: {
                    Label(step.status.displayName, systemImage: step.status.symbolName)
                        .foregroundStyle(step.status.tintColor)
                }
                .menuStyle(.borderedButton)
                .controlSize(.small)
                .accessibilityIdentifier("PlanStepStatusMenu")

                Picker("Priority", selection: Binding(
                    get: { step.priority },
                    set: { newValue in
                        guard newValue != step.priority else { return }
                        _ = window.applyPlanOperation(.updateStep(id: step.id, priority: newValue), resignTextFocus: true)
                    }
                )) {
                    ForEach(PlanStep.Priority.allCases, id: \.self) { priority in
                        Text(priority.displayName).tag(priority)
                    }
                }
                .pickerStyle(.menu)
                .controlSize(.small)
                .frame(maxWidth: 160)
                .accessibilityIdentifier("PlanStepPriorityPicker")

                Spacer()
            }
        }
    }

    private var instructionSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Instruction")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.paneSecondary)
            PlanInlineTextEditor(
                value: step.instruction,
                placeholder: "What needs to be done in this step…",
                minHeight: 84
            ) { updated in
                guard updated != step.instruction else { return }
                _ = window.applyPlanOperation(.updateStep(id: step.id, instruction: updated))
            }
            .accessibilityIdentifier("PlanStepInstructionEditor")
        }
    }

    private var completionCheckSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Completion Check")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.paneSecondary)
            PlanInlineTextEditor(
                value: step.completionCheck,
                placeholder: "How to verify this step is done…",
                minHeight: 56
            ) { updated in
                guard updated != step.completionCheck else { return }
                _ = window.applyPlanOperation(.updateStep(id: step.id, completionCheck: updated))
            }
            .accessibilityIdentifier("PlanStepCheckEditor")
        }
    }

    private var notesSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Notes")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.paneSecondary)
            PlanInlineTextEditor(
                value: step.notes,
                placeholder: "Additional notes or context…",
                minHeight: 56
            ) { updated in
                guard updated != step.notes else { return }
                _ = window.applyPlanOperation(.updateStep(id: step.id, notes: updated))
            }
            .accessibilityIdentifier("PlanStepNotesEditor")
        }
    }

    private var blockersSection: some View {
        let blockers = plan.blockingSteps(forStep: step.id)
        let blocked = plan.blockedSteps(byStep: step.id)
        let eligible = PlanStepOrdering.eligibleBlockers(forStep: step.id, in: plan)

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Blockers")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.paneSecondary)
                Spacer()
                Menu {
                    if eligible.isEmpty {
                        Text("No eligible steps")
                    } else {
                        ForEach(eligible) { candidate in
                            Button("\(candidate.id). \(candidate.title)") {
                                _ = window.applyPlanOperation(
                                    .linkStepBlocker(stepID: step.id, blockerStepID: candidate.id),
                                    resignTextFocus: true
                                )
                            }
                        }
                    }
                } label: {
                    Label("Add Blocker", systemImage: "plus")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .controlSize(.small)
                .accessibilityIdentifier("PlanStepAddBlockerMenu")
            }

            if !blockers.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(blockers) { blocker in
                        HStack(spacing: 6) {
                            Image(systemName: blocker.status.symbolName)
                                .foregroundStyle(blocker.status.tintColor)
                                .font(.caption)
                            Button("\(blocker.id). \(blocker.title)") {
                                if let onSelectStep {
                                    onSelectStep(blocker.id)
                                } else {
                                    window.selectedPlanStepID = blocker.id
                                }
                            }
                            .buttonStyle(.plain)
                            .font(.callout)
                            Spacer()
                            Button {
                                _ = window.applyPlanOperation(
                                    .unlinkStepBlocker(stepID: step.id, blockerStepID: blocker.id),
                                    resignTextFocus: true
                                )
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption2)
                                    .foregroundStyle(.paneSecondary)
                            }
                            .buttonStyle(.plain)
                            .help("Remove blocker")
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .paneCardSurface(cornerRadius: 6)
                    }
                }
            }

            if !blocked.isEmpty {
                HStack(spacing: 4) {
                    Text("Blocks:")
                        .font(.caption)
                        .foregroundStyle(.paneSecondary)
                    ForEach(blocked) { item in
                        Button("\(item.id)") {
                            if let onSelectStep {
                                onSelectStep(item.id)
                            } else {
                                window.selectedPlanStepID = item.id
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
            }

            PlanInlineTextField(
                value: step.blockerNote,
                placeholder: "Blocker note (optional)…",
                font: .callout
            ) { updated in
                guard updated != step.blockerNote else { return }
                _ = window.applyPlanOperation(.updateStep(id: step.id, blockerNote: updated))
            }
        }
    }

    private var linkedDocsSection: some View {
        let linked = plan.docs(forStep: step.id)
        let unlinked = plan.activeDocs.filter { !$0.stepIDs.contains(step.id) }

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Linked Docs")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.paneSecondary)
                Spacer()
                Menu {
                    if !unlinked.isEmpty {
                        ForEach(unlinked) { doc in
                            Button("\(doc.displayTitle) (\(doc.path))") {
                                window.toggleDoc(doc.id, linkedToStep: step.id)
                            }
                        }
                        Divider()
                    }
                    Button("Choose File from Workspace…") {
                        window.choosePlanDocFromWorkspace(linkedStepID: step.id)
                    }
                } label: {
                    Label("Link Doc", systemImage: "plus")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .controlSize(.small)
                .accessibilityIdentifier("PlanStepLinkDocMenu")
            }

            if linked.isEmpty {
                Text("No linked docs.")
                    .font(.caption)
                    .foregroundStyle(.paneSecondary)
            } else {
                ForEach(linked) { doc in
                    HStack(spacing: 8) {
                        Image(systemName: "doc.text")
                            .foregroundStyle(.paneSecondary)
                            .font(.caption)
                        Button(doc.displayTitle) { window.openPlanDoc(doc) }
                            .buttonStyle(.link)
                            .font(.callout)
                        Text(doc.path)
                            .font(.caption.monospaced())
                            .foregroundStyle(.paneSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button {
                            window.toggleDoc(doc.id, linkedToStep: step.id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2)
                                .foregroundStyle(.paneSecondary)
                        }
                        .buttonStyle(.plain)
                        .help("Unlink doc from step")
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .paneCardSurface(cornerRadius: 6)
                }
            }
        }
    }

    @ViewBuilder
    private var relatedSection: some View {
        let relatedDecisions = plan.decisions(forStep: step.id)
        let relatedQuestions = plan.openQuestions(forStep: step.id)
        let relatedLog = plan.logEntries(forStep: step.id)
        let relatedChats = window.chats.sessions(forStep: step.id)

        if !relatedDecisions.isEmpty || !relatedQuestions.isEmpty || !relatedLog.isEmpty || !relatedChats.isEmpty {
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                Text("Related")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.paneSecondary)

                if !relatedDecisions.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Decisions").font(.caption2).foregroundStyle(.paneSecondary)
                        ForEach(relatedDecisions) { decision in
                            Button {
                                if let onOpenPlanSection {
                                    onOpenPlanSection(.decisions)
                                } else {
                                    window.selectedPlanSection = .decisions
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    planPill(decision.status.displayName, color: decision.status.tintColor)
                                    Text(decision.title).font(.callout)
                                    Spacer()
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .paneCardSurface(cornerRadius: 6)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if !relatedQuestions.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Open Questions").font(.caption2).foregroundStyle(.paneSecondary)
                        ForEach(relatedQuestions) { question in
                            Button {
                                if let onOpenPlanSection {
                                    onOpenPlanSection(.decisions)
                                } else {
                                    window.selectedPlanSection = .decisions
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "questionmark.circle")
                                        .font(.caption)
                                        .foregroundStyle(.paneSecondary)
                                    Text(question.question).font(.callout)
                                    Spacer()
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .paneCardSurface(cornerRadius: 6)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if !relatedLog.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Log Entries").font(.caption2).foregroundStyle(.paneSecondary)
                        ForEach(relatedLog) { entry in
                            Button {
                                if let onOpenPlanSection {
                                    onOpenPlanSection(.log)
                                } else {
                                    window.selectedPlanSection = .log
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    if let date = entry.date {
                                        Text(date).font(.caption.monospaced()).foregroundStyle(.paneSecondary)
                                    }
                                    Text(entry.title).font(.callout)
                                    Spacer()
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .paneCardSurface(cornerRadius: 6)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if !relatedChats.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Chats").font(.caption2).foregroundStyle(.paneSecondary)
                        ForEach(relatedChats) { chat in
                            Button {
                                window.openLink(chat.entry, placement: .forClick)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: SmartEntry.Kind.chat.symbolName)
                                        .font(.caption)
                                        .foregroundStyle(.paneSecondary)
                                    Text(chat.title).font(.callout)
                                    Spacer()
                                    if chat.isFinished {
                                        Text("Past").font(.caption2).foregroundStyle(.paneSecondary)
                                    }
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .paneCardSurface(cornerRadius: 6)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private var metadataFooter: some View {
        Text("Updated \(step.updatedAt.formatted(date: .abbreviated, time: .shortened)) by \(step.updatedBy.displayName)")
            .font(.caption2)
            .foregroundStyle(.paneSecondary)
            .padding(.top, 4)
    }
}

// MARK: - Docs Section

private struct PlanDocsSection: View {
    @ObservedObject var window: WorkspaceWindowModel
    let plan: PlanDocument
    @ObservedObject var ui: PlanViewUIState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    TextField("Workspace path (e.g. DESIGN.md)", text: $ui.quickDocPath)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(linkQuickPath)
                        .accessibilityIdentifier("PlanDocPathInput")

                    Button("Add") { linkQuickPath() }
                        .buttonStyle(.bordered)
                        .disabled(ui.quickDocPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityIdentifier("PlanDocAddPathButton")

                    Button {
                        _ = window.perform(.addPlanDoc)
                    } label: {
                        Label("Choose File…", systemImage: "folder")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("PlanDocChooseFileButton")
                }

                if plan.activeDocs.isEmpty {
                    Text("No linked docs yet. Link workspace Markdown specs like DESIGN.md to open them in an editor pane and reference them from steps.")
                        .font(.callout)
                        .foregroundStyle(.paneSecondary)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .paneCardSurface(cornerRadius: 8)
                } else {
                    ForEach(plan.activeDocs) { doc in
                        PlanDocCard(window: window, plan: plan, doc: doc)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: 780, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func linkQuickPath() {
        let trimmed = ui.quickDocPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if window.addPlanDoc(path: trimmed) {
            ui.quickDocPath = ""
        }
    }
}

private struct PlanDocCard: View {
    @ObservedObject var window: WorkspaceWindowModel
    let plan: PlanDocument
    let doc: PlanDoc

    var body: some View {
        let exists = window.planDocExists(doc)
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    window.openPlanDoc(doc)
                } label: {
                    Label(doc.displayTitle, systemImage: "doc.text")
                        .font(.headline)
                }
                .buttonStyle(.link)
                .disabled(!exists)
                .accessibilityIdentifier("PlanDocOpen-\(doc.id)")

                if !exists {
                    planPill("Missing", color: .orange)
                }

                Spacer()

                Button("Open") { window.openPlanDoc(doc) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!exists)

                Menu {
                    Button("Archive Doc") {
                        _ = window.applyPlanOperation(.setDocArchived(id: doc.id, archived: true), resignTextFocus: true)
                    }
                    Divider()
                    Button("Delete Doc", role: .destructive) {
                        _ = window.applyPlanOperation(.deleteDoc(id: doc.id), resignTextFocus: true)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }

            HStack(spacing: 10) {
                PlanInlineTextField(value: doc.path, placeholder: "Relative path", font: .caption.monospaced()) { updated in
                    let trimmed = updated.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty, trimmed != doc.path else { return }
                    _ = window.applyPlanOperation(.updateDoc(id: doc.id, path: trimmed))
                }
                PlanInlineTextField(value: doc.title ?? "", placeholder: "Optional display title", font: .callout) { updated in
                    let trimmed = updated.trimmingCharacters(in: .whitespacesAndNewlines)
                    let nextTitle: String? = trimmed.isEmpty ? nil : trimmed
                    guard nextTitle != doc.title else { return }
                    let patch: PlanOptionalPatch<String> = nextTitle.map(PlanOptionalPatch.set) ?? .clear
                    _ = window.applyPlanOperation(.updateDoc(id: doc.id, title: patch))
                }
            }

            PlanInlineTextField(value: doc.note, placeholder: "Note about this document…", font: .callout) { updated in
                guard updated != doc.note else { return }
                _ = window.applyPlanOperation(.updateDoc(id: doc.id, note: updated))
            }

            PlanStepLinksBar(
                plan: plan,
                stepIDs: doc.stepIDs,
                onSelectStep: { stepID in
                    window.selectedPlanStepID = stepID
                    window.selectedPlanSection = .steps
                },
                onUpdate: { updated in
                    _ = window.applyPlanOperation(.updateDoc(id: doc.id, stepIDs: updated), resignTextFocus: true)
                }
            )
        }
        .padding(12)
        .paneCardSurface(cornerRadius: 8)
    }
}

// MARK: - Decisions & Open Questions Section

private struct PlanDecisionsSection: View {
    @ObservedObject var window: WorkspaceWindowModel
    let plan: PlanDocument

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Decisions")
                            .font(.headline)
                        Spacer()
                        Button {
                            _ = window.perform(.addPlanDecision)
                        } label: {
                            Label("Add Decision", systemImage: "plus")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityIdentifier("PlanAddDecisionButton")
                    }

                    if plan.activeDecisions.isEmpty {
                        Text("No decisions recorded yet.")
                            .font(.callout)
                            .foregroundStyle(.paneSecondary)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .paneCardSurface(cornerRadius: 8)
                    } else {
                        ForEach(plan.activeDecisions) { decision in
                            PlanDecisionCard(window: window, plan: plan, decision: decision)
                        }
                    }
                }

                Divider()

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Open Questions")
                            .font(.headline)
                        Spacer()
                        Button {
                            _ = window.perform(.addPlanQuestion)
                        } label: {
                            Label("Add Question", systemImage: "plus")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityIdentifier("PlanAddQuestionButton")
                    }

                    if plan.activeOpenQuestions.isEmpty {
                        Text("No open questions.")
                            .font(.callout)
                            .foregroundStyle(.paneSecondary)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .paneCardSurface(cornerRadius: 8)
                    } else {
                        ForEach(plan.activeOpenQuestions) { question in
                            PlanQuestionCard(window: window, plan: plan, question: question)
                        }
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: 780, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct PlanDecisionCard: View {
    @ObservedObject var window: WorkspaceWindowModel
    let plan: PlanDocument
    let decision: PlanDecision

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                PlanInlineTextField(value: decision.title, placeholder: "Decision title", font: .headline) { updated in
                    let trimmed = updated.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty, trimmed != decision.title else { return }
                    _ = window.applyPlanOperation(.updateDecision(id: decision.id, title: trimmed))
                }

                Picker("Status", selection: Binding(
                    get: { decision.status },
                    set: { newValue in
                        guard newValue != decision.status else { return }
                        _ = window.applyPlanOperation(.updateDecision(id: decision.id, status: newValue), resignTextFocus: true)
                    }
                )) {
                    ForEach(PlanDecision.Status.allCases, id: \.self) { status in
                        Text(status.displayName).tag(status)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .frame(width: 112)

                PlanInlineTextField(value: decision.date ?? "", placeholder: "YYYY-MM-DD", font: .caption.monospaced()) { updated in
                    let trimmed = updated.trimmingCharacters(in: .whitespacesAndNewlines)
                    let value: String? = trimmed.isEmpty ? nil : trimmed
                    guard value != decision.date else { return }
                    let patch: PlanOptionalPatch<String> = value.map(PlanOptionalPatch.set) ?? .clear
                    _ = window.applyPlanOperation(.updateDecision(id: decision.id, date: patch))
                }
                .frame(width: 96)

                Menu {
                    Button("Archive Decision") {
                        _ = window.applyPlanOperation(.setDecisionArchived(id: decision.id, archived: true), resignTextFocus: true)
                    }
                    Divider()
                    Button("Delete Decision", role: .destructive) {
                        _ = window.applyPlanOperation(.deleteDecision(id: decision.id), resignTextFocus: true)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }

            PlanInlineTextEditor(
                value: decision.body,
                placeholder: "Rationale, trade-offs, and consequences…",
                minHeight: 54
            ) { updated in
                guard updated != decision.body else { return }
                _ = window.applyPlanOperation(.updateDecision(id: decision.id, body: updated))
            }

            PlanStepLinksBar(
                plan: plan,
                stepIDs: decision.stepIDs,
                onSelectStep: { stepID in
                    window.selectedPlanStepID = stepID
                    window.selectedPlanSection = .steps
                },
                onUpdate: { updated in
                    _ = window.applyPlanOperation(.updateDecision(id: decision.id, stepIDs: updated), resignTextFocus: true)
                }
            )
        }
        .padding(12)
        .paneCardSurface(cornerRadius: 8)
    }
}

private struct PlanQuestionCard: View {
    @ObservedObject var window: WorkspaceWindowModel
    let plan: PlanDocument
    let question: PlanOpenQuestion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                PlanInlineTextField(value: question.question, placeholder: "Open question", font: .headline) { updated in
                    let trimmed = updated.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty, trimmed != question.question else { return }
                    _ = window.applyPlanOperation(.updateOpenQuestion(id: question.id, question: trimmed))
                }

                Menu {
                    Button("Archive Question") {
                        _ = window.applyPlanOperation(.setOpenQuestionArchived(id: question.id, archived: true), resignTextFocus: true)
                    }
                    Divider()
                    Button("Delete Question", role: .destructive) {
                        _ = window.applyPlanOperation(.deleteOpenQuestion(id: question.id), resignTextFocus: true)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }

            PlanInlineTextEditor(
                value: question.notes,
                placeholder: "Options or context…",
                minHeight: 46
            ) { updated in
                guard updated != question.notes else { return }
                _ = window.applyPlanOperation(.updateOpenQuestion(id: question.id, notes: updated))
            }

            PlanStepLinksBar(
                plan: plan,
                stepIDs: question.stepIDs,
                onSelectStep: { stepID in
                    window.selectedPlanStepID = stepID
                    window.selectedPlanSection = .steps
                },
                onUpdate: { updated in
                    _ = window.applyPlanOperation(.updateOpenQuestion(id: question.id, stepIDs: updated), resignTextFocus: true)
                }
            )
        }
        .padding(12)
        .paneCardSurface(cornerRadius: 8)
    }
}

// MARK: - Log & Current State Section

private struct PlanLogSection: View {
    @ObservedObject var window: WorkspaceWindowModel
    let plan: PlanDocument
    @ObservedObject var ui: PlanViewUIState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                currentStateCard

                Divider()

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Handoff Log")
                            .font(.headline)
                        Spacer()
                        Button {
                            _ = window.perform(.addPlanLogEntry)
                        } label: {
                            Label("Add Log Entry", systemImage: "plus")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityIdentifier("PlanAddLogEntryButton")
                    }

                    if plan.activeLogEntries.isEmpty {
                        Text("No handoff log entries yet.")
                            .font(.callout)
                            .foregroundStyle(.paneSecondary)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .paneCardSurface(cornerRadius: 8)
                    } else {
                        ForEach(plan.activeLogEntries) { entry in
                            PlanLogEntryCard(window: window, plan: plan, entry: entry)
                        }
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: 780, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var currentStateCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Current State")
                .font(.headline)

            VStack(alignment: .leading, spacing: 4) {
                Text("Summary").font(.caption.weight(.semibold)).foregroundStyle(.paneSecondary)
                PlanInlineTextEditor(
                    value: plan.currentState.summary,
                    placeholder: "Where the project stands right now…",
                    minHeight: 56
                ) { updated in
                    guard updated != plan.currentState.summary else { return }
                    _ = window.applyPlanOperation(.setCurrentState(summary: updated))
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Next").font(.caption.weight(.semibold)).foregroundStyle(.paneSecondary)
                    Spacer()
                    if !plan.currentState.next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button("Clear") {
                            window.clearPlanNext()
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .help("Clear Next handoff note (⌘Z to undo)")
                    }
                }
                PlanInlineTextEditor(
                    value: plan.currentState.next,
                    placeholder: "Next concrete action to pick up…",
                    minHeight: 44
                ) { updated in
                    guard updated != plan.currentState.next else { return }
                    _ = window.applyPlanOperation(.setCurrentState(next: updated))
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Needs Human Check").font(.caption.weight(.semibold)).foregroundStyle(.paneSecondary)
                ForEach(Array(plan.currentState.needsHumanCheck.enumerated()), id: \.offset) { index, item in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Toggle("", isOn: Binding(
                            get: { false },
                            set: { if $0 { window.completePlanHumanCheck(at: index) } }
                        ))
                        .labelsHidden()
                        .toggleStyle(.checkbox)
                        .help("Mark checked and remove (⌘Z to undo)")
                        .accessibilityLabel("Check off: \(item)")
                        PlanInlineTextField(value: item, placeholder: "Item needing check", font: .callout) { updated in
                            let trimmed = updated.trimmingCharacters(in: .whitespacesAndNewlines)
                            var list = plan.currentState.needsHumanCheck
                            guard index < list.count else { return }
                            if trimmed.isEmpty {
                                list.remove(at: index)
                            } else if trimmed != list[index] {
                                list[index] = trimmed
                            } else {
                                return
                            }
                            _ = window.applyPlanOperation(.setCurrentState(needsHumanCheck: list))
                        }
                    }
                }

                HStack(spacing: 6) {
                    TextField("Add item needing human check…", text: $ui.newHumanCheck)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(appendHumanCheck)
                    Button("Add") { appendHumanCheck() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(ui.newHumanCheck.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(14)
        .paneCardSurface(cornerRadius: 8)
    }

    private func appendHumanCheck() {
        let trimmed = ui.newHumanCheck.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var list = plan.currentState.needsHumanCheck
        list.append(trimmed)
        if window.applyPlanOperation(.setCurrentState(needsHumanCheck: list)) != nil {
            ui.newHumanCheck = ""
        }
    }
}

private struct PlanLogEntryCard: View {
    @ObservedObject var window: WorkspaceWindowModel
    let plan: PlanDocument
    let entry: PlanLogEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                PlanInlineTextField(value: entry.title, placeholder: "Log entry title", font: .headline) { updated in
                    let trimmed = updated.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty, trimmed != entry.title else { return }
                    _ = window.applyPlanOperation(.updateLogEntry(id: entry.id, title: trimmed))
                }

                PlanInlineTextField(value: entry.date ?? "", placeholder: "YYYY-MM-DD", font: .caption.monospaced()) { updated in
                    let trimmed = updated.trimmingCharacters(in: .whitespacesAndNewlines)
                    let value: String? = trimmed.isEmpty ? nil : trimmed
                    guard value != entry.date else { return }
                    let patch: PlanOptionalPatch<String> = value.map(PlanOptionalPatch.set) ?? .clear
                    _ = window.applyPlanOperation(.updateLogEntry(id: entry.id, date: patch))
                }
                .frame(width: 96)

                Menu {
                    Button("Archive Entry") {
                        _ = window.applyPlanOperation(.setLogEntryArchived(id: entry.id, archived: true), resignTextFocus: true)
                    }
                    Divider()
                    Button("Delete Entry", role: .destructive) {
                        _ = window.applyPlanOperation(.deleteLogEntry(id: entry.id), resignTextFocus: true)
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }

            PlanInlineTextEditor(
                value: entry.body,
                placeholder: "What changed, how it was verified, and any notes…",
                minHeight: 68
            ) { updated in
                guard updated != entry.body else { return }
                _ = window.applyPlanOperation(.updateLogEntry(id: entry.id, body: updated))
            }

            PlanStepLinksBar(
                plan: plan,
                stepIDs: entry.stepIDs,
                onSelectStep: { stepID in
                    window.selectedPlanStepID = stepID
                    window.selectedPlanSection = .steps
                },
                onUpdate: { updated in
                    _ = window.applyPlanOperation(.updateLogEntry(id: entry.id, stepIDs: updated), resignTextFocus: true)
                }
            )
        }
        .padding(12)
        .paneCardSurface(cornerRadius: 8)
    }
}

// MARK: - Archive Section

private struct PlanArchiveSection: View {
    @ObservedObject var window: WorkspaceWindowModel
    let plan: PlanDocument

    private var isEmpty: Bool {
        plan.archivedSteps.isEmpty
            && plan.archivedDocs.isEmpty
            && plan.archivedDecisions.isEmpty
            && plan.archivedOpenQuestions.isEmpty
            && plan.archivedLogEntries.isEmpty
    }

    var body: some View {
        if isEmpty {
            ContentUnavailableView {
                Label("Archive Is Empty", systemImage: "archivebox")
            } description: {
                Text("Archived steps, docs, decisions, questions, and log entries appear here and can be restored anytime.")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if !plan.archivedSteps.isEmpty {
                        archiveGroup("Steps") {
                            ForEach(plan.archivedSteps) { step in
                                archiveRow(title: "\(step.id). \(step.title)", subtitle: step.status.displayName) {
                                    _ = window.applyPlanOperation(.setStepArchived(id: step.id, archived: false), resignTextFocus: true)
                                } onDelete: {
                                    _ = window.applyPlanOperation(.deleteStep(id: step.id), resignTextFocus: true)
                                }
                            }
                        }
                    }

                    if !plan.archivedDocs.isEmpty {
                        archiveGroup("Docs") {
                            ForEach(plan.archivedDocs) { doc in
                                archiveRow(title: doc.displayTitle, subtitle: doc.path) {
                                    _ = window.applyPlanOperation(.setDocArchived(id: doc.id, archived: false), resignTextFocus: true)
                                } onDelete: {
                                    _ = window.applyPlanOperation(.deleteDoc(id: doc.id), resignTextFocus: true)
                                }
                            }
                        }
                    }

                    if !plan.archivedDecisions.isEmpty {
                        archiveGroup("Decisions") {
                            ForEach(plan.archivedDecisions) { decision in
                                archiveRow(title: decision.title, subtitle: decision.status.displayName) {
                                    _ = window.applyPlanOperation(.setDecisionArchived(id: decision.id, archived: false), resignTextFocus: true)
                                } onDelete: {
                                    _ = window.applyPlanOperation(.deleteDecision(id: decision.id), resignTextFocus: true)
                                }
                            }
                        }
                    }

                    if !plan.archivedOpenQuestions.isEmpty {
                        archiveGroup("Open Questions") {
                            ForEach(plan.archivedOpenQuestions) { question in
                                archiveRow(title: question.question, subtitle: nil) {
                                    _ = window.applyPlanOperation(.setOpenQuestionArchived(id: question.id, archived: false), resignTextFocus: true)
                                } onDelete: {
                                    _ = window.applyPlanOperation(.deleteOpenQuestion(id: question.id), resignTextFocus: true)
                                }
                            }
                        }
                    }

                    if !plan.archivedLogEntries.isEmpty {
                        archiveGroup("Log Entries") {
                            ForEach(plan.archivedLogEntries) { entry in
                                archiveRow(title: entry.title, subtitle: entry.date) {
                                    _ = window.applyPlanOperation(.setLogEntryArchived(id: entry.id, archived: false), resignTextFocus: true)
                                } onDelete: {
                                    _ = window.applyPlanOperation(.deleteLogEntry(id: entry.id), resignTextFocus: true)
                                }
                            }
                        }
                    }
                }
                .padding(16)
                .frame(maxWidth: 780, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func archiveGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.paneSecondary)
            content()
        }
    }

    private func archiveRow(
        title: String,
        subtitle: String?,
        onRestore: @escaping () -> Void,
        onDelete: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.caption).foregroundStyle(.paneSecondary)
                }
            }
            Spacer()
            Button("Restore", action: onRestore)
                .buttonStyle(.bordered)
                .controlSize(.small)
            Button("Delete", role: .destructive, action: onDelete)
                .buttonStyle(.borderless)
                .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .paneCardSurface(cornerRadius: 8)
    }
}

// MARK: - Shared Reusable Inline Editors & Step Links

/// Single-line inline text field that keeps local draft state while focused (so keystrokes use
/// native text undo) and commits a single `PlanOperation` on Return, focus loss, or disappear.
private struct PlanInlineTextField: View {
    let value: String
    let placeholder: String
    let font: Font
    var externalFocus: FocusState<Bool>.Binding? = nil
    let onCommit: (String) -> Void

    @StateObject private var draft: PlanDraftBox
    @FocusState private var localFocus: Bool

    init(
        value: String,
        placeholder: String,
        font: Font = .body,
        externalFocus: FocusState<Bool>.Binding? = nil,
        onCommit: @escaping (String) -> Void
    ) {
        self.value = value
        self.placeholder = placeholder
        self.font = font
        self.externalFocus = externalFocus
        self.onCommit = onCommit
        _draft = StateObject(wrappedValue: PlanDraftBox(value))
    }

    private var isFocused: Bool {
        externalFocus?.wrappedValue ?? localFocus
    }

    var body: some View {
        let field = TextField(placeholder, text: $draft.text)
            .textFieldStyle(.plain)
            .font(font)
            .onSubmit { commit() }
            .onChange(of: value) { _, newValue in
                if !isFocused && draft.text != newValue {
                    draft.text = newValue
                }
            }
            .onDisappear { commit() }

        if let externalFocus {
            field
                .focused(externalFocus)
                .onChange(of: externalFocus.wrappedValue) { wasFocused, nowFocused in
                    if wasFocused && !nowFocused { commit() }
                }
        } else {
            field
                .focused($localFocus)
                .onChange(of: localFocus) { wasFocused, nowFocused in
                    if wasFocused && !nowFocused { commit() }
                }
        }
    }

    private func commit() {
        guard draft.text != value else { return }
        onCommit(draft.text)
    }
}

/// Multiline inline Markdown text editor that commits a single `PlanOperation` on focus loss or
/// disappear so undo history stays per edit rather than per keystroke.
private struct PlanInlineTextEditor: View {
    let value: String
    let placeholder: String
    let minHeight: CGFloat
    let onCommit: (String) -> Void

    @StateObject private var draft: PlanDraftBox
    @FocusState private var isFocused: Bool

    init(value: String, placeholder: String, minHeight: CGFloat = 60, onCommit: @escaping (String) -> Void) {
        self.value = value
        self.placeholder = placeholder
        self.minHeight = minHeight
        self.onCommit = onCommit
        _draft = StateObject(wrappedValue: PlanDraftBox(value))
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            TextEditor(text: $draft.text)
                .font(.callout)
                .scrollContentBackground(.hidden)
                .focused($isFocused)
                .frame(minHeight: minHeight)
                .padding(6)

            if draft.text.isEmpty {
                Text(placeholder)
                    .font(.callout)
                    .foregroundStyle(.paneSecondary.opacity(0.7))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .allowsHitTesting(false)
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color(nsColor: .textBackgroundColor).opacity(0.6))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(isFocused ? Color.accentColor.opacity(0.6) : Color.secondary.opacity(0.22), lineWidth: 1)
        )
        .onChange(of: value) { _, newValue in
            if !isFocused && draft.text != newValue {
                draft.text = newValue
            }
        }
        .onChange(of: isFocused) { wasFocused, nowFocused in
            if wasFocused && !nowFocused { commit() }
        }
        .onDisappear { commit() }
    }

    private func commit() {
        guard draft.text != value else { return }
        onCommit(draft.text)
    }
}

/// Reusable horizontal chip strip for linking a doc, decision, question, or log entry to steps.
private struct PlanStepLinksBar: View {
    let plan: PlanDocument
    let stepIDs: [String]
    let onSelectStep: (String) -> Void
    let onUpdate: ([String]) -> Void

    var body: some View {
        let linked = stepIDs.compactMap { plan.step(id: $0) }
        let unlinked = plan.activeSteps.filter { !stepIDs.contains($0.id) }

        HStack(spacing: 6) {
            Text("Steps:")
                .font(.caption)
                .foregroundStyle(.paneSecondary)

            ForEach(linked) { step in
                HStack(spacing: 4) {
                    Button("\(step.id)") { onSelectStep(step.id) }
                        .buttonStyle(.plain)
                        .font(.caption.monospaced())
                    Button {
                        onUpdate(stepIDs.filter { $0 != step.id })
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.paneSecondary)
                    }
                    .buttonStyle(.plain)
                    .help("Unlink step \(step.id)")
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.secondary.opacity(0.14), in: Capsule())
            }

            if !unlinked.isEmpty {
                Menu {
                    ForEach(unlinked) { step in
                        Button("\(step.id). \(step.title)") {
                            onUpdate(stepIDs + [step.id])
                        }
                    }
                } label: {
                    Label("Link Step", systemImage: "plus")
                        .font(.caption)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .controlSize(.mini)
            }

            Spacer()
        }
    }
}

private func planPill(_ text: String, color: Color) -> some View {
    Text(text)
        .font(.caption2.weight(.medium))
        .padding(.horizontal, 6)
        .padding(.vertical, 1)
        .background(color.opacity(0.15), in: Capsule())
        .foregroundStyle(color)
}

private extension PlanStep.Status {
    var symbolName: String {
        switch self {
        case .done: return "checkmark.circle.fill"
        case .started: return "circle.lefthalf.filled"
        case .blocked: return "exclamationmark.octagon.fill"
        case .deferred: return "clock"
        case .todo: return "circle"
        }
    }

    var tintColor: Color {
        switch self {
        case .done: return .accentColor
        case .started: return .blue
        case .blocked: return .orange
        case .deferred: return .secondary
        case .todo: return .secondary
        }
    }

    var editorCommand: EditorCommand {
        switch self {
        case .todo: return .markPlanStepTodo
        case .started: return .markPlanStepStarted
        case .blocked: return .markPlanStepBlocked
        case .done: return .markPlanStepDone
        case .deferred: return .markPlanStepDeferred
        }
    }
}

private extension PlanDecision.Status {
    var tintColor: Color {
        switch self {
        case .decided: return .green
        case .proposed: return .blue
        case .deferred: return .secondary
        }
    }
}

private extension PlanActor {
    var displayName: String {
        switch self {
        case .human: return "you"
        case .agent(let name): return name.isEmpty ? "agent" : name
        }
    }
}
