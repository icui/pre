# iPad gestures, popups and animation

Temporary design proposal, 27 December 2026. Based on the iPad implementation at `79a0293`.

**Status, 27 December 2026.** Implemented in the simulator with the smaller option below: SwiftUI hosts drawn from the committed layout, plus one UIKit layer for movement. Traces showed the SwiftUI canvas already kept a file's text view, selection and draft through a mid-flight reopen, so no UIKit container was needed. In Simulator, 30 quick reversals of an open file dropped from 77 late frames (worst 148 ms) to 25–31 (worst 42–72 ms). Settings over a chat is about the same as before. A terminal with the keyboard up has more late frames (87–97 against 62–70 over 30 cycles), nearly all in UIKit's own keyboard handling. The checks under [How to decide whether to proceed](#how-to-decide-whether-to-proceed) that need touch, a trackpad or frame pacing are still open on a physical iPad. The file references below describe the code before the change.

## Recommendation

Replace the iPad code that coordinates live cards, gestures and transitions. Keep the workspace model, the interaction design and the SwiftUI content of each card. Use a UIKit container to own the live card hosts and a single noninteractive layer above the split view for movement across columns. Try this on one complete interaction before committing to the rest of the rewrite.

The deciding interaction is to swipe a file out of the sidebar, expand it into a pane, pinch it toward the sidebar, then reopen it before the animation finishes. The card should follow one continuous path. The file should be editable immediately in its new location, with its selection and unsaved text intact. An old animation finishing must have no effect on the reopened file.

The fundamental problem is that moving a card also changes which live view exists, where UIKit routes input, and which of two popup stacks supplies the visible entries. Every content type can then introduce a new way for an otherwise ordinary transition to fail. Changing the spring or adding another recognizer guard leaves that coupling in place.

## Evidence and limits

### What the recent fixes tell us

| Interaction | Evidence | Implication |
| --- | --- | --- |
| Pinch with a trackpad | A transform event can arrive without touches. Earlier fixes moved recognition to the stable canvas and deferred minimization until recognition ended. | Keep this improvement. The recognizer must outlive the card it controls. |
| Animate a card while SwiftUI evaluates the scene | Both local simulator crash reports from December 26 show an isolation assertion in the lazy window builder on SwiftUI's async renderer. The main thread was waiting in layout. Commit `a2cc08a` changed the builder. | Keep the preconstructed window content. These reports establish one specific crash cause and predate the fix. |
| Uncover a chat | The recorded watchdog investigation found that changing text selectability installed pointer recognizers and reentered hit testing during a view update. | Configure text interaction at creation. Control occlusion at the container boundary. |
| Minimize and quickly reopen a focused terminal | The recorded hang sample traced reattachment through responder resignation back into SwiftUI layout. Commit `79a0293` releases terminal focus before dismissal. | Keep a single owner of the terminal view. Perform required focus changes outside layout and view updates. |

The last two investigations are recorded in [the native editor notes](../.agents/skills/native-editor/references/sidebar-swipes-popups.md). These are distinct failure mechanisms. A replacement renderer cannot guarantee that unrelated scene or content bugs disappear.

### What is still structurally fragile

**Close and immediately reopen a file.** [IPadModel](../Sources/PreiPad/IPadModel.swift) changes `area` and separately commands `popupMotion`. [PopupMotionCoordinator](../Sources/PreWorkspaceUI/CardMotion.swift) keeps dismissed entries around until a timer expires, normally after 200 ms. [MainAreaCanvas](../Sources/PreiPad/MainAreaView.swift) excludes panes whose entry IDs still belong to those presentations. Opening another popup already has special deduplication logic. Opening the same file as a pane during dismissal can still leave the outgoing presentation in charge of what draws until removal. This is a code-path prediction to check under slow motion.

**Swipe an entry across a visible sidebar divider.** [RootView](../Sources/PreiPad/RootView.swift) shows a temporary surface above the split view. It contains the row label and background. The live content remains in the clipped detail column. Its opacity reaches 100% at 45% of the interpolation. The temporary surface begins fading at 55%, regardless of where the card crosses the divider.

For example, take a row starting at x = −300 in detail coordinates and a popup starting at x = 24. At 45% the left edge is at −154.2 points. It does not clear the divider until about 93%. The label can cover the gap but cannot draw the missing content. There is a second source of cropping inside the card. Scaling content by width and clipping it to an independently interpolated height cuts off part of the body when row and popup proportions differ. These numbers illustrate the geometry, not a measurement from a device.

**Drag a divider in an open project.** The [shared resize gesture](../Sources/PreWorkspaceUI/WorkspaceGestures.swift) supplies a finished flag. The iPad handler ignores it. Each update mutates `area`, whose observer calls `saveLayout()` on the main actor, including JSON encoding and an atomic file write. This is avoidable work during a drag. Its contribution to visible lag needs profiling. It does not establish the cause of pinch freezes.

## Boundaries

| Keep | Change on iPad |
| --- | --- |
| [MainAreaState](../Sources/EditorCore/MainAreaState.swift), MainAreaLayout, SplitGeometry, placement rules, blank slots and restore | Derive the visible layout from one committed workspace state. |
| SwipeTracker, PinchTracker, drop zones, keyboard commands and menu equivalents | Route equivalent actions through one controller with explicit targeting and cancellation. |
| SwiftUI sidebar, navigation split, command palette, settings, chat, editor and terminal content | Give each live card a stable host in the detail canvas. Move presentation and input ownership out of individual content views. |
| Shared labels, colors, radii, stack depth and motion preferences | Replace iPad use of the animated live card and the separate sidebar label animation with one coordinated renderer. |
| Mac presentation and existing on-disk layout format | Keep UIKit and Core Animation details in PreiPad. Retain shared code used on Mac. |

The shared design in [DESIGN.md](../DESIGN.md) remains the interaction reference. This proposal covers workspace cards. System sheets, alerts, menus and popovers keep their native presentation. Preserve the existing sheet dismissal sequencing when a sheet leads to a workspace popup.

## Ownership and rendering

1. **The workspace decides the result.** Apply each accepted action once through the existing placement methods. A transient gesture may preview a result without mutating the workspace. Derive the destination from the resulting layout and popup order. Never reconstruct pane history, focus order or popup return rules in the renderer.
2. **A main-actor presentation controller owns the transition.** It accepts intents from gestures, buttons, commands and drops. It compares the previous and new layout, resolves geometry, assigns an operation identity and owns completion or cancellation. Undo, rename, project changes and asynchronous removals must pass through the same reconciliation boundary.
3. **A stable detail container owns the live views.** Use a UIKit child controller per visible entry with a SwiftUI hosting controller for the content. Keep the same parent when switching between pane and popup. Update role, frame and stacking order in place. Pass the same workspace environment and dependencies that the SwiftUI tree supplies today. Verify keyboard, safe area and accessibility behavior before extending this approach.
4. **One overlay owns the moving pixels.** Place it above the split view in the same scene, below system presentations. Convert row, pane and popup rectangles into its coordinates once per transition. It accepts no input and exposes no duplicate accessibility elements. Resting cards and the command palette stay in detail so an overlaid sidebar remains usable.

A live entry ID and an animation ID serve different purposes. The former preserves the editor. The latter distinguishes consecutive presentations of that editor. A read-only Git peek can have its own presentation identity while the underlying editor remains mounted. A snapshot has no workspace identity or input rights.

Keep hosts while their cards are visible or transferring. Release outgoing hosts when safe and retain durable state in the existing buffer, chat or terminal model. Do not keep every previously opened editor mounted. Discard temporary images on completion, cancellation, backgrounding or workspace replacement.

### Choosing what moves

- During a pinch, transform the current card in place while it fits inside detail. Do not resize the editor, reflow a chat, or repeatedly resize a remote terminal as scale changes.
- For a cross-column transition, move a lightweight visual copy above the split view. Capture outgoing content once if cheap. For a cold open, start with the actual row appearance and prepare the destination at its final size. Avoid waiting for a full chat or terminal snapshot before showing feedback.
- Interpolate the background and corner radius independently. Keep body content at its natural proportions. Reveal it inside the overlay when it fits. If a snapshot is unavailable or expensive, use the header and surface until the destination can be revealed cleanly.
- Hand back to the live host at matching geometry in one transaction. Keep one visible title, shadow and body throughout. A masked reveal may be intentional. An edge cut off by the sidebar divider is a defect.
- Use the visible row only if it is still on screen and unobscured. For a hidden, covered or scrolled-away row, use an in-place transition. Never scroll the sidebar merely to manufacture an endpoint.

A smaller implementation may suffice if the existing SwiftUI canvas preserves host identity under interruption. Prove that with lifecycle traces before replacing it. The essential change is separation of live content and movement. UIKit is the proposed means of controlling that separation.

## Interaction contract

| Event | Expected behavior |
| --- | --- |
| Begin pinch | Resolve the frontmost eligible card at the starting point. Capture its presentation identity. Keep the recognizer on the stable canvas. Ignore drift into another card. |
| Change pinch | Update only the target transform. Use the existing resistance and threshold initially. Crossing the threshold may give feedback but does not remove a card. |
| Spread back or cancel | Restore the resting transform. Preserve layout, focus, selection and scroll position. A failed gesture never commits. |
| End past threshold | After UIKit finishes event delivery, validate the original target. Begin minimization from the current visual scale and position. Never spring to full size first. |
| Swipe sidebar or header | Keep the existing direction and threshold rules. Fire once. Preserve vertical scrolling, trailing close actions, context menus and drag initiation. Leave body selection and scrolling to the content. |
| Expand a popup | Resolve the pane through MainAreaState. Return to the original split when permitted. Preserve the editor across the role change. |
| Dismiss a stacked popup | Reveal the previous card. Restore a borrowed pane when the model says to do so. Only a base popup with a valid row travels to the sidebar. |
| Minimize a pane | Leave its blank slot and restore affordance. Preserve edits and ongoing work. Keep existing behavior for an empty chat. |
| Close from sidebar | Keep the confirmation and undo rules for live work. A minimize gesture never substitutes for a confirmed close. |
| Drag to split or replace | Give drag ownership of the interaction until drop or cancellation. Keep the existing drop zones. Restore input and remove highlights on every exit path. |
| Drag divider | Preview fractions locally. Commit the final fraction once on release. Discard the preview on cancellation. Double tap still resets the split. |

### Interruptions

Use three transient phases per moving card. At rest, geometry and input follow the committed workspace. While tracking, the gesture owns visual feedback only. While settling, an animator carries a visual representation to the committed destination or back to rest.

On acceptance, capture the current visual geometry before changing role or releasing the source. Transfer focus if required, commit the workspace action once, and start the transition. Completion only removes visual resources and reveals the already chosen destination. Use an animator completion callback with an operation identity check. A timer must never decide when an entry can reappear.

- **Reopen during dismissal.** Sample the current on-screen geometry, invalidate the old completion, then retarget from that geometry. A new pane must not wait for the old popup to disappear. Repeated input must leave a single live editor.
- **Change the target during a pinch.** If a command closed or replaced that presentation, discard the old gesture's eventual release. A new popup with the same entry ID is a different target.
- **Rotate, resize the window or show the keyboard.** Recalculate endpoints against the new bounds. If the source vanished, settle directly to the committed layout. Never finish at a stale row rectangle.
- **Switch projects or leave the scene.** Cancel tracking, remove transient visuals and reconcile with the current workspace. Returning to the app must not require an extra tap to clear an invisible blocker.
- **Reduce Motion.** Use the same commit and cleanup paths with immediate geometry and a short fade where appropriate. Never depend on an animation running to restore input.

### Focus, hit testing and work during motion

Keep focus on a continuing editor when possible. If a focused native view must leave the hierarchy, explicitly resign before detaching it. Restore focus only if the destination is still active and the person has not focused something else. Avoid adding recognizers, changing selectability or moving a first responder from a representable update or layout callback.

The top popup owns interaction inside its bounds. Backdrop dismissal, tapping a recessed card, sidebar actions and drag destinations remain distinct. Covered content must not accept stray taps or duplicate accessibility focus. Check text selection, marked text, undo, list buttons and hardware keyboard commands after every handoff.

Keep per-frame changes local to the renderer. Avoid publishing workspace-wide changes, writing layouts, building snapshots or encoding data on each gesture sample. Persist settled state using the existing per-device layout format. If writes move off the main actor, serialize them by workspace and verify that an older write cannot overwrite a newer layout.

## How to decide whether to proceed

**Record the baseline first.** Use the same physical iPad, OS build, window size, refresh rate, project and content for both versions. Compare cold open separately from repeated transitions. Record input to first visible movement, frame hitches, main-thread stalls, layout writes, live host creation and destruction, terminal resize events and retained snapshot memory. Use Instruments and temporary signposts around gesture acceptance, layout commit, host attachment and animation completion. Keep measurements free of screenshot bursts.

**Prove one complete route.** Exercise sidebar → popup → pane → pinch → immediate reopen through the proposed controller. First use a file with a selection and unsaved changes. Then use Settings over a long chat and a focused terminal with scrollback. Include buttons and keyboard commands to establish that the fixes belong to presentation rather than a particular recognizer.

| Check | Pass condition |
| --- | --- |
| Repeat the route 30 times each with touch and trackpad, including rapid reversals | No crash, freeze, blocked input, duplicate card, stale completion or lost work. Each accepted gesture produces one action. |
| Slow down the row transition and inspect both directions | A continuous surface crosses the divider. No chopped edge, duplicate title, blank flash or jump back to full scale. |
| Pinch short of threshold, cross then reverse, and cancel | No layout commit. Selection, scroll position and focus survive. |
| Open stacked entries, return to a recessed card, expand and undo a sidebar close | Visible order, active keyboard target and pane restoration agree with MainAreaState. |
| Cover and uncover chat, reopen a focused terminal, type into an editor | Text selection and keyboard input still work. No responder cycle, repeated terminal resize during scaling or duplicate native view. |
| Drag a divider continuously, release, then reopen the project | No layout writes during tracking. One settled fraction is saved and restored. |
| Rotate, hide the sidebar, change window size, background, enable Reduce Motion and use VoiceOver | Final geometry is usable. No stale overlay, unreachable control or duplicate accessibility element. |
| Compare traces at normal speed | Feedback begins promptly, repeated transitions have fewer hitches than baseline, and live hosts and snapshots do not accumulate. Report actual timings and device details. |

Simulator fixtures `-PreiPadFixture sample -PreiPadLayout split` and `-PreiPadFixture sample -PreiPadLayout chat` provide repeatable starting content. Use `-PreAnimationScale 12` for geometry inspection only. Keep the new renderer responsive to that existing diagnostic setting. Real trackpad transforms, touch feel and frame pacing require hardware. A simulator pass alone is insufficient.

For the transition state machine, cover cancellation, a stale completion after reopen, a changed target before release, and a workspace switch during settling with targeted deterministic checks. Keep geometry and state rules independent of UIKit where practical. Verify rendering and responder behavior in the app.

**Decision gate.** Expand to the remaining stack, drag and split interactions only if the first route preserves state, eliminates the observed clipping and interruption failures, and improves measured responsiveness. If a stable SwiftUI host plus the overlay meets those conditions, keep that simpler implementation. If stalls persist with motion disabled, profile the content or persistence path separately before replacing more UI.

Once the replacement covers the existing behavior, remove superseded iPad animation code and any temporary diagnostics. Leave Mac rendering intact. Update the relevant help topic if observable behavior changes. Retire this note when the decision and verification criteria are recorded in the workspace plan or the proposal is dropped.
