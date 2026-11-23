# Implementation handoff

## Current state

Keep this block short (about 3 KB): what the next agent needs today. Durable findings belong in `.agents/skills`, decided design in DESIGN.md, and history in the log below and in `docs/archive/HANDOFF.md` (planning through step 2e, plus the full old Current state).

- **Last verified step** — Step 7a, file-level staging and unstaging in Changes (row ⊕/⊖ buttons, row context menu, Stage All / Unstage All / Mark All Resolved per group, Git's message shown inline on failure). Step 6 (read-only Git) before it (187 tests).
- **Next** — Continue PLAN.md step 7 with the source-control skill: hunk staging and unstaging (build a patch, `git apply --cached`, `-R` to unstage) from the Staged/Unstaged diff views, starting with a file modified in both index and worktree. It works when staging one of two hunks leaves `MM` with each diff showing one hunk. Then discard with confirmation, commit, branches, fetch/pull/push against a scratch repo and a local bare remote.
- **Swipe-to-hide** — A committed left swipe on a persistent entry now latches a Hide button (Remove for a reference folder) instead of hiding at once, like Save/Discard on unsaved files (`SidebarSwipeActions` in `EditorCore`). Step 7 remains Next.
- **Sidebar opening** — Directional zoom committed in `1343f3e`; the stationary replacement fade was reverted. DESIGN.md §Interaction now recommends Core Animation for UI zoom-ins. `CoreAnimationCardOpener` opens panes with a subtle 92% → 100% zoom and up to 32 pt of slide along the clicked row’s direction on a quicker 0.14 s pane-opening spring; popups still grow from the row. Sidebar returns use 0.42 s for pane minimization and popup dismissal (including swipe release). A minimizing pane fades out over the first 45% of the return trip, reaching half its original width and height at fade-out. Normal-speed feel needs human judgment.
- **Verification budget** — Check UI with numbers before pictures, crop captures (`scripts/capture-window.sh out.png x,y,w,h`), and hand a visual problem to the human after three build-and-look rounds. See the native-editor skill. Quit Pre at the end of every agent task.
- **Decisions to keep** — No animation overshoots: every spring has bounce 0 (human's decision). The unified input box sits in the main area's title bar, with ⌘K to focus it and Esc to return focus. Esc and blank clicks go through `WorkspaceWindowModel.escape()`. Card content is never scaled above 1. Windows are one per main folder, with reference folders in `.pre/references.json`. Bundle ID `dev.ccui.pre`, signing identity "Pre Local Signing", deployment target macOS 26 (gate macOS 27 APIs with `#available`).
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

## Step 3 · Disk sync (3a encodings and line endings, 3b workspace watcher, 3c external changes to open buffers) · 2026-11-22

**Request** — "check progress and proceed": Next in Current state was Step 3.

**Changed**
- 3a · `Sources/EditorCore/TextFile.swift` (replaces the UTF-8-only `TextFile` in `UnsavedChanges.swift`): `TextFormat` (encoding, byte order mark, line ending) and `DiskText` (text, format, `DiskDigest` = SHA-256 of the exact bytes). Detects UTF-8 (with or without BOM), UTF-16 LE/BE and UTF-32 LE/BE by BOM, and BOM-less UTF-16 by its zero bytes. Files with one kind of line ending (LF, CRLF, CR) are edited with `\n` and converted back on save, including lines pasted with other endings; files that mix them are edited and saved verbatim. `decode` refuses anything that wouldn't re-encode to the same bytes (Latin-1, binary, unpaired surrogates), so a save never silently rewrites a file. `FileBuffer` keeps `format` and `knownDigest` (the disk revision it last read or wrote).
- 3b · `Sources/EditorCore/DiskChanges.swift`: `FolderWatcher` (FSEvents, file-level events with extended data, 100 ms latency, delivered on the main queue, paths mapped back to the folder's own spelling via `realpath`) and `DiskChanges` (changed paths, folders to re-list, rescans, and renames paired by file ID: of two renamed events with one ID, the missing path is the source). `FileOutline.refresh(_:)` re-lists loaded folders, keeps renamed folders expanded and forgets gone ones. `MainAreaState.rename(entry:to:)` (layout leaves, location memory and fallbacks, popup) and `RecentFiles.replace(_:with:)`. `WorkspaceWindowModel` watches the main and reference folders (restarted when they change), refreshes explorers, follows renames (entry, view, memory, selection, buffer with its edits and undo via `FileBuffer.moved(to:)`), and drops recent entries whose file is gone unless they are showing or have unsaved edits.
- 3c · `Sources/EditorCore/DiskSync.swift`: `reconcile` (unchanged / adopt / reload / conflict / deleted / unreadable), `change(from:to:)` (smallest single UTF-16 replacement, never splitting a surrogate pair), recovery naming in `~/Library/Application Support/Pre/Recovered/<name> (disk version YYYY-MM-DD at HH-mm-ss).<ext>`. `FileBuffer` is now an `ObservableObject` with `diskState`: a clean buffer reloads silently as one undoable edit of only the changed range (selection and scroll elsewhere survive); a dirty buffer shows a banner (`FileEditor`/`DiskBanner` in `MainArea.swift`) with **Use Disk Version** (undoable: ⌘Z brings the edits back) and **Keep Mine** (copies the disk version to Recovered first); every save first copies a disk version the buffer hasn't seen to Recovered; a deleted file that is showing or dirty counts as unsaved and offers **Save** (recreates) and **Close** (`WorkspaceWindowModel.discardDeletedFile`); after a copy, the banner names it with **Show in Finder**.
- Tests: `TextFileTests`, `DiskChangesTests` (including a live FSEvents test in a temp folder with a space), `DiskSyncTests`.

**Verification**
- `scripts/test.sh` — 138 tests in 17 suites passed, three runs in a row.
- `scripts/build-app.sh`, then in `build/Pre.app` with `/tmp/pre sync` (opened with ⌘O, ⇧⌘G):
  - 3a: `crlf.txt` (`one\r\ntwo\r\n`) shows two clean lines; typing a line and ⌘S writes `three\r\n`; undoing back and saving gives bytes identical to the original (`cmp`). Same for `utf16.txt` (`FF FE`, UTF-16 LE, CRLF): the new line was saved as UTF-16 LE CRLF, and the undo-and-save round trip was identical.
  - 3b: `mv utf16.txt wide.txt` renamed the showing entry in the sidebar and view title; `rm crlf.txt` removed its non-showing sidebar entry; `touch new.swift`, `mkdir "src dir"`, `rm utf16.orig` updated the explorer live; inside the expanded `src dir`, a new `inner.swift` appeared and `mv "src dir" lib` kept it expanded under the new name.
  - 3c: rewriting `clean.txt` from the shell reloaded the clean buffer silently with the caret kept at the end; with unsaved edits, a second rewrite showed the conflict banner; Use Disk Version showed the disk text (clean), and ⌘Z restored the edits (dirty); Keep Mine copied `agent v4` to Recovered before any save, leaving the file and the edits alone, and the following ⌘S wrote the edits without a second copy; ⌘S during a conflict (without choosing) also copied the disk version first; `rm clean.txt` while showing gave the deleted banner with the unsaved dot, Save recreated it, and after another `rm`, Close removed the view and entry.

**Needs human check**
- Real agent or Git workflows (`git checkout` of many files, an agent's atomic temp-and-rename writes) against open buffers: expect silent reloads for clean buffers and a single banner for dirty ones.
- Banner look in light mode and in narrow popups (checked only in dark mode, full width).

**Note**
- Supported encodings: UTF-8 (±BOM), UTF-16 LE/BE (±BOM; BOM-less only when mostly ASCII), UTF-32 LE/BE (BOM). Anything else opens as "isn't text in UTF-8, UTF-16 or UTF-32".
- How integrations report a disk change: nothing to call. Every writer (agents, tasks, Git) goes through the filesystem and the window's `FolderWatcher` → `WorkspaceWindowModel.diskChanged(_:)`. Code inside Pre that writes a file another buffer holds can call `diskChanged([DiskEvent(url:)])` to skip the 100 ms latency.
- `resolvingSymlinksInPath` strips `/private`, so it can't match FSEvents paths; use `realpath`.
- Renames are paired only within one FSEvents batch; a rename split across batches looks like delete plus create (the open buffer then shows the deleted banner instead of following).
- Recovered copies are never cleaned up automatically. There is no compare view yet (diffs come with step 7).
- Not committed (commit only when asked).

**Next** — Step 4: Highlighting (`PLAN.md`). Add incremental syntax coloring for Swift plus one or two common languages (say JSON and Markdown) with system-appearance colors, applied as temporary or storage attributes in `FileBuffer` without replacing the string, moving the selection, breaking marked text or adding undo entries (disk-sync reloads in `FileBuffer.reload` use the editor attributes in `NSTextStorage.editorAttributes`, so re-highlight the changed range after them). It works when `scripts/test.sh` covers the tokenizer in `EditorCore`, and in `build/Pre.app` typing in a Swift file recolors as you type, stays responsive in a 50k-line file, and switching light/dark updates the colors.

## Step 2 follow-up · Projects popup snap at the end of opening (2026-11-22)

**Request** — Opening the project folder popup showed a small mismatch between the last animation frame and the settled popup.

**Changed** — `Sources/Pre/PopupLayer.swift`: `EntryCard` clamps the content scale to 1 and centers the content while the card is larger than its full size (spring overshoot). `Sources/Pre/MainAreaTree.swift`: each card is wrapped in `PopupMotion` (`Animatable` over `fraction` and `paneFraction`), so a release or button animation lays the popup out per frame from the interpolated values instead of letting SwiftUI interpolate only the rendered frame and scale. Native-editor skill notes the cause and the frame-recording technique.

**Verification** — `scripts/build-app.sh`, opened this repo folder, right-swiped the `pre` row (`swift scripts/swipe.swift 55 62 120 0 6`) while recording with `screencapture -v`, and diffed extracted frames. Before: after the overshoot, ~35–40k pixels (list rows only; card edges and header identical) stayed wrong for ~8 frames, then snapped (also at `-PreAnimationScale 8`). After: during the overshoot only the card border moves (≤12k px at 8× slow motion) and it settles into the final frame without a jump; the same holds when swiping past the open point (`320 0 20 --no-end`, then `end`). `scripts/test.sh`: 138 tests passed.

**Needs human check** — Open the Projects popup with a real trackpad, both a gentle swipe and a fling past the open point; the list should not jump when the popup comes to rest, and the overshoot should still feel like a bounce.

**Note** — Don't scale AppKit-backed content (List/NSTableView, text views) above 1 in a card transform; see the native-editor skill.

**Next** — Step 4: Highlighting (`PLAN.md`), as in Current state.

## Step 2 follow-up · No overshoot when a popup lands open (2026-11-22)

**Request** — An unexpected overshoot showed when the popup finished opening; find its source, then (human's decision) remove it.

**Changed** — The source was `Motion.release` (`Sources/Pre/SwipeController.swift`): `.interpolatingSpring(duration: 0.3, bounce: 0.1)` starting at the fingers' speed. Measured at `-PreAnimationScale 8` on a fast release (`swipe.swift 55 62 160 0 4`), the card's right edge peaked about 8 pt past its final position before the previous fix and about 5 pt after it (the content now stays still, so only the card edge moved). `Motion.release` takes a `bounce` parameter (default 0.1, unchanged elsewhere); the opening release and the spring back to open after a partial dismiss pass 0. With bounce 0 a fast release still overshot about 4.5 pt, because a critically damped spring passes its target when it starts faster than 2π / duration, so the velocity is capped there when bounce is 0. The finger-driven stretch past the open point (`SwipeTracker.overshoot = 0.04`) is unchanged.

**Verification** — Edge positions per recorded frame (2× pixels, final right edge 1636): fast release 1112 → … → 1636 and slower release 1403 → … → 1636, both increasing steadily with no value past the final one. `scripts/test.sh`: 138 tests passed.

**Needs human check** — On a real trackpad, a quick flick that opens a popup should land without a bounce and still feel quick; a slow swipe should feel unchanged.

**Next** — Step 4: Highlighting (`PLAN.md`), as in Current state.

## Step 2 follow-up · No overshoot animations (2026-11-22)

**Request** — Disable overshoot animation.

**Changed** — `Sources/Pre/SwipeController.swift`: `Motion.spring` bounce 0.12 → 0; `Motion.release` always uses bounce 0 (the `bounce` parameter from the previous entry is removed) with the initial velocity capped at 2π / duration. `Sources/EditorCore/SwipeTracker.swift`: removed `Configuration.overshoot`; `transformFraction` stops at 1 (test renamed `transformFollowsTravelThenStops`, expects 1 far past the open point). `Sources/Pre/SidebarToggleButton.swift`: `.snappy` → `.smooth`. The content scale clamp in `EntryCard` stays as a guard.

**Verification** — `scripts/test.sh`: 138 tests passed. In `build/Pre.app` with this repo folder: a right swipe held 400 pt past the open point (`swipe.swift 55 62 400 0 25 --no-end`) and the same popup after `end` are pixel-identical (`imgdiff` 0 px). A fast release at `-PreAnimationScale 8` (`160 0 4`): card right edge 1471 → 1580 → 1616 → 1629 → 1634 → 1635 → 1636, never past its final position.

**Needs human check** — On a real trackpad: opening, dismissing and expanding popups, left-swipe row spring-back and the sidebar toggle should all settle without a bounce and still feel responsive.

**Next** — Step 4: Highlighting (`PLAN.md`), as in Current state.


## Step 4 · Syntax highlighting (2026-11-22)

**Request** — Proceed from step 3 to incremental highlighting.

**Changed** — EditorCore’s SyntaxLanguage returns UTF-16 token ranges for Swift and JSON. FileBuffer’s TextKit layout manager colors the lines being painted with dynamic AppKit temporary foreground attributes. Edits, disk reloads and extension changes invalidate its cached range.

**Verification** — `swift build`, `scripts/test.sh` (140 tests passed), and `scripts/build-app.sh` succeeded. In the signed bundle, opened /tmp/PreSyntaxDemo/Large.swift (50,000 lines), typed and saved “var demo = 123” at the start. Captures showed a purple keyword and blue number in both appearances. Replacing the first line externally produced a red string on reload. At the start of that line, typing “// probe ” and saving reached disk in 0.28 s including automation. One ⌘Z and save restored the original line in 0.33 s.

**Needs human check** — Compose and commit marked text with a preferred input method and check the candidate window and selection.

**Note** — Coloring is line-oriented. Multi-line comments, raw strings and multi-line literals lack cross-line parsing. The appearance check restored dark mode.

**Next** — Begin PLAN.md step 5 from DESIGN.md §5 and the existing title-bar input. Implement the first deterministic file match so typing a filename and choosing the result opens that file in the signed app.

## Step 4 follow-up · Highlighting extensibility review

**Request** — Commit step 4 and review the plan for adding built-in and custom languages.

**Verification** — Committed the verified step as `cde065b`. Reviewed PLAN.md step 4 against SyntaxLanguage.swift and FileBuffer.swift. The renderer consumes token kinds and UTF-16 ranges. Language selection and lexical rules are compiled into the app. The plan defines neither a custom definition format nor a way to load one.

**Note** — A proposed acceptance check is to install a definition for a new extension, open and edit a sample, and see its tokens colored without rebuilding Pre. This review did not change the roadmap.

**Needs human check** — None for the plan review.

**Next** — Continue with the step 5 instruction in Current state unless the human prioritizes custom language definitions.

## Process · Faster agent sessions (2026-11-22)

**Request** — Agents were getting slower; find the cause and fix it.

**Changed** — Measured first: `swift build` 7.5 s, `scripts/test.sh` 8 s (140 tests), `scripts/build-app.sh` 13 s, about 8,400 lines of Swift, so neither build, tests nor code size is the cause. The three largest session transcripts (18–44 MB) held 189, 92 and 50 screenshots against 2, 0 and 10 edits, and every session started from a 232 KB HANDOFF.md (14 KB Current state) and a 35 KB native-editor skill. Fixes: `scripts/capture-window.sh` takes an optional `x,y,w,h` crop in window points; the native-editor skill is a 5 KB core with a verification budget (numbers before pictures, cropped captures read once, hand off after three visual rounds) plus six files in `.agents/skills/native-editor/references/`, every old line kept; HANDOFF.md entries through step 2e and the old Current state moved to `docs/archive/HANDOFF.md`, and Current state rewritten at about 3 KB; AGENTS.md (CLAUDE.md links to it) gained the budget and handoff size rules.

**Verification** — `scripts/capture-window.sh build/screenshots/crop-test.png 0,0,260,200` on the minimal fixture gave a 520×400 image of the traffic lights and the Home and Changes rows, aligned with the window's top-left corner. A script confirmed every non-heading line of the old skill landed in one of the new files.

**Needs human check** — Whether the next sessions actually run faster.

**Next** — Begin PLAN.md step 5 as in Current state.

## Process · Archive folder and doc cleanup (2026-11-22)

**Request** — Create a separate folder for archived markdown and clean up PLAN.md, HANDOFF.md and DESIGN.md where it makes sense.

**Changed** — New `docs/archive/`: `HANDOFF.md` (the old log, moved from `HANDOFF-archive.md`), `PLAN-completed-steps.md` (original rows for steps 1–4) and `DESIGN-history.md` (version notes, superseded passages, the version 1 review summary). PLAN.md: steps 1–4 collapsed into a short Done list, deployment target and testability lines updated (AFM3 variant is system-chosen; scripts can drive the app). DESIGN.md: version history reduced to one line, the 3B/20B proposal replaced by the decided rule (system picks the variant, macOS 26 target), the swipe row-appearance bullet and input-box icon rationale trimmed to design altitude, the answered model-size open question removed and the rest renumbered, terminal scope pointed at step 14, and "Review of version 1" became "Guidance from the version 1 review" keeping its three subsections. AGENTS.md and Current state point at `docs/archive/`.

**Verification** — `grep` finds no remaining `HANDOFF-archive` references and no 3B/20B mentions in PLAN.md or DESIGN.md; the cross-reference to the review section was updated. No code changed.

**Needs human check** — Skim DESIGN.md to confirm the trimmed passages match your intent.

**Next** — Begin PLAN.md step 5 as in Current state.

## Plan · Reorder steps (Worktrees before polish, intelligence after polish) · 2026-11-22

**Request** — Move Worktrees (old step 17) before End-to-end polish (step 16), and move Unified input box and interface intelligence (old step 5) after End-to-end polish.

**Changed** — `PLAN.md`: reordered and renumbered remaining steps 5–17 so 5 is Process runner, 6 Git status and diffs, 7 Git actions, 8 Agent spike and chat smart entries, 9 Claude adapter, 10 Codex adapter, 11 Change review, 12 GitHub, 13 Terminal smart entries and archive, 14 Tasks and running-build entries, 15 Worktrees (dropped "(lower priority)"), 16 End-to-end polish, and 17 Unified input box and interface intelligence. Updated cross-step references (steps 9/10, unified input box / curated ranking hooks in steps 7, 8, 11, 13, 14, and model on/off walkthrough in steps 16–17). Updated step references in `DESIGN.md` (terminal scope step 13; Worktrees status), `.agents/skills/native-editor/SKILL.md` (step 17), `.agents/skills/interface-intelligence/SKILL.md` (step 17), and `HANDOFF.md` Current state.

**Verification** — `git diff` and `grep` confirm consistent step numbering 5–17 across `PLAN.md`, `DESIGN.md`, `HANDOFF.md` Current state, and `.agents/skills/`. No code changed.

**Needs human check** — Confirm the adjusted wording on steps 15–17 matches your intent.

**Note** — Steps 7, 8, 11, 13 and 14 no longer depend on the unified input box popover or curated sidebar ranking existing first; those integrations and the on-device model on/off walkthrough are carried into step 17.

**Next** — Begin PLAN.md step 5 (Process runner) as in Current state.

## Step 4b · Highlighting for popular languages (2026-11-22)

**Request** — Before step 5, implement syntax highlighting for all the popular languages. Custom highlighting can come later.

**Changed**
- `Sources/EditorCore/SyntaxLanguage.swift`: `SyntaxLanguage` is now a struct (id, name, extensions, file names, fence aliases, `#!` interpreters, grammar) with `all`, `named(_:)` and `forFile(named:firstLine:)`. Kinds gained `type`, `attribute`, `inserted` and `deleted`.
- `Sources/EditorCore/SyntaxScanner.swift`: `CodeRules` is a line scanner driven by data: line and block comments (optionally nested or line-start only), strings (multi-line, raw, char literals, not after a value), numbers, keywords, built-ins, capitalized types, prefix attributes (`@x`, `#if`, `$HOME`, `:sym`), Rust `name!` macros, and keys and sections for config files. `Markup` (HTML/XML: tags, attributes, values, comments, CDATA, entities, `<script>`/`<style>` colored as JavaScript/CSS), `Markdown` (headings, lists, quotes, rules, code spans, links, fenced code in its own language) and `Diff`. `ScanState` carries open comments, strings, fences and tags to the next line.
- `Sources/EditorCore/SyntaxCatalog.swift`: 49 languages: Swift, Objective-C, Objective-C++ (also `.h`), C, C++, C#, Java, Kotlin, Scala, Groovy/Gradle, Go, Rust, Zig, Dart, Python, Ruby, PHP, Perl, Lua, R, Julia, Elixir, Haskell, Clojure, JavaScript, TypeScript, Shell (bash/zsh/sh and dotfiles), Fish, PowerShell, SQL, HTML (also Vue/Svelte/Astro), XML (plist, svg, xib, storyboard…), CSS, SCSS/Sass/Less, JSON(C), YAML, TOML, INI/properties/gitconfig, .env, Markdown, Dockerfile, Makefile, CMake, Diff/patch, GraphQL, Protocol Buffers, Terraform/HCL, LaTeX, ignore files.
- `Sources/EditorCore/SyntaxHighlighter.swift`: colors any range on demand, with scanner-state checkpoints every 16K characters that an edit truncates. Lines over 20K characters are colored only near what is drawn.
- `Sources/Pre/FileBuffer.swift`: `SyntaxLayoutManager` uses the highlighter, tracks colored characters in an `IndexSet`, and after an edit forgets everything below it and redraws the visible rect. Language comes from the file name or a `#!` line. Colors: teal for types and keys, orange for attributes, green and red for diff lines.
- Native-editor skill: highlighting section in `references/text-saving-disk.md`; driving notes (frontmost, AX focus, `open --stderr`) in `references/driving-and-capture.md`.

**Verification**
- `scripts/test.sh`: 150 tests passed. New tests cover detection (extensions, file names, `Dockerfile.dev`, `.env.local`, shebangs with `env -S` and version suffixes), every language scanning a hostile sample with ordered in-bounds tokens, multi-line and nested comments and strings, family details (Rust lifetimes versus char literals, shell `#` mid-word, SQL `''`, YAML/TOML keys, Swift attributes, Ruby symbols, Haskell primes, Lua long comments), HTML with script embedding, Markdown with a Swift fence, diff, checkpoints surviving and truncating on edits, long lines, and a 2 MB scan (0.26 s in a debug build).
- `scripts/build-app.sh`, then in `build/Pre.app` with `/tmp/PreSyntaxDemo`: `a.py` (decorator, docstring spanning lines, comment, built-ins), `b.html` (multi-line comment, attributes, `&copy;` (checked by pixel: `#f4a759`), JavaScript in `<script>`, CSS in `<style>`), `c.md` (heading, code span, link, list, quote, Rust fence colored as Rust), `d.rs` (nested comment, lifetimes plain, `'y'` string, `println!`), `e.yaml` (keys, `yes`) and an extensionless `run` with `#!/usr/bin/env bash` all colored as expected. Typing `"""` at the top of `a.py` recolored every line below, and ⌘Z restored it. In a 50,000-line Swift file (timed with temporary logging): `/*` at the top grays the whole file (nested comments), ⌘↓ then rescanned 2.15 MB in 14.4 ms, each highlight while typing took ≤0.1 ms, and ⌘S reached disk in 0.21 s. In light mode, the commented file showed gray, and the system restored dark mode afterward.

**Needs human check**
- Color choices on real projects in both appearances (teal and orange are new).

**Note**
- Coloring stays display-only (temporary attributes); selection, marked text and undo are untouched, as in step 4.
- `.h` opens as Objective-C++ so C, C++ and Objective-C headers all get their keywords.
- Known gaps: heredocs, regex literals, interpolation, Rust `#[...]`, Markdown emphasis, PHP inside HTML, embedding deeper than one level. The language doesn't change when a `#!` line is typed into an open file without an extension; reopen it.

**Next** — Begin PLAN.md step 5 as in Current state.

## Process · Docs, skills and capture script cleanup (2026-11-22)

**Request** — Review the trimmed markdown files and skills for issues, then clean them all up.

**Changed**
- `.agents/skills/native-editor/SKILL.md`: added the `.fill` SF Symbol rule for view-capable entry kinds and updated the `text-saving-disk.md` reference blurb to include highlighting.
- `.agents/skills/native-editor/references/`: added `PreKeepDotPreOutOfGit` to `windows-and-explorer.md` (and `.agents/skills/source-control/SKILL.md`); updated `text-saving-disk.md` heading for step 4; resolved contradictions and stale notes in `driving-and-capture.md` (capture crop docs, 32 pt held swipe) and `toolchain-and-titlebar.md` (sidebar divider); consolidated and tightened `sidebar-swipes-popups.md` (10.5 KB → 7.9 KB) and moved the active 140 ms gray popup-row highlight rule there from `docs/archive/DESIGN-history.md` (`## Superseded`).
- `scripts/capture-window.sh`: switched cropped captures from screen-coordinate `screencapture -R` to window-targeted `screencapture -o -x -l` plus CoreGraphics cropping, so occluded windows still capture Pre and float point regions work.
- `PLAN.md` and `DESIGN.md`: replaced remaining bare `swift test` mentions with `scripts/test.sh` and updated Non-goals to "after step 17".
- `HANDOFF.md`: restored Current state **Next** to step 5 (Process runner), which the step 4b edit had reverted to the pre-reorder step 5.

**Verification** — Ran `scripts/capture-window.sh` on `build/Pre.app` (`-PreSidebarFixture minimal`) uncropped (`2200×1772`), integer crop `0,0,260,200` (`520×400`), and float crop `12.5,40.5,200.5,120.5` (`401×241`); both crops had `0` differing pixels against the corresponding slice of the uncropped capture. Audited active docs/skills for remaining `swift test` references (only the "not bare `swift test`" warnings in `AGENTS.md` and `toolchain-and-titlebar.md`). No app code changed.

**Needs human check** — None.

**Next** — Begin PLAN.md step 5 (Process runner) as in Current state.
