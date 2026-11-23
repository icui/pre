# Implementation handoff

## Current state

Keep this block short (about 3 KB): what the next agent needs today. Durable findings belong in `.agents/skills`, decided design in DESIGN.md, and history in the log below and in `docs/archive/HANDOFF.md` (planning through step 2e, plus the full old Current state).

- **Last verified step** — Step 6, read-only Git status, file badges and subject-only commit entries, diff panes and popups. Signed app checked against scratch Git output and a non-repo. Follow-ups: standard git colors, file changes titlebar toggle, Changes rows opening files toggled to changes, and Git status badges in the file explorer (185 tests).
- **Next** — Begin PLAN.md step 7 with the source-control skill. Add staging and unstaging to Changes, starting with a file modified in both index and worktree. Verify the two diffs and badges refresh after each operation, then continue the remaining step 7 actions against a scratch repo and local bare remote.
- **Popup Core Animation branch** — Committed `ea725e6` (`CoreAnimationPopupOpener` for opening only; SwiftUI `Motion.layout` for expanding) on `experiment/popup-core-animation`, plus uncommitted fast-swipe fix ensuring zoom animation always plays even on 1-frame/0 ms flicks. Needs physical trackpad check.
- **Verification budget** — Check UI with numbers before pictures, crop captures (`scripts/capture-window.sh out.png x,y,w,h`), and hand a visual problem to the human after three build-and-look rounds. See the native-editor skill. Quit Pre at the end of every agent task.
- **Decisions to keep** — No animation overshoots: every spring has bounce 0 (human's decision). The unified input box sits in the main area's title bar, with ⌘K to focus it and Esc to return focus. Esc and blank clicks go through `WorkspaceWindowModel.escape()`. Card content is never scaled above 1. Windows are one per main folder, with reference folders in `.pre/references.json`. Bundle ID `dev.ccui.pre`, signing identity "Pre Local Signing", deployment target macOS 26 (gate macOS 27 APIs with `#available`).
- **Toolchain** — macOS 27.2.1, Command Line Tools only, Swift 6.4.2, macOS SDK 27.2. `@State`, `@Entry` and `#Preview` don't compile here; see the native-editor skill. AFM3 findings live in the interface-intelligence skill.
- **Open questions** — The open questions in DESIGN.md (status bar and toolbar, per-entry first-open location, close confirmation, persistent entry order, Just type confirmation UI, terminal scope, and others). Split proportions are session-only; saving them in `.pre/main-area.json` has no step yet.

**Needs human check (carried forward)**
- Physical trackpad: popups open, dismiss and expand, and left-swipe spring-back and the sidebar toggle all settle without a bounce and still feel quick; the Projects popup list doesn't jump at rest; a swipe after a drop still works.
- Proxy icon no longer flashes when collapsing the sidebar with a folder open.
- Disk sync with real agent or Git workflows against open buffers; the disk banner in light mode and in narrow popups.
- Marked text with an input method in a highlighted editor (candidate window and selection).
- Git colors in light mode (status letters, darkened cyan hunk headers and yellow commit line) and a sidebar file badge on a selected row (drawn white).
- Highlight colors on real projects in both appearances, especially the new teal (types, keys, links) and orange (attributes, decorators, `$VARS`, markers).
- Window dragging by the title bar (synthetic drags can't move windows).
- Settings window (`⌘,`) in light mode, and confirming Finder double-click launch on `~/Applications/Pre.app` shows no unexpected filesystem prompts.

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

## Step 4c · Extensible highlighting foundation (token kinds, JSON format, registry) · 2026-11-22

**Request** — Implement items 1–3 of the highlighting/theming extensibility refinement (finer `SyntaxKind`s with fallback, JSON `LanguageDefinition` used by built-ins with `extends` and readable errors, and `SyntaxRegistry` replacing static constants) and add a `PLAN.md` step for loading user languages and themes (4–6) after step 5.

**Changed**
- `Sources/EditorCore/SyntaxKind.swift`: 24 dotted token kinds (`comment`, `string`, `number`, `keyword`, `constant`, `type`, `builtin`, `attribute`, `macro`, `variable`, `symbol`, `key`, `section`, `markup.tag`, `markup.attribute`, `markup.entity`, `markup.heading`, `markup.code`, `markup.link`, `markup.marker`, `diff.header`, `diff.range`, `diff.inserted`, `diff.deleted`) with `fallback`, `root` and `resolve(in:)`. All 24 map cleanly to the 8 root kinds so existing colors are unchanged.
- `Sources/EditorCore/LanguageDefinition.swift`: Codable JSON format (`id`, `name`, `extends`, `extensions`, `fileNames`, `aliases`, `interpreters`, `lineComments`, `blockComments`, `strings`, `words`, `prefixes`, `wordCharacters`, `wordStartCharacters`, `options`) with `merged(onto:inheritMatching:)` (reassigned words override their prior kind) and `compile()` returning `LanguageDefinition.Problem` instead of crashing (validating empty patterns, unknown kinds, prefix ASCII/length, escape length and the `< 256` rule limit).
- `Sources/EditorCore/SyntaxLanguage.swift`: `SyntaxLanguage` wraps its resolved `LanguageDefinition`; `SyntaxRegistry` (`SyntaxRegistry.builtIn` plus `init(adding:)`) replaces static lookup tables, resolves `extends` in dependency order (reporting cycles and failed bases cleanly), gives user languages precedence in detection, normalizes leading dots on extensions and case-folded IDs in `named(_:)`, and exposes skipped-definition `problems`.
- `Sources/EditorCore/SyntaxScanner.swift`, `SyntaxHighlighter.swift`, `SyntaxCatalog.swift`: scanners emit all 24 specific kinds; `SyntaxHighlighter` holds its `SyntaxRegistry` and feeds it into `Markup` (`<script>`/`<style>`) and `Markdown` fences (`ScanState.embed` widened to `UInt16` with bounds checks); fixed `classify` returning `(SyntaxKind, Int)?` so `words` of kind `.macro` never advance past word end; added non-ASCII comment/string starter support; converted all 49 built-ins in `SyntaxCatalog` to `LanguageDefinition` values (fixing `on` staying `.keyword` in SQL/C#/Dart/GraphQL and removing `module`/`require` overlap in TypeScript).
- `Sources/Pre/FileBuffer.swift`: `FileBuffer` holds `syntaxRegistry` (default `.builtIn`), passes it to `SyntaxLayoutManager` / `SyntaxHighlighter(language:registry:)`, and colors via `SyntaxKind.root` so appearance is unchanged.
- `Tests/EditorCoreTests/SyntaxLanguageTests.swift`: updated assertions for specific kinds and added tests for `SyntaxKind` fallback/Codable/resolution, all 49 built-ins surviving JSON round-trip with identical tokens and zero duplicate-word collisions, `extends` (including the proposal's JSON example and out-of-order chained `extends`), user overrides feeding HTML `<script>` and Markdown fences, and all 12 invalid-definition error cases.
- `PLAN.md` and `.agents/skills/native-editor/references/text-saving-disk.md`: added step `5b. Custom languages and themes` right after step 5, updated step 4 Done summary, and updated highlighting notes.

**Verification**
- `swift build`: succeeded cleanly with zero warnings in `EditorCore` and `FileBuffer.swift`.
- `scripts/test.sh`: 155 tests in 17 suites passed in 0.51 s (2 MB Swift scan in 0.27 s debug).
- `scripts/build-app.sh`: built and signed `build/Pre.app` (`Pre Local Signing`). Opened `/tmp/PreExtDemo/sample.md` (Markdown heading, inline code, link, and embedded Swift fence with `@MainActor`, `let`, `String?`, `nil`, `// note`, `42`): cropped capture confirmed purple (`# Heading`, `let`, `nil`), red (`` `code` ``), teal (`(https://example.com)`, `String`), orange (```` ```swift ````, `@MainActor`), gray (`// note`) and blue (`42`).

**Needs human check** — None beyond the carried-forward color judgment check.

**Note** — Not committed (commit only when asked). Step `5b` was added rather than renumbering steps 6–17 so existing cross-references in `PLAN.md`, `DESIGN.md` and skills remain intact.

**Next** — Begin PLAN.md step 5 (Process runner) as in Current state.

## Step 5 · Process runner (login-shell environment, Settings PATH override, posix_spawn runner) · 2026-11-22

**Request** — Adopt the two VS Code / Zed login-shell safeguards (sentinel markers around `env -0` and `/dev/null` stdin) and proceed with PLAN.md step 5.

**Changed**
- `Sources/EditorCore/ProcessRunner.swift`: `ProcessRunID`, `ProcessStream`, `ProcessOutcome` (`exited`, `signaled`, `cancelled`, `failedToLaunch`), `ProcessRunState`, `ProcessRequest`, `ProcessEvent`, `ProcessOutput`, `LineStreamDecoder` (handles split multi-byte UTF-8, CRLF, partial final lines, invalid UTF-8 with U+FFFD), `ProcessRun`, `ProcessRunner`, and `WorkspaceProcessTracker`. Launches executables directly via `posix_spawn` with `POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT`, `posix_spawnattr_setpgroup(&attr, 0)`, and `posix_spawn_file_actions_addchdir` (macOS 26 replacement for `_np`), connecting stdin to `/dev/null` unless input is supplied (using `F_SETNOSIGPIPE` on stdin pipes). Streams stdout/stderr on a serial queue with non-blocking `DispatchSource.makeReadSource` and delivers ordered lines to `@MainActor` via `DispatchQueue.main.async` before `.finished`. Cancellation sends `SIGTERM` to `-pgid` and escalates to `SIGKILL` after `terminationGracePeriod`, keeping the grace timer armed if `kill(-pgid, 0)` still reports surviving children after the parent is reaped. `WorkspaceProcessTracker` tracks per-window runs and ignores late exits from superseded runs in a slot.
- `Sources/EditorCore/ShellEnvironment.swift`: `ShellEnvironment.capture` strips transient `PWD`, `OLDPWD`, `SHLVL` and `_` (and `ProcessRunner.validateAndSpawn` sets `PWD` to `workingDirectory` unless overridden in `environmentAdditions`), runs `<shell> -l -i -c` with `/dev/null` stdin and unique start/end sentinel markers around `/usr/bin/env -0` (5 s timeout), stripping startup banners/MOTDs and falling back to inherited env + common bin directories (`~/.local/bin`, `/opt/homebrew/bin`, `/opt/homebrew/sbin`, `/usr/local/bin`, system dirs) on timeout or failure. `applyingPathOverride` expands `~`, prepends entries ahead of captured `PATH` (or expands `$PATH`/`${PATH}` in place) and deduplicates. `ToolResolver` resolves `git`, `gh`, `claude` and `codex` and probes `--version` concurrently.
- `Sources/Pre/AppEnvironmentStore.swift`, `Sources/Pre/SettingsView.swift`, `Sources/Pre/PreApp.swift`, `Sources/Pre/UnsavedChangesUI.swift`, `Sources/Pre/WorkspaceWindow.swift`: captures login-shell environment once on launch (`PreAppDelegate.applicationDidFinishLaunching`), exposes a native SwiftUI `Settings` scene (`⌘,`) with capture status, editable `PATH Override` (`PrePathOverride` in `UserDefaults`), effective `PATH`, and live `git`/`gh`/`claude`/`codex` version & path rows; wires per-window `WorkspaceWindowModel.processes` (`startProcess` defaulting to `mainFolder`, cancelled on window close and app termination).
- `.agents/skills/process-runner/SKILL.md`: folded in sentinel markers, `/dev/null` stdin, `posix_spawn_file_actions_addchdir`, `POSIX_SPAWN_CLOEXEC_DEFAULT`, serial-queue reaping/cancellation, and `DispatchQueue.main.async` FIFO ordering.
- Review hardening: `ProcessRunController` retains itself (`selfRetain`) until `finishLocked` completes so discarded `ProcessRun` handles still deliver callbacks and reap children; `ShellEnvironment.resolveExecutable` resolves relative executables and relative `PATH` entries against `request.workingDirectory` (validated before resolution); `cancel()` resets `groupConfirmedDead = false` when signalling a live group after leader exit so pipe EOF cannot disarm `SIGKILL`; `PreAppDelegate.applicationShouldTerminate` returns `.terminateLater` and waits up to 5 s via an unstructured deadline-raced `ProcessRunner.cancelAndWait` (using `BoundedWaitGate` so a stuck `run.wait()` cannot block past the deadline; on timeout it resets `isCancellingForQuit` and presents a **Keep Waiting** / **Quit Anyway** warning alert) across `WorkspaceRegistry.shared.allActiveRuns` (which combines open windows, `drainingRuns` handed off by recently closed windows via `drainActiveRuns()`, and `ProcessRunner.shared.activeRuns` covering login-shell capture and CLI version probes, after `AppEnvironmentStore.shared.cancelPendingProbes()`); `WorkspaceWindowModel.startProcess` uses `ProcessRunner.start(_:environmentProvider:onEvent:)` and `runProcess` uses `ProcessRunner.startBuffered` registered in `processes` for its full lifetime so both await `AppEnvironmentStore.shared.environment()` and stay visible to window close and app quit.
- `Tests/EditorCoreTests/ProcessRunnerTests.swift` and `Tests/EditorCoreTests/ShellEnvironmentTests.swift`: 22 new tests covering `LineStreamDecoder`, spaced directories, stdout/stderr streaming, partial tails, invalid UTF-8, verbatim arguments, closed/explicit stdin, non-zero exit, missing executable, discarded handles, relative executables and `PATH`, cancelling a parent + `SIGTERM`-ignoring child (including early leader exit with pipe-closing child), `WorkspaceProcessTracker` late-exit protection and `cancelAllAndWait`, deferred `environmentProvider`, noisy login-shell capture, timeout fallback, `PATH` override lookup order, executable resolution, and `ToolResolver`.

**Verification**
- `swift build` and `scripts/build-app.sh`: succeeded cleanly (zero warnings in new files), signed `build/Pre.app` with `Pre Local Signing`.
- `scripts/test.sh`: 177 tests in 19 suites passed in 0.82 s, covering discarded `ProcessRun` handles, relative executables (`./sh` in `/bin`, `./scripts/test.sh`) and relative `PATH` entries, cancelling a parent + `SIGTERM`-trapping child in a spaced folder, cancelling after early leader exit when a descendant closes pipes on `SIGTERM`, `WorkspaceProcessTracker.cancelAllAndWait`, deferred async `environmentProvider` + pre-launch cancellation, noisy login-shell capture, and timeout fallback.
- Finder launch check: opened `build/Pre.app` via `tell application "Finder" to open POSIX file ...`, verified inherited `PATH=/usr/bin:/bin:/usr/sbin:/sbin` (`ps eww`), pressed `⌘,` to open `Pre Settings`, and confirmed via System Events + cropped capture (`build/screenshots/settings-final.png`) that login-shell capture succeeded (`Captured from /bin/zsh`) and resolved all four CLIs with zero filesystem permission prompts:
  - `git`: `git version 2.54.0 (Apple Git-157)` at `/usr/bin/git`
  - `gh`: `gh version 2.103.3 (2026-10-26)` at `/opt/homebrew/bin/gh`
  - `claude`: `2.1.329 (Claude Code)` at `/Users/ccui/.local/bin/claude`
  - `codex`: `codex-cli 0.171.0` at `/Users/ccui/.local/bin/codex`
- Live deferred-quit check in `build/Pre.app`: launched with `open -n --env SHELL=/tmp/pre-slow-shell.sh build/Pre.app` (a fixture shell spawning a `SIGTERM`-ignoring child), verified `Pre`, shell and child were alive, sent `tell application "Pre" to quit`, and confirmed quit waited ~804 ms through the 500 ms `SIGTERM` → `SIGKILL` escalation and exited with all three processes dead.
- Live `PATH Override` check in `Pre Settings`: pointed `PATH Override` at `/tmp/pre-override-bin` containing a fixture `codex` script and confirmed Settings updated `Effective PATH` and resolved `codex` to `codex-override 9.9.9` at `/tmp/pre-override-bin/codex`; cleared `PrePathOverride` and removed `/tmp/pre-override-bin` afterward.

**Needs human check**
- Check `Pre Settings` (`⌘,`) in light mode, and confirm double-clicking `Pre.app` from Finder shows no unexpected permission prompts.

**Note**
- **Lookup order**: Settings `PATH Override` entries (colon-separated, `~` expanded; prepended ahead of captured `PATH`, or substituting `$PATH`/`${PATH}` if present) → captured login-shell `PATH` (from `$SHELL` / `getpwuid` / `/bin/zsh` `-l -i -c`, or fallback `~/.local/bin:/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin` + inherited `PATH` + `/usr/bin:/bin:/usr/sbin:/sbin`), deduplicated preserving first occurrence.
- **Cancellation behavior**: `SIGTERM` to `-pgid`, escalating to `SIGKILL` to `-pgid` after `terminationGracePeriod` (default 2 s; 0.5 s for shell/tool probes), waiting until both parent is reaped and `kill(-pgid, 0)` returns `ESRCH` (with a 250 ms post-group-death pipe drain guard in case an escaped `setsid` grandchild holds stdout/stderr open).
- **Permission prompts**: None observed when launching from Finder and probing `/bin/zsh`, `git`, `gh`, `claude` and `codex`.
- Not committed (commit only when asked).

**Next** — Begin PLAN.md step 5b (Custom languages and themes) as in Current state (or step 6 Read-only Git if preferred).

## Step 5 review · 2026-11-22

**Request** — Review last commit, `29d0bed`.

**Verification** — `scripts/test.sh` passed all 167 tests. A standalone Swift probe compiled with ProcessRunner.swift and ShellEnvironment.swift discarded the handle from startRaw for /bin/sleep 0.1 and observed no completion callback within one second. Running ./sh with /bin as the request directory returned failedToLaunch. Inspection also found premature completion during cancellation after leader exit, asynchronous cancellation during app termination, and early workspace launches using the fallback environment.

**Next** — When addressing the review, first add a regression test confirming that a discarded run handle still delivers completion.

## Step 5 fix review · 2026-11-22

**Request** — Check the uncommitted fixes to the shell integration review.

**Verification** — `scripts/test.sh` passed 172 tests in 19 suites, including the five new runner tests. Inspected WorkspaceWindow.swift, WorkspaceRegistry.swift and UnsavedChangesUI.swift. Closing a window removes its runs from quit tracking before escalation completes, runProcess bypasses the tracker, and structured task cancellation does not bound run.wait() by the specified quit deadline. AppKit termination was reviewed by inspection.

**Next** — Address workspace run ownership through teardown and verify that closing a window then immediately quitting still waits for its stubborn child to exit.

## Step 5 shutdown fix review

**Request** — Check the shutdown fixes.

**Verification** — `scripts/test.sh` passed all 175 tests in 19 suites. The three added tests cover transferring cancelling runs, tracking buffered commands and releasing the wait at its deadline. Traced window close and quit through WorkspaceRegistry and PreAppDelegate. The delegate discards the timeout result and replies true even when cleanup is incomplete. The AppKit delegate path was inspected in source.

**Next** — Handle a false cancellation result in PreAppDelegate and verify that a timed-out quit leaves Pre available to finish cleanup and retry.

## Step 5 quit timeout recheck

**Request** — Check the final shutdown fix again.

**Verification** — `scripts/test.sh` passed 175 tests in 19 suites. Inspected PreAppDelegate.applicationShouldTerminate in Sources/Pre/UnsavedChangesUI.swift. A timeout clears the in-progress flag before declining termination, allowing another quit request to reevaluate active runs. The delegate interaction was verified by inspection.

**Next** — Begin PLAN.md step 5b as described in Current state.

## Step 5 commit review (`204da31`) · 2026-11-22

**Request** — "check the last commit on the implementation of step 5".

**Verification** — `scripts/test.sh`: 175 tests in 19 suites passed. `swift build` succeeded; its only Swift warnings are the existing ones in `WindowCloseGuard` (`UnsavedChangesUI.swift:149,153`), not in step 5 code. I read `ProcessRunner.swift`, `ShellEnvironment.swift`, `AppEnvironmentStore.swift` and the `Sources/Pre` diff. `/bin/zsh -l -i -c env` returns `PWD`, `OLDPWD` and `SHLVL`, and `env PWD=$HOME make` in the repo printed `PWD=/Users/ccui CURDIR=/Users/ccui/Documents/pre`.

**Findings**
- Bug: `ShellEnvironment.capture` keeps `PWD`/`OLDPWD`/`SHLVL` from the login shell (run in `~`), and `ProcessRequest.mergedEnvironment()` passes them to every child. Tools that read `$PWD` (Make's `$(PWD)`, Node `process.env.PWD`, scripts) see `~` instead of the workspace folder. Fix: drop `OLDPWD`/`SHLVL` at capture, and set `PWD` to the working directory (or remove it) in `validateAndSpawn`, with a test.
- Gap: the login-shell capture and the `ToolResolver` probes use `ProcessRunner.shared` directly, so app quit doesn't track them. Quitting during a slow rc file leaves the shell's process group running.
- Gap: nothing calls `startProcess`/`runProcess` yet, so the `.terminateLater` quit path has only been checked by reading the code. When cancellation times out, quit is declined with no message.
- Minor: `WorkspaceProcessTracker.statesByID` never shrinks. `ECHILD` from `waitpid` is reported as `.exited(0)`. The commit message doesn't name the step.

**Next** — Fix the `PWD` leak in `EditorCore`, adding a test where a child running in a spaced folder sees `PWD` equal to that folder. Then begin step 5b as described in Current state.

## Step 5 · Deferred registration and shell fallback

**Request** — Fix the two remaining review findings. ProcessRunController now starts deferred runs in the awaiting-launch state before publication. ShellEnvironment uses the same shell-state cleanup for capture and fallback. The timeout test supplies stale shell variables and verifies removal and HOME preservation.

**Verification** — `scripts/test.sh --filter 'ProcessRunnerTests|ShellEnvironmentTests'` passed 22 tests. `scripts/test.sh` passed all 177. A standalone Swift probe compiled against temporary source copies inserted a 200 ms pause between registration and startDeferred and cancelled through activeRuns. The prior revision timed out with one registered run. The fix completed with no child PID and zero registered runs.

**Next** — Begin PLAN.md step 5b as described in Current state.

## Step 5 · Bound tracker history and handle ECHILD · 2026-11-22

**Request** — Fix the remaining minor Step 5 review items (`WorkspaceProcessTracker.statesByID` growing without bound, and `ECHILD` from `waitpid` reported as `.exited(0)`).

**Changed**
- `Sources/EditorCore/ProcessRunner.swift`: bounded `WorkspaceProcessTracker` finished-run state retention with `maxFinishedHistory` (default `64`, FIFO eviction, never evicting active runs), switched `runningIDs`/`hasRunningProcesses` to read `runsByID`, added `ProcessOutcome.exitStatusUnavailable(String)`, and routed `ECHILD` / missing `rawOutcome` through `markReapedLocked` -> `.exitStatusUnavailable` instead of `.exited(0)`.
- `Sources/EditorCore/ShellEnvironment.swift`: handled `.exitStatusUnavailable` in `ShellEnvironment.capture` and `ToolResolver.resolve`.
- `Tests/EditorCoreTests/ProcessRunnerTests.swift`: added `workspaceTrackerBoundsFinishedStateHistoryWithoutEvictingActiveRuns` and `reapingAlreadyReapedChildReportsExitStatusUnavailableInsteadOfSuccess`.

**Verification** — `scripts/test.sh` passed all 179 tests in 19 suites (0.82 s); `swift build` succeeded with zero new warnings.

**Note** — Commit `e36d767` ("Shell integration.") is still in git history without "Step 5" in its message; the follow-up fixes remain uncommitted in the working tree until the human asks to commit (at which point either amend `e36d767` or name Step 5 in the follow-up commit).

**Next** — Begin PLAN.md step 5b as described in Current state.

## Step 5b · Custom languages and themes · 2026-11-22

**Request** — Continue planned step 5. The process runner was complete and Current state pointed to 5b.

**Changes** — `EditorCore/SyntaxTheme.swift` decodes appearance pairs, resolves kind fallback and loads files independently. `Pre/SyntaxPreferences.swift` watches global syntax files and supplies one dynamic AppKit color per kind. WorkspaceWindowModel reloads language registries for its main folder and refreshes existing layout managers. Language diagnostics appear below the workspace, theme diagnostics in Settings. See `docs/syntax.md` for both formats.

**Verification** — `scripts/test.sh` passed 181 tests. `scripts/build-app.sh` produced a signed bundle. In the bundled app, opened a temporary workspace with ⌘O, opened sample.md, then dropped a global language definition, a workspace Swift extension and an appearance-paired theme. Used `scripts/capture-window.sh /tmp/pre5after.png 245,85,480,120` and counted colored pixels in the editor. The fence changed from 0 to 2,970 purple pixels after the language arrived. Selecting the theme produced 3,755 magenta pixels in dark appearance and 3,270 green pixels in light appearance. Selecting Built-in in light appearance removed all green pixels. Restored the original dark appearance. A malformed workspace definition surfaced its filename and JSON error while highlighting stayed active. Edited and saved the buffer, renamed it to the custom extension, then to Swift. Its repeated custom tokens colored in both files. Removing the Swift extension definition reduced the measured purple pixels from 2,118 to 0. Removed the two temporary global definitions.

**Needs human check** — Subjective palette legibility on real projects, carried forward.

**Note** — Theme choice is global by filename. The main workspace's language definitions apply to its reference files too.

**Next** — Begin PLAN.md step 6 with Git status and diff parsing in EditorCore, then verify the Changes view and sidebar badges against the scratch-repo cases in the plan.

## Step 6 · Read-only Git status and diffs · 2026-11-22

**Request** — Proceed to the next step in Current state.

**Changed** — EditorCore/GitStatus.swift parses NUL-delimited porcelain v2 status and branch records, consuming the extra source path for renames. Pre/GitWorkspace.swift loads status and five recent commit subjects, groups conflicts separately, identifies detached HEAD by abbreviated object ID, and loads patches on demand. WorkspaceWindow, MainArea and the sidebar connect results to each main folder. Changes, commit and diff views initially replace the focused pane; the existing placement memory applies afterward.

**Verified** — `scripts/test.sh` passed 182 tests, including a new fixture with mixed index/worktree state, detached HEAD, conflict, dash, leading space and newline paths. `scripts/build-app.sh` signed the bundle. Opened a scratch repo with ⌘O and Changes with ⌘2. Accessibility reported three changed files for four list rows. The two dual.txt buttons matched `git diff --cached -- dual.txt` and `git diff -- dual.txt`; the rename matched `git diff --cached -- old.txt new.txt`. Checked an untracked file beginning with a dash, the MM file badge, a recent commit and a diff popup. An external file creation updated the count without refocusing. Opening a plain folder showed only its folder entry. Opening a nested folder displayed the parent repo's branch, Ahead 0 Behind 0 and changes; creating a sibling file refreshed its list.

**Note** — Refresh on open, window activation, disk events and tracked command completion. Git reads bypass the command-completion refresh to avoid recursion and suppress optional locks. Rendered patch previews stop at 512 KB; the process runner still buffers full output. Large-repo resource usage has not been measured. Step 5b formats and fallback remain documented in docs/syntax.md.

**Next** — Begin step 7 with staging and unstaging from Changes and verify both sides of a partially staged file after each operation.

## Step 6 follow-up · Commit sidebar labels

**Request** — Remove Git hashes from the sidebar.

**Changed** — GitWorkspace and SidebarFixtures supply subject-only commit rows, and SmartEntrySidebar drops the inline commit detail.

**Verified** — Ran `scripts/build-app.sh`, opened the scratch repo in the signed bundle, and inspected the sidebar through Accessibility. The row read “Initial fixture”. Clicking it opened the matching commit and patch.

**Next** — Begin PLAN.md step 7 with staging and unstaging in Changes.

## Agent task completion · 2026-11-22

The human requested that agents always quit Pre at task completion. Added the rule to AGENTS.md. Verified with `pgrep -x Pre` that Pre was closed.

**Next** — Begin step 7 as described in Current state.

## Step 6 follow-up · Standard Git colors · 2026-11-22

**Request** — "check the git implementation and add standard git colors to sidebar, diff etc."

**Changed** — `Sources/EditorCore/GitColors.swift`: `GitPatchColors.tones` gives each `git diff`/`git show` line git's default role (bold meta for file headers, cyan `@@ … @@` without the function context, green `+`, red `-`, yellow `commit <hash>`), tracking header vs hunk so a removed `-- x` line stays red. `GitStatusColors.columns` draws porcelain `XY` like `git status --short`: index column green, worktree red, unmerged pairs and `??` red, `.` blank. `Sources/Pre/GitWorkspace.swift`: `GitColors` (adaptive light/dark), `GitStatusLabel` (sidebar file badges, white on a selected row; compact single-side letters in Changes rows), and patches rendered as an `AttributedString`.

**Verified** — `scripts/test.sh`: 185 tests passed (3 new in `GitColorsTests`). `scripts/build-app.sh`, opened a scratch repo (`MM dual.txt`, ` D gone.txt`, `?? -new.txt`) in dark mode: Changes showed green M under Staged, red M and D under Unstaged, red ?? under Untracked; the unstaged dual.txt diff showed bold headers, cyan hunk header, green `+d`; the `init` commit showed a yellow commit line. Removed-line red is covered by tests only. After the letter-color change, a staged rename showed a blue R, an unstaged edit a yellow M, a deletion a red D and the untracked file a green ??.

**Note** — The human asked for M in yellow: status letters are colored by letter (M/T yellow, A/C/?? green, D red, R blue, unmerged red), not git's staged-green/unstaged-red columns. Not checked: light mode, sidebar file badges on screen (same `GitStatusLabel`), patches near the 512 KB limit (per-line attributed runs may be slow).

**Next** — Unchanged: begin step 7 (staging and unstaging from Changes).

## Step 6 follow-up · File changes toggle · 2026-11-22

**Request** — "give every file view with changes a titlebar icon to toggle to changes view"

**Changed** — `EntryCard` header (`Sources/Pre/PopupLayer.swift`) shows a ± button (`plusminus.circle`, "Show Changes"; `doc.text`, "Show File" while toggled) on any file view or popup whose file in the main folder Git reports as changed. `WorkspaceWindowModel.changesShown` / `hasGitChanges` / `showsChanges` / `toggleChanges`; toggles are pruned on each Git refresh once a file has no changes. `MainArea` swaps the editor for `FileChangesView` (`GitWorkspace.swift`): `git diff -M HEAD -- [original] path` (staged and unstaged together, renames followed), or `--no-index /dev/null path` for untracked files and repos without a commit. `GitWorkspace.change(for:)` looks a file up by absolute path; `PatchText` is shared with diff and commit views.

**Verified** — `swift build`; `scripts/build-app.sh`. Scratch repo with `RM dual.txt -> moved.txt`: moved.txt's view showed the button; clicking it showed the rename header, `-b`/`+B` (staged) and `+d` (unstaged) in git colors; the button became a document icon. Committing externally (`git commit`) returned the view to the editor and removed the button. A clean file (DESIGN.md in this repo) showed no button.

**Note** — No menu or keyboard equivalent for the toggle yet. The toggle swaps the text view out; the buffer (edits, undo) lives in the model, but switching with unsaved edits was not exercised. Driving: `osascript … quit` returns before Pre exits; wait (`while pgrep -x Pre; do sleep 0.3; done`) before rebuilding and `open`, or `open` reactivates the stale process.

**Next** — Unchanged: begin step 7 (staging and unstaging from Changes).

## Step 6 follow-up · Changes rows open files with changes showing · 2026-11-22

**Request** — "clicking an item in the changes view should now open the corresponding file toggled to changes"

**Changed** — `WorkspaceWindowModel.changedFileEntry` (respells the repository path under the main folder, comparing symlink-resolved paths so `/private/tmp` and `/tmp` agree) and `openChanges(of:asPopup:)` (marks the entry in `changesShown`, then `openFile` or records it and presents a popup). Changes rows in `GitWorkspace.swift` call it; the row context menu keeps "Open as Popup" (now the file with changes showing) and adds "Open Staged/Unstaged/… Diff" for the side-specific diff entry. Files outside the main folder (repo root above it) fall back to the diff entry.

**Verified** — `scripts/build-app.sh`; scratch repo with ` M moved.txt` and `?? fresh.txt`. Clicking fresh.txt in Changes opened the fresh.txt file entry (sidebar row with green ??) showing its `+z` patch with the "Show File" icon; clicking that icon showed the editor with `z`.

**Note** — Not exercised: the context-menu items and the outside-main-folder fallback. A Pre started by someone else between agent runs also yields a stale binary; compare `ps -o lstart= -p $(pgrep -x Pre)` with the binary's mtime when behavior looks old.

**Next** — Unchanged: begin step 7 (staging and unstaging from Changes).


## Step 6 follow-up · File explorer Git status notation · 2026-11-22

**Request** — "make file explorer view show the same file changes notation as in sidebar"

**Changed** — `Sources/Pre/GitWorkspace.swift`: added `GitWorkspace.badge(for:)` sharing a single parent-symlink-resolving path lookup with `change(for:)`; `Sources/Pre/WorkspaceWindow.swift`: `gitFiles` now calls `git.badge(for:)`. `Sources/Pre/FileExplorer.swift`: `FileExplorer` looks up `git?.badge(for: row.node.url)` for the main folder (never reference folders or prototype fixtures), and `FileExplorerRow` renders the trailing `GitStatusLabel` with `.isStaticText` accessibility (`Git status …`) and white emphasis when selected in the focused list (`keyResponderFrame` inside `listFrame` while `.controlActiveState == .key`, since default macOS `List` rows do not set `backgroundProminence = .increased`).

**Verified** — `scripts/build-app.sh`. In `build/Pre.app` with scratch repo `/tmp/pre-explorer-git` (`MM dual.txt`, `R  old.txt -> moved.txt`, ` M sub/nested.txt`, `?? fresh.txt`, clean `clean.txt`): Accessibility reported `AXStaticText` `Git status MM`, `Git status .?`, `Git status R.`, and none for `clean.txt`; expanding `sub` showed `Git status .M` on `nested.txt`; modifying `clean.txt` externally updated it live to `Git status .M`; cropped captures confirmed aligned trailing badges, white `R` on the active blue selection highlight, and blue `R` on the gray highlight after Escape. Adding dirty Git repo `/tmp/pre-explorer-ref` as a reference folder showed `ref.txt` with no Git badge. Quit Pre and verified `pgrep -x Pre` exited cleanly.

**Needs human check** — Explorer Git badges in light mode and inside a narrow popup.

**Note** — Default-style SwiftUI `List` rows on macOS 27 draw an accent blue selection pill without setting `EnvironmentValues.backgroundProminence` to `.increased`; tracking focus via `window.keyResponderFrame` against `listFrame` with `controlActiveState == .key` gives accurate white-on-blue emphasis.

**Next** — Unchanged: begin step 7 (staging and unstaging from Changes).


## Popup motion feasibility assessment · 2026-11-22

**Request** — Assess switching the shaky popup animation to Core Animation.

**Assessment** — Reviewed PopupMotion, popupCard and PopupRowLabel in Sources/Pre/MainAreaTree.swift and Sources/Pre/PopupLayer.swift against the native-editor popup notes. The label and card can receive different progress during release. Explicit layer animation could avoid repeated card layout, with extra work for interruption and landing on live content. Source review only. Quit Pre with osascript and verified `pgrep -x Pre` returned no process.

**Needs human check** — Identify whether the visible shake occurs during tracking, release or landing on a physical trackpad.

**Next** — If popup work is prioritized, capture a Projects opening swipe and compare the card edge, title and first list row through release and landing; use the observed discontinuity to choose between synchronizing the label and prototyping layer motion. Otherwise resume step 7 above.

## Popup row snap · revert assessment

The human confirmed the row still snaps. Reviewed `git log -S'private struct PopupMotion'` and the before/after capture notes for 4639072. The original comparison predates bounce-free motion and changed two variables together. No app change or new capture.

**Next** — If pursuing the snap, A/B only PopupMotion with the same swipe, the scale cap and current release timing; compare the row’s position relative to the card at landing. Confirm the preferred result on a physical trackpad.

## Experiment · Core Animation popup opening (`experiment/popup-core-animation`) · 2026-11-22

**Request** — Diagnose why the Files popup animation still wiggled at the end, try Core Animation consistently across popup types on a separate branch, then scope Core Animation strictly to opening a popup while keeping the original SwiftUI animation for expanding a popup to a view.

**Changed**
- `Sources/Pre/SwipeController.swift` — Added `Popup.isOpeningWithCA`, `Popup.MotionSpec`, `Motion.SpringParameters` (critically damped `bounce = 0` spring matching SwiftUI `Motion`, `initialVelocity` capped at `2π/duration`, `animation.duration = settlingDuration * 1.2`), and `finishOpeningAnimation(id:)`. Sidebar right-swipe (`track`) and sidebar `"Open as Popup"` (`presentPopup(fromPane: false)`) set `isOpeningWithCA = true`; opening from a docked pane (`fromPane: true`) leaves it `false`. User clicks, non-Escape keys, popup swipes, or drags during the opening tail hand off immediately to the live SwiftUI `EntryCard`.
- `Sources/Pre/PopupLayer.swift` — Extracted shared `EntryCardContent` used by both the original SwiftUI `EntryCard` and the new `CoreAnimationPopupOpener` (`CoreAnimationPopupOpenerHost` wrapping `shadowLayer`, `clipView`, `contentScaleView` → `NSHostingView<AnyView>`, `borderLayer`). Every entry kind opens through `CoreAnimationPopupOpener` at fixed `target.size` with GPU scaling and hands off to `EntryCard` on completion (`onOpenFinished`).
- `Sources/Pre/MainAreaTree.swift` — Kept `PopupMotion` and standard `EntryCard` for settled popups, expanding a popup to a view (`Motion.layout`), pane-to-popup transitions, and docked views. While `openingWithCA` is true (and `!reduceMotion`), hides the pre-warmed live `EntryCard` (`opacity(0)`, `deferNativeEditor: true`) at `target` beneath `CoreAnimationPopupOpener` and swaps with animations disabled on completion.
- `Sources/Pre/MainArea.swift` — Forwarded optional `openWindowAction` into `MainArea`/`HomeView` for the nested host and added `deferNativeEditor` so `FileEditor`'s shared `NSScrollView` (`FillView`) stays owned by `CoreAnimationPopupOpener` until handoff.
- `Sources/Pre/FileExplorer.swift` — Replaced `.onGeometryChange` `.global` frame reading with `WindowFrameReader` (window `contentView` coordinates) so focus/selection badge emphasis works inside both nested and direct hosts.

**Verified**
- `scripts/build-app.sh` succeeded cleanly (signed with "Pre Local Signing").
- `scripts/test.sh` — 185 tests in 20 suites passed.
- 60 fps 8× slow-motion (`-PreAnimationScale 8`) in `build/Pre.app`:
  - Files popup open via `CoreAnimationPopupOpener`: smooth monotonic sub-pixel scaling (`+0.00..+0.04 px/frame`) across the spring tail with zero `NSTableView` row re-tiling jumps and zero `±1 px` oscillations; handoff to live `EntryCard` matched border/header/divider at `0.0 px` and list rows at `dy = 0 px` (`~0.16 pt` subpixel glyph anti-aliasing shift).
  - Expand to view (`⌘↩`) at 8× slow-motion: 50 smooth distinct motion frames (`R: 1640 → 2178`, `B: 1216 → 1418`) driven by the original SwiftUI `Motion.layout` animation.
- Restored `.pre/main-area.json`, removed `/tmp` capture/script artifacts, quit Pre and verified `pgrep -x Pre` returned no process.

**Needs human check** — Physical trackpad test of `build/Pre.app` across Files, Changes, File Editor, and Home popups: opening swipe/release, mid-open `Esc`/cancel, handoff seam at rest, expanding a popup (`⌘↩` / button / right-swipe on popup), dismissing an already-open popup, and light/dark appearance. (Note: the 1× automated multi-entry sweep was skipped after an unrelated Zed process termination while driving synthetic events, so `FileEditor`/`Changes`/`HomeView` handoff on this narrowed revision still needs a quick human look.)

**Note** — Keeping `CoreAnimationPopupOpener` strictly for sidebar-to-popup opening avoids wrapping docked panes in nested `NSHostingView`s and preserves the exact original SwiftUI `Motion.layout` expansion animation.

**Next** — Human review of `build/Pre.app` on branch `experiment/popup-core-animation`; commit/merge if approved, or resume PLAN.md step 7 on `main`.

## Experiment · Fast-swipe popup zoom fix (`experiment/popup-core-animation`) · 2026-11-22

**Request** — Commit the Core Animation popup opening step first, then fix fast sidebar swipes sometimes losing their zoom animation so the zoom animation always plays.

**Changed**
- Committed `ea725e6` (`Experiment: Core Animation popup opening`).
- `Sources/Pre/PopupLayer.swift` — Added `sourceFrame` to `PopupOpenPresentation` and fixed `CoreAnimationPopupOpenerHost.ContainerView`: kept `clipView.frame` in sync with `localFrame` instead of fighting AppKit's layer sync with `fullSize`, tracked `lastAppliedState` so `liveState(fallback:)` only reads `presentation()` when `isAnimating == true`, handled first-mount / pre-window transitions via `pendingAnimation` starting from `sourceFrame` (`fraction = 0`) upon `viewDidMoveToWindow()`, committed model values before adding `CAAnimation`s, and added explicit `onOpenFinished` fallback when no animation is needed.
- `Sources/Pre/SwipeController.swift` — Rate-limited upward `popup.fraction` growth while tracking (`maxTrackingGrowthRate = 4.0` fractions/s, pull-backs uncapped) so a fast flick cannot teleport to `1.0` in a single event before release; kept flick speed in `finish` when `fraction < 1`; batched `isTracking = false`, `fraction = 1`, and `motion` into a single update; added `overrideFrom` to `Motion.springParameters(for:overrideFrom:)`.
- `Sources/Pre/MainAreaTree.swift` — Passed `sourceFrame: popup.sourceFrame` into `PopupOpenPresentation` and keyed `CoreAnimationPopupOpener` with `.id(popup.id)`.

**Verified**
- `scripts/build-app.sh` succeeded cleanly (signed with "Pre Local Signing").
- Reproduced the exact bug in `build/Pre.app` (`-PreSidebarFixture overflow -PreAnimationScale 8`) with a 1-step 300 pt flick (`swift scripts/swipe.swift 55 62 300 0 1`): before the fix, `start == end == (0, 0, 760, 560)` (`growingFrames=1`); after the fix, `53` smooth zoom frames (`R: 458 → 662 → 668 → … → 1582`).
- Tested a 0 ms burst (`began` + `changed(dx=400)` + `ended` back-to-back): `pendingAnimation` fired in `viewDidMoveToWindow()` from `sourceFrame` (`sf=0.0 → ef=1.0`), producing `50` smooth zoom frames (`R: 458 → 1588`).
- Quit Pre and verified `pgrep -x Pre` returned no process.

**Needs human check** — Physical trackpad fast flicks, slow drags, and pull-back cancels from the sidebar in `build/Pre.app` to verify zoom always plays and feels natural.

**Note** — Never leave a layer-backed `NSView`'s `.frame` at `fullSize` while mutating `.layer.bounds`/`.layer.position` to a smaller rect: AppKit resyncs `layer` back to `view.frame` on window attachment/layout, erasing the starting geometry on fast gestures.

**Next** — Try fast and slow sidebar swipes in `build/Pre.app`; commit this fix on `experiment/popup-core-animation` if approved.
