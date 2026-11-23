# Implementation handoff

## Current state

Keep this block short (about 3 KB): what the next agent needs today. Durable findings belong in `.agents/skills`, decided design in DESIGN.md, and history in the log below and in `docs/archive/HANDOFF.md` (planning through step 2e, plus the full old Current state).

- **Last verified step** — Step 7b follow-up, one file card with File, Unstaged and Staged segments and File › Compare with Last Commit. Changes rows open the matching segment in panes and popups. Verified the last-hunk empty state in the bundled app. 190 tests passed. The file-mode chooser is a custom Xcode-style capsule (`FileModePicker` in `PopupLayer.swift`), verified in light and dark.
- **Next** — Continue PLAN.md step 7 with the source-control skill. Add discard with confirmation in Changes. In a scratch repo with an `MM` file, verify Cancel keeps both diffs and confirming discard removes only the unstaged edits. Commit, branches and remote operations follow.
- **Swipe-to-hide** — A committed left swipe on a persistent entry now latches a Hide button (Remove for a reference folder) instead of hiding at once, like Save/Discard on unsaved files (`SidebarSwipeActions` in `EditorCore`). Step 7 remains Next.
- **Sidebar opening** — Directional zoom committed in `1343f3e`; the stationary replacement fade was reverted. DESIGN.md §Interaction now recommends Core Animation for UI zoom-ins. `CoreAnimationCardOpener` opens panes with a subtle 92% → 100% zoom and up to 32 pt of slide along the clicked row’s direction on a quicker 0.14 s pane-opening spring; popups still grow from the row. Sidebar returns use 0.42 s for pane minimization and popup dismissal (including swipe release). A minimizing pane fades out over the first 45% of the return trip, reaching half its original width and height at fade-out. Normal-speed feel needs human judgment.
- **Verification budget** — Check UI with numbers before pictures, crop captures (`scripts/capture-window.sh out.png x,y,w,h`), and hand a visual problem to the human after three build-and-look rounds. See the native-editor skill. Quit Pre at the end of every agent task.
- **Decisions to keep** — Sidebar icons are all gray; color means state only (selection, focus, badges, Git status). No animation overshoots: every spring has bounce 0 (human's decision). The unified input box sits in the main area's title bar, with ⌘K to focus it and Esc to return focus. Esc and blank clicks go through `WorkspaceWindowModel.escape()`. Card content is never scaled above 1. Windows are one per main folder, with reference folders in `.pre/references.json`. Bundle ID `dev.ccui.pre`, signing identity "Pre Local Signing", deployment target macOS 26 (gate macOS 27 APIs with `#available`).
- **Toolchain** — macOS 27.2.1, Command Line Tools only, Swift 6.4.2, macOS SDK 27.2. `@State`, `@Entry` and `#Preview` don't compile here; see the native-editor skill. AFM3 findings live in the interface-intelligence skill.
- **Open questions** — The open questions in DESIGN.md (status bar and toolbar, per-entry first-open location, close confirmation, persistent entry order, Just type confirmation UI, terminal scope, and others). Split proportions are session-only; saving them in `.pre/main-area.json` has no step yet.

**Needs human check (carried forward)**
- Physical trackpad: left-swipe spring-back and the sidebar toggle settle without a bounce and still feel quick; a swipe after a drop still works (popup opening, fast-swipe zoom and expanding confirmed smooth on `main`).
- Proxy icon no longer flashes when collapsing the sidebar with a folder open.
- Disk sync with real agent or Git workflows against open buffers; the disk banner in light mode and in narrow popups.
- Marked text with an input method in a highlighted editor (candidate window and selection).
- Git colors in light mode (status letters, darkened cyan hunk headers and yellow commit line) and a sidebar file badge on a selected row (drawn white).
- Highlight colors on real projects in both appearances, especially the new teal (types, keys, links) and orange (attributes, decorators, `$VARS`, markers).
- Physical trackpad: left swipe on a persistent row (Changes, the main folder, a reference) latches a gray Hide (Remove) button and feels like the Save/Discard reveal.
- Window dragging by the title bar (synthetic drags can't move windows).
- Settings window (`⌘,`) in light mode, and confirming Finder double-click launch on `~/Applications/Pre.app` shows no unexpected filesystem prompts.

## Log

Older entries are in `docs/archive/HANDOFF.md`.

## Sidebar · Neutral icons · 2026-11-23

**Request** — The per-kind colors (orange Swift, purple chats, indigo builds) seemed arbitrary and confusing to new users.

**Changed** — Removed `SmartEntry.iconStyle`. `SmartEntryRow` draws every icon in `.secondary`, or white on an emphasized selection. DESIGN.md §Sidebar now says the symbol shape identifies the kind and color appears only for state.

**Verification** — `swift build` and `scripts/build-app.sh` passed. Opened `build/Pre.app --args -PreSidebarFixture midTask` and cropped the sidebar. Every icon was gray, while badges such as needs-you, the failed build and `M` kept their colors. Quit Pre and verified exit.

**Next** — Continue step 7 with discard confirmation and check Cancel and Discard against a partially staged file.

## Sidebar · Fixed icon colors · 2026-11-23

**Request** — Stop tying sidebar icon colors to the system accent color.

**Changed** — `SmartEntry.iconStyle` in `Sources/Pre/SmartEntrySidebar.swift` is now used in `SmartEntryRow`. Chats are purple, builds indigo and `.swift` files orange (matched on the URL, or the title when there's no URL). Everything else uses `.secondary` gray. Emphasized selection still draws icons white. The accent color remains for the selection pill, focus, drop targets and the needs-you badge. DESIGN.md §Sidebar records the rule.

**Verification** — `swift build` and `scripts/build-app.sh` passed. `open build/Pre.app --args -PreSidebarFixture midTask`, then cropped the sidebar to `build/screenshots/sidebar-icons.png`. Folders, Changes, terminal, commit and recently closed showed gray, chats purple, the build indigo, and Lexer.swift and Tokens.swift orange. Quit Pre and verified exit.

**Needs human check** — Whether the system purple for chats is too loud, and whether the orange Swift icon next to the orange `M` badge is acceptable. Light-mode colors weren't checked.

**Next** — Continue step 7 with discard confirmation and check Cancel and Discard against a partially staged file.

## Step 7b follow-up · Xcode-style flat file chooser · 2026-11-23

**Request** — Make the File/Unstaged/Staged chooser look more like the latest Xcode toolbar groups, without much shadow; mostly but not fully flat.

**Changed** — `FileModePicker` in `Sources/Pre/PopupLayer.swift` is now SwiftUI instead of `NSSegmentedControl`. It's a capsule (white in light mode, 7% white in dark mode) with a 0.5 pt separator edge and a 6% black shadow with a 1.5 pt radius. Each 34 × 24 pt symbol shows a gray `.fill.secondary` pill when selected and a quaternary fill on hover. A thin separator sets the temporary Comparison segment apart. Tooltips, accessibility labels and the selected trait remain. DESIGN.md wording updated.

**Verification** — `swift build` and `scripts/build-app.sh` passed. In a scratch repo `/tmp/pre-seg` with an MM file, opened mm.txt. File › Compare with Last Commit showed four segments with the separator (dark crop `build/screenshots/seg-dark.png`). Relaunched with `-NSRequiresAquaSystemAppearance YES`. Clicking the Staged button through Accessibility selected its pill (`build/screenshots/seg-light.png`). Quit Pre and verified exit.

**Needs human check** — Whether the dark-mode lift (7% white) and the light-mode shadow are the right strength, given that the white capsule sits on a white pane header in light mode.

**Next** — Continue step 7 with discard confirmation and check Cancel and Discard against a partially staged file.

## Step 7b follow-up · Native file-mode chooser · 2026-11-23

**Request** — Use Xcode as a reference for a more native file segment.

**Changed** — The shared pane and popup header in `Sources/Pre/PopupLayer.swift` uses a select-one AppKit segmented control with SF Symbols, per-segment tooltips and accessibility descriptions. The design reference is Apple’s [Xcode 27 editor-mode chooser at 1:40](https://developer.apple.com/videos/play/wwdc2026/258/?time=100). DESIGN.md records the presentation.

**Verification** — `scripts/build-app.sh` produced the signed bundle. Opened a scratch MM file from Changes. System Events reported File, Unstaged and Staged at 90 × 24 pt with Unstaged selected. Clicking Staged selected its segment and showed the staged edit. File › Compare with Last Commit selected the temporary fourth segment at 120 × 24 pt. Clicking File returned the editable text area. Inspected one crop via `scripts/capture-window.sh /tmp/pre-picker-toolbar.png 892,48,185,42`. Quit Pre and verified exit.

**Needs human check** — Whether the dashed and checked square icons communicate Unstaged and Staged at a glance.

**Next** — Continue step 7 with discard confirmation and check Cancel and Discard against a partially staged file.

## Design · Future file viewing modes · 2026-11-23

**Request and decision** — Recorded the preference for adding new file viewing modes to the file pane’s segmented control in DESIGN.md, with Staged and Unstaged as the precedent and Markdown preview as a future example.

**Verification** — Reviewed the file-pane paragraph and ran `git diff --check` successfully.

**Next** — Continue step 7 with discard confirmation and verify Cancel and Discard on a partially staged file.

## Step 7b follow-up · File view segments · 2026-11-23

**Request** — Unify file editing and staged/unstaged review in a segmented file card and keep the combined comparison in the File menu.

**Changed** — `FileViewMode` in EditorCore defines which segments appear. `PopupLayer.swift` renders the shared picker, `MainArea.swift` renders the selected representation and `WorkspaceWindow.swift` remembers the selection per file within the window. Hunk actions use the existing Git diff implementation. DESIGN.md records the file-card behavior.

**Verification** — `swift build`, `scripts/test.sh` (190 tests) and `scripts/build-app.sh` passed. In the signed bundle, clicked the Unstaged row of an MM file, then Stage Hunk. The same card showed “No unstaged changes.” and Git reported only staged edits. Clicked Staged, saw both added lines, invoked File › Compare with Last Commit, then clicked File and verified the editable text area returned. Clicked the Staged row and used its Open as Popup menu item, verifying the staged patch and picker in both placements. Quit Pre and verified exit.

**Needs human check** — Segment fit in very narrow split panes and popups.

**Note** — Comparison appears as a segment only while selected. Files outside the opened main folder still use the standalone Git diff. Markdown preview is a future representation.

**Next** — Add discard with confirmation in Changes. Verify Cancel preserves both diffs of an MM file and Discard removes only its unstaged edits in a scratch repo.

## Step 7b · Stage and unstage a hunk · 2026-11-23

**Request** — Proceed with the hunk-staging increment of step 7.

**Changed** — `GitHunkPatch` in EditorCore preserves the patch bytes for the selected hunk. The Staged and Unstaged diff views in `GitWorkspace.swift` send the patch to Git on stdin and refresh after completion. Buttons appear on complete text patches with supported file headers. Rename and mode-change patches keep their whole-file controls.

**Verification** — `swift build`, `scripts/test.sh` (189 tests), and `scripts/build-app.sh` passed. In the signed bundle, opened Changes and used the file row’s Open Unstaged Diff menu item on an MM file with two unstaged hunks. Pressed the first Stage Hunk button via Accessibility. The view refreshed to one button. `git status --short` remained MM, `git diff --cached` contained only the line 2 edit and `git diff` contained only the line 38 edit. Open Staged Diff showed one button. Pressed Unstage Hunk, saw “No differences.” and verified both edits remained in the worktree. Quit Pre and verified exit.

**Needs human check** — Hunk control spacing in narrow popups.

**Note** — Whole-file staging and the combined file preview retain their prior behavior.

**Next** — Implement discard with confirmation and check Cancel and Discard against an MM file with independent staged and unstaged edits.

## Step 2 follow-up · Try 50% minimize shrink · 2026-11-23

**Request / changes** — `MainAreaTree.popupCard` now sizes a minimizing pane independently of its slide toward the row. It reaches half width and height at the existing fade cutoff. Duration stays 420 ms.

**Verification** — `scripts/build-app.sh` built and signed the bundle; `git diff --check` passed. Numerically checked scale at start, halfway to fade-out, at fade-out, and at the row (100%, 75%, 50%, 50%). Normal-speed feel not visually checked.

**Next** — Resume step 7 hunk staging as described in Current state.

## Step 2 follow-up · Tune visible minimize shrink to 30% · 2026-11-23

**Request / changes** — Adjusted the minimize inset in `Sources/Pre/MainAreaTree.swift` so each dimension reaches 70% of its starting value at fade-out. The 420 ms duration and slide toward the row are unchanged.

**Verification** — `scripts/build-app.sh` built and signed the app; `git diff --check` passed. Shrink verified from the interpolation, not visually.

**Next** — Resume step 7 hunk staging as described in Current state.

## Step 2 follow-up · Increase pane minimize shrink · 2026-11-23

**Request / changes** — Doubled the minimizing pane’s inset in `MainAreaTree.popupCard`: by the existing fade cutoff, width and height have decreased by 14.4% instead of 7.2%. No timing, slide or popup changes.

**Verification** — `scripts/build-app.sh` built and signed the bundle; `git diff --check` passed. Normal-speed feel not visually checked; Pre verified exited.

**Next** — Resume step 7 hunk staging as described in Current state.

## Step 2 follow-up · Restore 420 ms sidebar returns · 2026-11-23

**Request / changes** — `SwipeController.minimizeView` and `dismissPopup` use the 420 ms spring duration and matching cleanup. Swipe dismissal retains release velocity using the same duration for SwiftUI and Core Animation. Opening stays at its previous speed; the pane minimize fade and geometry are unchanged.

**Verification** — `scripts/build-app.sh` built and signed `build/Pre.app`; `git diff --check` passed. No visual timing check; Pre verified exited.

**Next** — Resume step 7 hunk staging as described in Current state.

## Step 2 follow-up · Match pane minimize timing to opening · 2026-11-23

**Request / changes** — `SwipeController.minimizeView` now uses `Motion.paneOpen` and schedules cleanup with `Motion.paneOpenDuration`. Timing changes from 200 ms to 140 ms; shrink, fade and popup dismissal are unchanged.

**Verification** — `scripts/build-app.sh` built and signed the bundle. No new visual check for this timing-only adjustment; Pre verified exited.

**Next** — Resume step 7 hunk staging as described in Current state.

## Step 2 follow-up · Reduce the visible shrink on minimize · 2026-11-23

**Request / changes** — `MainAreaTree.popupCard` keeps the row center as the direct minimize destination but interpolates size toward 84% of the pane instead of the row’s dimensions. At the existing fade cutoff (45% travel), the pane is still 92.8% of its original size. Timing, slide, popup gestures and Reduce Motion are unchanged.

**Verification** — `scripts/build-app.sh` built and signed the app. In `open -n build/Pre.app --args -PreSidebarFixture minimal`, clicked Changes with `swift scripts/pointer.swift click 62 90`, pressed “Minimize to Sidebar” through Accessibility, then clicked the same row again. System Events reported the pane gone and then Changes back.

**Needs human check** — Normal-speed feel of the reduced zoom.

**Next** — Resume step 7 hunk staging as described in Current state.

## Step 2 follow-up · Faster pane minimization with an early fade · 2026-11-23

**Request / changes** — `SwipeController.minimizeView` uses the 0.20 s layout spring and matching cleanup rather than the 0.42 s popup spring. `MainAreaTree` fades the entire minimizing card using its interpolated fraction; opacity reaches zero after 45% of the geometry change. Opening, popup gestures and the no-row fallback are unchanged.

**Verification** — `scripts/build-app.sh`; `open -n build/Pre.app --args -PreSidebarFixture minimal`; `swift scripts/pointer.swift click 62 90`, AX press on “Minimize to Sidebar”, then repeat the sidebar click. System Events reported the Changes pane gone after minimize and back after reopening.

**Needs human check** — Normal-speed feel of the shorter exit and earlier fade.

**Next** — Resume step 7 hunk staging as described in Current state.

## Step 2 follow-up · Revert the replacement fade and shorten pane opening · 2026-11-23

**Request / changes** — Restored the transition from `1343f3e` in `MainAreaTree.swift`. Direct sidebar opens now use `Motion.paneOpenDuration` (0.14 s rather than 0.20 s) for the CA zoom/slide and its accompanying layout change. Popup, swipe and unrelated layout timings are unchanged.

**Verification** — `scripts/build-app.sh` succeeded. In `open -n build/Pre.app --args -PreSidebarFixture minimal`, `swift scripts/pointer.swift click 62 90` then `swift scripts/pointer.swift click 62 62` replaced the pane; System Events reported Changes then pre.

**Needs human check** — Normal-speed feel of the shorter spring.

**Next** — Resume step 7 hunk staging as described in Current state.

## Step 2 follow-up · Fade the replaced view in place · 2026-11-23

**Request / changes** — Committed the previous sidebar zoom and design notes (`1343f3e`), then separated insertion and removal transitions for docked cards in `MainAreaTree.swift`. SwiftUI retains the outgoing card for an opacity-only ease-out over `Motion.layoutDuration`. Incoming CA motion and popup transitions are unchanged; no duplicate editor or delayed model mutation.

**Verification** — `scripts/build-app.sh`; `open -n build/Pre.app --args -PreSidebarFixture minimal -PreAnimationScale 16 -PreSwipeDebug YES`; `swift scripts/pointer.swift click 62 90` (Changes), then `swift scripts/pointer.swift click 62 62` (Home). Crops (`screencapture -x -R 423,241,155,43`) before/during replacement retained the old header's 706 sampled edges at zero offset as mean contrast fell 0.529 → 0.494 → 0.068. System Events read Home after handoff. Quit Pre and verified exit.

**Needs human check** — Normal-speed balance between the stationary fade and entering zoom.

**Next** — Resume step 7 hunk staging as described in Current state.

## Step 2 follow-up · Slide from the clicked entry’s direction · 2026-11-23

**Request / changes** — Make the slide more obvious and directional. `SwipeController.PaneOpening` captures the visible row center before placement. `MainAreaTree` starts its CA pane opening toward that point by up to 32 pt (capped at 8% of the shorter pane dimension), preserving the 92% zoom and layout spring.

**Verification** — `scripts/build-app.sh`; `open -n build/Pre.app --args -PreSidebarFixture overflow -PreSwipeDebug YES`; `swift scripts/pointer.swift click 62 90` then `swift scripts/pointer.swift click 62 575`. CA frames showed center displacements of (28.4 right, 14.7 down) and (29.9 right, 11.4 up), respectively, each 32 pt in total.

**Needs human check** — Whether the stronger directional cue feels right at normal speed.

**Next** — Resume step 7 hunk staging as described in Current state.

## Step 2 follow-up · Add a short slide to the click zoom · 2026-11-23

**Request / changes** — Layer a subtle zoom and slide onto the existing pane opening. `MainAreaTree.swift` starts the click animation at 92% instead of 94%, offset toward the leading edge by at most 8 pt (less in narrow splits). Same fade, CA layout spring and Reduce Motion behavior; no change to popup gestures.

**Verification** — `scripts/build-app.sh`; `open -n build/Pre.app --args -PreSidebarFixture minimal -PreSwipeDebug YES`; `swift scripts/pointer.swift click 62 90`. Logged start `(265.52,72.56,782.46,610.88)` and end `(239.5,46,850.5,664)`: center moved 8 pt right, 0 vertically. System Events read Changes after handoff.

**Needs human check** — Normal-speed feel of the combined zoom and slide.

**Next** — Resume step 7 hunk staging as described in Current state.

## Step 2 follow-up · Soften sidebar click-to-pane motion · 2026-11-23

**Request / changes** — Keep Core Animation for opening panes but restore the earlier subtle movement. `MainAreaTree.swift` uses a centered starting rectangle at the original 94% insertion scale. `SwipeController.swift` supplies the bounce-free layout spring (0.2 s parameter), not the popup spring. Popup gesture geometry and Reduce Motion handling are unchanged.

**Verification** — `scripts/build-app.sh`; `open -n build/Pre.app --args -PreSidebarFixture minimal -PreSwipeDebug YES`; `swift scripts/pointer.swift click 62 90`. The CA log showed 799.47 × 624.16 → 850.5 × 664 with no center displacement, and System Events reported Changes after handoff.

**Needs human check** — Whether the restored click movement feels subtle enough at normal speed.

**Next** — Resume step 7 hunk staging as described in Current state.

## Step 2 follow-up · Record the zoom-in design rule · 2026-11-23

**Request / changes** — Committed the verified sidebar-to-pane zoom (`f180aaa`), then documented a preference, not a requirement, for Core Animation on UI zoom-ins in `DESIGN.md` §Interaction. The design note is separate from the implementation commit.

**Verification** — `git commit` reported eight files committed on `main`. The subsequent change is documentation only; no new runtime checks were needed.

**Next** — Resume step 7 hunk staging as described in Current state.

## Step 2 follow-up · Zoom from sidebar to main view · 2026-11-23

**Request / changes** — Use Core Animation for the direct sidebar-to-view zoom. `SwipeController` captures the mounted row on sidebar open or selection; `MainAreaTree` supplies the final split rectangle to the shared opener in `PopupLayer.swift`. The docked pane takes over on settle or input. Existing panes are focused without replay; Reduce Motion skips the zoom.

**Verification** — `scripts/build-app.sh` built and signed `build/Pre.app`. With `-PreSidebarFixture minimal -PreSwipeDebug YES -PreAnimationScale 5`, `swift scripts/pointer.swift click 62 90` opened Changes; the CA log recorded `(16,84,197.5,20)` → `(239.5,46,850.5,664)`. Right-click Home (`62 62`) → Open to the Right produced a distinct CA target `(669.75,46,420.25,664)`; System Events read both Changes and Home after handoff.

**Needs human check** — Normal-speed motion and perceived continuity when opening a file into a pane.

**Next** — Resume step 7 hunk staging as described in Current state.

## Step 2 follow-up · Confirm hiding a persistent entry by swipe · 2026-11-23

**Human request** — Swiping left on a persistent entry should confirm like an unsaved file does, with a button named Hide.

**Changes** — `SidebarSwipeActions` (`Sources/EditorCore/SidebarClose.swift`) decides what a committed left swipe reveals: `.saveOrDiscard` for unsaved files, `.confirm("Hide")` for persistent entries, `.confirm("Remove")` for reference folders, nil (close at once) otherwise. `SwipeController` replaces `needsCloseConfirmation` with `swipeActions`, sizes the reveal per kind (`SwipeActionMetrics.revealWidth(_:)`), remembers `revealedActions`, and adds `performConfirmRevealedClose` (same close path and ⌘Z undo as before). `SidebarEntryRow` renders one 50 pt `Hide` (64 pt `Remove`) button. Follow-up: all swipe buttons (Save, Discard, Hide) restyled as neutral gray 6 pt rounded rectangles with primary text, like Calendar's Decline / Maybe / Accept; capture `build/screenshots/hide-calendar.png` confirmed the Hide look. Recent files still close immediately.

**Verification** — `scripts/test.sh`: 188 tests passed (new `leftSwipeAsksBeforeHidingPersistentEntriesAndDiscardingEdits`). In `build/Pre.app -PreSidebarFixture minimal`: `swift scripts/swipe.swift 62 90 -120 0 12` on Changes → cropped capture shows the row latched with a red Hide button; AX press on the `Hide` button → Changes row gone, Edit menu reads "Undo Hide Changes"; ⌘Z → Changes back; swipe again then `swipe.swift 62 90 80 0 8` (right) → Hide button gone, row stays. Untested in app: the Remove label on a reference folder, and Save/Discard on a dirty file after the refactor (same code path, now keyed on `.saveOrDiscard`).

**Needs human check** — Trackpad feel of the Hide reveal.

**Next** — Unchanged: Step 7 hunk staging (see Current state).

## Step 7a · Stage and unstage files in Changes · 2026-11-23

**Request** — "take over the current implementation of next step": finish and verify the in-progress staging work from the previous session.

**Changed**
- `Sources/EditorCore/GitIndexCommand.swift`: arguments for staging (`add --all --`) and unstaging (`restore --staged --`, or `rm --cached -r` before the first commit), including both paths of a rename. Tests in `Tests/EditorCoreTests/GitIndexCommandTests.swift` run real Git on temp repos (partial staging, rename, deletion, untracked, dash and space paths, no HEAD).
- `Sources/Pre/GitWorkspace.swift`: `runGitAction` (takes the index lock, no `GIT_OPTIONAL_LOCKS`, refreshes status through `runProcess`), `stage`/`unstage`, `GitWorkspace.changes(in:)`. In `GitContent`, each row has a ⊕/⊖ button and a context-menu item. Each group header has Stage All / Unstage All / Mark All Resolved (Conflicts stage via `git add`). A failed action shows Git's stderr in red with Dismiss (`WorkspaceWindowModel.gitActionError` in `WorkspaceWindow.swift`).

**Verification**
- `swift build` clean. `scripts/test.sh`: 187 tests in 21 suites passed.
- `build/Pre.app` with `/tmp/pre stage` (`-dual.txt` `MM`, untracked `--` and `untracked.txt`), clicks via `scripts/pointer.swift`, checked with `git status --porcelain`: ⊖ on staged `-dual.txt` → ` M` (worktree `a b c` intact) and the Staged section disappeared. Untracked Stage All → `A  --`, `A  untracked.txt`. ⊖ on `--` → `?? --`. ⊕ on `-dual.txt` → `M `. With a stale `.git/index.lock`, ⊕ showed "fatal: Unable to create '…/index.lock': File exists. Another git process…" inline, the list stayed usable, and Dismiss cleared it. An open Staged diff for `-dual.txt` went from the `+b +c` hunk to "No differences." after unstaging.

**Needs human check**
- How the row buttons and header buttons look (placement, light mode), and whether clicks near them feel right in the List.

**Note**
- SwiftUI List rows in Changes don't expose button labels to System Events `entire contents`. Drive them by position (the buttons sit at the row's right edge, about x = window width − 34).
- The Staged diff refresh was checked with an unstage from the shell because Changes was behind the diff view. In-app actions take the same `refreshGit` → `gitRevision` path.
- Hunk staging is not done yet.
- Not committed.

**Next** — Hunk staging, as in Current state.
