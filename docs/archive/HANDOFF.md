

## Native in-place drag sorting for Plan step list · 2026-11-30

- **Milestone / Request** — Fix shaky drag-reorder in the Plan pane and replace the translucent OS drag preview with native in-place list sorting (`in the plan UI, fix the issue that list is shaky when dragging an entry a certain locations` + `do not include translucent list preview during dragging, make it look more like the way native list sort`).
- **Changes** —
  - `Sources/EditorCore/PlanPaneState.swift`: added `PlanStepListItem` and pure in-place drag geometry/ordering helpers on `PlanStepOrdering` (`flatListItems(in:)`, monotonic `dragTargetIndex(draggedCenterY:sourceIndex:itemMinYs:itemHeights:)`, `dragDisplacement`, `settledTopY`, and `dropTarget(movingIndex:toIndex:in:)`).
  - `Sources/Pre/PlanUI.swift`: added `animated: Bool = true` to `applyPlanOperations` and `dropPlanStep` so committing an already-repositioned in-place drag updates the model in a non-animated transaction without double-animating surrounding rows.
  - `Sources/Pre/PlanView.swift`: replaced `.draggable` / `.dropDestination` in `PlanStepListColumn` with a single flat `ForEach` of `PlanStepListItem`s driven by `DragGesture(minimumDistance: 5, coordinateSpace: .named("PlanStepList"))` and `PlanStepDragState`. During drag, layout frames stay frozen (measured via non-`@Published` `PlanStepFramePreferenceKey`), the grabbed row stays solid and opaque with subtle shadow + accent border tracking 1:1 with the pointer, neighboring rows and group headers spring-slide out of the way in real time, the destination group header tints gently, and release smoothly settles the card into its slot while committing one atomic undoable `PlanOperation`.
  - `Tests/EditorCoreTests/PlanPaneTests.swift`: added `inPlaceDragListGeometryIsMonotonicAndMapsCrossGroupDrops`.
- **Verified** —
  - `timeout 240 scripts/test.sh --filter PlanPaneTests` passed 6/6 tests (0.011 s).
  - `timeout 240 scripts/build-app.sh` built and signed `build/Pre.app`.
  - Verified live in `build/Pre.app` (`scripts/open-fixture-app.sh`) on a 4-step scratch workspace: tap selects a step without triggering drag; dragging within `Next` lifts the solid opaque card (no translucent OS preview) with `0.00 pt` held jitter and slides neighboring rows cleanly in place; dragging across group headers into empty `Now` and down into `Done` updates status/order atomically and reverts in one `⌘Z`; inspected cropped mid-drag captures for within-group and cross-group sorting. Quit Pre and confirmed `! pgrep -x Pre`.
- **Needs human check** — Physical trackpad drag-to-sort feel across populated and empty groups in `PlanStepListColumn`.
- **Next** — Start step **19h (Agent plan access and proposals)** as written in Current state.


## Review of 20b changes · 2026-11-30

Human asked to check uncommitted changes. Static review found two issues in `Sources/EditorCore/RunSnapshots.swift`: final-newline-only edits produce a changed-file row with no hunks; inserting a path before the 20,000-file cutoff can falsely report an existing file as deleted. No product code changed.

Verification: `timeout 180 scripts/test.sh --filter RunSnapshotTests` encountered a sandbox-denied Swift module cache (`/Users/ccui/.cache/clang/ModuleCache`); no passing test result. No app or provider CLI launched; process inspection was denied by the sandbox. Current state, human checks and Next remain unchanged (20c).
