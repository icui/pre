# Implementation handoff

## Current state

Keep this block short (about 3 KB): what the next agent needs today. Durable findings belong in `.agents/skills`, decided design in DESIGN.md, and history in the log below and in `docs/archive/HANDOFF.md` (planning through step 2e, plus the full old Current state).

- **Last verified step** — Step 4 (Swift and JSON highlighting), committed as `58de6a5` on `main`. Steps 1–3 are complete and committed; their open human checks are listed below.
- **Next** — Begin PLAN.md step 5 (Process runner) using `.agents/skills/process-runner/SKILL.md`: capture the user's login-shell environment once (with a user-editable `PATH` override in Settings) and add a shared runner in `EditorCore` for argument arrays, workspace directory, environment, incremental stdout/stderr, exit status and process-group cancellation. It works when `scripts/test.sh` cancels a fixture with a child process in a folder with spaces and `build/Pre.app` launched from Finder resolves `git`, `gh`, `claude` and `codex` versions.
- **Open planning gap** — PLAN.md defines no format or loader for custom language definitions (see the step 4 extensibility review below). Proceed with step 5 unless the human prioritizes it.
- **Verification budget** — Check UI with numbers before pictures, crop captures (`scripts/capture-window.sh out.png x,y,w,h`), and hand a visual problem to the human after three build-and-look rounds. See the native-editor skill.
- **Decisions to keep** — No animation overshoots: every spring has bounce 0 (human's decision). The unified input box sits in the main area's title bar, with ⌘K to focus it and Esc to return focus. Esc and blank clicks go through `WorkspaceWindowModel.escape()`. Card content is never scaled above 1. Windows are one per main folder, with reference folders in `.pre/references.json`. Bundle ID `dev.ccui.pre`, signing identity "Pre Local Signing", deployment target macOS 26 (gate macOS 27 APIs with `#available`).
- **Toolchain** — macOS 27.2.1, Command Line Tools only, Swift 6.4.2, macOS SDK 27.2. `@State`, `@Entry` and `#Preview` don't compile here; see the native-editor skill. AFM3 findings live in the interface-intelligence skill.
- **Open questions** — The open questions in DESIGN.md (status bar and toolbar, per-entry first-open location, close confirmation, persistent entry order, Just type confirmation UI, terminal scope, and others). Split proportions are session-only; saving them in `.pre/main-area.json` has no step yet.

**Needs human check (carried forward)**
- Physical trackpad: popups open, dismiss and expand, and left-swipe spring-back and the sidebar toggle all settle without a bounce and still feel quick; the Projects popup list doesn't jump at rest; a swipe after a drop still works.
- Proxy icon no longer flashes when collapsing the sidebar with a folder open.
- Disk sync with real agent or Git workflows against open buffers; the disk banner in light mode and in narrow popups.
- Marked text with an input method in a highlighted editor (candidate window and selection).
- Window dragging by the title bar (synthetic drags can't move windows).

## Log

Older entries are in `docs/archive/HANDOFF.md`.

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
