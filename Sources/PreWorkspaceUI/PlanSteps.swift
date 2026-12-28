import EditorCore
import SwiftUI

/// The plan's steps and the selected step's details: side by side in a wide pane. In a narrow one
/// the details open below the list on the Mac, and replace it on iPad, where the keyboard needs the room.
struct PlanSteps: View {
    @ObservedObject var plan: PlanModel
    let document: PlanDocument
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("plan.stepsSideBySideFraction") private var sideBySideFraction = 0.42
    @AppStorage("plan.stepsStackedFraction") private var stackedFraction = 0.38

    #if os(iOS)
    private static let handle: CGFloat = 16
    #else
    private static let handle: CGFloat = 8
    #endif

    private var selected: PlanStep? { plan.selectedStepID.flatMap(plan.activeStep) }

    var body: some View {
        GeometryReader { proxy in
            if proxy.size.width >= 660 {
                sideBySide(width: proxy.size.width)
            } else {
                #if os(iOS)
                replacing
                #else
                stacked(height: proxy.size.height)
                #endif
            }
        }
        .coordinateSpace(name: "planSteps")
    }

    private func sideBySide(width: CGFloat) -> some View {
        let split = Split(extent: width - Self.handle, fraction: sideBySideFraction, first: 240, second: 300)
        return HStack(spacing: 0) {
            list(isNarrow: false).frame(width: split.length)
            divider(split, isVertical: true) { sideBySideFraction = $0 }
            Group {
                if let selected {
                    PlanStepDetail(plan: plan, document: document, step: selected,
                                   openAsPopup: { plan.open(selected.id, placement: .popup) })
                        .id(selected.id)
                } else {
                    ContentUnavailableView(document.activeSteps.isEmpty ? "No Steps Yet" : "Select a Step", systemImage: "checklist",
                        description: Text(document.activeSteps.isEmpty ? "Add a step to outline what to build next."
                                          : "Choose a step to edit its instruction, completion check, blockers, and linked docs."))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func setDetailOpen(_ open: Bool) {
        withAnimation(reduceMotion ? nil : Motion.spring) { plan.isDetailOpen = open }
    }

    #if os(iOS)
    private var replacing: some View {
        ZStack {
            if let selected, plan.isDetailOpen {
                PlanStepDetail(plan: plan, document: document, step: selected,
                               back: { setDetailOpen(false) }, openAsPopup: { plan.open(selected.id, placement: .popup) })
                    .id(selected.id)
                    .transition(reduceMotion ? .opacity : .move(edge: .trailing))
            } else {
                list(isNarrow: true)
                    .transition(reduceMotion ? .opacity : .move(edge: .leading))
            }
        }
        .clipped()
    }
    #else
    private func stacked(height: CGFloat) -> some View {
        let split = Split(extent: height - Self.handle, fraction: stackedFraction, first: 140, second: 160)
        let showsDetail = selected != nil && plan.isDetailOpen
        return VStack(spacing: 0) {
            list(isNarrow: true).frame(height: showsDetail ? split.length : height)
            if let selected, showsDetail {
                VStack(spacing: 0) {
                    divider(split, isVertical: false) { stackedFraction = $0 }
                    PlanStepDetail(plan: plan, document: document, step: selected,
                                   openAsPopup: { plan.open(selected.id, placement: .popup) }, close: { setDetailOpen(false) })
                        .id(selected.id)
                }
                .frame(height: height - split.length)
                .background(PaneColors.cardBackground)
                .transition(reduceMotion ? .opacity : .move(edge: .bottom))
                .zIndex(1)
            }
        }
        .clipped()
    }
    #endif

    /// The first part's length, keeping both parts usable.
    private struct Split {
        let extent: CGFloat
        let minimum: CGFloat
        let maximum: CGFloat
        let length: CGFloat

        init(extent: CGFloat, fraction: Double, first: CGFloat, second: CGFloat) {
            self.extent = max(0, extent)
            minimum = min(first, self.extent / 2)
            maximum = self.extent - min(second, self.extent / 2)
            length = min(max(self.extent * fraction, minimum), maximum)
        }

        func fraction(at position: CGFloat) -> Double {
            extent > 0 ? min(max(position, minimum), maximum) / extent : 0.5
        }
    }

    private func divider(_ split: Split, isVertical: Bool, resize: @escaping (Double) -> Void) -> some View {
        Color.clear
            .overlay { Rectangle().fill(.separator).frame(width: isVertical ? 1 : nil, height: isVertical ? nil : 1) }
            .frame(width: isVertical ? Self.handle : nil, height: isVertical ? nil : Self.handle)
            .contentShape(Rectangle())
            #if os(macOS)
            .pointerStyle(isVertical ? .columnResize : .rowResize)
            #else
            .hoverEffect(.highlight)
            #endif
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("planSteps")).onChanged { drag in
                resize(split.fraction(at: (isVertical ? drag.location.x : drag.location.y) - Self.handle / 2))
            })
            .accessibilityElement()
            .accessibilityLabel("Plan steps divider")
            .accessibilityValue(Text(split.length / max(split.extent, 1), format: .percent.precision(.fractionLength(0))))
            .accessibilityAdjustableAction { direction in
                resize(split.fraction(at: split.length + (direction == .increment ? 0.05 : -0.05) * split.extent))
            }
    }

    private func list(isNarrow: Bool) -> some View {
        PlanStepList(plan: plan, document: document, showsSelection: !isNarrow || plan.isDetailOpen) { id in
            let placement = LinkPlacement.forClick
            if placement != .automatic {
                plan.open(id, placement: placement)
            } else if isNarrow, plan.selectedStepID == id, plan.isDetailOpen {
                setDetailOpen(false)
            } else {
                plan.selectedStepID = id
                if isNarrow { setDetailOpen(true) }
            }
        }
    }
}

// MARK: List

/// Steps grouped into Now, Next, Later and Done, below what the last handoff left to do.
/// Dragging moves a step within and between groups.
private struct PlanStepList: View {
    @ObservedObject var plan: PlanModel
    let document: PlanDocument
    let showsSelection: Bool
    let select: (String) -> Void
    #if os(macOS)
    @StateObject private var drag = PlanStepDrag()
    #endif

    var body: some View {
        #if os(iOS)
        List {
            PlanHandoff(plan: plan, state: document.currentState).planRows()
            if document.activeSteps.isEmpty {
                Section { firstStep }.planRows()
            } else {
                ForEach(PlanDocument.StepGroup.allCases, id: \.self) { group in
                    Section {
                        ForEach(document.steps(in: group)) { step in
                            row(step)
                                // A reorderable list drops each row's own `listRowBackground`.
                                .background {
                                    if isSelected(step) {
                                        RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.accentColor.opacity(0.18))
                                            .padding(.horizontal, -12)
                                            .padding(.vertical, -7)
                                    }
                                }
                                .contextMenu { menu(step) }
                                .swipeActions(edge: .leading) {
                                    if step.status != .done {
                                        Button("Done", systemImage: "checkmark") { plan.setStatus(.done, of: step.id) }.tint(.accentColor)
                                    }
                                }
                                .swipeActions(edge: .trailing) {
                                    Button("Delete", systemImage: "trash", role: .destructive) { plan.apply(.deleteStep(id: step.id), resignFocus: true) }
                                    Button("Archive", systemImage: "archivebox") { archive(step) }.tint(.gray)
                                }
                        }
                        .reorderable(collectionID: group)
                    } header: { header(group) }
                        .planRows()
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .reorderContainer(for: PlanStep.self, in: PlanDocument.StepGroup.self) { move in
            guard let id = move.sources.first else { return }
            let target: String? = if case .before(let other) = move.destination.position { other } else { nil }
            plan.drop(id, into: move.destination.collectionID, before: target)
        }
        #else
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                PlanHandoff(plan: plan, state: document.currentState)
                if document.activeSteps.isEmpty {
                    firstStep
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .paneCardSurface(cornerRadius: 8)
                } else {
                    let items = PlanStepOrdering.flatListItems(in: document)
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(items) { item in
                            Group {
                                switch item {
                                case .groupHeader(let group): header(group)
                                case .step(let id, _): if let step = document.step(id: id) { card(step, items: items) }
                                }
                            }
                            .modifier(PlanStepDragItem(drag: drag, id: item.id))
                        }
                    }
                    .coordinateSpace(name: PlanStepDrag.space)
                    .onPreferenceChange(PlanStepFrames.self) { drag.measuredFrames = $0 }
                }
            }
            .padding(14)
        }
        .onChange(of: plan.revision) { drag.cancel() }
        .onDisappear { drag.cancel() }
        #endif
    }

    private var firstStep: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No active steps.").foregroundStyle(.paneSecondary)
            Button("Add First Step", systemImage: "plus") { plan.perform(.addPlanStep) }
                .rowButtonStyle()
        }
    }

    private func isSelected(_ step: PlanStep) -> Bool { showsSelection && plan.selectedStepID == step.id }

    private func archive(_ step: PlanStep) {
        plan.apply(.setStepArchived(id: step.id, archived: true), resignFocus: true)
    }

    private func header(_ group: PlanDocument.StepGroup) -> some View {
        let count = document.steps(in: group).count
        return HStack(spacing: 6) {
            Text(group.displayName)
                #if os(macOS)
                .foregroundStyle(drag.targetGroup == group ? Color.accentColor : .paneSecondary)
                #endif
            if count > 0 { Text("\(count)").fontWeight(.regular).foregroundStyle(.paneSecondary) }
            Spacer()
            if group == .done, count > 0 {
                Button("Archive Done") { plan.perform(.archiveDonePlanSteps) }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .accessibilityIdentifier("PlanArchiveDoneButton")
            }
        }
        #if os(iOS)
        .textCase(nil)
        #else
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 6)
        .padding(.top, group == .now ? 2 : 14)
        .padding(.bottom, 5)
        #endif
    }

    /// The status menu and the step, which selects it.
    private func row(_ step: PlanStep) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Menu {
                statusItems(step)
            } label: {
                Image(systemName: step.status.symbolName).foregroundStyle(step.status.tintColor)
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .menuIndicator(.hidden)
            .fixedSize()
            #if os(macOS)
            .frame(width: 20)
            #endif
            .help("Change status (\(step.status.displayName))")
            .accessibilityLabel("Step \(step.id) status: \(step.status.displayName)")
            #if os(iOS)
            Button { select(step.id) } label: { label(step) }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected(step) ? .isSelected : [])
            #else
            // The card takes clicks and drags; a button here would keep a drag from starting.
            label(step)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(isSelected(step) ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction { select(step.id) }
            #endif
        }
        .accessibilityIdentifier("PlanStepRow-\(step.id)")
    }

    private func label(_ step: PlanStep) -> some View {
        PlanStepLabel(step: step, isNext: document.nextStep?.id == step.id, docCount: document.docs(forStep: step.id).count,
                      chatCount: plan.chats(forStep: step.id).count)
            .contentShape(Rectangle())
    }

    private func statusItems(_ step: PlanStep) -> some View {
        ForEach(PlanStep.Status.allCases, id: \.self) { status in
            Button(status.displayName, systemImage: status.symbolName) { plan.setStatus(status, of: step.id) }
                .disabled(status == step.status)
        }
    }

    @ViewBuilder private func menu(_ step: PlanStep) -> some View {
        Button("Open as Popup", systemImage: "macwindow.on.rectangle") { plan.open(step.id, placement: .popup) }
        Button("Open in Pane", systemImage: "macwindow") { plan.open(step.id, placement: .pane) }
        Divider()
        Menu("Status", systemImage: step.status.symbolName) { statusItems(step) }
        Button(EditorCommand.startPlanStepInChat.descriptor.title, systemImage: "bubble.left") { plan.startInChat(step.id) }
            .disabled(step.status == .done)
        Divider()
        PlanStepOrderButtons(plan: plan, document: document, step: step)
    }

    #if os(macOS)
    private func card(_ step: PlanStep, items: [PlanStepListItem]) -> some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let isDragged = drag.isDragging(step.id)
        return row(step)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected(step) ? Color.accentColor.opacity(0.14) : .clear, in: shape)
            .paneCardSurface(cornerRadius: 8)
            .background(isDragged ? PaneColors.cardBackground : .clear, in: shape)
            .overlay {
                shape.strokeBorder(isDragged ? Color.accentColor.opacity(0.65) : isSelected(step) ? Color.accentColor.opacity(0.6) : .clear)
            }
            .shadow(color: isDragged ? .black.opacity(0.24) : .clear, radius: isDragged ? 8 : 0, y: isDragged ? 4 : 0)
            .contentShape(Rectangle())
            .onTapGesture { select(step.id) }
            .gesture(
                DragGesture(minimumDistance: 5, coordinateSpace: .named(PlanStepDrag.space))
                    .onChanged { drag.update(stepID: step.id, items: items, translationY: $0.translation.height) }
                    .onEnded { _ in
                        drag.finish { group, before in plan.drop(step.id, into: group, before: before, animated: false) }
                    }
            )
            .contextMenu { menu(step) }
            .padding(.vertical, 3)
    }
    #endif
}

/// Move, archive and delete, for a step's menus.
struct PlanStepOrderButtons: View {
    let plan: PlanModel
    let document: PlanDocument
    let step: PlanStep

    var body: some View {
        Button("Move Up", systemImage: "arrow.up") { plan.move(step.id, up: true) }
            .disabled(PlanStepOrdering.moveUpOperation(stepID: step.id, in: document) == nil)
        Button("Move Down", systemImage: "arrow.down") { plan.move(step.id, up: false) }
            .disabled(PlanStepOrdering.moveDownOperation(stepID: step.id, in: document) == nil)
        Divider()
        Button("Archive Step", systemImage: "archivebox") { plan.apply(.setStepArchived(id: step.id, archived: true), resignFocus: true) }
        Button("Delete Step", systemImage: "trash", role: .destructive) { plan.apply(.deleteStep(id: step.id), resignFocus: true) }
    }
}

/// What the last handoff left: the next action and things only a person can check.
private struct PlanHandoff: View {
    @ObservedObject var plan: PlanModel
    let state: PlanCurrentState

    private var next: String { state.next.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        if !next.isEmpty || !state.needsHumanCheck.isEmpty {
            #if os(iOS)
            Section { rows } header: { header.textCase(nil) }
            #else
            VStack(alignment: .leading, spacing: 8) {
                header.font(.caption.weight(.semibold))
                rows
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .paneCardSurface(cornerRadius: 8)
            #endif
        }
    }

    private var header: some View {
        HStack {
            Text("Current State").foregroundStyle(.paneSecondary)
            Spacer()
            Button("Handoff Log") { plan.section = .log }
                .buttonStyle(.borderless)
                .font(.caption)
                .help("Open the current state summary and handoff log")
        }
    }

    @ViewBuilder private var rows: some View {
        if !next.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Next").font(.caption.weight(.semibold)).foregroundStyle(.paneSecondary)
                    Text(next).font(.callout).lineLimit(3)
                }
                Spacer(minLength: 4)
                Button("Done") { plan.clearNext() }
                    .rowButtonStyle()
                    .controlSize(.small)
                    .help("Clear this handoff note (⌘Z to undo)")
                    .accessibilityIdentifier("PlanClearNextButton")
            }
        }
        if !state.needsHumanCheck.isEmpty {
            ForEach(Array(state.needsHumanCheck.enumerated()), id: \.offset) { index, item in
                VStack(alignment: .leading, spacing: 6) {
                    if index == 0 {
                        Text("Needs Your Check").font(.caption.weight(.semibold)).foregroundStyle(.orange)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        PlanCheckButton(item: item) { plan.completeHumanCheck(at: index) }
                        Text(item).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

// MARK: Dragging on the Mac

#if os(macOS)
private struct PlanStepFrames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

private struct PlanStepDragItem: ViewModifier {
    @ObservedObject var drag: PlanStepDrag
    let id: String

    func body(content: Content) -> some View {
        content
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(key: PlanStepFrames.self, value: [id: proxy.frame(in: .named(PlanStepDrag.space))])
                }
            }
            .offset(y: drag.offset(of: id))
            .zIndex(drag.active.map { "step:\($0.stepID)" == id } == true ? 10 : 0)
    }
}

/// Moves the row itself and opens a gap where it would land, as native lists sort, instead of
/// dragging the system's translucent copy.
@MainActor
private final class PlanStepDrag: ObservableObject {
    static let space = "PlanStepList"

    struct Active: Equatable {
        let stepID: String
        let items: [PlanStepListItem]
        let sourceIndex: Int
        let itemMinYs: [Double]
        let itemHeights: [Double]
        var targetIndex: Int
    }

    /// Row frames without drag offsets. Not published, so measuring never redraws.
    var measuredFrames: [String: CGRect] = [:]
    @Published private(set) var active: Active?
    @Published private var translation: CGFloat = 0
    @Published private var settlingStepID: String?
    @Published private var settlingOffset: CGFloat = 0

    func isDragging(_ stepID: String) -> Bool { active?.stepID == stepID }

    var targetGroup: PlanDocument.StepGroup? {
        active.flatMap { PlanStepOrdering.dropTarget(movingIndex: $0.sourceIndex, toIndex: $0.targetIndex, in: $0.items)?.group }
    }

    func update(stepID: String, items: [PlanStepListItem], translationY: CGFloat) {
        if active?.stepID != stepID {
            guard let source = items.firstIndex(where: { $0.id == "step:\(stepID)" }), source >= 1 else { return }
            let frames = items.compactMap { measuredFrames[$0.id] }
            guard frames.count == items.count else { return }
            settlingStepID = nil
            settlingOffset = 0
            translation = 0
            active = Active(stepID: stepID, items: items, sourceIndex: source, itemMinYs: frames.map { Double($0.minY) },
                            itemHeights: frames.map { Double($0.height) }, targetIndex: source)
        }
        guard let current = active else { return }
        // The row follows the pointer exactly; only the others animate.
        translation = clamped(translationY, for: current)
        let center = current.itemMinYs[current.sourceIndex] + current.itemHeights[current.sourceIndex] / 2 + Double(translation)
        let target = PlanStepOrdering.dragTargetIndex(draggedCenterY: center, sourceIndex: current.sourceIndex,
                                                      itemMinYs: current.itemMinYs, itemHeights: current.itemHeights)
        if target != current.targetIndex {
            withAnimation(.snappy(duration: 0.18)) { active?.targetIndex = target }
        }
    }

    func finish(commit: (PlanDocument.StepGroup, String?) -> Bool) {
        guard let current = active else { return }
        guard current.targetIndex != current.sourceIndex,
              let destination = PlanStepOrdering.dropTarget(movingIndex: current.sourceIndex, toIndex: current.targetIndex, in: current.items) else {
            withAnimation(.snappy(duration: 0.18)) {
                active = nil
                translation = 0
            }
            return
        }
        let settled = PlanStepOrdering.settledTopY(sourceIndex: current.sourceIndex, targetIndex: current.targetIndex,
                                                   itemMinYs: current.itemMinYs, itemHeights: current.itemHeights)
        let rest = CGFloat(current.itemMinYs[current.sourceIndex] + Double(translation) - settled)
        withTransaction(Transaction(animation: nil)) {
            active = nil
            translation = 0
            if commit(destination.group, destination.beforeStepID), abs(rest) > 0.5 {
                settlingStepID = current.stepID
                settlingOffset = rest
            }
        }
        if settlingStepID == current.stepID {
            withAnimation(.snappy(duration: 0.16)) { settlingOffset = 0 }
        }
    }

    /// The plan changed under the drag, or the list went away.
    func cancel() {
        guard active != nil else { return }
        active = nil
        translation = 0
        settlingStepID = nil
        settlingOffset = 0
    }

    func offset(of itemID: String) -> CGFloat {
        guard let active else {
            return settlingStepID.map { "step:\($0)" } == itemID ? settlingOffset : 0
        }
        if itemID == "step:\(active.stepID)" { return translation }
        guard let index = active.items.firstIndex(where: { $0.id == itemID }) else { return 0 }
        return CGFloat(PlanStepOrdering.dragDisplacement(forIndex: index, sourceIndex: active.sourceIndex, targetIndex: active.targetIndex,
                                                         draggedHeight: active.itemHeights[active.sourceIndex]))
    }

    private func clamped(_ raw: CGFloat, for drag: Active) -> CGFloat {
        let source = drag.itemMinYs[drag.sourceIndex]
        let height = drag.itemHeights[drag.sourceIndex]
        let top = drag.itemMinYs[0] + drag.itemHeights[0] - 6
        let bottom = drag.itemMinYs[drag.items.count - 1] + drag.itemHeights[drag.items.count - 1] - height + 6
        return CGFloat(min(max(source + Double(raw), top), max(top, bottom)) - source)
    }
}
#endif
